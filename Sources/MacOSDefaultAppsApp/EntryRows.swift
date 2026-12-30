import AppKit
import DefaultAppsCore
import SwiftUI

struct TargetLabel: View {
    let target: QueryTarget

    var body: some View {
        Text(target.displayString)
            .font(.system(.body, design: .monospaced))
            .frame(minWidth: 90, alignment: .leading)
        Text(typeDescription(for: target) ?? "")
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

struct RowCheckbox: View {
    let store: AppStore
    let target: QueryTarget

    var body: some View {
        Toggle(
            target.displayString,
            isOn: Binding(
                get: { store.checked.contains(target) },
                set: { store.setChecked($0, target, extend: NSEvent.modifierFlags.contains(.shift)) })
        )
        .toggleStyle(.checkbox)
        .labelsHidden()
    }
}

/// Covers the rows on screen only; ticked rows hidden by the filter keep their state.
struct GroupCheckbox: View {
    let store: AppStore
    let label: String
    let entries: [SnapshotEntry]

    var body: some View {
        let targets = entries.map(\.target)
        let all = targets.allSatisfy(store.checked.contains)
        let any = targets.contains(where: store.checked.contains)
        // two sources that disagree draw the mixed state
        Toggle(
            sources: [all, any].map { state in
                Binding(get: { state }, set: { store.setChecked($0, targets) })
            },
            isOn: \.self
        ) {
            Text(label)
        }
        .toggleStyle(.checkbox)
    }
}

struct TypeRow: View {
    let store: AppStore
    let entry: SnapshotEntry

    var body: some View {
        HStack(spacing: 12) {
            if store.selecting { RowCheckbox(store: store, target: entry.target) }
            TargetLabel(target: entry.target)
            Spacer(minLength: 16)
            if store.busy.contains(entry.target.displayString) {
                ProgressView().controlSize(.small)
            } else {
                HandlerMenu(store: store, entry: entry)
            }
        }
        .padding(.vertical, 5)
    }
}

struct AppEntryRow: View {
    let store: AppStore
    let app: AppInfo
    let entry: SnapshotEntry

    private var isDefault: Bool {
        entry.result.defaultApp?.bundleID == app.bundleID
    }

    var body: some View {
        HStack(spacing: 12) {
            if store.selecting { RowCheckbox(store: store, target: entry.target) }
            TargetLabel(target: entry.target)
            Spacer(minLength: 16)
            if let current = entry.result.defaultApp {
                HStack(spacing: 6) {
                    AppIcon(url: current.url, size: 16)
                    Text(current.name)
                }
                .foregroundStyle(isDefault ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            }
            if store.busy.contains(entry.target.displayString) {
                ProgressView().controlSize(.small)
            } else if isDefault {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help(t("Default"))
            } else {
                Button(t("Make Default")) {
                    Task { await store.setDefault(app.bundleID, for: entry.target) }
                }
            }
        }
        .padding(.vertical, 5)
    }
}
