# DiskScope implementation plan

**Decision:** build a read-only, native Mac app that ranks the largest *local allocations* first. Scan the live startup System and Data trees once, stream useful results during enumeration, and leave all changes to the user in Finder. Prove scan speed on this Mac before adding a persistent index.

**Release gate:** at least **2×** Disk Inventory X's speed (at most half its elapsed time) for a comparable full startup-disk scan, including the final usable visualization. This is a target, **not a measured result**. No app, scan or benchmark is part of this planning change.

## 1. What the user can do

1. **Start.** Choose “Startup disk” (default; shows included volumes), or pick a local folder with an open panel. Show the current capacity/free-space reading once for the startup container, expected exclusions, permission guidance and Scan/Cancel. Never imply that the sum of file allocations equals used space.
2. **Find a large area.** Show the largest immediate children, a separate top-files list across the selected subtree and a linked treemap. Default to bytes allocated; switch to logical size, filter by minimum size, name and type, and include/exclude system locations from the *view*, not the scan. Show hidden items. While scanning, show entries seen, directories pending, elapsed time, errors and provisional totals, not a fictional percent.
3. **Decide.** Select an item to see its path, both sizes, share of parent, item count, modification time and caveats (partial access, shared links, cloud, package, managed location). Label likely caches, downloads and developer outputs as context, not recommendations. Offer session-only **Keep**, **Review later** and Clear. Marks follow node IDs, don't change totals and don't imply reclaimable space. Identify nested selections rather than adding parent and child twice.
4. **Act outside the app.** Reveal a revalidated local item in Finder or copy its path. Warn for system, app-managed and shared data. Rescan to verify a change; preserve the selected path only if its identity still matches. Show denied/skipped branches and a retry path even after completion. Cancel keeps an explicitly partial, browsable result.

Not MVP: delete/trash operations, automated cleanup, content inspection or duplicate hashing, remote storage, privileged helpers, raw APFS parsing, snapshot management, background indexing, distribution/notarization. A whole-disk scan here means the accessible live startup namespace, not every physical block.

## 2. Local constraints and runnable path

Checked on 2026-12-17 with `sw_vers`, `sysctl`, `df`, `mount`, `stat`, `xcode-select`, `swift --version` and `xcrun`:

- Mac mini Mac16,10, Apple M4, 10 CPUs (4 performance cores), 16 GiB RAM, arm64, macOS 27.2 (26B123). APFS reports about 228 GiB capacity, 41 GiB available, 9.4M used inodes on Data and 487k on sealed System. These are sizing hints, not expected scan counts.
- Apple Swift and SwiftPM 6.4.2, macOS SDK 27.2 at the selected Command Line Tools installation. Swift Testing, Clang, `plutil` and `codesign` present. No full Xcode.app or Disk Inventory X.app found in standard application locations or the Spotlight lookup. Recheck before benchmarking.
- Target macOS 14+ on Apple silicon initially (Swift 6 mode); validate here on 27.2, don't claim older-host compatibility until tested. No third-party dependencies. Use SwiftPM to avoid requiring Xcode projects, asset catalogs, storyboards, simulators or Instruments.

**First implementation milestone:** add a Swift package with a programmatic AppKit executable named DiskScope, Swift Testing target and a repeatable local packaging script. Run `swift test --enable-swift-testing --disable-xctest`, then `swift build -c release --product DiskScope`. Locate the binary via `swift build -c release --show-bin-path`. Stage it as executable `dist/DiskScope.app/Contents/MacOS/DiskScope`, with `Contents/Info.plist` (stable bundle identifier, executable, name, APPL type, versions, minimum OS, high-resolution support, applicable protected-folder usage descriptions) and Resources if needed. Keep build artifacts out of git.

Lint the plist with `plutil -lint`, ad-hoc sign the assembled bundle with `codesign --force --sign - dist/DiskScope.app`, verify with `codesign --verify --strict --verbose=2 dist/DiskScope.app`, then `open dist/DiskScope.app` in the logged-in GUI. Verify activation, visible window, folder picker and quit/relaunch, not just process exit. Use the same installed path and unchanged signed build for permission tests and timings. Recheck consent after rebuilding; a stable signing identity is preferable if available. Full Xcode is optional for profiling/UI automation, not the initial build path.

## 3. Native design and ownership

