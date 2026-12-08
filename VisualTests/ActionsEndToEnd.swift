import AppKit
import GitSightCore

/// Drives the app's actions through WorkspaceModel, as the buttons and the confirmation sheet do, on a throwaway
/// folder: a repository with a bare server beside it, a linked worktree, and a stand-in for the user's workspace sync
/// script. Checks what each action leaves on disk and on screen. Never touches anything outside the folder it is given.
@main
@MainActor
enum ActionsEndToEnd {
    static var failures = 0

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: actions-e2e <empty folder to build the fixture in>")
            exit(2)
        }
        // The user's global config could sign commits or run hooks of its own; the fixture's hook is its own.
        setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
        setenv("GIT_CONFIG_NOSYSTEM", "1", 1)
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let origin = root.appendingPathComponent(".remotes/app.git")
        let app = root.appendingPathComponent("app")
        let done = root.appendingPathComponent("app.worktrees/done")
        let spare = root.appendingPathComponent("app.worktrees/spare")
        let pushMarker = root.appendingPathComponent("pre-push-ran")
        let syncMarker = root.appendingPathComponent("synced")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try git(root, "init", "-q", "--bare", "-b", "main", origin.path)
        try git(app, "init", "-q", "-b", "main")
        try git(app, "config", "user.name", "Test User")
        try git(app, "config", "user.email", "test@example.com")
        try commit(app, "readme.txt")
        try ".env\n".write(to: app.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try git(app, "add", ".gitignore")
        try git(app, "commit", "-q", "-m", "Ignore .env")
        try git(app, "remote", "add", "origin", origin.path)
        try git(app, "push", "-q", "-u", "origin", "main")
        // Merged into main on the server, and checked out in worktrees: leftovers.
        for (name, url) in [("done", done), ("spare", spare)] {
            try git(app, "checkout", "-q", "-b", name)
            try commit(app, "\(name).txt")
            try git(app, "push", "-q", "-u", "origin", name)
            try git(app, "checkout", "-q", "main")
            try git(app, "merge", "-q", "--ff-only", name)
            try git(app, "push", "-q", "origin", "main")
            try git(app, "worktree", "add", "-q", url.path, name)
        }
        try "SECRET=1\n".write(to: done.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        // Never pushed, and one the server has moved on from.
        try git(app, "checkout", "-q", "-b", "feature")
        try commit(app, "feature.txt")
        try git(app, "checkout", "-q", "-b", "diverged", "main")
        try commit(app, "diverged.txt")
        try git(app, "push", "-q", "-u", "origin", "diverged")
        let colleague = root.appendingPathComponent(".colleague")
        try git(root, "clone", "-q", "-b", "diverged", origin.path, colleague.path)
        try git(colleague, "-c", "user.name=Colleague", "-c", "user.email=c@example.com", "commit", "-q", "--allow-empty", "-m", "Theirs")
        try git(colleague, "push", "-q", "origin", "diverged")
        try commit(app, "mine.txt")
        try git(app, "checkout", "-q", "main")
        // A second repository, to leave the first for.
        let lib = root.appendingPathComponent("lib")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try git(lib, "init", "-q", "-b", "main")
        try git(lib, "-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "Start")
        let hook = app.appendingPathComponent(".git/hooks/pre-push")
        try "#!/bin/sh\necho \"$1\" >> '\(pushMarker.path)'\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".workspaces"), withIntermediateDirectories: true)
        let script = root.appendingPathComponent(".workspaces/sync_workspaces.py")
        try "import sys\nopen('synced', 'a').write(f'isolated={sys.flags.isolated}\\n')\n".write(to: script, atomically: true, encoding: .utf8)

        UserDefaults.standard.set(root.path, forKey: "rootPath")
        let model = WorkspaceModel()
        model.scan()
        try await until("the scan finishes") { !model.isScanning }
        let repository = try unwrap(model.repositories.first { $0.name == "app" }, "the scan finds the repository")
        model.open(repository)
        func place(_ match: (WorkPlace) -> Bool) throws -> WorkPlace {
            try unwrap(model.selectedRepository?.places.first(where: match), "the place is listed")
        }

        // Push: the sheet shows the command, Run pushes it with the hook, the snapshot follows.
        model.confirmPush(try place { $0.branchName == "feature" }, in: try unwrap(model.selectedRepository, "open"))
        check(model.pendingAction?.commandLines == ["git push -u --no-follow-tags --recurse-submodules=check origin refs/heads/feature:refs/heads/feature"], "the push sheet shows the exact command: \(model.pendingAction?.plan.commandLines ?? [])")
        model.runAction()
        try await until("the push finishes") { !model.isRunningAction }
        check(model.pendingAction == nil && model.actionError == nil, "a push that works closes the sheet: \(model.actionError ?? "")")
        check(model.actionResult == "Push feature to origin", "the footer says what was done: \(model.actionResult ?? "nil")")
        check(ref(origin, "refs/heads/feature") == ref(app, "refs/heads/feature"), "the server has the branch")
        check((try? String(contentsOf: pushMarker, encoding: .utf8)) == "origin\n", "the repository's pre-push hook ran")
        try await until("the repository is read again") {
            model.selectedRepository?.branches.first { $0.name == "feature" }?.upstream == "origin/feature"
        }

        // A push over a colleague's work fails: the sheet stays open with git's words, and nothing is forced.
        let theirs = ref(origin, "refs/heads/diverged")
        model.confirmPush(try place { $0.branchName == "diverged" }, in: try unwrap(model.selectedRepository, "open"))
        model.runAction()
        try await until("the failing push finishes") { !model.isRunningAction }
        check(model.pendingAction != nil, "a failed push keeps the sheet open")
        check(model.actionError?.contains("[rejected]") == true, "and shows git's rejection: \(model.actionError ?? "nil")")
        check(ref(origin, "refs/heads/diverged") == theirs, "the server keeps the colleague's commit")
        model.cancelAction()
        check(model.pendingAction == nil && model.actionError == nil, "Cancel closes it")

        // Leaving the repository or going to the overview closes a waiting confirmation, and one still being
        // prepared never opens.
        let other = try unwrap(model.repositories.first { $0.name == "lib" }, "the scan finds the second repository")
        model.confirmPush(try place { $0.branchName == "diverged" }, in: try unwrap(model.selectedRepository, "open"))
        check(model.pendingAction != nil, "the push sheet opens again")
        model.open(other)
        check(model.pendingAction == nil, "opening another repository closes it")
        model.open(repository)
        model.confirmPush(try place { $0.branchName == "diverged" }, in: try unwrap(model.selectedRepository, "open"))
        model.showOverview()
        check(model.pendingAction == nil, "going to the overview closes it")
        model.open(repository)
        model.confirmRemoval(try place { $0.worktree?.name == "done" }, in: try unwrap(model.selectedRepository, "open"))
        model.open(other)
        try await Task.sleep(for: .seconds(1))
        check(model.pendingAction == nil, "a removal still being prepared when the user left never opens")
        model.open(repository)

        // Remove a leftover's worktree and its branch; the sync script runs after.
        model.confirmRemoval(try place { $0.worktree?.name == "done" }, in: try unwrap(model.selectedRepository, "open"))
        try await until("the removal is ready to confirm") { model.pendingAction != nil }
        check(model.pendingAction?.branchName == "done", "the sheet offers to delete the leftover's branch too")
        model.pendingAction?.deletesBranch = true
        check(
            model.pendingAction?.commandLines == ["git worktree remove \(done.path)", "git branch -d done", "/usr/bin/python3 -I \(script.path)"],
            "with it, the exact commands, the sync script last: \(model.pendingAction?.commandLines ?? [])"
        )
        check(model.pendingAction?.notes == ["Deleted with it, as git ignores them: .env."], "the sheet names what git ignores there: \(model.pendingAction?.notes ?? [])")
        model.runAction()
        try await until("the removal and the sync finish") { !model.isRunningAction && FileManager.default.fileExists(atPath: syncMarker.path) }
        check(!FileManager.default.fileExists(atPath: done.path), "the worktree's folder is gone")
        check(ref(app, "refs/heads/done") == nil, "the branch is deleted")
        check(ref(app, "refs/heads/spare") != nil && FileManager.default.fileExists(atPath: spare.path), "the other worktree and its branch stay")
        check((try? String(contentsOf: syncMarker, encoding: .utf8)) == "isolated=1\n", "the sync script ran isolated, in the folder")
        try await until("the repository is read again") {
            model.selectedRepository.map { !$0.worktrees.contains { $0.name == "done" } } ?? false
        }
        check(model.workspaceSyncError == nil, "a working sync script reports nothing")

        // A removal git refuses, as the worktree got a new file since the sheet opened, runs no sync script.
        model.confirmRemoval(try place { $0.worktree?.name == "spare" }, in: try unwrap(model.selectedRepository, "open"))
        try await until("the refused removal is ready") { model.pendingAction != nil }
        let late = spare.appendingPathComponent("late.txt")
        try "new\n".write(to: late, atomically: true, encoding: .utf8)
        model.runAction()
        try await until("the refused removal finishes") { !model.isRunningAction }
        check(model.actionError?.contains("worktree remove") == true && FileManager.default.fileExists(atPath: late.path), "git refuses a worktree with a new file, which stays: \(model.actionError ?? "nil")")
        try await Task.sleep(for: .seconds(1))
        check((try? String(contentsOf: syncMarker, encoding: .utf8)) == "isolated=1\n", "and the sync script doesn't run")
        model.cancelAction()
        try FileManager.default.removeItem(at: late)
        try await until("the watcher sees the worktree clean again") {
            model.selectedRepository?.worktrees.first { $0.name == "spare" }?.dirtyFileCount == 0
        }

        // A sync script that fails is reported, and the worktree stays removed.
        try "import sys\nsys.exit('no workspace file')\n".write(to: script, atomically: true, encoding: .utf8)
        model.confirmRemoval(try place { $0.worktree?.name == "spare" }, in: try unwrap(model.selectedRepository, "open"))
        try await until("the second removal is ready") { model.pendingAction != nil }
        model.runAction()
        try await until("the sync failure is reported") { model.workspaceSyncError != nil }
        check(model.workspaceSyncError?.contains("no workspace file") == true, "the sync error says what the script said: \(model.workspaceSyncError ?? "nil")")
        check(!FileManager.default.fileExists(atPath: spare.path) && ref(app, "refs/heads/spare") != nil, "the worktree stays removed; its branch, not chosen, stays")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    static func check(_ condition: Bool, _ what: String) {
        print("\(condition ? "PASS" : "FAIL"): \(what)")
        if !condition { failures += 1 }
    }

    static func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        if !condition() { check(false, "timed out waiting: \(what)") }
    }

    static func unwrap<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else {
            check(false, what)
            exit(1)
        }
        return value
    }

    static func git(_ directory: URL, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NSError(domain: "git \(arguments.joined(separator: " "))", code: Int(process.terminationStatus)) }
    }

    static func commit(_ directory: URL, _ file: String) throws {
        try "\(file)\n".write(to: directory.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try git(directory, "add", file)
        try git(directory, "commit", "-q", "-m", "Add \(file)")
    }

    static func ref(_ directory: URL, _ name: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "rev-parse", "--verify", "--quiet", name]
        process.standardOutput = output
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}
