import CoreGraphics
import Foundation
import GitSightCore
import ImageIO

enum ImageDiffIntegrationTests {
    static func testACommitShowsItsPictureBeforeAndAfter() throws {
        try withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            // Names git or a shell could read as something else; the extension in capitals is a camera's.
            for name in ["logo.png", "-n.png", ":(glob)*.PNG", "new\nline \"quoted\" name.png"] {
                let fileURL = repositoryURL.appendingPathComponent(name)
                func shown(_ path: String = name) throws -> String {
                    let commit = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
                    return describe(try inspector.diff(of: path, in: commit, repositoryURL: repositoryURL))
                }
                try picture(3, 2).write(to: fileURL)
                try commitAll(in: repositoryURL)
                try expectEqual(try shown(), "none -> 3x2", "an added picture has nothing before it")

                try picture(5, 4).write(to: fileURL)
                try commitAll(in: repositoryURL)
                try expectEqual(try shown(), "3x2 -> 5x4", "a modified picture is shown next to the one it replaced")

                try FileManager.default.createDirectory(at: repositoryURL.appendingPathComponent("art"), withIntermediateDirectories: true)
                try runGit(in: repositoryURL, ["mv", "--", name, "art/\(name)"])
                try commitAll(in: repositoryURL)
                try expectEqual([try shown(), try shown("art/\(name)")], ["5x4 -> none", "none -> 5x4"], "a renamed picture is deleted at its old path and added at its new one, as the file list has it")

                try runGit(in: repositoryURL, ["rm", "-r", "art"])
                try commitAll(in: repositoryURL)
                try expectEqual(try shown("art/\(name)"), "5x4 -> none", "a deleted picture is the one that was there")
            }

            // Main and a side branch both hold the picture; the merge takes the side's.
            let fileURL = repositoryURL.appendingPathComponent("logo.png")
            try picture(3, 2).write(to: fileURL)
            try commitAll(in: repositoryURL)
            try runGit(in: repositoryURL, ["switch", "-c", "side"])
            try picture(5, 4).write(to: fileURL)
            try commitAll(in: repositoryURL)
            try runGit(in: repositoryURL, ["switch", "main"])
            try runGit(in: repositoryURL, ["merge", "--no-ff", "-m", "Merge side", "side"])
            let merge = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
            try expectEqual(merge.parents.count, 2, "the fixture ends in a merge")
            try expectEqual(describe(try inspector.diff(of: "logo.png", in: merge, repositoryURL: repositoryURL)), "3x2 -> 5x4", "a merge is compared with its first parent")
        }
    }

    static func testUncommittedWorkShowsItsPictureBeforeAndAfter() throws {
        try withRepository { repositoryURL, rootURL in
            let inspector = RepositoryInspector()
            /// Every uncommitted picture as the file list has it.
            func shown() throws -> [String] {
                try inspector.uncommittedFiles(in: repositoryURL)
                    .map { "\($0.status) \($0.path): \(describe(try inspector.uncommittedDiff(of: $0, in: repositoryURL)))" }
            }
            func write(_ data: Data, _ name: String) throws { try data.write(to: repositoryURL.appendingPathComponent(name)) }

            try write(picture(3, 2), "logo.png")
            try runGit(in: repositoryURL, ["add", "."])
            try expectEqual(try shown(), ["A logo.png: none -> 3x2"], "before the first commit every picture is new")
            try write(picture(3, 2), "gone.png")
            try write(picture(3, 2), "kept.png")
            try commitAll(in: repositoryURL)

            try write(picture(5, 4), "logo.png")
            try write(picture(7, 6), "-new\n\"picture\".png")
            try FileManager.default.removeItem(at: repositoryURL.appendingPathComponent("gone.png"))
            // Deleted from git, still in the folder: the list has it once as deleted and once as untracked.
            try runGit(in: repositoryURL, ["rm", "--cached", "kept.png"])
            // A link's target may be anywhere on the disk; git holds only its path.
            try write(picture(9, 8), "../outside.png")
            try FileManager.default.createSymbolicLink(at: repositoryURL.appendingPathComponent("link.png"), withDestinationURL: rootURL.appendingPathComponent("outside.png"))
            try expectEqual(Set(try shown()), [
                "M logo.png: 3x2 -> 5x4", "? -new\n\"picture\".png: none -> 7x6", "D gone.png: 3x2 -> none",
                "D kept.png: 3x2 -> none", "? kept.png: none -> 3x2", "? link.png: no pictures"
            ], "HEAD's picture and the one in the folder")

            try runGit(in: repositoryURL, ["restore", "logo.png"])
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repositoryURL.appendingPathComponent("logo.png").path)
            let mode = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "logo.png"), in: repositoryURL)
            try expectEqual(describe(mode), "no pictures", "a change of permissions alone is not two equal pictures")
        }
    }

    static func testAStashShowsItsPictureBeforeAndAfter() throws {
        try withRepository { repositoryURL, _ in
            let fileURL = repositoryURL.appendingPathComponent("logo.png")
            try picture(3, 2).write(to: fileURL)
            try commitAll(in: repositoryURL)
            try picture(5, 4).write(to: fileURL)
            try picture(7, 6).write(to: repositoryURL.appendingPathComponent("new.png"))
            try runGit(in: repositoryURL, ["stash", "push", "--include-untracked"])
            // The branch moves on; the stash still compares with the commit it was made on.
            try picture(9, 8).write(to: fileURL)
            try commitAll(in: repositoryURL)

            let inspector = RepositoryInspector()
            let stash = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "stash@{0}"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = try inspector.stashFiles(in: repositoryURL, stash: stash)
                .map { "\($0.path): \(describe(try inspector.stashDiff(of: $0, stash: stash, in: repositoryURL)))" }
            try expectEqual(Set(shown), ["logo.png: 3x2 -> 5x4", "new.png: none -> 7x6"], "a stash's pictures, tracked and untracked")
        }
    }

    static func testAFileThatIsNoPictureIsNotShownAsOne() throws {
        try withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            func shown(_ name: String, _ data: Data) throws -> FileDiff {
                try data.write(to: repositoryURL.appendingPathComponent(name))
                return try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: name), in: repositoryURL)
            }
            let pointer = Data("version https://git-lfs.github.com/spec/v1\noid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393\nsize 12345\n".utf8)
            try pointer.write(to: repositoryURL.appendingPathComponent("lfs.png"))
            for name in ["text.png", "cut.png", "cut.jpg", "logo.svg", "data.bin"] {
                try Data("text\n".utf8).write(to: repositoryURL.appendingPathComponent(name))
            }
            try commitAll(in: repositoryURL)

            let added = try inspector.diff(of: "lfs.png", in: inspector.history(of: ["HEAD"], in: repositoryURL)[0], repositoryURL: repositoryURL)
            try expectEqual(describe(added), "none -> LFS pointer", "a Git LFS pointer is named as one")
            try expectEqual(added.lines.count, 4, "and its text is still there to read")
            try expectEqual(describe(try shown("lfs.png", picture(3, 2))), "LFS pointer -> 3x2", "a picture in the folder is shown beside the pointer git holds")

            let text = try shown("text.png", Data("other text\n".utf8))
            try expectEqual(describe(text), "no pictures", "text named like a picture is no picture")
            try expectEqual(text.lines.filter { $0.kind == .added }.map(\.text), ["other text"], "its lines are compared as before")
            for (name, type) in [("cut.png", "public.png"), ("cut.jpg", "public.jpeg")] {
                let whole = picture(64, 64, type: type)
                try expectEqual(describe(try shown(name, whole)), "not a picture -> 64x64", "a picture that replaced text is shown")
                try expectEqual(describe(try shown(name, whole.prefix(whole.count * 2 / 3))), "no pictures", "a file cut short is no picture")
            }
            try expectEqual(describe(try shown("logo.svg", Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n".utf8))), "no pictures", "an SVG stays text")
            try expectEqual(describe(try shown("data.bin", picture(3, 2))), "no pictures", "a file not named like a picture stays a binary file")
        }
    }

    static func testAHugePictureIsNotLoadedWhole() throws {
        try withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            let fileURL = repositoryURL.appendingPathComponent("logo.png")
            func uncommitted(_ data: Data) throws -> FileDiff {
                try data.write(to: fileURL)
                return try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "logo.png"), in: repositoryURL)
            }
            try picture(3, 2).write(to: fileURL)
            try commitAll(in: repositoryURL)
            // A whole picture with bytes after its end, as readers allow, so only its size stands in the way.
            let heavy = picture(5, 4) + Data(count: ImageVersion.byteLimit)
            try expectEqual(describe(try uncommitted(heavy)), "3x2 -> \(heavy.count) bytes", "a file over the limit in the folder is only measured")
            try commitAll(in: repositoryURL)
            let commit = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
            try expectEqual(describe(try inspector.diff(of: "logo.png", in: commit, repositoryURL: repositoryURL)), "3x2 -> \(heavy.count) bytes", "and so is one in git")

            // A BMP of a few bytes whose header says 20000 by 20000 pixels, as a picture made to exhaust memory has it.
            var bomb = Data("BM".utf8)
            for field: UInt32 in [54, 0, 54, 40, 20_000, 20_000, 1 | 24 << 16, 0, 0, 0, 0, 0, 0] {
                withUnsafeBytes(of: field.littleEndian) { bomb.append(contentsOf: $0) }
            }
            bomb.append(Data(count: 100))
            try expectEqual(describe(try uncommitted(bomb)), "\(heavy.count) bytes -> 20000x20000 pixels", "too many pixels are only counted")

            guard case .picture(let image, let width, let height, let bytes)? = try uncommitted(picture(4000, 10)).images?.after else {
                throw TestFailure(description: "a wide picture is shown")
            }
            try expectEqual([width, height, bytes], [4000, 10, picture(4000, 10).count], "a wide picture keeps its own size in words")
            try expectEqual(image.width < width, true, "and is scaled down in memory")
            // A camera stores a portrait photo lying on its side and notes which way is up.
            guard case .picture(let photo, 20, 40, _)? = try uncommitted(picture(40, 20, type: "public.jpeg", orientation: 6)).images?.after else {
                throw TestFailure(description: "a photo's size is given the way it is shown")
            }
            try expectEqual([photo.width, photo.height], [20, 40], "a photo is turned the right way up and never scaled up")
        }
    }

    /// Filters and text converters for pictures, set up in the repository's own config, stay off: the picture
    /// shown is the one git stored.
    static func testShowingAPictureRunsNoProgramFromTheRepository() throws {
        try withRepository { repositoryURL, rootURL in
            let fileURL = repositoryURL.appendingPathComponent("logo.png")
            try picture(3, 2).write(to: fileURL)
            try "*.png filter=shrink diff=shrink\n".write(to: repositoryURL.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
            try commitAll(in: repositoryURL)
            try picture(5, 4).write(to: fileURL)
            try picture(7, 6).write(to: repositoryURL.appendingPathComponent("new.png"))
            try runGit(in: repositoryURL, ["stash", "push", "--include-untracked"])
            try picture(9, 8).write(to: fileURL)

            let markerURL = rootURL.appendingPathComponent("program-ran")
            let programURL = rootURL.appendingPathComponent("program.sh")
            try "#!/bin/sh\ntouch '\(markerURL.path)'\ncat\n".write(to: programURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programURL.path)
            for key in ["filter.shrink.clean", "filter.shrink.smudge", "filter.shrink.process", "diff.shrink.textconv", "diff.shrink.command", "diff.external"] {
                try runGit(in: repositoryURL, ["config", key, programURL.path])
            }

            let inspector = RepositoryInspector()
            let commit = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
            let stash = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "stash@{0}"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let logo = CommitFileSnapshot(status: "M", path: "logo.png")
            try expectEqual([
                describe(try inspector.diff(of: "logo.png", in: commit, repositoryURL: repositoryURL)),
                describe(try inspector.uncommittedDiff(of: logo, in: repositoryURL)),
                describe(try inspector.stashDiff(of: logo, stash: stash, in: repositoryURL)),
                describe(try inspector.stashDiff(of: CommitFileSnapshot(status: "A", path: "new.png"), stash: stash, in: repositoryURL))
            ], ["none -> 3x2", "3x2 -> 9x8", "3x2 -> 5x4", "none -> 7x6"], "pictures are read as git stored them")
            try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "no program from the repository's config ran")
        }
    }

    // MARK: - Fixtures

    private static func withRepository(_ body: (_ repositoryURL: URL, _ rootURL: URL) throws -> Void) throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try body(repositoryURL, rootURL)
    }

    private static func commitAll(in repositoryURL: URL) throws {
        try runGit(in: repositoryURL, ["add", "--all"])
        try runGit(in: repositoryURL, ["commit", "-m", "Pictures"])
    }

    /// A real picture file, told apart in a test by its size in pixels.
    private static func picture(_ width: Int, _ height: Int, type: String = "public.png", orientation: Int = 1) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<width {
            context.setFillColor(red: CGFloat(x % 7) / 7, green: CGFloat(x % 5) / 5, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// What the pane shows, in words: "3x2 -> 5x4".
    private static func describe(_ diff: FileDiff) -> String {
        func side(_ version: ImageVersion?) -> String {
            switch version {
            case .picture(_, let width, let height, _): return "\(width)x\(height)"
            case .tooManyBytes(let bytes): return "\(bytes) bytes"
            case .tooManyPixels(let width, let height): return "\(width)x\(height) pixels"
            case .lfsPointer: return "LFS pointer"
            case .notAPicture: return "not a picture"
            case nil: return "none"
            }
        }
        return diff.images.map { "\(side($0.before)) -> \(side($0.after))" } ?? "no pictures"
    }
}
