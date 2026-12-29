import Darwin
import Foundation

/// A file by the path git lists for it in a worktree. A folder on that path may have become a symbolic link
/// since git looked, so every step is taken without following one, and nothing outside the worktree is reached.
public enum WorktreeFile {
    /// Where the file is, for Finder; nil if it is gone. A link git lists as a file is there itself, wherever it points.
    public static func url(of path: String, in worktreeURL: URL) -> URL? {
        guard let (folder, name) = openFolder(of: path, in: worktreeURL) else { return nil }
        defer { close(folder) }
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? worktreeURL.appendingPathComponent(path) : nil
    }

    /// What the file holds; nil where there is no file. Of one over `limit` bytes, its size, or its start for a
    /// caller that has a use for that. The file is opened
    /// once and measured and read by that handle, so one put in its place meanwhile is not read instead.
    static func content(of path: String, in worktreeURL: URL, limit: Int, orStart: Bool = false) throws -> FileContent? {
        try Task.checkCancellation()
        guard let (folder, name) = openFolder(of: path, in: worktreeURL) else { return nil }
        defer { close(folder) }
        // Without O_NONBLOCK a named pipe would be waited for.
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            switch errno {
            case ENOENT: return nil
            case ELOOP:
                var target = [UInt8](repeating: 0, count: Int(PATH_MAX))
                let count = readlinkat(folder, name, &target, target.count)
                return count >= 0 ? .link(Data(target.prefix(count))) : .notAFile
            default: throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .notAFile }
        guard info.st_size <= limit || orStart else { return .tooManyBytes(Int(info.st_size)) }
        // One byte more than the limit tells a file that grew since it was measured.
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count > limit else { return .data(data) }
        return orStart ? .start(data.prefix(limit)) : .tooManyBytes(data.count)
    }

    /// The folder a file is in, open, and the file's name there. nil where a step is a link or leads up.
    private static func openFolder(of path: String, in worktreeURL: URL) -> (descriptor: Int32, name: String)? {
        // Split by byte, as the system does: a name may start with an accent, which Swift joins to the slash before it.
        var steps = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        // git lists a repository inside this one as a folder, with a slash at the end.
        if steps.count > 1, steps.last == "" { steps.removeLast() }
        guard !steps.contains(where: { ["", ".", ".."].contains($0) }), let name = steps.popLast() else { return nil }
        // The worktree itself may be behind a link: that is where the user keeps it.
        let root = open(worktreeURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0, !steps.isEmpty else { return root >= 0 ? (root, name) : nil }
        defer { close(root) }
        let folder = openat(root, steps.joined(separator: "/"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        return folder >= 0 ? (folder, name) : nil
    }
}

/// What a file holds, read no further than a limit.
enum FileContent {
    case data(Data)
    /// As much of a larger file as the limit allows.
    case start(Data)
    case tooManyBytes(Int)
    /// A symbolic link in a worktree, as the path it holds.
    case link(Data)
    /// A folder, a pipe or a submodule.
    case notAFile
}
