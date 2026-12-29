import Foundation
import GitSightCore

enum CommitTopologyIntegrationTests {
    /// "Copy Message" takes the message as it was written, where the graph shows one line of it.
    static func testACommitsMessageIsReadWhole() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "-b", "main"])
        try runGit(in: rootURL, ["config", "user.name", "Test User"])
        try runGit(in: rootURL, ["config", "user.email", "test@example.com"])
        let message = "fix: the subject\nruns on here\n\nWhy, with an accent: é.\n\n- one\n- two"
        try runGit(in: rootURL, ["commit", "--allow-empty", "-m", message])
        try runGit(in: rootURL, ["commit", "--allow-empty", "-m", "Later"])

        let inspector = RepositoryInspector()
        let commit = try inspector.history(of: ["HEAD"], in: rootURL)[1]
        try expectEqual(try inspector.message(of: commit, in: rootURL), message, "the message without git's closing newline")
    }

    static func testMergeCommitHasStableParentEdgesAndDistinctRails() throws {
        let fileManager = FileManager.default
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let repositoryURL = projectRoot
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("GitSightTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])

        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["branch", "feature"])
        try "main\n".write(to: repositoryURL.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "main.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Main advance"])
        try runGit(in: repositoryURL, ["checkout", "feature"])
        try "feature\n".write(to: repositoryURL.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "feature.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Feature work"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "feature", "-m", "Merge feature"])

        let inspector = RepositoryInspector()
        let history = try inspector.history(in: repositoryURL, revisions: ["refs/heads/main"])
        let repeatedHistory = try inspector.history(in: repositoryURL, revisions: ["refs/heads/main"])
        let merge = history.first { $0.subject == "Merge feature" }
        let mainCommit = history.first { $0.subject == "Main advance" }
        let featureCommit = history.first { $0.subject == "Feature work" }

        try expectEqual(merge?.parents.count, 2, "merge commit reports both parents")
        try expectEqual(merge?.parents[0], mainCommit?.fullHash, "first parent remains on main")
        try expectEqual(merge?.parents[1], featureCommit?.fullHash, "second parent remains on feature")
        let dots = self.dots(history)
        try expectEqual(merge.flatMap { dots[$0.fullHash] }, 0, "first tip starts on the first graph rail")
        try expectEqual(mainCommit.flatMap { dots[$0.fullHash] } == featureCommit.flatMap { dots[$0.fullHash] }, false, "parallel parents occupy distinct graph rails")
        try expectEqual(repeatedHistory, history, "commit rails remain stable across inspection")
        let mergeFiles = try inspector.changedFiles(in: repositoryURL, commit: merge!)
        try expectEqual(mergeFiles.map(\.path), ["feature.txt"], "expanding a merge shows changes against its first parent")
    }

    static func testIndependentLaneSurvivesInterleavedMergeParents() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])

        func commit(_ file: String, _ subject: String, _ date: String) throws {
            try "\(subject)\n".write(to: repositoryURL.appendingPathComponent(file), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", file])
            try runGit(in: repositoryURL, ["commit", "-m", subject], environment: [
                "GIT_AUTHOR_DATE": date,
                "GIT_COMMITTER_DATE": date
            ])
        }

        try commit("root", "Initial", "2026-01-01T00:00:00Z")
        try runGit(in: repositoryURL, ["branch", "side"])
        try commit("main", "Main advance", "2026-01-02T00:00:00Z")
        try runGit(in: repositoryURL, ["checkout", "side"])
        try commit("side", "Side work", "2026-01-03T00:00:00Z")
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "side", "-m", "Merge side"], environment: [
            "GIT_AUTHOR_DATE": "2026-01-04T00:00:00Z",
            "GIT_COMMITTER_DATE": "2026-01-04T00:00:00Z"
        ])

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["refs/heads/main"])
        try expectEqual(
            history.map(\.subject),
            ["Merge side", "Side work", "Main advance", "Initial"],
            "fixture has interleaved merge parents"
        )
        let side = history.first { $0.subject == "Side work" }
        let main = history.first { $0.subject == "Main advance" }
        let base = history.first { $0.subject == "Initial" }
        let dots = self.dots(history)
        try expectEqual(side.flatMap { dots[$0.fullHash] }, 1, "second merge parent starts on lane 1")
        try expectEqual(main.flatMap { dots[$0.fullHash] }, 0, "first merge parent remains on lane 0")
        try expectEqual(base.flatMap { dots[$0.fullHash] }, main.flatMap { dots[$0.fullHash] }, "the shared root continues the first-parent line, and the side line joins it")
    }

    /// Two branches merged into main, A last: A's line ends at Y while B's line runs on below it to X.
    private static func twoMergedBranches() throws -> [CommitSnapshot] {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        let emptyTree = try gitOutput(in: repositoryURL, ["hash-object", "-t", "tree", "/dev/null"])
        func commit(_ subject: String, day: Int, _ parents: String...) throws -> String {
            let date = "2026-01-0\(day)T00:00:00Z"
            return try gitOutput(in: repositoryURL, ["commit-tree", emptyTree, "-m", subject] + parents.flatMap { ["-p", $0] }, environment: [
                "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "t@example.com",
                "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date
            ])
        }
        let r = try commit("R", day: 1)
        let x = try commit("X", day: 2, r)
        let y = try commit("Y", day: 3, x)
        let b = try commit("B", day: 4, x)
        let m2 = try commit("Merge B", day: 5, y, b)
        let a = try commit("A", day: 6, y)
        let m1 = try commit("Merge A", day: 7, m2, a)
        let history = try RepositoryInspector().history(in: repositoryURL, revisions: [m1])
        try expectEqual(history.map(\.subject), ["Merge A", "A", "Merge B", "B", "Y", "X", "R"], "fixture lists the merged branches in this order")
        return history
    }

    static func testEndedLineLetsTheOthersMoveLeft() throws {
        let history = try twoMergedBranches()
        let rows = CommitGraph.rows(history, color: { _ in nil }, fresh: { 0 })
        try expectEqual(rows.count, history.count, "every commit gets a row")
        try expectEqual(rows[3].dot, 2, "B sits right of main and of A's line")
        try expectEqual(rows[4].output.map(\.target), [history[5].fullHash, history[5].fullHash], "where A's line ends at Y, two lines go on to X and no gap is left")
        try expectEqual(rows[4].next, [nil, nil, 1], "B's line moves left into the place A's line left")
    }

    static func testLinesKeepTheColorOfTheCommitThatStartedThem() throws {
        let history = try twoMergedBranches()
        var next = 0
        let rows = CommitGraph.rows(history, color: { $0.subject == "Merge A" ? "head" : nil }, fresh: {
            defer { next += 1 }
            return "c\(next)"
        })
        try expectEqual(rows.map(\.color), ["head", "c0", "head", "c1", "head", "head", "head"],
                        "main keeps its color down its first parents, and each merged branch gets a color of its own")
    }

    static func testHistoryEndsWhereWorkLeftTheServer() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        for subject in ["Older", "Pushed"] {
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", subject])
        }
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        for subject in ["Local one", "Local two"] {
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", subject])
        }

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["refs/heads/feature", "--not", "--remotes"])
        try expectEqual(history.map(\.subject), ["Local two", "Local one", "Pushed"], "history shows unsaved commits and stops at the commit the server has")
        try expectEqual(history.map(\.isBoundary), [false, false, true], "the commit the server has is marked as the fork point")
    }

    static func testCutOffHistoryDoesNotClaimTheServerHasIt() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Pushed"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        for index in 1...305 {
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Local \(index)"])
        }

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["refs/heads/feature", "--not", "--remotes"])
        try expectEqual(history.first?.subject, "Local 305", "long history starts at the branch tip")
        try expectEqual(history.filter(\.isBoundary).map(\.subject), [], "a commit cut off by the history limit is not shown as the one the server has")
    }

    static func testHistoryReadsFurtherWhenAskedForMore() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        for index in 1...5 {
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Commit \(index)"])
        }

        let inspector = RepositoryInspector()
        try expectEqual(try inspector.history(of: ["HEAD"], in: repositoryURL, limit: 2).map(\.subject), ["Commit 5", "Commit 4"], "a history stops at its limit")
        try expectEqual(try inspector.history(of: ["HEAD"], in: repositoryURL, limit: 4).map(\.subject), ["Commit 5", "Commit 4", "Commit 3", "Commit 2"], "a larger limit reads further back")
        try expectEqual(try inspector.repositoryHistory(in: repositoryURL, limit: 3).count, 3, "the whole repository's graph reads as far as asked")
    }

    /// Twelve branches stacked on each other, each with main merged into it, that land on main together.
    static func testBranchesThatMergedMainAreDrawnBesideItByDate() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        let emptyTree = try gitOutput(in: repositoryURL, ["hash-object", "-t", "tree", "/dev/null"])
        // The rows show when a commit was made; when its change was first written, as after a rebase, does not order them.
        func commit(_ subject: String, minute: Int, _ parents: String...) throws -> String {
            try gitOutput(in: repositoryURL, ["commit-tree", emptyTree, "-m", subject] + parents.flatMap { ["-p", $0] }, environment: [
                "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "t@example.com",
                "GIT_AUTHOR_DATE": "\(1_800_000_000 - minute * 60) +0000", "GIT_COMMITTER_DATE": "\(1_800_000_000 + minute * 60) +0000"
            ])
        }
        var main = try commit("Main 0", minute: 0)
        var branch = main
        var expected = ["Main 0"]
        for index in 1...12 {
            // Main's sixth was made on a computer whose clock ran ahead of the merge on top of it.
            main = try commit("Main \(index)", minute: index * 10 + (index == 6 ? 5 : 0), main)
            let work = try commit("Work \(index)", minute: index * 10 + 1, branch)
            branch = try commit("Merge main \(index)", minute: index * 10 + 2, work, main)
            let below = ["Work \(index)", "Main \(index)"]
            expected = ["Merge main \(index)"] + (index == 6 ? below.reversed() : below) + expected
        }
        // Main moves on once more before the branches land on it.
        main = try commit("Main 13", minute: 130, main)
        let land = try commit("Land", minute: 131, main, branch)
        expected = ["Land", "Main 13"] + expected

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: [land])
        let widest = CommitGraph.rows(history, color: { _ in nil }, fresh: { 0 }).map(\.output.count).max() ?? 0
        try expectEqual(widest <= 4, true, "main and the branches run side by side in a handful of lines, not one per branch (\(widest) lines)")
        try expectEqual(history.map(\.subject), expected, "commits come newest first by the date they show, each above its parents")

        // Two more branches committed in the same second; pages end between them and around the clock that ran ahead.
        let tips = try ["Left", "Right"].map { try commit($0, minute: 140, land) }
        let whole = try RepositoryInspector().history(in: repositoryURL, revisions: tips).map(\.subject)
        for limit in [1, 2, 23, 24, 25] {
            let page = try RepositoryInspector().history(in: repositoryURL, revisions: tips, limit: limit)
            try expectEqual(page.map(\.subject), Array(whole.prefix(limit)), "reading further back adds rows below and moves none")
        }
    }

    /// Main is five commits ahead of the server, and a topic branch has main as the server has it merged in.
    static func testOwnCommitsStayTheSameAsMoreHistoryLoads() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        let emptyTree = try gitOutput(in: repositoryURL, ["hash-object", "-t", "tree", "/dev/null"])
        func commit(_ subject: String, minute: Int, _ parents: [String]) throws -> String {
            let date = "\(1_800_000_000 + minute * 60) +0000"
            return try gitOutput(in: repositoryURL, ["commit-tree", emptyTree, "-m", subject] + parents.flatMap { ["-p", $0] }, environment: [
                "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "t@example.com",
                "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date
            ])
        }
        var main: [String] = []
        for index in 1...8 { main.append(try commit("Main \(index)", minute: index, main.suffix(1))) }
        let work = try commit("Topic work", minute: 20, [main[1]])
        let topic = try commit("Merge main", minute: 21, [work, main[2]])
        try runGit(in: repositoryURL, ["update-ref", "refs/heads/main", main[7]])
        try runGit(in: repositoryURL, ["update-ref", "refs/heads/topic", topic])
        try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/main", main[2]])

        func own(_ tip: String, base: String = "refs/remotes/origin/main", limit: Int) throws -> [String] {
            let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["--branches", "--remotes"], limit: limit)
            let subjects = Dictionary(uniqueKeysWithValues: history.map { ($0.fullHash, $0.subject) })
            return CommitGraph.ownCommits(from: tip, base: base, in: history).compactMap { subjects[$0] }
        }
        try expectEqual(try own(main[7], limit: 100), ["Main 8", "Main 7", "Main 6", "Main 5", "Main 4"], "main's own commits are the ones its copy on the server lacks")
        try expectEqual(try own(main[7], limit: 5), ["Main 8", "Main 7", "Main 6"], "they are the same on a first page that ends above the server's copy")
        try expectEqual(try own(topic, limit: 100), ["Merge main", "Topic work"], "a branch's own commits end where it left the base, past the merges of the base into it")
        try expectEqual(try own(topic, base: "refs/heads/main", limit: 100), ["Merge main", "Topic work"], "without a server the local base ends them")
    }

    static func testHistoryReadsRevisionsShadowedByFileNames() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Pushed"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "--detach"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Detached work"])
        try "not a revision\n".write(to: repositoryURL.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)

        let history = try RepositoryInspector().history(
            in: repositoryURL,
            revisions: ["HEAD", "--not", "--remotes", "--branches", "--tags"]
        )
        try expectEqual(history.map(\.subject), ["Detached work", "Pushed"], "a file named HEAD in the worktree does not hide the history")
    }

    static func testParentLinesCrossNoOtherCommit() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ subject: String) throws {
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", subject])
        }

        // The everyday shape: main is merged into a feature, then the feature into main.
        try commit("c0")
        try commit("c1")
        try runGit(in: repositoryURL, ["branch", "feature"])
        try commit("c2")
        try runGit(in: repositoryURL, ["checkout", "feature"])
        try commit("c4")
        try runGit(in: repositoryURL, ["merge", "--no-ff", "main", "-m", "c5"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try commit("c3")
        try runGit(in: repositoryURL, ["merge", "--no-ff", "feature", "-m", "c6"])

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["refs/heads/main"])
        try expectEqual(crossings(in: history), [], "a line to a parent passes no other commit's dot")
    }

    static func testRandomHistoriesDrawWithoutCrossings() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        let emptyTree = try gitOutput(in: repositoryURL, ["hash-object", "-t", "tree", "/dev/null"])

        // A fixed seed keeps the histories the same on every run.
        var seed: UInt64 = 0x5EED
        func random(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var found: [String] = []
        for shape in 0..<40 {
            var commits: [String] = []
            for index in 0..<16 {
                var parents: [String] = []
                // Now and then a second root, as an orphan branch like gh-pages starts one.
                if !commits.isEmpty, random(12) > 0 {
                    // Mostly continue a recent line, sometimes fork from older work, sometimes merge.
                    parents.append(commits[commits.count - 1 - random(min(3, commits.count))])
                    if commits.count > 2, random(10) < 4 {
                        let other = commits[random(commits.count)]
                        if other != parents[0] { parents.append(other) }
                    }
                }
                commits.append(try gitOutput(
                    in: repositoryURL,
                    ["commit-tree", emptyTree, "-m", "s\(shape)c\(index)"] + parents.flatMap { ["-p", $0] },
                    environment: ["GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "t@example.com"]
                ))
            }
            let history = try RepositoryInspector().history(in: repositoryURL, revisions: commits)
            found += crossings(in: history)
        }
        try expectEqual(found, [], "lines in forty generated histories pass no other commit's dot")
    }

    private static func dots(_ history: [CommitSnapshot]) -> [String: Int] {
        let rows = CommitGraph.rows(history, color: { _ in nil }, fresh: { 0 })
        return Dictionary(zip(history.map(\.fullHash), rows.map(\.dot))) { first, _ in first }
    }

    /// Ways a row could mislead: a parent without its line, a line running through a dot,
    /// or a commit no line comes for sitting anywhere but right of every line, away from its subject.
    private static func crossings(in history: [CommitSnapshot]) -> [String] {
        let rows = CommitGraph.rows(history, color: { _ in nil }, fresh: { 0 })
        guard rows.count == history.count else { return ["\(rows.count) rows for \(history.count) commits"] }
        var crossings: [String] = []
        for (commit, row) in zip(history, rows) {
            if row.parents.map({ row.output[$0].target }) != commit.parents {
                crossings.append("\(commit.subject) has no line for some parents")
            }
            for (from, to) in row.next.enumerated() {
                guard let to else { continue }
                // Under a commit with no parents its lane is free, and a line may bend into it below the dot.
                let free = commit.parents.isEmpty && to == row.dot
                if !free, (min(from, to)...max(from, to)).contains(row.dot) {
                    crossings.append("a line passes through \(commit.subject)")
                }
            }
            if !row.input.contains(where: { $0.target == commit.fullHash }), row.dot != row.input.count {
                crossings.append("\(commit.subject) starts away from the right edge")
            }
        }
        return crossings
    }

    static func gitOutput(in repositoryURL: URL, _ arguments: [String], environment: [String: String] = [:]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryURL.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NSError(domain: "gitOutput", code: Int(process.terminationStatus)) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func testCommitsNameTheirBranchesAndTags() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Released"])
        try runGit(in: repositoryURL, ["tag", "v1.0"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Feature"])
        try "draft\n".write(to: repositoryURL.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["stash", "push", "--include-untracked", "-m", "parked"])
        // A branch named like a remote's branch is still a local branch.
        try runGit(in: repositoryURL, ["branch", "origin/look-alike", "main"])
        // git separates decorations with ", ", and a branch name may hold a comma.
        try runGit(in: repositoryURL, ["branch", "fix,typo", "main"])

        let history = try RepositoryInspector().history(in: repositoryURL, revisions: ["--all"])
        try expectEqual(Set(history.first { $0.subject == "Feature" }?.refs ?? []), [CommitRef(kind: .branch, name: "feature", isHead: true)], "the checked-out branch is marked as HEAD")
        try expectEqual(
            Set(history.first { $0.subject == "Released" }?.refs ?? []),
            [
                CommitRef(kind: .branch, name: "main"),
                CommitRef(kind: .branch, name: "origin/look-alike"),
                CommitRef(kind: .branch, name: "fix,typo"),
                CommitRef(kind: .remoteBranch, name: "origin/main"),
                CommitRef(kind: .tag, name: "v1.0")
            ],
            "local branches, remote branches and tags are told apart by their full names"
        )
        try expectEqual(history.first { $0.subject == "On feature: parked" }?.refs, [], "a stash is not a branch")

        try runGit(in: repositoryURL, ["checkout", "--detach", "main"])
        let detached = try RepositoryInspector().history(in: repositoryURL, revisions: ["--all"])
        try expectEqual(detached.first { $0.subject == "Released" }?.refs.filter { $0.kind == .head }, [CommitRef(kind: .head, name: "HEAD", isHead: true)], "a detached HEAD is named on its commit")
    }

    static func testRepositoryHistoryShowsEveryBranchAndWhatIsNotOnTheServer() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Pushed"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        // A colleague's branch that exists only on the server.
        try runGit(in: repositoryURL, ["checkout", "-b", "colleague"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Colleague"])
        try runGit(in: repositoryURL, ["push", "origin", "colleague"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "colleague"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Local feature"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        let worktreeURL = rootURL.appendingPathComponent("agent-worktree")
        try runGit(in: repositoryURL, ["worktree", "add", "--detach", worktreeURL.path])
        try runGit(in: worktreeURL, ["commit", "--allow-empty", "-m", "Agent work"])
        try "draft\n".write(to: repositoryURL.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["stash", "push", "--include-untracked", "-m", "parked"])

        let history = try RepositoryInspector().repositoryHistory(in: repositoryURL)
        try expectEqual(Set(history.map(\.subject)), ["Pushed", "Colleague", "Local feature", "Agent work"], "every branch, remote branch and worktree is in the graph, and stashes are not")
        try expectEqual(
            Set(history.filter(\.isUnpushed).map(\.subject)),
            ["Local feature", "Agent work"],
            "commits on no remote branch are marked, including a detached worktree's"
        )
        try expectEqual(
            history.first { $0.subject == "Agent work" }?.refs,
            [CommitRef(kind: .worktree, name: "agent-worktree")],
            "a detached worktree is named on its commit"
        )
        try expectEqual(history.filter(\.isBoundary), [], "a whole repository has no range to stop at")

        try runGit(in: repositoryURL, ["checkout", "--detach", "main"])
        let detachedMain = try RepositoryInspector().repositoryHistory(in: repositoryURL).first { $0.subject == "Pushed" }
        try expectEqual(detachedMain?.refs.filter { $0.kind == .worktree }, [], "a detached main worktree is HEAD, not a linked worktree")

        let localURL = rootURL.appendingPathComponent("local")
        try FileManager.default.createDirectory(at: localURL, withIntermediateDirectories: true)
        try runGit(in: localURL, ["init", "-b", "main"])
        try runGit(in: localURL, ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "Only here"])
        try expectEqual(try RepositoryInspector().repositoryHistory(in: localURL).filter(\.isUnpushed), [], "without a remote nothing is marked, since nothing could be pushed")

        // An orphan branch with no commits yet leaves HEAD pointing nowhere.
        try runGit(in: localURL, ["checkout", "--orphan", "pages"])
        try expectEqual(try RepositoryInspector().repositoryHistory(in: localURL).map(\.subject), ["Only here"], "an unborn HEAD does not hide the other branches")

        // A worktree folder deleted by hand leaves git a stale entry; the findings skip it, so the graph does too.
        try FileManager.default.removeItem(at: worktreeURL)
        let pruned = try RepositoryInspector().repositoryHistory(in: repositoryURL)
        try expectEqual(pruned.flatMap(\.refs).filter { $0.kind == .worktree }, [], "a deleted worktree gets no label")
    }

    static func testCheckedOutHistoryLeavesOtherBranchesOut() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Main"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        // A production branch only on the server, and a local branch nobody has checked out.
        try runGit(in: repositoryURL, ["checkout", "-b", "prod"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Prod"])
        try runGit(in: repositoryURL, ["push", "origin", "prod"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "prod"])
        try runGit(in: repositoryURL, ["checkout", "-b", "other"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Other"])
        // Another worktree on a branch of its own; from there the base moves on on the server.
        let agentURL = rootURL.appendingPathComponent("agent")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "agent", agentURL.path, "main"])
        try runGit(in: agentURL, ["commit", "--allow-empty", "-m", "Main later"])
        try runGit(in: agentURL, ["push", "origin", "HEAD:main"])
        try runGit(in: agentURL, ["reset", "--hard", "HEAD~1"])
        try runGit(in: agentURL, ["commit", "--allow-empty", "-m", "Agent"])
        // The branch checked out here, whose copy on the server has a commit this Mac hasn't pulled.
        try runGit(in: repositoryURL, ["checkout", "-b", "feature", "main"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Feature"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Pushed by a colleague"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        try runGit(in: repositoryURL, ["reset", "--hard", "HEAD~1"])
        // A worktree whose folder was deleted by hand: git still lists it, but nothing is checked out there.
        let goneURL = rootURL.appendingPathComponent("gone")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "gone", goneURL.path, "main"])
        try runGit(in: goneURL, ["commit", "--allow-empty", "-m", "Gone"])
        try FileManager.default.removeItem(at: goneURL)

        let history = try RepositoryInspector().repositoryHistory(in: repositoryURL, everyBranch: false, base: "refs/remotes/origin/main")
        try expectEqual(
            Set(history.map(\.subject)),
            ["Main", "Main later", "Agent", "Feature", "Pushed by a colleague"],
            "the branches checked out in worktrees, their copies on the server and the base are in the graph, other branches are not, nor one whose worktree folder is gone"
        )

        // A branch started with --orphan has no commits yet, and naming it would fail the log.
        try runGit(in: repositoryURL, ["checkout", "--orphan", "pages"])
        try expectEqual(
            Set(try RepositoryInspector().repositoryHistory(in: repositoryURL, everyBranch: false, base: "refs/remotes/origin/main").map(\.subject)),
            ["Main", "Main later", "Agent"],
            "an unborn branch does not hide the other worktree and the base"
        )
    }

    static func testBranchHistoryKeepsWhatTheServerHasBelowLocalWork() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Server 1"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Server 2"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Local 1"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Local 2"])

        let history = try RepositoryInspector().history(of: ["refs/heads/feature"], in: repositoryURL)
        try expectEqual(history.map(\.subject), ["Local 2", "Local 1", "Server 2", "Server 1"], "the branch's history goes on past what the server has")
        try expectEqual(history.map(\.isUnpushed), [true, true, false, false], "only the commits the server lacks are marked")
        try expectEqual(history.filter(\.isBoundary), [], "nothing is cut off at the server")
    }
}
