import Darwin
import Foundation

public enum WorktreeFile {
    /// Where a file git lists in a worktree is.
    public static func url(of path: String, in worktreeURL: URL) -> URL? {
        let url = worktreeURL.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
