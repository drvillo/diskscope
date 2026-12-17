# DiskScope MVP measurements — 2026-12-17

**The 2× Disk Inventory X gate is unverified.** Standard application locations
and Spotlight did not locate Disk Inventory X. No matched full startup disk
timings, permission parity audit or external interactive visualization timings
were performed. These results are not an app-to-app comparison.

## Local release ScanBench

Mac mini M4, arm64, 16 GiB, APFS, macOS 27.2 (26B123), Swift 6.4.2 / SDK 27.2
Command Line Tools. Release SwiftPM build in this revision. Runs in table order
around 15:28 UTC. Fresh CLI processes, previously accessed directories, warm or
uncontrolled filesystem caches, no purge. Monotonic time from Scan initialization
through worker completion and accounting; excludes process startup, final query
and UI. Peak process RSS is Darwin getrusage(RUSAGE_SELF).ru_maxrss in bytes.

| Dataset | Workers | Seconds | Entries/s | Peak RSS bytes |
|---|---:|---:|---:|---:|
| Fixture | 1 | 0.068897 | 727,221 | 10,928,128 |
| Fixture | 2 | 0.025669 | 1,951,912 | 11,091,968 |
| Fixture | 4 | 0.015149 | 3,307,410 | 11,468,800 |
| Fixture | 6 | 0.016465 | 3,042,923 | 12,140,544 |
| Fixture | 8 | 0.018484 | 2,710,614 | 12,763,136 |
| Fixture (forced fallback) | 4 | 0.025554 | 1,960,674 | 11,354,112 |
| Frameworks 1 | 4 | 0.178693 | 237,905 | 12,337,152 |
| Frameworks 2 | 4 | 0.159690 | 266,215 | 12,075,008 |
| Frameworks 3 | 4 | 0.163142 | 260,583 | 12,402,688 |

- Fixture: see README. 100 directories × 500 small files, hidden hard link,
  sparse file and symlink loop. All six runs matched the independent Ruby
  Find/lstat walk: 50,103 entries, 50,001 unique files, 204,390,400 allocated
  bytes and 1,086,513,536 logical bytes. One policy skip, zero errors. Forced
  fallback used 101 readdir streams and 50,103 stat estimates. Natural bulk
  runs used none. Single short samples per setting; not a controlled scaling test.
- /System/Library/Frameworks: 42,512 entries, 23,997 unique files, 965,574,656
  allocated bytes, 1,777,841,638 logical bytes, 1,237 policy skips, zero errors
  or fallback calls each time. Median 0.163142 s. No independent oracle here.

## Validation and gaps

- Six Swift Testing tests passed normally and with AddressSanitizer: packed
  record bounds/errors, deterministic hard links, sparse and hidden files,
  symlinks and identity replacement, inaccessible branches, cancellation and
  paths longer than PATH_MAX. Release build, plist lint, ad-hoc signature and
  strict verification passed. CLT emitted nonfatal missing search-path warnings.
- The packaged smoke test verified a visible window, picker presentation and
  cancellation, scanning Sources, a populated table, map bounds and drill-down.
  The process reported inactive during the direct executable check. Foreground
  focus, manual Finder interaction, accessibility and privacy consent remain
  unverified. No system privacy settings changed.
- On this host a root probe confirmed separate real devices for System and Data,
  firmlink flags on System aliases and mount status on Data and sibling mounts.
  The MVP uses these flags and reopened device checks, not a separate mount-table
  cache. It assumes the modern dual-root layout and reports a missing root.
  Live whole-disk coverage, provider hydration behavior, fork/clone edge cases,
  mutation stress and the plan's 1M/10M memory and responsiveness gates are open.
- Current UI uses a binary treemap of a bounded subset, physical Data paths,
  name filtering and on-demand recursive ranking rather than the full planned
  filter set, navigation history or an Other tile. Wide live queries hold the
  writer lock and very large final rankings may take time. No pressure-based
  eviction or persistent history. See PLAN.md for the full acceptance protocol.