| SwiftPM target | Boundary and rationale |
| --- | --- |
| DarwinWalk (C) | Thin wrapper around Darwin directory calls and packed record decoding. Keep pointer arithmetic here; expose validated batches, no pointers that outlive their buffers. |
| ScanCore (Swift) | Scope, scheduling, errors, compact storage, accounting and queries. No UI imports. One serial owner mutates the index; workers transfer immutable batches. |
| DiskScope (Swift/AppKit) | Main-actor window and controller, view-based NSTableView/NSOutlineView for recycled rows, split view and custom Core Graphics NSView for the map. No observable object per file or drawing on the scanner. |
| ScanBench + tests | Small release-mode CLI uses exactly ScanCore and identical options for profiling, generated fixtures and regression checks. CLI times never stand in for app-to-app comparisons. |

Pipeline: scope discovery → bounded directory workers → bounded batch channel → single index writer → coalesced, generation-tagged view models → main actor. Use dedicated Dispatch queues for blocking I/O, not the cooperative Swift executor. Measure enumeration, decode, queue waits, aggregation, layout and presentation separately with monotonic time and count-only signposts.

## 4. Scan contract

### Roots, permissions and boundaries

- Discover mounts with `getmntinfo(MNT_NOWAIT)` and confirm roots with `statfs`. On this Mac scan `/` (sealed, read-only) and `/System/Volumes/Data` as two explicit roots under one startup node. Start Data first for user-relevant progress. While walking System, skip `SF_FIRMLINK` entries; their targets are covered by Data. Skip child mounts and automount triggers via `ATTR_DIR_MOUNTSTATUS` plus the mount table; never descend the Data mount from System. Exclude VM, Preboot, Update, Recovery, other mounted volumes, network/pseudo filesystems and separately mounted snapshots. Report these boundaries, not as permission failures. For a single-volume startup layout use one root; if an expected root is inaccessible, mark it incomplete.
- Do **not** rely on `st_dev` alone: local `stat` returns the same device for System and Data and identical device/inode pairs for both spellings of Users. Keep the explicit origin volume and root-relative byte components. For Data, present familiar paths such as `/Users` only when the alias resolves to the same identity; retain the physical path for unmatched entries. Validate volume membership when reopening directories (use real-device attributes via `getattrlist` with `FSOPT_RETURN_REALDEV` where supported). Track visited directories by volume and file ID. Folder mode starts at the selected real directory, including folders on Data, without also adding startup roots.
- Run locally as the current user, unsandboxed for whole-disk discovery, without root or TCC bypasses. Explain optional System Settings → Privacy & Security → Full Disk Access for **DiskScope.app**, then relaunch and rescan. Terminal access is not proof of app access. Count EACCES/EPERM, vanished entries, changed identities, I/O errors and policy skips separately; propagate incomplete flags to ancestors. Keep bounded samples for inspection. Retry EINTR unless cancelled; never loop on denied access. Failed root ≠ empty disk.

### Hot path and fallback

1. Open directories only, read-only with close-on-exec, directory and no-symlink traversal flags (`O_NOFOLLOW_ANY` here). Validate the opened identity against the job before descending. Use component-wise `openat` with no-follow and bounded, rolling descriptors for deep paths. Never follow symlinks, Finder aliases or directory cycles. Reject dot/dot-dot and malformed components. Skip device nodes, sockets and FIFOs; report links as leaves without charging their targets.
2. Call `getattrlistbulk` until zero using a reusable 64 KiB aligned buffer per worker (compare 32/128/256 KiB). Request required `ATTR_CMN_NAME` and `ATTR_CMN_RETURNED_ATTRS`, plus common error, object type, file ID, flags and modification time, directory mount status, and file link count, total size and allocation size. No per-entry URL, path concatenation, icon lookup, UTI query, file read or normal-path stat.
3. Follow local `getattrlistbulk(2)` and `getattrlist(2)` packing rules. Check record count, leading length, buffer bounds, alignment, returned masks, per-entry error immediately after returned attributes when present, and name offset relative to its attrreference, length and NUL. Use bounded copies for unaligned fields. Copy names before reusing buffers. Missing is not zero. Test variable masks and malformed buffers; abort that directory safely on invalid packing.
4. Fill required missing metadata selectively via no-follow relative attributes or `fstatat`. On unsupported bulk enumeration before any output, reopen with a fresh descriptor for `readdir` + no-follow metadata; never mix APIs on the same stream. A midstream failure leaves a partial directory, not a second set of children. Count fallback calls, flag approximate stat-only sizes and skip descent if mount, firmlink or cloud safety cannot be established.

