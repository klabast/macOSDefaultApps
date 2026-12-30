import AppKit
import DefaultAppsCore
import Observation

enum SidebarItem: Hashable {
    case allTypes
    case family(String)
    case app(String)
}

@MainActor
@Observable
final class AppStore {
    enum Mode: String, CaseIterable, Identifiable {
        case byType, byApp

        var id: String { rawValue }

        var label: String {
            switch self {
            case .byType: t("By Type")
            case .byApp: t("By App")
            }
        }
    }

    private(set) var snapshot = Snapshot(entries: []) {
        didSet {
            apps = snapshot.apps()
            checked.formIntersection(snapshot.entries.map(\.target))
            refilter()
        }
    }
    private var curated = Catalog(families: [])
    var filter = "" {
        didSet { refilter() }
    }
    private(set) var visible = Snapshot(entries: [])
    private(set) var visibleApps: [AppInfo] = []
    private(set) var apps: [AppInfo] = []
    var errorMessage: String?
    var selection: SidebarItem? = .allTypes {
        didSet {
            // "Make Default" means a different app now
            if mode == .byApp, selection != oldValue { clearChecked() }
        }
    }
    /// Checkboxes only show while this is on; leaving drops the ticks.
    var selecting = false {
        didSet { if !selecting { clearChecked() } }
    }
    /// Rows ticked for a bulk change. Survives filtering and switching family.
    private(set) var checked: Set<QueryTarget> = []
    private var checkAnchor: QueryTarget?
    private(set) var busy: Set<String> = []
    private(set) var loading = false
    private var reloadGeneration = 0

    var mode: Mode = .byType {
        didSet {
            guard mode != oldValue else { return }
            clearChecked()
            selection = mode == .byType ? .allTypes : apps.first.map { .app($0.bundleID) }
        }
    }

    struct Preview {
        let title: String
        let plan: [PlannedChange]
        /// Ticked rows rather than a preset; what succeeds gets unticked.
        var fromChecked = false
        var phase = Phase.ready
        var stopping = false
        /// In plan order, so the row being applied is `results.count`.
        var results: [AppliedChange] = []

        enum Phase { case ready, running, finished }
    }

    private(set) var presetNames: [String] = []
    private(set) var hasRestorePoint = false
    private(set) var storeIsVersioned = true
    var preview: Preview?
    var savePresetSheet = false
    var presetName = ""

    var availableUpdate: String?
    private(set) var askAboutUpdates = false

    static let checkForUpdatesKey = "checkForUpdates"

    private let registry: any HandlerRegistry
    private let discovery: any TypeDiscovery
    private let writer: any HandlerWriter
    private let releases: any ReleaseFeed
    private let defaults: UserDefaults
    let brewManaged: Bool
    private let presets: PresetStore
    private let restorePoint: RestorePoint

    init(
        registry: any HandlerRegistry = LaunchServicesRegistry(),
        discovery: any TypeDiscovery = InstalledAppScanner(),
        writer: any HandlerWriter = LaunchServicesWriter(),
        releases: any ReleaseFeed = GitHubReleases(),
        locations: Locations = .standard,
        defaults: UserDefaults = .standard,
        brewManaged: Bool = Homebrew.managesApp()
    ) {
        self.registry = registry
        self.discovery = discovery
        self.writer = writer
        self.releases = releases
        self.defaults = defaults
        self.brewManaged = brewManaged
        presets = PresetStore(directory: locations.presets)
        restorePoint = RestorePoint(directory: locations.state, registry: registry)
    }

    /// Nothing leaves the machine until the user said yes once. Homebrew
    /// installs never check: `brew upgrade` owns updates there. No network,
    /// rate limit, whatever: a check that fails is not news the user needs.
    func checkForUpdate() async {
        guard !brewManaged else { return }
        switch defaults.object(forKey: Self.checkForUpdatesKey) as? Bool {
        case nil: askAboutUpdates = true
        case false?: return
        case true?: availableUpdate = try? await UpdateCheck(feed: releases).newerVersion()
        }
    }

    func answerUpdateQuestion(check: Bool) async {
        defaults.set(check, forKey: Self.checkForUpdatesKey)
        askAboutUpdates = false
        await checkForUpdate()
    }

    // views read these several times per render; one pass per change instead
    private func refilter() {
        visible = snapshot.filtered(filter)
        visibleApps = visible.apps()
    }

