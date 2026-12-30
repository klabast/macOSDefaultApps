import DefaultAppsCore
import DefaultAppsTestSupport
import Foundation
import Testing
@testable import MacOSDefaultAppsApp

final class ThreadRecordingDiscovery: TypeDiscovery, @unchecked Sendable {
    private(set) var ranOnMainThread: Bool?

    func discover() -> DiscoveredTypes {
        ranOnMainThread = Thread.isMainThread
        return DiscoveredTypes()
    }
}

/// First scan blocks until released and reports "old"; later scans report "new" at once.
final class GatedDiscovery: TypeDiscovery, @unchecked Sendable {
    let releaseFirst = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var calls = 0

    var started: Int {
        lock.withLock { calls }
    }

    func discover() -> DiscoveredTypes {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        guard call == 1 else { return DiscoveredTypes(extensions: ["new"]) }
        releaseFirst.wait()
        return DiscoveredTypes(extensions: ["old"])
    }
}

@Suite("app store")
@MainActor
struct AppStoreTests {
    let xcode = app("com.apple.dt.Xcode", "Xcode")
    let textEdit = app("com.apple.TextEdit", "TextEdit")
    let locations: Locations
    let defaults: UserDefaults

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "mda-app-tests-\(UUID().uuidString)")
        locations = Locations(
            presets: root.appending(path: "presets"), state: root.appending(path: "state"))
        defaults = try #require(UserDefaults(suiteName: "mda-app-tests-\(UUID().uuidString)"))
    }

    /// md is in the bundled catalog, ipynb is not; both open in Xcode.
    var registry: FakeRegistry {
        var registry = FakeRegistry()
        registry.typesByExtension["md"] = "net.daringfireball.markdown"
        registry.typesByExtension["ipynb"] = "dyn.ipynb"
        registry.defaultByType["net.daringfireball.markdown"] = xcode
        registry.defaultByType["dyn.ipynb"] = xcode
        registry.appsByType["net.daringfireball.markdown"] = [xcode, textEdit]
        registry.appsByType["dyn.ipynb"] = [xcode]
        registry.appsByBundleID["com.apple.dt.Xcode"] = xcode
        registry.appsByBundleID["com.apple.TextEdit"] = textEdit
        return registry
    }

    func makeStore(
        registry: any HandlerRegistry, discovery: any TypeDiscovery = FakeDiscovery(extensions: ["ipynb"]),
        writer: FakeWriter = FakeWriter(), releases: any ReleaseFeed = FakeReleaseFeed(tag: "v0.0.1"),
        brewManaged: Bool = false
    ) -> AppStore {
        AppStore(
            registry: registry, discovery: discovery, writer: writer, releases: releases,
            locations: locations, defaults: defaults, brewManaged: brewManaged)
    }

    @Test("reading the filtered snapshot repeatedly costs one pass, not one per read")
    func visibleIsCached() async {
        var registry = FakeRegistry()
        var extensions: Set<String> = []
        for i in 0..<3000 {
            registry.typesByExtension["e\(i)"] = "dyn.e\(i)"
            registry.defaultByType["dyn.e\(i)"] = xcode
            registry.appsByType["dyn.e\(i)"] = [xcode, textEdit]
            extensions.insert("e\(i)")
        }
        let store = makeStore(registry: registry, discovery: FakeDiscovery(extensions: extensions))
        await store.reload()
        store.filter = "e1"

        let clock = ContinuousClock()
        let onePass = (0..<3).map { _ in
            clock.measure { _ = store.snapshot.filtered("e1").apps() }
        }.min() ?? .zero
        let fiftyReads = clock.measure {
            for _ in 0..<50 { _ = store.visible.entries.count + store.visibleApps.count }
        }

        #expect(store.visible.entries.count > 1000)
        #expect(fiftyReads < onePass * 5, "50 reads \(fiftyReads) vs one pass \(onePass)")
    }

    @Test("a newer release is offered, a failed check stays quiet")
    func updateCheck() async {
        defaults.set(true, forKey: AppStore.checkForUpdatesKey)
        let store = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"))
        await store.checkForUpdate()
        #expect(store.availableUpdate == "9.9.9")

        let offline = makeStore(
            registry: registry,
            releases: FakeReleaseFeed(tag: "", error: URLError(.notConnectedToInternet)))
        await offline.checkForUpdate()
        #expect(offline.availableUpdate == nil)
        #expect(offline.errorMessage == nil)
    }

    @Test("first launch asks before talking to github")
    func updateCheckAsksFirst() async {
        let store = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"))

        await store.checkForUpdate()

        #expect(store.askAboutUpdates)
        #expect(store.availableUpdate == nil)
    }

    @Test("saying yes remembers it and checks right away")
    func updateCheckYes() async {
        let store = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"))
        await store.checkForUpdate()

        await store.answerUpdateQuestion(check: true)

        #expect(!store.askAboutUpdates)
        #expect(store.availableUpdate == "9.9.9")
        #expect(defaults.object(forKey: AppStore.checkForUpdatesKey) as? Bool == true)
    }

    @Test("saying no remembers it: no check, no asking again")
    func updateCheckNo() async {
        let store = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"))
        await store.checkForUpdate()
        await store.answerUpdateQuestion(check: false)

        let nextLaunch = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"))
        await nextLaunch.checkForUpdate()

        #expect(store.availableUpdate == nil)
        #expect(!nextLaunch.askAboutUpdates)
        #expect(nextLaunch.availableUpdate == nil)
    }

    @Test("a homebrew install never asks and never checks")
    func updateCheckHomebrew() async {
        let store = makeStore(registry: registry, releases: FakeReleaseFeed(tag: "v9.9.9"), brewManaged: true)
        await store.checkForUpdate()
        defaults.set(true, forKey: AppStore.checkForUpdatesKey)
        await store.checkForUpdate()

        #expect(!store.askAboutUpdates)
        #expect(store.availableUpdate == nil)
    }

    @Test("reload joins the bundled catalog with discovered types and records the restore point")
    func reload() async throws {
        let store = makeStore(registry: registry)

        await store.reload()

        let targets = store.snapshot.entries.map(\.target)
        #expect(targets.contains(.fileExtension("md")))
        #expect(targets.contains(.fileExtension("ipynb")))
        #expect(store.snapshot.entries.last?.family == Catalog.discoveredTypesFamily)
        #expect(store.hasRestorePoint)
        #expect(store.errorMessage == nil)
    }

    @Test("the scan and the snapshot are built off the main thread")
    func reloadOffMain() async {
        let discovery = ThreadRecordingDiscovery()
        let store = makeStore(registry: registry, discovery: discovery)

        await store.reload()

        #expect(discovery.ranOnMainThread == false)
        #expect(store.snapshot.entries.contains { $0.target == .fileExtension("md") })
    }

    @Test("a reload that finishes late does not overwrite a newer one")
    func staleReloadIsDiscarded() async {
        var registry = registry
        registry.typesByExtension["old"] = "dyn.old"
        registry.typesByExtension["new"] = "dyn.new"
        let discovery = GatedDiscovery()
        let store = makeStore(registry: registry, discovery: discovery)

        let first = Task { await store.reload() }
        while discovery.started < 1 { await Task.yield() }
        await store.reload()
        #expect(store.snapshot.entries.map(\.target).contains(.fileExtension("new")))

        discovery.releaseFirst.signal()
        await first.value

        let targets = store.snapshot.entries.map(\.target)
        #expect(targets.contains(.fileExtension("new")))
        #expect(targets.contains(.fileExtension("old")) == false)
        #expect(store.loading == false)
    }

    @Test("setting a handler writes through and refreshes the row")
    func setDefault() async throws {
        var registry = registry
        registry.defaultByType["net.daringfireball.markdown"] = textEdit
        let writer = FakeWriter()
        let store = makeStore(registry: registry, writer: writer)
        await store.reload()

        await store.setDefault("com.apple.TextEdit", for: .fileExtension("md"))

        #expect(writer.typeCalls.map(\.bundleID) == ["com.apple.TextEdit"])
        #expect(store.busy.isEmpty)
        #expect(store.errorMessage == nil)
    }

    @Test("switching to by-app selects the first app")
    func modeSwitch() async {
        let store = makeStore(registry: registry)
        await store.reload()

        store.mode = .byApp

        #expect(store.selection == .app("com.apple.TextEdit"))
        #expect(store.selectedApp == textEdit)
    }

    @Test("saving a preset writes the curated catalog only, like mda save")
    func savesCurated() async throws {
        let store = makeStore(registry: registry)
        await store.reload()
        store.presetName = "work"

        store.savePreset()

        let saved = try PresetStore(directory: locations.presets).read("work")
        #expect(try ApplySpec.parse(saved).lines.map(\.target) == [.fileExtension("md")])
        #expect(store.savePresetSheet == false)
        #expect(store.presetNames == ["work"])
    }

    @Test("a preset preview plans against the current defaults")
    func preview() async throws {
        let store = makeStore(registry: registry)
        await store.reload()
        try PresetStore(directory: locations.presets).save(
            "work", text: "com.apple.TextEdit  .md\ncom.not.installed  .md\n")
        await store.reload()

        store.beginPreview(preset: "work")

        #expect(store.presetNames == ["work"])
        #expect(store.preview?.plan.map(\.action) == [.change(from: xcode, to: textEdit), .missingApp])
    }

    // MARK: ticked rows

    let md = QueryTarget.fileExtension("md")
    let ipynb = QueryTarget.fileExtension("ipynb")

    @Test("ticks survive filtering and switching family, not switching mode or app")
    func checkedLifetime() async {
        let store = makeStore(registry: registry)
        await store.reload()
        store.setChecked(true, md)
        store.filter = "ipynb"
        store.selection = .family(Catalog.discoveredTypesFamily)
        store.setChecked(true, ipynb)
        #expect(store.checked == [md, ipynb])

        store.filter = ""
        store.mode = .byApp
        #expect(store.checked.isEmpty)

        store.setChecked(true, md)
        store.selection = .app("com.apple.dt.Xcode")
        #expect(store.checked.isEmpty)
    }

    @Test("shift-click covers the rows in between, both ways and for unticking")
    func checkedRange() async {
        let store = makeStore(registry: registry)
        await store.reload()
        let rows = store.detailEntries.map(\.target)

        store.setChecked(true, rows[5])
        store.setChecked(true, rows[2], extend: true)
        #expect(store.checked == Set(rows[2...5]))

        store.setChecked(false, rows[4], extend: true)
        #expect(store.checked == [rows[5]])
    }

    @Test("a range whose start is filtered away ticks only the clicked row")
    func checkedRangeHiddenAnchor() async {
        let store = makeStore(registry: registry)
        await store.reload()
        store.setChecked(true, md)
        store.filter = "ipynb"

        store.setChecked(true, ipynb, extend: true)

        #expect(store.checked == [md, ipynb])
    }

    @Test("a bulk change previews first, then writes and unticks what is settled")
    func bulkApply() async {
        var registry = registry
        registry.defaultByType["dyn.ipynb"] = textEdit
        let writer = FakeWriter()
        let store = makeStore(registry: registry, writer: writer)
        await store.reload()
        store.selecting = true
        store.setChecked(true, [md, ipynb])

        store.beginPreviewChecked(bundleID: "com.apple.TextEdit")
        #expect(store.preview?.plan.map(\.action) == [.change(from: xcode, to: textEdit), .unchanged(textEdit)])
        #expect(writer.typeCalls.isEmpty)

        await store.confirmApply()
        #expect(writer.typeCalls.map(\.uti) == ["net.daringfireball.markdown"])
        #expect(store.preview?.results.map(\.outcome) == [.applied, .unchanged])
        #expect(store.preview?.phase == .finished)
        #expect(store.checked.isEmpty)
        #expect(!store.selecting, "nothing left to do")
    }

    @Test("leaving selection mode drops the ticks")
    func leaveSelecting() async {
        let store = makeStore(registry: registry)
        await store.reload()
        store.selecting = true
        store.setChecked(true, [md, ipynb])

        store.selecting = false

        #expect(store.checked.isEmpty)
    }

    @Test("what failed stays ticked for a retry")
    func bulkFailure() async {
        let writer = FakeWriter()
        writer.error = SetError.systemRefused("declined")
        let store = makeStore(registry: registry, writer: writer)
        await store.reload()
        store.selecting = true
        store.setChecked(true, [md, ipynb])

        store.beginPreviewChecked(bundleID: "com.apple.TextEdit")
        await store.confirmApply()

        #expect(store.preview?.results.count == 2, "a refusal does not end the loop")
        #expect(store.checked == [md, ipynb])
        #expect(store.selecting)
    }

    @Test("stop lets the current change finish and leaves the rest ticked")
    func bulkStop() async {
        let writer = FakeWriter()
        let store = makeStore(registry: registry, writer: writer)
        await store.reload()
        store.setChecked(true, [md, ipynb])
        store.beginPreviewChecked(bundleID: "com.apple.TextEdit")
        writer.onWrite = { await store.stopApply() }

        await store.confirmApply()

        #expect(writer.typeCalls.map(\.uti) == ["net.daringfireball.markdown"])
        #expect(store.preview?.phase == .finished)
        #expect(store.checked == [ipynb])
    }
}