### Concurrency and progress

- Start with four utility-QoS workers; sweep 1/2/4/6/8 on this SSD. Workers get one directory each, emit batches (at most 1,024 entries or buffer capacity) and a terminal marker. Keep at most eight batches in transit and 256 ready jobs. The writer owns pending directory IDs in the index (intrusive overflow list), dispatches only to idle slots and always drains results; no worker waits to enqueue children while holding the only route to progress. Bound descriptors by active workers, not directory count. Interleave broad top-level discovery with depth-first local work and prioritize the selected branch without starving others.
- Accumulate direct bytes/counts per directory. Coalesce deltas up dirty parent chains at 4 Hz for visible results; finalize independently by reverse parent-before-child node order after all jobs and batches drain. Resolve hard links before the final reduction. Completion requires empty frontier, zero in-flight jobs, drained channel, final totals and rendered view. Never count an incomplete branch as fully scanned.
- Cancel flips a thread-safe flag, stops dispatch, wakes blocked producers/consumers and invalidates outstanding UI snapshots. Check between calls, batches and chunks of aggregation/layout. Workers close their own descriptors on exit. A blocked syscall may outlive the click: show “Stopping” without blocking the main thread. Retain committed batches as partial, discard late generations, and drain before starting a replacement scan.

### Accounting rules

| Case | What appears and what counts |
| --- | --- |
| Regular, sparse, compressed, resource forks | Sum `ATTR_FILE_ALLOCSIZE` (allocated) and `ATTR_FILE_TOTALSIZE` (logical) across forks, using checked UInt64 arithmetic. Stat-only fallback uses blocks × 512 and st_size, flagged because fork semantics can differ. Exclude directory metadata and filesystem overhead. A sparse file may have a huge logical size and almost no allocation. |
| Hard links | For regular files with link count >1, group by origin volume + file ID. Show every name and its reported sizes, charge both metrics once to the lexicographically first raw relative path, mark other rows shared/non-additive. Show observed vs reported links; deleting one name may free nothing. Distinguish path count from unique-file count. |
| APFS clones and snapshots | Distinct IDs can share extents. Count each clone's reported allocation; don't infer uniqueness from equal sizes or content. Snapshots can retain blocks; no historical traversal. Explain why totals may exceed or fall short of volume usage. No “bytes freed” guarantee. |
| Packages | Traverse contents for totals, collapse known bundles and libraries as one row/tile by default. Resolve package status lazily for visible items using local metadata, not one Foundation call per file. Allow explicit expansion, warn against editing internals. |
| iCloud/File Provider | Request the SDK's dataless-materialization-off I/O policy on scan workers where supported; check the result. Inspect `SF_DATALESS` before descent. Keep known placeholder sizes as reported, mark unknowns, skip dataless directories and avoid provider resolution, previews, content reads and implicit downloads. Disable automatic reveal/inspection of placeholders. Verify with a real online-only item. |

## 5. Index, presentation and privacy

**Memory.** Append into fixed-size slabs: 32-bit node, parent and sibling indices, byte-name arena references, 64-bit file IDs, sizes and timestamp, compact type/status bits. Use separate directory records for child heads, subtotals, progress and pending links; root table for volume identity, sparse maps for multiply linked files and errors. Decode names only on demand; keep original bytes for lookup and escape ambiguous display characters. Check limits rather than wrap. Budget roughly 64 B fixed + 40 B average name per node (~1.04 GB decimal at 10M), plus directories, hash tables, buffers, UI and allocator overhead. Measure peak resident memory; avoid full-array copies. Under pressure evict derived caches, then stop with an explicit partial result rather than silently dropping files.

**Interaction.** Publish immutable snapshots of visible rows, counters and top candidates, not the entire tree. Keep only the newest queued update. Compute top K with a bounded heap, then sort child IDs on demand off-main for paging (initial page 200); perform cancellable query slices over immutable chunks and version results by scan, selection and metric. Avoid long sorts on the writer. Preserve selection and scroll anchors by ID, defer disruptive live reordering while interacting.

