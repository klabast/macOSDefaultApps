import DefaultAppsCore

public final class FakeWriter: HandlerWriter, @unchecked Sendable {
    public var typeCalls: [(bundleID: String, uti: String)] = []
    public var schemeCalls: [(bundleID: String, scheme: String)] = []
    public var error: (any Error)?
    /// Runs while a type write is in flight, like an open consent dialog.
    public var onWrite: (@Sendable () async -> Void)?

    public init() {}

    public func setDefaultApplication(_ app: AppInfo, forType uti: String) async throws {
        if let error { throw error }
        await onWrite?()
        typeCalls.append((app.bundleID, uti))
    }

    public func setDefaultApplication(_ app: AppInfo, forScheme scheme: String) async throws {
        if let error { throw error }
        schemeCalls.append((app.bundleID, scheme))
    }
}
