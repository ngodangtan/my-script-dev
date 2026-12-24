# Hot Reload: Decision Log

Design decisions for hot reloading iOS apps with InjectionIII (built first for the
**ShopRx** sample app, then made into the generic `hotreload-ios` command). Each entry
records the context, the choice, the alternatives that were rejected, and the
consequences.

See also: [`PROGRESS.md`](PROGRESS.md) · [`HOT_RELOAD.md`](HOT_RELOAD.md)

**The main constraint, from the user:** use InjectionIII, run it **by script**, and
**don't install anything into the Xcode project.**

---

## D1. Load InjectionIII with `DYLD_INSERT_LIBRARIES`, not with code in the app
**Date:** 2026-12-05

- **Context.**
  - InjectionIII's normal setup puts `Bundle(path: ".../iOSInjection.bundle")?.load()` in the app.
  - The alternatives are adding the `HotReloading` or `Inject` Swift package.
  - All of these change the project, which the user doesn't want.
- **Decision.** Launch the app with `xcrun simctl launch` and
  `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=<InjectionIII.app>/Contents/Resources/iOSInjection.bundle/iOSInjection`.
  That loads the bundle before `main` without any code in the app.
- **Rejected alternatives.**
  - `Bundle.load()` in `AppDelegate`: a project change.
  - The `HotReloading` or `Inject` packages: project changes.
  - The `copy_bundle.sh` build phase: a project change, and only needed for real devices.
- **Consequences.**
  - **Simulator only.** Real devices can't load libraries from the Mac.
  - **The app must be launched by the script.** A ⌘R launch from Xcode has no injection.

## D2. Use InjectionIII's "standalone" mode (InjectionIII.app not running)
- **Context.** With InjectionIII.app running, the Mac app does the file watching and recompiling, and the user picks the project in its menu. That's manual and GUI-based.
- **Decision.**
  - Don't run InjectionIII.app.
  - The bundle falls back to standalone mode and does the watching and compiling inside the simulator.
  - The script sets three environment variables:
    - `INJECTION_STANDALONE=1`
    - `INJECTION_DIRECTORIES=<project>,~/Library/Developer/Xcode/DerivedData`, which narrows the watch from the whole home folder
    - `INJECTION_DERIVED_DATA=~/Library/Developer/Xcode/DerivedData`
- **Consequences.**
  - **Everything is scriptable.** There's no GUI step.
  - **Watcher quirks apply:**
    - The first event after a launch is used to find the build log, so the first save would be skipped (handled by D15).
    - Changes are ignored while the app isn't active.
    - `~/Library` and hidden folders are ignored, and `/tmp` (a symlink) paths don't match the build log.

## D3. Pass the injection build settings on the `xcodebuild` command line
- **Context.** InjectionIII needs two build settings:
  - `EMIT_FRONTEND_COMMAND_LINES=YES`, because since Xcode 16.3 compile commands aren't logged otherwise.
  - `-Xlinker -interposable`, so struct and `final` methods can be replaced.

  The README says to add both to the project's Debug settings.
- **Decision.** Pass `EMIT_FRONTEND_COMMAND_LINES=YES 'OTHER_LDFLAGS=$(inherited) -Xlinker -interposable'` as `xcodebuild` arguments, and never edit `project.pbxproj`.
- **Consequences.**
  - **A harmless warning appears:** InjectionIII looks for `-interposable` in `project.pbxproj` and warns that it's missing.
  - **Xcode's own builds don't have these settings**, so the user must build through the script (`r` or `run`).
  - **Release and archive builds aren't affected.**

## D4. Download a pinned InjectionIII release into a cache folder
- **Decision.**
  - Use `/Applications/InjectionIII.app` if it exists.
  - Otherwise download release **5.2.1RC5** from GitHub to `~/Library/Caches/InjectionIII-cli/<version>/`.
  - `INJECTION_APP` and `INJECTION_VERSION` can override this.
- **Why.** Nothing goes into `/Applications` or the project, the version is reproducible, and removing it is just deleting the folder.
- **Note.** The runtime has no hard-coded app path (checked in the source), so any location works.

## D5. Make sure every source file's compile command is in a build log
- **Context.**
  - InjectionIII recompiles a file using the `swift-frontend` command it finds in the `.xcactivitylog` files.
  - A build only logs the files it actually compiled, and a build with nothing to compile logs none.
  - First symptom seen: `Could not locate compile command`.
- **Decision.** The approach evolved in two steps:
  1. *First version:* if the newest log had no compile commands, touch all sources and build again.
  2. *Current:* after each build, extract every `-primary-file` path from **all** of this project's logs, with `\ ` unescaped. Touch only the `.swift` files that are missing and build once more. The logs folder comes from `BUILD_DIR` in the build settings.
- **Why.** Restarts recompile only the changed files, so older logs must cover the rest. Checking each file stays correct after many restarts and keeps rebuilds small (about 7 s for one changed file).

## D6. Redraw the screen with a separate helper dylib (`AutoReload.m`)
- **Context.** After an injection the new code is in place, but nothing runs it again. InjectionIII's built-in answer is an `@objc func injected()` in each class, which is a project change.
- **Decision.**
  - A small Objective-C dylib, compiled by the script and loaded with `DYLD_INSERT_LIBRARIES` next to the bundle.
  - It listens for `INJECTION_BUNDLE_NOTIFICATION`, which is posted after every injection.
  - It finds the **top visible** view controller (going through presented, navigation and tab controllers, and skipping alerts).
  - It removes that controller's subviews and sublayers, then calls `viewDidLoad`, `viewWillAppear` and `viewDidAppear`, followed by a short yellow flash.
- **Rejected alternatives.**
  - A `UIViewController` category that implements `injected()`. That triggers InjectionIII's heap "sweep", and it only fires for the injected class, not for view model or cell changes.
  - Recreating the view controller. The helper doesn't know how to call `init(viewModel:)` with its dependencies.
- **Consequences.**
  - **Any saved file (view controller, view model, cell…) rebuilds the visible screen.**
  - **Screens further back refresh** when you navigate to them again.
  - **Code that ran only once doesn't run again:** initial values, `lazy var`, and view or cell `init`. Those changes need a restart (see D9).

## D7. Reset `disposeBag` through Swift ABI symbols, without changing the app
- **Context.**
  - After D6, the old Rx bindings stayed alive, because `BaseViewController.disposeBag` is a `let`.
  - Relays that survive the reload (e.g. `ProfileViewController.selectionRelay`) fed both the old and the new bindings.
  - The old closure ran first, so changes in `ProfileViewModel` appeared not to work.
- **Decision.**
  - The helper looks up the ivar `disposeBag` with `class_getInstanceVariable`.
  - It creates a new `DisposeBag` by calling two exported RxSwift symbols, looked up with `dlsym`:
    - `$s7RxSwift10DisposeBagCMa`, the type metadata accessor
    - `$s7RxSwift10DisposeBagCACycfC`, `__allocating_init()`
  - Both are called with clang's `swiftcall` convention, with the metatype passed as `__attribute__((swift_context))` (LLVM `swiftself`).
  - The new bag is stored in the ivar, and the old one is released, which disposes the old bindings.
- **Rejected alternatives.**
  - Making `disposeBag` a `var` and resetting it in `BaseViewController`: a project change.
  - `class_createInstance` or `+new` on the Swift class: neither runs Swift's initializer, so the result crashes.
  - A Swift helper compiled against RxSwift's `.swiftmodule`: more moving parts, since it would need the build products path and a matching compiler.
- **Safeguards.**
  - The helper is built with `-Werror`. The first version used `swift_self`, which isn't a clang attribute and was silently ignored.
  - If the ivar or the symbols are missing, the reset is skipped, and the log line doesn't say "(old Rx bindings disposed)".
- **Consequences.** It depends on the property name `disposeBag` and on RxSwift's symbols being exported, which they are in Debug builds.

## D8. Pick the simulator automatically
- **Context.**
  - The user wanted the script to run on "the simulator that's open".
  - Xcode 27 shows simulators in `DeviceHub.app`, and there's no Simulator.app.
  - Reading other apps' window titles needs Screen Recording permission, and DeviceHub saves no preferences.
  - The old `com.apple.iphonesimulator CurrentDeviceUDID` setting was stale.
- **Decision.**
  1. `SIM_ID`, if set.
  2. The one booted simulator.
  3. If several are booted: ask, ordered by `lastUsedAt` from `simctl list -j`, with Enter choosing the first. With no terminal, use the most recently used one.
  4. If none is booted: boot the most recently used iPhone and open DeviceHub.app, falling back to Simulator.app on older Xcode.
