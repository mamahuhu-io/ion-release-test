# Ion Windows Client

This directory is the Windows product entry point. It provides local shell tabs, up to four evenly split panes per tab, layout restoration, and settings. It includes SSH; directory browsing, single-file and recursive batch transfers with verified resume; read-only text preview and one-way incremental directory sync; in-app WebDAV with create/join/switch, three-way conflict resolution, delete recovery, and offline pending uploads; plus offline bilingual help, minimal diagnostics, bounded logs, and window/keyboard accessibility improvements. Install updates are separate.

## Layout and boundaries

- `Ion.App/`: C# / WinUI 3 window, terminal control, IME, selection, and clipboard.
- `Ion.NativeBridge/`: managed SafeHandle / C ABI; `native/renderer.cpp` is the D3D11 composition + Direct2D / DirectWrite platform drawing bridge.
- `Ion.Platform/`: local shell, SSH/SFTP, vault, DPAPI, and in-app WebDAV adapters.
- `Ion.SSHHelper/`: production SSH bridge console process deployed with the app; protocol, restricted pipes, and remote file context live in `Ion.Platform/SSHBridge/`.
- `Ion.Tests/`: Windows test program for the production bridge and platform services.
- `../ion-core/`: host/group/jump graph validation, plus revision selection and three-way merge decisions.
- `scripts/`: rerunnable build entry points.
- `../src/windows/`: Zig terminal state, render-frame copying, bounded IO, ConPTY, and Job lifetime. Terminal parsing reuses the shared core.
- `../test/windows/`: retained fixture services, production-linked picker checks, language-model checks and native SSH compatibility helpers. Current terminal/ABI/session regressions live in `Ion.Tests` and the Zig test targets; superseded standalone prototypes are not required.

The native layer copies visible cells, colors, combining characters, and double-width cells from the shared `RenderState`; it does not substitute a plain-text snapshot for the terminal image. DirectWrite uses the system font collection with Consolas as the primary font and system fallback for CJK and color emoji. Font files are not distributed with the app. The default cell is 10×22 DIP at font size 16; font size 10–32 and monospace font selection are supported. Font, cell metrics, hit coordinates, cursor, and IME anchors share one appearance model. Full-frame JSON copies and a version number avoid idle repaints.

## Build

The terminal core and session launcher use Zig 0.17.0, while the renderer and product policy library use Zig 0.15.2; WebDAV uses Zig 0.17.x. When running `windows/scripts/build-native.sh`, specify the two executables through `ION_CORE_ZIG` and `ION_LEGACY_ZIG`. The app uses the .NET SDK specified by `global.json`; WinUI / Windows SDK NuGet versions are pinned by RID lock files. Native outputs default to the gitignored `windows/artifacts/{arm64,x64}/bin/`.

```sh
# Repository root, with Zig installed; cross-buildable from macOS
bash windows/scripts/build-native.sh
zig build test-windows-core test-windows-input test-windows-core-resize \
  -Dwindows-core-only=true -Dsimd=false -Demit-macos-app=false -Doptimize=ReleaseSafe -j2
```

On a Windows development machine, add `dotnet` to PATH or point `DOTNET_ROOT` at the SDK directory. Put the matching native outputs in the directory above, then run:

```bat
windows\scripts\Build-App.cmd arm64
windows\scripts\Build-App.cmd x64
```

The app publish directory must contain `ion-windows-core.dll`, `ion-windows-renderer.dll`, `ion-session-launcher.exe`, `ion-product-core.dll`, and `ion-windows-ssh.dll`, plus the self-contained .NET / WinUI runtime and PRI resources. Starting the exe should show a real shell prompt, with the start directory taken from the current profile. Verify display and IME on an interactive desktop; success over SSH proves only the command-line tests.

`Ion.Tests` can be published on Windows with the same RID, and the matching-architecture `ion-session-launcher.exe` must be placed next to the test executable:

```bat
dotnet publish windows\Ion.Tests\Ion.Tests.csproj -c Release -r win-arm64 -p:RuntimeIdentifier=win-arm64 -p:Platform=ARM64 -p:IonArch=arm64 -p:RestoreLockedMode=true
Ion.Tests.exe C:\absolute\path\ion-windows-core.dll
```

## Workbench interface

