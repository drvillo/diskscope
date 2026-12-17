# DiskScope 0.1.0 — implementation and public release plan

**Planning baseline:** `8c344ff` · **Target:** [drvillo/diskscope](https://github.com/drvillo/diskscope), tag `v0.1.0`.
This is a plan, not a released build or a record of passed tests. Ship the native,
unsandboxed AppKit app for Apple silicon, deployment target macOS 14. Keep the
SwiftPM/Command Line Tools workflow. No helper, elevated privileges, background
inventory, persistent index, new deletion mechanism or performance claim.

## 1. Establish the access boundary first

The app can **guide** the user to Full Disk Access (FDA). There is no public
macOS API to request a grant via an FDA dialog, set it, or reliably read its
authorization status. Files & Folders consent is a different mechanism. Neither
a Settings launch nor a successful filesystem operation proves FDA. Never query
the TCC database, use private APIs, invoke shell probes or rely on Terminal's
permissions. Do not equate an inaccessible path with a user declining.

### First window and copy

In `Sources/DiskScope/main.swift`, present one small native welcome view before
enabling the main controls. Use the actual icon, a heading, short text, one
default action and visible alternatives. No timer, carousel or automatic prompt.

> **Find what’s using your disk**
>
> DiskScope shows large files and folders by size. Scans read filesystem
> metadata such as names, paths, dates and sizes — not file contents.
>
> For the most complete startup disk scan, enable Full Disk Access for
> DiskScope in System Settings. Some locations may still be inaccessible.
>
> Scanning changes nothing. Moving an item to Trash requires your confirmation.

- Primary **Open Full Disk Access Settings**; secondary **Check Access** (also
  for users who already enabled it) and **Use Limited Mode**. Closing quits
  without making a choice. Include an **Access…** action in the main window
  and app menu so either route can be revisited. Use standard keyboard focus,
  VoiceOver labels, readable wrapping and system colors.
- Save the pending Settings route **before** calling `NSWorkspace.shared.open`
  with `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`.
  Treat this as a best-effort deep link, not an API contract. Always display
  **System Settings → Privacy & Security → Full Disk Access** and instructions:
  enable DiskScope, or click **+** and choose this installed DiskScope.app
  (show `Bundle.main.bundleURL`); authenticate if asked. On open failure or
  wrong pane, the same manual steps work. Never automate Settings.
- Explain **Quit & Reopen** if macOS offers it, otherwise quit completely and
  reopen the same installed copy, then **Check Again** and rescan. Warn that
  quitting loses the in-memory results and tags. If still running, returning
  from Settings brings back that guidance; gaining focus does not mean success.
  No polling, relaunch loop, forced quit or automatic scan.

### State and probe contract

Keep a small pure Swift state reducer in a testable SwiftPM target (e.g.
`AccessFlow` and `AccessFlowTests`, wired in `Package.swift`); put AppKit,
UserDefaults and filesystem adapters in `Sources/DiskScope/`. Inject probe,
pane opener, preferences and picker for tests. Persist only a versioned **route**
(unset, awaiting Settings, startup preferred, limited) in app defaults. Invalid
or missing values, including upgrades from the MVP, mean unset. Never persist
a grant, selected URL, probe result, scanned path or folder list in DiskScope.
The system picker and macOS may keep their own recent locations or consent
records; don't promise the OS retains nothing.

| Event | Visible result and permitted work |
| --- | --- |
| First launch, including pre-enabled FDA | Welcome. No probe, panel, protected folder lookup or scan. |
| Settings opened, failed, dismissed or toggle left off | Awaiting Settings. Show manual instructions, Check Again and Use Limited Mode. Remain here across relaunch. |
| Check Access / Check Again | Explain the protected-directory metadata check, run it once off the main thread in the app process, then show the result below. |
| Protected directory readable | “Protected location readable. Full Disk Access appears available.” Enter startup preferred, idle. **Scan** remains explicit. |
| Access blocked | “Protected location inaccessible. Check Full Disk Access and reopen DiskScope.” Offer Settings, retry and Limited Mode, not an inferred refusal. |
| Undetermined | “Couldn’t verify access.” Explain missing/unusable probe or other error. Same choices. No silent downgrade, automatic folder request or startup walk. |
| Explicit Use Limited Mode | Enter limited, clear pending startup work and show the folder choices in §2. No FDA check in this mode. |
| Subsequent launches | Startup preferred: show a compact recheck view, not the tutorial or cached success. Limited: show choices, no restored selection. Access… permits changing routes. |

**Qualify the probe before relying on it.** Start with a fixed, normally
FDA-protected directory such as the current local user's `~/Library/Mail`;
if absent, try `~/Library/Messages` only if independently qualified. Use a
clean test account and the packaged app, FDA off and on, including with Files
& Folders grants alone. A candidate must distinguish those cases **without**
triggering a consent prompt, accessing file contents or materializing data.
Drop noisy or non-discriminating candidates; return undetermined where no
safe probe is validated. Test a new account without configured Mail/Messages:
if both directories are absent, this build may not detect real FDA there.
Document that limitation and offer explicit limited mode, not a setup loop. Do not use Documents, Music, Desktop, Downloads,
removable storage or app containers as exploratory probes. Validate on the
target OS versions before claiming startup support there.

- Reuse the DarwinWalk no-follow, local-only and no-materialization rules:
  on a worker apply `dw_policy`, open only a real local directory, attempt one
  bounded directory metadata read (entry or clean EOF), discard results and
  always close. No recursive walk or name logging. A mere stat, existence,
  `isReadableFile` or successful open alone is insufficient. Treat EPERM/EACCES
  as blocked **at that location**; missing, symlink, dataless, nonlocal,
  unsupported, contradictory or unexpected results are undetermined.
- In `Controller`, guard **actions as well as controls**, including `reset`,
  `choose`, `start` and keyboard/menu routes. Today `Scan(folder: nil)` starts
  workers for `/` and `/System/Volumes/Data` immediately. Represent “no folder
  selected” separately from “startup disk”. Do not construct a Scan while
  unresolved. Require fresh positive evidence before every startup scan;
  recheck on explicit Scan if necessary. Invalidate old results on return from
  Settings, restart, route changes and new conflicting evidence. Suppress stale
  callbacks with a generation token and serialize against scans/Trash sheets.
  A failed recheck must not clear existing results or start a different scan.
- Even positive evidence can be wrong or become stale. Explain before startup
  scanning that macOS enforces access as it goes. Report actual failures; no
  retry storm, fallback requests or “100% covered” badge. Never present disk
  capacity minus visible file sizes as missing or recoverable space.

## 2. Limited mode: explicit selection, not a permission sweep

Reuse `Controller.choose` and the existing single-folder scanner. Show
**Documents…**, **Music…**, **Desktop…**, **Downloads…**, **Pictures…**,
**Movies…** and **Other Folder…** only as scoped requests after the user
chooses limited mode. Do not enumerate, test or preselect all of these paths
to populate the view. Explain “Choose one folder to scan. Everything outside
it is excluded.” No automatic sequence of prompts.

1. Each click presents one `NSOpenPanel` sheet, directories only, single
   selection, no alias resolution or directory creation. Suggest that folder
   via the user-domain directory URL without creating it, only on that click;
   allow navigation if absent or redirected. Honor the URL actually confirmed,
   not the suggested path. Cancel leaves the previous selection/results intact.
   A normal manual folder scan after a successful FDA check can still use the
   existing picker; do not solicit any per-folder grants along that route.
2. The panel expresses explicit user intent. macOS **may** additionally prompt
   for Files & Folders when accessing the selected directory; it may already
   allow it, remember a denial, or show no dialog. Music is a filesystem folder,
   not an Apple Music/media-library API grant. Likewise no Photos library API,
   scripting, sandbox entitlements or made-up usage keys. Retain accurate
   Desktop, Documents, Downloads and removable-volume purpose strings in
   `scripts/Info.plist` (e.g. “Scan names and sizes in Documents, not file
   contents.”). Do not promise TCC switches for every folder.
3. Validate only the chosen local directory with the bounded metadata check
   above. Reject non-file URLs, symlinks, unavailable/provider placeholders,
   nonlocal paths and startup roots in limited mode. Show “Readable now”,
   “Access blocked” or “Unavailable” with the actual location. An empty readable
   directory is valid. On failure allow Choose Again, Files & Folders guidance
   if listed there, or return to FDA. Never infer success from panel OK.
4. Keep the selected URL in memory only. Explicit Scan revalidates before
   starting `Scan(folder: selectedPath)`; check the selected root's device and
   file ID again and require reselection if replaced. No broad fallback,
   merging of roots or scanning siblings. Disable Startup disk in limited
   mode except as a link back to FDA setup. Changing scan scope starts a new
   inventory and clears tags as today; explain this before replacing results.
   A grant can disappear mid-scan. Preserve scanner errors and partial flags
   rather than treating a failed root as empty.
5. Unsandboxed does not mean exempt from TCC. macOS may persist its own
   decisions across launches for that app identity, but a panel choice or a
   saved path is not a durable capability. No security-scoped bookmarks in
   0.1.0. Ask users to select again after relaunch. Moving, rebuilding or
   re-signing an ad-hoc app may require renewed consent.
6. Replace the static FDA footer with persistent scope/coverage text independent
   of temporary notices in `display`: “Limited — selected folder only” or
   “Startup disk — Data + System”, plus provisional/cancelled/incomplete state,
   denied/error counts, separate policy skips, and the existing Errors samples.
   Keep the scope visible through navigation and tag tabs even at zero errors.
   Show “Finished for selected folder” rather than “Disk fully scanned”.
   Keep coverage labels separate from `Stats.partial` and row eligibility.

## 3. Preserve the scanner and destructive-action boundary

- Keep `ScanCore`, `DarwinWalk` and `ScanBench` semantics unchanged. If sharing
  the probe, expose a narrow directory check using the existing DarwinWalk
  functions; don't change the fast path. Preserve bulk/fallback parity, no
  symlink traversal, mount/firmlink and dataless exclusions, hard-link accounting,
  cancellation, partial propagation and bounded error samples.
- Keep global tags and right-click targeting in `Locations.swift`. Delete is a
  marker only. FDA never overrides `Row.canTrash`, `TrashPolicy`, root protections,
  exact raw path, no-follow device/file-ID/type revalidation or Finder checks.
  Require a finished non-cancelled scan and eligible complete unrestricted row.
  Retain single-item confirmation with Cancel default, full path/sizes and
  warning that a folder includes unscanned and Keep items. Native Trash only,
  never permanent deletion; retain the documented path-operation race. Failure
  leaves the model intact; success updates totals and tags. Tests use fake Trash.
- Keep `Smoke.swift` opt-in via `--smoke-test` from the repo. Use isolated
  in-memory onboarding state for its existing picker cancellation and explicit
  Sources fixture, never a general FDA bypass, real Settings, production defaults
  or Trash. This direct-executable check cannot validate TCC or Finder launch.

## 4. Icon, bundle and public documentation

1. **Artwork:** commit an original editable master and reviewed 1024×1024 sRGB
   PNG under `Assets/`. Use an inset rounded macOS tile with a clear storage
   disk and a contrasting indigo/teal treemap wedge, subtle depth, no text,
   no copied Apple artwork. Inspect silhouette, padding, contrast and contours
   at 16 px and Dock size on light/dark backgrounds. Simplify small renditions
   if needed. Reuse the master PNG for README and release art.
2. **Resources:** generate a temporary `DiskScope.iconset` via `sips` from
   checked-in raster inputs: `icon_{16,32,128,256,512}x{same}.png` and each
   `@2x.png` at twice the pixel dimensions. Use `iconutil -c icns` to generate
   `Contents/Resources/DiskScope.icns`. Set `CFBundleIconFile` to `DiskScope.icns`
   in `scripts/Info.plist`. Copy resources **before** signing; no dependency
   on a source-tree path, Xcode project or runtime icon override.
3. **Metadata:** the plist already specifies `0.1.0`, build `1`,
   `io.github.drvillo.DiskScope`, `APPL`, executable `DiskScope`, minimum
   `14.0`. Preserve these, match `Package.swift`, derive filenames and tag
   checks from the plist, verify Finder Get Info and add a standard About
   DiskScope menu item displaying the same icon/version.
4. **Repository:** retain `.build/`, `.swiftpm/`, `dist/`, `.DS_Store` in
   `.gitignore`; add local Xcode user state (`xcuserdata/`, `*.xcuserstate`)
   and any new generated paths outside those directories. Prefer keeping all
   generated iconsets, apps, ZIPs, checksums and test output under ignored
   staging paths. Track inputs, scripts, plist, tests and docs. Audit tracked
   files and history for private paths, credentials and unrelated binaries
   before the first public push.
5. **README.md:** open with the icon, value proposition, a sanitized fixture
   screenshot and a prominent Releases link. Include architecture and tested
   OS vs deployment target, download vs source archives, verification/install
   instructions below, first-run steps, how to switch modes/recheck after
   relaunch, scope and omissions, feature walkthrough and recovery from Trash.
   Retain build/test/smoke commands, allocation vs reclaimable-space caveats,
   privacy and security limits, and links to [benchmarks](BENCHMARKS.md) and
   [original design](PLAN.md). No unverified Disk Inventory X speedup, publisher
   identity, system-wide coverage, or “app never modifies files” claim.

## 5. Reproducible packaging and publication

**Local release pipeline (to implement).** Keep `scripts/package.sh` as the
local build entry point producing `dist/DiskScope.app`. Add a release wrapper
`scripts/release.sh` for one-command clean builds and archive validation.

1. For a release, require a clean exact source commit. Record the SHA, version,
   build, `sw_vers`, `swift --version`, SDK/CLT versions, architecture and
   packaging tools in the release record. Use a fresh SwiftPM scratch path,
   `swift build -c release --product DiskScope --arch arm64` and matching
   `--show-bin-path` flags; use identical paths or compiler prefix mapping
   for build/debug paths. Set `LC_ALL=C`, `TZ=UTC`, umask 022. Build in a
   fresh staging directory, not on top of an old signed app; replace only the
   intended outputs after validation. Fail on missing inputs or mismatches.
2. Install the executable 0755, plist and icon 0644. Lint with `plutil -lint`,
   verify keys, check `lipo -archs` and deployment load commands, then
   `codesign --force --sign - --timestamp=none` on the complete bundle.
   Require `codesign --verify --strict --verbose=2` and inspect the signature
   for ad-hoc identity. No Developer ID, notarization, stapling or sandbox claim.
3. Archive the single top-level `DiskScope.app/` with relative names only.
   Normalize staged filesystem mtimes to a fixed ZIP-safe UTC time, preserve
   Unix modes, and pass a byte-sorted list of bundle files to macOS
   `/usr/bin/zip -X -0` via `-@` into a **new** ZIP outside the bundle. This
   bundle needs no resource forks or links. Reject unexpected files, symlinks,
   `__MACOSX`, build paths and traversal entries. Do not modify signed bytes.
4. Produce `dist/DiskScope-0.1.0-macos-arm64.zip` and a copy of the release
   artwork `dist/DiskScope-0.1.0.png`. From `dist/`, run
   `shasum -a 256 DiskScope-0.1.0-macos-arm64.zip DiskScope-0.1.0.png > SHA256SUMS`
   then `shasum -a 256 -c SHA256SUMS`. Extract into a fresh directory, verify
   bundle structure, icon, executable bit, versions and strict signature again.
   Run the repeatability checks in §6; do not claim cross-toolchain bit identity.
5. **Installation text:** download the named ZIP, not GitHub’s source archive.
   Compare `shasum -a 256 DiskScope-0.1.0-macos-arm64.zip` to the release digest
   before extracting. A checksum checks bytes, not publisher identity. Move
   DiskScope.app to Applications before launching and granting access. The build
   is ad-hoc signed, **not Developer ID signed or notarized**. A downloaded
   copy may be blocked by Gatekeeper. If the user independently trusts the
   source, explain Apple's per-app **Privacy & Security → Open Anyway** after a
   blocked launch where offered; otherwise build from reviewed source or stop.
   Never recommend disabling Gatekeeper or stripping quarantine. Managed policy
   may prevent launch.

**Publication is separate and currently blocked.** The effective GitHub account
has pull but not push access to the empty public target. No remote is configured
at baseline. Local work can proceed. Do not change credentials, bypass access
controls, use a fork as a substitute, push or create a release in this phase.

- At authorized delivery, verify the intended GitHub identity and
  `gh api repos/drvillo/diskscope --jq '.permissions.push'`. Require write
  permission and release capability. Recheck remote state/default branch and
  existing tags; verify the destination before configuring a remote, and do
  not overwrite unexpected history. Publish the tested commit from local
  `master` to the agreed default branch and an annotated `v0.1.0` tag pointing
  to that exact SHA. Verify both remote refs, including the peeled tag.
- Create a **draft** GitHub Release in `drvillo/diskscope` with
  `gh release create v0.1.0 --verify-tag --draft`, attaching the compiled
  ZIP, PNG and `SHA256SUMS`. Include the commit, ZIP hash, platform, highlights,
  install and consent steps, privacy/Trash limits, known gaps and signing
  warning. Download the draft assets separately, check hashes against local
  originals, unpack and launch. Publish only after validation; repeat download
  and verification from the public release page and record its URL and digest.
  Do not substitute GitHub’s automatically generated source archives.

## 6. Acceptance and evidence

Run reducer tests with fake probes/pickers and isolated defaults, then manual
TCC tests from Finder in a disposable local account/VM with a fixed, signed
Applications copy. Test the deployment floor and current supported macOS;
record exact build, OS, observed prompts, scope and outcome, marking untested
configurations explicitly. Do not reset the developer’s privacy database.
Use synthetic filenames and redact identifying information in evidence.

| Test | Pass condition |
| --- | --- |
| Fresh, upgrade and repeat launch | Visible foreground welcome once until a choice; copy and icon readable with keyboard/VoiceOver. Closing and reopening undecided returns to welcome. Zero protected I/O, prompts, picker calls or Scan creation before action, including menu/shortcut attempts. |
| Settings and relaunch | Button opens the exact FDA pane where supported. Simulated open failure still gives the full manual route. Returning without toggling or quitting mid-flow produces no success, limited prompts or scan. System Quit & Reopen and manual relaunch both resume recheck on the same bundle. |
| FDA granted or already on | Explicit check succeeds silently on a qualified probe; UI reports evidence only. Scan starts Data + System once on request. Real denials and policy skips still show. Terminal FDA alone and folder-only grants must not yield a false positive. |
| FDA off, declined or revoked | Negative probe shows blocked, not “declined”; no picker until Use Limited Mode. Revoke after a successful check and reopen; no cached success. A stale asynchronous positive cannot override a mode switch. Mid-scan errors remain visible. |
| Undetermined | Inject missing candidates, symlink, nonlocal/dataless, I/O error and conflicting results. No success, accusation of denial, startup walk, polling or automatic limited flow. Retry can recover. |
| Limited choices | Exercise Documents, Music, Desktop, Downloads, Pictures, Movies and custom local folder separately. Only the clicked choice opens a native panel. Test Cancel, selecting a different folder, empty folder, allowed without a prompt, OS denial and previously denied access. Only the selected readable root scans. No sibling probes or fallback to startup. |
| Limited coverage and lifecycle | Missing/replaced root, denied descendant, cancellation and skips stay distinguishable; zero errors still says selected folder only. Relaunch remembers mode, not paths or grants; reselect, switch to FDA and rescan. Rebuild/re-sign does not imply consent. |
| Regression | All nine baseline Swift Testing tests plus new state/probe tests pass normally and under AddressSanitizer. Existing package smoke still passes. Check tags, context targeting, navigation, manual Finder reveal and Cancel-default Trash sheet. Fake Trash only for mutation tests. Compare fresh generated-fixture totals in bulk and forced fallback, not just speed. |
| Icon and bundle | Round-trip ICNS with `iconutil`, verify standard pixel sizes, plist lookup, About and Finder Get Info. Check light/dark Finder, Dock, app switcher and welcome at small and Retina sizes after extraction and relaunch. No generic icon or missing files; strict signature passes. |
| Repeatability and integrity | Package the same signed bundle twice with different initial mtimes; ZIP hashes must match. Run two clean builds of the same commit in the pinned environment and compare ZIP, PNG and checksum files byte-for-byte. On drift compare extracted hashes, Mach-O UUID/debug paths, icon encoding, signature and ZIP metadata; resolve before calling the release reproducible. A corrupt copy must fail checksum validation. |
| External download | Verify source commit/tag, named compiled asset and published hashes. Test a browser-quarantined download on a separate clean account, document actual Gatekeeper behavior, then validate launch, activation, recheck, scan and quit/reopen. Local codesign verification is not Gatekeeper acceptance. |
| Security and wording | Review welcome, permission strings, status, README and release notes together. Trace fixture operations: no scanned-file content reads, placeholder hydration, telemetry, stored path list, unsolicited scoped prompts or unconfirmed writes to scanned data. No claim of an FDA dialog, certainty, permanent permission, guaranteed coverage, permanent removal, notarization or verified 2× speedup. |

Regression commands from the repository root (GUI login for smoke):

```sh
swift test --enable-swift-testing --disable-xctest
swift test --enable-swift-testing --disable-xctest --sanitize address
swift build -c release
scripts/package.sh
dist/DiskScope.app/Contents/MacOS/DiskScope --smoke-test
```

Use the [README fixture procedure](../README.md#benchmark) and record results
against the existing baseline. Review the bounded implementation diff, especially
TCC side effects, stale state, Trash eligibility and archive contents, before
tagging. Record remaining platform limitations separately from passing checks.
