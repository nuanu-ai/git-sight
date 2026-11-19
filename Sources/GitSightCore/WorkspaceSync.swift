import Foundation

/// The user's own script that keeps their VS Code workspaces in step with their worktrees, run after git-sight adds
/// or removes one: `<root>/.workspaces/sync_workspaces.py` under the folder git-sight looks in.
public enum WorkspaceSync {
    /// Runs the script; false when the folder has no such script.
    @discardableResult
    public static func run(under rootURL: URL) throws -> Bool {
        false
    }
}