PowerShell SSH/SFTP directory following is supported. After connecting, enable the copy command in the right file pane and paste it at an idle remote **Bash 4.4+/Zsh** prompt; it only enables the current session and writes no server config. Manual browsing pauses following, and re-checking resumes it; hiding the pane keeps transfers and pauses automatic directory queries. Directory following pauses inside nested shell/ssh/tmux, and the file pane still belongs to the original SSH connection; enabling is refused inside tmux/screen. Remote `ion_cwd_off` disables reporting. The reporting marker becomes invalid when the connection ends, so re-enable it after reconnecting. Use manual browsing when other remote shells or SFTP namespaces differ.

The PowerShell SSH/SFTP bridge supports basic commands. In a new interactive PowerShell inside Ion, use `ssh --ion-vault <saved alias>`; after unlock/authentication you can open the folder in the upper right and the terminal and SFTP share the connection; exiting SSH returns to the original PowerShell. Existing ssh functions/aliases are preserved; you can also try `ion-ssh --ion-vault <alias>`. Basic interactive connections for plain `ssh A2` (external `.ssh/config`), `ssh user@host`, and `-p/-l/-i/-J/-F` go through managed connections; complex configs, remote commands, and pipes run through the system SSH unchanged before authentication, where SFTP is unavailable. External configs do not automatically look up a vault host of the same name; Ion uses its own host fingerprint confirmation, and `ssh.exe` can bypass it explicitly. The build includes `ion-ssh.exe`, the matching DLL/deps/runtimeconfig, and reuses the app's self-contained .NET runtime; production builds do not depend on the `test/windows/ssh-bridge/` probe.

Tabs and the native title bar share one row: a single tab shows the session title, multiple tabs show labels, and the connection sidebar and bottom status bar are hidden by default. The top bar dropdown selects a local profile or searches unlocked SSH connections, filtering by name, alias, host, and user with favorites first. The more menu groups session, SSH, management, and help actions, and shortcut hints read the actual configuration. Tab context menus rename, split, and close, and single tabs can still be operated from the more menu. Settings and management pages return to the terminal via a back arrow. The file pane and task lifetime are separated: each SSH session keeps its own browse state and transfer queue, so transfers continue when the pane is hidden or the tab is switched; cancel, disconnect, closing the session, or quitting the app tears down safely and preserves recovery records. The right pane defaults to 380 DIP, resizable by dragging the divider or using the divider's left/right arrow keys, and the width is saved; medium windows use a top/bottom layout, and very narrow windows provide a file workspace. Normal file operations are on the **Files** page, while batch, sync, preview, tasks, and recovery are on the **Advanced & Tasks** page.

## Interaction

Click the terminal to type; Microsoft Pinyin pre-editing is handled by the actual WinUI TextBox, the candidate window is anchored to the cursor, and text is sent as UTF-8 only after commit. Esc cancels pre-editing; Ctrl+C interrupts the child process. Ctrl+Shift+C copies the selection, Ctrl+Shift+V pastes; shortcuts are intercepted in `PreviewKeyDown` to avoid duplicate sends caused by default text-box actions. When the app requests mouse reporting, it forwards the protocol; holding Shift overrides it with local selection/scrolling.

The development check mode validates graphics-resource destroy/recreate without closing the session. Device removal, reset, and D2D target loss all use the same resource-rebuild logic; after three consecutive failures it stops retrying and shows an error.

## Validation scope

This scope is not a Windows release. Record ARM64 VM, emulated x64 process, and physical x64 GPU results separately. Full Kitty keyboard events, various keyboard layouts/AltGr, cross-cell complex text shaping, an accessible terminal tree, multi-monitor physical GPU recovery, and install updates are outside the current validation.

`--acceptance` is only for fixed-output and controlled graphics-anomaly checks; it does not inject real driver faults.

## Configuration and operation

The default data directory is `%LOCALAPPDATA%\Ion\Windows`; `settings.json` stores appearance, shell profiles, shortcuts, and tab layout, and `settings.json.bak` is the previous version. Corrupted files are kept as `.invalid-*` and defaults are loaded; unknown versions are refused on write. Only one instance may hold the lock in a directory. Keep this separate from Apple vaults, sync data, and development build outputs.

