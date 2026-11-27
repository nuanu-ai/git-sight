import Darwin
import Foundation
import GitSightCore

/// The writes run on real repositories with a server in a local bare repository, as the user's own git would run them.
enum GitWriterIntegrationTests {
    /// A push publishes the branch to the remote it was pushed to, else origin, sets that as its upstream, and runs
    /// the repository's pre-push hook, which the read-only runner never does, in the worktree that has the branch, so
    /// the hook checks the code being pushed. git never stops to ask for a password, and the hook finds Homebrew's
    /// programs though an app opened from the Finder gets a PATH without them. A remote's name may hold a "/".
    static func testPushPublishesTheBranchAndRunsTheUsersHooks() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let forkURL = fixture.root.appendingPathComponent("fork.git")
        try runGit(in: fixture.root, ["init", "--bare", "-b", "main", forkURL.path])
        try runGit(in: repositoryURL, ["remote", "add", "team/fork", forkURL.path])
        try runGit(in: repositoryURL, ["checkout", "-b", "shared"])
        try commit("shared.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "team/fork", "shared"])
        try commit("shared-more.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["checkout", "-b", "feature", "main"])
        try runGit(in: repositoryURL, ["worktree", "add", fixture.root.appendingPathComponent("wt-shared").path, "shared"])
        try commit("feature.txt", in: repositoryURL)

        // The hook is the repository's own; hooksPath is set here so a global one cannot hide it.
        let hooksURL = repositoryURL.appendingPathComponent(".git/hooks")
        let markerURL = fixture.root.appendingPathComponent("pre-push-ran")
        try """
        #!/bin/sh
        case ":$PATH:" in *:/opt/homebrew/bin:*) brew=yes ;; *) brew=no ;; esac
        echo "$1 $(git rev-parse --abbrev-ref HEAD) prompt=$GIT_TERMINAL_PROMPT brew=$brew" >> '\(markerURL.path)'

        """.write(to: hooksURL.appendingPathComponent("pre-push"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hooksURL.appendingPathComponent("pre-push").path)
        try runGit(in: repositoryURL, ["config", "core.hooksPath", hooksURL.path])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let branches = Dictionary(uniqueKeysWithValues: snapshot.branches.map { ($0.name, $0) })
        let writer = GitWriter()
        // The PATH an app opened from the Finder gets.
        let savedPath = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
        let pushed = Result {
            try writer.push(branch: try unwrap(branches["feature"], "feature is listed"), in: snapshot)
            try writer.push(branch: try unwrap(branches["shared"], "shared is listed"), in: snapshot)
        }
        if let savedPath { setenv("PATH", savedPath, 1) }
        try pushed.get()

        try expectEqual(ref(fixture.origin, "refs/heads/feature"), ref(repositoryURL, "refs/heads/feature"), "a branch never pushed goes to origin")
        try expectEqual(ref(repositoryURL, "feature@{upstream}", abbreviated: true), "origin/feature", "the push makes the branch it created the upstream")
        try expectEqual(ref(forkURL, "refs/heads/shared"), ref(repositoryURL, "refs/heads/shared"), "a branch goes to the remote it was pushed to, though its name holds a slash")
        try expectEqual(ref(fixture.origin, "refs/heads/shared"), nil, "and to no other remote")
        try expectEqual(
            try String(contentsOf: markerURL, encoding: .utf8),
            "origin feature prompt=0 brew=yes\nteam/fork shared prompt=0 brew=yes\n",
            "the repository's pre-push hook runs for every push, in the branch's own worktree"
        )
    }

    /// A push never forces. With work on the server the branch here lacks, git rejects it, the server keeps its
    /// branch, and the error says what git said. git's remote-tracking branch is current, so a lease would pass, and
    /// the remote's config maps every branch with a "+", which a push naming only its source would take.
    static func testPushNeverForcesOverWorkOnTheServer() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try commit("feature.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        let colleagueURL = fixture.root.appendingPathComponent("colleague")
        try runGit(in: fixture.root, ["clone", "-q", "-b", "feature", fixture.origin.path, colleagueURL.path])
        try runGit(in: colleagueURL, ["config", "user.name", "Colleague"])
        try runGit(in: colleagueURL, ["config", "user.email", "colleague@example.com"])
        try commit("theirs.txt", in: colleagueURL)
        try runGit(in: colleagueURL, ["push", "origin", "feature"])
        try commit("mine.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["fetch", "origin"])
        try runGit(in: repositoryURL, ["config", "remote.origin.push", "+refs/heads/*:refs/heads/*"])
        let theirs = ref(fixture.origin, "refs/heads/feature")

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let feature = try unwrap(snapshot.branches.first { $0.name == "feature" }, "feature is listed")
        do {
            try GitWriter().push(branch: feature, in: snapshot)
            throw TestFailure(description: "a push over work on the server must fail")
        } catch let error as GitWriteError {
            try expectEqual(error.message.contains("[rejected]"), true, "the error carries git's rejection: \(error.message)")
        }
        try expectEqual(ref(fixture.origin, "refs/heads/feature"), theirs, "the server's branch is unchanged")
    }

    /// A push goes where the user's config sends `git push`: the branch's pushRemote, else remote.pushDefault. It takes
    /// no tags along, whatever push.followTags says. A remote that only global config names, say to set prune for
    /// every repository, is no remote of this one.
    static func testAPushGoesWhereTheUsersConfigSendsIt() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let forkURL = fixture.root.appendingPathComponent("fork.git")
        try runGit(in: fixture.root, ["init", "--bare", "-b", "main", forkURL.path])
        try runGit(in: repositoryURL, ["remote", "add", "fork", forkURL.path])
        try runGit(in: repositoryURL, ["config", "remote.pushDefault", "fork"])
        try runGit(in: repositoryURL, ["config", "push.followTags", "true"])
        for name in ["mine", "canonical"] {
            try runGit(in: repositoryURL, ["checkout", "-b", name, "main"])
            try commit("\(name).txt", in: repositoryURL)
        }
        try runGit(in: repositoryURL, ["tag", "-a", "v1", "-m", "Release", "mine"])
        try runGit(in: repositoryURL, ["config", "branch.canonical.pushRemote", "origin"])
        let homeURL = fixture.root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        try "[remote \"upstream\"]\n\tprune = true\n".write(to: homeURL.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        let saved = ["HOME", "XDG_CONFIG_HOME"].map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("HOME", homeURL.path, 1)
        setenv("XDG_CONFIG_HOME", homeURL.path, 1)
        let result = Result { () throws -> RepositorySnapshot in
            let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
            for name in ["mine", "canonical"] {
                try GitWriter().push(branch: try unwrap(snapshot.branches.first { $0.name == name }, "\(name) is listed"), in: snapshot)
            }
            return snapshot
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        let snapshot = try result.get()

        try expectEqual(snapshot.remotes, ["fork", "origin"], "a remote only global config names is no remote")
        try expectEqual(ref(forkURL, "refs/heads/mine"), ref(repositoryURL, "refs/heads/mine"), "remote.pushDefault sends the branch to the fork")
        try expectEqual(ref(fixture.origin, "refs/heads/mine"), nil, "and not to origin")
        try expectEqual(ref(fixture.origin, "refs/heads/canonical"), ref(repositoryURL, "refs/heads/canonical"), "the branch's own pushRemote comes first")
        try expectEqual(ref(forkURL, "refs/heads/canonical"), nil, "so it skips the fork")
        try expectEqual(ref(forkURL, "refs/tags/v1"), nil, "no tag goes along")
    }

    /// git refuses to remove a worktree with changes or new files, and the files stay; a clean one goes.
    static func testWorktreeRemovalKeepsAnyChanges() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        let dirtyURL = fixture.root.appendingPathComponent("dirty")
        let cleanURL = fixture.root.appendingPathComponent("clean")
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "dirty", dirtyURL.path])
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "clean", cleanURL.path])
        try "edited\n".write(to: dirtyURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: dirtyURL.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let writer = GitWriter()

        do {
            try writer.removeWorktree(at: dirtyURL, in: repositoryURL)
            throw TestFailure(description: "removing a worktree with changes must fail")
        } catch is GitWriteError {}
        try expectEqual(try String(contentsOf: dirtyURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "edited\n", "the changed file is intact")
        try expectEqual(try String(contentsOf: dirtyURL.appendingPathComponent("new.txt"), encoding: .utf8), "new\n", "the new file is intact")

        try writer.removeWorktree(at: cleanURL, in: repositoryURL)
        try expectEqual(FileManager.default.fileExists(atPath: cleanURL.path), false, "a clean worktree's folder goes")
        let listed = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["worktree", "list", "--porcelain"])
        try expectEqual(listed.contains(cleanURL.lastPathComponent), false, "git no longer lists the clean worktree")
        try expectEqual(listed.contains(dirtyURL.lastPathComponent), true, "git still lists the worktree with changes")
    }

