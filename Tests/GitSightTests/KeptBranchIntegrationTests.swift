import Foundation
import GitSightCore

/// The owner keeps some branches on purpose, as a record of an attempt. git cannot tell those from dropped ones,
/// so the app remembers a mark per branch: while the branch points at the marked commit, its unmerged or merged
/// work is kept and counts for nothing. Nothing else on the branch is hidden.
enum KeptBranchIntegrationTests {
    /// Kept work weighs nothing, leads nothing and leaves the repository clean, while the kept branch stays listed
    /// with the work it keeps. Removing the marks brings everything back as it was.
    static func testKeptWorkCountsForNothing() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("attempt-a.txt", days: 20, in: repositoryURL)
        try commit("attempt-b.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "attempt"])
        try runGit(in: repositoryURL, ["checkout", "-b", "done", "main"])
        try commit("done.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "done"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--ff-only", "done"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])

        let now = Date()
        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.lead(now: now)?.kind, .unmerged, "unmerged work left for 20 days leads before it is kept")
        try expectEqual(snapshot.severity, .warning, "and the repository reads as abandoned")

        let marks: Set<KeptBranch> = try Set(["attempt", "done"].map { name in
            KeptBranch(repository: repositoryURL, branch: name, tip: try tip(of: name, in: repositoryURL))
        })
        let kept = snapshot.keeping(marks)
        try expectEqual(kept.weight(now: now), 0, "kept branches weigh nothing")
        try expectEqual(kept.lead(now: now), nil, "and lead nothing")
        try expectEqual(kept.severity, .clean, "a repository whose only findings are kept branches reads as clean")
        try expectEqual(
            kept.places.map { place in
                "\(place.branchName ?? "-"): " + place.pieces.map { "\($0.kind)" }.joined(separator: ", ")
                    + (place.kept.map { " kept \($0.kind) \($0.amount)" } ?? "")
            },
            ["main: ", "attempt:  kept unmerged 2", "done:  kept leftover 1"],
            "a kept branch stays listed, with the work it keeps apart from the work that counts"
        )

        try expectEqual(snapshot.unfinishedBranches.map(\.name) + snapshot.leftoverBranches.map(\.name), ["attempt", "done"], "unmerged and merged branches are listed")
        try expectEqual(kept.unfinishedBranches.map(\.name) + kept.leftoverBranches.map(\.name), [], "until they are kept")

        let elsewhere = Set(marks.map { KeptBranch(repository: fixture.root.appendingPathComponent("other"), branch: $0.branch, tip: $0.tip) })
        try expectEqual(snapshot.keeping(elsewhere).weight(now: now), snapshot.weight(now: now), "a mark on another repository's branch of the same name keeps nothing here")
        try expectEqual(kept.keeping([]), snapshot, "removing the marks brings the repository back as it was")
    }

    /// Whether a repository has anything to show does not hang on its weight: a stash that holds no files weighs
    /// nothing and is still there to look at, while work the owner keeps is not a finding.
    static func testFindingsDoNotHangOnWeight() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try "staged\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try "readme.txt\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-20 * 86_400))
        try runGit(in: repositoryURL, ["stash", "push", "-m", "empty"], environment: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date])

        let now = Date()
        let stashed = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(stashed.weight(now: now), 0, "a stash with no files weighs nothing")
        try expectEqual(stashed.hasFindings, true, "and is still a finding")
        try expectEqual(stashed.lead(now: now).map { "\($0.kind) \($0.verdict(now: now))" }, "stash abandoned", "with a verdict, and it leads")

        try runGit(in: repositoryURL, ["stash", "drop"])
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("attempt.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "attempt"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        let unkept = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(unkept.hasFindings, true, "an unmerged branch is a finding")
        let kept = unkept.keeping([KeptBranch(repository: repositoryURL, branch: "attempt", tip: try tip(of: "attempt", in: repositoryURL))])
        try expectEqual(kept.hasFindings, false, "a repository whose only findings are kept has none")
    }

    /// A mark keeps only the branch's unmerged or merged work: uncommitted files in its worktree, stashes made on it
    /// and commits only on this Mac go on counting, and a branch with such commits keeps nothing. The task for that
    /// other work never offers to delete the kept branch.
    static func testKeepingHidesNothingElse() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let treeURL = fixture.root.appendingPathComponent("tried-tree")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "tried", treeURL.path, "main"])
        try commit("tried.txt", days: 20, in: treeURL)
        try runGit(in: treeURL, ["push", "-u", "origin", "tried"])
        try "aside\n".write(to: treeURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: treeURL, ["stash", "push", "-m", "aside"])
        try "editing\n".write(to: treeURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["branch", "local", "main"])
        try runGit(in: repositoryURL, ["checkout", "local"])
        try commit("local.txt", days: 40, in: repositoryURL)
        try runGit(in: repositoryURL, ["checkout", "main"])

        let now = Date()
        let marks: Set<KeptBranch> = try Set(["tried", "local"].map { name in
            KeptBranch(repository: repositoryURL, branch: name, tip: try tip(of: name, in: repositoryURL))
        })
        let kept = try RepositoryInspector().inspect(repositoryAt: repositoryURL).keeping(marks)
        try expectEqual(
            kept.places.map { place in
                "\(place.branchName ?? "-"): " + place.pieces.map { "\($0.kind) \($0.amount)" }.joined(separator: ", ")
                    + (place.kept.map { " kept \($0.kind) \($0.amount)" } ?? "")
            },
            ["main: ", "tried: uncommitted 1, stash 1 kept unmerged 1", "local: unpushed 1"],
            "the kept branch's worktree keeps its uncommitted files and stash; commits only on this Mac are never kept"
        )
        try expectEqual(kept.severity, .critical, "commits only on this Mac left for 40 days are forgotten, marked or not")
        try expectEqual(kept.lead(now: now)?.kind, .unpushed, "and they lead")
        try expectEqual(
            kept.places.first { $0.branchName == "tried" }.map { AgentTask.place($0, in: kept).contains("git branch -d") }, false,
            "the kept branch's own task, for its other work, never offers to delete it"
        )
    }

    /// A place is kept when its branch is, whether or not the mark sets any work aside: a merged branch inside the
    /// cleanup lag, one checked out in the main worktree, a second worktree on the same branch. A branch whose commits
    /// are now only on this Mac is not kept, and its mark ends: the state the owner kept is gone.
    static func testKeptFollowsTheMark() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["checkout", "-b", "spike"])
        try commit("spike.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "spike"])
        try runGit(in: repositoryURL, ["checkout", "-b", "fresh", "main"])
        try commit("fresh.txt", days: 0, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "fresh"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--ff-only", "fresh"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("attempt.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "attempt"])
        try runGit(in: repositoryURL, ["push", "origin", "attempt:main"])
        try runGit(in: repositoryURL, ["branch", "-f", "main", "attempt"])
        try runGit(in: repositoryURL, ["worktree", "add", "-f", fixture.root.appendingPathComponent("second").path, "attempt"])
        let marks: Set<KeptBranch> = try Set(["spike", "fresh", "attempt"].map { name in
            KeptBranch(repository: repositoryURL, branch: name, tip: try tip(of: name, in: repositoryURL))
        })

        let inspector = RepositoryInspector()
        func places() throws -> [String] {
            try inspector.inspect(repositoryAt: repositoryURL).keeping(marks).places.map { place in
                "\(place.branchName ?? "-"):" + place.pieces.map { " \($0.kind) \($0.amount)" }.joined()
                    + (place.isKept ? " kept" : "") + (place.kept.map { " (\($0.kind))" } ?? "")
            }
        }
        try expectEqual(
            try places(),
            ["attempt: kept", "attempt: kept", "fresh: kept", "spike: kept (unmerged)"],
            "the branch merged but in use, its second worktree and a branch merged just now are kept with nothing set aside"
        )

        try runGit(in: repositoryURL, ["update-ref", "-d", "refs/remotes/origin/spike"])
        let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
        try expectEqual(marks.filter { $0.lapses(in: snapshot) }.map(\.branch), ["spike"], "a branch whose commits are now only on this Mac ends its mark")
        try expectEqual(snapshot.keeping(marks).keptBranches, ["attempt", "fresh"], "and is not kept")
        try expectEqual(try places().last, "spike: unpushed 1", "and its commits count")
    }

    /// A mark holds while the branch points at the commit it was marked at: deleted and made again there, or moved
    /// and reset back, it is the commit the owner decided about. A read that shows the branch at another commit ends
    /// the mark; a read without the branch does not.
    static func testMarkHoldsWhileTheBranchIsAtItsCommit() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("attempt-a.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "attempt"])
        let marked = try tip(of: "attempt", in: repositoryURL)
        let mark = KeptBranch(repository: repositoryURL, branch: "attempt", tip: marked)
        let inspector = RepositoryInspector()
        func attempt() throws -> String {
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            let place = snapshot.keeping([mark]).places.first { $0.branchName == "attempt" }
            let parts = (place?.pieces.map { "\($0.kind) \($0.amount)" } ?? []) + (place?.kept.map { ["kept \($0.kind) \($0.amount)"] } ?? [])
            return (parts + (mark.lapses(in: snapshot) ? ["lapsed"] : [])).joined(separator: ", ")
        }
        try expectEqual(try attempt(), "kept unmerged 1", "the branch at the marked commit is kept")

        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "attempt"])
        try expectEqual(try attempt(), "", "a read without the branch keeps nothing and does not end the mark")
        try runGit(in: repositoryURL, ["branch", "attempt", marked])
        try expectEqual(try attempt(), "kept unmerged 1", "made again at the marked commit, the branch is kept")

        try runGit(in: repositoryURL, ["checkout", "attempt"])
        try commit("attempt-b.txt", days: 0, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "origin", "attempt"])
        try expectEqual(try attempt(), "unmerged 2, lapsed", "a new commit ends the mark")
        try runGit(in: repositoryURL, ["reset", "--hard", marked])
        try runGit(in: repositoryURL, ["push", "--force", "origin", "attempt"])
        try expectEqual(try attempt(), "kept unmerged 1", "reset back to the marked commit, the branch is kept again")

        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "attempt"])
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("again.txt", days: 0, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "--force", "origin", "attempt"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try expectEqual(try attempt(), "unmerged 1, lapsed", "a branch of the same name at another commit is not the one kept")
        let elsewhere = KeptBranch(repository: fixture.root.appendingPathComponent("other"), branch: "attempt", tip: marked)
        try expectEqual(elsewhere.lapses(in: try inspector.inspect(repositoryAt: repositoryURL)), false, "a mark on another repository's branch of that name does not end here")
    }

    /// A repository reached through a symbolic link is the same repository: a mark made through one path holds through the other.
    static func testMarkFollowsTheRepositoryNotItsPath() throws {
        let fixture = try makeRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let linkURL = fixture.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: repositoryURL)
        try runGit(in: repositoryURL, ["checkout", "-b", "attempt"])
        try commit("attempt.txt", days: 20, in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "attempt"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        let tip = try tip(of: "attempt", in: repositoryURL)

        let inspector = RepositoryInspector()
        let viaLink = try inspector.inspect(repositoryAt: linkURL)
        let viaRepository = try inspector.inspect(repositoryAt: repositoryURL)
        let markedViaLink = KeptBranch(repository: viaLink.path, branch: "attempt", tip: tip)
        let markedViaRepository = KeptBranch(repository: viaRepository.path, branch: "attempt", tip: tip)
        try expectEqual(markedViaLink, markedViaRepository, "a mark made through a link is the same mark")
        try expectEqual(viaRepository.keeping([markedViaLink]).keptBranches, ["attempt"], "a mark made through a link holds in the repository")
        try expectEqual(viaLink.keeping([markedViaRepository]).keptBranches, ["attempt"], "and the other way round")
    }

    /// Stored marks are read whatever was stored: an entry this version cannot read, a number or a string among
    /// them, is skipped and loses no other, and a value that is no list of entries reads as no marks.
    static func testStoredMarksReadWhateverWasStored() throws {
        let mark = KeptBranch(repository: URL(fileURLWithPath: "/tmp/repository"), branch: "attempt", tip: "0123abcd")
        let entry = String(decoding: try JSONEncoder().encode(mark), as: UTF8.self)
        let stored = { (json: String) in KeptBranch.stored(in: Data(json.utf8)) }
        try expectEqual(
            stored("[7, \(entry), \"attempt\", null, true, {\"branch\": \"attempt\"}, [\(entry)]]"), [mark],
            "the one entry that reads is kept, the rest skipped"
        )
        for value in ["7", "\"attempt\"", "null", "{\"branch\": \"attempt\"}", "not json", ""] {
            try expectEqual(stored(value), [], "a stored \(value.debugDescription) reads as no marks")
        }
    }

    private static func tip(of branch: String, in repositoryURL: URL) throws -> String {
        try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "refs/heads/\(branch)"])
    }

    private static func commit(_ file: String, days: Double, in directoryURL: URL) throws {
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400))
        try "\(file)\n".write(to: directoryURL.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try runGit(in: directoryURL, ["add", file])
        try runGit(in: directoryURL, ["commit", "-m", "Add \(file)"], environment: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date])
    }

    /// A repository with a server, its main pushed, its history 40 days old.
    private static func makeRepository() throws -> (root: URL, repository: URL) {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try commit("readme.txt", days: 40, in: repositoryURL)
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        return (rootURL, repositoryURL)
    }
}