"+" uses the default profile; the dropdown creates other profiles; "Split" adds up to 4 evenly split panes; "Toggle Orientation" switches between horizontal and vertical layout. Clicking a pane changes the active area, and with multiple panes a thin blue border marks the current one; closing confirms and ends the corresponding shell and child processes. Drag tabs to reorder. Settings support profile name, executable, argument array, start directory, default profile, light/dark theme, monospace font size, Chinese/English, and shortcuts. Arguments are stored separately as a JSON string array; no concatenated command is built and re-interpreted by the shell.

Default shortcuts: Ctrl+Shift+T new tab, Ctrl+Shift+D split, Ctrl+Shift+W close current pane, Ctrl+Tab next tab, Ctrl+Shift+S settings, Ctrl+Shift+C/V copy/paste. Ctrl+C is reserved for the terminal process. Settings can change these shortcuts and reject duplicate conflicts.

Layout restoration recreates sessions; background tabs start their shell only on first activation and do not restore old processes, screen contents, or program state. "Read Current Screen" provides a read-only, selectable text snapshot for assistive technology; it is not a full dynamic accessible terminal tree. Mouse protocols, IME, and the selection/copy rules are unchanged.

`logs/` stores app lifecycle, error types, and session performance records; normal mode writes no terminal input, output, profile arguments, or environment variables. `--data-dir C:\absolute\path` isolates development check configuration. Automated checks must provide a separate data directory:

```bat
windows\scripts\Test.cmd arm64
windows\scripts\Test.cmd x64
rem Run in an interactive Windows desktop; use a new test directory each time
windows\scripts\Test-Desktop.cmd arm64 C:\Temp\Ion-Arm64-New
windows\scripts\Test-Desktop.cmd x64 C:\Temp\Ion-X64-New
```

The desktop script checks real output isolation, split panes, ordering, appearance updates, and quit/relaunch; a failure window keeps the error for diagnosis. x64 in a VM is emulated and cannot replace physical x64 validation. Split panes divide evenly in one direction; arbitrary nested trees and draggable dividers are not provided.

## SSH and vault

The sidebar "Vault / Manage Connections" provides creation, password/recovery-key unlock, locking, password change, and host/group/tag/favorite editing. Passwords are at least 12 grapheme clusters; the recovery key is shown only at creation, so keep it offline yourself. The vault locks after 10 minutes idle, authentication tasks in progress are cancelled with the lock, and connected terminals can continue working. Windows Hello/DPAPI quick unlock is not provided.

Select a host and click the connect button next to the list. First-time and changed host keys must be verified through a trusted channel and explicitly confirmed; the default is cancel. Password, encrypted private key, keyboard-interactive, and Windows OpenSSH agent are supported. Private keys are bound to a local absolute path; the agent must be enabled and loaded by the user, the app does not start a service, and Pageant and agent forwarding are unsupported. `automatic` can choose authentication based on server capabilities; inputs in the authentication dialog are used only for that attempt and are not saved automatically.

ProxyJump uses saved aliases, comma-separated, up to 8 jump levels; each level verifies the host key independently. More actions → Disconnect Current SSH keeps the screen history; an ended SSH pane can use Reconnect SSH, creating a new tab and reading the current unlocked vault. Splitting a pane remotely creates an independent SSH connection; restart restores only the local layout. The app does not automatically restore SSH or save terminal input/output.

Encrypted backups export to a new file. Restore requires a preview, review, and confirmation checkbox; the old ciphertext keeps the only backup, and device private-key paths must be rebound. Documents linked to cloud sync are read-only. SSH config only previews explicit Host blocks and refuses to execute ProxyCommand/Include/Match/wildcard rules; a second click writes. SSH host trust is stored in a local public-key registry protected by ACLs and is not included in vault backup or sync.

For the native build, first generate the two-architecture libssh2/OpenSSL per the [dependency notes](third-party/README.md), then run:

```sh
python3 windows/scripts/build-ssh-bridge.py
bash windows/scripts/build-native.sh
```

Windows publishes with the existing `Build-App.cmd`. Vault/model tests and protocol check entry points are `Ion.Tests.exe --vault-only <public vectors> <output>`, `--w3-models <fresh directory>`, `--w3-ssh <fresh directory> <dedicated encrypted private key>`, `--w3-agent <loaded dedicated public key file>`, and `--w3-lifecycle`. SSH tests should only connect to the isolated loopback fixture provided by `test/windows/w3/ssh-fixture.py`; agent checks filter by the given public fingerprint and must not use real user keys.

