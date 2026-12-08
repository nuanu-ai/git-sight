import Foundation

/// The user's own script that keeps their VS Code workspaces in step with their worktrees, run after git-sight adds
/// or removes one: `<root>/.workspaces/sync_workspaces.py` under the folder git-sight looks in.
public enum WorkspaceSync {
    private static let python = "/usr/bin/python3"

    /// What happens to the script after a worktree change, as the confirmation says it.
    public enum Plan: Equatable, Sendable {
        case none
        case runs(command: String)
        case skipped(reason: String)
    }

    public static func plan(under rootURL: URL) -> Plan {
        command(under: rootURL).map { .runs(command: $0) } ?? .none
    }

    /// The command `run` runs, as the confirmation shows it; nil when the folder has no such script.
    public static func command(under rootURL: URL) -> String? {
        script(under: rootURL).map { "\(python) -I \($0.path)" }
    }

    private static func script(under rootURL: URL) -> URL? {
        let scriptURL = rootURL.appendingPathComponent(".workspaces/sync_workspaces.py")
        return FileManager.default.fileExists(atPath: scriptURL.path) ? scriptURL : nil
    }

    /// Runs the script with `python3 -I`, isolated from the folder's own modules and Python's environment variables;
    /// false when the folder has no such script. It gets the environment git writes with: the script runs git, and a
    /// GIT_DIR left in the app's environment would point that at one repository.
    @discardableResult
    public static func run(under rootURL: URL) throws -> Bool {
        guard let scriptURL = script(under: rootURL), let label = command(under: rootURL) else { return false }
        let result = try ProcessRunner(
            executable: python,
            arguments: ["-I", scriptURL.path],
            environment: GitWriter.environment(),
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
