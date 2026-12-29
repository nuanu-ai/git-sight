<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="">
</p>

<h1 align="center">git-sight</h1>

<p align="center">
  See the work your agents left behind, in every repository at once.
</p>

Run a few coding agents for a week and your disk fills with branches nobody pushed, stashes nobody remembers, worktrees an agent created and walked away from. git does not tell you any of this unless you go into each repository and ask.

git-sight asks for you. Point it at the folder with your repositories and it shows, on one screen, whether there is unfinished work, where it is, and how long it has been sitting there.

## What it finds

| | |
| --- | --- |
| **Uncommitted files** | in any worktree, dated by the newest change |
| **Unpushed commits** | on local branches, against every remote, not just the upstream |
| **Orphaned commits** | on a detached HEAD that no branch, tag or remote holds |
| **Stashes** | by the name you gave them, or as unnamed, with the files they hold; pinned by hash, so stashing again does not shuffle them |
| **Unmerged branches** | pushed, but never made it into the default branch; squash merges count as merged |
| **Leftovers** | merged branches and the agent worktrees still holding them |

Work that exists only on this machine gets a verdict by age: **In progress** for the first three days, **Abandoned** after that (a stash after one day), **Forgotten** after a month. A pushed branch that never got merged ages slower: two weeks in progress, abandoned after that, forgotten after two months. Leftovers hold no commits the server lacks, so they are only ever **Clutter**. A leftover's worktree can still hold ignored files, such as a `.env`, and every task asks the agent to list those before removing it.

Some branches you keep on purpose, as a record of something you tried. git can't tell them from the ones an agent dropped, so git-sight asks once: select the branch and click **Keep**. A kept branch stops counting as unmerged or as a leftover while it stays at the commit you kept and the server has that commit; a new commit, a reset to another commit, or the commit leaving the server ends that. Its stashes and uncommitted files still count, and a branch with commits only on this Mac can't be kept.

Repositories are sorted by weight: size × age × risk. Size is files for uncommitted work and stashes (untracked files included), commits for unpushed and unmerged work, and one for a leftover. Age grows on a log scale: a week counts almost three times as much as today, three months about six times. Work on the server counts for less than work only on this Mac, and leftovers for less still. A branch you keep weighs nothing.

## One screen for all of it

- **Overview.** A row per repository and a bubble per kind of work, sized by how much there is and colored by its verdict. Click a bubble to open that work.
- **Worktrees, branches and stashes.** Each repository lists its worktrees, then branches without a worktree, with the ones you keep folded away at the end, then every stash with the branch it was made on, even a deleted one. Every row and chip jumps to its spot in the graph.
- **The graph.** All branches, remote branches, tags and worktrees, drawn the way VS Code draws it. Uncommitted files and stashes get rows of their own above the commit they sit on. Commits the server lacks sit on an orange band.
- **Live.** An FSEvents watcher rereads only the repository that changed. Edits, commits and stashes show up within a second, and repositories touched in the last 15 minutes move up under "Live now".
- **Files and diffs.** Click a row in the graph and its files open under it. Click a file and its diff opens below. A picture shows before and after, side by side, with its size in pixels and on disk.
- **Context menus.** Right-click a file, a commit, a branch, a stash or a worktree to copy its path, hash or name, or to show it in Finder.
- **A task for your agent.** A button copies a self-contained request: what was found, where, and what to do. There is one for a repository and one for the selected branch or worktree, and next to the Leftovers total, one for every merged branch on screen that holds nothing else, with the worktrees that hold them. Branches that only look squash-merged are listed apart, for the agent to check that their changes are still in the base. Every task asks the agent to wait for your go-ahead before deleting anything. A branch you keep is left out, or, when it still holds other work, named as one the agent must not delete.
- **Readable.** ⌘+ and ⌘− scale all text, the graph included.

## Read-only, and it means it

Every git call runs with `--no-optional-locks`, hooks pointed at `/dev/null`, fsmonitor and signature checks off, and `GIT_*` variables stripped from the environment. Every network transport is switched off, so a partial clone never fetches a missing object into the repository, on any git version. Filter drivers from a repository's own config are switched off; diffs go through plumbing with `--no-ext-diff --no-textconv`, so the index is never rewritten. Pictures come through `cat-file`, which runs no filter, and one over 20 MB is not loaded. Squash merges are found by comparing files, not by test-merging, which would write objects. A repository's config cannot make git-sight run a program, with one exception: git-sight reads the list of filters first and then has git compare files with those switched off, so a filter that another program adds between the two, by editing the config or by switching to a branch that includes more of it, can still run. The branches you keep are stored in git-sight's own settings, never in a repository. The context menus copy text, show a file or a folder in Finder, or hand a folder to Terminal or a link to the browser. They never open a file from a repository. Integration tests plant hooks, fsmonitor daemons, signing programs, filters and diff drivers, and check that none of them fire and the index stays as it was.

## Build

macOS 14 or later. Command Line Tools are enough.

```sh
sh Scripts/package_app.sh
open Artifacts/GitSight.app
```

## Develop

```sh
swift run GitSightTests                 # integration tests against real git repositories
python3 Scripts/make_demo_workspace.py  # a folder of made-up repositories, one per verdict
sh Scripts/render_window.sh window.png .build/DemoWorkspace search-api unmerged 1360 860 light
```

`swift test` needs Xcode, so the tests are a plain executable. Every test lands red first, then green with the mutants it killed named in the commit. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Releasing

The app updates itself with [Sparkle](https://sparkle-project.org). Every hour it reads `appcast.xml` from `main`, and when a new version is out, an update button appears in the window.

Updates are signed with an EdDSA key. The public half is `SUPublicEDKey` in `Resources/Info.plist`. The private half lives only in 1Password, at `op://Private/git-sight Sparkle key/private key`, and the release script reads it with the [1Password CLI](https://developer.1password.com/docs/cli/). Set `SPARKLE_KEY_REF` to read it from somewhere else. If the key is lost, installed copies will refuse every later update, so don't delete that item.

For each release:

```sh
sh Scripts/release.sh 1.3
```

The script sets the version, builds the app, signs it with the Developer ID certificate in the keychain, has Apple notarize it and staples the ticket, then signs `Artifacts/GitSight-1.3.zip` for Sparkle, adds it to `appcast.xml`, and prints the commands that publish it. It publishes nothing itself. Upload the zip before pushing `main`, so the appcast never points at a file that isn't there yet.

Notarization reads its credentials from a keychain profile, made once:

```sh
xcrun notarytool store-credentials git-sight --apple-id <your Apple ID> --team-id 9TGK2Y68S6
```

`SIGN_IDENTITY` and `NOTARY_PROFILE` point the script at another certificate or profile. `sh Scripts/package_app.sh` on its own signs ad hoc, which is enough to run the app on the Mac that built it.

## License

MIT