Interop probes are in `../test/windows/w3/`; production code does not reference the test directory.

## SFTP browsing, transfer, preview, and sync

In a connected SSH pane, click "SFTP Files" to open the file browser in the same transport; enter a POSIX path and click "Open / Refresh", or double-click an explicit directory or click "Enter Selected Directory". The initial location comes from SFTP realpath("."), independent of the terminal cwd. Symlinks are shown as links and not entered automatically; remote non-UTF-8 names currently report an explicit error.

"Cancel Read" only cancels the current directory request; after pending protocol requests finish, the terminal connection continues to use it. If a network step exceeds 20 seconds or the overall operation exceeds 2 minutes, close SSH and report an error, avoiding continued operation with indeterminate native state. Each directory holds at most 10000 entries and accumulated names at most 4 MiB; the queue holds at most 8 items (directory requests and transfers combined).

Single-file transfer: enter an absolute local drive path and an absolute remote POSIX path, then click "Queue Upload" or "Queue Download"; selecting a normal remote file fills in the remote path. The target must not exist; existing targets are not overwritten. Show task status and transferred bytes; cancel the selected task or all tasks in the window; closing the window requests cancellation and waits for safe teardown, keeping the terminal connection usable. Keep at most 32 tasks per window.

Transfers first write a UUID temporary file in the same directory, verify it by full SHA-256 readback, then commit; downloads commit through the still-held Windows file handle, and the parent directory handle is held throughout. Reject local reparse points, device paths, UNC, and reserved names. Drive long paths are supported, files are capped at 1 TiB, and a single step with no progress for over 20 seconds or a transfer over 24 hours closes the connection. Uploads rely on the server's standard SFTP no-overwrite rename semantics and use no overwrite fallback; not every server guarantees cross-object atomicity or durable persistence.

Failures or cancellations keep recognizable temporary files and `sftp-transfer-*.json` in the app data directory, containing paths, progress, endpoint/verified host-key identity digests, and no authentication credentials. A lost commit confirmation shows "result unknown"; check the remote target before operating. No automatic retry or resume, and no normal delete or rename.

Batch transfer: click "Preview Batch Upload / Download", review the plan, then click "Execute Previewed Plan". If the multi-source box is empty, the two paths above are one exact source/target pair, e.g. local `C:\data\project` → remote `/uploads/project`; when multiple absolute sources are entered, each item's basename is joined under the target directory above. Empty directories are included; at most 64 sources, depth 16, 2048 objects, 2 MiB of path bytes, and 1 TiB total file size. Reject links, Windows reserved names, case/NFC collisions, and unconfirmed source types. Re-check sources and directory members before execution; changes require a new preview.

Existing files explicitly choose "Stop", "Skip", or "Keep Both"; the latter appends `.ion-copy-<UUID>` and does not overwrite the original. Type conflicts require a different target root. After cancellation, completed files, created directories, and active file temporary state are kept, with no automatic rollback. Remote path checks cannot fully exclude races where another server user replaces an ancestor directory.

Resume box: enter an `sftp-transfer-*.json` in the current app data directory and click "Verify Source and Fragment, then Continue"; you can also list recent records. v2 records bind the verified endpoint/host key and the full source SHA-256; re-verify the full source and existing fragments before continuing, and still verify by full readback at the end; verification reads existing bytes and does not avoid that network IO. Refuse to continue if the source changed, is a link, is a duplicate resume, or the target exists. Older-format records cannot resume directly; completed, committing, and unknown-result records also cannot retry and must be checked and retransferred to a new target.

Select a normal remote file and click "Preview Selected Text" to view it read-only in the window. At most 256 KiB; strict UTF-8 (including BOM) and BOM-marked UTF-16 LE/BE are supported; invalid encodings, binary control content, and oversized files are explicitly rejected, with no truncated fragments shown and no script or terminal escapes executed. Preview can be cancelled, and closing the window tears down safely.

Directory sync uses the two directory root paths above, with the multi-source box empty. Click "Preview Local → Remote Sync" or the reverse button to list added, identical, changed, and target-only items by full content digest, then click "Execute Previewed Plan". Identical files are skipped, changed files follow the current conflict policy, target-only items are kept; this is one-way incremental copy, not a mirror, and does no mirror deletion. Re-compare directories and content before execution; changes require a new preview. Digests and readback add IO; there is no background scheduled sync or two-way merge.