- **Why.** "Booted" is the closest signal to "open" that needs no permissions. Asking is better than guessing when it's ambiguous.
- **Details.**
  - Parsing uses `/usr/bin/python3` (comes with Xcode's tools).
  - The code is compatible with bash 3.2.
  - Ctrl-D at the prompt falls back to choice 1.

## D9. Don't modify InjectionIII for the "needs restart" cases
- **Context.** The user asked whether we could change the library so that every change hot reloads, including structural ones.
- **Decision.** No. These limits come from how Swift lays out objects in memory, not from missing library features:
  - **Adding or removing stored properties** changes the size and layout of objects that already exist. New code would read the wrong memory.
  - **Initial values, `lazy var` and `init` code** already ran. Only creating the objects again would apply the change.
  - **Tools that "support" this** (e.g. `Inject`'s host controllers) recreate the screen through code in the project, which D1 rules out.
- **Instead.** Make restarts fast and automatic (D10).

## D10. Hot restart: `r` key + automatic restart after a crash
- **Decision.**
  - **The app runs in the background:** `simctl launch --console-pty … </dev/null &`.
    - stdin is redirected so the key reader keeps the terminal.
    - The `simctl` process lives exactly as long as the app, so its exit tells us the app stopped.
  - **The foreground loop** reads one key per second (`read -rsn1 -t 1`, no Enter needed):
    - `r` stops the app, does an incremental build (with D5), reinstalls and relaunches.
    - `q` or Ctrl-C stops the app and exits.
  - **If the app stops without us asking**, the script restarts it automatically. If it stopped within `CRASH_WINDOW` seconds (default 10) of launching, it doesn't restart, and waits for `r` to avoid a crash loop.
  - **Build failures don't exit the script.** It prints `Build failed. Fix the code, save, then press r.`
  - **Without a terminal**, there are no keys. A start-up crash exits with an error.
- **Implementation notes.**
  - Functions used inside `if` / `||` can't rely on `set -e`, so `build_app` and `install_app` return errors explicitly.
  - With job control off, background jobs ignore SIGINT, so the Ctrl-C trap stops the app itself.
- **Deferred: option 3, restarting automatically on structural changes.** It would mean detecting added or removed stored properties on save. That's a heuristic (it could restart when it didn't need to), so it wasn't built. It's waiting for the user's decision.
- **Consequences.** After a restart the app opens on Home; keeping the user's place would need code in the app. Any stop the script didn't cause, including swiping the app away, counts as a crash.

## D11. How changes are tested
- **Decision.** Test on a **temporary copy** of the project and a **different simulator**, so the user's running session isn't touched. Delete the copy and its DerivedData afterwards.
- **Rules learned:** the copy must not be under `/tmp` (symlink paths don't match the log), under `~/Library` (ignored by the watcher) or in a hidden folder. `~/hotreload-selftest` works.
- **Tools.**
  - A throwaway `Probe.dylib` that listens for Darwin notifications (`simctl spawn … notifyutil -p`), switches tabs, simulates taps and prints the alert text. It was used for D7.
  - `expect` simulates key presses for D8 and D10. On a single line, multi-pattern blocks must be written without outer braces; otherwise `expect` treats the block as one pattern.
  - Crashes are forced with `pkill -SEGV`, filtered by the test simulator's UDID.

## D12. Where the documentation lives
- **Decision.** One user guide, `HOT_RELOAD.md`. It was first written in the project root at the user's request and later moved into `tools/hotreload/`. `PROGRESS.md` and `DECISIONS.md` live next to it and the script. `tools/hotreload/README.md` is a short overview of the folder (quick start, keys, files). The ShopRx app README stays in the project root and links to the guide from a "Hot reload (optional)" section.
- **Why.** One source of truth for usage. The history and reasoning stay with the tool.

## D13. Support Xcode 16.3+ (27 tested, 26 expected) and warn on Intel Macs
- **Context.** The user asked whether the script also supports Xcode 26. Only Xcode 27.2 is installed here.
- **Decision.**
  - **Keep one script for all versions** and handle the differences at runtime:
    - Open DeviceHub.app if it exists (Xcode 27+), otherwise Simulator.app (Xcode 26 and older).
    - If `simctl` doesn't report `lastUsedAt`, list simulators unsorted instead of failing.
  - **Warn on Intel Macs** (`sysctl hw.optional.arm64` ≠ 1). InjectionIII's standalone mode only works on Apple Silicon, and Xcode 26 still runs on Intel. The fix there is to open InjectionIII.app and select the project, which the script explains instead of failing silently.
- **Rejected.**
  - Separate scripts per Xcode version: duplication.
  - Starting InjectionIII.app automatically on Intel: untested, and it needs a project selection in its GUI.
- **Consequences.** Xcode 26 support rests on review, simulation and InjectionIII's release notes, not on a real Xcode 26 run. Recorded in `PROGRESS.md` under "Not verified directly".

## D14. Make it a global `hotreload` command that works with any project
**Date:** 2026-12-05
- **Context.** The user wanted the tool to work with any project, not live inside ShopRx.
- **Decision.**
  - **Location.** The tool lives in `~/Developer/hotreload`. `install.sh` symlinks `~/.local/bin/hotreload` to it (already on the user's `PATH`). Later the same day, at the user's request, the command, folder and script were renamed to `hotreload-ios`, `~/Developer/hotreload-ios` and `hotreload-ios.sh`, and the settings file to `.hotreload-ios` (an old `.hotreload` is still read, with a warning), so the name says which platform it's for; `install.sh` removes the old link. The script finds its real folder through the symlink so it can locate `AutoReload.m`.
  - **Project.** The current folder, or the nearest parent with a `.xcworkspace` or `.xcodeproj`, or `--project`.
  - **Container.** The `.xcworkspace` is preferred (CocoaPods). If there are several, the script asks.
  - **Scheme.** `xcodebuild -list -json`. A single scheme is used directly. Otherwise the script asks, offering the scheme named like the project first and `Pods-*` schemes last.
  - **App target and settings.** From `-showBuildSettings -json`, the target with `WRAPPER_EXTENSION=app`. It provides the bundle ID, app path, build logs folder (from `BUILD_DIR`) and the target's `SwiftFileList`.
  - **D5's file check** now uses the target's `<Module>.SwiftFileList` (exact sources, any folder layout, only files inside the project folder) instead of `ShopRx/**/*.swift`.
  - **Settings priority:** flags, then env vars, then a per-project `.hotreload-ios` file (`KEY=VALUE`, parsed, never run as code), then auto-detection. After an interactive choice the script prints the line to add to `.hotreload-ios`.
  - **Early warning** if the project is somewhere InjectionIII ignores (`~/Library`, `/tmp`, hidden folders).
- **Also changed in `AutoReload.m`.** SwiftUI hosting screens (any class whose name contains `UIHostingController`) are skipped with a message instead of being blanked. Other projects may use SwiftUI.
- **Rejected alternatives.**
  - Keeping a copy in every project: duplication.
  - Homebrew tap: more setup than needed for one user.
  - Xcode scheme pre-actions: they'd change the project.
  - Running `.hotreload-ios` as shell code: unsafe and unnecessary.
- **Consequences.**
  - **ShopRx no longer contains `tools/hotreload/`.** Its README points to the command instead.
  - **RxSwift-specific behaviour (D7) stays.** It switches itself off in projects without RxSwift.

## D15. One status line per save, and a throwaway first change
**Date:** 2026-12-06
- **Context.** The user asked for two things: (1) the first save after a launch should work, and (4) a clear line after each save saying whether it worked and how long it took.
- **Findings (tested live on a copy of ShopRx):**
  - InjectionIII ignores the first file change after each launch, globally rather than per file: after one ignored change, every file injects. It's about the event, not time; a real edit 2 s after launch was still ignored.
  - `touch` (no content change) doesn't count as that first change, but creating a new `.swift` file in any watched folder does.
  - simctl passes the app's output on unbuffered, so it can be piped to a filter. Bash here is 3.2 (no sub-second clock), so the filter is Perl, which ships with macOS.
- **Decision.**
  - `start_app` pipes `simctl launch --console-pty` through `log-filter.pl` (process substitution, so `$!` is still simctl's pid and crash detection is unchanged).
  - **First save:** each session gets a private folder `~/Library/Caches/InjectionIII-cli/prime/<pid>`, added to `INJECTION_DIRECTORIES`. When the filter sees "Standalone InjectionIII available", it waits 0.5 s, writes `prime.swift` there, then prints `🔥 Hot reload ready`. A private folder, not DerivedData, so other running sessions don't see the file. The file is never touched again (a delete would be another event), and the folder is removed on quit and recreated on each launch.
  - **Status line:** the filter collects `Compiling` / `Loading .dylib` / `Injected type` / `AutoReload: reloaded` lines into one `🔥 Injected X.swift in 0.6s · reloaded Y` line. The time starts at the file's modification time, i.e. the save. The line is printed on AutoReload's line, or 0.8 s after InjectionIII goes quiet (AutoReload prints nothing when there's no screen to reload).
  - Failures: "Re-compilation failed" becomes a red `❌ … compile error` line followed by the compiler output; "Could not locate compile command" becomes "isn't in the last build … press r", and its numbered explanation is hidden.
  - Hidden by default: routine lines, the wrong "-interposable" warning, "implemented in both" during a load, "Unable to connect", simctl's `bundle: pid` line. `--verbose` / `VERBOSE=1` shows all raw lines too.
- **Rejected alternatives.**
  - Touching a project file to prime: doesn't count as a change, and editing it would show up in git.
  - The prime file in DerivedData: worked, but every other running session would see it too.
  - Timing in bash: 1 s resolution in bash 3.2.
- **Consequences.** App output passes through one more process. Lines are passed on as soon as they end; a partial line (e.g. `print(…, terminator: "")`) appears after 0.25 s of quiet.

## D16. Keep InjectionIII from sending data off the Mac
**Date:** 2026-12-06
- **Context.** The user asked for protection in case the library sends data to the internet. InjectionIII's
  `iOSInjection` bundle (and its `SwiftTrace` framework) is a third-party binary loaded into the app, so it can
  read anything the app can.
- **Findings (release 5.2.1RC5).**
  - The downloaded zip matches GitHub's published asset digest (`sha256:37eae7b0…`). The app is signed with
    "Developer ID Application: John Holdsworth" (Team ID `9V5A8WE85E`), and `codesign --verify --deep --strict` passes.
  - `iOSInjection` imports only low-level networking: `socket`, `connect`, `bind`, `listen`, `sendto`,
    `recvfrom`, `gethostbyname2`, `inet_addr`. It has no URLSession, CFNetwork or Network.framework symbols.
    `SwiftTrace` imports no networking at all.
  - Its strings show `:8898` (InjectionIII.app on the Mac), `http://localhost:8899` and a multicast
    "Broadcasting … to locate Injection host" used to find a Mac from a real device. No other hosts.
- **Decision: two layers.**
  1. **File check (supply chain).** The download is compared with the pinned zip SHA-256 *before* unpacking,
     and `curl` is limited to HTTPS (TLS 1.2+). Before every `run`/`launch`/`setup`, the loaded binaries are
     compared with pinned SHA-256s. Any other copy (`INJECTION_APP`, `/Applications/InjectionIII.app`, another
     `INJECTION_VERSION`) must pass `codesign --verify --deep --strict` with Team ID `9V5A8WE85E`, and it must
     not import higher-level network APIs that the guard can't attribute to it. `HOTRELOAD_SKIP_VERIFY=1` skips this.
  2. **Runtime guard (`NetworkGuard.c`, built into `AutoReload.dylib`).** It uses dyld interposing (`__DATA,__interpose`)
     on `connect`, `connectx`, `sendto`, `sendmsg`, `bind`, `gethostbyname(2)` and `getaddrinfo`. If the direct
     caller (`__builtin_return_address(0)` → `dladdr`) is inside the iOSInjection bundle, only loopback, Unix
     sockets and `localhost` are allowed. Name lookups are blocked too, because a DNS query already leaks the name.
     A bind to "any address" is rewritten to loopback. Each blocked destination is printed once (`🛡 Blocked InjectionIII: …`).
     `HOTRELOAD_NETWORK_GUARD=0` turns it off.
- **Rejected alternatives.**
  - Checking the whole call stack instead of the direct caller. App code that runs during a reload (for example
    `viewDidLoad` called after an injection notification) has InjectionIII frames below it, so the app's own
    requests would be blocked.
  - A macOS firewall (pf) or Little Snitch rule. Simulator apps use the Mac's network stack as the app's own
    process, so it would cut off the app too, and it needs root.
  - Patching the InjectionIII binary: that breaks its signature and the file check.
- **Consequences.**
  - The app's own networking is unchanged; injected code (your recompiled files) isn't part of the bundle, so it isn't restricted either.
  - It's a safety net, not a sandbox: code in the same process can bypass any in-process check (raw syscalls,
    calling through another library). The pinned hashes are what guarantee that the code is the audited release.
  - A new InjectionIII version needs new pinned hashes (and a fresh look at its imports) to count as audited.

## D17. Rebuild and relaunch by itself when a new or renamed file is saved
**Date:** 2026-12-06
- **Context.** The user picked this from the suggestion list (it was an open item). Saving a new or renamed
  `.swift` file printed `❌ X.swift isn't in the last build … Press r`: InjectionIII has no compile command for
  it, so the only fix is a rebuild, and the user always had to press `r`.
- **Decision.**
  - `log-filter.pl` already recognises InjectionIII's `Could not locate compile command for "<path>"`. With
    `HR_NEW_FILES` set, it appends the path to `~/Library/Caches/InjectionIII-cli/prime/<pid>.new-files` and
    prints nothing. That file is outside the prime folder, so InjectionIII doesn't watch it.
  - `watch_app` checks that file once a second while the app runs. It waits 1 s (Xcode may still be writing the
    project file, and a rename can save several files), takes all listed files at once, prints
    `▸ New or renamed file: X.swift. Rebuilding and restarting…` and calls `restart_app`.
  - After the rebuild, each file is looked up in the app target's `.SwiftFileList`. A file that still isn't
    there (a test file, a file not in the target) is remembered for the session: later saves only print
    `✗ X.swift isn't part of target …` and don't restart. Pressing `r` forgets that list, for when you've
    just added the file to the target.
  - Files outside the project folder (e.g. a package checkout in DerivedData) never trigger a restart.
  - `AUTO_RESTART=0` (environment or `.hotreload-ios`) turns it off; the filter then prints the old line.
  - The filter now also reads paths with spaces from the quoted message (the old pattern stopped at the first space).
- **Rejected alternatives.**
  - Watching the project folder for new files (e.g. with `fswatch`): an extra dependency, and InjectionIII's
    message already says exactly which saved file it couldn't compile.
  - Checking the target before rebuilding: Xcode only writes the `.SwiftFileList` during a build, so a new file
    can't be told apart from a file that's not in the target until after one build.
  - Never restarting again for a file that's not in the target: if Xcode writes the project file after the
    rebuild starts, a real app file would be wrongly ignored for good. Forgetting the list on `r` covers that.
- **Consequences.** A file that isn't in the app target costs one wasted rebuild per session. Deleting a file
  still needs `r`, because InjectionIII doesn't report deletions. The restart has the usual cost: the app opens
  on its first screen.

## D18. Move from InjectionIII to InjectionNext
**Date:** 2026-12-06
- **Context.** The user asked to switch the library to [InjectionNext](https://github.com/johnno1962/InjectionNext),
  the author's successor to InjectionIII. InjectionIII 5.2.1RC5 (June 2026) is its last release; InjectionNext
  gets the active work (2.0.2RC6, November 2026, and new InjectionLite fixes in December 2026).
- **Findings.**
  - InjectionNext's documented setup is to launch Xcode from InjectionNext.app and add its Swift package, both
    of which this tool avoids. But its prebuilt `iOSInjection.bundle` (in the app's Resources) can be loaded
    with `DYLD_INSERT_LIBRARIES` like InjectionIII's. It first connects to InjectionNext.app on `127.0.0.1:8887`;
    when nothing answers it prints `Unable to connect to app, running standalone…` and starts **InjectionLite**,
    which works like InjectionIII's standalone mode: an FSEvents watcher inside the simulator, compile commands
    from the build log, the same `INJECTION_DIRECTORIES` and `INJECTION_BUNDLE_NOTIFICATION`.
  - It still ignores the first file change (used to backdate the event stream and find the build log), so the
    prime file is still needed.
  - The bundle is one binary (SwiftTrace is built in). It links `XCTest` and `libXCTestSwiftSupport` through
    `@rpath`, not weakly; the rpaths include `/Applications/Xcode.app/…`. InjectionNext's `copy_bundle.sh`
    copies XCTest into the app.
  - Its messages differ: prefix `🔥 ` (was `💉`), `🔄 [X.swift] Recompiling` with only the file name,
    `✅ Hot reload complete`, `❌ Compilation failed:` reported **twice** per save (it retries once after
    re-reading the logs when it had a cached command), and a new file gives `Falling back to "builtin"…` then
    `⚠️ Valid object path not found` instead of `Could not locate compile command`.
  - Security: zip digest on GitHub `sha256:d15862e3…`; app and bundle signed by Team ID `9V5A8WE85E` (same
    author); `iOSInjection` imports only `socket`, `connect`, `bind`, `listen` (no URLSession, CFNetwork or
    Network.framework). The MCP server in the app's Resources is a separate program and isn't loaded into the app.
- **Decision.**
  - Pin **2.0.2RC6** (the newest release, tested here with Xcode 27.2) with its zip and `iOSInjection` SHA-256s.
    Other copies still go through the signature + import check from D16. 2.0.1 (the newest non-RC) passes that check.
  - Same launch model: `DYLD_INSERT_LIBRARIES` + `INJECTION_DIRECTORIES`. `INJECTION_STANDALONE` and
    `INJECTION_DERIVED_DATA` are dropped (InjectionNext doesn't read them; standalone is automatic).
  - Point dyld at the selected Xcode's XCTest with `DYLD_FALLBACK_FRAMEWORK_PATH` / `DYLD_FALLBACK_LIBRARY_PATH`
    (with the default fallback folders kept after it), so an Xcode that isn't at `/Applications/Xcode.app` works.
  - `log-filter.pl` rewritten for the new messages. A failed compile is held until InjectionNext's retry is
    done, so it's reported once. For a new file it finds the full path itself (newest file with that name in
    the project folder, skipping hidden folders, `DerivedData`, `Pods`, `build`), because the message only
    names the file. The prime file is now `hotreload-ios-prime.swift`, and its lines are ignored by name, in
    case a later InjectionLite stops ignoring the first change (upstream commit "Avoid skipping first event").
  - Warn when InjectionNext.app is running, because the bundle would connect to it instead of running standalone.
  - Cache folder renamed to `~/Library/Caches/InjectionNext-cli`; `uninstall` also removes the old `InjectionIII-cli`.
- **Rejected alternatives.**
  - InjectionNext's normal mode (Xcode launched from InjectionNext.app, compile commands taken from Xcode's
    output): faster for big projects, but it needs the app running and Xcode launched from it, which breaks
    "one command, any editor".
  - Its Swift package or `copy_bundle.sh` build phase: changes the project.
  - Blocking port 8887 in the network guard to force standalone mode even when the app runs: that mixes "where
    may it connect" with "which mode", and quietly breaks the app for someone who wants InjectionNext.app. A warning is clearer.
- **Consequences.** Same behaviour for the user, with one extra rule: keep InjectionNext.app closed. A new
  InjectionNext version needs new pinned hashes and a check of its messages against `log-filter.pl`.

## D19. Give the tool a version number
**Date:** 2026-12-06
- **Context.** The user asked for a version for the tool. Until now only the InjectionNext release was pinned; the tool itself had no number, so a bug report couldn't say which copy was in use.
- **Decision.**
  - One `TOOL_VERSION` variable at the top of `hotreload-ios.sh` is the only place the number lives. It starts at **1.0.0**: the tool is in daily use and its commands, options and `.hotreload-ios` keys are stable.
  - [Semantic versioning](https://semver.org): **major** when a command, option, environment variable or `.hotreload-ios` key is removed or changes meaning; **minor** for a new feature (new command/option, new InjectionNext release pinned); **patch** for fixes that change no interface.
  - `hotreload-ios version` / `--version` / `-V` prints `hotreload-ios 1.0.0 (InjectionNext 2.0.2RC6, commit e3aeccd)`. The commit (from `git describe --always --dirty`) is shown only when the tool folder is a git checkout, and marks local changes with `-dirty`. The InjectionNext part is the release actually used, so an `INJECTION_VERSION` override shows.
  - `--help` and `setup`'s "Ready" line show the version too. The normal `run` output doesn't, to keep it short (D15).
- **Rejected alternatives.**
  - A separate `VERSION` file: one more file to keep in sync, and the script would have to find and read it before it can print help.
  - Using only the git commit: not readable, and missing when the folder is copied without `.git`.
- **Consequences.** Every released change bumps `TOOL_VERSION` and gets a `PROGRESS.md` entry that names the new version. Git tags (`v1.0.0`) can mark releases; none is created yet.

## D20. `uninstall` stops running sessions instead of refusing
**Date:** 2026-12-08
- **Context.** `uninstall` refused while `hotreload-ios` ran in another terminal, so you had to find that terminal, press `q`, and run `uninstall` again. The user asked for it to close those sessions by itself.
- **Decision.**
  - Running sessions are part of what `uninstall` lists (`session … (pid, tty): stopped first`) and they're covered by the same `Remove? [y/N]` / `--yes`. Answering `n` leaves them running.
  - Each session is stopped the way `q` does it: `TERM` makes its `trap quit` terminate the app in the Simulator and remove its temporary files. This happens before the command link and the cache (which holds `AutoReload.dylib` and the prime folder) are deleted.
  - Bash runs a trap only when the foreground command ends. So a session still running after 3 s (usually in `xcodebuild`) also gets `TERM` for everything it started, which lets its `quit` run. Anything still alive after 10 s is killed with `KILL`, and a message says its app may still be open.
  - Only each session's main shell is targeted. Its subshells (log filter, key reader) end with it, and signalling them first would look like an app crash to `watch_app`.
- **Rejected alternatives.**
  - Keep refusing: safe, but it's exactly the extra round trip the user asked to remove.
  - `KILL` straight away: the app would stay running in the Simulator with InjectionNext loaded, and the prime folder and new-file list would be left behind.
  - A separate `--force` flag: the confirmation prompt already asks for consent, and a second flag would be one more interface to keep stable (D19).
- **Consequences.** `uninstall` can take up to about 10 s when a session is busy. Sessions are found by command line (`hotreload(-ios)?(.sh)?`), as before, so a session started from another copy of the tool is stopped too.

## D21. List only app schemes
**Date:** 2026-12-08
- **Context.** In a CocoaPods workspace `xcodebuild -list` returns every pod's scheme as well as the app's. The picker (D14) only moved `Pods-*` to the end, so the user had to find `MainAppSIT` / `MainAppUAT` among dozens of `Alamofire`, `RxSwift`, … entries, all of which `load_build_settings` would refuse anyway (`does not build an app`).
- **Decision.**
  - The scheme names still come from `xcodebuild -list -json` (the authoritative list). Each name is matched to its `.xcscheme` file in the container and in every project `contents.xcworkspacedata` references (`group:`, `container:`, `absolute:` locations, nested groups), shared schemes first, then `xcuserdata`.
  - A scheme is an **app scheme** if its LaunchAction's runnable is an `.app`, or, with no runnable, a BuildActionEntry with `buildForRunning="YES"` is an `.app`. Only app schemes are offered, the one named like the project first.
  - Fallbacks so no scheme is lost: if no app scheme has a file, offer schemes that aren't `Pods-*` and aren't in a project under a `Pods/` folder; if that is empty too, offer all. Explicit `--scheme` / `SCHEME` / `.hotreload-ios` bypass the filter entirely.
  - The number of hidden schemes is logged with a pointer to `--scheme`.
- **Rejected alternatives.**
  - Running `-showBuildSettings` per scheme to find the app ones: exact, but one slow `xcodebuild` call per scheme (dozens with pods).
  - A name blocklist of known pods: never complete.
  - Running `xcodebuild -list` on each non-Pods project instead of the workspace: more `xcodebuild` calls, and still lists test/framework schemes.
- **Consequences.** Schemes Xcode generates on the fly (no file) are hidden when an app scheme with a file exists, even if they build an app; `--scheme` still reaches them. A shared scheme for a non-iOS app (macOS demo) is still listed; choosing it fails later with the existing "does not support the iOS Simulator" message.

## D22. Build with the scheme's Run configuration, not a fixed `Debug`
**Date:** 2026-12-08
- **Context.** ShopRx got one scheme per environment (`ShopRx-SIT`, `ShopRx-UAT`, `ShopRx-PROD`) and the configurations `Debug-SIT`, `Release-SIT`, … with no plain `Debug`. `hotreload-ios` always passed `-configuration Debug`. `xcodebuild` doesn't reject an unknown name:
  - the app target falls back to the project's `defaultConfigurationName` (`Release-PROD` here) and looks for its dependencies in `Release-PROD-iphonesimulator`;
  - the Swift packages are built as `Debug` into `Debug-iphonesimulator`.

  The build failed with `Unable to resolve module dependency: 'RxSwift'` and missing `*.bundle` copies, while the tool printed `Building ShopRx-SIT (Debug)` and the PROD bundle id. Had it built, it would have been an optimised production build, which can't be injected.
- **Decision.**
  - With no configuration given (`--configuration`, `CONFIGURATION`, `.hotreload-ios`), `load_build_settings` asks `xcodebuild -showBuildSettings` **without** `-configuration`. It answers with the configuration of the scheme's Run action, which is what Xcode's Run button builds. The app target's `CONFIGURATION` setting is read back, shown in the `▸ Project:` line and passed explicitly to every build, so the settings that were read and the build always agree.
  - A given configuration is checked the same way: if the app target's `CONFIGURATION` differs from the name that was asked for, the name doesn't exist in the app's project. The command stops before building and lists the project's configurations.
  - That list is read from `project.pbxproj` (`plutil -convert json`), found through the target's `PROJECT_FILE_PATH`, so it also works when the build goes through a workspace.
- **Rejected alternatives.**
  - Keeping `Debug` and telling users to pass `-c`: every project with per-environment configurations fails on its first run, with an error that points at the wrong thing.
  - Reading `buildConfiguration` from the `.xcscheme` file: needs the file lookup of D21 and doesn't cover schemes Xcode generates on the fly. `xcodebuild` already knows the answer.
  - Leaving `-configuration` out of the build as well: equivalent today, but then the build settings and the build are two separate guesses.
  - Guessing the first configuration whose name starts with `Debug`: with three environments that picks one arbitrarily.
  - `xcodebuild -list -json -project` for the list of names: in a workspace it resolves the project's Swift packages a second time into another DerivedData folder (1.7 GB for ShopRx).
  - Refusing optimised configurations: left alone. A configuration given on purpose is still built, as before.
- **Consequences.**
  - A project whose scheme runs with something other than `Debug` while also having a `Debug` configuration is now built with the scheme's one (what Xcode does). `-c Debug` gets the old behaviour.
  - A misspelt configuration is an error instead of a silent build of something else.
  - Still one `-showBuildSettings` call per run; the list is only read on the error path.

## D23. Say why the app stopped, and save a report
**Date:** 2026-12-10
- **Context.** On a big project the app sometimes stopped right after launch, and all the tool printed was `✗ The app stopped within 10s of launching…`. `watch_app` only sees the `simctl launch --console-pty` process end. A crash, an `exit()`, a kill by the system and a launch `simctl` couldn't do all looked the same. Nothing from those runs was left to look at afterwards. Measured on a new simulator (iOS 27.2):
  - `simctl` exits with status 0 whenever the app ends, crash or not. It's non-zero only when it couldn't launch the app (`FBSOpenApplicationServiceErrorDomain`, status 4), or when `simctl` itself is killed (137).
  - SpringBoard logs `Process exited: <RBSProcessExitContext| …>` at once: `voluntary` for `exit()`, `domain:signal(2) code:SIGSEGV(11)` for a signal, `domain:frontboard(10) code:force-quit` for `simctl terminate`. runningboardd logs launchd's wait status (`termination reported by launchd (0, 0, 768)` = exit code 3).
  - The crash report (`.ips`) appears in `~/Library/Logs/DiagnosticReports` about 10–17 s after the crash. None is written for `exit()` or SIGKILL.
  - `simctl` prints `<bundle id>: <pid>` through a buffer, so a killed `simctl` never prints it.
  - Killing `simctl` with SIGTERM passes the signal on to the app; with SIGKILL the app keeps running.
- **Decision.**
  - `start_app` keeps an unfiltered copy of the console (`tee` into `prime/<pid>.console.log`, next to `NEW_FILES`, outside the watched folder).
  - On any stop the script didn't ask for, `diagnose_stop` prints a short `Why:` block and saves `~/Library/Caches/InjectionNext-cli/reports/<time>-<bundle id>.txt` (newest 20 kept). It checks, in order: is the app still running (`launchctl list` in the simulator); the Simulator log (one `log show` from launch time, SpringBoard/runningboardd lines for the app plus the app process's errors and faults); the pid from the `Process exited` line, else from the console; `simctl`'s status with no pid = launch failure. SIGSEGV/BUS/ILL/FPE/TRAP/ABRT/SYS count as crashes; other signals are "stopped from outside".
  - For a crash, or when the log says nothing, the crash report of that pid is read (Python, from the `.ips` JSON): exception, Application Specific Information, the innermost frame in the app's or hot reload's code, the crashed thread. The script waits up to 20 s for it only on a start-up stop, where it isn't restarting the app anyway. A crash whose innermost non-system frame is in `iOSInjection` or `AutoReload.dylib` is reported as hot reload's.
  - A fatal line in the console (`Fatal error`, `dyld[…]`, uncaught exception) is shown as `Message:`.
  - Also: when `xcodebuild -showBuildSettings` fails, its stderr (last 12 lines) is shown instead of being discarded (seen in D22's notes).
- **Rejected alternatives.**
  - Retrying `simctl launch` automatically after a launch failure: probably right for the "still registering after install" case, but not proven to be the user's cause yet. The report will tell; a retry can follow.
  - Only pointing to the crash report: no report exists for `exit()`, SIGKILL or a failed launch, which are the cases a big app with security SDKs is likely to hit.
  - Always waiting for the crash report: up to 20 s more before an automatic restart. After a late crash the report is only used if it's already there.
  - `simctl spawn log stream` running for the whole session: one more long-lived process per run, for information needed only after a stop.
  - A `--diagnose` option: the report costs about 2 s and only on a stop, so it's always on.
- **Consequences.**
  - A stop takes ~2 s longer to report (one `log show`), and up to 20 s more on a start-up crash while the crash report is written.
  - Depends on SpringBoard's and runningboardd's log wording (checked on iOS 27.2). If it changes, the summary falls back to the crash report or "The Simulator log doesn't say why", and the report still has the console.
  - Reports contain the app's console output and paths; they stay in the cache folder and are removed by `uninstall`.

## D24. Build and launch like ⌘R where hot reload doesn't need otherwise: `-no_deduplicate`, and the frameworks' build folders on the launch path
**Date:** 2026-12-12 (1.2.4; history: 1.2.1/1.2.2 launch paths only, 1.2.3 `-no_deduplicate` only)
- **Context.** On a project with many third-party frameworks the app crashed right after launch under hotreload-ios with `dyld: Symbol not found` (referenced from framework A, expected in framework B inside the `.app`). ⌘R on the same simulator ran fine, even after a clean build.
  - 1.2.1/1.2.2 assumed a stale copy of B in the `.app` and launched with `DYLD_FRAMEWORK_PATH`/`DYLD_LIBRARY_PATH` set to the folders the frameworks were built in, like ⌘R. That fixed two stale-copy repros made on ShopRx, but not the reported app.
  - The analysis on the affected machine showed the real cause: the chained fixups of a binary bind a **protocol witness** (`<Type>.<property>` witness) **by name**, but in the defining binary the witness is a **local symbol**, an alias of the property getter, so it isn't exported and dyld can't find it.
  - Reproduced the alias here (`swiftc -O`): the getter and its witnesses end up at one address. The merge is the linker's: with `-Xlinker -no_deduplicate` each keeps its own address (`-disable-llvm-merge-functions-pass` doesn't change it). ld deduplicates identical functions by default; Xcode turns that off only for unoptimized targets (`LD_DONT_RUN_DEDUPLICATION`, default YES when `GCC_OPTIMIZATION_LEVEL` is 0, in `Ld.xcspec`). So the defining target is built with optimization.
  - A bind by name to one's own symbol is what `-interposable` produces (every reference to an exported symbol goes through dyld so injection can replace it), and hotreload-ios passes `-interposable` to every target. ⌘R doesn't, which is why the same alias is harmless there.
  - Not reproduced here: the bind by name to the alias itself. Six combinations (`-Onone`/`-O`/`-Osize`, `-enable-testing`, WMO or per-file objects, with and without `-interposable`) left the witness table entries as rebases. The fix is therefore based on the affected machine's analysis plus the merge shown here, and is to be confirmed there.
  - Ruled out on the way: `$(inherited)` on the command line keeps each target's own `OTHER_LDFLAGS` (CocoaPods xcconfig, conditional `[sdk=…]` settings, Swift package `linkerSettings`); `-interposable` alone doesn't change any framework's exported symbols (identical `nm -gU` for ShopRx's pods); the variables hotreload-ios adds at launch (a plain `simctl launch` of a stale build crashed the same way).
  - With 1.2.3 (`-no_deduplicate`, launch paths removed) the `Symbol not found` was gone on the affected app, and the next stop was `domain:dyld(6) code:1`, `Library not loaded: @rpath/<ABC>.framework/<ABC>`: the app links a framework that isn't inside the `.app`. ⌘R runs it because Xcode's `DYLD_FRAMEWORK_PATH` finds it where it was built. Reproduced on a ShopRx copy by removing one pod from the pods' embed script: 1.2.3 stopped with the same message, 1.2.4 ran and injected.
- **Decision.** Both differences from ⌘R that broke the launch are handled:
  - `xcodebuild_run` passes `OTHER_LDFLAGS=$(inherited) -Xlinker -interposable -Xlinker -no_deduplicate`. With deduplication off no function becomes an alias of another, so `-interposable` has nothing unexported to bind. Every target keeps `-interposable`, so struct/final methods stay replaceable in the app and in the project's own frameworks.
  - `start_app` passes `SIMCTL_CHILD_DYLD_FRAMEWORK_PATH` and `SIMCTL_CHILD_DYLD_LIBRARY_PATH` set to `built_products_dirs`: `<products>` (the folder holding the built `.app`), each direct subfolder of it containing a `.framework` (one per CocoaPods pod; names with a `.`, `PackageFrameworks` and `XCFrameworkIntermediates` skipped), then `<products>/PackageFrameworks`. A framework that isn't embedded, or is embedded in an older version, loads from where it was built, as under ⌘R.
- **Rejected alternatives.**
  - `-interposable` on the app target only (`OTHER_LDFLAGS=$(inherited) $(HOTRELOAD_LDFLAGS_$(WRAPPER_EXTENSION))` with `HOTRELOAD_LDFLAGS_app=-Xlinker -interposable`; checked with `-showBuildSettings`: pods get nothing extra and keep their own flags). Doesn't help if the witness is in the app's own code, and framework code would lose struct/final injection. Kept as the next step if `-no_deduplicate` isn't enough.
  - A switch to turn `-interposable` off: the app would run but struct/final changes wouldn't inject. Not needed if this works; would be a new variable (minor version).
  - Leaving the launch paths out (1.2.3): the affected app then stops with `Library not loaded`, because it relies on ⌘R finding a framework outside the `.app`.
  - Only `<products>` and `PackageFrameworks` on the path (1.2.1): misses every CocoaPods framework.
  - Asking `xcodebuild -showBuildSettings` for every target's `TARGET_BUILD_DIR`: lists only the scheme's own targets, not implicit pod dependencies, and costs seconds per launch.
  - `-Xfrontend -disable-llvm-merge-functions-pass`: the merge isn't done by that pass.
- **Consequences.**
  - Optimized targets link a little slower and get slightly bigger in the hot-reload build. Unoptimized (Debug) targets already had `-no_deduplicate` from Xcode; passing it twice is harmless.
  - Under hotreload-ios a framework missing from the `.app`, or an older copy in it, is hidden exactly as under ⌘R. A launch from the home screen still uses only the `.app` and can still fail; that is a problem in the project's embed step.
  - Xcode's exact folder list for ⌘R is inferred (`__XCODE_BUILT_PRODUCTS_DIR_PATHS` in `IDEFoundation`, behaviour of the repros), not read from a running app. A framework built deeper than one subfolder would still be missed.

## D25. Compile commands for framework files too, and rebuild once when InjectionNext can't find one
**Date:** 2026-12-12 (1.2.5)
- **Context.** On the affected app (D24), once it launched, saving a file that isn't in the app target (it belongs to one of the app's frameworks) printed `⚠️ Could not locate command for …swift. Try editing a file and rebuilding/reopening your project. InjectionNext is not compatible with "Whole Module" Compilation Mode.` and nothing was injected; `r` (rebuild and relaunch) showed the change.
  - InjectionLite looks for the saved file in every `*.xcactivitylog` of the app's DerivedData, newest first (`for log in $(ls -t *.xcactivitylog) … grep " -primary-file <file>"`, plus a second pattern for whole-module commands; corrected in D26: there is no such pattern). It doesn't care which target the file belongs to: InjectionNext needs no change.
  - Since Xcode 16.3 a log only contains compile commands when `EMIT_FRONTEND_COMMAND_LINES=YES` (⌘R doesn't set it), and an incremental build only logs the files it recompiles. `files_missing_compile_commands` touched and rebuilt files without a command, but only the app target's (`<App>.SwiftFileList`). A framework file last compiled by ⌘R has no command anywhere.
  - Its log check only counted `-primary-file <path>`. A target in Whole Module mode logs one command listing every file and no `-primary-file`, so on such a target (tested: the app target set to `wholemodule` + `-O`) every launch touched all 81 files, rebuilt, and printed all 81 paths as `Still no compile command`, although injection worked.
  - The message is the same one seen on a first run in a new simulator (after `⚠️ Logs dir not initialised`), where `r` also helped.
  - On ShopRx (framework targets embedded in the app, built ⌘R-style first) the exact failure didn't reproduce: hotreload-ios's own build recompiled the frameworks, and InjectionLite kept finding commands even with every build log deleted before `launch` (it remembers them). So the fallback below was tested by handing the file over directly.
- **Decision.**
  - `own_swift_files`: the Swift files of the app target and of every target whose framework is embedded in the app (`<App>.app/Frameworks/<Module>.framework`), from the targets' `.SwiftFileList` files (`<intermediates>/*.build/<Config>-iphonesimulator/*.build/Objects-normal/*/*.SwiftFileList`), inside the project folder and not under `Pods/`. `files_missing_compile_commands` checks those.
  - A file counts as logged when it appears in any logged `swift-frontend -frontend` command, as `-primary-file` or in a whole-module file list. "Still no compile command" now prints a count and three names.
  - log-filter.pl hands `⚠️ Could not locate command for <path>` to the new-file restart (`HR_NEW_FILES`), once per file per launch. The script rebuilds and relaunches once per file (`REBUILT_FOR`); if the same file comes back, it prints that a rebuild didn't help and to press `r`. `r` clears it. `⚠️ Logs dir not initialised` is no longer printed (the `Could not locate` line that follows it is handled).
  - `in_app_target` becomes `in_build`: a file in any target's file list counts as compiled, so a framework file isn't reported as "not part of the target". Its `grep` reads to the end: with `pipefail`, `grep -q` exiting early made the next `sed` fail and turned a match into "no".
- **Rejected alternatives.**
  - Changing InjectionNext: it already searches every log and every target. The missing piece is a logged command.
  - Checking every target's file list, embedded or not: test targets and other schemes' targets would be touched on every launch and never get a command.
  - Telling targets apart by the file lists' modification times: a build that changes nothing doesn't rewrite them.
  - Forcing `SWIFT_COMPILATION_MODE=singlefile` on the command line: whole-module targets already inject existing files (tested), and it would rebuild every whole-module target once and change the build more than needed. Only a new file in such a target needs `r`.
- **Consequences.**
  - The first run after a ⌘R build recompiles the project's own framework files once, besides the app target's.
  - A static library or a framework not embedded in the app isn't in the start-up check. Its first save rebuilds and relaunches once (the fallback), then injects.
  - The fallback also covers the first-run "Logs dir not initialised" case: the first save rebuilds and relaunches instead of doing nothing.
  - A module name that differs from its framework's name (e.g. a pod `Foo-Bar` with module `Foo_Bar`) isn't matched by the start-up check; the fallback covers it.

## D26. Build every target single-file (`SWIFT_COMPILATION_MODE=singlefile`), so framework files hot reload without a rebuild
**Date:** 2026-12-12 (1.2.6)
- **Context.** With 1.2.5, on the affected app (D24, D25), saving a file of one of its frameworks still printed `Could not locate command … InjectionNext is not compatible with "Whole Module" Compilation Mode` and then rebuilt and relaunched (the D25 fallback) instead of injecting.
- **Findings.**
  - InjectionLite's source (`LogParser.swift`, `Recompiler.swift`): it only uses a logged command that contains ` -primary-file <file> `, searching every log newest first. It never reads a `-filelist` to find a file. Its only fallback takes the **app module's** command (`builtin-Swift-Compilation` and ` -module-name <App> `) from the newest log. The message above is printed whenever both fail; it doesn't itself detect whole-module mode.
  - A module compiled whole-module logs one command with no `-primary-file`. With more than about 128 files its sources are in `-filelist sources-N`, so the file's path isn't in the log at all, and a rebuild can't change that. Reproduced on a ShopRx copy with a 151-file framework set to Compilation Mode "Whole Module": 1.2.5 recompiled the 150 files on every launch (`✗ Still no compile command for 150 file(s)`), and saving one gave the message above, an automatic rebuild, the same message again, then `still has no compile command`. From fresh DerivedData, 1.2.5 instead printed `Injected`, but through the app-module fallback: the file was compiled into the app's module, not the framework's.
  - A small whole-module module (files on the command line) fails the same way, because there is no `-primary-file`.
  - The affected app's frameworks are compiled with `-O` in the configuration it runs (that is what triggered D24), which in practice comes with Whole Module, Xcode's default for a Release-style configuration.
  - With `SWIFT_COMPILATION_MODE=singlefile`, every file has its own `-primary-file` command (the module's list still goes in `-filelist`, which InjectionLite passes along). Optimisation (`-O`) is unchanged.
- **Decision.**
  - `xcodebuild_run` adds `SWIFT_COMPILATION_MODE=singlefile SWIFT_WHOLE_MODULE_OPTIMIZATION=NO` (the second one is the legacy setting that also adds `-whole-module-optimization`) on the command line, for every target, like the other build settings: the project isn't changed.
  - The start-up check (`check_compile_commands`, previously `files_missing_compile_commands`) only counts a file as covered when it is the `-primary-file` of a logged command; a whole-module command no longer counts.
  - A module whose logged commands are all whole-module all the same (`SWIFT_OPTIMIZATION_LEVEL = -Owholemodule`, which adds `-whole-module-optimization` through the optimisation level, or `-wmo` in `OTHER_SWIFT_FLAGS`) isn't recompiled on every launch: the script names it once per build (`✗ X still compile whole-module … can't be hot reloaded`), and saving one of its files prints a message instead of rebuilding when InjectionNext reports it (its app-module fallback may instead "inject" it into the wrong module, which has no effect).
- **Rejected.**
  - **Changing InjectionNext** (read the `-filelist` of a whole-module command, then compile the whole module): InjectionNext is downloaded and audited, never vendored (D18). It would also mean recompiling the whole module on every save, and a whole-module object can't be swapped one file at a time.
  - **Overriding `SWIFT_OPTIMIZATION_LEVEL` too** (to also cover `-Owholemodule`, or to drop `-O`): it changes how the code runs compared with ⌘R, for a deprecated setting. `-O` code injects fine with single-file compilation.
  - **Only overriding the frameworks' setting**: a command-line setting applies to every target, and the app and pods are single-file in a debug configuration anyway.
- **Consequences.**
  - The first build after updating recompiles every target that was whole-module, once. Optimised single-file builds of those targets are somewhat slower to build and less optimised across files than whole-module ones; the hot-reload build is never shipped.
  - The D25 fallback (`Could not locate command` → rebuild once) stays for new and renamed files and for modules the start-up check doesn't see (static libraries, frameworks not embedded).

## D27. The start-up check covers every target the build compiles, in any configuration
**Date:** 2026-12-12 (1.2.7)
- **Context.** With 1.2.6, on the affected app, saving a file of a framework that isn't a target of the app's scheme (it is built as a dependency) still rebuilt and relaunched the app on the first save of each file, instead of injecting.
- **Findings** (ShopRx copy with a second Xcode project in the workspace holding a framework `ModA`, only Debug/Release configurations, linked and embedded by the app as an implicit dependency; and a local Swift package `PkgA` in the project folder):
  - After a ⌘R-style build (no logged commands) the first save of `PkgA.swift` gave `Could not locate command` and a rebuild on 1.2.6 (clean state: build logs and InjectionNext's command cache `/tmp/InjectionNext_<App>_iOS_Simulator_builds.plist` deleted first). On 1.2.7 it injected.
  - The start-up check (D25) only looked at the app target and the frameworks embedded in `<App>.app/Frameworks`, and only in the app's configuration folder. A project of the workspace without the app's configuration is built with its default configuration (Release), so its `.SwiftFileList` is in `<Project>.build/Release-iphonesimulator/`. A Swift package is linked statically, so it isn't in `Frameworks/`, and its list is in `<Package>.build/<Config>-iphonesimulator/<Target>-t.build/`.
  - The same gap made the script say `ModA.swift isn't compiled by scheme …` after the rebuild, although it was.
  - Every build log, also one of a build that had nothing to do, names each target in the build graph as `Target 'X'` (implicit dependencies, other projects of the workspace and packages included).
- **Decision.** `built_targets` reads those names from the newest log. `all_file_lists` returns the `.SwiftFileList` files of those targets in any `*-iphonesimulator` configuration folder; `own_swift_files` takes their files in the project folder, not under `Pods/` (remote packages are checked out in DerivedData, outside the project folder). `in_build` uses the same lists. If a log names no targets (other Xcode wording), it falls back to the D25 rule.
- **Rejected.**
  - **Targets from `-showBuildSettings -json`**: it lists only the scheme's explicit build entries (the app), not implicit dependencies or packages.
  - **Every `.SwiftFileList` in DerivedData**: it includes test targets and targets of other schemes, which this build doesn't compile; their files would be touched and reported as missing on every launch.
- **Consequences.** After a ⌘R build, the first run recompiles the files of these targets too (e.g. `Recompiling 84 file(s)` instead of 81 in the test). A file outside the project folder (a package or project next to it) still isn't watched by InjectionNext at all.

## D28. Build the other scheme of a framework the app's scheme doesn't build
**Date:** 2026-12-12 (1.2.8)
- **Context.** With 1.2.7, on the affected app, changing a file of a framework that another scheme of the workspace builds ("a file in another target scheme") still rebuilt and relaunched the app instead of injecting.
- **Reproduced** in the ShopRx project itself: a framework target `ShopKit` with its own shared scheme, linked and embedded by the app, and the app scheme with Find Implicit Dependencies off, so the app's build never compiles `ShopKit`; `ShopKit` is built by its own scheme (⌘B in Xcode, no logged commands). Clean state (build logs and InjectionNext's command cache deleted). 1.2.7: the first save gave `Valid object path not found`, a rebuild and relaunch of the app (which doesn't compile `ShopKit`), then `isn't compiled by scheme ShopRx-SIT`; the change never arrived.
  - Not reproduced (these inject with 1.2.7): the same target when the app's scheme builds it (implicit dependency on), a framework from another project of the workspace, a local Swift package.
- **Decision.**
  - `built_targets` reads the target names from the app's own build log (`APP_BUILD_LOG`), not just the newest log, since other builds now follow it.
  - `other_scheme_lists`: targets whose framework is embedded in the app (`<App>.app/Frameworks/<Module>.framework`), that the app's build log doesn't name, and that have files in the project folder outside `Pods/`. `scheme_for_target` finds a scheme (shared or user, in a project in the project folder, not `Pods/`) whose build action lists the target, preferring the one named like it.
  - At start-up (`build_app`), when such a target's files have no `-primary-file` command, the script touches them and builds that scheme with the same configuration and injection flags (`▸ Building scheme X … so InjectionNext can find the compile commands of T`).
  - On a save InjectionNext can't find (`Could not locate command`): if the file belongs to such a target, the script builds its scheme instead of restarting the app, waits until a log has the file's command (`wait_for_command`; xcodebuild can exit before Xcode writes the log), then writes the file's own content back (`resave`) so InjectionNext tries again. `touch` isn't enough: a metadata-only change doesn't trigger InjectionNext.
- **Rejected.**
  - **Restarting the app** (the D25 fallback): the app's scheme doesn't compile the file, so neither the rebuild nor InjectionNext gets anything.
  - **`xcodebuild -project … -target T`**: a build outside the workspace gets its own DerivedData (and logs), where InjectionNext doesn't look.
  - **Adding the target to the app's scheme**: hotreload-ios never modifies the project (D1).
- **Consequences.** A target with no scheme gets a message (add it to the app scheme's Build list or turn on Find Implicit Dependencies). A brand-new file in such a target needs one build of that scheme first (⌘B in Xcode, then `r`), as its file list only changes when that scheme builds.

## D29. A framework the app imports counts too, and builds don't use compilation caching
**Date:** 2026-12-12 (1.2.9)
- **Context.** With 1.2.8, on the affected app, saving a file of a framework built by another scheme of the workspace still rebuilt and relaunched the app.
- **Reproduced** in the ShopRx project (setup of D28: `ShopKit` with its own scheme, app scheme with Find Implicit Dependencies off; clean state), with two variants of `ShopKit`:
  - **Static framework** (`MACH_O_TYPE = staticlib`, linked into the app binary, not embedded). D28 only looked for `<App>.app/Frameworks/<Module>.framework`, so 1.2.8 didn't see the target: the first save rebuilt and relaunched the app, then `isn't compiled by scheme ShopRx-SIT`.
  - **Compilation caching on** (`COMPILATION_CACHE_ENABLE_CACHING = YES` in the framework target). Its logged commands read the sources from the compilation cache (`-cache-compile-job`, `llvmcas://…`), with no `-primary-file <path>`, and InjectionNext skips `llvmcas://` lines. 1.2.8 built the `ShopKit` scheme at start-up and on the save, and InjectionNext still found no command.
  - A third variant (product name different from the module name) doesn't build in Xcode either, so it isn't a case.
- **Decision.**
  - `other_scheme_lists` takes a target the app's build doesn't compile (and with files in the project folder outside `Pods/`) when the app uses it: its framework is embedded in the app, **or** its module is imported (`import`, `@testable import`, `@_implementationOnly import`, …) by a Swift file the app's build compiles or by another target taken this way (`swift_imports`). So static frameworks and libraries count, and so do frameworks that only another framework imports.
  - Every build passes `COMPILATION_CACHE_ENABLE_CACHING=NO`, so each file's command names its source path.
- **Rejected.**
  - **Taking every target with no compile commands**: test targets and other apps would be built at every start-up.
  - **Reading the app binary's symbols (`nm`) to see which modules are linked in**: slow on a big app, and Xcode 16+ debug builds put the app's code in `<App>.debug.dylib`; imports answer the same question from the sources.
- **Consequences.** A module that's only reached through a bridging header or `dlopen` isn't found this way (Swift files only). Builds under hotreload-ios don't use Xcode's compilation cache, so a project that relies on it compiles more on the first build.

## D30. Explain every fallback for a file with no compile command
**Date:** 2026-12-13 (1.2.10)
- **Context.** Several reports from the affected app were only "it still quits and rebuilds". Every round needed a reproduction guess (D25–D29), because the terminal didn't say why InjectionNext had no command for the file, and the user can't share the app.
- **Decision.** Whenever a save falls back (rebuild and restart, `isn't compiled by scheme`, `still has no compile command`, or a failed build of the framework's own scheme), `explain_no_command` prints a short block under the line and saves a report (`reports/<time>-nocommand-<file>.txt`, among the newest 20 reports):
  - `File`, `Target` (whose file list has the file, and its module; or none), `App's build` (whether the app's build log names that target), `Used by app` (embedded, imported, or no), `Own scheme` (`scheme_for_target`), `Build logs` (how many; commands with `-primary-file` for the file, commands naming it, the module's cached and whole-module commands), `Next` (what the script does now).
  - The report adds the tool and Xcode versions, the file lists that have the file, the targets in the app's build log, `other_scheme_lists`, and the first commands naming the file or its module (cut to 600 characters).
  - `wait_for_command` now says when no log has the command 15 s after the scheme's build, and the file then gets the block instead of a silent retry.
- **Revised in 1.2.11:** the user asked for the root cause, not a list of facts. The terminal now shows `Cause:` (one sentence), `Fix:` and `Now:`; the facts moved to the report. The cause is chosen in this order: no target's file list has the file; a usable `-primary-file` command exists now (InjectionNext looked too early, or reads another DerivedData folder, from its `Setting derivedLog:` lines); the module was compiled with compilation caching; it was compiled whole-module; the app's scheme doesn't build the target and the app doesn't use it; it uses it but no scheme builds it; a scheme builds it but left no command; no build logs at all; otherwise the file is new or was last compiled by ⌘R.
- **Rejected.** Printing only with `-v`: the user runs without it and reports what they see. Sending the report anywhere: it stays on the Mac (the user decides what to share; paths and target names may be confidential).
- **Consequences.** Each fallback costs a scan of the build logs (as `check_compile_commands` does). The report names the project's targets and paths, so it is for the user to read before sharing.

## D31. Keep every file's compile command, and hot reload instead of restarting when one is missing
**Date:** 2026-12-13 (1.2.12)
- **Context.** On the affected app with 1.2.11, saving a file rebuilt and relaunched the app with `Cause: Scheme X compiles target Y, but no build log has a command for Z.swift…`. The file was in a target the app's build compiles, so the start-up check (D25, D27) had given it a command.
- **Found** in the ShopRx project: **xcodebuild keeps only the newest 6 build logs of a project** (Xcode 27.2) and deletes older ones, listed in `Logs/Build/LogStoreManifest.plist`. The log of the full compile, the only one with the commands of files not recompiled since, goes after 6 more builds (`r`, other schemes' builds, ⌘B in Xcode, the start-up check's own rebuild). At start-up, after `Recompiling 1 file(s)`, ShopRx reported `Still no compile command for 80 file(s)`: the recompile's build had pushed out the log with the other 80. A file of a big project with many targets loses its command quickly; InjectionNext's own command cache (`/tmp/InjectionNext_*_builds.plist`) only has files it has already injected.
- **Decision.**
  - After every build, `archive_commands` keeps each file's newest `-primary-file` command (from the real logs, newest first, then the previous archive; no `llvmcas://` or dependency-scan lines) in `Logs/Build/hotreload-ios-commands.xcactivitylog`. xcodebuild only prunes the logs in its manifest and leaves this file alone (checked: still there after 7 builds). InjectionNext reads it like any log (`ls -t *.xcactivitylog`, then grep for ` -primary-file <path> `). Its date is set to 2000 so the real logs, with fresher commands, are searched first.
  - When a save still has no command and the file is in a target the app's build compiles, the script builds the app's scheme **without restarting** (the touched file is recompiled and its command logged), waits for the command and writes the file back (`resave`), so InjectionNext injects it. A rebuild and relaunch is left for files that aren't in any target's file list yet (new files, D17).
  - `has_command` matches a file against the logs with Xcode's escapes undone, for `wait_for_command` and `explain_no_command`.
- **Rejected.**
  - **Writing InjectionNext's command cache plist**: it holds commands already rewritten by InjectionNext (`makeSinglePrimary`), and the app reads it once, at its first injection.
  - **Copying whole logs**: a full log of a big project is megabytes, and a copy xcodebuild doesn't know about still gets searched in full on every save. The archive holds one line per file (13 lines for ShopRx's 83 files).
  - **Restarting the app** for these files (D25): the user wants the change injected, and a restart doesn't need to happen, since the app's build compiles the file anyway.
- **Consequences.** One extra file in the project's DerivedData logs folder (deleted with DerivedData). A command in the archive can point to an intermediate file list that a Clean Build Folder removed; the next build with hotreload-ios writes it again.

## D32. `version` checks GitHub for a newer version
**Date:** 2026-12-13 (1.3.0)
- **Context.** The tool is used on more than one Mac, installed as a symlink into a git clone. While fixing the launch and hot-reload problems (D24–D31) it was repeatedly unclear which version the other Mac ran: a fix committed on one Mac but not pushed, or pushed but not pulled, looked like a fix that didn't work. `--version` printed the version and commit but couldn't say whether a newer one existed.
- **Decision.**
  - `hotreload-ios version` prints the version line, then the installed command and where its symlink points, the copy that runs, its branch, the branch it tracks and uncommitted changes, and compares the clone with `origin`: up to date, behind (with the newer version number and the exact `git -C <folder> pull`), ahead (not pushed), diverged, branch not on origin, or origin unreachable (then it compares with the last fetched copy, if any). On a branch other than `main` it also names `origin/main`'s version. The versions come from `TOOL_VERSION` in `hotreload-ios.sh` at the remote commit (`git show`).
  - It runs `git ls-remote --heads origin` and then `git fetch origin <branch>`, each limited to 15 s, with `GIT_TERMINAL_PROMPT=0` and ssh `BatchMode`, so it never hangs or asks for a password. It never pulls or changes files.
  - `-V` / `--version` print only the version line, without network access, so scripts and bug reports keep the old one-line output.
- **Rejected.**
  - **Checking for updates on every run**: a network call, and possibly a credential prompt, before each build; and the user decides when to update.
  - **Pulling automatically**: it would change the tool under a running session and could clobber local commits.
  - **Comparing with GitHub's API or release tags**: the repository has no releases, and the clone's own `origin` covers private forks and other hosts without extra setup.
- **Consequences.** New behaviour of an existing command, so a minor version (1.3.0, D19). `version` needs network access to say more than the local facts; without it, it says so.

## D33. Recreate a screen's view properties before rebuilding it
**Date:** 2026-12-13 (1.3.1)
- **Context.** Changing `private let loginButton = PrimaryButton(title: "Sign In")` to `"Sign In Test"` in a UIKit login screen broke the screen after the injection: the logo stretched, the fields and buttons overlapped at the top, the title label disappeared, and the button still said "Sign In". The same happened on every save while that screen was on top.
- **Found** (reproduced in a copy of the ShopRx project, screenshots before and after): AutoReload (D7) removed the root view's subviews and ran `viewDidLoad()` again on the **same** view controller, whose views are stored properties. The scroll view kept its old content stack inside it (with the old header and logo, and their constraints); `setupUI()` then added a second stack next to it, moving the stored fields into it, so two layouts fought. A stored property's initial value only runs when the screen is created, so the new title never applied.
- **Decision.** Before `viewDidLoad()`, `ARRefreshViewProperties` gives every stored property of the view controller and its Swift superclasses that holds a view and has an initial value a new instance:
  - Swift emits each initial value as a function, "variable initialization expression of `Module.Class.(name in _HASH)`" (mangled `…vpfi`). The helper reads the symbol tables of the loaded images, newest first (the injected dylib before the original), keeps the `…Cvpfi` / `…CSgvpfi` ones (a class or optional-class value: a single object pointer), and matches them by **demangled** name (`swift_demangle`): mangled names shorten repeated words (`LoginViewController` in `LoginKit` is `0A14ViewController`), so a prefix built from the class name doesn't match. Images in the shared cache are skipped.
  - For each match it finds the ivar by name (`class_copyIvarList`), and only if the current value is a `UIView` calls the initializer (+1 result), removes the old view from its superview, stores the new one and releases the old.
  - The `🔥 AutoReload: reloaded X (N view properties recreated, …)` line says how many.
- **Rejected.**
  - **Removing every subview recursively**: custom views (`FormTextField`, `PrimaryButton`) build their own subviews in `init`, which wouldn't run again.
  - **Creating a new view controller**: its `init` arguments (a view model, a coordinator) aren't known.
  - **Re-running every property initializer**: relays, view models and caches would lose their state and their subscribers; only views are rebuilt by `viewDidLoad()` anyway.
  - **Building the mangled prefix from the class name**: misses every property because of word substitutions (found in testing: 0 properties recreated).
- **Consequences.** Views assigned in `init` or in a `lazy var` keep their instance (and any layout added to them before). Properties that aren't views keep their value. A changed initial value of a view property now shows on the screen on top after the save.

## D34. Watch development pods and packages that sit outside the project folder
**Date:** 2026-12-13 (1.4.0)
- **Context.** In the ShopRx workspace, the in-house frameworks are development pods kept next to the app's folder (`pod 'LoginKit', :path => '../LoginKit'`, same for `ShopKit`). Changing a text in `LoginKit/Sources/Login/LoginViewController.swift` did nothing: no `Recompiling` line, no injection, no message.
- **Found.** The build already compiled both pods single-file, and the build logs had `-primary-file` commands for their files (5 logs named `LoginViewController.swift`). But `INJECTION_DIRECTORIES` was the project folder, DerivedData and the prime folder, so InjectionNext's file watcher never saw the save. D27 had noted this gap ("a file outside the project folder … still isn't watched"). The start-up check (D25/D27) also skipped these files (`own_swift_files` kept only paths in the project folder), so a pod file last built by ⌘R would have had no command either.
- **Decision.**
  - After each build, `find_source_dirs` reads the file lists of the targets the build compiles (`built_swift_files`) and, for each file outside the project folder, walks up to the nearest folder with a `.podspec`, `.podspec.json`, `Package.swift` or `.xcodeproj`; with none, it takes the common folder of that target's files there. It never takes the root, the home folder, a folder that contains the project folder, nor anything under DerivedData (default or the project's), `~/Library`, a system folder, or `SourcePackages/checkouts` / `.build/checkouts` (remote packages, generated files). Nested results collapse into the outer one. Cached per build log.
  - These `SOURCE_DIRS` are added to `INJECTION_DIRECTORIES` (a folder with a comma in its path can't be, since InjectionNext splits on commas: it's named and skipped), and listed once at launch (`▸ Also watching (outside the project folder): …`).
  - `own_paths` is now the one filter for "a file you can edit": in the project folder but not under `Pods/`, or in a `SOURCE_DIRS` folder. The start-up check, the other-scheme check (D28) and the new/renamed-file restart (D17) use it, so pod files get compile commands before the first save and a new pod file restarts like an app file.
  - `log-filter.pl` also looks in `HR_SOURCE_DIRS` when it turns a bare file name into a path.
  - A file in no target under a folder with a `.podspec` gets "run pod install" instead of "add it to a target in Xcode": CocoaPods fixes a development pod's file list at `pod install`.
- **Rejected.**
  - **Watching the project folder's parent folder**: it could be the home folder or the Desktop (FSEvents over everything there) and would include unrelated projects.
  - **Reading the Podfile's `:path` entries**: covers only CocoaPods, needs a Ruby/Podfile parser, and misses local packages and workspace projects next to the folder; the file lists cover all of them and only what the build compiles.
  - **A `WATCH_DIRS` setting only**: users would have to know about the limitation first; it may still be added for folders the build doesn't compile.
- **Consequences.** Saves in a development pod or local package next to the project inject like app files. A module only becomes watched once a build of the app compiles it (the folder list comes from the file lists). Folders the app's build doesn't compile (another scheme's targets outside the project folder) still aren't watched.

## D35. Keep the cells of a table or collection view controller; reload the list instead
**Date:** 2026-12-13 (1.4.1)
- **Context.** In the ShopRx workspace's Example app, saving `ProfileViewController.swift` while the start screen (`EnvironmentListViewController`, a `UITableViewController`) was on top left only the large title "ShopRx Example": the whole list disappeared, on every save.
- **Found** (console copy: `AutoReload: reloaded Example.EnvironmentListViewController (0 view properties recreated)`; reproduced in a copy of the workspace with the old helper, screenshot blank as reported). The helper rebuilds the screen on top, whatever file was saved (D6). A `UITableViewController`'s `view` **is** its table view, so "remove the root view's subviews" removed every cell (and the scroll indicators). The table still counted them as on screen, and `viewDidLoad()` (title, `register`) doesn't reload it, so nothing brought them back.
- **Decision.** In `ARReload`, when the root view is a `UITableView` or `UICollectionView`, its subviews and sublayers are left alone; after `viewDidLoad()` the helper calls `reloadData` on it. Every other root view is rebuilt as before. Reloading also makes changed cell code (`cellForRowAt`) show at once.
- **Rejected.**
  - **Rebuilding only the controller whose file was saved**: a view model or cell change must still refresh the screen on top (D6), and the notification doesn't say which screen uses the injected classes.
  - **Removing the subviews and calling `reloadData` afterwards**: also drops what the list owns besides cells (background view, refresh control, section headers being reused) and its scroll indicators.
  - **Skipping table/collection view controllers**: their cell code is what changes most often, and `reloadData` shows it.
- **Consequences.** A `UITableViewController`/`UICollectionViewController` on top keeps its list after any save, and shows changed cell code. A `viewDidLoad()` that adds its own subviews straight onto the table or collection view (not `tableHeaderView`, `backgroundView` or `refreshControl`, which replace) adds them a second time on each save: press `r` if that shows.

## D36. Don't rebuild and restart for a file the app's build can't compile
**Date:** 2026-12-13 (1.4.2)
- **Context.** In a workspace with two apps (ShopRx and Example), running Example and saving a file of the ShopRx app target rebuilt and restarted Example (D17/D25 fallback), and the `Fix:` line told you to add ShopRx to Example's scheme.
- **Decision.** Before that fallback, if the file is only in file lists of targets the app's last build didn't compile, and no `project.pbxproj` changed since that build, print why and do nothing. If one of those targets builds its own `.app`, call it a different app and name the command that hot reloads it (`--scheme`, from `scheme_for_target`).
- **Rejected.**
  - **Rebuilding anyway, as before**: the build can't compile the file, so it only costs a restart and the app's state.
  - **Building that target's scheme** (as D28 does for frameworks): its code still wouldn't run in the app that's running.
  - **Telling you to add the target to the scheme**: right for a framework the app should use, wrong for an app or test target.
- **Consequences.** Saving a file of another app, a test target or an unused framework leaves the app running and says why (once per file until `r`, as log-filter.pl reports a file once). If you just ticked the file into the app's target, the changed `project.pbxproj` keeps the old rebuild-and-restart behaviour.

## D37. Hide XCTest's classes from the app
**Date:** 2026-12-13 (1.5.0)
- **Context.** InjectionNext's iOSInjection bundle links XCTest (D18), so XCTest is loaded in every app hotreload-ios launches. Apps commonly detect unit tests with `NSClassFromString("XCTestCase") != nil` and skip their start-up. In ShopRx that skipped SDK set-up and `AppEnvironment.current`, so a `print` there never ran, even after a restart. The app behaved differently from ⌘R, which hotreload-ios must not cause.
- **Decision.** The helper (`XCTestGuard.m`) interposes `NSClassFromString`, `objc_getClass` and `objc_lookUpClass` and returns nil for `XCT…`/`XCUI…` names, unless the direct caller is InjectionNext's bundle or an Xcode XCTest library (by return address, as NetworkGuard does, D16). A thread-local flag lets an allowed lookup's own nested calls through. It prints one line the first time it hides something. `HOTRELOAD_HIDE_XCTEST=0` turns it off.
- **Rejected.**
  - **Telling users to change their check** (to `XCTestConfigurationFilePath`): the tool must not need project changes, and the problem is invisible until you dig.
  - **Not loading XCTest**: the bundle links it non-weakly, so the app wouldn't start (D18).
  - **Unregistering XCTest's classes**: no runtime API for it, and InjectionNext uses them.
  - **Hiding from everyone but the app's executable**: code InjectionNext recompiles from the app runs from other dylibs and must get the same answer as the app.
- **Consequences.** The common checks behave as under ⌘R. Not covered: `objc_getClassList`/`objc_copyClassList`, `Bundle.allFrameworks`, `dlopen`/`dlsym` checks, or Swift metadata lookups for XCTest types. InjectionNext's own test injection still sees XCTest. Depends on InjectionNext and XCTest loading from the paths hotreload-ios passes (the bundle folder, the platform's Developer folder).


## D38. Clean up on every exit, not only on `q`
**Date:** 2026-12-24 (1.5.1)
- **Context.** Only `q`/Ctrl-C/TERM ran `quit()`, which stops the app and removes the session's files (`prime/<pid>`, `<pid>.console.log`, `<pid>.new-files`). A closed terminal (SIGHUP), an error under `set -e`, or `exit 1` after a start-up crash skipped it: `simctl launch` and `log-filter.pl` kept running, and the files stayed. The prime folder of the machine this was found on had 52 entries from sessions long gone.
- **Decision.** `cleanup()` runs from an EXIT trap: it stops the app (`stop_app`) and removes the session's files, once. `quit()` only prints and exits; HUP joins INT and TERM. At start-up, `clean_stale_sessions` removes `<pid>` and `<pid>.*` entries of the prime folder whose process is gone (sessions killed with SIGKILL, or from before this change).
- **Rejected.**
  - **Cleaning up in each `die`/`exit` path:** easy to miss one, which is how the leftovers came about.
  - **Leaving the app running when the script ends on an error:** a hot-reload app without its watcher looks fine but ignores saves; `q` already stops it, so every end now does.
- **Consequences.** However the script ends, the app stops and nothing is left behind. Subshells don't run the EXIT trap (checked on bash 3.2), so `$(…)` and the process substitutions are unaffected. A SIGKILLed session's files are removed by the next session.

## D39. Cache the build logs' compile commands per session
**Date:** 2026-12-24 (1.5.1)
- **Context.** `frontend_commands` unpacked every `.xcactivitylog` on each call. `wait_for_command` polls it up to 30 times, `explain_no_command` asks twice, and a build three times. On a big project each call takes seconds, so the 15 s wait could take minutes.
- **Decision.** The commands are kept in `prime/<pid>.commands`, keyed by the logs' names, nanosecond mtimes and sizes (`stat -f '%N %Fm %z' | cksum`). A new, removed or rewritten log (including the command archive, D31) invalidates it. `primary_files [usable]` is the one place that extracts `-primary-file` paths (it replaces four copies). `usable` leaves out Compilation Caching commands, as `has_command` did.
- **Rejected.**
  - **Caching in a shell variable:** most callers run in `$(…)` subshells, which can't update the parent's variables.
  - **Keying on the newest log only:** xcodebuild deletes old logs, which must invalidate the cache too.
- **Consequences.** Repeated questions about the same logs cost one `cat`. The cache is a session file, removed by `cleanup` (D38).

## D40. Offline tests, with the script sourceable
**Date:** 2026-12-24 (1.5.1)
- **Context.** There were no tests. Each change was checked by hand or with ad-hoc sourcing, and `log-filter.pl`, the part most exposed to upstream changes, had no fixtures.
- **Decision.** `tests/run.sh` runs offline in about 15 s. It covers syntax, `log-filter.pl` fed sample InjectionNext output (status lines, retry de-duplication, hidden noise, new-file and no-command hand-off, priming), and the script's functions on fake build logs, file lists and folders (compile-command cache, archive, targets, own files, reports, session clean-up, the download and UDID guards, build vs install failure messages). It also builds the helper with `-Werror -Wall`. When sourced, `hotreload-ios.sh` stops before its traps and main `case`. The tests set `HOME` to a temporary folder, so the real cache is never touched.
- **Rejected.**
  - **A test framework (bats, shunit2):** another thing to install; a 20-line harness does the job.
  - **Live tests in the suite:** they need a project, a new simulator and minutes per run; they stay manual (D11).
- **Consequences.** Run `tests/run.sh` before every change. When InjectionNext's wording changes, add its new lines to the `log-filter.pl` cases. Live testing (D11) still covers what needs a simulator.

## D41. Launch arguments and environment for the app
**Date:** 2026-12-24 (1.6.0)
- **Context.** There was no way to launch the app with arguments or variables, as the scheme editor's Arguments tab does under ⌘R. Apps use them for feature flags, a staging server, `-FIRDebugEnabled` or skipping onboarding.
- **Decision.**
  - Everything after `--` becomes the app's launch arguments. Without `--`, `APP_ARGS` (environment, then `.hotreload-ios`) is split into words by Python's `shlex`: quotes group words, nothing is expanded or run. A bare `--` means none, overriding `APP_ARGS`.
  - `-e/--env KEY=VALUE` (repeatable) and `.hotreload-ios` lines `APP_ENV_<KEY>=value` set variables. They are passed with `env SIMCTL_CHILD_KEY=value xcrun simctl launch …`; `--env` comes later, so it wins for the same key. Exported `SIMCTL_CHILD_*` variables already reached the app and still do.
  - Keys must be `[A-Za-z_][A-Za-z0-9_]*`. `DYLD_*`, `INJECTION_*` and `HOTRELOAD_*` are refused, because the script sets them.
  - At start, the arguments are printed, and for variables only their names, since values may be secrets.
- **Rejected.**
  - **Splitting `APP_ARGS` on spaces:** an argument with a space (`-Title "Two words"`) couldn't be given.
  - **`eval` to split:** it would run code from `.hotreload-ios`, which is read as data (no shell code is run).
  - **Letting `--env` override the script's own variables:** a typo in `DYLD_INSERT_LIBRARIES` would silently turn hot reload off.
- **Consequences.** They apply to every launch: the first one, `r`, crash restarts and new-file restarts.

## D42. A start link opened from inside the app
**Date:** 2026-12-24 (1.6.0)
- **Context.** After every restart the app opens on its first screen, so you navigate back by hand. Many apps have deep links that could take you straight there. Keeping the screen across a restart otherwise needs code in the app (an open item).
- **Decision.** `--open-url URL`, `OPEN_URL` or `.hotreload-ios`'s `OPEN_URL=` (it must start with a scheme) is passed to the app as `HOTRELOAD_OPEN_URL`. AutoReload observes `UIApplicationDidBecomeActiveNotification` once, then calls `-[UIApplication openURL:options:completionHandler:]` and prints `🔥 AutoReload: opened …` or `couldn't open …: <why>`. `log-filter.pl` shows those as `🔗 Opened …` or a red `❌ Couldn't open …`. `https` links get `UIApplicationOpenURLOptionUniversalLinksOnly`, so they never go to Safari.
- **Rejected.**
  - **`xcrun simctl openurl` from the script** (built first, timed by an "app is active" line AutoReload printed): iOS 26 shows an "Open in "ShopRx"?" alert for a custom scheme sent this way, so the link waits for a tap on every launch. From inside the app, iOS doesn't ask.
  - **Opening it right after `simctl launch`:** the app may not have its window or router yet, and the link would be lost.
  - **Calling the scene delegate's `scene(_:openURLContexts:)` directly:** `UIOpenURLContext` can't be created with public API, and apps without scenes use another method.
- **Consequences.** The link is opened after every launch. It needs the scheme in the app's `CFBundleURLTypes`; a universal link only works when associated domains do in the Simulator. If the app routes links only after something asynchronous, like a login, it's up to the app whether the link still lands.

## D43. Simulators by name, created when missing
**Date:** 2026-12-24 (1.6.0)
- **Context.** `--sim`/`SIM_ID` took only a UDID. A UDID is different on every Mac, so a shared `.hotreload-ios` couldn't name a simulator, and finding one meant `xcrun simctl list`.
- **Decision.**
  - A value that isn't UDID-shaped is a name. `match_simulator` (Python over `xcrun simctl list -j`) compares it with available iOS simulators, ignoring case and extra spaces. An optional `(iOS x.y)` or `(x.y)` suffix picks the iOS version by prefix. If nothing matches that way, the whole text is tried as a name, so a simulator called `Test (2)` still works.
  - Among several matches: a booted one first, then the newest iOS, then the most recently used. The script says how many matched and how to pick another.
  - When no simulator has the name but a device type does, it creates one with `xcrun simctl create`. The runtime is the newest iOS that lists that device type, or the version given; when two runtimes have the same version, the general one (more device types) wins. The script prints the new UDID and the command to delete it.
  - Otherwise it stops. If the name exists with other iOS versions, it lists them; if not, it suggests up to three close names (`difflib`).
- **Rejected.**
  - **A new `SIMULATOR` key next to `SIM_ID`:** two keys for one setting. `SIM_ID` takes either form.
  - **Asking before creating:** naming a device type in `--sim` is the request, the creation is announced, and the deletion command is printed.
  - **Picking the most recently used among several matches:** it differs from Mac to Mac; the newest iOS is predictable for a team.
- **Consequences.** UDIDs still work unchanged. Unavailable runtimes (for example a runtime whose disk image isn't mounted) and other platforms are skipped.

## D44. A terminal that closes without a SIGHUP stops the session
**Date:** 2026-12-24 (1.6.0)
- **Context.** In a live test, `expect` timed out and exited. The session's terminal closed, but no SIGHUP reached the script. `read -rsn1 -t 1` then failed at once on every call (end of input), and `|| true` hid it. `watch_app` spun at 100% CPU for minutes. When stopped with SIGTERM, the real session also left its `prime/` files behind.
- **Decision.**
  - bash 3.2 returns 1 both for a timeout and for the end of input (bash 4+ returns more than 128 for a timeout), and `-t 0`, `stty` and `/dev/tty` all still work on the hung-up terminal. So `watch_app` tells them apart by time: five failed reads within the same second of `SECONDS` can only be end of input (a timeout takes a second), and it calls `quit`.
  - `quit` ignores errors writing its "Stopping" line.
  - `cleanup` turns off `errexit`, so each of its steps runs even if one fails.
- **Rejected.**
  - **Checking the read status for > 128:** wrong on bash 3.2. The first version did this and quit a second after every launch; the live test caught it.
  - **Checking the terminal (`-t 0`, `stty -g`, `: </dev/tty`):** all three still succeed after the close (measured).
- **Consequences.** `tests/run.sh` drives `watch_app` through `expect` both ways, with a `sleep` standing in for the app. With the terminal closed, the session must stop by itself, stop the app and remove its files. With the terminal open, it must keep running and quit on `q`. Both checks fail against the broken versions (measured).
