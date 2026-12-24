# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`hotreload-ios` is a bash command that hot reloads **any** iOS app in the Simulator using [InjectionNext](https://github.com/johnno1962/InjectionNext). It runs in standalone (InjectionLite) mode and **never modifies the user's project**. It has no package dependency, no build phase and no `.pbxproj` edits. Everything is passed on the command line or through the environment. Keep it that way. Design history and rejected alternatives are in `DECISIONS.md` (D1–D44). Read the relevant entry before changing behaviour.

## Commands

There is no build system. The C/ObjC helper is compiled by the script itself. `tests/run.sh` is the offline test suite (D40).

```bash
./install.sh                      # symlink ~/.local/bin/hotreload-ios → hotreload-ios.sh, then run `setup`
hotreload-ios setup               # download + verify InjectionNext, build AutoReload.dylib
hotreload-ios                     # in an iOS project folder: build, launch, stream filtered logs (r = restart, q = quit)
hotreload-ios launch              # relaunch last build without rebuilding
hotreload-ios -v                  # also show InjectionNext's raw lines (useful when changing log-filter.pl)
hotreload-ios --sim "iPhone 17 Pro" --open-url myapp://cart -e KEY=VALUE -- -AppArg YES   # simulator by name, start link, app env + arguments
hotreload-ios uninstall [--all] [-y]
hotreload-ios version             # version line + installed copy, branch, and whether origin has a newer one (fetches, never pulls)
hotreload-ios --version           # only the version line: tool version, InjectionNext release, git commit

tests/run.sh                      # offline tests (~16 s): syntax, log-filter.pl cases, the script's functions on fake logs and fake simctl data, watch_app via expect, the helper build
bash -n hotreload-ios.sh          # syntax checks only
perl -c log-filter.pl
```

`tests/run.sh` sources `hotreload-ios.sh` (which then stops before its traps and main `case`) with `HOME` set to a temporary folder, so it never touches the real cache, a simulator or a project. Run it before every change, and add a `log-filter.pl` case when InjectionNext's wording changes.

`ensure_helper` rebuilds `AutoReload.dylib` whenever `AutoReload.m`, `NetworkGuard.c`, `XCTestGuard.m` or `Interpose.h` (the shared `DYLD_INTERPOSE` macro) is newer than the dylib, so the next `hotreload-ios setup` or run picks up changes. `-Werror -Wall` is on.

You can test `log-filter.pl` offline by piping captured console lines into it, with `HR_PRIME_DIR`, `HR_BUNDLE_ID`, `HR_PROJECT_DIR` and `HR_NEW_FILES` set as `start_app` sets them.