    /// `git branch -d` keeps a branch with commits nowhere else; -D deletes the branch named and nothing more.
    static func testBranchDeletionKeepsUnmergedWork() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let repositoryURL = fixture.repository
        try runGit(in: repositoryURL, ["branch", "merged"])
        for branch in ["unmerged", "other"] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "main"])
            try commit("\(branch).txt", in: repositoryURL)
        }
        try runGit(in: repositoryURL, ["checkout", "main"])
        let writer = GitWriter()

        do {
            try writer.deleteBranch("unmerged", in: repositoryURL)
            throw TestFailure(description: "deleting an unmerged branch without force must fail")
        } catch is GitWriteError {}
        try expectEqual(ref(repositoryURL, "refs/heads/unmerged") != nil, true, "the unmerged branch stays")
        try writer.deleteBranch("merged", in: repositoryURL)
        try expectEqual(ref(repositoryURL, "refs/heads/merged"), nil, "a merged branch is deleted")
        try writer.deleteBranch("unmerged", in: repositoryURL, force: true)
        try expectEqual(ref(repositoryURL, "refs/heads/unmerged"), nil, "force deletes the unmerged branch")
        try expectEqual(ref(repositoryURL, "refs/heads/other") != nil, true, "another unmerged branch stays")
        try expectEqual(ref(repositoryURL, "refs/heads/main") != nil, true, "main stays")
    }

    /// A branch or remote name git would read as an option is refused before git runs; git's own error would be
    /// another, and on another command could do something else.
    static func testNamesGitWouldReadAsOptionsAreRefused() throws {
        let fixture = try makeClone()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for step in [GitWrite.push(remote: "--force", branch: "main"), .deleteBranch("-D", force: false), .removeWorktree(URL(string: "relative/folder")!)] {
            do {
                try GitWriter().run(ActionPlan(title: "", repositoryURL: fixture.repository, steps: [step], isDestructive: false))
                throw TestFailure(description: "\(step.commandLine) must be refused")
            } catch let error as GitWriteError {
                try expectEqual(error.message.contains("git would read") || error.message.contains("not a full path"), true, "refused before git runs: \(error.message)")
            }
        }
    }

    /// GIT_DIR and GIT_WORK_TREE left in the app's environment, say by a shell that started it, point git at another
    /// repository. A write changes the repository it names and no other.
    static func testWritesStayInTheRepositoryTheyName() throws {
        let first = try makeClone()
        let second = try makeClone()
        defer {
            try? FileManager.default.removeItem(at: first.root)
            try? FileManager.default.removeItem(at: second.root)
        }
        for fixture in [first, second] { try runGit(in: fixture.repository, ["branch", "topic"]) }

        let saved = ["GIT_DIR", "GIT_WORK_TREE"].map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("GIT_DIR", second.repository.appendingPathComponent(".git").path, 1)
        setenv("GIT_WORK_TREE", second.repository.path, 1)
        let result = Result { try GitWriter().deleteBranch("topic", in: first.repository) }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        try result.get()

        try expectEqual(ref(first.repository, "refs/heads/topic"), nil, "the branch goes in the repository named")
        try expectEqual(ref(second.repository, "refs/heads/topic") != nil, true, "the repository GIT_DIR names keeps its branch")
    }

    // MARK: Fixtures

    /// A repository with main pushed to a bare origin beside it.
    static func makeClone() throws -> (root: URL, origin: URL, repository: URL) {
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
        try commit("tracked.txt", in: repositoryURL)
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        return (rootURL, originURL, repositoryURL)
    }

    static func commit(_ file: String, in repositoryURL: URL) throws {
        try "\(file) \(UUID().uuidString)\n".write(to: repositoryURL.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", file])
        try runGit(in: repositoryURL, ["commit", "-m", "Change \(file)"])
    }

    /// The commit a ref names, or with `abbreviated` the ref's short name; nil when there is no such ref.
    static func ref(_ repositoryURL: URL, _ name: String, abbreviated: Bool = false) -> String? {
        try? CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "--verify", "--quiet"] + (abbreviated ? ["--abbrev-ref"] : []) + [name])
    }

    static func unwrap<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw TestFailure(description: "expected: \(what)") }
        return value
    }
}
