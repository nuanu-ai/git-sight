import Foundation
import GitSightCore

enum WorkspaceSyncIntegrationTests {
    /// After a worktree goes, the user's sync script under the chosen folder runs, isolated as their own alias runs
    /// it. A folder without one runs nothing; a script that fails says why, and a token it prints stays hidden.
    static func testWorkspaceSyncRunsTheUsersScript() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let scriptsURL = rootURL.appendingPathComponent(".workspaces", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        try expectEqual(try WorkspaceSync.run(under: rootURL), false, "a folder without the script runs nothing")

        try FileManager.default.createDirectory(at: scriptsURL, withIntermediateDirectories: true)
        let markerURL = rootURL.appendingPathComponent("synced")
        try """
        import os, sys
        with open("synced", "w") as marker:
            marker.write(f"isolated={sys.flags.isolated} folder={os.path.basename(os.getcwd())}")
        """.write(to: scriptsURL.appendingPathComponent("sync_workspaces.py"), atomically: true, encoding: .utf8)
        try expectEqual(try WorkspaceSync.run(under: rootURL), true, "the script is run")
        try expectEqual(
            try String(contentsOf: markerURL, encoding: .utf8),
            "isolated=1 folder=\(rootURL.lastPathComponent)",
            "it runs isolated, in the chosen folder"
        )

        try """
        import sys
        sys.stderr.write("Traceback (most recent call last):\\nValueError: no workspace for repos, token ghp_abc123DEF\\n")
        sys.exit(3)
        """.write(to: scriptsURL.appendingPathComponent("sync_workspaces.py"), atomically: true, encoding: .utf8)
        do {
            try WorkspaceSync.run(under: rootURL)
            throw TestFailure(description: "a failing script must be reported")
        } catch let error as GitWriteError {
            try expectEqual(error.message.contains("ValueError: no workspace for repos"), true, "the error says what the script said: \(error.message)")
            try expectEqual(error.message.contains("ghp_abc123DEF"), false, "a token the script printed is hidden: \(error.message)")
        }
    }
}
