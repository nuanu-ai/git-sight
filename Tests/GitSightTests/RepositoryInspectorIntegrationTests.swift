import Darwin
import Foundation
import GitSightCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ behavior: String) throws {
    guard actual == expected else {
        throw TestFailure(description: "\(behavior): expected \(expected), got \(actual)")
    }
}

func runGit(in repositoryURL: URL, _ arguments: [String], environment: [String: String] = [:]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = repositoryURL
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw TestFailure(description: "git \(arguments.joined(separator: " ")) failed")
    }
}

@main
enum RepositoryInspectorIntegrationTests {
    static func main() async {
        var failures = 0
        await run(
            name: "inspection never runs repository hooks",
            GitSafetyIntegrationTests.testInspectionNeverRunsRepositoryHooks,
            failures: &failures
        )
        await run(
            name: "gone upstream does not hide repository",
            GitSafetyIntegrationTests.testGoneUpstreamDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "each branch is compared with its own upstream",
            RepositorySnapshotIntegrationTests.testEachBranchIsComparedWithItsOwnUpstream,
            failures: &failures
        )
        await run(name: "inspector reports untracked files", testInspectorReportsUntrackedFilesInRepository, failures: &failures)
        await run(
            name: "linked worktrees report through their main repository",
            RepositoryDiscoveryIntegrationTests.testLinkedWorktreesReportThroughTheirMainRepository,
            failures: &failures
        )
        await run(
            name: "folder deleted during the walk is not a problem",
            RepositoryDiscoveryIntegrationTests.testFolderDeletedDuringTheWalkIsNotAProblem,
            failures: &failures
        )
        await run(
            name: "broken repository does not cancel scan",
            RepositoryScannerIntegrationTests.testBrokenRepositoryDoesNotCancelScan,
            failures: &failures
        )
        await run(
            name: "cancellation stops blocked repository inspection",
            RepositoryScannerIntegrationTests.testCancellationStopsBlockedRepositoryInspection,
            failures: &failures
        )
        await run(
            name: "inspector reports repository objects without changing filesystem",
            RepositorySnapshotIntegrationTests.testReportsRepositoryObjectsWithoutChangingFilesystem,
            failures: &failures
        )
        await run(
            name: "missing linked worktree does not hide repository",
            RepositorySnapshotIntegrationTests.testMissingLinkedWorktreeDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "emptied linked worktree does not hide repository",
            RepositorySnapshotIntegrationTests.testEmptiedLinkedWorktreeDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "inherited Git environment cannot redirect inspection",
            RepositorySnapshotIntegrationTests.testGitEnvironmentCannotRedirectInspection,
            failures: &failures
        )
        await run(
            name: "commit topology has stable parent edges and distinct rails",
            CommitTopologyIntegrationTests.testMergeCommitHasStableParentEdgesAndDistinctRails,
            failures: &failures
        )
        await run(
            name: "independent lane survives interleaved merge parents",
            CommitTopologyIntegrationTests.testIndependentLaneSurvivesInterleavedMergeParents,
            failures: &failures
        )
        await run(
            name: "inspector reports files changed by selected commit",
            ChangedFilesIntegrationTests.testReportsFilesChangedBySelectedCommit,
            failures: &failures
        )
        for (name, test) in [
            ("each piece of work has its own verdict", RepositoryScoringIntegrationTests.testEachPieceOfWorkHasItsOwnVerdict),
            ("old branches on the server are stale, not lost", RepositoryScoringIntegrationTests.testOldBranchesOnTheServerAreStaleNotLost),
            ("unpushed work ages from in progress to critical", RepositoryScoringIntegrationTests.testUnpushedWorkAgesFromInProgressToCritical),
            ("old uncommitted work is risk while origin is still", RepositoryScoringIntegrationTests.testOldUncommittedWorkIsRiskWhileOriginIsStill),
            ("worktrees matter only for work they hold", RepositoryScoringIntegrationTests.testWorktreesMatterOnlyForWorkTheyHold),
            ("repository without remote is flagged once", RepositoryScoringIntegrationTests.testRepositoryWithoutRemoteIsFlaggedOnce),
            ("branch deleted on the server is a notice", RepositoryScoringIntegrationTests.testBranchDeletedOnServerIsANotice),
            ("bare repository with worktrees is one repository", RepositoryScannerIntegrationTests.testBareRepositoryWithWorktreesIsOneRepository),
            ("a bare clone in a .git folder is bare", RepositoryScannerIntegrationTests.testABareCloneInADotGitFolderIsBare),
            ("scan inspects more repositories than cores", RepositoryScannerIntegrationTests.testScanInspectsMoreRepositoriesThanCores),
            ("history ends where work left the server", CommitTopologyIntegrationTests.testHistoryEndsWhereWorkLeftTheServer),
            ("cut-off history does not claim the server has it", CommitTopologyIntegrationTests.testCutOffHistoryDoesNotClaimTheServerHasIt),
            ("history reads revisions shadowed by file names", CommitTopologyIntegrationTests.testHistoryReadsRevisionsShadowedByFileNames),
            ("parent lines cross no other commit", CommitTopologyIntegrationTests.testParentLinesCrossNoOtherCommit),
            ("commits name their branches and tags", CommitTopologyIntegrationTests.testCommitsNameTheirBranchesAndTags),
            ("repository history shows every branch and what is not on the server", CommitTopologyIntegrationTests.testRepositoryHistoryShowsEveryBranchAndWhatIsNotOnTheServer),
            ("branch history keeps what the server has below local work", CommitTopologyIntegrationTests.testBranchHistoryKeepsWhatTheServerHasBelowLocalWork),
            ("the checked-out graph leaves other branches out", CommitTopologyIntegrationTests.testCheckedOutHistoryLeavesOtherBranchesOut),
            ("history reads further when asked for more", CommitTopologyIntegrationTests.testHistoryReadsFurtherWhenAskedForMore),
            ("branches that merged main are drawn beside it by date", CommitTopologyIntegrationTests.testBranchesThatMergedMainAreDrawnBesideItByDate),
            ("own commits stay the same as more history loads", CommitTopologyIntegrationTests.testOwnCommitsStayTheSameAsMoreHistoryLoads),
            ("reading never runs programs from repository config", GitSafetyIntegrationTests.testReadingNeverRunsProgramsFromRepositoryConfig),
            ("a worktree's own config runs no program", GitSafetyIntegrationTests.testAWorktreesOwnConfigRunsNoProgram),
            ("filters the user set up still apply", GitSafetyIntegrationTests.testFiltersTheUserSetUpStillApply),
            ("diffs read any file as git stores it", FileDiffIntegrationTests.testDiffsReadAnyFileAsGitStoresIt),
            ("work not in the base branch is unfinished", UnfinishedWorkIntegrationTests.testWorkNotInTheBaseBranchIsUnfinished),
            ("fork merges into the repository it forked", UnfinishedWorkIntegrationTests.testForkMergesIntoTheRepositoryItForked),
            ("fresh leftovers give no age", UnfinishedWorkIntegrationTests.testFreshLeftoversGiveNoAge),
            ("partial clones fetch nothing", UnfinishedWorkIntegrationTests.testPartialClonesFetchNothing),
            ("branches in use are not leftovers", UnfinishedWorkIntegrationTests.testBranchesInUseAreNotLeftovers),
            ("leftovers are the merged branches that can go", UnfinishedWorkIntegrationTests.testLeftoversAreTheMergedBranchesThatCanGo),
            ("merge is read again when the base moves", UnfinishedWorkIntegrationTests.testMergeIsReadAgainWhenTheBaseMoves),
            ("a clone deepened later is read again", UnfinishedWorkIntegrationTests.testDeepenedCloneIsReadAgain),
            ("a branch naming no commit leaves the rest readable", UnfinishedWorkIntegrationTests.testBranchNamingNoCommitLeavesTheRestReadable),
            ("work lands in the integration branch", UnfinishedWorkIntegrationTests.testWorkLandsInTheIntegrationBranch),
            ("a stale integration branch is not the base", UnfinishedWorkIntegrationTests.testStaleIntegrationBranchIsNotTheBase),
            ("a branch named like a line still holds work", UnfinishedWorkIntegrationTests.testBranchNamedLikeALineStillHoldsWork),
            ("staging for QA is not the base", UnfinishedWorkIntegrationTests.testStagingForQAIsNotTheBase),
            ("branches merged into the integration branch are done", UnfinishedWorkIntegrationTests.testBranchesMergedIntoTheIntegrationBranchAreDone),
            ("one branch on a far line does not move the base", UnfinishedWorkIntegrationTests.testOneBranchOnAFarLineDoesNotMoveTheBase),
            ("a hotfix merged into the default branch is done", UnfinishedWorkIntegrationTests.testHotfixMergedIntoTheDefaultBranchIsDone),
            ("a default on develop keeps main as the release line", UnfinishedWorkIntegrationTests.testDefaultOnDevelopKeepsMainAsTheReleaseLine),
            ("diffs show what changed line by line", FileDiffIntegrationTests.testDiffsShowWhatChangedLineByLine),
            ("random histories draw without crossings", CommitTopologyIntegrationTests.testRandomHistoriesDrawWithoutCrossings),
            ("a line that ends lets the lines right of it move left", CommitTopologyIntegrationTests.testEndedLineLetsTheOthersMoveLeft),
            ("lines keep the color of the commit that started them", CommitTopologyIntegrationTests.testLinesKeepTheColorOfTheCommitThatStartedThem),
            ("uncommitted and stashed files are listed", ChangedFilesIntegrationTests.testReportsUncommittedAndStashedFiles),
            ("stash keeps its files when another is pushed", ChangedFilesIntegrationTests.testStashKeepsItsFilesWhenAnotherIsPushed),
            ("watcher reports only the repository that changed", RepositoryWatcherIntegrationTests.testReportsOnlyTheRepositoryThatChanged),
            ("watcher reports a worktree outside the folder as its repository", RepositoryWatcherIntegrationTests.testReportsAWorktreeOutsideTheFolderAsItsRepository),
            ("latest change follows the newest work", RecentChangeIntegrationTests.testLatestChangeFollowsTheNewestWork),
            ("watcher ignores files git ignores", RepositoryWatcherIntegrationTests.testIgnoredFilesAreNotChanges),
            ("watcher reports a repository in the temporary folder", RepositoryWatcherIntegrationTests.testReportsARepositoryInTheTemporaryFolder),
            ("a dropped watcher stops reporting", RepositoryWatcherIntegrationTests.testDroppedWatcherStopsReporting),
            ("stashes know their branch and commit", WorkPlaceIntegrationTests.testStashesKnowTheirBranchAndCommit),
            ("work is listed where it sits", WorkPlaceIntegrationTests.testWorkIsListedWhereItSits),
            ("commits on a detached HEAD are their worktree's work", WorkPlaceIntegrationTests.testCommitsOnADetachedHeadAreTheirWorktreesWork),
            ("a stash is as big as its files", WorkPlaceIntegrationTests.testStashIsAsBigAsItsFiles),
            ("stashes with any names are read", WorkPlaceIntegrationTests.testStashesWithAnyNamesAreRead),
            ("messages are read as written whatever the encoding", WorkPlaceIntegrationTests.testMessagesAreReadAsWrittenWhateverTheEncoding),
            ("weight and lead say how bad it is", WorkPlaceIntegrationTests.testWeightAndLeadSayHowBadItIs),
            ("kept work counts for nothing", KeptBranchIntegrationTests.testKeptWorkCountsForNothing),
            ("findings do not hang on weight", KeptBranchIntegrationTests.testFindingsDoNotHangOnWeight),
            ("keeping a branch hides nothing else", KeptBranchIntegrationTests.testKeepingHidesNothingElse),
            ("kept follows the mark", KeptBranchIntegrationTests.testKeptFollowsTheMark),
            ("a mark holds while the branch is at its commit", KeptBranchIntegrationTests.testMarkHoldsWhileTheBranchIsAtItsCommit),
            ("a mark follows the repository, not its path", KeptBranchIntegrationTests.testMarkFollowsTheRepositoryNotItsPath),
            ("stored marks read whatever was stored", KeptBranchIntegrationTests.testStoredMarksReadWhateverWasStored),
            ("names in a task are data", AgentTaskIntegrationTests.testNamesInATaskAreData),
            ("a worktree's removal lists its ignored files first", AgentTaskIntegrationTests.testWorktreeRemovalListsIgnoredFilesFirst),
            ("a stash's task shows what was staged", AgentTaskIntegrationTests.testAStashTaskShowsWhatWasStaged),
            ("a task names the commit each branch was at", AgentTaskIntegrationTests.testATaskNamesTheCommitEachBranchWasAt),
            ("a look-alike merge is never called certain", AgentTaskIntegrationTests.testALookAlikeMergeIsNeverCalledCertain),
            ("the repository's task puts each note under its place", AgentTaskIntegrationTests.testTheRepositoryTaskPutsEachNoteUnderItsPlace),
            ("every task waits for confirmation", AgentTaskIntegrationTests.testEveryTaskWaitsForConfirmation),
            ("a place's task says what it holds", AgentTaskIntegrationTests.testAPlaceTaskSaysWhatItHolds),
            ("a task says how old the work is", AgentTaskIntegrationTests.testATaskSaysHowOldTheWorkIs),
            ("the server's default branch is never a leftover", UnfinishedWorkIntegrationTests.testTheServersDefaultBranchIsNeverALeftover),
            ("a branch from a merged side branch is merged only with its changes", UnfinishedWorkIntegrationTests.testABranchFromAMergedSideBranchIsMergedOnlyWithItsChanges),
            ("a long history still finds a squashed branch", UnfinishedWorkIntegrationTests.testALongHistoryStillFindsASquashedBranch),
            ("without a base nothing is merged", UnfinishedWorkIntegrationTests.testWithoutABaseNothingIsMerged),
            ("a worktree with a newline in its name is read whole", UnfinishedWorkIntegrationTests.testAWorktreeWithANewlineInItsNameIsReadWhole),
            ("a commit shows its picture before and after", ImageDiffIntegrationTests.testACommitShowsItsPictureBeforeAndAfter),
            ("uncommitted work shows its picture before and after", ImageDiffIntegrationTests.testUncommittedWorkShowsItsPictureBeforeAndAfter),
            ("a stash shows its picture before and after", ImageDiffIntegrationTests.testAStashShowsItsPictureBeforeAndAfter),
            ("a file that is no picture is not shown as one", ImageDiffIntegrationTests.testAFileThatIsNoPictureIsNotShownAsOne),
            ("a huge picture is not loaded whole", ImageDiffIntegrationTests.testAHugePictureIsNotLoadedWhole),
            ("showing a picture runs no program from the repository", ImageDiffIntegrationTests.testShowingAPictureRunsNoProgramFromTheRepository),
            ("a commit's message is read whole", CommitTopologyIntegrationTests.testACommitsMessageIsReadWhole),
            ("a commit's text forges no commit", GitSafetyIntegrationTests.testACommitsTextForgesNoCommit),
            ("a repository's names are never options", GitSafetyIntegrationTests.testARepositorysNamesAreNeverOptions),
            ("an option is no revision", GitSafetyIntegrationTests.testAnOptionIsNoRevision),
            ("a path stays in its worktree", ImageDiffIntegrationTests.testAPathStaysInItsWorktree),
            ("a huge diff is read only so far", FileDiffIntegrationTests.testAHugeDiffIsReadOnlySoFar),
            ("a commit's GitHub page is built from owner and repository", RepositorySnapshotIntegrationTests.testACommitsGitHubPageIsBuiltFromOwnerAndRepository),
            ("a base named like a format runs nothing", GitSafetyIntegrationTests.testABaseNamedLikeAFormatRunsNothing),
            ("filters that look alike are each switched off", GitSafetyIntegrationTests.testFiltersThatLookAlikeAreEachSwitchedOff),
            ("an upstream is a reference, not an expression", GitSafetyIntegrationTests.testAnUpstreamIsAReferenceNotAnExpression),
            ("a file named like a revision hides nothing", GitSafetyIntegrationTests.testAFileNamedLikeARevisionHidesNothing),
            ("an untracked file is all new", FileDiffIntegrationTests.testAnUntrackedFileIsAllNew),
            ("a cut diff shows whole lines only", FileDiffIntegrationTests.testACutDiffShowsWholeLinesOnly),
            ("any remote is read without a crash", RepositorySnapshotIntegrationTests.testAnyRemoteIsReadWithoutACrash),
            ("watcher reports a file named like a pattern", RepositoryWatcherIntegrationTests.testAFileNamedLikeAPatternIsReported),
            ("watcher reports a file named with a leading accent", RepositoryWatcherIntegrationTests.testAFileNamedWithALeadingAccentIsReported),
            ("a branch named with a leading accent is read", NameIntegrationTests.testABranchNamedWithALeadingAccentIsRead),
            ("branches that look alike stay apart", NameIntegrationTests.testBranchesThatLookAlikeStayApart),
            ("files that look alike stay apart", NameIntegrationTests.testFilesThatLookAlikeStayApart),
            ("a remote is rewritten as git rewrites it", RepositorySnapshotIntegrationTests.testARemoteIsRewrittenAsGitRewritesIt),
            ("a diff cut at its limit ends with a line", FileDiffIntegrationTests.testADiffCutAtItsLimitEndsWithALine),
            ("a file is read under the name git has for it", NameIntegrationTests.testAFileIsReadUnderTheNameGitHasForIt),
            ("a branch is merged only with its own file", NameIntegrationTests.testABranchIsMergedOnlyWithItsOwnFile),
            ("an edited file is compared under the name git has for it", NameIntegrationTests.testAnEditedFileIsComparedUnderTheNameGitHasForIt),
            ("a file the disk names otherwise is not new", NameIntegrationTests.testAFileTheDiskNamesOtherwiseIsNotNew),
            ("a branch is read under the name git has for it", NameIntegrationTests.testABranchIsReadUnderTheNameGitHasForIt),
            ("a branch on a disk that rewrites names is still current", NameIntegrationTests.testABranchOnADiskThatRewritesNamesIsStillCurrent)
        ] {
            await run(name: name, test, failures: &failures)
        }
        if failures > 0 { exit(1) }
    }

    private static func run(name: String, _ test: () async throws -> Void, failures: inout Int) async {
        do {
            try await test()
            print("PASS: \(name)")
        } catch {
            failures += 1
            FileHandle.standardError.write(Data("FAIL: \(name): \(error)\n".utf8))
        }
    }

    private static func testInspectorReportsUntrackedFilesInRepository() throws {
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
        try runGit(in: repositoryURL, ["init"])
        try "uncommitted work\n".write(
            to: repositoryURL.appendingPathComponent("untracked.txt"),
            atomically: true,
            encoding: .utf8
        )

        let nestedURL = repositoryURL.appendingPathComponent("nested", isDirectory: true)
        try fileManager.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try "one\n".write(to: nestedURL.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "two\n".write(to: nestedURL.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.dirtyFileCount, 3, "untracked files are counted individually inside new directories")
        try expectEqual(snapshot.worktrees.map(\.head), [nil], "a branch with no commits yet is at no commit")
    }
}
