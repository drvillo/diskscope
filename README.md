<img src="Assets/DiskScope.png" width="100" alt="DiskScope icon">

# DiskScope

Find large files and folders on your Mac, compare allocated and logical sizes,
and tag items for review before deciding what to move to Trash.

**[Releases](https://github.com/drvillo/diskscope/releases)** · [0.1.0 notes](docs/RELEASE-0.1.0.md) · Apple silicon · macOS 14+

![Folder scan showing a treemap and ranked directories, with an example path](Assets/Explorer.png)

## Install

Download **DiskScope-0.1.0-macos-arm64.zip** from [GitHub Releases](https://github.com/drvillo/diskscope/releases/tag/v0.1.0), not GitHub’s source archives. Before extracting, compare the output of
`shasum -a 256 DiskScope-0.1.0-macos-arm64.zip` with the release SHA256SUMS.
A checksum verifies bytes, not publisher identity. Move DiskScope.app to
Applications before launching or granting access.

**Ad-hoc signed, not Developer ID signed or notarized.** Gatekeeper may block
a download. Only if you independently trust the source, after a blocked launch
use System Settings → Privacy & Security → Open Anyway for DiskScope if offered.
Managed policy may prevent this. Otherwise build from reviewed source or stop.

## First launch and privacy

For the broadest startup scan, click **Open Full Disk Access Settings**.
In System Settings → Privacy & Security → Full Disk Access, enable the installed
DiskScope.app (add it with + if absent). Quit and reopen that same copy,
then click **Check Access**. Moving or re-signing it may require renewed consent.

A readable protected directory can suggest access, never prove it. This build
has no qualified silent metadata probe, so Check Access reports that it cannot
verify Full Disk Access even if you enabled it. Choose either:

- **Start Startup Scan Anyway** remembers your preference, not a permission.
  Press **Scan** to begin, including after relaunch. No repeat check is required.
  macOS enforces access as DiskScope scans. Look for **Incomplete**, the denied
  count and **Errors** for examples of what couldn't be read.
- **Use Limited Mode** to scan one local folder. Choose Documents, Music,
  Desktop, Downloads, Pictures, Movies or Other Folder, confirm the actual folder
  in the picker, then press Scan. Everything outside it is excluded. No automatic
  scan, folder sweep or merged inventories. macOS may ask for access or remember
  a previous decision. Check Privacy & Security → Files & Folders if listed.
  Music and Pictures are folders, not media-library API requests.

**Access…** reopens setup. DiskScope remembers only the setup route, not a
grant, folder, bookmark or inventory. Reselect limited folders after relaunch. Quitting,
changing scope or starting a new scan clears results and tags. Scanning reads
metadata (including names, paths, dates and sizes), not file contents. No
telemetry. macOS may keep picker history and consent records. Copy Path puts
a path on the system clipboard. The app is unsandboxed and runs as you.

## Build and launch

Tested on Apple silicon, macOS 27.2, Swift 6.4.2 / SDK 27.2 Command Line Tools.
No package dependencies or full Xcode required. Deployment target 14; earlier systems not tested.

```sh
swift test --enable-swift-testing --disable-xctest
swift test --enable-swift-testing --disable-xctest --sanitize address
swift build -c release
scripts/package.sh
open dist/DiskScope.app
```

For a clean, committed release build use `scripts/release.sh`. It validates
the arm64 app and extracted ZIP and creates the ZIP, PNG and SHA256SUMS in
`dist/`. Run `(cd dist && shasum -a 256 -c SHA256SUMS)` to check both assets.

The script lints the plist and ad-hoc signs and verifies a local bundle; this is not
a notarized distribution. For a GUI smoke test run
`dist/DiskScope.app/Contents/MacOS/DiskScope --smoke-test` directly from the repository
in a logged-in GUI. It checks that startup selection stays idle, switches to Limited Mode,
opens and cancels a picker, scans Sources, tests right-click targeting,
tags a row, drills down and checks the global Delete tab. It never invokes Trash.
The manifest supplies the CLT Testing macro plugin directory when present.

## Investigate storage

- Choose a **local folder**, then Scan.
  Double-click a directory or its tile to enter; use Up to return. During scanning,
  rankings are provisional. Cancel keeps partial results; Scan starts fresh.
- Switch between disk allocation and logical length. Filter by name and use More
  for another 200 rows. Top files ranks files recursively after scanning stops.
  The map compares only the largest 100 positive charged sizes shown, not the
  whole volume. Tiny tiles can disappear; zero-size entries stay in the table.
- Right-click a row to tag it **Review Later**, **Keep**, or **Delete**, or clear its
  tag. Assigning a tag replaces the previous one. These tags last only for the current
  scan. **Delete is just a tag**; nothing is moved by tagging or switching tabs.
- **All** shows the normal directory view. The three tag tabs show counts and full
  paths across the scan, independent of navigation, search and paging. Double-click a
  tagged folder to explore it in All. Copy path or Reveal in Finder to inspect it.
  Reveal rechecks device, ID and type without following symlinks.
  Don't modify system files, app packages or managed libraries based on size alone.

## Move to Trash

Scanning is read-only. To move one item, right-click **Move to Trash Now…** and
check its name, path and scanned sizes before confirming. Folders move with **all**
contents, including unscanned items and any marked Keep. Cancel is the default.
DiskScope uses the macOS Trash API only, never permanent deletion or a fallback
if Trash is unavailable. To recover an item, look in Finder’s Trash.

The action requires a finished, non-cancelled scan and a complete, unrestricted
row. It refuses roots, system trees, home directories and Trash folders. Eligible
paths are limited to items below user directories (including physical Data paths)
and ordinary content on mounted local volumes. DiskScope rechecks the exact path,
real device, file ID and type without following symlinks immediately before moving.
This is not atomic with the path-based macOS operation; avoid concurrent changes.
On success the subtree and its tags disappear, and totals update. Cancellation or
errors leave results intact. Rescan to observe subsequent filesystem changes.
Tests use a fake Trash service. No persistent index, content scanning or telemetry.

## Accounting and boundaries

The C walker decodes 64 KiB Darwin bulk records and falls back on a fresh directory
stream with no-follow stat metadata where necessary. Stat estimates may differ
for compressed files and resource forks. Four utility threads synchronously commit
up to 512 entries each to one locked, slab-backed index; the frontier holds only
directory IDs. File allocations exclude directory overhead. Hard links show reported
sizes but only the first raw path in byte order contributes; other names are marked
shared. Clones and snapshots mean **allocated space isn't reclaimable space**.

Startup uses explicit physical paths, skipping firmlinks and child mounts/triggers;
real device and inode are rechecked on reopen. A folder scan does not add other roots.
Use real paths, not symlink aliases such as /tmp. Symlinks and special files aren't
charged. Dataless files retain reported sizes, but placeholder directories aren't
entered. Policy skips are counted separately from errors. Protected or changing
branches may be incomplete. No privileged helper or privacy bypass.

## Benchmark

ScanBench is a separate developer CLI that runs with Terminal permissions,
not the app’s onboarding. Use fixture paths for correctness checks.

```sh
# New directory; allow ~250 MB and 50,000 files. Ruby is only for generating fixtures.
ruby scripts/fixture.rb "$PWD/.build/fixture-new"
bin="$(swift build -c release --show-bin-path)/ScanBench"
"$bin" "$PWD/.build/fixture-new" 4
"$bin" "$PWD/.build/fixture-new" 4 --fallback
"$bin" /System/Library/Frameworks 4
```

Compare the generator's independent lstat totals to the CLI. Exit 1 indicates
partial coverage. See [measurements and limitations](docs/BENCHMARKS.md)
and [design and future acceptance tests](docs/PLAN.md).
