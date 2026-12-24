# Hot Reload: Progress Log

`hotreload-ios`: hot reload for **any iOS app** with [InjectionNext](https://github.com/johnno1962/InjectionNext) (InjectionIII until D18),
run as one command, **without adding anything to the project**. It was built first inside the
ShopRx sample app (`tools/hotreload/`) and then moved to `~/Developer/hotreload-ios` as a global tool (steps 9–10).

- **Started:** 2026-12-05
- **Status:** ✅ Working and tested. Committed in `~/Developer/hotreload-ios` (git); offline tests in `tests/run.sh`.
- **User guide:** [`HOT_RELOAD.md`](HOT_RELOAD.md)
- **Why things are done this way:** [`DECISIONS.md`](DECISIONS.md)

---

## Current state

| Item | State |
|---|---|
| Hot reload of a view controller change | ✅ Tested (Home background colour changed live, then changed back) |
| Hot reload of a view model change | ✅ Tested (`ProfileViewModel` "About" text: 1.0 → 2.2 → 3.0) |
| Old Rx bindings disposed on reload | ✅ Tested (log shows `(old Rx bindings disposed)`) |
| Automatic simulator selection | ✅ One open: tested for real. Several open: tested with fake data (answers 2, Enter, invalid, Ctrl-D). None open: tested with fake data only. |
| `r` restart, `q` quit | ✅ Tested with `expect` |
| Automatic restart after a crash | ✅ Tested (forced crash with `SIGSEGV`) |
| Crash-loop guard (10 s) | ✅ Tested |
| Why the app stopped + report (D23) | ✅ Tested (crash, exit(), SIGKILL, SIGTERM, simctl killed, launch failure) |
| Build error during restart → script keeps running | ✅ Tested |
| Restart rebuild time (1 file changed) | ~7 s |
| Works with any project (`hotreload-ios` command) | ✅ Tested with ShopRx (run from a subfolder) and a new UIKit + SwiftUI app without RxSwift (run with `--project`) |
| SwiftUI screens left alone instead of blanked | ✅ Tested (message shown, app kept running) |
| `.hotreload-ios` per-project file | ✅ Parser unit-tested (quotes, spaces, comments, unknown key, no trailing newline) |
| Build configuration taken from the scheme | ✅ Tested with per-environment schemes and configurations (no `Debug`), a plain Debug/Release project and a workspace (D22) |
| Launch crash `Symbol not found` when ⌘R works (D24) | ✅ Gone on the affected app with 1.2.3 (`-no_deduplicate`); the next stop there was `Library not loaded` |
| Launch stop `Library not loaded` when ⌘R works (D24) | ✅ Tested on a ShopRx copy with a pod not embedded (1.2.4); ⏳ to be confirmed on the affected app |
| Saving a file of one of the app's frameworks (D25) | ✅ Start-up check covers embedded frameworks; `Could not locate command` rebuilds once |
| Framework compiled with Whole Module hot reloads (D26) | ✅ Tested on a ShopRx copy with a 151-file Whole Module framework (1.2.6) |
| Files of other workspace projects and local Swift packages hot reload on the first save (D27) | ✅ Tested on a ShopRx copy (1.2.7) |
| Files of a framework another scheme builds hot reload (D28) | ✅ Tested in the ShopRx project (1.2.8); ⏳ to be confirmed on the affected app |
| Files of a static framework, or one compiled with compilation caching, that another scheme builds hot reload (D29) | ✅ Tested in the ShopRx project (1.2.9); ⏳ to be confirmed on the affected app |
| Each fallback for a file with no compile command gives the root cause and the fix, and saves a report (D30) | ✅ Tested in the ShopRx project (1.2.11) |
| Files keep their compile command after xcodebuild prunes old logs; a missing one is built and injected without a restart (D31) | ✅ Tested in the ShopRx project (1.2.12); ⏳ to be confirmed on the affected app |
| Files of development pods and local packages outside the project folder hot reload (D34) | ✅ Tested on a copy of the ShopRx workspace with `../LoginKit` and `../ShopKit` (1.4.0) |
| `hotreload-ios version` says which copy runs and whether GitHub has a newer version (D32) | ✅ Tested in a throwaway clone (1.3.0) |
| After an injection, the screen on top gets new view properties before it is rebuilt; its layout stays intact and changed initial values show (D33) | ✅ Tested on a copy of the ShopRx project (1.3.1) |
| A `UITableViewController` on top keeps its list after a save, and shows changed cell code (D35) | ✅ Tested on a copy of the ShopRx workspace, Example app (1.4.1) |
| Saving a file of another app or a target the app doesn't use says so instead of rebuilding and restarting (D36) | ✅ Tested offline on the ShopRx workspace (1.4.2) |
| App code behind a `NSClassFromString("XCTestCase")` unit-test check runs, as under ⌘R (D37) | ✅ Tested live on a copy of the ShopRx workspace, scheme ShopRx-UAT (1.5.0) |
| Offline tests (`tests/run.sh`, D40) | ✅ 81 checks pass, about 16 s, no simulator (1.6.0) |
| Session files and the app cleaned up however the script ends: `q`, closed terminal, error (D38) | ✅ Tested live: `q`, SIGHUP during a rebuild; stale sessions removed at start-up (1.5.1). A terminal closed without SIGHUP stops the session too (D44, 1.6.0, tested with `expect`) |
| Launch arguments and environment for the app (`-- ARGS`, `APP_ARGS`, `-e`, `APP_ENV_*`; D41) | ✅ Tested live: the app printed its arguments, a `UserDefaults` value from them and the variable, after launch and after `r` (1.6.0) |
| Start link opened after each launch (`--open-url`, `OPEN_URL`; D42) | ✅ Tested live: the app's `scene(_:openURLContexts:)` got it after launch and after `r`, without the "Open in …?" alert; an unhandled scheme and a non-universal https link are reported, Safari not opened (1.6.0) |
| Simulator by name, created when missing (`--sim "iPhone 17 Pro"`; D43) | ✅ Tested live (a name; a device type with no simulator, created on the named iOS); matching unit-tested on fake `simctl` data (1.6.0) |
| Version | **1.6.0** (`hotreload-ios --version`; D19) |
| Tool folder under git | ✅ `~/Developer/hotreload-ios` is a git repo, remote `origin` = GitHub `my-script-dev` |

### Files

| File | Purpose |
|---|---|
| `~/Developer/hotreload-ios/hotreload-ios.sh` | The `hotreload-ios` command: project/scheme detection, simulator selection, build, launch, `r`/`q` keys, crash watch |
| `~/Developer/hotreload-ios/AutoReload.m` | Helper dylib (not part of any app). After each injection it resets `disposeBag` (RxSwift) and rebuilds the visible UIKit screen; it skips SwiftUI screens. |
| `~/Developer/hotreload-ios/log-filter.pl` | Folds InjectionNext's output into one status line per save; primes the first save |
| `~/Developer/hotreload-ios/NetworkGuard.c`, `XCTestGuard.m`, `Interpose.h` | Built into the helper: the network guard (D16), XCTest hiding (D37), their shared `DYLD_INTERPOSE` macro |
| `~/Developer/hotreload-ios/tests/run.sh` | Offline tests (D40) |
| `~/Developer/hotreload-ios/install.sh` | Creates or removes the `~/.local/bin/hotreload-ios` symlink and runs `setup` |
| `~/Developer/hotreload-ios/README.md` | Tool overview: install, use, keys, files, requirements |
| `~/Developer/hotreload-ios/HOT_RELOAD.md` | Full user guide |
| `~/Developer/hotreload-ios/PROGRESS.md` | This file |
| `~/Developer/hotreload-ios/DECISIONS.md` | Design decisions and rejected alternatives |
| ShopRx `README.md` | "Hot reload (optional)" section: run `hotreload-ios` in the project folder |

Also created by the command:
- `~/.local/bin/hotreload-ios`: symlink to `hotreload-ios.sh` (made by `install.sh`)
- `~/Library/Caches/InjectionNext-cli/2.0.2RC6/InjectionNext.app`: the downloaded release
- `~/Library/Caches/InjectionNext-cli/AutoReload.dylib`: the compiled helper

### Environment it was built and tested on

| | |
|---|---|
| Xcode | 27.2 (27B52). It has no Simulator.app; simulators are shown in `DeviceHub.app` |
| Simulators | iPhone 17 (iOS 26.2) for tests; your iPhone 17 (iOS 27.2) was left alone |
| InjectionNext | 2.0.2RC6 (GitHub release); InjectionIII 5.2.1RC5 before D18 |
| Shell | macOS `/bin/bash` 3.2 |
| Project path | Contains spaces (`IOS App/Test space`). Works. |

---

## Timeline

### 1. Research
- Read InjectionIII's README and the runtime source (the `HotReloading` package it bundles).
- Key findings:
  - **The `iOSInjection.bundle` can run "standalone".** If it can't connect to InjectionIII.app, it watches files and recompiles inside the simulator itself.
  - **Since Xcode 16.3, compile commands are only logged with `EMIT_FRONTEND_COMMAND_LINES=YES`.** InjectionIII reads them from `.xcactivitylog` files.
  - **Methods of structs and `final` classes need `-Xlinker -interposable`** to be replaced.
  - **InjectionIII doesn't redraw the screen itself.** It calls `@objc func injected()` if a class has one, and always posts `INJECTION_BUNDLE_NOTIFICATION`.
  - **The file watcher has quirks:**
    - The first file event after a launch is used to find the build log.
    - Changes are ignored while the app isn't active.
    - Paths under `~/Library` and hidden folders are ignored.

### 2. First version of `hotreload.sh`
- Download the release, build with the injection settings passed on the command line, then launch with `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES` in standalone mode.
- Problems hit and fixed:

| Problem | Cause | Fix |
|---|---|---|
| `Unable to find application named 'Simulator'` | Xcode 27 has no Simulator.app | Opening the window became best-effort; later the script uses DeviceHub.app |
| First save did nothing | The watcher uses the first event to find the build log | Documented: save again; fixed later in step 12 |
| `Could not locate compile command` | The build compiled nothing, so its log had no compile commands | Check the log after the build; if needed, touch the sources and build again |

- Verified: Home `collectionView.backgroundColor` changed to mint live, then back to `.clear` with a second injection.

### 3. Documentation
- Wrote `HOT_RELOAD.md` in the project root, covering requirements, quick start, commands, what can and can't be hot reloaded, how it works, troubleshooting, removal and limitations. It was later moved into `tools/hotreload/`.
- The ShopRx app `README.md` got a "Hot reload (optional)" section linking to the guide.
- Later, the app README was moved into `tools/hotreload/` too. It was put back in the project root, and `tools/hotreload/README.md` became a hot reload overview (quick start, keys, files, requirements) that links to `HOT_RELOAD.md`, `PROGRESS.md` and `DECISIONS.md`.
- Clarified for the user: **don't** build or run from Xcode; only run the script.

### 4. Bug: view model changes didn't show
- **Report:** changing the "About ShopRx" text (`Version 1.0`) in `ProfileViewModel` didn't update.
- **Cause:**
  - Re-running `viewDidLoad()` added a second set of Rx bindings, and the old set stayed alive in `disposeBag`, which is a `let`.
  - `selectionRelay` survives the reload, so the **old** closure ran first and showed the old alert.
  - UIKit then ignored the new alert, because one was already on screen.
- **Fix:** before re-binding, `AutoReload.m` puts a new `RxSwift.DisposeBag` into the view controller's `disposeBag` ivar. It creates the bag through RxSwift's exported Swift symbols at runtime. Releasing the old bag disposes the old bindings.
- **Follow-up fix:**
  - `__attribute__((swift_self))` isn't a clang attribute and was silently ignored, so the metadata would have gone in the wrong register.
  - Changed it to `swift_context` (LLVM `swiftself`), and the helper is now built with `-Werror`.
- **Test:**
  - A throwaway probe dylib, triggered by Darwin notifications, switched to the Profile tab, "tapped" About and printed the alert text.
  - Results: `Version 1.0` before the edit, `Version 2.2` after injection, `Version 3.0` after a further edit.
- **Test-environment lessons:**
  - Projects under `/tmp` don't work: it's a symlink, so the paths don't match the build log.
  - Projects under `~/Library` don't work: the watcher ignores that folder.
  - Tests now use a temporary copy in `~/hotreload-selftest`, which is deleted afterwards.

### 5. Automatic simulator selection
- **Order:**
  1. `SIM_ID`, if set.
  2. The single booted simulator.
  3. If several are booted: a picker sorted by `lastUsedAt`, or the most recently used one when there's no terminal to ask in.
  4. If none is booted: boot the most recently used iPhone and open DeviceHub.app (Xcode 27) or Simulator.app (older Xcode).
- **Fixed during testing:** pressing Ctrl-D at the picker made `set -e` exit silently. It now falls back to choice 1.
- **Tested:**
  - One simulator open: for real.
  - Several open: with fake data, answers 2, Enter, invalid and Ctrl-D, using `expect`.
  - None open: with faked `simctl`.

### 6. Structural changes: analysis
- Explained what hot reloads live:
  - adding, removing or reordering views in `setupUI()`
  - constraints
  - view model logic
- And what needs a restart:
  - adding or removing stored properties
  - changed initial values
  - `lazy var` layouts
  - custom view and cell `init`
  - new files
- Concluded that modifying InjectionIII can't fix the restart cases safely (see D9 in `DECISIONS.md`).

### 7. Hot restart (options 1 and 2)
- **`r` key:** stop the app, rebuild only the changed files, reinstall and relaunch.
- **`q` key and Ctrl-C:** stop the app and exit.
- **Crash watch:**
  - If the app stops on its own, it's rebuilt and relaunched automatically.
  - If it stops within `CRASH_WINDOW` seconds (default 10) of launching, it isn't restarted, to avoid a crash loop.
- **Build failures don't exit the script.** It waits for `r`.
- **The compile command check now works per file across all build logs**, and touches only the files that are missing.
- **Test:** a 9-step `expect` scenario passed, covering launch, injection, `r`, injection after the restart, crash then automatic restart, crash-loop guard, build error, fix then `r`, and `q`.
- `HOT_RELOAD.md` updated with a "Keys while it runs" section, a new option and new troubleshooting rows.

### 8. Xcode 26 compatibility check
- Only Xcode 27.2 is installed, so Xcode 26 itself couldn't be run.
- **Checked:**
  - **InjectionIII 5.2.1RC5 is built with Xcode 26.1.1**, according to its release notes.
  - **Simulator window:** with a simulated Xcode 26 layout (no DeviceHub), the script falls back to `Simulator.app` and passes `-CurrentDeviceUDID`.
  - **`simctl` JSON without `lastUsedAt`** (possible with older CoreSimulator): nothing breaks, but the "most recently used" ordering is lost.
  - **The rest is the same in Xcode 26:** `EMIT_FRONTEND_COMMAND_LINES`, `-interposable`, `simctl launch --console-pty`, `ShopRx.debug.dylib` and the build settings keys.
- **Fixed:**
  - Runtime labels such as `iOS-27-2-iPhone19-4` were shown as "iOS 27.2.iPhone19.4". They now show "iOS 27.2".
- **Added:**
  - An Intel Mac warning (`check_mac`, using `sysctl hw.optional.arm64`). InjectionIII's standalone mode only works on Apple Silicon, and Xcode 26 still supports Intel.
- Documented in `HOT_RELOAD.md` → Requirements → "Xcode versions".

### 9. Global `hotreload` command for any project
- **Moved** the tool from ShopRx's `tools/hotreload/` to `~/Developer/hotreload`. `install.sh` links `~/.local/bin/hotreload`.
- **Made it generic** (D14):
  - **Project:** found from the current folder or a parent, or `--project`. A `.xcworkspace` is preferred.
  - **Scheme:** `xcodebuild -list -json`, asking if there are several.
  - **App target:** the one with `WRAPPER_EXTENSION=app`.
  - **Bundle ID, app path and logs folder:** from the build settings.
  - **Source list:** the target's `SwiftFileList`.
  - **Overrides:** flags `--project`, `--scheme`, `--sim`, `--configuration`, and a per-project `.hotreload` file.
  - **Early warnings:** if the project is in a location InjectionIII ignores.
- **Helper:** SwiftUI hosting screens are skipped with a message instead of being blanked.
- **Tests** (`expect`, on temporary copies and another simulator, all deleted afterwards):

| Project | Steps | Result |
|---|---|---|
| ShopRx copy, run from `ShopRx/Scenes` (a subfolder) | found project in parent, scheme, target, bundle ID → launch → hot reload with `(old Rx bindings disposed)` → `r` → `q` | ✅ all passed |
| New `HelloApp` (UIKit tab + SwiftUI tab, no RxSwift), run from `~` with `--project` | auto-detect → launch → UIKit hot reload (no Rx reset, as expected) → switch to the SwiftUI tab via code + `r` → SwiftUI save shows the guard message and the app keeps running → `q` | ✅ all passed |
| `.hotreload` parser / no project found | quotes, spaces, comments, unknown key warning, no trailing newline; clear error outside a project | ✅ |

- **ShopRx cleanup:** `tools/hotreload/` was removed (a staged deletion; the files remain in commit `0f140b5`). Its README now says to run `hotreload`.
- **Git repo:** the tool folder became a git repo with remote `origin` = `https://github.com/ngodangtan/my-script-dev.git` (pushing needs the user's own GitHub login).

### 10. Rename to `hotreload-ios`
User request, so the name says which platform it's for.
- Command `hotreload` → `hotreload-ios` (`~/.local/bin/hotreload-ios`).
- Folder `~/Developer/hotreload` → `~/Developer/hotreload-ios`; script `hotreload.sh` → `hotreload-ios.sh`.
- `install.sh` removes an old `hotreload` link if it points to this tool.
- Settings file `.hotreload` → `.hotreload-ios` (follow-up request). An old `.hotreload` is still read when there is no `.hotreload-ios`, with a warning to rename it.
- Kept: the download cache `~/Library/Caches/InjectionIII-cli`.
- ShopRx README points to the new command and folder.

### 11. `hotreload-ios uninstall`
User request: one command to remove the tool when it's no longer needed.
- `hotreload-ios uninstall` removes the command link (and an old `hotreload` link pointing to this tool) and `~/Library/Caches/InjectionIII-cli`. `--all` also deletes the tool folder. It lists what it will remove and asks first; `--yes` skips the question, and without a terminal `--yes` is required.
- Safety: refuses while a session is running; with `--all` it warns about uncommitted or unpushed git changes; it never touches `/Applications/InjectionIII.app`, `.hotreload-ios` files, `~/.zshrc` or DerivedData.
- `install.sh --uninstall` now runs the same command.
- Tested in a copy with a fake `$HOME`: refusal while a session runs, no terminal without `--yes`, answer n (nothing removed), answer y, `--yes`, `--all` with git warnings, running it a second time ("nothing to remove"), `install.sh --uninstall --all`, and an unrelated link left in place. Not run against the real install.

### 12. First save works + one status line per save
User request (features 1 and 4 from the suggestion list). Design in DECISIONS D15.
- New `log-filter.pl`: the app's output goes through it. Your `print`/`NSLog` lines pass unchanged; InjectionIII's lines become `🔥 Injected X.swift in 0.6s · reloaded Y`, or a red `❌ … compile error` / `❌ … isn't in the last build … press r`.
- When InjectionIII is ready, the filter writes a throwaway `prime.swift` into a private, per-session watched folder, then prints `🔥 Hot reload ready`. That uses up InjectionIII's ignored first change.
- `--verbose` / `VERBOSE=1` shows the raw lines too.
- Found while testing: the "Standalone … available" line lists the prime folder, and was first being hidden as a prime line, so the prime never ran. Fixed by checking that line first.
- Tested live on a copy of ShopRx (simulator iPhone 16 Pro, not the user's session):

| Case | Result |
|---|---|
| Control, no prime: first real edit 2 s after launch | ignored (confirms the problem) |
| First save right after `Hot reload ready` | `🔥 Injected HomeViewController.swift in 0.9s · reloaded HomeViewController (Rx bindings reset)`, plus the app's own `print` line |
| Compile error | red `❌` line + compiler message; app keeps running |
| Fix and save | injected in 0.8s |
| New file | `❌ NewThing.swift isn't in the last build … Press r` (InjectionIII's long explanation hidden) |
| Automatic restart, then first save | injected in 0.6s |
| Quit | no leftover processes; prime folder removed |

## 2026-12-06: Network protection for InjectionIII (D16)

The user asked for protection in case the library sends data to the internet.

- **Audit of 5.2.1RC5:** the zip matches GitHub's published SHA-256, and the app is validly signed by InjectionIII's author (Team ID `9V5A8WE85E`). The cached copy is identical to a fresh download. It imports only low-level socket functions (no URLSession or CFNetwork); its only hosts are localhost (`:8898`, `:8899`) and multicast discovery for real devices.
- **Added:** download and per-launch SHA-256 checks (`verify_injection` in `hotreload-ios.sh`), and `NetworkGuard.c` built into the helper, so InjectionIII's code may only reach this Mac.
- **Tested** (iPhone 16 Pro Max simulator, `~/hotreload-selftest`, not the user's session):

| Case | Result |
|---|---|
| Real session with the guard on | Only `connect to 127.0.0.1:8898` (allowed); `Hot reload ready`; save → `🔥 Injected HomeViewController.swift in 1.9s` |
| Probe posing as InjectionIII: connect 192.0.2.1:443, sendto multicast, DNS lookup of example.com | all blocked, one `🛡 Blocked InjectionIII: …` line each |
| Same probe: 127.0.0.1, localhost | allowed |
| Same probe: bind to 0.0.0.0 | moved to 127.0.0.1 |
| Same calls from the app's own code | all allowed, unchanged |
| `HOTRELOAD_NETWORK_GUARD=0` | guard off, message printed |
| One byte changed in the cached `iOSInjection` | launch refused: `InjectionIII file changed since download` |
| Modified copy via `INJECTION_APP` | refused: no valid code signature |
| Untouched copy via `INJECTION_APP` | accepted |
| Download with the wrong content (fake curl) | refused before unpacking, nothing installed |

---

## 2026-12-06: Rebuild and relaunch by itself on a new or renamed file (D17)

The user picked this from the suggestion list (it was an open item).
- `log-filter.pl` hands the file InjectionIII couldn't find a compile command for to the script (`HR_NEW_FILES`), and the script rebuilds and relaunches: `▸ New or renamed file: X.swift. Rebuilding and restarting…`.
- A file the rebuild doesn't add to the app target gets `✗ X.swift isn't part of target …` and no further restarts until `r`. Files outside the project folder only get a message.
- `AUTO_RESTART=0` (environment or `.hotreload-ios`) turns it off.
- Paths with spaces in InjectionIII's message are now read whole.
- Tested: filter and restart logic with stubs (dedupe, test file, outside the project folder, failed build), then live on `~/hotreload-selftest` (iPhone 17 simulator, not the user's session):

| Case | Result |
|---|---|
| New file in `ShopRx/Common` (synchronized folder) | `▸ New or renamed file: HRNewThing.swift. Rebuilding and restarting…`, then `Hot reload ready` |
| Edit that new file | `🔥 Injected HRNewThing.swift in 1.3s · reloaded HomeViewController (Rx bindings reset)` |
| New file in `ShopRxTests` | one rebuild, then `✗ HRNotInApp.swift isn't part of target ShopRx …` |
| Save that test file again | message only, no restart |
| Quit | no leftover processes or `.new-files` file |

## 2026-12-06: Move from InjectionIII to InjectionNext (D18)

The user asked to switch the library to [InjectionNext](https://github.com/johnno1962/InjectionNext).
- Pinned InjectionNext **2.0.2RC6**: zip SHA-256 matches GitHub's digest; app signed by Team ID `9V5A8WE85E`; the bundle imports only low-level sockets.
- Same approach as before: InjectionNext's prebuilt `iOSInjection.bundle` loaded with `DYLD_INSERT_LIBRARIES`. With no InjectionNext.app running it runs standalone (InjectionLite).
- `log-filter.pl` rewritten for InjectionNext's messages (`🔥 ` prefix, `Recompiling`, `Hot reload complete`, double compile-error report, new-file message without a full path).
- Added: XCTest fallback paths for dyld, a warning when InjectionNext.app is running, cache folder `~/Library/Caches/InjectionNext-cli` (uninstall also removes the old `InjectionIII-cli`).
- Tested on `~/hotreload-selftest`, on a throwaway iPhone 17 (iOS 27.2) simulator created for the test, Xcode 27.2 (not the user's simulators):

| Case | Result |
|---|---|
| `setup` | downloaded, zip hash matched, binary hash matched, helper built |
| Launch | `🔥 Hot reload ready` (InjectionNext standalone; guard allowed only `127.0.0.1:8887`) |
| Control, no prime (raw run) | first save ignored, so the prime is still needed |
| First save right after `Hot reload ready` | `🔥 Injected HomeViewController.swift in 1.8s · reloaded LoginViewController (Rx bindings reset)` |
| Compile error | one red `❌` line + compiler message (InjectionNext printed it twice) |
| Fix and save | injected in 0.5s |
| New file `HRNextNew.swift` | `▸ New or renamed file: HRNextNew.swift. Rebuilding and restarting…`, then `Hot reload ready` |
| Edit that new file | injected in 0.3s |
| Quit | no leftover processes or prime folder |
| One byte changed in the cached `iOSInjection` | refused: `InjectionNext file changed since download` |
| Modified copy via `INJECTION_APP` | refused: no valid code signature |
| Untouched 2.0.1 via `INJECTION_APP` | accepted (signed by its author, not the audited release) |
| Download with the wrong content (fake curl) | refused before unpacking, nothing installed |

Not tested: the `InjectionNext.app is running` warning with the app actually running (the check is `pgrep -x InjectionNext`, the app's executable name); a blocked off-Mac connection from the new bundle (the guard code is unchanged and attributes InjectionNext's calls, as the allowed `8887` line shows).

## 2026-12-06: Version number 1.0.0 (D19)
- `TOOL_VERSION="1.0.0"` at the top of `hotreload-ios.sh`.
- New `version` command (also `--version`, `-V`): `hotreload-ios 1.0.0 (InjectionNext 2.0.2RC6, commit e3aeccd)`.
- `--help` starts with the version; `setup` prints `Ready: hotreload-ios 1.0.0 · <InjectionNext path>`.
- README, HOT_RELOAD.md (Commands) and CLAUDE.md updated.

| Test | Result |
|---|---|
| `hotreload-ios --version`, `version`, `-V` (through the `~/.local/bin` link) | ✅ Same line from all three |
| `INJECTION_VERSION=2.0.1 hotreload-ios -V` | ✅ Shows InjectionNext 2.0.1 |
| `hotreload-ios --help` | ✅ Version in the first line, `version` listed |
| `hotreload-ios setup` | ✅ Ready line shows 1.0.0 |
| `bash -n` | ✅ |

## 2026-12-08: `uninstall` stops running sessions (1.1.0, D20)
- Before, `hotreload-ios uninstall` refused while a session ran in another terminal ("Quit it (press q), then run uninstall again").
- Now the running sessions appear in the "This will remove" list as `session … (pid N, ttysNNN): stopped first`. After `y` or `--yes`, they are stopped before anything is deleted:
  1. `TERM` to each session's main shell, which runs its `quit` (terminates the app, removes the prime folder).
  2. After 3 s, `TERM` to everything a session that's still running started (for example `xcodebuild`), because bash runs the trap only when the foreground command ends.
  3. After 10 s in total, `KILL` for what's left, with a message that its app may still be open.
- `running_sessions` now returns only each session's main pid; its subshells (whose parent also matches) are left out.
- Answering `n` (or no terminal and no `--yes`) still changes nothing, sessions included.
- Version 1.1.0 (new behaviour, no interface removed).

Tested in a copy of the tool with a fake `$HOME` and `PATH=/usr/bin:/bin`. In the copy, `running_sessions` was narrowed to fake sessions so the two real sessions running on this Mac were never touched (they were still running afterwards). The fake sessions were run under `expect` and copy `watch_app`: `trap quit INT TERM`, a background subshell, and `read -rsn1 -t 1`.

| Test | Result |
|---|---|
| No terminal, no `--yes` | ✅ Lists the sessions, refuses, nothing stopped |
| Answer `n` | ✅ "Nothing removed", sessions still running |
| `--yes`, idle session | ✅ Its `quit` ran (marker file written) |
| `--yes`, session in a 600 s foreground "build" | ✅ Child got `TERM` after 3 s, then its `quit` ran |
| `--yes`, session that ignores `TERM` (itself and its child) | ✅ Killed after ~10 s, "Had to force-stop" message, no processes left |
| Command link and cache removed after the sessions stopped; second run | ✅ "Nothing to remove" |
| `bash -n` | ✅ |

Not tested: against a real session running an app in the Simulator (the clean path is the same `quit` that `q` and Ctrl-C use).

## 2026-12-08: Scheme list shows only app schemes (1.1.1, D21)
- Before, in a CocoaPods workspace the "Which scheme should be built?" list showed every pod's scheme (`Alamofire`, `RxSwift`, …) next to the app schemes (`MainAppSIT`, `MainAppUAT`). Only `Pods-*` was moved to the end; the rest were sorted with the app schemes.
- Now `list_app_schemes` reads the `.xcscheme` files (shared and user) of the container and of every project the workspace references, and lists only schemes whose LaunchAction runs an `.app` (or, with no runnable, builds one for running). A line says how many were hidden.
- Fallbacks: no app scheme with a file → schemes not in a `Pods/` project and not `Pods-*`; still nothing → all schemes. `--scheme`, `SCHEME` and `.hotreload-ios` still accept any scheme.
- Version 1.1.1 (fix, no interface changed).

Tested offline with a fake CocoaPods workspace (`MainApp.xcodeproj` with shared `MainAppSIT`/`MainAppUAT` and a user `MainAppTests` scheme; `Pods/Pods.xcodeproj` with user schemes for three pods and `Pods-MainApp`), a stub `xcodebuild`, and against real `xcodebuild -list -json` output (read-only) for two workspaces on this Mac.

| Test | Result |
|---|---|
| Pods workspace | ✅ `MainAppSIT`, `MainAppUAT`; 5 hidden |
| App scheme with no file (autogenerated) + pods | ✅ only `MainApp`; pods hidden |
| `.xcodeproj` alone | ✅ the two app schemes; test scheme hidden |
| Workspace with only pod schemes | ✅ falls back to all schemes |
| Invalid JSON | ✅ nothing listed → "No schemes found" |
| Interactive (`expect`, answer 2) | ✅ list of 2, `MainAppUAT` picked, tip printed |
| No terminal | ✅ first app scheme (`MainAppSIT`) used |
| Real workspace, one scheme (WorldCup2018) | ✅ unchanged |
| Real workspace, Kingfisher (2 projects, 5 schemes) | ✅ only `Kingfisher-Demo`; the framework scheme and 3 autogenerated macOS/tvOS/watchOS demo schemes hidden |
| `bash -n` | ✅ |

Not tested: a full run against a real CocoaPods project (none on this Mac).

## 2026-12-08: Build configuration comes from the scheme (1.1.2, D22)
- **Bug.** ShopRx now has the schemes `ShopRx-SIT` / `-UAT` / `-PROD` and the configurations `Debug-SIT`, `Release-SIT`, … (no `Debug`). `hotreload-ios` failed to build it: it always passed `-configuration Debug`, and `xcodebuild` then built the app as `Release-PROD` (the project default) and the Swift packages as `Debug`, in different folders.
  ```
  ▸ Project: ShopRx.xcodeproj · scheme ShopRx-SIT · target ShopRx · com.example.ShopRx
  ▸ Building ShopRx-SIT (Debug) with injection flags
  ❌ BaseViewController.swift:2:8: Unable to resolve module dependency: 'RxSwift'
  ❌ error: The file "RxSwift_RxSwift.bundle" couldn't be opened because there is no such file.
  ** BUILD FAILED ** (12 failures)
  ```
  Reproduced on the real project (new simulator). With `-c Debug-SIT` the same run built, launched and injected, which confirmed the cause.
- **Fix.** With no configuration given, the one the scheme's Run action uses is taken (`xcodebuild -showBuildSettings` without `-configuration`), shown in the `▸ Project:` line and passed to every build. A name the app's project doesn't have stops the command before building, with the list of valid names (read from `project.pbxproj`).
- `--help`, `HOT_RELOAD.md` (new "Build configuration" section, options tables, troubleshooting row), `README.md` and `CLAUDE.md` updated.
- Version 1.1.2 (fix; no command, option, variable or key changed).

Tested on a copy of the project (`~/hotreload-selftest-envs`; `~/hotreload-selftest` still held the Debug/Release copy from 5 Dec, used for the regression rows) and a new simulator (iPhone 17, iOS 27.2). Copy, its DerivedData and the simulator deleted afterwards. Rows marked "banner" were stopped once the `▸ Building` line appeared.

| Test | Result |
|---|---|
| No `-c`, `--scheme ShopRx-SIT`: full run | ✅ `scheme ShopRx-SIT (Debug-SIT)`, `com.example.ShopRx.sit`, build succeeded, `Hot reload ready`, `🔥 Injected LoginViewModel.swift in 5.5s · reloaded LoginViewController (Rx bindings reset)` |
| `-c Debug` (not in the project) | ✅ `✗ No build configuration named 'Debug' in ShopRx.xcodeproj.` + the six names, exit 1, nothing built |
| `-c Debug-UAT` with scheme `ShopRx-SIT` (banner) | ✅ `(Debug-UAT)`, `com.example.ShopRx.uat` |
| `CONFIGURATION=Debug-PROD` env, scheme `ShopRx-UAT` (banner) | ✅ `(Debug-PROD)`, `com.example.ShopRx` |
| `.hotreload-ios` with `SCHEME=ShopRx-UAT` only (banner) | ✅ `(Debug-UAT)` |
| `.hotreload-ios` with `CONFIGURATION=Release-UAT` (banner) | ✅ `(Release-UAT)`: a given configuration is still respected |
| Flag over file: `-c Debug-SIT` (banner) | ✅ `(Debug-SIT)` |
| `.hotreload-ios` with `CONFIGURATION=Staging` | ✅ refused with the list |
| No terminal, no scheme (banner) | ✅ `Several schemes; using ShopRx-PROD`, `(Debug-PROD)` |
| Plain Debug/Release project, no `-c` (banner) | ✅ `scheme ShopRx (Debug)`, as before |
| Plain project, `-c Release` (banner) / `-c Nope` | ✅ `(Release)` / refused, `Available: Debug, Release` |
| Hand-made workspace around the project: no `-c`, `-c Debug-UAT` (banner) | ✅ `ShopRxWS.xcworkspace · scheme ShopRx-SIT (Debug-SIT)` / `(Debug-UAT)` |
| Same workspace, `-c Debug` | ✅ refused, names the project (`ShopRx.xcodeproj`) and its six configurations |
| Final script on the real project (`IOS App/Test space/…`), `--scheme ShopRx-SIT`, no `-c`, new simulator | ✅ `scheme ShopRx-SIT (Debug-SIT)`, `com.example.ShopRx.sit`, build succeeded, `Hot reload ready` |
| `bash -n` | ✅ |

The refusal rows first ran with the list of names coming from `xcodebuild -list -json -project`. In the workspace case that left a second, 1.7 GB DerivedData folder (the project's packages resolved again), so the list is now read from `project.pbxproj`. Re-tested after that change: the reader alone on the real ShopRx project (six names), the Debug/Release copy (`Debug, Release`) and a missing path (empty → `see xcodebuild -list`), and `-c Nope` end to end on the Debug/Release copy.

Seen during testing, not explained:
- On the very first run in the fresh copy (Swift packages not downloaded yet, 3.5 min) the command ended with `✗ Could not read build settings for scheme ShopRx-SIT (does it exist?)`, and once more right after. A minute later the same command worked. It didn't happen again with a fresh DerivedData once the packages were in SwiftPM's cache. The same message appeared when the disk was full. `load_build_settings` hides `xcodebuild`'s stderr, so the real reason isn't shown; not changed here.

Also noticed: with no terminal and no scheme set, the first app scheme in alphabetical order is used, which is `ShopRx-PROD` here (D21 behaviour, unchanged).

## 2026-12-10: Say why the app stopped (1.2.0, D23)
- **Problem.** On a big project the app sometimes stopped right after launch with only `✗ The app stopped within 10s of launching…`. The script couldn't tell a crash from an `exit()`, a kill or a failed launch, and kept nothing to look at.
- **Change.** Whenever the app stops on its own, a `Why:` block is printed (reason, hint, fatal message, crashed frame, crash report path) and a full report is saved to `~/Library/Caches/InjectionNext-cli/reports/` (versions, Simulator log lines, crashed thread, last 200 unfiltered console lines, app errors/faults; newest 20 kept). A failed `xcodebuild -showBuildSettings` now shows `xcodebuild`'s error. A run without a terminal that exits after a start-up stop now removes its temporary files.
- `HOT_RELOAD.md` (new "Why the app stopped" part in section 3, how-it-works row, troubleshooting rows, uninstall row), `README.md`, `CLAUDE.md` updated.
- Version 1.2.0 (new feature; no command, option, variable or key changed).

Tested on `~/hotreload-selftest` (ShopRx Debug/Release copy, already there from 5 Dec) and a new simulator `hr-selftest-diag` (iPhone 17 Pro, iOS 27.2). The test cases were made with a temporary switch in the copy's `AppDelegate` (`HR_TEST_EXIT` → `exit(n)`, `HR_TEST_FATAL` → `fatalError`, passed with `SIMCTL_CHILD_…`), removed afterwards; `expect` for keys, `pkill` filtered by the simulator's UDID.

| Test | Result |
|---|---|
| `fatalError` at launch | ✅ `crashed (SIGTRAP)`, Swift runtime error hint, `Message: …AppDelegate.swift:19: Fatal error…`, `Crashed in: … didFinishLaunchingWithOptions … (AppDelegate.swift:19)`, crash report found after the wait |
| `exit(3)` / `exit(0)` at launch | ✅ `quit by itself (exit code 3)` / `(exit code 0)`, exit()/injection-detection hint, no wait |
| `pkill -KILL` the app within 10 s | ✅ `killed (SIGKILL)`, no wait |
| `pkill -SEGV` after 15 s | ✅ `crashed (SIGSEGV)` + crash report, then `Restarting…`, rebuilt, `Hot reload ready` |
| `pkill -TERM` simctl | ✅ `stopped by a signal from another process (SIGTERM)`, no wait (first version called it a crash and waited: fixed) |
| `pkill -KILL` simctl | ✅ `still running (pid …)`, status 137 (first version said "couldn't launch": the pid line is buffered by simctl and lost; pid now from `launchctl`/the Simulator log) |
| `simctl launch` failing (wrapper `xcrun` printing the real FBSOpenApplication error, status 4) | ✅ `couldn't launch the app (exit status 4)`, `simctl said:` with the 4 lines, `r` hint |
| `r` after an early stop | ✅ rebuilt and relaunched |
| No terminal, start-up crash / `exit(0)` | ✅ same summary, exit 1, `prime/<pid>*` removed |
| Report file | ✅ all sections filled; app errors/faults query checked separately (`processID`/`process` returns the app's lines) |
| Pruning | ✅ 20 reports left after ~22 runs |
| `xcodebuild_errors` alone (sample stderr / no file) | ✅ indented `xcodebuild said:` block / nothing |
| `bash -n` | ✅ |

Not tested: the watchdog and memory (jetsam) wordings (matched on `watchdog`/`8badf00d`/`jetsam`, not seen live); a crash inside `iOSInjection`; the real big project the problem was seen on (not on this Mac); older simulator runtimes' log wording.

## 2026-12-11: Launch like ⌘R, so a stale framework copy doesn't crash the app (1.2.1, D24)
- **Problem.** On a project with many third-party frameworks the app crashed right after launch under hotreload-ios with `dyld: Symbol not found` (referenced from framework A, expected in framework B inside the `.app`), while ⌘R on the same simulator ran fine, even after a clean build.
- **Cause.** The copy of B inside the `.app` is older than the B that A was built against. Xcode launches ⌘R with `DYLD_FRAMEWORK_PATH` / `DYLD_LIBRARY_PATH` set to the build products folder, so it loads the fresh B and never sees the old copy. `simctl launch` and a launch from the home screen load the app's copy. Not the injection flags (H2) or hotreload-ios's launch variables (H3): see D24.
- **Change.** `start_app` passes `SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="<products>:<products>/PackageFrameworks"` and `SIMCTL_CHILD_DYLD_LIBRARY_PATH="<products>"`, like Xcode.
- `DECISIONS.md` (D24), `HOT_RELOAD.md` (how-it-works launch row, troubleshooting row), `CLAUDE.md` updated.
- Version 1.2.1 (fix).

Diagnosed on the project the user named first (ShopRx with CocoaPods and SPM): all three schemes built, launched and were ready, so it didn't reproduce there. Then a copy (`~/hotreload-selftest-symbol`) was changed until it crashed the same way: framework targets A and B (B v2 adds a function that A calls) plus a pod vendoring a prebuilt B v1. Scenario 1: the pods' embed script is skipped (its input list doesn't include the B it really copies from the build products), so the app keeps an older B. Scenario 2: an extra script phase copies B v1 into the app after the embed step (survives a clean build). Regression on a fresh copy of the same project (`~/hotreload-selftest-regress`; `~/hotreload-selftest` still holds the 5 Dec copy). New simulators `hotreload-diag`, `hotreload-regress`, `hotreload-regress3` (iPhone 17 Pro, iOS 27.2). Copies, their DerivedData and the simulators deleted afterwards. "main" = 1.2.0 from a scratch copy of `main`.

| Test | Result |
|---|---|
| Original project, schemes SIT / UAT / PROD, 1.2.0 | ✅ No crash, `Hot reload ready` (not reproduced) |
| `-interposable` on every target: own `OTHER_LDFLAGS` kept? | ✅ Yes (`$(inherited)` keeps a pod's `-l"swiftCoreGraphics"`; `-showBuildSettings`) |
| Framework exports with and without `-interposable` (4 pods) | ✅ Identical `nm -gU` lists: H2 ruled out |
| Embedded pods vs build products (original project) | ✅ Same UUIDs and exports. SPM static binary frameworks differ by design (static archive vs stub dylib) |
| Scenario 1, 1.2.0 | ❌ `Symbol not found`, A → B, same as the reported crash |
| Scenario 1, plain `simctl launch` without any hotreload-ios variable | ❌ Same crash: H3 ruled out; a launch from the home screen crashes too |
| Scenario 1, plain launch + only `DYLD_FRAMEWORK_PATH` = build products | ✅ Runs (why ⌘R works) |
| Scenario 1, 1.2.1 | ✅ `Hot reload ready`; `final class` method edit → `Injected HomeViewModel.swift` |
| Scenario 2 after deleting DerivedData, 1.2.0 | ❌ `Symbol not found` |
| Scenario 2, 1.2.1 | ✅ `Hot reload ready`; edit → `Injected HomeViewModel.swift` |
| Regression, 1.2.1: `struct` method (`RatingSummary.share`) and `final class` method edits | ✅ `Injected Review.swift`, `Injected HomeViewModel.swift` |
| Regression, 1.2.1: `r` restart | ✅ Rebuilt, `Hot reload ready` |
| `launch` command, 1.2.1: regression copy and scenario 2 | ✅ Installed, `Hot reload ready` (both) |
| SPM static binary frameworks (Firebase) found in the build products folder | ✅ Skipped by dyld, app's copy used, no error |
| `bash -n`, `perl -c log-filter.pl` | ✅ |

Seen once, not caused by this change: on the first run in a brand-new simulator, saves didn't inject (`⚠️ Logs dir not initialised` with 1.2.1; nothing printed with 1.2.0 in a repeat on another new simulator). A second run, or **`r`**, injected with both versions. Already in `HOT_RELOAD.md` troubleshooting.

Not tested: the real project the crash was seen on (confidential, not on this Mac); confirming Xcode's exact ⌘R values by reading a running app's environment (the variable names were taken from Xcode's `IDEFoundation`, the values from the repro: ⌘R's behaviour matches `DYLD_FRAMEWORK_PATH` = build products).

## 2026-12-11: Launch path also covers CocoaPods pods (1.2.2, D24)
- **Problem.** 1.2.1 still crashed on the reported app (checked on the other machine with `hotreload-ios --version` = 1.2.1): same `Symbol not found`, A → B inside the `.app`.
- **Cause.** 1.2.1 put only the build products folder and `PackageFrameworks` on `DYLD_FRAMEWORK_PATH`. CocoaPods builds each pod into its own subfolder (`<products>/<Pod>/<Pod>.framework`), so dyld never found the fresh B and used the old copy in the app. ⌘R doesn't have this problem (Xcode passes a list of build folders, `__XCODE_BUILT_PRODUCTS_DIR_PATHS`).
- **Change.** New `built_products_dirs`: `<products>`, each direct subfolder that contains a `.framework`, `<products>/PackageFrameworks`. Used for both `DYLD_FRAMEWORK_PATH` and `DYLD_LIBRARY_PATH`.
- `DECISIONS.md` (D24 updated), `HOT_RELOAD.md`, `CLAUDE.md` updated.
- Version 1.2.2 (fix).

Reproduced in the ShopRx project itself (`IOS App/Test space/Testinjectioniii`, changed on request, project files backed up first): pods `FrameworkA` (calls a function only B v2 has) and `FrameworkB` (v2, from source), plus a script phase copying a prebuilt B v1 into the app after the pods' embed step. New simulator `hotreload-repro`. Regression on a fresh copy of the original project (`~/hotreload-selftest-regress`) and a new simulator `hotreload-regress` (iPhone 17 Pro, iOS 27.2); that copy, its DerivedData and its simulator deleted afterwards. The ShopRx changes and `hotreload-repro` were kept for a ⌘R check, then restored/deleted.

| Test | Result |
|---|---|
| Pod scenario, 1.2.1 | ❌ `Symbol not found`, `Referenced from: …/FrameworkA.framework`, `Expected in: …/ShopRx.app/Frameworks/FrameworkB.framework` |
| Pod scenario, plain launch + `DYLD_FRAMEWORK_PATH` = products + each pod folder + `PackageFrameworks` | ✅ Runs |
| Pod scenario, 1.2.2 | ✅ `Hot reload ready`; `final class` edit → `Injected HomeViewModel.swift`; B in the app still stale |
| Framework-target scenario (B at the top of the build products), 1.2.0 / 1.2.2 | ❌ / ✅ (1.2.2 still includes `<products>`) |
| `built_products_dirs` on ShopRx's build products / a missing folder, under `set -euo pipefail` | ✅ `<products>`, 6 pod folders, `PackageFrameworks` / `<x>:<x>/PackageFrameworks` |
| Regression, 1.2.2: `struct` (`RatingSummary.share`) and `final class` edits | ✅ `Injected Review.swift`, `Injected HomeViewModel.swift` (second run; the first run on the new simulator lost the first save, the known first-run issue) |
| Regression, 1.2.2: `r` restart, `launch` command | ✅ `Hot reload ready` |
| `bash -n` | ✅ |

Not tested: a real ⌘R with the app's environment read (Xcode didn't answer AppleScript; the watcher was ready but the run wasn't done), so Xcode's exact folder list is inferred. The real app on the other machine, with 1.2.2.

## 2026-12-12: Link with `-no_deduplicate` (1.2.3, D24)
- **Problem.** 1.2.2 didn't fix the reported crash either. Claude on the affected machine found the cause: a binary binds a protocol witness by name at launch, but in the defining binary the witness is a local alias of the property getter (the getter is used only by that protocol), so it isn't exported.
- **Cause.** The linker deduplicates identical functions in optimized targets (Xcode turns deduplication off only when `GCC_OPTIMIZATION_LEVEL` is 0), turning the witness into an alias. `-interposable`, which hotreload-ios passes to every target and ⌘R doesn't, makes references bind by name.
- **Change.** `OTHER_LDFLAGS=$(inherited) -Xlinker -interposable -Xlinker -no_deduplicate`. The 1.2.1/1.2.2 launch paths (`DYLD_FRAMEWORK_PATH`/`DYLD_LIBRARY_PATH`, `built_products_dirs`) are removed.
- `DECISIONS.md` (D24 rewritten), `HOT_RELOAD.md` (build row, troubleshooting row), `CLAUDE.md` updated.
- Version 1.2.3 (fix).

Tested on a fresh copy of the original ShopRx (`~/hotreload-selftest-regress`, project files from the backup taken before the repro changes) and a new simulator `hotreload-regress` (iPhone 17 Pro, iOS 27.2); copy, its DerivedData and the simulator deleted afterwards.

| Test | Result |
|---|---|
| `swiftc -O` dylib, getter + witnesses of a self-independent property | Same address (merged) without `-no_deduplicate`; separate addresses with it. `-disable-llvm-merge-functions-pass`: still merged |
| Xcode's rule for `-no_deduplicate` | `Ld.xcspec`: `LD_DONT_RUN_DEDUPLICATION`, default YES, only when `GCC_OPTIMIZATION_LEVEL` is 0 |
| Bind by name to the witness alias | Not reproduced (6 compiler/link combinations, with and without `-interposable`) |
| Link commands of the regression build | ✅ Every framework and `ShopRx.debug.dylib`: `-interposable` once, `-no_deduplicate` twice (Xcode's + ours); build succeeds |
| Regression, 1.2.3: `struct` (`RatingSummary.share`) and `final class` edits | ✅ `Injected Review.swift`, `Injected HomeViewModel.swift` (second run; first run on the new simulator injected nothing, the known first-run issue) |
| Regression, 1.2.3: `r` restart, `launch` command | ✅ `Hot reload ready` |
| `bash -n` | ✅ |

Not tested: the affected app with 1.2.3 (on the other machine). If it still crashes, next step is `-interposable` on the app target only (D24).

## 2026-12-12: Launch paths back, next to `-no_deduplicate` (1.2.4, D24)
- **Problem.** With 1.2.3 the `Symbol not found` was gone on the affected app, and it then stopped with `domain:dyld(6) code:1 (launch failed)`, `Library not loaded: @rpath/<ABC>.framework/<ABC>`.
- **Cause.** The app links a framework that isn't inside the `.app`. ⌘R runs it because Xcode puts the build folders on `DYLD_FRAMEWORK_PATH`; 1.2.3 had removed hotreload-ios's equivalent (1.2.2's `built_products_dirs`).
- **Change.** The 1.2.2 launch paths are back (`DYLD_FRAMEWORK_PATH`/`DYLD_LIBRARY_PATH` = `built_products_dirs`), and `-no_deduplicate` stays.
- `DECISIONS.md` (D24 covers both), `HOT_RELOAD.md` (launch row, new troubleshooting row), `CLAUDE.md` updated.
- Version 1.2.4 (fix).

Tested on a copy of ShopRx (`~/hotreload-selftest-regress`) and a new simulator `hotreload-regress` (iPhone 17 Pro, iOS 27.2); copy, its DerivedData and the simulator deleted afterwards.

| Test | Result |
|---|---|
| Copy with SnapKit removed from the pods' embed script (linked, not embedded), 1.2.3 | ❌ `domain:dyld(6) code:1 (launch failed)`, `Library not loaded: @rpath/SnapKit.framework/SnapKit` (same as reported) |
| Same, 1.2.4 | ✅ `Hot reload ready`; `final class` edit → `Injected HomeViewModel.swift`; SnapKit still not inside the `.app` |
| Regression (embed script restored), 1.2.4: `struct` and `final class` edits | ✅ `Injected Review.swift`, `Injected HomeViewModel.swift` |
| Regression, 1.2.4: `r` restart, `launch` command | ✅ `Hot reload ready` |
| `bash -n` | ✅ |

Not tested: the affected app with 1.2.4.

## 2026-12-12: Framework files get compile commands; rebuild once when InjectionNext finds none (1.2.5, D25)
- **Problem.** On the affected app (now launching with 1.2.4), saving a file that belongs to one of its frameworks printed `⚠️ Could not locate command for …` and didn't inject; `r` showed the change.
- **Cause.** InjectionNext searches every build log for the file's compile command, whatever its target. Commands are only logged for files a hotreload-ios build compiled, and the start-up check made sure of that only for the app target. Also found: on a Whole Module target the check counted no file as logged (it only looked for `-primary-file`), so it recompiled every file at each launch and listed them all as an error.
- **Change.** The start-up check covers the app target and every framework embedded in the app (project folder, not `Pods/`), and counts files in whole-module commands. `Could not locate command` triggers the new-file rebuild and relaunch, once per file until `r`. `in_app_target` → `in_build` (any target), with a `pipefail` fix. Shorter "Still no compile command" message.
- `DECISIONS.md` (D25), `HOT_RELOAD.md` (message table, new-files paragraph, build row, troubleshooting rows), `CLAUDE.md` updated.
- Version 1.2.5 (fix; message wording changed, no option or variable).

Tested on a copy of ShopRx (`~/hotreload-selftest-regress`) with framework targets A and B embedded in the app (sources in the project folder), and a new simulator `hotreload-regress` (iPhone 17 Pro, iOS 27.2); copy, its DerivedData and the simulator deleted afterwards. "⌘R-style" = `xcodebuild` without hotreload-ios's settings. log-filter.pl tested offline with the lines from the report.

| Test | Result |
|---|---|
| App target Whole Module + `-O`, 1.2.4 start-up | ❌ `Recompiling 81 file(s)` and all 81 listed as `Still no compile command`, on every launch; edits still injected |
| Same, 1.2.5 start-up | ✅ Whole-module command counted; only the 2 framework files recompiled after a ⌘R-style build |
| Framework file edit after a ⌘R-style build, 1.2.4 / 1.2.5 | ✅ / ✅ (`Injected FrameworkA.swift` 6.4s / 0.2s); the reported failure didn't reproduce here (D25) |
| Filter: `Logs dir not initialised` + `Could not locate command for <path with space>` twice | ✅ path written to `HR_NEW_FILES` once; without it, `❌ … Press r` |
| Script: file handed over (1st time) / same file again / after `r` | ✅ `No compile command yet … Rebuilding and restarting…` / `still has no compile command … Press r` (no rebuild) / rebuilds again |
| `in_build` before the `pipefail` fix | ❌ framework file reported "isn't compiled by scheme" (found by the test above); after: ✅ framework and app file in, unknown file out |
| `own_swift_files` | ✅ 81 app + 2 framework files, none from `Pods/` |
| New file, incremental app target | ✅ one rebuild, then `Injected HRNewThing.swift` |
| New file, Whole Module app target | Rebuild once, then `still has no compile command … Press r` (InjectionNext can't inject a new file there; without the guard every save would rebuild again — not run with 1.2.4) |
| Regression: `struct` and `final class` edits, `r` | ✅ |
| `bash -n`, `perl -c` | ✅ |

Not tested: the affected app with 1.2.5.

## 2026-12-12: Build every target single-file so framework files hot reload (1.2.6, D26)
- **Report:** on the affected app with 1.2.5, saving a framework file rebuilt and relaunched instead of injecting (`Could not locate command … not compatible with "Whole Module" Compilation Mode`).
- **Cause:** InjectionNext only uses a ` -primary-file <file> ` command from the logs (read in its source). A Whole Module target has no such command, and with many files its sources are in a `-filelist`, so a rebuild doesn't help. Its only fallback compiles the file with the app module's command.
- **Change:** `xcodebuild_run` passes `SWIFT_COMPILATION_MODE=singlefile SWIFT_WHOLE_MODULE_OPTIMIZATION=NO`. The start-up check (`check_compile_commands`) only counts `-primary-file` commands. A module still whole-module (`-Owholemodule`, `-wmo`) is named once per build (`warn_wmo_files`) and its files get a message on save, not a rebuild.
- Version 1.2.6 (fix; no command, option, variable or key changed).

| Test (ShopRx copy, two framework targets embedded, `FrameworkA` with 151 files, Compilation Mode Whole Module, `-O`) | 1.2.5 | 1.2.6 |
|---|---|---|
| Start-up | ❌ `Recompiling 150 file(s)` and `Still no compile command for 150 file(s)` on every launch | ✅ nothing to recompile |
| Save `Gen5.swift` (DerivedData with earlier builds) | ❌ `Could not locate command`, rebuild, same message, `still has no compile command` | ✅ `Injected Gen5.swift in 0.2s`, no rebuild |
| Save `Gen5.swift` (fresh DerivedData) | ⚠️ `Injected`, but compiled with the app module's command (InjectionNext's fallback) | ✅ injected with `FrameworkA`'s own `-primary-file` command (checked in the log) |
| Second run (no-change build), save again | | ✅ injected in 0.2s |
| `FrameworkA` on `SWIFT_OPTIMIZATION_LEVEL = -Owholemodule` | | ✅ `✗ FrameworkA still compile whole-module …` once, no recompiling |
| Regression on a fresh copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | | ✅ |
| `bash -n`, `perl -c` | | ✅ |

- The first run of 1.2.5 on a brand-new simulator also failed for a 1-file Whole Module framework; that was the known first-run issue (a second run injected), not this cause.
- Test copy, its DerivedData and the simulator deleted afterwards.

## 2026-12-12: Start-up check covers every target the build compiles (1.2.7, D27)
- **Report:** on the affected app with 1.2.6, changing a file of a framework that isn't a target of the scheme still rebuilt and relaunched instead of injecting.
- **Reproduced** on a ShopRx copy: a second Xcode project in the workspace with framework `ModA` (Debug/Release only, so it builds as Release; linked and embedded as an implicit dependency) and a local Swift package `PkgA` in the project folder. The start-up check didn't see either (wrong configuration folder; package not embedded), so after a ⌘R build their files had no compile command.
- **Change:** `built_targets` reads the `Target 'X'` names from the newest build log; `all_file_lists`, `own_swift_files` and `in_build` use those targets' `.SwiftFileList` files in any configuration folder.
- Version 1.2.7 (fix; no command, option, variable or key changed).

| Test (ShopRx copy, clean state: build logs and InjectionNext's command cache deleted, then a ⌘R-style build) | 1.2.6 | 1.2.7 |
|---|---|---|
| Start-up | `Recompiling 81 file(s)` (app only) | `Recompiling 84 file(s)` (app + `ModA` + `PkgA`) |
| Save `PkgA.swift` (local package), first time | ❌ `Could not locate command`, rebuild and relaunch | ✅ `Injected PkgA.swift in 0.2s` |
| Save `ModA.swift` (other project), first and second time | ✅ injected | ✅ injected (1.4s, 0.3s) |
| Save `ModA.swift` with no command for it in any log (separate runs, not the clean state above: the first build's log was lost) | ❌ rebuild, then `ModA.swift isn't compiled by scheme` (wrong) | ✅ recompiled at start-up; `ModA.swift` and `ModAHelper.swift` injected on the first save |
| File lists picked (offline check against the copy's DerivedData) | | ✅ `ModA` (Release folder), `PkgA` (`-t.build`), app; no test target |
| Regression on a fresh copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | | ✅ |
| `bash -n`, `perl -c` | | ✅ |

- Test copy, its DerivedData, the simulator and the test's InjectionNext cache file deleted afterwards.

## 2026-12-12: Build the scheme of a framework the app's scheme doesn't build (1.2.8, D28)
- **Report:** on the affected app with 1.2.7, changing a file of a framework in "another target scheme" of the workspace still rebuilt the app instead of injecting.
- **Reproduced in the ShopRx project** (edited directly, with the user's permission; backup taken first): framework target `ShopKit` with its own shared scheme, linked and embedded by the app; app scheme `ShopRx-SIT` with Find Implicit Dependencies off; `ShopKit` built by its own scheme, app built ⌘R-style; build logs and InjectionNext's cache (`/tmp/InjectionNext_ShopRx_iOS_Simulator_builds.plist`) deleted first.
- **Change:** see D28 (`other_scheme_lists`, `scheme_for_target`, `build_other_schemes`, `wait_for_command`, `resave`; `built_targets` reads the app's own build log).
- Version 1.2.8 (fix; no command, option, variable or key changed).

| Test | 1.2.7 | 1.2.8 |
|---|---|---|
| `ShopKit` built by the app scheme (implicit dependency on): save both files twice | ✅ injected | |
| `ShopKit` only built by its own scheme, clean state: start-up | nothing for `ShopKit` | ✅ `▸ Building scheme ShopKit (Debug-SIT) so InjectionNext can find the compile commands of ShopKit` |
| Same, save `ShopKitFormatter.swift` / `ShopKitTheme.swift`, twice each | ❌ `Valid object path not found`, app rebuilt and relaunched, then `isn't compiled by scheme ShopRx-SIT` | ✅ all 4 injected (first save 1.6s) |
| Save path: logs deleted after start-up, then save `ShopKitTheme.swift` | | ✅ `Could not locate` → scheme `ShopKit` built → injected (1.1s), no app restart |
| Helpers offline: `other_scheme_lists` (only `ShopKit`, no pods), `scheme_for_target`, owner lookup | | ✅ |
| Regression on a copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | | ✅ |
| `bash -n`, `perl -c` | | ✅ |

- Bugs found while testing and fixed before the commit: the retry used `touch` (InjectionNext ignores metadata-only changes); two loops reused the caller's `f` variable, which emptied the saved file's path.

## 2026-12-12: Static frameworks and compilation caching in another scheme (1.2.9, D29)
- **Report:** on the affected app with 1.2.8, saving a file of a framework in another scheme of the workspace still rebuilt the app instead of injecting.
- **Reproduced in the ShopRx project** (same setup as 1.2.8: `ShopKit` with its own scheme, app scheme with Find Implicit Dependencies off; `Pods-ShopRx`, `ShopKit` and the app built ⌘R-style from an empty build folder; InjectionNext's cache deleted), changing one build setting of `ShopKit` at a time.
- **Change:** see D29 (`other_scheme_lists` also takes frameworks the app imports, via `swift_imports`; `COMPILATION_CACHE_ENABLE_CACHING=NO` on every build).
- Version 1.2.9 (fix; no command, option, variable or key changed).

| `ShopKit` variant, save `ShopKitTheme.swift` twice | 1.2.8 | 1.2.9 |
|---|---|---|
| Static framework (`MACH_O_TYPE = staticlib`, not embedded) | ❌ app rebuilt and relaunched, then `isn't compiled by scheme ShopRx-SIT` | ✅ `▸ Building scheme ShopKit` at start-up; injected 1.3s, 0.3s |
| Compilation caching on (`COMPILATION_CACHE_ENABLE_CACHING = YES`) | ❌ scheme built at start-up and on the save, still `Could not locate command` | ✅ injected 0.8s, 0.3s |
| Embedded dynamic framework (the 1.2.8 case) | ✅ | ✅ injected 0.4s, 0.3s |
| Regression on a copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | | ✅ (`Review.swift` 0.5s, `HomeViewModel.swift` 1.7s, `r`, `launch`) |
| `bash -n`, `perl -c` | | ✅ |

## 2026-12-13: Say why a save has no compile command (1.2.10, D30)
- **Request:** more logging when a save quits and rebuilds the app, so a report from the affected app shows the cause.
- **Change:** see D30 (`explain_no_command` after every fallback: a `File / Target / App's build / Used by app / Own scheme / Build logs / Next` block and a `reports/*-nocommand-*.txt` file; `wait_for_command` says when it gives up).
- Version 1.2.10 (fix; no command, option, variable or key changed).

| Test (ShopRx project, `ShopKit` static, app scheme with Find Implicit Dependencies off) | Result |
|---|---|
| `ShopKit.xcscheme` removed, save `ShopKitTheme.swift` | ✅ `✗ ShopKit is used by the app, but … no scheme … does`, then the block: `Target: ShopKit`, `App's build: doesn't compile ShopKit`, `Used by app: imported by a file the app's build compiles`, `Own scheme: none found`, `Next: nothing`; report saved |
| Build logs deleted after start-up, save `HomeViewModel.swift` (app file) | ✅ `▸ No compile command yet … Rebuilding and restarting…`, then the block (`Next: rebuild scheme ShopRx-SIT and restart the app`); after the restart the next save injected |
| Block offline for an app file and a framework file | ✅ app file: `it's the app's own module`, `ShopRx-SIT builds it` (first run showed `Used by app: no` and another app scheme; fixed) |
| Regression on a copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | ✅ (`Review.swift` 0.7s, `HomeViewModel.swift` 2.1s) |
| `bash -n`, `perl -c` | ✅ |

## 2026-12-13: Name the root cause, not the facts (1.2.11, D30)
- **Request:** the 1.2.10 block listed facts (target, scheme, log counts); it should say why.
- **Change:** the terminal shows `Cause:` / `Fix:` / `Now:`; the facts moved to the report's `== Facts ==` section (D30, "Revised in 1.2.11"). `explain_no_command` also reads InjectionNext's `Setting derivedLog:` lines, to tell when it reads another DerivedData folder.
- Version 1.2.11 (fix; no command, option, variable or key changed).

| Test | Result |
|---|---|
| Offline, real ShopRx DerivedData with faked build logs, one case each: no target; usable command now; InjectionNext reads another DerivedData; compilation caching; whole-module; no scheme builds the framework; scheme builds it but left no command; app doesn't use the target; no build logs; app file with no command | ✅ each gives its own `Cause:` and `Fix:` |
| Live, ShopRx (`ShopKit` static, its scheme removed, logs deleted after start-up): save `ShopKitTheme.swift` | ✅ `Cause: The app uses target ShopKit (imported by a file the app's build compiles), but scheme ShopRx-SIT doesn't build it and no scheme in the project folder does…` |
| Same, save `HomeViewModel.swift` | ✅ `Cause: There are no build logs in …`, `Now: rebuild scheme ShopRx-SIT and restart the app`; the next save injected |
| `bash -n`, `perl -c` | ✅ |

## 2026-12-13: Keep compile commands when xcodebuild prunes logs; hot reload instead of restarting (1.2.12, D31)
- **Report:** on the affected app with 1.2.11, a save rebuilt and relaunched the app with `Cause: Scheme X compiles target Y, but no build log has a command for Z.swift…`; the user wants it hot reloaded.
- **Found:** xcodebuild keeps only the newest 6 build logs of a project (measured: 3, 4, 5, 6, 6 logs after successive builds; `LogStoreManifest.plist` lists them), so the log with a file's command is deleted after 6 more builds. Seen at ShopRx's start-up too: `Recompiling 1 file(s)`, then `Still no compile command for 80 file(s)`.
- **Change:** see D31 (`archive_commands` after every build into `Logs/Build/hotreload-ios-commands.xcactivitylog`; a file of a target the app's build compiles with no command is built without restarting and resaved; `has_command`; the cause text names log pruning).
- Version 1.2.12 (fix; no command, option, variable or key changed).

| Test (ShopRx project, `ShopKit` in the app's build) | 1.2.11 | 1.2.12 |
|---|---|---|
| A file Xcode didn't write in `Logs/Build`, after 7 builds | | ✅ still there (xcodebuild prunes only its own logs) |
| Archive from ShopRx's logs | | ✅ 83 files in 13 lines, 0.1 s |
| Start hotreload-ios, then 7 more builds (logs pruned), save `HomeViewModel.swift` | ❌ `Rebuilding and restarting…` (the user's symptom) | ✅ injected 1.8s, no build |
| Same, then save `ShopKitTheme.swift` | ✅ (its command came back with the restart's rebuild) | ✅ injected 0.3s |
| All build logs deleted while running, save `HomeViewModel.swift`, then `ShopKitTheme.swift` | | ✅ `Building ShopRx-SIT without restarting…`, then injected (2.8s, 0.3s); no restart |
| Regression on a copy of the original ShopRx: `struct` and `final class` edits, `r`, `launch` | | ✅ (`Review.swift` 0.6s, `HomeViewModel.swift` 1.7s) |
| `bash -n`, `perl -c` | | ✅ |

## 2026-12-13: `version` checks GitHub for a newer version (1.3.0, D32)

- **Request:** a command to check the current version, after several rounds where the other Mac ran an older version than expected.
- **Change:** `hotreload-ios version` prints the version line, the installed command and its symlink target, the running copy, the branch (tracked branch, uncommitted changes), and how the clone compares with `origin` after a time-limited fetch. `-V` / `--version` print only the version line, as before.
- **Tests** (`bash -n` passes; a throwaway clone of the GitHub repository with the new script copied in, deleted afterwards):

| State of the clone | `Updates:` line |
|---|---|
| Same commit as `origin/<branch>` | ✅ `✓ up to date with origin/fix-launch-symbol-not-found (1.2.12)` |
| 2 commits behind | ✅ `⬆️ origin/… has 1.2.12 (2 newer commit(s)). Update with: git -C <clone> pull` |
| 1 commit ahead | ✅ `1 commit(s) here aren't on origin/… yet (1.2.12 there)` |
| Diverged (1 here, 2 there) | ✅ `⚠️ this clone and origin/… have both changed …` |
| Branch only in the clone | ✅ `branch local-only isn't on origin (not pushed)` |
| `origin` unreachable, branch fetched earlier | ✅ `Network: ⚠️ couldn't reach origin …; comparing with the copy … fetched earlier`, then the comparison |
| `origin` unreachable, branch never fetched | ✅ `⚠️ couldn't reach origin (no network or no access)` |
| On `main` | ✅ `✓ up to date with origin/main (1.2.0)`, no extra `main:` line |
| A copy that isn't a git clone | ✅ `can't check: … isn't a git clone` |
| This repo (other branch) | ✅ extra line `main: origin/main has 1.2.0` |
| `--version`, `-V` | ✅ one line, no network |

## 2026-12-13: Recreate a screen's view properties before rebuilding it (1.3.1, D33)

- **Report:** in the ShopRx project, changing `private let loginButton = PrimaryButton(title: "Sign In")` to `"Sign In Test"` in the login screen (a UIKit `BaseViewController` subclass in a framework) broke the screen after the injection: stretched logo, fields and buttons overlapping at the top, no title, and still "Sign In".
- **Cause:** AutoReload ran `viewDidLoad()` again on the same stored views; the scroll view still held the previous content stack and constraints, so two layouts fought, and a stored property's initial value never runs again (D33).
- **Fix:** AutoReload gives each view property with an initial value a new instance (its Swift property initializer from the newest loaded image, matched by demangled name) before `viewDidLoad()`.
- **Tests** on a copy of the ShopRx project (`~/hotreload-selftest-ui`, new simulator, both deleted afterwards), screenshots after each save:

| Test | 1.3.0 helper | 1.3.1 helper |
|---|---|---|
| Login screen: `"Sign In"` → `"Sign In Test"` | ❌ the broken screen from the report, still "Sign In" | ✅ layout intact, button says "Sign In Test" (8 view properties recreated) |
| Same screen, second edit → `"Sign In Again"` | ❌ broken | ✅ layout intact, "Sign In Again" |
| First try of the fix (mangled prefix built from the class name) | | ❌ 0 properties recreated: mangled names shorten repeated words; fixed by matching demangled names |
| Home screen (signed in): `BadgeButton(symbol: "cart")` → `"bag"` | | ✅ icon changes, layout intact (2 view properties recreated; the `lazy` collection view kept) |
| Home screen: struct method (`Review.swift`), then final-class extension (`HomeViewModel.swift`) | | ✅ both injected, layout intact |
| `r` restart | | ✅ |
| `bash -n`, `perl -c`, helper builds with `-Werror -Wall` | | ✅ |

## 2026-12-13: Watch development pods and packages outside the project folder (1.4.0, D34)

- **Report:** in the ShopRx workspace (`Testinjectioniii/` with development pods `../LoginKit` and `../ShopKit`), changing a text in `LoginKit/Sources/Login/LoginViewController.swift` didn't hot reload. Nothing was printed.
- **Cause:** `INJECTION_DIRECTORIES` was only the project folder, DerivedData and the prime folder, so InjectionNext never saw saves in `../LoginKit`. The build logs already had `-primary-file` commands for the pod's files.
- **Fix:** `find_source_dirs` finds the folders outside the project of the modules the build compiles (nearest folder with a `.podspec` / `Package.swift` / `.xcodeproj`) and adds them to `INJECTION_DIRECTORIES`; `▸ Also watching (outside the project folder): …` names them at launch. `own_paths` replaces the "project folder, not `Pods/`" filter everywhere, so these files also get the start-up compile-command check and the new-file restart. `log-filter.pl` searches them too (`HR_SOURCE_DIRS`). A new file in a development pod gets "run pod install".
- **Tests:**

| Test | Result |
|---|---|
| `find_source_dirs` on the real ShopRx DerivedData (read-only) | ✅ `LoginKit`, `ShopKit` only (Firebase / Google Maps checkouts in DerivedData skipped); 86 editable files, 35 of them in the pods; 0.6 s |
| `is_own_path`: new file in `LoginKit`; file under `Pods/` | ✅ yes; no |
| `add_to_target_hint`: file in `LoginKit`; file in the app | ✅ "run pod install"; "add it to a target in Xcode" |
| Live, copy of the workspace (`~/hotreload-selftest-devpods`, new iPhone 17 Pro iOS 27.2 simulator, both deleted afterwards), `expect`: | |
| · launch | ✅ `Also watching … LoginKit, … ShopKit`; InjectionNext's `Watching for source changes under` lists both |
| · `LoginViewController.swift`: `"Welcome back"` → `"Welcome back HR"` | ✅ `Injected LoginViewController.swift in 0.7s · reloaded LoginViewController (Rx bindings reset)`. This first save went through the D31 fallback (build without restart, then injected): InjectionNext first read the logs of the original project's DerivedData folder (same project name, newer log), which has no command for the copy's paths. That only happens with two copies of one project |
| · `ShopKit` `PrimaryButton.swift`: `imagePadding = 8` → `10` | ✅ `Injected PrimaryButton.swift in 0.6s` directly |
| · `q` | ✅ |
| `bash -n hotreload-ios.sh`, `perl -c log-filter.pl` | ✅ |

## 2026-12-13: Keep a list screen's cells when it's rebuilt (1.4.1, D35)

- **Report:** in the ShopRx workspace's Example app, after saving `ProfileViewController.swift` the start screen showed only the large title "ShopRx Example"; the list was gone.
- **Cause:** the screen on top was `EnvironmentListViewController`, a `UITableViewController` (console: `AutoReload: reloaded Example.EnvironmentListViewController`). AutoReload rebuilds the screen on top after every injection and removed its root view's subviews, which for a table view controller are the table's cells. `viewDidLoad()` doesn't reload the table, so they never came back.
- **Fix:** `ARReload` leaves the subviews and sublayers of a `UITableView`/`UICollectionView` root view alone and calls `reloadData` after `viewDidLoad()`.
- **Tests** (copy of the workspace with its development pods in `~/hotreload-selftest-listroot`, scheme Example, new iPhone 17 Pro iOS 27.2 simulator; copy, its DerivedData and the simulator deleted afterwards; `expect`):

| Test | Result |
|---|---|
| Old helper: list on top, `ProfileViewController.swift` `.red` → `.blue` | ❌ reproduced: `reloaded EnvironmentListViewController`, screenshot shows only the title |
| New helper: the same save, then a second one | ✅ `Injected ProfileViewController.swift in 2.3s / 0.6s · reloaded EnvironmentListViewController`; screenshots after each save match the one before |
| New helper: `EnvironmentListViewController.swift` `content.text = screen.title` → `screen.title + " HR"` | ✅ every screen row reads "… HR" right after the save |
| Helper builds with `-Werror -Wall` | ✅ |
| Not tested: a `UICollectionViewController` on top (same code path, `reloadData`) | ⏳ |

## 2026-12-13: Don't restart for a file of another app (1.4.2, D36)

- **Reported.** In the ShopRx workspace, running scheme `Example`, a `print` added to `ShopRx/App/AppEnvironment.swift` printed `No compile command yet for AppEnvironment.swift … Rebuilding and restarting…` with `Cause: Scheme Example doesn't build target ShopRx…` and `Fix: … add it to scheme Example's Build list`. The script then rebuilt and restarted Example for nothing.
- **Found.** `AppEnvironment.swift` is only in target `ShopRx`, the workspace's other app (`ShopRx.app`). Example never compiles or runs it, so no rebuild of Example could give it a command, and adding an app target to Example's scheme isn't a fix.
- **Changed.** `restart_for_new_files`: a file whose only targets are ones the app's last build didn't compile (`unbuilt_target_of`) is no longer rebuilt and restarted for, unless a `project.pbxproj` in the project folder is newer than that build (`project_changed_since_build`: membership may just have changed). When the target builds a `.app` of its own (`is_app_target`), the message and `explain_no_command`'s `Cause:`/`Fix:` say it's a different app and print `hotreload-ios --scheme <its scheme>`.
- **Tested** (offline, on the reported workspace's DerivedData, functions sourced from the script): `AppEnvironment.swift` → target `ShopRx`, app; `Example/AppDelegate.swift` → in the build; `ShopRxTests/Stubs/Stubs.swift` → target `ShopRxTests`, not an app; a file in no target → none (restart as before). Project files older than the build → unchanged; against an older build log → changed. `explain_no_command` printed the new cause, with fix `hotreload-ios --scheme ShopRx-UAT`. `bash -n` passes. Not run live.

## 2026-12-13: Hide XCTest from the app, so its start-up code runs (1.5.0, D37)

- **Reported.** A `print` in `AppEnvironment.init` (ShopRx app) never showed, even after a restart.
- **Found** (live, copy of the workspace, scheme ShopRx-UAT). ShopRx's `didFinishLaunching` only calls `ThirdPartySDKs.configure(environment: .current, …)`, the only start-up use of `AppEnvironment.current`, when `NSClassFromString("XCTestCase") == nil`. InjectionNext's iOSInjection bundle links `XCTest.framework` and `libXCTestSwiftSupport` (`otool -L`), so under hotreload-ios the class exists. A print of the check gave `isRunningUnitTests=true`: the app skipped its SDK set-up and environment, and the print with them.
- **Changed.** New `XCTestGuard.m`, built into `AutoReload.dylib` (`ensure_helper`). It interposes `NSClassFromString`, `objc_getClass` and `objc_lookUpClass` and returns nil for names starting with `XCT`/`XCUI` unless the direct caller is InjectionNext's bundle or one of Xcode's XCTest libraries (`HOTRELOAD_XCTEST_DIR` = the simulator platform's Developer folder). It prints `🔥 AutoReload: hid XCTestCase from the app …` once. `HOTRELOAD_HIDE_XCTEST=0` turns it off (new env var: minor version).
- **Tested** (live, a copy of the workspace in `~/hotreload-selftest-shoprx`, a new iPhone 17 Pro / iOS 27.2 simulator, `expect`): before, `isRunningUnitTests=true` and no print. After, launch printed the hide notice, `isRunningUnitTests=false` and the `AppEnvironment` print. Saving `AppEnvironment.swift` gave `Injected AppEnvironment.swift in 1.2s`. After `r` the edited print showed. With `HOTRELOAD_HIDE_XCTEST=0` (`launch`), `isRunningUnitTests=true` again. Helper builds with `-Werror -Wall`; `bash -n` passes. Copy, its DerivedData and the simulator deleted afterwards.

## 2026-12-24: Tech-debt pass: clean-up on every exit, cached compile commands, offline tests (1.5.1, D38–D40)

- **Reviewed** the whole tool for tech debt. Fixed:
  - **Leftovers when the script didn't end with `q`** (D38). A closed terminal, an error, or a start-up crash without a terminal left `simctl` and the filter running and the session files behind (52 stale entries in the real prime folder). Now an EXIT trap runs `cleanup` (stop the app, remove the files), HUP is trapped too, and `clean_stale_sessions` removes dead sessions' files at start-up.
  - **Every build log unpacked on every question** (D39). `frontend_commands` is cached per session until a log changes. `primary_files [usable]` replaces four copies of the `-primary-file` pipeline.
  - **Download into the wrong folder.** With `/Applications/InjectionNext.app` present but without the iOSInjection bundle (an old version), `ensure_injection` unpacked the release into `/Applications`. Now the installed app is only used if it has the bundle, the download only ever goes into the cache, and it is unpacked into a temporary folder first, so an interrupted unpack leaves no half app.
  - **A wrong `--sim`/`SIM_ID`** failed silently (`simctl boot … || true`, then `bootstatus` exited without a message). Now it says `No available simulator with UDID …`. The `simctl list | grep -q` checks no longer use `-q`, which could make `pipefail` report a false "not booted".
  - **"Build failed" after a failed install.** `build_and_install` names which step failed.
  - **Duplication.** `parse_list`/`list_files`/`list_has` replace five copies of the target and module parsing and about ten of the file-list unescaping. `in_build` merged into `in_built_target` (`$2` = answer without lists). `write_report` replaces the two copies of report writing and pruning. `Interpose.h` holds the `DYLD_INTERPOSE` macro both guards copied. `other_scheme_target` runs once per file instead of twice.
  - **No tests** (D40). Added `tests/run.sh`. The script now stops before its traps and main `case` when sourced.
  - **Repo.** Removed the stray empty `o/` folder.
- **Tested:**

| Test | Result |
|---|---|
| `tests/run.sh` | ✅ 52 passed, 0 failed (≈15 s) |
| The suite catches breakage (scratch copy: `primary_files usable` filter removed; `log-filter.pl` per-file dedupe removed) | ✅ 2 failures, the matching checks |
| Live, copy of ShopRx in `~/hotreload-selftest-techdebt`, new iPhone 17 Pro simulator, `expect`: build, launch, save `HomeViewController.swift`, `r`, `q` | ✅ `Injected HomeViewController.swift in 1.6s`, `Hot reload ready` after `r`; after `q` the prime folder was empty (52 stale entries removed), the app stopped, no `simctl`/filter left |
| Live (iOS 26.5): `kill -SEGV` the app after 16 s | ✅ `Why: The app crashed (SIGSEGV)`, report saved with the shared header, restarted, `Hot reload ready` |
| Live: save a new `.swift` file that's in no target | ✅ `Cause: No target built … compiles HotreloadTestOrphan.swift`, `nocommand-` report saved, rebuild without crash |
| Live: SIGHUP to the script during that rebuild | ✅ `Stopping` once the build finished; app stopped, session files removed, no processes left |
| Helper with `Interpose.h` builds with `-Werror -Wall` (arm64 + x86_64, `__interpose` section present) | ✅ |
| Not run live: the download guard, the bad-UDID message, the install-failure message | ✅ covered offline by `tests/run.sh` |

- **Incident during the live test.** The first crash test used `pkill -SEGV -f '<UDID>.*ShopRx.app/ShopRx'` from `expect`'s `sh -c`, which matches that `sh` too. Right after it, CoreSimulatorService reported `Connection interrupted`, and the iOS 27.2 runtime cryptexes showed `Mounted: NO` and dropped out of `simctl list runtimes`. Whether the pkill caused that is unclear. The rest ran on iOS 26.5, and the crash was sent to the app's own pid from `launchctl list` in the simulator (more precise than `pkill -f`; use that from now on). The runtimes were listed again by themselves about 15 minutes later.
- Copy, its DerivedData, both test simulators and the test reports were deleted afterwards.

## 2026-12-24: Launch arguments, a start link, simulators by name (1.6.0, D41–D44)

- **Added:**
  - **Launch arguments and environment** (D41). `hotreload-ios -- -FeatureX YES`, `APP_ARGS` (split like a shell with `shlex`, nothing run), `-e/--env KEY=VALUE`, and `.hotreload-ios` lines `APP_ENV_<KEY>=value`. They're passed on every launch through `env SIMCTL_CHILD_…` and after the bundle id. `DYLD_*`, `INJECTION_*` and `HOTRELOAD_*` keys are refused. At start the arguments are listed, and only the variables' names.
  - **A start link** (D42). `--open-url URL` / `OPEN_URL` is opened by AutoReload from inside the app once it is first active after each launch, so a restart goes back to the screen you were on. `log-filter.pl` shows `🔗 Opened …` or `❌ Couldn't open …: <why>`. https links are taken only as universal links.
  - **Simulators by name** (D43). `--sim`/`SIM_ID` take a name, optionally with `(iOS x.y)`. Among several matches: booted first, then the newest iOS. A device type with no simulator gets one created, announced with the delete command. Wrong versions list the ones there are; unknown names suggest close ones.
- **Fixed** (D44): a terminal that closed without a SIGHUP reaching the script (here, an `expect` that timed out) left `watch_app` spinning at 100% CPU, and a SIGTERM then left the session's files. Five failed key reads within one second now end the session (bash 3.2 returns 1 for a timeout too). `quit` ignores write errors, and `cleanup` runs every step.
- **Tried and dropped:** opening the link with `xcrun simctl openurl` from the script. In the first live run, iOS showed "Open in "ShopRx"?" and the link waited for a tap. The fix was to open it from inside the app (D42).
- **Tested:**

| Test | Result |
|---|---|
| `tests/run.sh` (bash 3.2, `/bin/bash`) | ✅ 81 passed, 0 failed. New: argument parsing; `.hotreload-ios` keys; `load_launch_settings` (priority, quoting, empty word, errors); `match_simulator` on fake `simctl list -j` data (newest, version, booted first, literal name, create, versions, suggestions, unavailable); `resolve_simulator_name` with a stubbed `xcrun` (nothing created for real); `log-filter.pl` link lines; `watch_app` through `expect` with the terminal closed and open |
| The suite catches breakage (scratch copies: closed-terminal check removed; the bash-4-only timeout check put back) | ✅ fails each time: the session still running at 91.5% CPU; the session quitting before `q` |
| Live: copy of ShopRx in `~/hotreload-selftest-features` with a test URL scheme and a handler that prints the URL, arguments, a `UserDefaults` value and a variable; new simulator "HR Selftest Phone" (iOS 26.5); `expect`: `run --sim "HR Selftest Phone" --open-url "shoprxtest://cart?id=7" -e SELFTEST_ENV=hello -- -SelftestFlag "two words"`, `r`, `q` | ✅ the name resolved and the simulator booted. The app printed `args=-SelftestFlag\|two words env=hello flag=two words` and `opened shoprxtest://cart?id=7` after launch and again after `r`, and the terminal showed `🔗 Opened …`. `q` left nothing running |
| Live: `launch --sim "iPhone 14 Pro (iOS 26.5)" --open-url nosuchscheme://x` (no iPhone 14 Pro existed) | ✅ `Created simulator iPhone 14 Pro (iOS 26.5) (…). Delete it with: …`, app launched, `❌ Couldn't open nosuchscheme://x: no app handles its scheme …` |
| Live: `--open-url https://example.com/cart` | ✅ `❌ Couldn't open …: it isn't a universal link of an installed app`; MobileSafari not launched |
| Helper (AutoReload with the link code) builds with `-Werror -Wall` | ✅ |

- The copy, its DerivedData and both test simulators were deleted afterwards. The source copy `~/hotreload-selftest` was left unchanged (checked).

## Known limitations

- **Simulator only.** Real devices need code in the app.
- **Changes that still need a restart (`r`):** stored property changes, initial values, `lazy var` layouts, cell and custom view `init`, deleted files, new methods on non-final classes. (New and renamed files restart automatically.)
- **The binding reset relies on two names:** the property must be called `disposeBag` (on `BaseViewController`), and RxSwift's `DisposeBag` symbols must be exported, which they are in Debug builds.
- **After a restart the app opens on Home.** Your place in the app isn't kept, unless the app has a deep link to it: set `OPEN_URL` (D42).
- **Any stop the script didn't cause counts as a crash.** Swiping the app away also triggers a restart.
- **The network guard is a safety net, not a sandbox.** It checks the direct caller of socket functions; code inside a process can always work around that. The pinned SHA-256s are what guarantee the audited release is what runs. A new InjectionNext version needs new hashes.
- **Expected warnings in the log (with `--verbose`):** "EMIT_FRONTEND_COMMAND_LINES" / "-interposable" hints and "implemented in both". All harmless.
- **InjectionNext.app must be closed.** If it runs, the app connects to it instead of running standalone (the script warns).

## Not verified directly (based on how it works)
- `.xcworkspace` projects made by CocoaPods/Tuist. Several app schemes (ShopRx, D22) and a hand-made workspace around one project were run; a real Pods workspace wasn't.
- Running under a real Xcode 26 install (only Xcode 27.2 is on this Mac). Checked by review and simulation; see step 8.
- Hot reload on an Intel Mac. Only the warning was tested.
- The individual "needs restart" cases in `HOT_RELOAD.md` §5 (cells, `lazy var collectionView` layout, initial values) weren't run one by one.
- The "no simulator open → boot and open DeviceHub" path was tested with faked `simctl` only.

## Open items / possible next steps
- [ ] Commit the ShopRx changes (removal of `tools/hotreload/`, README). Not requested yet.
- [x] Make the tool folder a git repo (done; push from the user's Terminal).
- [ ] Optional: a Homebrew tap later.
- [x] Restart automatically when a `.swift` file is added or renamed (D17). Deleting a file still needs `r`.
- [ ] Optional: live SwiftUI refresh without packages (experiment: reload the hosting controller's view).
- [ ] **Option 3: automatic restart on structural changes.** Detect added or removed stored properties on save. Not built; it would be a heuristic, so it could restart when it didn't need to.
- [x] Optional: keep the current screen across a restart. Done without app code for apps with deep links: `OPEN_URL` (D42). Apps without one would need code in the app.
- [ ] Optional app-side tweak so Home layout changes hot reload: `collectionView.setCollectionViewLayout(makeLayout(), animated: false)` in `setupUI()`.
- [x] Move to [InjectionNext](https://github.com/johnno1962/InjectionNext) (D18).
- [ ] Optional: tag releases in git (`v1.0.0`). Not done; waits for the user.
- [ ] When InjectionNext publishes a release after 2.0.2RC6: pin its hashes and re-check its messages against `log-filter.pl`.
- [ ] Tech debt left from the 2026-12-24 review (needs a decision or a live run):
  - Move the five embedded Python programs (`list_app_schemes`, the build-settings reader, `list_simulators`, `find_source_dirs`, `crash_report`) into `.py` files next to the script, so they can be linted and tested on their own; consider splitting `hotreload-ios.sh` (≈2,200 lines) by its `MARK:` sections.
  - Drop the migration shims (`.hotreload` file name, `InjectionIII-cli` cache, old `hotreload` link): a major version (D19).
  - `ARRefreshViewProperties` scans every loaded image's symbols once per class in the hierarchy, on every injection; one pass per injection would do. Needs a live check.
  - `ARPropertyName` matches by `NSStringFromClass`, which is mangled for nested and generic Swift classes, so their view properties aren't recreated.
  - CI: run `tests/run.sh` on a macOS runner for each push.
