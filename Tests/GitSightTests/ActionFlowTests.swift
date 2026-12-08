import Foundation
import GitSightCore

/// The confirmation's rules, as WorkspaceModel drives them; the views only show this state.
enum ActionFlowTests {
    /// A confirmation opens for the last click only, closes on Cancel or on leaving the repository unless it runs,
    /// keeps a failure on screen with Run disabled, and closes on success.
    static func testTheConfirmationOpensClosesAndRunsByItsRules() throws {
        var flow = ActionFlow<String>()
        // Two clicks while the first confirmation is still being prepared: the first one's never opens.
        let first = try GitWriterIntegrationTests.unwrap(flow.ask(), "a click is taken")
        let second = try GitWriterIntegrationTests.unwrap(flow.ask(), "so is another")
        try expectEqual(flow.present("remove a", for: first), false, "a confirmation an older click asked for doesn't open")
        try expectEqual(flow.present("remove b", for: second), true, "the latest click's does")
        try expectEqual(flow.pending, "remove b", "and waits")
        // Leaving the repository, the overview or another folder close it.
        flow.cancel()
        try expectEqual(flow.pending, nil, "leaving closes a waiting confirmation")
        // One being prepared when the user leaves never opens.
        let late = try GitWriterIntegrationTests.unwrap(flow.ask(), "a click is taken")
        flow.cancel()
        try expectEqual(flow.present("remove c", for: late), false, "one prepared after leaving doesn't open")

        // Running: nothing closes it, no other click is taken, and it can't run twice.
        let push = try GitWriterIntegrationTests.unwrap(flow.ask(), "a click is taken")
        flow.present("push", for: push)
        try expectEqual(flow.start(), "push", "Run starts it")
        try expectEqual(flow.start(), nil, "a second Run doesn't")
        flow.cancel()
        try expectEqual(flow.pending, "push", "leaving doesn't close a running confirmation")
        try expectEqual(flow.ask(), nil, "no other confirmation is asked for while one runs")
        flow.update("push elsewhere")
        try expectEqual(flow.pending, "push", "nor is it changed")
        // A failure keeps it open with the reason, and Run disabled.
        flow.finish(failure: "! [rejected] main -> main (fetch first)")
        try expectEqual(flow.pending, "push", "a failed run keeps the confirmation open")
        try expectEqual(flow.error, "! [rejected] main -> main (fetch first)", "with git's words")
        try expectEqual(flow.canRun, false, "and Run disabled")
        try expectEqual(flow.start(), nil, "so it can't run again")
        flow.cancel()
        try expectEqual([flow.pending == nil, flow.error == nil], [true, true], "Cancel then closes it and forgets the failure")
        // Success closes it.
        let removal = try GitWriterIntegrationTests.unwrap(flow.ask(), "a click is taken")
        flow.present("remove", for: removal)
        try expectEqual(flow.canRun, true, "a waiting confirmation may run")
        _ = flow.start()
        flow.finish(failure: nil)
        try expectEqual([flow.pending == nil, flow.isRunning], [true, false], "success closes it")
    }

    /// The sync script runs only if the confirmation showed it, and only once a worktree is gone.
    static func testTheSyncScriptRunsOnlyOnceAWorktreeIsGone() throws {
        let url = URL(fileURLWithPath: "/repos/app", isDirectory: true)
        let removal = ActionPlan(title: "", repositoryURL: url, steps: [
            .removeWorktree(URL(fileURLWithPath: "/repos/app.worktrees/x", isDirectory: true)), .deleteBranch("x", force: false)
        ], isDestructive: true)
        let push = ActionPlan(title: "", repositoryURL: url, steps: [.push(remote: "origin", branch: "x")], isDestructive: false)
        try expectEqual(removal.runsSync(shown: true, completed: true, stepsDone: []), true, "after a removal that worked")
        try expectEqual(removal.runsSync(shown: false, completed: true, stepsDone: []), false, "not when the confirmation didn't show it")
        try expectEqual(removal.runsSync(shown: true, completed: false, stepsDone: []), false, "not when git refused the removal")
        try expectEqual(removal.runsSync(shown: true, completed: false, stepsDone: [removal.commandLines[0]]), true, "after a removal, though the branch was kept")
        try expectEqual(push.runsSync(shown: true, completed: true, stepsDone: []), false, "never after a push")
    }

    /// A pull request read started later wins: an older full refresh finishing after an action's own read of one
    /// repository doesn't put back what was there before the action.
    static func testALaterPullRequestReadWins() throws {
        var reads = LatestReads<String>()
        let full = reads.begin(["app", "lib"])
        let afterPush = reads.begin(["app"])
        try expectEqual(reads.isLatest("app", full), false, "the full refresh's answer for app is older than the push's")
        try expectEqual(reads.isLatest("lib", full), true, "its answer for lib is still the latest")
        try expectEqual(reads.isLatest("app", afterPush), true, "the push's read is the latest for app")
        let next = reads.begin(["app", "lib"])
        try expectEqual(reads.isLatest("app", afterPush), false, "until a later refresh starts")
        reads.forget()
        try expectEqual(reads.isLatest("lib", next), false, "another folder forgets every read under way")
    }
}
