import AppKit
import DefaultAppsCore
import SwiftUI
import UniformTypeIdentifiers

// popover instead of Menu: a Menu can't host the filter text field
struct HandlerMenu: View {
    let store: AppStore
    let entry: SnapshotEntry

    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 6) {
                if let app = entry.result.defaultApp {
                    AppIcon(url: app.url, size: 16)
                    Text(app.name)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AppPicker(
                store: store,
                choices: entry.result.candidates
                    .sorted { $0.name.lowercased() < $1.name.lowercased() }
                    .map { AppPicker.Choice(app: $0, isDefault: $0 == entry.result.defaultApp) }
            ) { bundleID in
                open = false
                Task { await store.setDefault(bundleID, for: entry.target) }
            }
        }
    }
}

/// Filterable app list with an "Other…" escape hatch; the popover content for
/// one row and for the bulk bar.
struct AppPicker: View {
    struct Choice {
        let app: AppInfo
        var isDefault = false
        var detail: String?
    }

    let store: AppStore
    let choices: [Choice]
    /// Gets the bundle id, and has to close the popover.
    let choose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [Choice] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return choices }
        return choices.filter {
            $0.app.name.lowercased().contains(needle) || $0.app.bundleID.lowercased().contains(needle)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(t("Filter"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit {
                        // field is auto-focused; a stray return must not pick an app
                        guard !query.trimmingCharacters(in: .whitespaces).isEmpty,
                            let first = filtered.first
                        else { return }
                        choose(first.app.bundleID)
                    }
            }
            .padding(8)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(filtered, id: \.app.bundleID) { choice in
                        CandidateRow(choice: choice) {
                            choose(choice.app.bundleID)
                        }
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 280)

            Divider()

            Button(t("Other…")) { chooseOther() }
                .buttonStyle(.plain)
                .padding(8)
        }
        .frame(width: 260)
        .onAppear {
            query = ""
            searchFocused = true
        }
    }

    private func chooseOther() {
        dismiss()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            store.errorMessage = String(
                localized: "'\(url.lastPathComponent)' has no bundle identifier", bundle: .module)
            return
        }
        choose(bundleID)
    }
}

private struct CandidateRow: View {
    let choice: AppPicker.Choice
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AppIcon(url: choice.app.url, size: 18)
                Text(choice.app.name).lineLimit(1)
                Spacer(minLength: 8)
                if let detail = choice.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                if choice.isDefault {
                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            hovered ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 5)
        )
        .onHover { hovered = $0 }
    }
}