**Live testing (DECISIONS.md D11):**
- Use a throwaway copy of a project at `~/hotreload-selftest`. Not under `/tmp` (symlinked paths don't match the build log), not under `~/Library`, and not in a hidden folder.
- Use a separate, newly created simulator. Never touch simulators the user already has booted.
- Delete the copy, its DerivedData and the simulator afterwards.
- Use `expect` for key presses (`r`/`q`). To force a crash, send `kill -SEGV` to the app's pid from `xcrun simctl spawn <UDID> launchctl list` (`UIKitApplication:<bundle id>[…`), not `pkill -f`: a `pkill -f` pattern run from `sh -c` matches that shell too.

## Architecture

The pieces only make sense together:

- **`hotreload-ios.sh`** is the whole pipeline.
  - Find the project, pick the scheme and simulator.
  - Take the build configuration from the scheme's Run action unless one was given, and refuse a name the app's project doesn't have (`load_build_settings`, D22). Never fall back to a hard-coded `Debug`: `xcodebuild` doesn't reject an unknown name, it builds the app with the project's default configuration.
  - Build with `xcodebuild`, passing `EMIT_FRONTEND_COMMAND_LINES=YES`, `SWIFT_COMPILATION_MODE=singlefile SWIFT_WHOLE_MODULE_OPTIMIZATION=NO` (InjectionNext can only use a file's `-primary-file` command; a whole-module command has none, D26), `COMPILATION_CACHE_ENABLE_CACHING=NO` (a cached command names no source path, D29) and `OTHER_LDFLAGS=$(inherited) -Xlinker -interposable -Xlinker -no_deduplicate`. Without `-no_deduplicate`, a function the linker merged into another (e.g. a protocol witness identical to its getter) can be bound by name and the app crashes at launch with `Symbol not found` (D24).
  - Make sure every Swift file of every target the build compiles (the app, its frameworks, other projects of the workspace, local Swift packages, development pods; in the project folder but not `Pods/`, or in a `SOURCE_DIRS` folder outside it) is the `-primary-file` of a logged compile command (`own_swift_files`, `check_compile_commands`, D25–D27); modules still compiled whole-module (`-Owholemodule`) are named once instead (`warn_wmo_files`). A framework the app uses (embedded, or imported by a file the build compiles, so static frameworks count: `swift_imports`, D29) that the app's scheme doesn't build gets its own scheme built with the injection flags, at start-up and on a save InjectionNext can't find (`other_scheme_lists`, `scheme_for_target`, `build_other_schemes`, D28). Every fallback for a file with no command prints the root cause and its fix (`explain_no_command`: `Cause:` / `Fix:` / `Now:`, chosen from the file's target, whether the app's build compiles or uses it, its scheme and the matching commands) and saves the facts to `reports/*-nocommand-*.txt` (D30). xcodebuild keeps only the newest 6 build logs, so after every build `archive_commands` keeps each file's newest `-primary-file` command in `Logs/Build/hotreload-ios-commands.xcactivitylog` (dated 2000, so real logs come first); a save with no command for a file of a target the app's build compiles builds without restarting and resaves the file (D31). The targets are the `Target 'X'` names in the newest build log (`built_targets`); their file lists come from `<intermediates>/*.build/*-iphonesimulator/*.build/Objects-normal/*/*.SwiftFileList`, any configuration (a workspace project without the app's configuration builds as Release).
  - Pick the simulator (`ensure_simulator`): `--sim`/`SIM_ID` is a UDID or a name. A name is resolved by `match_simulator` (Python over `simctl list -j`), and a device type with no simulator gets one created (`resolve_simulator_name`, D43).
  - Launch with `env <--env/APP_ENV_* as SIMCTL_CHILD_*> xcrun simctl launch --console-pty … <bundle id> <launch arguments>` (`load_launch_settings`, D41), setting `SIMCTL_CHILD_*` variables:
    - `DYLD_INSERT_LIBRARIES` = iOSInjection bundle binary + `AutoReload.dylib`
    - `INJECTION_DIRECTORIES` = project, DerivedData, the prime folder and `SOURCE_DIRS`: the folders outside the project of modules the build compiles (development pods `:path => '../X'`, local packages next to the project), found by `find_source_dirs` from the file lists (nearest folder with a `.podspec`/`Package.swift`/`.xcodeproj`, D34). `own_paths` is the one filter for "a file you can edit" (project folder minus `Pods/`, plus `SOURCE_DIRS`)
    - `DYLD_FRAMEWORK_PATH` / `DYLD_LIBRARY_PATH` = the folders the frameworks were built in (`built_products_dirs`: build products folder, each pod's subfolder, `PackageFrameworks`), as ⌘R does, so a framework that isn't embedded (or is embedded older) still loads (D24)
    - DYLD fallback framework/library paths, because the bundle links XCTest non-weakly
    - the network-guard variables, and `HOTRELOAD_OPEN_URL` (`OPEN_URL`, D42)
  - The app's console is piped through `tee` (unfiltered copy in `prime/<pid>.console.log`) into `log-filter.pl`.
  - Session files live in `prime/` as `<pid>` and `<pid>.*`. An EXIT trap (`cleanup`) stops the app and removes them however the script ends; `quit` only prints and exits; `clean_stale_sessions` removes dead sessions' files at start-up (D38). Build-log commands are read through `frontend_commands`/`primary_files`, cached per session until a log changes (D39). File lists are read with `parse_list`/`list_files`/`list_has`, reports written with `write_report`.
  - `watch_app` loops on the `r`/`q` keys, restarts after a crash (with a crash-loop guard), and rebuilds/relaunches when the filter reports a new or renamed file through `HR_NEW_FILES`. Five failed key reads within one second mean the terminal is gone, so it quits. bash 3.2's `read -t` returns 1 for a timeout too, so don't test the status for > 128 (D44).
  - Every stop the script didn't ask for goes through `diagnose_stop` (D23): `launchctl list` in the simulator, SpringBoard's `Process exited` / runningboardd's `termination reported by launchd` lines from `simctl spawn log show`, the `.ips` crash report (parsed by `crash_report`), and the console copy. It prints a `Why:` block and saves `~/Library/Caches/InjectionNext-cli/reports/*.txt`. Like `log-filter.pl`, it depends on Apple's exact log wording.
  - Settings priority: flags > env vars > `.hotreload-ios` file in the project (KEY=VALUE) > auto-detection.
- **InjectionNext is downloaded, never vendored.**
  - It's cached in `~/Library/Caches/InjectionNext-cli/<version>/`.
  - It's only ever downloaded into the cache, unpacked into a temporary folder first; `/Applications/InjectionNext.app` is used only if it has the iOSInjection bundle.
  - `PINNED_VERSION` (2.0.2RC6) is the audited release. `known_zip_sha256` and `known_binary_sha256` hold its hashes, and `KNOWN_BINARY_COUNT` must match the number of Mach-O files `injection_binaries` finds.
  - Any other copy (a different `INJECTION_VERSION`, or `/Applications/InjectionNext.app`) must pass `codesign --verify --deep --strict` with Team ID `9V5A8WE85E` and an `nm -u` check for network APIs.
  - **When bumping the version:** download it, re-audit, update the pin and both hash tables, then re-check `log-filter.pl` against the new log lines.
- **`log-filter.pl`** turns InjectionNext's multi-line output into one status line per save. It is tightly coupled to InjectionNext's exact log strings (all prefixed `🔥 `). It:
  - writes a throwaway "prime" file once the `Watching for source changes under` line appears, because InjectionLite ignores the first FS event after launch;
  - de-duplicates InjectionLite's retry of a failed compile;
  - matches `🔥 AutoReload:` lines before the generic `🔥 ` handler;
  - resolves a bare file name (`[Foo.swift] Recompiling`) to a full path for the new-file restart;
  - hands `⚠️ Could not locate command for <path>` to the same restart (once per file), which the script does once per file until `r` (`REBUILT_FOR`, D25).

  Upstream log wording changes break this file first.
- **`AutoReload.m` + `NetworkGuard.c` + `XCTestGuard.m`** are compiled together into one simulator dylib that is injected next to InjectionNext. It is never part of the app.
  - With `HOTRELOAD_OPEN_URL` set, AutoReload opens it from inside the app when the app is first active (`openURL:`; https only as a universal link). It doesn't use `simctl openurl`, which makes iOS ask "Open in …?" (D42).
  - AutoReload listens for `INJECTION_BUNDLE_NOTIFICATION`. It resets `disposeBag` through Swift ABI symbols (RxSwift, D7), gives every view property with an initial value a new instance by calling its Swift property initializer (`…Cvpfi` / `…CSgvpfi`, matched by demangled name, newest image first: `ARRefreshViewProperties`, D33), and rebuilds the visible UIKit screen, leaving SwiftUI screens alone. When the screen's root view is a `UITableView`/`UICollectionView` (a `UITableViewController`/`UICollectionViewController`), its subviews are the cells: they're kept and the list gets `reloadData` instead (D35).
  - XCTestGuard interposes `NSClassFromString`/`objc_getClass`/`objc_lookUpClass` so `XCT…`/`XCUI…` classes (XCTest is loaded because the InjectionNext bundle links it) look absent to the app, and a `NSClassFromString("XCTestCase")` unit-test check answers no, as under ⌘R; only InjectionNext's bundle and Xcode's XCTest libraries see them. Turn it off with `HOTRELOAD_HIDE_XCTEST=0` (D37).
  - NetworkGuard uses dyld `__interpose`. For callers whose return address is inside the iOSInjection bundle directory, it allows loopback/Unix sockets only. App code is untouched. Turn it off with `HOTRELOAD_NETWORK_GUARD=0`.
- **InjectionNext.app must not be running.** If it is, the bundle connects to it on port 8887 instead of running standalone. `check_injection_app_not_running` warns about this.

## Conventions

- **Documentation:**
  - Every behaviour change gets a dated entry in `PROGRESS.md`, including what was tested, with results.
  - A design choice gets a new `D<n>` entry in `DECISIONS.md` (context, decision, rejected alternatives, consequences).
  - User-facing behaviour is documented in `HOT_RELOAD.md`, the full guide. `README.md` is the short overview.
  - Keep all four consistent with the script.
- **Versioning (D19):** `TOOL_VERSION` at the top of `hotreload-ios.sh` is the only place the version lives. Use semver: major = a command/option/env var/`.hotreload-ios` key removed or changed, minor = new feature or newly pinned InjectionNext release, patch = fix. Bump it with each released change and name the version in its `PROGRESS.md` entry.
- The script runs under `set -euo pipefail`. Inside loops, use `if …; then …; fi` rather than `[[ … ]] && …`, so a false test doesn't abort the script.
- Supported setup: Apple Silicon (Intel only gets a warning), Xcode 16.3+ (27.x tested).
