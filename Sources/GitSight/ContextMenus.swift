import AppKit
import GitSightCore
import SwiftUI

// Every item reads, copies, or hands a file or folder to another app; none writes to a repository.
// SwiftUI builds a menu when it opens, so what it offers is true at that moment.

/// A changed file, in the graph's file list and over the file opened below it.
struct FileActions: View {
    let model: WorkspaceModel
    let file: CommitFileSnapshot

    var body: some View {
        if case .uncommitted(let worktree) = model.openRow {
            let url = worktree.appendingPathComponent(file.path)
            // One file may be listed twice, as deleted from git and as untracked; the deleted one has nothing to show.
            if file.status != "D", FileManager.default.fileExists(atPath: url.path) {
                Button("Show in Finder") { Workspace.reveal(url) }
                Button("Open") { NSWorkspace.shared.open(url) }
                Divider()
            }
            Button("Copy Path") { Workspace.copy(url.path) }
        } else {
            // A commit or a stash holds a version of its own; the main worktree may still have the file.
            if let url = model.selectedRepository?.worktrees.first(where: \.isMain)?.path.appendingPathComponent(file.path),
               FileManager.default.fileExists(atPath: url.path) {
                Button("Show in Finder") { Workspace.reveal(url) }
                Divider()
            }
            Button("Copy Path") { Workspace.copy(file.path) }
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
        if !commit.isUnpushed, let remote = model.selectedRepository?.remoteWebURL, remote.host?.lowercased() == "github.com" {
            Divider()
            Button("Open on github.com") { NSWorkspace.shared.open(remote.appendingPathComponent("commit/\(commit.fullHash)")) }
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