Protocol checks use `test/windows/w4/sftp-fixture.py`, reusing the test dependencies pinned in `test/windows/w3/requirements.txt`; the fixture only listens on loopback 22324 (SFTP) and 22325 (SSH without SFTP). In a Windows development environment, point these two ports at the fixture and run `windows\scripts\Test-SFTP.cmd arm64` / `x64`. Single-file checks run `windows\scripts\Test-SFTPTransfer.cmd arm64 C:\new-isolated-test-dir` (or x64); the directory must be new. The test generates a 64 MiB file and injects cancellation, permission, corruption, conflict, and network-loss cases. Batch/resume checks run `windows\scripts\Test-SFTPBatch.cmd arm64 C:\new-isolated-test-dir` (or x64), covering recursion, conflicts, bidirectional recovery after cancellation, and independent-process recovery. Read-only preview and sync checks run `windows\scripts\Test-SFTPFinal.cmd arm64 C:\new-isolated-test-dir` (or x64). The full regression entry is `windows\scripts\Test-SFTPAll.cmd arm64 C:\new-isolated-test-dir` (or x64), running in sequence. All credentials are public test data; do not point these scripts at real user servers.

An existing desktop preview build is a separate copy and does not upgrade automatically when the development directory is rebuilt.

## WebDAV usage and rerun

The toolbar "Vault Sync" opens in-app settings. Enter the final HTTPS address, username, an existing dedicated directory, and the same production/development space as other devices; test the preview first, then check the confirmation to save local DPAPI credentials. Selecting a target does not enable it automatically: an empty target can be enabled for upload, an existing other vault requires its password/recovery key, preview, and confirmation to join. An already linked local vault must disable sync before joining.

Sync uploads only the host/group allowlist projection. A separate checkbox in host editing explicitly allows that connection's password/private-key passphrase to participate in encrypted sync; private-key files, paths, history, trust records, and terminal settings are not uploaded. Private keys are rebound on the receiving device. Before switching/joining/restoring, keep a ciphertext backup of the original vault; historical backups still use the password in effect at the time. Old cloud vaults are not deleted by switching or unlinking this device.

Concurrent edits are resolved per item by choosing local or remote, including deletions and password-wrapper conflicts; a choice applies only to that local/config/remote ETag and ciphertext digest. Offline or unknown writes stay pending, and retry checks first; if the whole linked remote object disappears, stop rebuilding. Recoverable deleted items require restoring the parent group first, then the host, then syncing. With sync enabled, the app checks about every 60 seconds while running and the vault is unlocked; locking pauses it. There is no Windows background service and no sync after exit.

Public sample rerun (do not point at a real server):

```sh
python3 test/windows/w5/sync-interop.py
python3 test/windows/w5/dav-fixture.py
```

Copy the generated payload, swift-sync, swift-merges, and swift-cloud JSON to a standalone Windows sample directory, point guest loopback 58956/58957 at the sample, and run:

```bat
windows\scripts\Test-Sync.cmd arm64 C:\public-fixtures C:\new-arm64-results 58956
windows\scripts\Test-Sync.cmd x64 C:\public-fixtures C:\new-x64-results 58956
```

Use a new results directory each time and run the two architectures in order. The test resets the dedicated sample process's in-memory state; do not run it in parallel with UI checks. For the sync UI, use the [product app checks](../test/macos/p6-ui/README.md#windows-standalone-run). Real third-party services, full two-device macOS app operation, physical x64, and installer distribution require separate validation.

## Help, diagnostics, and stability rerun

The toolbar provides offline Chinese/English help, diagnostics, and selectable current-screen text. F6 switches between the terminal and toolbar, and the toolbar wraps by width. Diagnostics show only version, architecture, resource, and window counts; they do not read vaults, paths, terminal output, or credentials, and do not upload automatically. Each app log entry is at most 16 KiB, each file about 1 MiB, and up to 8 owned files; old session directories and user files are never cleaned up.

In Windows `windows/`, set DOTNET_ROOT to the existing SDK, then run (the result path must not exist):

```bat
scripts\Test-Readiness.cmd arm64 C:\Ion-TestResults\arm64 30
scripts\Test-Readiness.cmd x64 C:\Ion-TestResults\x64 30
```

