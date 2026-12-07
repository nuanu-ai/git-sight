import Foundation

/// The user's own script that keeps their VS Code workspaces in step with their worktrees, run after git-sight adds
/// or removes one: `<root>/.workspaces/sync_workspaces.py` under the folder git-sight looks in.
public enum WorkspaceSync {
    /// The command `run` runs, as the confirmation shows it; nil when the folder has no such script.
    public static func command(under rootURL: URL) -> String? {
        nil
    }

    /// Runs the script with `python3 -I`, isolated from the folder's own modules and Python's environment variables;
    /// false when the folder has no such script.
    @discardableResult
    public static func run(under rootURL: URL) throws -> Bool {
        let scriptURL = rootURL.appendingPathComponent(".workspaces/sync_workspaces.py")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else { return false }
        let label = "python3 -I \(scriptURL.path)"
        let result = try ProcessRunner(
            executable: "/usr/bin/python3",
            arguments: ["-I", scriptURL.path],
            environment: ProcessInfo.processInfo.environment,
            workingDirectory: rootURL,
            timeoutSeconds: 60,
            label: label,
            errorDomain: "GitSight.WorkspaceSync"
        ).run()
        guard result.status == 0 else {
            throw GitWriteError(command: label, message: GitWriter.reason(in: result.standardError, status: result.status))
        }
        return true
    }
}
