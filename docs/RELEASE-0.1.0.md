# DiskScope 0.1.0 · build 1

Apple silicon, macOS 14 minimum. Local validation platform: macOS 27.2,
Swift 6.4.2, SDK 27.2.

- Native welcome and access setup, a new icon, and single-folder Limited Mode.
- Explore sizes in a treemap and sortable-by-size inventory. Review Later,
  Keep and Delete tabs span the scan. Delete is a marker, not a file operation.
- Scans use metadata, not content. No telemetry or saved inventory. Confirmed
  Move to Trash acts on one item including all folder contents; revalidation
  cannot eliminate the race with a concurrent path change.
- **Open Full Disk Access Settings**, enable the installed app, quit and reopen
  it, then click **Check Access**. This build has no qualified metadata probe
  and cannot verify Full Disk Access. **Start Startup Scan Anyway** remembers
  your choice across launches, not a grant. Press **Scan** to start. macOS
  enforces access; incomplete results show errors and denied counts.
- Alternatively, **Use Limited Mode**, choose one folder, then press **Scan**.
  Return to **Access…** to recheck or switch modes.

Download the compiled ZIP from [GitHub Releases](https://github.com/drvillo/diskscope/releases/tag/v0.1.0), verify it against SHA256SUMS,
then extract and move the app to Applications. Ad-hoc signed only; **not Developer
ID signed or notarized**. Gatekeeper can block downloaded copies. See
[installation, permissions and recovery](../README.md).

## Manual acceptance still required

Before enabling the metadata probe on a platform, use a disposable account and a separate QA bundle
compiled with `-Xswiftc -DQUALIFY_MAIL` in the package build flags. Never ship
that override. From Finder, test Mail metadata with FDA off, folder grants only,
FDA on, revoked and Mail absent. Require silent, discriminating results without
materialization; reject otherwise. Record the OS and repeat with the final
signed build. See the [acceptance matrix](RELEASE-0.1.0-PLAN.md#6-acceptance-and-evidence)
for picker consent, relaunch, assistive technology, Finder and Dock, Gatekeeper,
deployment-floor and external download checks. No real Trash operation in tests.