Each command builds a standalone test host, checks the diagnostics allowlist/log bounds, the local terminal core and real ConPTY, and runs the specified number of minutes of create, echo, resize, exit, and release cycles. Resource thresholds are a post-warmup private-memory increase of at most 128 MiB and a handle increase of at most 64; this is not a GPU or long-running remote-connection test. Failures keep logs, and an echo failure also records the public sample screen; use isolated test data.

Real x64 devices, a full terminal TextPattern/live per-character reading, high-contrast terminal colors, and physical GPU/multi-monitor scenarios are outside the current validation. x64 emulation in an ARM64 VM is not native x64 support. Signed install, upgrade, and uninstall are separate.

## File workspace checks

Production services: `Ion.Platform/SFTPTransferQueue.cs` owns session tasks and cancellation scopes; `Ion.App/SFTPPanel.cs` manages the view for the active SSH pane. Hiding the pane does not close the queue. Active disconnect / closing the session / normal exit cancels and waits for accepted tasks and batch work to finish; abnormal termination uses the existing transfer log to verify recovery, with no promise of background residency or continued transfer after a disconnect.

In an isolated loopback SFTP fixture and a fresh test data directory, run:

```bat
rem After building both architectures, the test service must provide loopback 22324 / 22325.
windows\scripts\Test-SFTPDesktop.cmd arm64 C:\absolute\new-arm64
windows\scripts\Test-SFTPDesktop.cmd x64 C:\absolute\new-x64
rem Ion.Tests is published with the matching RID, with that architecture's native dependencies alongside.
Ion.Tests.exe --u3-queue C:\absolute\new-queue
```

The desktop check uses a public fixed loopback sample, a fresh directory, and the process argument `--u3-acceptance`; it does not read user hosts or trust stores. `--u3-inspect` only keeps the same check flow on the pane for UI inspection; it is not a success marker for automated tests. Real x64 devices, multi-monitor, and the full scaling matrix follow the existing device validation boundaries.

To exercise file management, start the [SFTP sample](../test/windows/w4/sftp-fixture.py) with `--file-management`, forward guest loopback 22324 to the sample, and run `Ion.App.exe --data-dir <new nonexistent directory> --sftp-alignment-acceptance` on an interactive desktop; this covers file browsing, drag-and-drop, new folder, rename, preview, delete, and conflict handling.

### Management pages and feedback

Connection, vault sync, and settings share an adaptive sectioned page: use left navigation when wide enough and a top selector in small windows; input is preserved between sections, and a back button or `Alt+Left` returns to the terminal. Results are fixed at the bottom of the page, long results scroll, and a progress ring shows during processing. A failed settings validation keeps the current page and draft and writes no invalid configuration; the host form becomes single-column in narrow windows.

The explicit isolation checks in `Test-Desktop.cmd` include: Chinese/English × light/dark themes, wide/narrow navigation, invalid shortcut save failure, section draft retention, actual management-page construction and terminal focus restoration, and busy-page cancellation teardown. The log marks `u4-acceptance`. These in-process checks do not replace manual mouse/keyboard checks, system multi-scaling, or real x64 validation.

### Title bar DPI handling

`Ion.App/TitleBarLayout.cs` adapts the locked WinUI version's `LeftPaddingColumn` / `RightPaddingColumn`: system insets are physical pixels, layout columns use DIP, and the conversion follows the current XamlRoot scale. Keep the system caption buttons and `TitleBar.RecomputeDragRegions()`; when template parts are missing, keep the SDK's original layout and emit diagnostics, and re-check when upgrading the SDK. `Test-Desktop.cmd` includes actual geometry checks for single/multiple tabs, maximize/restore, and window resizing, logged as `titlebar-insets` and `titlebar-check`.

### Title bar and terminal area

The system caption uses Tall, vertically aligned with the 48 DIP custom title bar. A single terminal has no outer border, split panes keep only thin inner lines, and the normal status row is collapsed. The terminal canvas, surroundings, and sub-cell remainder use a consistent background. The native renderer exports `ion_renderer_content_inset` for C# grid sizing, mouse, and IME coordinates; install the app and native renderer DLL as one publish directory.

The isolated desktop regression adds title-bar center-offset and `u5b-check` layout/session-exit checks; the SFTP desktop check also covers the terminal area in side-by-side and top/bottom layouts. Full system multi-scaling and real x64 validation are recorded per environment.

### Terminal themes

