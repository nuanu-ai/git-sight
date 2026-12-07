import Foundation
import GitSightCore

enum WorkspaceSyncIntegrationTests {
    /// After a worktree goes, the user's sync script under the chosen folder runs, isolated as their own alias runs
    /// it, and the confirmation names it. A folder without one runs nothing. The script runs git on the repositories:
    /// a GIT_DIR left in the app's environment must not point it at one of them. A script that fails says why, and
    /// the credentials and tokens it prints stay hidden.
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
        try expectEqual(WorkspaceSync.command(under: rootURL), nil, "and the confirmation names none")

        try FileManager.default.createDirectory(at: scriptsURL, withIntermediateDirectories: true)
        let markerURL = rootURL.appendingPathComponent("synced")
        try """
        import os, sys
        with open("synced", "w") as marker:
            marker.write(f"isolated={sys.flags.isolated} folder={os.path.basename(os.getcwd())} git_dir={os.environ.get('GIT_DIR')}")
        """.write(to: scriptsURL.appendingPathComponent("sync_workspaces.py"), atomically: true, encoding: .utf8)
        try expectEqual(
            WorkspaceSync.command(under: rootURL),
            "/usr/bin/python3 -I \(scriptsURL.appendingPathComponent("sync_workspaces.py").path)",
            "the confirmation names the command"
        )
        let savedGitDir = ProcessInfo.processInfo.environment["GIT_DIR"]
        setenv("GIT_DIR", "/elsewhere/.git", 1)
        let ran = Result { try WorkspaceSync.run(under: rootURL) }
        if let savedGitDir { setenv("GIT_DIR", savedGitDir, 1) } else { unsetenv("GIT_DIR") }
        try expectEqual(try ran.get(), true, "the script is run")
        try expectEqual(
            try String(contentsOf: markerURL, encoding: .utf8),
            "isolated=1 folder=\(rootURL.lastPathComponent) git_dir=None",
            "it runs isolated, in the chosen folder, without the app's GIT_DIR"
        )

        try """
        import sys
        sys.stderr.write("hint: try again\\n")
        for n in range(20):
            sys.stderr.write(f"\\x1b[2mstep {n}\\x1b[0m\\n")
        sys.stderr.write("ValueError: no workspace for repos, token ghp_abc123DEF\\n")
        sys.stderr.write("fatal: unable to access 'https://me:p@ss@github.com/o/r.git/?access_token=s3cr3t&x=1'\\n")
        sys.stderr.write("error: hook said ghp_abc123DEF npm_abcdefghijklmnopqrstuvwxyz0123456789 sk-ant-api03-abcDEF_123 xoxb-1-abc AKIAABCDEFGHIJKLMNOP glrt-abcdefghij0123456789\\n")
        sys.exit(3)
        """.write(to: scriptsURL.appendingPathComponent("sync_workspaces.py"), atomically: true, encoding: .utf8)
        do {
            try WorkspaceSync.run(under: rootURL)
            throw TestFailure(description: "a failing script must be reported")
        } catch let error as GitWriteError {
            try expectEqual(error.message.contains("fatal: unable to access 'https://github.com/o/r.git/"), true, "the error says what the script said, the URL without its user and password: \(error.message)")
            for secret in ["ghp_abc123DEF", "p@ss", "s3cr3t", "npm_abc", "sk-ant-api03", "xoxb-1", "AKIAABCD", "glrt-abc"] {
                try expectEqual(error.message.contains(secret), false, "\(secret) is hidden: \(error.message)")
            }
            let lines = error.message.split(separator: "\n")
            try expectEqual(lines.count, 12, "twelve lines at most: \(error.message)")
            try expectEqual(lines.suffix(2).map { String($0.prefix(6)) }, ["fatal:", "error:"], "errors and fatals are kept, in their order, past the first lines")
            try expectEqual(lines.first, "step 0", "colors and hints are dropped")
        }
    }
}
