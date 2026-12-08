import Foundation

/// The user's own script that keeps their VS Code workspaces in step with their worktrees, run after git-sight adds
/// or removes one: `<root>/.workspaces/sync_workspaces.py` under the folder git-sight looks in.
public enum WorkspaceSync {
    /// What happens to the script after a worktree change, as the confirmation says it.
    public enum Plan: Equatable, Sendable {
        /// The folder has no such script.
        case none
        case runs(command: String)
        case skipped(reason: String)
    }

    private static let python = "/usr/bin/python3"

    /// Whether the script runs, with the exact command. A script inside a git repository is that repository's code,
    /// not the user's own tool: a folder chosen to look in may be a clone. It is skipped when the folder itself is
    /// a repository, or a repository tracks the script.
    public static func plan(under rootURL: URL) -> Plan {
        let scriptURL = rootURL.appendingPathComponent(".workspaces/sync_workspaces.py")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else { return .none }
        let tracked = (try? GitRunner().run(in: scriptURL.deletingLastPathComponent(), ["ls-files", "--error-unmatch", "--", scriptURL.lastPathComponent]))?.status == 0
        if FileManager.default.fileExists(atPath: rootURL.appendingPathComponent(".git").path) || tracked {
            return .skipped(reason: "Sync skipped: the script is inside a repository.")
        }
        return .runs(command: ([python, "-I", scriptURL.path]).map(GitWrite.quoted).joined(separator: " "))
    }

    /// Runs the script with `python3 -I`, isolated from the folder's own modules and Python's environment variables,
    /// as `plan` says; false when it doesn't run. It gets the environment git writes with: the script runs git, and a
    /// GIT_DIR left in the app's environment would point that at one repository.
    @discardableResult
    public static func run(under rootURL: URL) throws -> Bool {
        guard case .runs(let label) = plan(under: rootURL) else { return false }
        let scriptURL = rootURL.appendingPathComponent(".workspaces/sync_workspaces.py")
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
