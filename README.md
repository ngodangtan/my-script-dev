# hotreload-ios

Hot reload **any iOS app** in the Simulator with [InjectionNext](https://github.com/johnno1962/InjectionNext),
**without adding anything to the project**: no package, no code, no build-setting changes.
One command, run from the project folder.

## Install

```bash
~/Developer/hotreload-ios/install.sh
```

This links `~/.local/bin/hotreload-ios` to this folder (which must be on your `PATH`), downloads
InjectionNext 2.0.2RC6 to `~/Library/Caches/InjectionNext-cli/` and builds the helper.
You don't need to open InjectionNext.app or launch Xcode from it; keep it closed while you use this command.

## Use

```bash
cd ~/path/to/MyApp        # any folder containing a .xcodeproj or .xcworkspace (or a subfolder)
hotreload-ios
```

```
▸ Project: MyApp.xcodeproj · scheme MyApp (Debug) · target MyApp · com.example.MyApp
▸ Launching with hot reload…   Keys: r = restart app · q = quit
🔥 Hot reload ready: save a .swift file to inject.
🔥 Injected HomeViewController.swift in 0.6s · reloaded HomeViewController
```

Edit any `.swift` file of the app and save. The visible screen rebuilds with the new code, and the
terminal prints one line per save: `🔥 Injected …` or a red `❌ … compile error` with the compiler message.
Your first save after a launch works too. Your app's `print`, `debugPrint` and `NSLog` output appears in the
same terminal.

| Key | Action |
|---|---|
| `r` | Restart: rebuild only the changed files, reinstall, relaunch. Use it for changes that can't be hot reloaded, such as new stored properties, initial values or cell `init`. |
| `q` / Ctrl-C | Stop the app and the command |

When you save a **new or renamed** `.swift` file, the app is rebuilt and relaunched by itself (`AUTO_RESTART=0` turns that off). If the app crashes, it's rebuilt and relaunched automatically. If it crashes again within 10 s of launching, the command stops retrying and waits for you to fix the code and press `r`. Whenever the app stops on its own, the command says why (crash signal and the line it crashed on, `exit()`, killed, or a launch that failed) and saves a full report under `~/Library/Caches/InjectionNext-cli/reports/`.

Options: `--project PATH`, `--scheme NAME`, `--sim NAME|UDID` (e.g. `"iPhone 17 Pro"`; a missing one is created), `--configuration NAME` (default: the one the scheme runs with), `--verbose` (raw InjectionNext lines); see `hotreload-ios --help`.

What the app is launched with: `-- ARGS` (launch arguments), `-e KEY=VALUE` (environment), `--open-url myapp://cart` (opened in the app after every launch, so a restart goes back to that screen).
`hotreload-ios --version` prints the tool's version, e.g. `hotreload-ios 1.0.0 (InjectionNext 2.0.2RC6, commit e3aeccd)`; include it when you report a problem. `hotreload-ios version` also says where the command is installed and whether GitHub has a newer version (and the `git pull` to get it).
Per-project defaults can go in a `.hotreload-ios` file (`SCHEME=…`, `CONTAINER=…`, `SIM_ID=…`, `VERBOSE=1`, `AUTO_RESTART=0`, `OPEN_URL=…`, `APP_ARGS=…`, `APP_ENV_<KEY>=…`).
With several app schemes it asks which one (pod, test and framework schemes are hidden); to always use one, put `SCHEME=MyApp-Dev` in `.hotreload-ios` (details: [HOT_RELOAD.md → Projects with several schemes](HOT_RELOAD.md#projects-with-several-schemes)).

> Don't build or run from Xcode (⌘R) while hot reloading. Only this command's build has
> the injection settings, and only its launch loads InjectionNext.

## Security

InjectionNext runs inside your app, so hotreload-ios checks it twice. Before each launch, its files must match
the published release's SHA-256 (or carry its author's Apple signature). While the app runs, a guard stops
InjectionNext's code from connecting anywhere except this Mac (`🛡 Blocked InjectionNext: …`). Details:
[HOT_RELOAD.md → Security](HOT_RELOAD.md#security-injectionnext-cant-send-data-off-this-mac).

## Works with
- `.xcodeproj` and `.xcworkspace` (CocoaPods / SPM). The app target is found from the scheme.
- **Development pods and local packages next to the project** (`pod 'X', :path => '../X'`): their files hot reload too; their folders are watched along with the project folder.
- **UIKit** screens are rebuilt after each save.
- **RxSwift** projects: a screen's `disposeBag` is reset, so old bindings stop.
- **SwiftUI** screens are left alone, because rebuilding them would blank them. Press `r`, or use the `Inject` package for live SwiftUI reloads.

## Files

| File | What it is |
|---|---|
| [`hotreload-ios.sh`](hotreload-ios.sh) | The command: project/scheme detection, simulator selection, build, launch, `r`/`q` keys, crash watch |
| [`log-filter.pl`](log-filter.pl) | Filters the app's output: your lines pass through, InjectionNext's become one status line per save; also makes InjectionNext's ignored first change so your first save works |
| [`XCTestGuard.m`](XCTestGuard.m) | Built into the helper: hides XCTest (which InjectionNext loads) from your app, so a "running unit tests?" check answers no, as under ⌘R. |
| [`NetworkGuard.c`](NetworkGuard.c) | Built into the helper: InjectionNext's code may only connect to this Mac; anything else is blocked and printed. Your app's networking is untouched. |
| [`Interpose.h`](Interpose.h) | The `DYLD_INTERPOSE` macro the two guards share |
| [`AutoReload.m`](AutoReload.m) | Helper loaded next to InjectionNext. After each injection it resets `disposeBag` (RxSwift), recreates the screen's view properties and rebuilds the visible UIKit screen. It's compiled by the command and never part of your app. |
| [`install.sh`](install.sh) | Installs the `hotreload-ios` command (`--uninstall` = `hotreload-ios uninstall`) |
| [`tests/run.sh`](tests/run.sh) | Offline tests: syntax, `log-filter.pl` on sample InjectionNext output, the script's functions on fake build logs and file lists, the helper build. No simulator, build or download. |
| [`HOT_RELOAD.md`](HOT_RELOAD.md) | **Full user guide**: options, what can and can't be hot reloaded, how it works, troubleshooting |
| [`PROGRESS.md`](PROGRESS.md) | Progress log: what was built, how it was tested, known limitations, open items |
| [`DECISIONS.md`](DECISIONS.md) | Decision log: why it works this way and which alternatives were rejected |

## Requirements

- Apple Silicon Mac, Xcode 16.3+ with an iPhone simulator (tested with Xcode 27.2; Xcode 26 expected to work, see [HOT_RELOAD.md → Xcode versions](HOT_RELOAD.md#xcode-versions))
- The project in a normal folder (not under `~/Library`, `/tmp` or a hidden folder)

## Remove

When you no longer need it:

```bash
hotreload-ios uninstall         # remove the command + downloaded InjectionNext (keeps the tool folder)
hotreload-ios uninstall --all   # also delete ~/Developer/hotreload-ios
```

It shows what it will remove and asks first (`--yes` skips the question). If `hotreload-ios` is still running in another terminal, it stops it first. Details: [HOT_RELOAD.md → Removing it](HOT_RELOAD.md#8-removing-it).