The "Theme" setting offers search across 463 shared Ghostty themes, ANSI/cursor/selection sample previews, and drives the terminal, title bar, tabs, and management UI light/dark together; interface light/dark is no longer chosen separately. The title bar and active tab use the terminal background, while other panels and interaction states keep color differences and semantic colors. Preview and back do not change running terminals, and saving updates existing local/SSH sessions while keeping processes and output. The settings file is version 2; old settings normalize in memory to follow the theme, and the original file is backed up on save; compatible original terminal light/dark and existing theme IDs are preserved. If a theme is missing, keep the original ID and show a notice, temporarily falling back to a compatible color scheme.

The directory is embedded in the platform assembly; see `Ion.Platform/Resources/README.md` for the source and regeneration, and the publish files include the theme license. This edition does not import arbitrary configs, transparency, blur, or background images, and does not add theme settings to vault cloud sync. The native API adds `ion_core_surface_theme` with size/version checks, keeping the old two-color interface. ANSI 16-color defaults can be hot-switched; application OSC overrides are preserved and reset to the current theme defaults; indices 16–255 keep the existing standard color cube. Cursor foreground/background use block-cursor drawing, and selection and IME foreground use the selected theme.

`Test.cmd` includes directory, old config, missing theme, ANSI/true color, OSC override/reset, and invalid ABI tests; `Test-Desktop.cmd` includes `u5c-acceptance`, verifying actual theme page search, preview cancellation, save, hidden-session updates, and window appearance. Check source-directory consistency with `generate-themes.py --check`; source-data consistency does not imply identical font pixels across platforms.

The notification bar collapses entirely when closed, including margins; the desktop title-bar regression measures the gap from the title-bar bottom to the content top and covers notification expand and close-restore.

### Tab selection and switching presentation

The selected tab uses a subtle gradient: the upper part keeps a clear background, the lower part transitions to the terminal color, the bottom edge fades, and a small native arc creates a soft join. The unselected background, hover/press colors, 40 DIP height, and overall title-bar layout are unchanged; no short underline is shown. A few mid-luminance themes automatically limit gradient strength to keep text and close buttons readable. The workspace mounts on first access, then keeps views and graphics resources and only toggles visibility; closing a tab removes the mounted view. Hidden terminals stop their refresh timer, reactivation draws immediately, and normal Loaded no longer rebuilds the renderer. The pane attaches only after the native swap chain draws and presents its first frame successfully, avoiding display of an uninitialized buffer.

The desktop regression adds `tab-switch-acceptance`: checks under light/dark themes for actual tab template gradient, bottom original color, border fade, arc drawing, unselected solid-color retention, renderer rebuild counts, hidden timers, process/output/focus retention, and close release. Device-failure recovery keeps a separate path; manual observation of transition frames cannot be replaced by final screenshots or process-retention checks.

Tab titles now auto-update using macOS's "location · program name" rule; default interactive PowerShell sessions enable directory and command activity reporting, cmd reports the directory through a session-level PROMPT, and `title` remains as the app-title fallback when directory information is missing. Manual names take priority, and "Restore Automatic Title" in the more menu or tab context menu restores it; renaming to empty also restores it. Remote directory/program depends on the server shell's reporting, and the local directory is not presented as the remote location.

Tabs and the single-tab top add a fixed type icon and a separate execution animation. PowerShell/cmd/managed SSH are distinguished by actual session type; with reliable command lifecycle reporting, a running command shows the same dot-matrix animation as macOS after the observation delay, and stops when idle. cmd unifies directory titles and does not infer running state from the title.

On this local Windows test machine, the development copy lives at `F:\Ion\Development\windows`; run `call F:\Ion\Development.cmd` to set the SDK, cache, and temp directories for the build. The user data directory is preserved.

## Default UI language and upgrades

A new data directory follows the system's preferred UI languages, with English
fallback. Existing `Language` choices are preserved. Existing settings without
a `Language` field keep the previous implicit Simplified Chinese preference,
including after workspace autosaves or settings edits. Loading does not rewrite
those files. Select System Default explicitly to opt an older installation into
system language selection; reopen the application to apply the saved choice.

Portable migration checks (no WinUI, signing or native DLLs required):

```sh
cd test/windows/settings-language
dotnet run --project SettingsLanguage.csproj
```

Start from the repository root before the `cd` step. Windows native
language selector/reopen acceptance remains part of the release checklist.