Use a squarified treemap of the selected directory's largest children, bounded to 500 tiles and a minimum pixel area. Combine the remainder into an inspectable “Other” tile; keep zero/unknown items in the table. Area follows the active metric, color indicates category with text equivalents. Lay out off-main, draw and hit-test the same rectangles. Click to select, double-click/Return to drill down, breadcrumbs, Back/Forward and Up to return. Support keyboard navigation and VoiceOver via the synchronized list. No all-tree relayout on every file.

**Freshness and privacy.** In-memory scan only. Cache sorted pages/layouts with bounded LRU keyed by scan generation, subtree revision, metric, filters and viewport; invalidate on affected updates, cancellation or rescan. Save only UI preferences in UserDefaults, no paths, bookmarks or scan history. No network, telemetry or raw paths in logs/benchmark exports. Treat a scan as a live observation, not an atomic snapshot. Before Finder reveal, check path, volume, type and file ID again without following symlinks; if changed, ask for a rescan. Never execute selected files or interpolate paths into shell commands.

Defer persisted indexes until fresh scans pass. If later justified, use opt-in private local SQLite with owner-only permissions (including sidecars), schema/policy version, volume UUID and per-volume FSEvents cursor. Watch from before enumeration, reconcile dirty subtrees and shared-link groups, and invalidate on dropped events, cursor discontinuity, root/volume or permission changes. Show stale results as stale; uncertain coverage forces a fresh walk. Never compare cached results to a competitor's fresh scan.

## 6. Acceptance and benchmark protocol

These are proposed pass/fail gates, not observations:

| Area | Gate on the Mac mini |
| --- | --- |
| Speed | For the matched full startup scan, median paired ratio **T(Disk Inventory X) / T(DiskScope) ≥ 2.0**, with DiskScope faster in at least 5 of 6 pairs. No win based on sampling, differing coverage or an unfinished map. |
| Correctness | Exact paths, both byte totals, deterministic hard-link ownership and top-20 results against the stable fixture oracle across worker counts. No duplicate firmlink trees, symlink escapes, unreported skips, writes to scanned data or placeholder hydration. |
| Responsiveness | On the local warm startup scan, first nonempty ranked results within 2 s. During a million-entry scan, p95 input-to-visible-response ≤100 ms over ≥100 selections/scrolls; first top page for a 100k-child directory ≤500 ms. Cancel acknowledgement ≤100 ms, workers stop within 1 s on responsive local storage; report stalled calls separately. |
| Scale and stability | Peak app RSS ≤2 GiB at 10M representative entries. Three consecutive full scan/cancel/rescan cycles with no crash, leaked descriptors, stale updates or sustained memory growth. A known denied directory must be visible as incomplete. |

### How to collect evidence

1. **Baseline feasibility first.** Locate or obtain a trusted compatible Disk Inventory X release for the local test; record exact version, architecture and translation mode. Check it launches, completes and exposes comparable roots/options. If missing, incompatible, blocked, crashed or not comparable, record that fact. Do not equate failure with infinite speedup or substitute Finder, du or a CLI for the required baseline.
2. **Freeze the comparison.** Record app build hash, release flags, OS, CPU/RAM, APFS layout, free space, power/thermal state, tool versions, user, granted access, roots, hidden/package handling, mount exclusions and metrics. Use the same user and equivalent permissions, pre-resolve prompts, disable saved scan reuse, close unrelated workloads and avoid active sync/backups. No scanning simultaneously. Keep the fixture unchanged between runs.
3. **Datasets.** (A) Reproducible, seeded local APFS tree of 1M mostly tiny files including wide (100k siblings), deep and mixed-size branches; check free space first. Use a separate edge fixture for hard links, clones, sparse files, named forks, packages, Unicode, symlink loops, denials and churn. Generate a manifest and independently verify stable data with a slow no-follow reference walk and per-item fork attributes. (B) The actual live startup disk on this Mac, the primary acceptance dataset. (C) A 10M-node representative replay for memory pressure if the accessible disk is smaller; label replay and never use it for speed claims.
4. **Audit parity before timing.** Compare roots, major subtree counts, hidden files, package contents, errors and coverage against the reference and both apps' reports. Compare like size semantics only. On the live disk investigate >1% count drift or unexpected missing large branches, record causes and rerun unstable pairs. If one app omits Data/System, duplicates a tree, or access/coverage cannot be verified, label the full-disk result inconclusive. Time a matched folder separately for diagnosis only.
5. **Time the visible workflow.** Relaunch each app for every run. From the action starting enumeration to the final populated, interactive tree and treemap with scanning finished, use the same external monotonic timing method (e.g. frame timestamps with a local, privacy-protected capture). Record first useful result and scan-only time separately where observable. Sample both processes' RSS/CPU identically; use internal counters only for diagnosis. No profiling builds or verbose logging in scored trials.
6. **Control caches.** Record the first available run as opportunistic, not “cold”. For each of datasets A and B, do one untimed warm-up per app, then six paired fresh scans, alternating DiskScope-first and Disk Inventory X-first three times each. OS caches stay warm; app indexes do not. If practical, measure first-after-reboot trials separately with equal conditions for each app; never mix them with warm runs or force cache purges. Report warm scope explicitly.
7. **Publish locally** in a future `docs/BENCHMARKS.md` and sanitized raw CSV: timestamp, dataset/seed, order, version, settings, counts/errors, first result, elapsed seconds, peak RSS, CPU, throughput, paired ratios, medians, range and IQR. Retain failed runs and exclusion reasons. Report each gate as passed, failed or unverified. If below target, examine phase times and retest a fixed configuration on new pairs, not cherry-picked runs.

