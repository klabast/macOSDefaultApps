public enum PlannedAction: Equatable, Sendable {
    case change(from: AppInfo?, to: AppInfo)
    case unchanged(AppInfo)
    case missingApp
}

public struct PlannedChange: Equatable, Sendable {
    public let line: ApplyLine
    public let action: PlannedAction

    public init(line: ApplyLine, action: PlannedAction) {
        self.line = line
        self.action = action
    }
}

public enum ApplyOutcome: Equatable, Sendable {
    case applied
    case unchanged
    case skippedMissingApp
    case failed(String)
}

public struct AppliedChange: Equatable, Sendable {
    public let line: ApplyLine
    public let outcome: ApplyOutcome

    public init(line: ApplyLine, outcome: ApplyOutcome) {
        self.line = line
        self.outcome = outcome
    }
}

/// Unlike duti, applying never stops at a broken line: a fresh machine is
/// missing half its apps, and the point is to apply everything that can be
/// applied and report the rest.
public struct ApplyService: Sendable {
    let registry: any HandlerRegistry
    let writer: any HandlerWriter

    public init(registry: any HandlerRegistry, writer: any HandlerWriter) {
        self.registry = registry
        self.writer = writer
    }

    public func plan(_ spec: ApplySpec) -> [PlannedChange] {
        let query = QueryService(registry: registry)
        var installed: [String: AppInfo] = [:]
        for bundleID in Set(spec.lines.map(\.bundleID)) {
            installed[bundleID] = registry.application(withBundleID: bundleID)
        }
        return spec.lines.map { line in
            guard let app = installed[line.bundleID] else {
                return PlannedChange(line: line, action: .missingApp)
            }
            let current = try? query.defaultApplication(for: line.target)
            if current?.bundleID == app.bundleID {
                return PlannedChange(line: line, action: .unchanged(app))
            }
            return PlannedChange(line: line, action: .change(from: current, to: app))
        }
    }

    public func apply(_ spec: ApplySpec) async -> [AppliedChange] {
        await apply(plan(spec))
    }

    public func apply(_ plan: [PlannedChange]) async -> [AppliedChange] {
        var results: [AppliedChange] = []
        for planned in plan {
            results.append(await apply(planned))
        }
        return results
    }

    /// One step of a plan, for callers that report progress or stop midway.
    /// Returns only once the user has answered any consent dialog.
    public func apply(_ planned: PlannedChange) async -> AppliedChange {
        let outcome: ApplyOutcome
        switch planned.action {
        case .missingApp:
            outcome = .skippedMissingApp
        case .unchanged:
            outcome = .unchanged
        case .change(_, let app):
            do {
                try await SetService(registry: registry, writer: writer)
                    .setDefault(app, for: planned.line.target)
                outcome = .applied
            } catch {
                outcome = .failed(String(describing: error))
            }
        }
        return AppliedChange(line: planned.line, outcome: outcome)
    }
}
