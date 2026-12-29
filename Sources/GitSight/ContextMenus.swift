import AppKit
import GitSightCore
import SwiftUI

// Every item copies text, shows a file or folder in Finder, or hands a folder to Terminal or a link to the browser;
// none writes to a repository or opens a file it holds.
// SwiftUI builds a menu when it opens, so what it offers is true at that moment.

/// A changed file, in the graph's file list and over the file opened below it.
struct FileActions: View {
    let model: WorkspaceModel
    let file: CommitFileSnapshot

    var body: some View {
        if case .uncommitted(let worktree) = model.openRow {
            // One file may be listed twice, as deleted from git and as untracked; the deleted one has nothing to show.
            if file.status != "D" { RevealItem(path: file.path, worktree: worktree) }
            Button("Copy Path") { Workspace.copy(worktree.appendingPathComponent(file.path).path) }
        } else {
            // A commit or a stash holds a version of its own; the main worktree may still have the file.
            if let worktree = model.selectedRepository?.worktrees.first(where: \.isMain)?.path {
                RevealItem(path: file.path, worktree: worktree)
            }
            Button("Copy Path") { Workspace.copy(file.path) }
        }
    }
}

/// Shows a file in Finder. There is no item to open it: the system would run a script or an app a repository holds.
private struct RevealItem: View {
    let path: String
    let worktree: URL

    var body: some View {
        if WorktreeFile.url(of: path, in: worktree) != nil {
            Button("Show in Finder") {
                // A menu may stay open while the file changes.
                if let url = WorktreeFile.url(of: path, in: worktree) { Workspace.reveal(url) }
            }
            Divider()
        }
    }
}

/// A worktree or a branch in the repository's list.
struct PlaceActions: View {
    let model: WorkspaceModel
    let repository: RepositorySnapshot
    let place: WorkPlace

    var body: some View {
        if let worktree = place.worktree {
            FolderActions(url: worktree.path)
            Divider()
            Button("Copy Path") { Workspace.copy(worktree.path.path) }
        }
        if let branch = place.branchName {
            Button("Copy Branch Name") { Workspace.copy(branch) }
        }
        if !place.pieces.isEmpty || place.canKeep { Divider() }
        if !place.pieces.isEmpty { CopyTaskItem(model: model, place: place) }
        if place.canKeep {
            Button(place.isKept ? "Stop Keeping" : "Keep") { model.toggleKeep(place, in: repository) }
        }
    }
}

struct StashActions: View {
    let model: WorkspaceModel
    let hash: String

    var body: some View {
        Button("Copy Stash Commit") { Workspace.copy(hash) }
        if let repository = model.selectedRepository, let place = WorkspaceModel.owner(of: .stash(hash), in: repository) {
            Divider()
            CopyTaskItem(model: model, place: place)
        }
    }
}

struct CommitActions: View {
    let model: WorkspaceModel
    let commit: CommitSnapshot

    var body: some View {
        Button("Copy Commit Hash") { Workspace.copy(commit.fullHash) }
        Button("Copy Message") { model.copyMessage(of: commit) }
        if !commit.isUnpushed, let page = model.selectedRepository?.gitHubURL(ofCommit: commit.fullHash) {
            Divider()
            Button("Open on github.com") { NSWorkspace.shared.open(page) }
        }
    }
}

/// A worktree's folder, on the row of its uncommitted files too.
struct FolderActions: View {
    let url: URL

    var body: some View {
        Button("Show in Finder") { Workspace.reveal(url) }
        Button("Open in Terminal") { Workspace.openTerminal(at: url) }
    }
}

/// The same task as the button over the graph copies, which shows its checkmark if the place is selected.
private struct CopyTaskItem: View {
    let model: WorkspaceModel
    let place: WorkPlace

    var body: some View {
        Button("Copy Task") { model.copy(model.task(for: place) ?? "", id: place.id) }
    }
}
