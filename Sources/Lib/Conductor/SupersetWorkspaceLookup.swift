import Foundation

/// Fetches Superset workspace names via `superset ws list --json`, so the
/// board can show a workspace's human-chosen name (e.g. "Fix login bug")
/// instead of its generated branch name (e.g. "fix-login-bug-a1b2").
enum SupersetWorkspaceLookup {
    /// Workspace ID -> workspace name, or nil when the CLI call fails.
    ///
    /// Outside a Superset terminal the CLI authenticates with the OAuth login
    /// in `~/.superset/config.json`, which expires. Inside a workspace it uses
    /// the workspace credential instead. So when the plain call fails, this
    /// retries with `contextWorkspaceId` as the workspace context.
    static func fetchNames(contextWorkspaceId: String?) -> [String: String]? {
        guard let supersetPath = ExecutablePathResolver.resolve("superset") else {
            return nil
        }
        if let names = run(supersetPath, extraEnv: [:]) { return names }
        guard let contextWorkspaceId, let organizationId = configOrganizationId() else { return nil }
        return run(supersetPath, extraEnv: [
            "SUPERSET_WORKSPACE_ID": contextWorkspaceId,
            "SUPERSET_ORGANIZATION_ID": organizationId,
        ])
    }

    private static func run(_ supersetPath: String, extraEnv: [String: String]) -> [String: String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: supersetPath)
        process.arguments = ["ws", "list", "--json"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ExecutablePathResolver.enrichedPath(base: env["PATH"] ?? "/usr/bin:/bin")
        env.merge(extraEnv) { _, new in new }
        process.environment = env
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        guard (try? process.run()) != nil else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            let message = String(decoding: errorData + data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DebugLog.shared.log("SupersetWorkspaceLookup: ws list failed (context: \(!extraEnv.isEmpty)): \(message)")
            return nil
        }
        var names: [String: String] = [:]
        for entry in entries {
            guard let id = entry["id"] as? String, let name = entry["name"] as? String else { continue }
            names[id] = name
        }
        return names
    }

    private static func configOrganizationId() -> String? {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".superset/config.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["organizationId"] as? String
    }
}
