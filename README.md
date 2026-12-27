# Headroom

Headroom is a native macOS storage inspector for developer machines. See which project grew, recognize build outputs by tool or language, and review what a cleanup would touch.

![Headroom showing build outputs and the Godot import inspector for a fictional game project](screenshots/headroom-demo.png)

*Demo screenshot with fictional projects, paths and sizes.*

## What it looks for

| Group | Examples | Why it grows |
|---|---|---|
| Build outputs | `node_modules`, `.venv`, `target`, `.godot`, Bazel output roots, `.runtime` | Every task or test gets its own copy |
| Tool caches | Go, uv, pip, npm, pnpm, Homebrew, Bazel, Chrome, Claude scratch | Never trimmed, or trimmed slowly |
| VMs & containers | Colima profiles, Lima, Docker Desktop | One per experiment, left stopped |
| Models & datasets | Hugging Face, GGUF files, large archives | Downloaded once, forgotten |
| Logs and installers | Large `.log` files, old `.dmg`s, downloaded updates | Retry loops; updates |
| Workspaces | Codex tasks, T3 and Claude worktrees, project folders | Old runs, often with work that exists nowhere else |
| Agent history | Codex, Claude Code, T3 and Gemini data | Shown, never removed |

## Explore a workspace

Choose **Workspaces** and click a row to measure the current folder, including hidden files and nested build outputs. The checkbox selects items for cleanup separately. Small workspaces appear individually after a fresh scan.

- **Contents** ranks the immediate folders and files by allocated space. Open a folder to see its breakdown. The up arrow goes back one level and the home icon returns to the workspace root.
- **Largest files** ranks files throughout the open folder. Filter by name or right-click to jump to the containing folder.
- **File types** totals each extension. Select one to see its files.

The explorer is read-only. It measures the selected workspace on demand, keeps its tree in memory while open and can refresh independently of a full scan. Links are not followed. Hard links count once per workspace, so the live total can differ from the main scan, which counts shared files once across the Mac.

## Deep cleanup and external backups

The overview offers **Deep cleanup** across categories. It starts with safe candidates and adds individual installers and unfamiliar caches unchanged for 30 days. Deselect anything you want to keep. Review items require explicit confirmation. The CLI safe selection excludes review items.

The scanner surfaces large files and models from 100 MB and unfamiliar caches and temporary folders from 50 MB. **Apps & media** shows read-only totals for applications, app support, media and Trash where macOS grants access.

For an eligible single file or folder in your home directory, open its details or right-click it and choose **Archive to drive…**. Connect a writable external volume with enough room for the compressed archive and a temporary full extraction. Headroom creates an unencrypted tar.gz under `Headroom Backups`, tests extraction, compares file contents and link targets, and rechecks cleanup permissions before moving the original to Trash. Empty Trash in Finder to reclaim space.

Open **Backups** and click **Restore** to recover to the original path. The parent folder must still exist and the destination must be vacant. The drive retains its copy. Keep the local Headroom data folder for the backup index and SHA-256 checksums. If the index is lost, the archives can still be opened manually. The verification covers file data and folder structure, not every macOS metadata attribute.

## Statuses

- **Safe to remove**: rebuilds or downloads again.
- **Check first**: might matter. The app asks you to confirm you looked.
- **In use**: a process or login job is using it.
- **Leave alone**: git tracks it, it holds work found nowhere else, or you protected it.

## Before anything is removed

Every check runs again at the moment of cleanup, not just at scan time:

- The path is a real folder Headroom manages: no symbolic links, nothing directly in your home folder is permanently deleted, and keys are never touched.
- No process has it open and no login job uses it. A build folder whose project is busy is refused.
- Git doesn't track anything in it, and it holds no commits or changes that exist only on this Mac. A remote that is a local path or `localhost` doesn't count as a copy.
- VMs must be stopped. Workspaces and large files go to the Trash; clean git worktrees are removed with `git worktree remove`.

Scanning changes nothing. Cleanups are recorded under Activity.

Some limits: only your own processes are visible to the in-use check, and APFS clones can make sizes look larger than the space you get back. The result screen shows what was measured.

## Command line

`Headroom.app/Contents/Helpers/headroom`, or link it once:

```sh
ln -s /Applications/Headroom.app/Contents/Helpers/headroom /opt/homebrew/bin/headroom
```

```
headroom status [--json]    exits 2 when space is low, for scripts and agents
headroom scan
headroom list [group]
headroom clean <n>... | --safe [--yes]    previews unless --yes; "Safe to remove" items only
headroom rules              snippets for AGENTS.md, CLAUDE.md and .bazelrc
```

## Build

Requires macOS 15 or later and a Swift 6 toolchain.

```sh
scripts/build.sh            # dist/Headroom.app
scripts/build.sh --install  # also copy to /Applications
scripts/build.sh --test     # safety tests, on throwaway folders
```

Data is kept in `~/Library/Application Support/Headroom` (last scan, free-space history, activity, settings). Deleting that folder resets the app.

## Layout

- `Sources/HeadroomCore`: catalog of locations, scanner, git and process checks, guard, cleaner
- `Sources/HeadroomApp`: SwiftUI app and menu bar item
- `Sources/headroom-cli`: the `headroom` command
- `Tests`: safety tests

`HeadroomApp --render <folder>` draws each screen to a PNG from the saved scan.

The bundled technology icons come from [Devicon](https://github.com/devicons/devicon) and [Simple Icons](https://github.com/simple-icons/simple-icons). Their license notices are included alongside the assets.