    var detailEntries: [SnapshotEntry] {
        switch selection {
        case .family(let name): visible.entries.filter { $0.family == name }
        case .app(let bundleID): visible.entries(handledBy: bundleID)
        case .allTypes, nil: visible.entries
        }
    }

    var selectedApp: AppInfo? {
        guard case .app(let bundleID) = selection else { return nil }
        return apps.first { $0.bundleID == bundleID }
    }

    func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        loading = true
        let registry = registry
        let discovery = discovery
        let built = await Task.detached {
            Result {
                let curated = try Catalog.bundled()
                let snapshot = SnapshotService(registry: registry)
                    .build(from: curated.extended(with: discovery.discover()))
                return (curated, snapshot)
            }
        }.value
        // reloads overlap (launch + activation, or a change during one);
        // an older scan landing after a newer one would show stale rows
        guard generation == reloadGeneration else { return }
        loading = false
        do {
            (curated, snapshot) = try built.get()
            try restorePoint.captureIfMissing(from: snapshot)
        } catch {
            errorMessage = String(describing: error)
        }
        refreshPresets()
    }

    private func refreshPresets() {
        presetNames = presets.list()
        hasRestorePoint = restorePoint.exists
        storeIsVersioned = presets.isVersioned
    }

    func beginPreview(preset name: String) {
        do {
            beginPreview(text: try presets.read(name), title: name)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func beginPreviewRestorePoint() {
        do {
            beginPreview(text: try restorePoint.text(), title: t("Initial State"))
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func beginPreview(text: String, title: String) {
        do {
            let spec = try ApplySpec.parse(text)
            let plan = ApplyService(registry: registry, writer: writer).plan(spec)
            preview = Preview(title: title, plan: plan)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func confirmApply() async {
        guard let running = preview, running.phase == .ready else { return }
        preview?.phase = .running
        let service = ApplyService(registry: registry, writer: writer)
        for planned in running.plan {
            if preview?.stopping == true { break }
            let result = await service.apply(planned)
            preview?.results.append(result)
            if running.fromChecked, [.applied, .unchanged].contains(result.outcome) {
                checked.remove(planned.line.target)
            }
        }
        preview?.phase = .finished
        if running.fromChecked, checked.isEmpty { selecting = false }
        await reload()
    }

    /// Takes effect after the current change: a consent dialog that is
    /// already open can't be withdrawn.
    func stopApply() {
        preview?.stopping = true
    }

    // MARK: ticked rows

    var checkedEntries: [SnapshotEntry] {
        snapshot.entries.filter { checked.contains($0.target) }
    }

    /// With `extend` (shift-click), every row between the last clicked one
    /// and this one takes the new state.
    func setChecked(_ on: Bool, _ target: QueryTarget, extend: Bool = false) {
        let rows = detailEntries.map(\.target)
        if extend, let anchor = checkAnchor.flatMap(rows.firstIndex(of:)),
            let clicked = rows.firstIndex(of: target) {
            setChecked(on, rows[min(anchor, clicked)...max(anchor, clicked)])
        } else {
            setChecked(on, [target])
        }
        checkAnchor = target
    }

    func setChecked(_ on: Bool, _ targets: some Sequence<QueryTarget>) {
        if on { checked.formUnion(targets) } else { checked.subtract(targets) }
    }

    func clearChecked() {
        checked = []
        checkAnchor = nil
    }

    func beginPreviewChecked(bundleID: String) {
        var seen: Set<QueryTarget> = []
        let targets = checkedEntries.map(\.target).filter { seen.insert($0).inserted }
        guard !targets.isEmpty else { return }
        let name = registry.application(withBundleID: bundleID)?.name ?? bundleID
        preview = Preview(
            title: String(localized: "Open with \(name)", bundle: .module),
            plan: ApplyService(registry: registry, writer: writer)
                .plan(ApplySpec(bundleID: bundleID, targets: targets)),
            fromChecked: true)
    }

    /// Presets carry the curated catalog only, same as `mda save`. The
    /// discovered long tail is machine state and stays in the restore point.
    var presetText: String {
        snapshot.restricted(to: curated).settingsFileText()
    }

    func savePreset() {
        do {
            try presets.save(presetName, text: presetText)
            savePresetSheet = false
            refreshPresets()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func setDefault(_ bundleID: String, for target: QueryTarget) async {
        busy.insert(target.displayString)
        do {
            _ = try await SetService(registry: registry, writer: writer)
                .setDefault(bundleID: bundleID, for: target)
        } catch {
            errorMessage = String(describing: error)
        }
        await reload()
        busy.remove(target.displayString)
    }
}
