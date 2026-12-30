import DefaultAppsCore
import SwiftUI

struct DetailView: View {
    @Bindable var store: AppStore
    @FocusState private var filterFocused: Bool

    var body: some View {
        Group {
            if store.loading, store.snapshot.entries.isEmpty {
                ProgressView()
            } else {
                switch store.mode {
                case .byType:
                    TypeEntriesList(store: store)
                case .byApp:
                    if let app = store.selectedApp {
                        AppEntriesList(store: store, app: app)
                    } else {
                        ContentUnavailableView(t("Select an app"), systemImage: "app.dashed")
                    }
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem {
                Toggle(t("Select"), systemImage: "checklist", isOn: $store.selecting)
                    .help(t("Select"))
            }
            // otherwise macos 26+ merges neighbours into one glass capsule
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
            ToolbarItem {
                PresetsMenu(store: store)
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
            ToolbarItem {
                Button(t("Reload"), systemImage: "arrow.clockwise") { Task { await store.reload() } }
            }
        }
        .searchable(text: $store.filter, placement: .toolbar, prompt: Text(t("Filter")))
        .searchFocused($filterFocused)
        .onReceive(NotificationCenter.default.publisher(for: .focusFilter)) { _ in
            filterFocused = true
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if store.selecting { BulkBar(store: store) }
                StatusBar(store: store)
            }
        }
    }

    private var title: String {
        switch store.selection {
        case .family(let name): tKey(name)
        case .app: store.selectedApp?.name ?? ""
        case .allTypes, nil: t("All Types")
        }
    }
}

struct TypeEntriesList: View {
    let store: AppStore

    var body: some View {
        if case .family(let name) = store.selection {
            EntryList(store: store, groups: [FamilyGroup(name: name, entries: store.detailEntries)], headers: false) {
                TypeRow(store: store, entry: $0)
            }
        } else {
            EntryList(store: store, groups: store.detailEntries.groupedByFamily()) {
                TypeRow(store: store, entry: $0)
            }
        }
    }
}

struct AppEntriesList: View {
    let store: AppStore
    let app: AppInfo

    var body: some View {
        EntryList(store: store, groups: [FamilyGroup(name: app.bundleID, entries: store.detailEntries)], headers: false) {
            AppEntryRow(store: store, app: app, entry: $0)
        }
    }
}

struct BulkBar: View {
    let store: AppStore

    @State private var open = false

    var body: some View {
        HStack(spacing: 12) {
            Text(String(localized: "\(store.checked.count) selected", bundle: .module))
            Spacer()
            Button(t("Cancel")) { store.selecting = false }
                .keyboardShortcut(.cancelAction)
            if store.mode == .byApp, let app = store.selectedApp {
                Button(t("Make Default")) { store.beginPreviewChecked(bundleID: app.bundleID) }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.checked.isEmpty)
            } else {
                Button(t("Open with…")) { open.toggle() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.checked.isEmpty)
                    .popover(isPresented: $open, arrowEdge: .top) { picker }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var picker: some View {
        let entries = store.checkedEntries
        return AppPicker(
            store: store,
            choices: entries.appCoverage().map { coverage in
                AppPicker.Choice(
                    app: coverage.app,
                    detail: String(localized: "\(coverage.count) of \(entries.count)", bundle: .module))
            }
        ) { bundleID in
            open = false
            store.beginPreviewChecked(bundleID: bundleID)
        }
    }
}

struct StatusBar: View {
    let store: AppStore

    var body: some View {
        HStack {
            Text(
                String(
                    localized:
                        "\(store.visible.entries.count) of \(store.snapshot.entries.count) types · \(store.apps.count) apps",
                    bundle: .module))
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
