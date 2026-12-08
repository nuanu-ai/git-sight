import Foundation
import GitSightCore

enum ActionPlanIntegrationTests {
    /// Each action applies only where nothing is lost: a push sends what the server lacks, never the base branch, a
    /// branch behind its upstream or one whose upstream was deleted, and goes to the remote it was pushed to; only a
    /// clean linked worktree is removed; a pull request is opened only for a pushed branch without an open one, from
    /// a fork with its owner's name.
    static func testActionsApplyOnlyWhereNothingIsLost() throws {
        let repositoryURL = URL(fileURLWithPath: "/repos/app", isDirectory: true)
        func worktree(_ folder: String, _ branch: String?, main: Bool = false, at path: URL? = nil, dirty: Int = 0, detached: Int = 0) -> WorktreeSnapshot {
            WorktreeSnapshot(
                path: path ?? (main ? repositoryURL : URL(fileURLWithPath: "/repos/app.worktrees/\(folder)", isDirectory: true)),
                name: folder, branch: branch, isMain: main, dirtyFileCount: dirty, lastActivity: Date(),
                unpushedCommits: detached, head: String(repeating: "a", count: 40)
            )
        }
        func branch(_ name: String, upstream: String?, ahead: Int = 0, behind: Int = 0, unpushed: Int = 0, gone: Bool = false, pushedTo: String? = nil) -> BranchSnapshot {
            let pushed: String? = pushedTo ?? upstream
            return BranchSnapshot(
                name: name, upstream: upstream, ahead: ahead, behind: behind, lastCommitDate: Date(), hasWorktree: true,
                unpushedCommits: unpushed, upstreamGone: gone, isBase: name == "main", pushedTo: pushed
            )
        }
        func repository(fork: Bool, mainAhead: Int = 0) -> RepositorySnapshot {
            RepositorySnapshot(
                dirtyFileCount: 0, path: repositoryURL, name: "app",
                worktrees: [
                    worktree("app", "main", main: true), worktree("new", "new"), worktree("ahead", "ahead"), worktree("behind", "behind"),
                    worktree("synced", "synced"), worktree("gone", "gone"), worktree("dirty", "dirty", dirty: 2),
                    worktree("detached", nil, detached: 1), worktree("headless", nil), worktree("fix", "fix/#12"),
                    worktree("started", "started"), worktree("based", "based"), worktree("my work", nil),
                    // The main worktree by its path alone, and by its flag alone, as a symlinked folder may show it.
                    worktree("alias", nil, at: repositoryURL), worktree("primary", nil, main: true, at: URL(fileURLWithPath: "/links/app", isDirectory: true))
                ],
                branches: [
                    branch("main", upstream: "origin/main", ahead: mainAhead, unpushed: mainAhead),
                    branch("new", upstream: nil, unpushed: 2),
                    branch("ahead", upstream: "team/fork/ahead", ahead: 2, unpushed: 2),
                    branch("behind", upstream: "origin/behind", ahead: 1, behind: 1, unpushed: 1),
                    branch("synced", upstream: "origin/synced"),
                    branch("gone", upstream: "origin/gone", unpushed: 1, gone: true),
                    branch("dirty", upstream: "origin/dirty"),
                    branch("fix/#12", upstream: nil, pushedTo: "origin/fix/#12"),
                    // Started from the server's main, which git made their upstream; one has commits of its own.
                    branch("started", upstream: "upstream/main", ahead: 1, unpushed: 1),
                    branch("based", upstream: "upstream/main")
                ],
                remoteWebURLs: [
                    "origin": URL(string: "https://github.com/me/app")!,
                    "team/fork": URL(string: "https://gitlab.com/team/app")!
                ].merging(fork ? ["upstream": URL(string: "https://github.com/org/app")!] : [:]) { first, _ in first },
                remotes: ["origin", "team/fork"] + (fork ? ["upstream"] : []),
                baseBranch: "main"
            )
        }
        let snapshot = repository(fork: true)
        func place(_ folder: String) throws -> WorkPlace {
            try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.worktree?.name == folder }, "the worktree \(folder) is listed")
        }
        func refused<T>(_ result: Result<T, ActionUnavailable>) -> Bool {
            reason(result) != nil
        }
        func reason<T>(_ result: Result<T, ActionUnavailable>) -> String? {
            if case .failure(let unavailable) = result { return unavailable.reason }
            return nil
        }

        try expectEqual(try snapshot.pushPlan(for: place("new")).get().commandLines, ["git push -u --no-follow-tags --recurse-submodules=check origin refs/heads/new:refs/heads/new"], "a branch never pushed goes to origin, named on both sides, nothing else along")
        try expectEqual(try snapshot.pushPlan(for: place("new")).get().isDestructive, false, "a push removes nothing")
        try expectEqual(try snapshot.pushPlan(for: place("ahead")).get().steps, [.push(remote: "team/fork", branch: "ahead")], "a branch goes to the remote it was pushed to")
        let unpushedMain = repository(fork: true, mainAhead: 1)
        let mainPlace = try GitWriterIntegrationTests.unwrap(unpushedMain.places.first { $0.worktree?.isMain == true }, "the main worktree is listed")
        try expectEqual(refused(unpushedMain.pushPlan(for: mainPlace)), true, "the base branch is not pushed, though the server lacks its commits")
        let started = try snapshot.pushPlan(for: place("started")).get()
        try expectEqual(started.steps, [.push(remote: "origin", branch: "started")], "a branch started from upstream's main goes to origin, not to upstream")
        try expectEqual(started.notes, ["Its upstream becomes origin/started instead of upstream/main."], "and the sheet says its upstream changes")
        try expectEqual(try snapshot.pushPlan(for: place("based")).get().steps, [.push(remote: "origin", branch: "based")], "level with the main it tracks, it is still a first push under its own name")
        try expectEqual(refused(snapshot.pushPlan(for: try place("behind"))), true, "a branch behind its upstream is not pushed")
        try expectEqual(refused(snapshot.pushPlan(for: try place("synced"))), true, "a branch the server has whole is not pushed")
        try expectEqual(reason(snapshot.pushPlan(for: try place("gone")))?.contains("deleted"), true, "a branch whose upstream was deleted is not pushed, and the reason says so")
        try expectEqual(refused(snapshot.pushPlan(for: try place("headless"))), true, "a detached HEAD is not pushed")
        try expectEqual(refused(snapshot.pushPlan(for: try place("fix"))), true, "a branch pushed without upstream and nothing new is not pushed")

        let headless = try place("headless")
        let headlessWorktree = try GitWriterIntegrationTests.unwrap(headless.worktree, "a worktree")
        try expectEqual(try snapshot.removalPlan(for: headless).get().steps, [.removeWorktree(headlessWorktree.path, expectedHead: headlessWorktree.head)], "a clean linked worktree is removed, pinned to its commit")
        try expectEqual(try snapshot.removalPlan(for: place("my work")).get().commandLines, ["git worktree remove '/repos/app.worktrees/my work'"], "a path with a space is quoted as a terminal takes it")
        try expectEqual(try snapshot.removalPlan(for: headless).get().isDestructive, true, "removing a worktree is destructive")
        try expectEqual(refused(snapshot.removalPlan(for: try place("app"))), true, "the main worktree is never removed")
        try expectEqual(refused(snapshot.removalPlan(for: try place("alias"))), true, "nor a worktree at the repository's own folder")
        try expectEqual(refused(snapshot.removalPlan(for: try place("primary"))), true, "nor one git lists first, wherever it is")
        try expectEqual(refused(snapshot.removalPlan(for: try place("dirty"))), true, "a worktree with uncommitted files is not removed")
        try expectEqual(refused(snapshot.removalPlan(for: try place("detached"))), true, "a worktree with commits on no branch is not removed")

        let merged = PullRequestInfo(number: 7, title: "Old", state: .merged, checks: .none, review: .none, url: URL(string: "https://github.com/org/app/pull/7")!, updatedAt: Date())
        let open = PullRequestInfo(number: 8, title: "New", state: .draft, checks: .none, review: .none, url: URL(string: "https://github.com/org/app/pull/8")!, updatedAt: Date())
        try expectEqual(try snapshot.newPullRequestPage(for: place("synced"), pullRequest: nil).get().absoluteString, "https://github.com/org/app/compare/main...me:synced?expand=1", "a fork's branch is proposed to upstream under its owner's name")
        try expectEqual(try snapshot.newPullRequestPage(for: place("synced"), pullRequest: merged).get().absoluteString, "https://github.com/org/app/compare/main...me:synced?expand=1", "a branch whose last pull request was merged can have another")
        try expectEqual(try snapshot.newPullRequestPage(for: place("fix"), pullRequest: nil).get().absoluteString, "https://github.com/org/app/compare/main...me:fix/%2312?expand=1", "a branch pushed without upstream is proposed, its name escaped")
        try expectEqual(try repository(fork: false).newPullRequestPage(for: place("synced"), pullRequest: nil).get().absoluteString, "https://github.com/me/app/compare/main...synced?expand=1", "a clone's branch is proposed by its name alone")
        try expectEqual(refused(snapshot.newPullRequestPage(for: try place("synced"), pullRequest: open)), true, "a branch with an open pull request gets no second one")
        try expectEqual(refused(snapshot.newPullRequestPage(for: try place("behind"), pullRequest: nil)), true, "a branch with commits the server lacks is pushed first")
        try expectEqual(refused(snapshot.newPullRequestPage(for: try place("new"), pullRequest: nil)), true, "a branch never pushed is pushed first")
        try expectEqual(refused(snapshot.newPullRequestPage(for: try place("app"), pullRequest: nil)), true, "the base branch is not proposed")
        try expectEqual(refused(snapshot.newPullRequestPage(for: try place("based"), pullRequest: nil)), true, "a branch that only tracks the base is not proposed as the base itself")
    }

    /// Removing a leftover's worktree may delete its branch too: with -d where git sees the merge, in the branch's
    /// upstream while that exists, else in HEAD; with -D where only its changes are in the base, as after a squash
    /// merge, and then only while the branch is still where it was found merged. A branch that isn't merged is not offered.
    static func testALeftoverWorktreeGoesWithItsBranch() throws {
        let fixture = try GitWriterIntegrationTests.makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let commit = GitWriterIntegrationTests.commit
        try runGit(in: repositoryURL, ["checkout", "-b", "merged"])
        try commit("merged.txt", repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "merged"])
        // Pushed without an upstream, so git branch -d compares them with HEAD, which only has their squashes.
        for name in ["squashed", "late"] {
            try runGit(in: repositoryURL, ["checkout", "-b", name, "main"])
            try commit("\(name).txt", repositoryURL)
            try runGit(in: repositoryURL, ["push", "origin", name])
        }
        // Merged with a merge commit, then deleted on the server: git branch -d falls back to HEAD.
        try runGit(in: repositoryURL, ["checkout", "-b", "gone", "main"])
        try commit("gone.txt", repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "gone"])
        try runGit(in: repositoryURL, ["checkout", "-b", "open", "main"])
        try commit("open.txt", repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "open"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        let start = try GitWriterIntegrationTests.unwrap(GitWriterIntegrationTests.ref(repositoryURL, "HEAD"), "main has a commit")
        for name in ["merged", "gone"] {
            try runGit(in: repositoryURL, ["merge", "--no-ff", name, "-m", "Merge \(name)"])
        }
        for name in ["squashed", "late"] {
            try runGit(in: repositoryURL, ["merge", "--squash", name])
            try runGit(in: repositoryURL, ["commit", "-m", "Squash \(name)"])
        }
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["push", "origin", "--delete", "gone"])
        try runGit(in: repositoryURL, ["fetch", "--prune"])
        // The local main stays where it was: the merges are on the server, as after merging pull requests on GitHub.
        try runGit(in: repositoryURL, ["reset", "-q", "--hard", start])
        for name in ["merged", "gone", "squashed", "late", "open"] {
            try runGit(in: repositoryURL, ["worktree", "add", fixture.root.appendingPathComponent("wt-\(name)").path, name])
        }

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        func place(_ name: String) throws -> (place: WorkPlace, worktree: WorktreeSnapshot) {
            let place = try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.worktree?.name == "wt-\(name)" }, "the worktree of \(name) is listed")
            return (place, try GitWriterIntegrationTests.unwrap(place.worktree, "a worktree"))
        }
        try expectEqual(try snapshot.removalPlanDeletingBranch(for: place("open").place), nil, "a branch not merged is not offered for deletion")
        let merged = try place("merged")
        try expectEqual(
            try snapshot.removalPlanDeletingBranch(for: merged.place)?.steps,
            [.removeWorktree(merged.worktree.path, expectedHead: merged.worktree.head), .deleteBranch("merged", force: false, expectedTip: merged.worktree.head)],
            "a branch its upstream holds is deleted with -d, after its worktree, though HEAD lacks it; both pinned"
        )
        let gone = try place("gone")
        try expectEqual(
            try snapshot.removalPlanDeletingBranch(for: gone.place)?.steps.last,
            .deleteBranch("gone", force: true, expectedTip: gone.worktree.head),
            "a merged branch whose upstream was deleted is compared with HEAD, which lacks it: -D"
        )
        let squashed = try place("squashed")
        let plan = try GitWriterIntegrationTests.unwrap(try snapshot.removalPlanDeletingBranch(for: squashed.place), "a squashed leftover is offered")
        try expectEqual(
            plan.steps,
            [.removeWorktree(squashed.worktree.path, expectedHead: squashed.worktree.head), .deleteBranch("squashed", force: true, expectedTip: squashed.worktree.head)],
            "a squash-merged branch is deleted with -D, pinned to the commit found merged"
        )
        try expectEqual(plan.notes.contains { $0.contains("squash merge") && $0.contains("-D") }, true, "the confirmation says why -D: \(plan.notes)")
        try GitWriter().run(plan)
        try expectEqual(FileManager.default.fileExists(atPath: squashed.worktree.path.path), false, "the worktree is removed")
        try expectEqual(GitWriterIntegrationTests.ref(repositoryURL, "refs/heads/squashed"), nil, "the squashed branch is deleted")
        for name in ["main", "merged", "gone", "late", "open"] {
            try expectEqual(GitWriterIntegrationTests.ref(repositoryURL, "refs/heads/\(name)") != nil, true, "\(name) stays")
        }

        // An agent commits on the branch after the confirmation was drawn: the worktree and the branch stay.
        let late = try place("late")
        let latePlan = try GitWriterIntegrationTests.unwrap(try snapshot.removalPlanDeletingBranch(for: late.place), "the late leftover is offered")
        try commit("late-more.txt", late.worktree.path)
        let moved = GitWriterIntegrationTests.ref(late.worktree.path, "HEAD")
        do {
            try GitWriter().run(latePlan)
            throw TestFailure(description: "a branch with new commits must not be force-deleted")
        } catch let error as GitWriteError {
            try expectEqual(error.completed, [], "nothing ran")
        }
        try expectEqual(GitWriterIntegrationTests.ref(repositoryURL, "refs/heads/late"), moved, "the branch keeps its new commit")
        try expectEqual(FileManager.default.fileExists(atPath: late.worktree.path.appendingPathComponent("late-more.txt").path), true, "the worktree stays")
        // inspect reads the branches, and judges their merges, before it lists the worktrees: an agent's commit in
        // between leaves the worktree ahead of the tip that was judged. No deletion is offered then, so no plan can
        // delete the commit nobody checked.
        let raced = RepositorySnapshot(
            dirtyFileCount: snapshot.dirtyFileCount, path: snapshot.path, name: snapshot.name, currentBranch: snapshot.currentBranch,
            worktrees: snapshot.worktrees.map { worktree in
                worktree.name != "wt-late" ? worktree : WorktreeSnapshot(
                    path: worktree.path, name: worktree.name, branch: worktree.branch, isMain: worktree.isMain,
                    dirtyFileCount: 0, lastActivity: worktree.lastActivity, head: moved
                )
            },
            branches: snapshot.branches, stashes: snapshot.stashes, remoteWebURL: snapshot.remoteWebURL, remoteWebURLs: snapshot.remoteWebURLs,
            remotes: snapshot.remotes, hasRemote: snapshot.hasRemote, baseBranch: snapshot.baseBranch, baseRef: snapshot.baseRef
        )
        let racedPlace = try GitWriterIntegrationTests.unwrap(raced.places.first { $0.worktree?.name == "wt-late" }, "the raced worktree is listed")
        try expectEqual(try raced.removalPlanDeletingBranch(for: racedPlace), nil, "a worktree ahead of the branch tip that was judged offers no deletion")
        // -d is pinned too, though git would take this branch, merged in HEAD: it isn't at the commit planned.
        try runGit(in: repositoryURL, ["branch", "stale-copy"])
        let stale = ActionPlan(title: "", repositoryURL: repositoryURL, steps: [.deleteBranch("stale-copy", force: false, expectedTip: moved)], isDestructive: true)
        do {
            try GitWriter().run(stale)
            throw TestFailure(description: "a branch not at the pinned commit must not be deleted")
        } catch is GitWriteError {}
        try expectEqual(GitWriterIntegrationTests.ref(repositoryURL, "refs/heads/stale-copy") != nil, true, "the branch not at the pinned commit stays")
    }

    /// A branch started from the server's main tracks it, so git counts it behind as soon as main moves; it was
    /// never pushed under its own name, so it is a first push and has no pull request. One pushed afterwards without
    /// -u was pushed to the branch of its name on origin, and is measured against that.
    static func testABranchStartedFromMainIsPushedUnderItsOwnName() throws {
        let fixture = try GitWriterIntegrationTests.makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let commit = GitWriterIntegrationTests.commit
        try runGit(in: repositoryURL, ["fetch", "-q", "origin"])
        try runGit(in: repositoryURL, ["checkout", "-b", "fix", "origin/main"])
        try commit("fix.txt", repositoryURL)
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["branch", "quiet", "origin/main"])
        let laterURL = fixture.root.appendingPathComponent("wt-later")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "later", laterURL.path, "origin/main"])
        try commit("later.txt", laterURL)
        try runGit(in: laterURL, ["push", "origin", "later"])
        try commit("later-more.txt", laterURL)
        // main moves on the server.
        let colleagueURL = fixture.root.appendingPathComponent("colleague")
        try runGit(in: fixture.root, ["clone", "-q", fixture.origin.path, colleagueURL.path])
        try runGit(in: colleagueURL, ["-c", "user.name=Colleague", "-c", "user.email=c@example.com", "commit", "-q", "--allow-empty", "-m", "Main moves"])
        try runGit(in: colleagueURL, ["push", "-q", "origin", "main"])
        try runGit(in: repositoryURL, ["fetch", "-q", "origin"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let branches = Dictionary(uniqueKeysWithValues: snapshot.branches.map { ($0.name, $0) })
        try expectEqual(branches["fix"]?.upstream, "origin/main", "git made the server's main its upstream")
        try expectEqual(branches["fix"]?.behind, 1, "and counts it behind")
        try expectEqual(branches["fix"]?.pushedTo, nil, "but it was never pushed under its own name")
        try expectEqual(branches["quiet"]?.pushedTo, nil, "nor was a branch with no commits of its own")
        try expectEqual(branches["later"]?.pushedTo, "origin/later", "a branch pushed without -u was pushed to its name on origin")
        try expectEqual(branches["later"].map { [$0.pushedAhead, $0.pushedBehind] }, [1, 0], "and is measured against it")

        let fix = try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.branchName == "fix" }, "fix is listed")
        let plan = try snapshot.pushPlan(for: fix).get()
        try expectEqual(plan.steps, [.push(remote: "origin", branch: "fix")], "it is pushed under its own name, though main moved")
        let later = try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.worktree?.name == "wt-later" }, "later is listed")
        try expectEqual(try snapshot.pushPlan(for: later).get().steps, [.push(remote: "origin", branch: "later")], "the commit origin/later lacks is pushed")
        try GitWriter().run(plan)
        try expectEqual(GitWriterIntegrationTests.ref(fixture.origin, "refs/heads/fix"), GitWriterIntegrationTests.ref(repositoryURL, "refs/heads/fix"), "the server has it")
    }

    /// A removal drawn for a clean worktree checks again when it runs, since an agent may have kept working: one
    /// whose HEAD moved stays, and so does a detached one whose commits no branch holds any more. git's own
    /// `worktree remove` would delete both, and with the worktree goes the only record of those commits.
    static func testAStaleRemovalKeepsCommits() throws {
        let fixture = try GitWriterIntegrationTests.makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["branch", "temp"])
        try runGit(in: repositoryURL, ["checkout", "temp"])
        try GitWriterIntegrationTests.commit("temp.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["checkout", "main"])
        let movedURL = fixture.root.appendingPathComponent("moved")
        let heldURL = fixture.root.appendingPathComponent("held")
        try runGit(in: repositoryURL, ["worktree", "add", "--detach", movedURL.path, "main"])
        try runGit(in: repositoryURL, ["worktree", "add", "--detach", heldURL.path, "temp"])
        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        func plan(_ name: String) throws -> ActionPlan {
            let place = try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.worktree?.name == name }, "the worktree \(name) is listed")
            return try snapshot.removalPlan(for: place).get()
        }
        let movedPlan = try plan("moved")
        let heldPlan = try plan("held")

        try GitWriterIntegrationTests.commit("agent.txt", in: movedURL)
        try runGit(in: repositoryURL, ["branch", "-D", "temp"])
        for (name, plan) in [("moved", movedPlan), ("held", heldPlan)] {
            do {
                try GitWriter().run(plan)
                throw TestFailure(description: "the stale removal of \(name) must not run")
            } catch is GitWriteError {}
        }
        try expectEqual(FileManager.default.fileExists(atPath: movedURL.appendingPathComponent("agent.txt").path), true, "a worktree with a new commit stays")
        try expectEqual(FileManager.default.fileExists(atPath: heldURL.appendingPathComponent("temp.txt").path), true, "a worktree whose commits only it holds now stays")
    }

    /// The confirmation names what git ignores in a worktree, since `worktree remove` deletes it too: a .env, a
    /// scratch folder holding a repository of its own. What it named is what may go: an ignored file that appears
    /// after the confirmation, a key an agent wrote, keeps the worktree.
    static func testARemovalNamesWhatGitIgnores() throws {
        let fixture = try GitWriterIntegrationTests.makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try ".env\nscratch/\n*.key\n".write(to: repositoryURL.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", ".gitignore"])
        try runGit(in: repositoryURL, ["commit", "-m", "Ignore"])
        let worktreeURL = fixture.root.appendingPathComponent("agent")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "agent", worktreeURL.path])
        try "SECRET=1\n".write(to: worktreeURL.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let nestedURL = worktreeURL.appendingPathComponent("scratch/experiment")
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try runGit(in: nestedURL, ["init", "-q"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let worktree = try GitWriterIntegrationTests.unwrap(snapshot.worktrees.first { $0.name == "agent" }, "the worktree is listed")
        try expectEqual(worktree.dirtyFileCount, 0, "ignored files leave the worktree clean")
        try expectEqual(try snapshot.ignoredFiles(in: worktree), [".env", "scratch/"], "the files and folders git ignores there are named")

        let place = try GitWriterIntegrationTests.unwrap(snapshot.places.first { $0.worktree?.name == "agent" }, "the worktree is a place")
        let plan = try snapshot.removalPlan(for: place).get().listingIgnoredFiles()
        try expectEqual(plan.steps, [.removeWorktree(worktree.path, expectedHead: worktree.head, ignoredFiles: [".env", "scratch/"])], "the removal carries what it listed")
        try expectEqual(plan.notes, ["Deleted with it, as git ignores them: .env, scratch/."], "and the confirmation names it")
        try "key\n".write(to: worktreeURL.appendingPathComponent("deploy.key"), atomically: true, encoding: .utf8)
        do {
            try GitWriter().run(plan)
            throw TestFailure(description: "a removal must not delete an ignored file the confirmation didn't name")
        } catch is GitWriteError {}
        for file in [".env", "deploy.key", "scratch/experiment/.git"] {
            try expectEqual(FileManager.default.fileExists(atPath: worktreeURL.appendingPathComponent(file).path), true, "\(file) stays")
        }
        try FileManager.default.removeItem(at: worktreeURL.appendingPathComponent("deploy.key"))
        try GitWriter().run(plan)
        try expectEqual(FileManager.default.fileExists(atPath: worktreeURL.path), false, "with only what it named there, the worktree goes")
    }
}
