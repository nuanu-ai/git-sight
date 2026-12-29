import Foundation
import GitSightCore

/// git tells names apart by their bytes. Swift's text joins an accent to the character before it, even a slash,
/// and takes an accented letter written two ways for one letter, so a name read as text can hide or stand for another.
enum NameIntegrationTests {
    /// "é" as one character, and as an "e" with an accent after it.
    private static let (composed, decomposed) = ("\u{E9}", "e\u{301}")
    /// A legal name whose first character is an accent.
    private static let accented = "\u{301}x"

    static func testABranchNamedWithALeadingAccentIsRead() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            let fileURL = repositoryURL.appendingPathComponent("tracked.txt")
            func edit(_ text: String) throws { try "\(text)\n".write(to: fileURL, atomically: true, encoding: .utf8) }
            try edit("start")
            try runGit(in: repositoryURL, ["add", "."])
            try runGit(in: repositoryURL, ["commit", "-m", "Start"])
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(accented)", "HEAD"])
            try runGit(in: repositoryURL, ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/\(accented)"])
            try edit("on main")
            try runGit(in: repositoryURL, ["stash", "push", "-m", "\(accented) said"])
            try runGit(in: repositoryURL, ["switch", "-c", accented])
            try edit("work")
            try runGit(in: repositoryURL, ["commit", "-am", "Work"])
            try edit("more")
            try runGit(in: repositoryURL, ["stash"])

            let inspector = RepositoryInspector()
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            try expectEqual(snapshot.branches.map { "\(spelled($0.name)) \($0.isBase)" }, ["main false", "<301>x true"], "the branch is listed, and is the server's default")
            try expectEqual(snapshot.currentBranch.map(spelled), "<301>x", "it is the one checked out")
            try expectEqual(snapshot.baseBranch.map(spelled), "<301>x", "the base goes by its name on the server")
            try expectEqual(snapshot.stashes.map { "\($0.branch.map(spelled) ?? "none"): \($0.text.map(spelled) ?? "none")" }, ["<301>x: none", "main: <301>x said"], "each stash belongs to its branch")

            // main follows it on this Mac, so its commit is in main's graph, marked as one the server lacks.
            try runGit(in: repositoryURL, ["switch", "main"])
            try runGit(in: repositoryURL, ["config", "branch.main.remote", "."])
            try runGit(in: repositoryURL, ["config", "branch.main.merge", "refs/heads/\(accented)"])
            let work = try inspector.repositoryHistory(in: repositoryURL, everyBranch: false).first { $0.subject == "Work" }
            try expectEqual(work?.refs.map { spelled($0.name) }, ["<301>x"], "the graph names it")
            try expectEqual(work?.isUnpushed, true, "and marks its commit")

            try runGit(in: repositoryURL, ["worktree", "add", rootURL.appendingPathComponent("linked").path, accented])
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).worktrees.map { $0.branch.map(spelled) }, ["main", "<301>x"], "a worktree on it says so")

            var refused = false
            do { _ = try inspector.history(in: repositoryURL, revisions: ["refs/\(accented)/../heads/main", "main"]) } catch { refused = "\(error)".contains("Unexpected") }
            try expectEqual(refused, true, "a reference with such a name is still checked for an expression")
        }
    }

    static func testBranchesThatLookAlikeStayApart() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            // Names go straight into git's files: one given to a program as an argument is rewritten on the way.
            func write(_ text: String, _ path: String) throws { try text.write(to: repositoryURL.appendingPathComponent(".git/\(path)"), atomically: true, encoding: .utf8) }
            func commit(_ name: String, day: Int) throws -> String {
                try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", "."])
                try runGit(in: repositoryURL, ["commit", "-m", name], environment: ["GIT_COMMITTER_DATE": "2026-01-0\(day)T12:00:00Z"])
                return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"])
            }
            let start = try commit("start", day: 1)
            let later = try commit("later", day: 2)
            try runGit(in: repositoryURL, ["switch", "--detach", start])
            let work = try commit("work", day: 3)
            try runGit(in: repositoryURL, ["switch", "--detach", start])
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            let config = try String(contentsOf: repositoryURL.appendingPathComponent(".git/config"), encoding: .utf8)
            try write(config + "[branch \"\(composed)\"]\n\tremote = origin\n\tmerge = refs/heads/main\n", "config")
            // Packed, as a clone brings them: a Mac's disk takes the two names for one file.
            try FileManager.default.removeItem(at: repositoryURL.appendingPathComponent(".git/refs/heads/main"))
            try write([
                "\(start) refs/heads/\(composed)", "\(work) refs/heads/\(decomposed)", "\(later) refs/heads/main",
                "\(start) refs/remotes/origin/\(composed)", "\(work) refs/remotes/origin/\(decomposed)", "\(later) refs/remotes/origin/main"
            ].map { $0 + "\n" }.joined(), "packed-refs")
            try write("ref: refs/heads/\(decomposed)\n", "HEAD")
            try runGit(in: repositoryURL, ["reset", "--hard"])
            try "edit\n".write(to: repositoryURL.appendingPathComponent("start.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["stash"])
            try write("ref: refs/heads/\(composed)\n", "HEAD")
            try runGit(in: repositoryURL, ["reset", "--hard"])

            let inspector = RepositoryInspector()
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            try expectEqual(
                snapshot.branches.map { "\(spelled($0.name)): \($0.unmergedCommits) unmerged, \($0.hasWorktree ? "checked out" : "not checked out")" },
                ["e<301>: 1 unmerged, not checked out", "main: 0 unmerged, not checked out", "<e9>: 0 unmerged, checked out"], "each branch has its own work"
            )
            try expectEqual(snapshot.behind, 1, "the repository is as far behind as the branch it is on")
            try expectEqual(snapshot.worktrees.map(\.behind), [1], "and so is its worktree")
            try expectEqual(snapshot.lastActivity, ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"), "which was last active at that branch's commit")
            func places(_ snapshot: RepositorySnapshot) -> [String] {
                snapshot.places.map { "\($0.branchName.map(spelled) ?? "none"): \($0.pieces.map { "\($0.kind)" }.joined(separator: ", "))\($0.isKept ? ", kept" : "")" }
            }
            try expectEqual(places(snapshot), ["<e9>: ", "e<301>: unmerged, stash"], "work is listed under the branch it is on")

            let mark = KeptBranch(repository: repositoryURL, branch: decomposed, tip: work)
            try expectEqual(places(snapshot.keeping([mark])), ["<e9>: ", "e<301>: stash, kept"], "keeping one does not keep the other")
            try expectEqual(mark.lapses(in: snapshot), false, "and where the other is does not end it")
            try expectEqual(Set([mark, KeptBranch(repository: repositoryURL, branch: composed, tip: work)]).count, 2, "both can be kept")
            let history = try inspector.repositoryHistory(in: repositoryURL)
            try expectEqual(CommitGraph.ownCommits(from: work, base: "refs/heads/\(composed)", in: history), [work], "one's commits are not the other's")

            try FileManager.default.createDirectory(at: repositoryURL.appendingPathComponent(".git/refs/remotes/origin"), withIntermediateDirectories: true)
            try write("ref: refs/remotes/origin/\(composed)\n", "refs/remotes/origin/HEAD")
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).branches.filter(\.isBase).map { spelled($0.name) }, ["<e9>"], "only one is the server's default")
        }
    }

    static func testFilesThatLookAlikeStayApart() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            let objectURL = rootURL.appendingPathComponent("object")
            func object(_ type: String, _ data: Data) throws -> String {
                try data.write(to: objectURL)
                return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["hash-object", "-t", type, "-w", objectURL.path])
            }
            let blob = try object("blob", Data("text\n".utf8))
            let hash = Data(stride(from: 0, to: blob.count, by: 2).map { UInt8(blob.dropFirst($0).prefix(2), radix: 16)! })
            /// Straight from a tree, its files in git's order: a Mac's disk cannot hold both.
            func commit(_ files: [String], on parent: String?, _ subject: String) throws -> String {
                let tree = try object("tree", files.reduce(into: Data()) { $0 += Data("100644 \($1).txt\0".utf8) + hash })
                return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["commit-tree", tree, "-m", subject] + (parent.map { ["-p", $0] } ?? []))
            }
            let start = try commit(["start"], on: nil, "Start")
            let attempt = try commit([decomposed, "start"], on: start, "Attempt")
            let main = try commit(["start", composed], on: start, "Another file")
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            for (name, commit) in [("main", main), ("attempt", attempt)] {
                try runGit(in: repositoryURL, ["update-ref", "refs/heads/\(name)", commit])
                try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(name)", commit])
            }
            let inspector = RepositoryInspector()
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).branches.map { "\($0.name) \($0.unmergedCommits)" }, ["attempt 1", "main 0"], "a file main got does not pass for the branch's")

            let both = try commit([decomposed, "start", composed], on: nil, "Both")
            let files = try inspector.changedFiles(in: repositoryURL, commit: inspector.history(in: repositoryURL, revisions: [both])[0])
            try expectEqual(files.map { spelled($0.path) }, ["e<301>.txt", "start.txt", "<e9>.txt"], "a commit lists both files")
            try expectEqual(files[0] == files[2], false, "and picking one does not pick the other")
        }
    }

    /// A name with every character past ASCII written as its number, since two names that look alike are equal as text.
    private static func spelled(_ name: String) -> String {
        name.unicodeScalars.map { $0.isASCII ? String($0) : "<\(String($0.value, radix: 16))>" }.joined()
    }
}
