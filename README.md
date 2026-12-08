<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="">
</p>

<h1 align="center">git-sight</h1>

<p align="center">
  See the work your agents left behind, in every repository at once.
</p>

Run a few coding agents for a week and your disk fills with branches nobody pushed, stashes nobody remembers, worktrees an agent created and walked away from. git does not tell you any of this unless you go into each repository and ask.

git-sight asks for you. Point it at the folder with your repositories and it shows, on one screen, whether there is unfinished work, where it is, and how long it has been sitting there. A folder named `archive` right inside it is skipped, so archived projects stay out of the way.

## What it finds

| | |
| --- | --- |
| **Uncommitted files** | in any worktree, dated by the newest change |
| **Unpushed commits** | on local branches, against every remote, not just the upstream |
| **Orphaned commits** | on a detached HEAD that no branch, tag or remote holds |
| **Stashes** | pinned by hash, so stashing again does not shuffle them |
| **Unmerged branches** | pushed, but never made it into the default branch; squash merges count as merged |
| **Leftovers** | merged branches and the agent worktrees still holding them |

Work that exists only on this machine gets a verdict by age: **In progress** for the first three days, **Abandoned** after that (a stash after one day), **Forgotten** after a month. A pushed branch that never got merged ages slower: two weeks in progress, abandoned after that, forgotten after two months. Leftovers lose nothing, so they are only ever **Clutter**.

Repositories are sorted by weight: size × age × risk. Size is files for uncommitted work and commits for the rest. Age grows on a log scale: a week counts almost three times as much as today, three months about six times. Work on the server counts for less than work only on this Mac, and leftovers for less still.

## One screen for all of it

- **Overview.** A row per repository and a bubble per kind of work, sized by how much there is and colored by its verdict. Click a bubble to open that work.
- **Worktrees and branches.** Each repository lists its worktrees, then branches without a worktree, then stashes whose branch is gone. Every chip jumps to its spot in the graph.
- **The graph.** All branches, remote branches, tags and worktrees, drawn the way VS Code draws it. Uncommitted files and stashes get rows of their own above the commit they sit on. Commits the server lacks sit on an orange band.
- **Live.** An FSEvents watcher rereads only the repository that changed. Edits, commits and stashes show up within a second, and repositories touched in the last 15 minutes move up under "Live now".
- **Files and diffs.** Click a row in the graph and its files open under it. Click a file and its diff opens below.
- **Pull requests.** A branch pushed to GitHub shows the pull request of the branch it tracks there: its number, whether it is open, a draft, merged or closed, how its checks went and what review decided. Click it to open the pull request. A fork asks its `upstream` remote, a clone `origin`. They are read with the [GitHub CLI](https://cli.github.com), which has to be installed and logged in (`brew install gh`, `gh auth login`): with a scan, at most every four minutes, and on ⇧⌘R.
- **Actions.** Under the selection, and in each row's context menu: open the worktree in VS Code, open or create its branch's pull request on GitHub, push the branch, remove the worktree. A push or a removal first shows the exact commands and runs only on Run; removing a merged leftover's worktree can delete its branch too. A button that doesn't apply says why in its tooltip. If the chosen folder has `.workspaces/sync_workspaces.py`, it runs with `python3 -I` after a worktree goes, to update your VS Code workspaces; the sheet lists it with the commands. It is skipped when the folder is itself a git repository or a repository tracks the script: then it is that repository's code, not yours.
- **A task for your agent.** One button copies a self-contained request: what was found, where, and what to do; a branch's request links its pull request. It always asks the agent to wait for your go-ahead before deleting anything.
- **Readable.** ⌘+ and ⌘− scale all text, the graph included.

## Read-only, unless you click

Reading never changes a repository. Every git call that reads runs with `--no-optional-locks`, hooks pointed at `/dev/null`, fsmonitor and signature checks off, and `GIT_*` variables stripped from the environment. Filter drivers from a repository's own config are switched off; diffs go through plumbing with `--no-ext-diff --no-textconv`, so the index is never rewritten. Squash merges are found by comparing files, not by test-merging, which would write objects. A repository's config cannot make git-sight run a program. Pull requests come from `gh pr list`, which only reads from GitHub. Integration tests plant hooks, fsmonitor daemons, signing programs, filters and diff drivers, and check that none of them fire and the index stays as it was.

Writing happens only on a click, after a sheet shows the exact commands, and only these:

- `git push -u --no-follow-tags --recurse-submodules=check <remote> refs/heads/<branch>:refs/heads/<branch>`, in the worktree that has the branch. The remote is the branch's pushRemote, else `remote.pushDefault`, else the remote holding a branch of its name, else origin. Both sides are named, so no push refspec in your config can force it or send it elsewhere, and no tags or submodules go along. A branch started from `origin/main` is a first push under its own name, however far main has moved.
- `git worktree remove <path>`, and with it, for a merged leftover, `git branch -d <branch>`.

Nothing is forced: git rejects a push that would drop commits on the server and keeps a worktree with changes. The one exception is `git branch -D` for a branch git-sight found merged by its changes, as a squash merge leaves it; the sheet says so. Just before running, git-sight checks again: a worktree whose HEAD moved, whose detached commits no branch holds any more, or where git ignores more than the sheet named, stays, and a branch no longer at the commit found merged stays. The sheet names what git ignores in a worktree, since it goes with the folder. The main worktree, the base branch and a branch behind its upstream are never offered. These run as your own git would: your hooks run, pre-push included, and your config and SSH agent apply; Homebrew's folders are added to PATH for them. The git is the one git-sight reads with, from the Command Line Tools (DEVELOPER_DIR, else the folder `xcode-select` chose, else `/usr/bin/git`), not the first git on your PATH. git's error is shown with credentials and tokens hidden.

## Known limitations

- A repository moved into `archive/` can still show up through a linked worktree that lives outside `archive/`: the scan finds the worktree and reports it through its main repository.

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
python3 Scripts/generate_icon.py && iconutil -c icns Artifacts/AppIcon.iconset -o Resources/AppIcon.icns  # redraw the icon; needs Pillow
sh Scripts/render_window.sh window.png .build/DemoWorkspace search-api unmerged 1360 860 light
sh Scripts/render_window.sh prs.png .build/DemoWorkspace search-api unmerged 1360 860 dark prs  # the repository alone, with made-up pull requests
sh Scripts/render_window.sh sheet.png .build/DemoWorkspace search-api leftover 600 400 light sheet  # the confirmation sheet alone
sh Scripts/actions_e2e.sh               # push, a rejected push, a worktree removal and the sync script, on a throwaway repository
```

`swift test` needs Xcode, so the tests are a plain executable. Every test lands red first, then green with the mutants it killed named in the commit. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Updates

This is a personal build of [nuanu-ai/git-sight](https://github.com/nuanu-ai/git-sight). It does not update itself: pull and run `sh Scripts/package_app.sh` again. It has its own bundle identifier, `com.kolkovsky.git-sight`, so it shares no settings or permissions with the original app.

## License

MIT