## 7. Implementation order and exit tests

Use the requested native Codex implementation profile (`gpt-6.3-astra-high`); build, test and benchmark on the Mac mini. Keep scanner tests independent of the GUI.

1. **Feasibility and first launch.** Check baseline availability and volume behavior early. Bootstrap SwiftPM, bundle script and window; pass the signed-app smoke test above and record consent behavior. Build the fixture generator/reference walker and freeze expected outputs.
2. **Correct serial scanner.** Implement the C decoder, fallback, root discovery, flags and accounting with a single worker and CLI. Exercise truncated/unaligned records, missing fields, long paths, 64-bit overflow, hard links across folders, mount/firmlink boundaries, refusal of symlink swaps, permission failures and provider placeholders. Run decoder fuzz cases under AddressSanitizer. Require fixture parity before optimizing.
3. **Scale and cancellation.** Add slabs, bounded scheduler, snapshots and final reduction. Test one-slot queues, high fan-out, slow consumers, deep trees, cancellation during blocked sends, changed/deleted entries and repeated starts. Run ThreadSanitizer separately where available. Compare serial vs parallel results and profile release throughput, queue depth, syscall fallback rate and peak RSS. Freeze worker/buffer settings before scored trials.
4. **Investigation UI.** Deliver ranked tables and error summary first, then linked map, filters, navigation, marks and Finder reveal. Test layout area conservation, hit testing, sorting/ties, zero-size and partial rows, accessibility, stale-selection handling and failure to reveal changed paths. Manually complete scan → drill → keep/review → reveal → rescan, and cancel → restart, with and without Full Disk Access.
5. **Evidence and handoff.** Independently review unsafe decoding, filesystem boundaries and concurrency. Run the full local protocol, document any blocked gates, produce the runnable app and benchmark report. Defer incremental indexing until after the fresh-scan decision.

## 8. Risk register

| Priority / risk | Early signal | Mitigation or decision |
| --- | --- | --- |
| High — incompatible baseline or unequal access | Baseline won't launch, different root coverage, missing branches | Check in phase 1; keep absolute metrics, withhold comparative claims. |
| High — false savings or duplicated trees | Totals disagree on links, clones or System/Data | Audit identities and fixture totals; surface allocation caveats and coverage, never “safe to delete”. |
| High — TCC gaps or unexpected provider I/O | Denials, provider stalls or a placeholder becomes local | Test signed app separately; skip unsafe provider subtrees with a reason; block release on hydration. |
| High — memory growth or scheduler stalls | Rising RSS, long queue waits, UI pauses | Bound work, isolate writer, compact hot fields and tune worker count; if necessary evaluate file-backed slabs before widening scope. |
| High — native parsing bug or path race | Corrupt records, crash, identity mismatch | Bounds checks, sanitizers, no-follow opens, identity rechecks; fail the branch closed. |
| Medium — speed target missed | Enumeration plateaus or rendering dominates | Separate kernel, decode, reduction and UI costs; reduce attribute set only if semantics are preserved. Report the measured shortfall. |
