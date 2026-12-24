# Hot Reload Guide (InjectionNext)

This guide shows how to run **any iOS app project** in the Simulator with live code reloading,
using the `hotreload-ios` command. Examples use the ShopRx sample app (UIKit + RxSwift).
You edit a `.swift` file, save it, and a few seconds later the running app shows the change. You don't rebuild or relaunch, and you lose no navigation state.

It uses [InjectionNext](https://github.com/johnno1962/InjectionNext) **without adding anything to the Xcode project**:
- no Swift package (not even InjectionNext's own)
- no `Bundle(path:).load()` line in the code
- no changes to build settings or the scheme

A single command does all of it. It lives in `~/Developer/hotreload-ios`, outside your projects.

---

## 1. Requirements

| Requirement | Notes |
|---|---|
| Mac with **Apple Silicon** | Only tested on Apple Silicon (see [Xcode versions](#xcode-versions) for Intel) |
| Xcode **16.3 or later** | Tested with Xcode 27.2. Xcode 26 is expected to work (see below) |
| An iPhone simulator | Install one in Xcode › Settings › Components if `xcrun simctl list devices available` shows none |
| Internet (first run only) | The script downloads the InjectionNext release (about 13 MB) once |
| `xcbeautify` *(optional)* | `brew install xcbeautify` gives shorter build output |

You do **not** need to install or open InjectionNext.app yourself, or launch Xcode from it. Keep it **closed** while you
use this command: if it's running, your app connects to it instead (the script warns you).

### Xcode versions

| Xcode | Status | Notes |
|---|---|---|
| **27.x** | ✅ Tested (27.2) | Simulators are shown in `DeviceHub.app`, which the script opens when it boots a simulator |
| **26.x** | ✅ Expected to work, not run here | InjectionNext 2.0.2RC6's injection bundle is built with Xcode 26.2. The script opens `Simulator.app` (Xcode 26 has no DeviceHub), and that fallback was checked with a simulated Xcode 26 layout. |
| 16.3 – 16.x | Should work | Same build settings. `EMIT_FRONTEND_COMMAND_LINES` is needed from 16.3 on. |
| Older than 16 | ❌ | The project format (`objectVersion 77`) needs Xcode 16+ |

**Intel Macs** (Xcode 26 still runs on them): hotreload-ios is only tested on Apple Silicon, and the script
prints a warning on Intel. If saves aren't injected there, open InjectionNext.app
(`~/Library/Caches/InjectionNext-cli/2.0.2RC6/InjectionNext.app`) and pick the project folder with its
"…or Watch Project" menu item. This path hasn't been tested.

If you have several Xcode versions, choose one with `sudo xcode-select -s /Applications/Xcode-26.app`,
or for a single run with `DEVELOPER_DIR=/Applications/Xcode-26.app/Contents/Developer hotreload-ios`.

---

## 2. Install and quick start

Install once:

```bash
~/Developer/hotreload-ios/install.sh      # creates ~/.local/bin/hotreload-ios, downloads InjectionNext
```

Then, in **any** iOS project folder (or a subfolder of it):

```bash
cd ~/path/to/MyApp
hotreload-ios
```

The command:
1. Finds the project. It looks for a `.xcworkspace` first (e.g. CocoaPods), then a `.xcodeproj`, in the current folder or a parent folder.
2. Finds the app scheme, the build configuration that scheme runs with, the app target and its bundle ID. If there are several schemes, it asks.
3. Picks the simulator that's open. If several are open, it asks.
4. Builds the app with the injection settings, installs it and launches it with hot reload on.

```
▸ Project: ShopRx.xcodeproj · scheme ShopRx (Debug) · target ShopRx · com.example.ShopRx
```

When you see this line, it's ready:

```
🔥 Hot reload ready: save a .swift file to inject.
```

Leave the terminal open, then:

1. Open any Swift file of your app, e.g. ShopRx's `ShopRx/Scenes/Home/HomeViewController.swift`.
2. Change something visible, for example:
   ```swift
   collectionView.backgroundColor = .systemMint.withAlphaComponent(0.3)
   ```
3. Save (⌘S).

The terminal shows one line per save, with the time from saving to done:

```
🔥 Injected HomeViewController.swift in 0.6s · reloaded HomeViewController (Rx bindings reset)
```

The screen flashes yellow briefly and shows your change. Your first save after a launch
works too (see [What the terminal shows](#what-the-terminal-shows)).

While it runs, press **`r`** to restart the app or **`q`** (or Ctrl-C) to stop. See
[Keys while it runs](#keys-while-it-runs).

### What the terminal shows

- **Your app's output:** `print`, `debugPrint` and `NSLog` lines appear as they happen. `Logger` / `os_log`
  messages don't (they go to the unified log, not to stdout).
- **One status line per save,** instead of InjectionNext's step-by-step lines:

  | Line | Meaning |
  |---|---|
  | `🔥 Injected X.swift in 0.6s · reloaded HomeViewController` | Done. The time is from your save to the screen reload. |
  | `❌ X.swift: compile error, not injected. Fix it and save again.` (red, followed by the compiler message) | The app keeps running the old code. Fix the error and save. InjectionNext tries each failed compile twice; you see it once. |
  | `▸ No compile command yet for X.swift (new or renamed, or last built by ⌘R). Rebuilding and restarting…` | InjectionNext found no compile command for the file, so the script rebuilds once for you (see "New and renamed files" below). |
  | `▸ No compile command for X.swift in the build logs (…). Building MyApp without restarting, then hot reloading…` | The file is in a target the app's build compiles, but no log has its command (e.g. it was last compiled by ⌘R). The app keeps running; the change is injected after the build. |
  | `✗ X.swift isn't compiled by scheme MyApp…` | The rebuild didn't compile the file (e.g. a test file). Saving it again only prints this line. |
  | `✗ X.swift is in OtherApp, a different app from the one running (MyApp)…` | The file isn't part of the running app (another app of the workspace, a test target, an unused framework). Nothing is rebuilt; `Fix:` names the scheme to run to hot reload that app. |
  | `✗ X.swift still has no compile command InjectionNext can use after a rebuild…` | One rebuild didn't help. Press `r` to see the change. |
  | `Cause: …` `Fix: …` `Now: …` (after any of the lines above) | Why InjectionNext has no command for the file (e.g. no scheme builds its framework, the target is compiled whole-module, the build logs were deleted), what fixes it, and what the script does now. The `Details:` file under `~/Library/Caches/InjectionNext-cli/reports/` has the facts behind it: the file lists, the targets in the app's build and the matching compile commands. Send it when you ask for help. |
  | `✗ MyKit still compile whole-module (SWIFT_OPTIMIZATION_LEVEL = -Owholemodule…` | That target's files can't be hot reloaded; press `r` after saving one. See section 7. |
  | `🔥 AutoReload: X is a SwiftUI screen; …` | See "SwiftUI screens" in section 5. |

  Other InjectionNext warnings are still shown (yellow), and errors in red.
- **Hidden:** InjectionNext's routine lines (`🔄 [X.swift] Recompiling`, `⚡ Compiled in …`, `✅ Hot reload complete`,
  the full compile command after an error), and messages that are noise or wrong here: "add build setting
  EMIT_FRONTEND_COMMAND_LINES" and "-interposable" (the script passes both on the command line), "implemented in
  both" while a change loads, and "Could not connect" / "Unable to connect to app, running standalone". To see
  everything, run `hotreload-ios --verbose` (or put `VERBOSE=1` in `.hotreload-ios`); the status lines still appear.

**Your first save works.** InjectionNext ignores the first file change after each launch, because it uses that
change to find the build log. The script makes that first change for you: as soon as InjectionNext is ready
it writes a throwaway `hotreload-ios-prime.swift` into a private folder (`~/Library/Caches/InjectionNext-cli/prime/<pid>`)
that only this session watches, then prints `🔥 Hot reload ready`. This repeats after every launch, `r`
and automatic restart. The folder is removed when you quit.

**New and renamed files, and files of your frameworks.** InjectionNext can only recompile a file whose compile
command is in a build log, so a new or renamed `.swift` file can't be injected, nor can a file of one of your
frameworks or modules that was last built by Xcode (⌘R builds log no compile commands). At start-up the script
makes sure every Swift file of every target the build compiles (the app, its frameworks, frameworks of other
projects in the workspace, local Swift packages, development pods; inside the project folder but not under
`Pods/`, or in a development pod or package outside it, see below) has one,
recompiling the ones that don't. For anything still missing, when you save
it the script rebuilds and relaunches the app by itself (`▸ No compile command yet for X.swift … Rebuilding and
restarting…`); the app then runs with the change, and later saves to it inject as usual. If the rebuild doesn't
compile the file (a test file, or a file in no target), or a second save still finds no command, the script says
so and doesn't restart for that file again; press `r` once you've fixed it. A new file in a development pod
only joins the build after `pod install` (CocoaPods lists a pod's files then), and the message says so. Other
files outside the project folder only get a message. Deleting a file doesn't trigger anything: press `r`. To press `r` yourself
instead, set `AUTO_RESTART=0` (environment or `.hotreload-ios`); you then get the old
`❌ X.swift isn't in the last build … Press r` line.

**Development pods and packages outside the project folder.** A development pod (`pod 'LoginKit', :path =>
'../LoginKit'`), a local Swift package or another project of the workspace often sits next to the project folder
instead of inside it. InjectionNext only sees saves in the folders it watches, so after each build the script adds
the folder of each such module the build compiles: the nearest folder above its files with a `.podspec`,
`Package.swift` or `.xcodeproj` (`../LoginKit`), or else the folder that holds its files. It says so at launch:

```
▸ Also watching (outside the project folder): ~/Desktop/App/LoginKit, ~/Desktop/App/ShopKit
```

Remote packages (checked out in DerivedData), pods under `Pods/` and generated files aren't watched, nor is a
folder that contains the project folder or your home folder. A development pod inside the project folder
(e.g. `LocalPods/X`) is already covered by the project folder.

---

## 3. Commands

```bash
hotreload-ios                 # (default "run") build + install + launch with hot reload
hotreload-ios launch          # reinstall + relaunch the last build, no rebuild
hotreload-ios setup           # only download InjectionNext and build the helper
hotreload-ios uninstall       # remove the command and the download (see "Removing it")
hotreload-ios version         # version, where the command is installed, and whether GitHub has a newer one
hotreload-ios --version       # only the version line: version, InjectionNext release, git commit
hotreload-ios --help          # all options
```

| Option | Purpose |
|---|---|
| `-p, --project PATH` | Project folder, `.xcodeproj` or `.xcworkspace` (default: current folder or a parent) |
| `-s, --scheme NAME` | Scheme to build (default: the only scheme, or ask) |
| `--sim NAME` or `--sim UDID` | Simulator to run on, by name (`"iPhone 17 Pro"`, or `"iPhone 17 Pro (iOS 26.5)"` for one iOS version) or UDID. Default: the open one, or ask. See [Which simulator it runs on](#which-simulator-it-runs-on) |
| `--open-url URL` | Open this link in the app each time it has launched, e.g. `myapp://cart`. See [Launch arguments, environment and a start link](#launch-arguments-environment-and-a-start-link) |
| `-e, --env KEY=VALUE` | Set an environment variable in the app (repeat for more) |
| `-- ARGS…` | Everything after `--` becomes the app's launch arguments, e.g. `hotreload-ios -- -FeatureX YES` |
| `-c, --configuration NAME` | Build configuration (default: the one the scheme's Run action uses, see [Build configuration](#build-configuration)) |
| `-v, --verbose` | Also show InjectionNext's raw log lines (see [What the terminal shows](#what-the-terminal-shows)) |

### Which version you have, and updating it

`hotreload-ios version` says which copy of the tool runs and whether the GitHub repository it was cloned from has a newer one on the same branch:

```
hotreload-ios 1.3.0 (InjectionNext 2.0.2RC6, commit 1a2b3c4)
  Command:   ~/.local/bin/hotreload-ios → ~/Developer/hotreload-ios/hotreload-ios.sh
  Running:   ~/Developer/hotreload-ios/hotreload-ios.sh
  Branch:    main (tracks origin/main)
  Checking:  https://github.com/…/my-script-dev.git …
  Updates:   ⬆️ origin/main has 1.3.2 (4 newer commit(s)). Update with:
               git -C ~/Developer/hotreload-ios pull
```

| `Updates:` line | Meaning |
|---|---|
| `✓ up to date with origin/<branch> (1.3.0)` | Nothing newer on GitHub |
| `⬆️ origin/<branch> has X (N newer commit(s))` | Run the `git pull` it prints. Nothing else is needed: InjectionNext stays the pinned release and the helper is rebuilt by itself |
| `N commit(s) here aren't on origin/<branch> yet` | This clone has commits that weren't pushed |
| `⚠️ this clone and origin/<branch> have both changed` | Merge or reset by hand |
| `branch X isn't on origin (not pushed)` | The branch only exists in this clone |
| `⚠️ couldn't reach origin` | No network or no access; it compares with what was fetched last, if anything |

On a branch other than `main`, a last line says which version `origin/main` has. The check fetches from `origin` (at most 15 s, never asks for a password) and never changes your files. `--version` (`-V`) prints only the first line, without the check. A copy that isn't a git clone (a downloaded zip) can't be checked.

### Per-project defaults: `.hotreload-ios`

To skip the questions for a project, put a `.hotreload-ios` file in its folder. It's plain
`KEY=VALUE` lines, it's never run as code, and the Xcode project isn't touched:

```
SCHEME=MyApp
CONTAINER=MyApp.xcworkspace
SIM_ID=iPhone 17 Pro
CONFIGURATION=Debug-Staging
VERBOSE=1
AUTO_RESTART=0
OPEN_URL=myapp://cart
APP_ARGS=-FeatureX YES -Title "Two words"
APP_ENV_API_URL=https://staging.example.com
```

`SIM_ID` takes a simulator's name or its UDID; a name works for everyone in the team. `APP_ARGS` is split
into words like a shell does (quotes group words, nothing is expanded). Each `APP_ENV_<KEY>` line sets `<KEY>`
in the app.

Priority: command-line options, then environment variables (`SCHEME`, `SIM_ID`, `CONFIGURATION`, `OPEN_URL`,
`APP_ARGS`), then `.hotreload-ios`, then auto-detection. Words after `--` replace `APP_ARGS`; `--env`
variables are added to the `APP_ENV_*` ones, and replace one with the same name. After you answer a
question, the script prints the line to add.

### Projects with several schemes

If the project has more than one app scheme and none is set, the command asks:

```
▸ Showing app schemes only; 9 other schemes (pods, tests, frameworks) hidden. Use --scheme NAME for one of those.
▸ Which scheme should be built?
   1) MyApp
   2) MyApp-Dev
   3) MyApp-Staging
   Choose [1]: 2
▸ Tip: add SCHEME=MyApp-Dev to /path/MyApp/.hotreload-ios to skip this question.
```

- Only app schemes are listed: schemes whose `.xcscheme` file runs an `.app`. In a CocoaPods
  workspace this hides every pod's scheme (`Alamofire`, `RxSwift`, …) and `Pods-*`, and test and
  framework schemes are hidden too.
- Schemes Xcode generates on the fly (no `.xcscheme` file, "Autocreate schemes") are listed only
  when there is no app scheme with a file. If nothing would be left, every scheme is listed.
- The scheme named like the project comes first and is the default.
- To always use one scheme, save it once: `echo 'SCHEME=MyApp-Dev' > .hotreload-ios`.
- To use a different scheme for one run: `hotreload-ios --scheme MyApp-Staging`.
- The name must match exactly. `xcodebuild -list` in the project folder shows them.
- A scheme that doesn't build an app (framework, tests, `Pods-*`) is refused with `Scheme X does not build an app`.
- Without a terminal to ask in (run from another script), it takes the first app scheme in the list
  and prints `Several schemes; using X (use --scheme to choose)`. Set the scheme explicitly there.
- If your environments are build configurations in one scheme rather than separate schemes,
  choose the configuration too (see [Build configuration](#build-configuration)).
- If the folder has several `.xcodeproj` / `.xcworkspace` files, it asks for that first
  (`CONTAINER=MyApp.xcworkspace` saves the answer).

Example setup for a project with many schemes:

```bash
cd ~/path/to/MyApp
echo 'SCHEME=MyApp-Dev' > .hotreload-ios
hotreload-ios
```

### Build configuration

By default the app is built with the configuration the scheme's **Run** action uses (Xcode: Edit
Scheme › Run › Build Configuration), the same one Xcode's Run button builds. The first line shows it:

```
▸ Project: MyApp.xcodeproj · scheme MyApp-SIT (Debug-SIT) · target MyApp · com.example.MyApp.sit
```

- So a project with one scheme per environment (`MyApp-SIT` → `Debug-SIT`, `MyApp-UAT` → `Debug-UAT`)
  needs no configuration setting; choosing the scheme is enough. The project doesn't need a
  configuration called `Debug`.
- To build another one: `--configuration Debug-UAT`, `CONFIGURATION=Debug-UAT`, or a
  `CONFIGURATION=` line in `.hotreload-ios`.
- The name must match one of the project's configurations exactly. Otherwise the command stops
  before building and lists them:

  ```
  ✗ No build configuration named 'Debug' in MyApp.xcodeproj.
    Available: Debug-SIT, Release-SIT, Debug-UAT, Release-UAT, Debug-PROD, Release-PROD
  ```
- Hot reload needs a debug-style (unoptimized) configuration. Release builds can't be injected.

### Keys while it runs

```
▸ Hot reload on. Save a .swift file to inject.   Keys: r = restart app · q = quit
```

| Key | What happens |
|---|---|
| **`r`** | **Restart.** Stops the app, rebuilds **only the files you changed** (usually a few seconds), reinstalls and relaunches it with hot reload on. Use it for changes that can't be hot reloaded (see section 5). |
| **`q`** or Ctrl-C | Stops the app and the script. Closing the terminal window does the same, and so does the script ending on an error: the app never keeps running without it, and its temporary files are removed. |

You don't need to press Enter.

**Automatic restart.** If the app stops on its own, for example because injected code crashed after you added a stored property, the script says why (see below), then rebuilds and relaunches it:

```
✗ The app stopped 42s after launching.
   Why:          The app crashed (SIGSEGV).
   …
✗ Restarting…
```

**Crash-loop guard.** If the app stops within 10 seconds of launching, it's probably crashing on start-up, so the script **doesn't** restart it again:

```
✗ The app stopped within 10s of launching, so it isn't restarted automatically (to avoid a crash loop).
✗ Fix the cause above, save, then press r.
```

**Why the app stopped.** Whenever the app stops without you pressing `r` or `q`, the script prints why and saves a report with the details:

```
✗ The app stopped 2s after launching.
   Waiting for the crash report (the Simulator takes about 10 s to write it)…
   Why:          The app crashed (SIGTRAP).
                 A Swift runtime error (fatalError, force-unwrapping nil, index out of range, …) or a trap.
   Message:      MyApp/AppDelegate.swift:19: Fatal error: missing configuration
   Crashed in:   MyApp.debug.dylib · AppDelegate.application(_:didFinishLaunchingWithOptions:) + 1396 (AppDelegate.swift:19)
   Crash report: ~/Library/Logs/DiagnosticReports/MyApp-2026-12-10-202911.ips
   Details:      ~/Library/Caches/InjectionNext-cli/reports/2026-12-10-202912-com.example.MyApp.txt
```

The `Why:` line is one of these:

| `Why:` | Meaning |
|---|---|
| `The app crashed (SIGSEGV / SIGTRAP / SIGABRT …)` | A real crash. `Crashed in:` is the innermost frame in your code (or in hot reload's: then the message says so). The script waits up to 20 s for the crash report only when it won't restart the app anyway. |
| `The app quit by itself (exit code N)` | Something called `exit()`. No crash report. Some apps, or security SDKs in them, do this when they find injected libraries (`DYLD_INSERT_LIBRARIES`) or XCTest loaded. Hot reload needs both. |
| `The app was killed (SIGKILL)` | By the system or another process. No crash report. |
| `The app was stopped by a signal from another process (SIGTERM …)` | Not a crash. Killing `simctl`, for example, passes SIGTERM on to the app. |
| `The app was terminated from outside` | `simctl terminate`, Xcode, or swiped away in the app switcher. |
| `The system killed the app because it was unresponsive…` / `…for using too much memory` | Watchdog / memory limit. |
| `simctl couldn't launch the app (exit status N)` | The app never started. `simctl said:` shows simctl's error. Right after an install, a big app may still be registering in the Simulator: press **`r`** to try again. |
| `The app is still running (pid N)` | Only `simctl`, which streams the app's output, ended. Press **`r`**. |

The report (`Details:`) adds the tool, Xcode, macOS and simulator versions, the Simulator log lines on how the app ended, the crash report's crashed thread, the last 200 lines of the app's console **unfiltered** (including InjectionNext's lines that are normally hidden) and the app's errors and faults from the Simulator log. The newest 20 reports are kept. Attach the report when you ask for help.

**Build errors.** If a restart's build fails, the errors are shown and the script keeps running. Fix the code, save, and press `r` again.

After a restart the app opens on its first screen. If the app has deep links, set `OPEN_URL` (or `--open-url`) to the screen you're working on, and every launch goes straight back to it; see [Launch arguments, environment and a start link](#launch-arguments-environment-and-a-start-link).

### Options (environment variables)

| Variable | Default | Purpose |
|---|---|---|
| `SIM_ID` | the simulator that's open (see below) | Run on this simulator, given by name (`iPhone 17 Pro`) or UDID, instead of picking one automatically |
| `OPEN_URL` | unset | Link opened in the app after each launch (see [below](#launch-arguments-environment-and-a-start-link)) |
| `APP_ARGS` | unset | The app's launch arguments, split like a shell does; words after `--` replace them |
| `SIMCTL_CHILD_<KEY>` | unset | Exported in your shell, reaches the app as `<KEY>` (that's how `simctl` passes variables); `--env` and `APP_ENV_<KEY>` do the same per run or per project |
| `CONFIGURATION` | the one the scheme's Run action uses | Build configuration. It must exist in the project and be a debug-style one (see [Build configuration](#build-configuration)) |
| `INJECTION_APP` | `/Applications/InjectionNext.app` if present, otherwise the cached download | Use a specific InjectionNext.app |
| `INJECTION_VERSION` | `2.0.2RC6` | Release to download (other releases are checked by signature, see section 6) |
| `AUTO_RESTART` | `1` | `0` stops the automatic rebuild + relaunch when you save a new or renamed file (see [What the terminal shows](#what-the-terminal-shows)) |
| `CRASH_WINDOW` | `10` | Seconds after launch during which a stop counts as a start-up crash (not restarted automatically) |
| `HOTRELOAD_NETWORK_GUARD` | `1` | `0` turns off the network guard (see section 6, "Security"); for troubleshooting only |
| `HOTRELOAD_HIDE_XCTEST` | `1` | `0` lets the app see XCTest's classes, which InjectionNext loads (see section 7, Troubleshooting) |
| `HOTRELOAD_SKIP_VERIFY` | unset | `1` skips the check of InjectionNext's files before launch; only for a copy you trust |

### Which simulator it runs on

The script finds the simulator that's open by itself, so you usually don't set anything:

| Simulators open | What the script does |
|---|---|
| **One** | Uses it. |
| **Several** | Asks which one, newest first; press Enter to take the first one. If it can't ask (no terminal), it uses the one you used most recently. |
| **None** | Boots the iPhone simulator you used most recently and opens its window (DeviceHub in Xcode 27+, Simulator.app in older Xcode). |

```
▸ Several simulators are open. Which one should the app run on?
   1) iPhone 17 (iOS 27.2)
   2) iPhone 17 Pro (iOS 26.5)
   Choose [1]:
```

To skip the question, or to use a simulator that isn't open, name it with `--sim` (or `SIM_ID`, also in `.hotreload-ios`):

```bash
hotreload-ios --sim "iPhone 17 Pro"              # the newest iOS that has one (a booted one first)
hotreload-ios --sim "iPhone 17 Pro (iOS 26.5)"   # that iOS version; "(26.5)" works too
hotreload-ios --sim C9B3DC7C-296D-4F2A-B4EC-C52B9A2B150B   # a UDID still works
```

Case and extra spaces don't matter. When several simulators have the name, the script says which it took and how to pick another.

| The name is… | What the script does |
|---|---|
| A simulator you have | Uses it (booting it if needed). |
| A device type with no simulator yet (e.g. `iPhone 14 Pro`) | Creates one on the newest iOS that supports it (or the version you named), says so, and prints the command to delete it later: `▸ Created simulator iPhone 14 Pro (iOS 26.5) (…). Delete it with: xcrun simctl delete …` |
| There, but not with that iOS version | Stops: `No "iPhone 17 Pro" simulator with that iOS version. It exists with: iOS 26.2, iOS 26.4, iOS 26.5` |
| Unknown | Stops and suggests close names: `No iOS simulator or device type named "iPhone 71". Did you mean: iPhone 17, …?` |

A UDID that isn't an available simulator stops the script at once with `No available simulator with UDID …`.

### Launch arguments, environment and a start link

These are passed to the app on every launch (the first one, `r`, and the automatic restarts), as the Arguments tab of Xcode's scheme editor does; the project isn't changed.

```bash
hotreload-ios -- -FeatureX YES -com.apple.CoreData.SQLDebug 1   # launch arguments: everything after --
hotreload-ios -e API_URL=https://staging.example.com -e DEBUG=1  # environment variables
hotreload-ios --open-url "myapp://product?id=42"                 # open this link once the app is up
```

At start the script lists them; for variables, only their names (values may be secrets):

```
▸ App arguments: -FeatureX YES
▸ App environment: API_URL, DEBUG
▸ Opens myapp://product?id=42 in the app after each launch
```

Launch arguments starting with `-` are also read by `UserDefaults` (`-FeatureX YES` makes `UserDefaults.standard.bool(forKey: "FeatureX")` true), as under ⌘R. Variables named `DYLD_*`, `INJECTION_*` or `HOTRELOAD_*` are refused: the script sets those itself.

**The start link** is opened from inside the app, once it is active after launching, as if you had tapped it, so the app gets it through its usual handler (`scene(_:openURLContexts:)` or `application(_:open:options:)`). This brings you back to the screen you were on after every restart, if your app has deep links to it. iOS doesn't ask "Open in …?" this way, which it does for `xcrun simctl openurl`.

```
🔗 Opened myapp://product?id=42
```

- A custom scheme (`myapp://…`) must be in the app's `CFBundleURLTypes` (Info.plist). Otherwise: `❌ Couldn't open myapp://x: no app handles its scheme (add it to CFBundleURLTypes in Info.plist)`.
- An `https://` link is only opened as a universal link of an installed app, never in Safari. In the Simulator, universal links need the app's associated domains to work; if they don't: `❌ Couldn't open https://…: it isn't a universal link of an installed app`.

---

## 4. Daily workflow

1. Run `hotreload-ios` in the project folder once at the start of a session.
2. Go to the screen you are working on in the simulator.
3. Edit and save, as often as you like:
   - **Screens** (`*ViewController.swift`): change the layout, colours, fonts, text, constraints or bindings.
   - **View models** (`*ViewModel.swift`): change the logic inside `transform`. The visible screen is rebuilt, so the new code runs immediately.
   - **Cells and views** (`*Cell.swift`, `Common/Views/*`): change their configuration or style.
4. Some changes need a restart (see the next section). For those, press **`r`** in the terminal. If the app crashes, it restarts by itself.

You can edit in any editor (Xcode, VS Code, Cursor and so on). The script only watches files on disk.

---

## 5. What can and can't be hot reloaded

| ✅ Works live | ❌ Needs a restart (press `r`) |
|---|---|
| Changing the body of any function, method, computed property or closure | Adding, removing or reordering **stored properties** (`let` / `var` with storage) |
| Layout, colours, fonts, text, constraints | Adding or removing methods on a **non-final class** |
| The initial value of a **view property** of the screen on top (`private let loginButton = PrimaryButton(title: "Sign In")`) | The initial value of other stored properties (a relay, an array, a `lazy var`) of a screen that already exists |
| Rx bindings and operators in `bindViewModel()` / `transform()` | Adding or renaming **files**: restarted automatically on save. Deleting a file: press `r` |
| Struct and enum methods (the script enables `-interposable`) | Changes to `AppDelegate` / `SceneDelegate` start-up code (it already ran) |
| `private` helpers, if the function that calls them is in the same file | Changes to code that has already run and that no screen rebuild runs again (e.g. singletons) |

**How the screen refresh works:** after each injection, the screen on top is rebuilt:
1. **RxSwift projects only:** if the screen has a `disposeBag` property, it's replaced with a new one. That disposes the old Rx bindings so the old code stops running. Projects without RxSwift skip this step.
2. Its subviews are removed. A `UITableViewController` or `UICollectionViewController` is the exception: its view is the list itself, whose subviews are the cells, so they stay and the list is reloaded after step 4 (which also shows changed cell code).
3. Every stored property of the view controller (and its superclasses) that holds a view and has an initial value (`private let loginButton = PrimaryButton(title: "Sign In")`) gets a **new** view, made by the newest code for that value. Without this, `viewDidLoad()` would run on the old views, which still contain the layout the last run built (a scroll view keeps its old content stack and constraints), and both layouts would show on top of each other. It is also how a changed title shows up.
4. `viewDidLoad()`, `viewWillAppear()` and `viewDidAppear()` run again, so `bindViewModel()` calls the **new** `transform()`.

Views assigned in `init` or in a `lazy var`, and properties that aren't views, keep their instance. If such a container view gets a second layout after a save, press `r`.

That's why a view model change, like changing ShopRx's "About" alert text in `ProfileViewModel`, shows up the next time you tap.

Screens further back in the navigation stack refresh when you navigate to them again, or after a relaunch.

> RxSwift projects: keep each screen's bindings in a property named exactly `disposeBag`
> (as ShopRx's `BaseViewController` does). The helper looks it up by that name.

**SwiftUI screens** (`UIHostingController`) are **not** rebuilt. Rebuilding them the UIKit way would blank them, so
the helper leaves them alone and prints `… is a SwiftUI screen; it isn't rebuilt automatically`.
Press `r`, use Xcode Previews, or add the `Inject` package's `@ObserveInjection` /
`.enableInjection()` to your SwiftUI views for live SwiftUI reloads.

---

## 6. How it works

```
 your editor ──save──▶ .swift file
                          │  (file watcher inside the simulator app)
                          ▼
           InjectionNext recompiles that one file
          (using the compile command from the build log)
                          │
                          ▼
           new code loaded into the running app ──▶ old code replaced
                          │
                          ▼
     AutoReload helper rebuilds the visible view controller
```

| Piece | What it does |
|---|---|
| `hotreload-ios` (`~/Developer/hotreload-ios/hotreload-ios.sh`) | The command that does everything below. `install.sh` links it into `~/.local/bin`. |
| **Project detection** | Finds the `.xcworkspace`/`.xcodeproj`, then the scheme (`xcodebuild -list -json`), then the app target (the one whose `WRAPPER_EXTENSION` is `app`), and reads its bundle ID, app path, build logs folder and `<Target>.SwiftFileList` from the build settings. |
| **Build** | Runs `xcodebuild` with these settings **on the command line**, so `project.pbxproj` never changes:<br>• `EMIT_FRONTEND_COMMAND_LINES=YES`: Xcode 16.3+ only logs compile commands when this is set, and InjectionNext reads them from the log<br>• `SWIFT_COMPILATION_MODE=singlefile` (and `SWIFT_WHOLE_MODULE_OPTIMIZATION=NO`): InjectionNext can only recompile a file that has its own `-primary-file` command in the log; a target compiled with Whole Module has none, so its files couldn't be hot reloaded (D26). The first build after updating recompiles such targets once<br>• `COMPILATION_CACHE_ENABLE_CACHING=NO`: with compilation caching, a file's command reads its source from the cache instead of naming it, so InjectionNext can't find it (D29)<br>• `OTHER_LDFLAGS += -Xlinker -interposable`: needed to replace methods of structs and final classes<br>• `OTHER_LDFLAGS += -Xlinker -no_deduplicate`: stops the linker merging identical functions; with `-interposable`, a merged one can otherwise be looked up by name at launch and not be found (D24)<br>If a Swift file of a target the build compiles (the app, its frameworks, other projects of the workspace, local Swift packages, development pods; in the project folder but not under `Pods/`, or in a development pod or package outside it) isn't the `-primary-file` of a compile command in any build log, the script touches that file and builds again (D25). |
| **Launch** | `xcrun simctl launch` with `DYLD_INSERT_LIBRARIES` pointing to InjectionNext's `iOSInjection.bundle` and the helper. This loads injection into the app without any code in the project. The bundle links XCTest (InjectionNext can re-run tests after an injection); InjectionNext's own `copy_bundle.sh` copies XCTest into the app, so instead the script points dyld at the XCTest in the selected Xcode (`DYLD_FALLBACK_FRAMEWORK_PATH` / `DYLD_FALLBACK_LIBRARY_PATH`). Like Xcode's ⌘R, it also sets `DYLD_FRAMEWORK_PATH` / `DYLD_LIBRARY_PATH` to the folders the frameworks were built in (the build products folder, each CocoaPods pod's subfolder, `PackageFrameworks`), so frameworks load from there before the copies inside the `.app`. Your launch arguments (`--`, `APP_ARGS`) follow the bundle id, and your `--env` / `APP_ENV_*` variables are added as `SIMCTL_CHILD_*` (D41). |
| **Restart and crash watch** | The app runs in the background while the script reads keys (`r`, `q`) and checks once a second that the app is still running. When it stops, the script works out why from `simctl`'s exit status, `launchctl` in the simulator, SpringBoard's `Process exited` line in the Simulator log, the crash report and the app's unfiltered console (kept in `~/Library/Caches/InjectionNext-cli/prime/<pid>.console.log` while it runs), and saves a report under `~/Library/Caches/InjectionNext-cli/reports/`. Before each build, it checks that every `.swift` file in the app target's `SwiftFileList` has its compile command in a build log, and touches only the files that are missing so the build records them. |
| **Standalone mode** | The bundle first tries to connect to InjectionNext.app on `127.0.0.1:8887`. When nothing answers, it runs standalone (InjectionNext's InjectionLite code): the file watcher and recompiling run inside the simulator, so InjectionNext.app never needs to run. It watches only the project folder, DerivedData and the development pods and packages outside the project folder that the build compiles (`INJECTION_DIRECTORIES`, D34). |
| `AutoReload.m` | A small Objective-C helper, compiled into `~/Library/Caches/InjectionNext-cli/AutoReload.dylib`. It listens for `INJECTION_BUNDLE_NOTIFICATION`. It then replaces the top view controller's `disposeBag` with a new RxSwift `DisposeBag` (only if the app uses RxSwift), which it creates through RxSwift's exported Swift symbols at runtime, gives each view property with an initial value a new view (it calls that property's Swift initializer, `…vpfi`, from the newest loaded image, found in the images' symbol tables), and rebuilds that screen. SwiftUI hosting screens are skipped. Thanks to it, the app needs no `@objc func injected()` methods. With `OPEN_URL` set, it also opens that link from inside the app once the app is first active after launching (D42). |

Nothing from these tools is in the app target, so Release builds and archives aren't affected.

### Security: InjectionNext can't send data off this Mac

InjectionNext's code runs **inside your app**, where it can see everything the app can. Two checks keep it
from sending anything to the internet:

1. **Before every launch, the files are checked.** The download must match the SHA-256 that GitHub publishes for
   release 2.0.2RC6, and it's checked *before* it's unpacked. Before each launch, the binary the app loads
   (`iOSInjection`, which has SwiftTrace built in) must still match that release byte for byte. If anything
   changed, the launch stops:
   ```
   ✗ InjectionNext file changed since download: …/iOSInjection
   ```
   A different copy (`INJECTION_APP`, `INJECTION_VERSION`, or `/Applications/InjectionNext.app`) must have a
   valid Apple signature from InjectionNext's author (Team ID `9V5A8WE85E`), and it must not use URLSession or
   other higher-level network APIs.
2. **While the app runs, a network guard** (`NetworkGuard.c`, built into the helper) wraps `connect`, `sendto`,
   `sendmsg`, `bind` and the name lookups. When InjectionNext's own code calls them, it may only reach **this
   Mac** (`127.0.0.1`, `::1`, `localhost`). Anything else is refused and printed once:
   ```
   🛡 Blocked InjectionNext: connect to 203.0.113.7:443 (only this Mac is allowed)
   ```
   A server socket it opens on "all interfaces" is moved to `127.0.0.1`, so other machines can't connect to it.
   **Your app's own networking is not affected.** With `--verbose`, the connections it allows are listed too.

What the audited release does on the network: it imports only the low-level socket functions (no URLSession).
In the Simulator it tries `127.0.0.1:8887` (InjectionNext.app, which isn't running), and the code that searches
the local network for a Mac is meant for real devices. So the guard normally prints nothing. The MCP server in
InjectionNext.app's Resources (screenshots, touch replay) is a separate program for the app; it's never loaded
into your app, and the client code it talks to only runs when the app is connected to InjectionNext.app.

Limits: the guard tells callers apart by which binary called the function directly. That covers how
InjectionNext talks to the network, but it isn't a sandbox: code inside a process can always get around an
in-process check. The file check is what makes sure the code is the published, audited release.

---

## 7. Troubleshooting

| Symptom / message | Fix |
|---|---|
| Nothing happens after saving | Wait for `🔥 Hot reload ready` before the first save. Make sure the app is in the **foreground**, because changes are ignored while it's in the background. Check that the file is under the project folder, or in a development pod or package listed in the `Also watching` line at launch (a module the app's build doesn't compile isn't watched). |
| `🔥 Hot reload ready` never appears / `✗ InjectionNext.app is running…` | Your app connected to InjectionNext.app instead of running standalone. Quit InjectionNext.app (menu bar icon › Quit) and press **`r`**. |
| Nothing ever injects (project was moved or copied) | Standalone InjectionNext ignores files under `~/Library` and hidden (`.`) folders, and paths through a symlink such as `/tmp` don't match the build log. Keep the project in a normal folder such as `~/Desktop` or `~/Developer`. |
| After a save the screen's layout breaks: views overlap, a logo or button is stretched, the change (e.g. a new button title) doesn't show | Fixed in 1.3.1: update hotreload-ios (`hotreload-ios version`). The helper ran `viewDidLoad()` again on the old view objects, which still held the previous layout. It now gives every view property with an initial value a new instance first. If it still happens, the view is assigned in `init` or a `lazy var`: press `r`. |
| After a save a list screen (`UITableViewController` / `UICollectionViewController`) goes blank: only its title stays, even when you saved another screen's file | Fixed in 1.4.1: update hotreload-ios (`hotreload-ios version`). The helper rebuilds the screen on top after every save and removed the list's cells. It now keeps them and reloads the list (D35). |
| A view model change doesn't show up | Make sure the terminal shows `🔥 AutoReload: reloaded … (old Rx bindings disposed)`. If it shows `reloaded …` **without** "(old Rx bindings disposed)", the screen has no `disposeBag` property (not a `BaseViewController` subclass), so the old bindings keep running. Re-run the script. |
| `▸ No compile command yet for X.swift … Rebuilding and restarting…` (raw: `⚠️ Valid object path not found`, `Log scanning failed` or `⚠️ Could not locate command for …`) | Expected for a new or renamed file, and for the first save of a framework file last built by Xcode. It also happens when the build log no longer has that file's compile command; the rebuild records it again. With `AUTO_RESTART=0` you get `❌ X.swift isn't in the last build` / `has no compile command in the build logs` instead: press **`r`**. |
| `✗ X.swift still has no compile command InjectionNext can use after a rebuild…` | A rebuild didn't give InjectionNext a usable command. Press **`r`** to rebuild and relaunch with the change. |
| Saving a file of one of your frameworks rebuilds and relaunches every time instead of injecting (raw: `Could not locate command for … not compatible with "Whole Module" Compilation Mode`) | Fixed in 1.2.6: the framework was compiled with Whole Module, and InjectionNext needs one compile command per file. Update hotreload-ios; the first build after that recompiles the framework once. |
| The first save of each file of a framework from another project in the workspace, or of a local Swift package, rebuilds and relaunches (after a ⌘R build) | Fixed in 1.2.7: the start-up check now covers every target the build compiles, in any configuration, so their files get a compile command before you save. |
| Saving a file of a framework that another scheme builds (not the app's scheme, e.g. Find Implicit Dependencies off) rebuilds the app and the change never shows (`isn't compiled by scheme …`) | Fixed in 1.2.8: the script builds that framework's scheme with the injection flags (`▸ Building scheme X …`), at start-up and when you save, and the file then injects without restarting. If no scheme builds the target, it says so: add the target to the app scheme's Build list or turn on Find Implicit Dependencies. A new file in such a target: build its scheme once (⌘B), then press `r`. |
| Saving a file of a **static** framework (linked in, not embedded) that another scheme builds, or of a target with Compilation Caching on, rebuilds the app or keeps saying `Could not locate command` | Fixed in 1.2.9: a framework the app imports counts as well as an embedded one, and builds turn compilation caching off (D29). |
| Saving a file that isn't new rebuilds and relaunches the app (`Cause: Scheme X compiles target Y, but no build log has a command for Z.swift`) | Fixed in 1.2.12: xcodebuild keeps only the newest 6 build logs of a project and deleted the one with that file's command. hotreload-ios now keeps every file's command in `Logs/Build/hotreload-ios-commands.xcactivitylog` in DerivedData, and if one is still missing it builds without restarting and injects the file (D31). |
| `✗ MyKit still compile whole-module (SWIFT_OPTIMIZATION_LEVEL = -Owholemodule, or -wmo in OTHER_SWIFT_FLAGS)…` | That target forces Whole Module through its Optimization Level ("Optimize for Speed (whole module)", an old setting) or a `-wmo` flag, which the script can't override. Its files can't be hot reloaded: saving one either prints a message or, through InjectionNext's fallback, compiles it into the app's module, where the change has no effect. Press **`r`** to see the change. To hot reload them, choose another Optimization Level (or remove `-wmo`) for that target in the configuration you run. |
| `✗ X.swift isn't compiled by scheme MyApp…` | No target the scheme builds compiles the file (a test file, or not ticked for any target). Add it to a target in Xcode if it should be, then press **`r`**. |
| `✗ X.swift is in OtherApp, a different app from the one running (MyApp)…` / `✗ X.swift is in target Y, which scheme MyApp doesn't build and the app doesn't use…` | The file belongs to another app of the workspace (or a test target, or a framework the app doesn't use), so its code never runs in the app you're running. Since 1.4.2 the app keeps running instead of rebuilding for nothing. Make the change in the running app's files, or run `hotreload-ios --scheme <the other app's scheme>` (the `Fix:` line names it). If you just added the file to the app's target, press **`r`**. |
| `⚠️ Logs dir not initialised` / `⚠️ logsDir seems to be incorrect` | Usually followed by `Could not locate command`, which now rebuilds and relaunches by itself. If not, press **`r`** (or use `run`, not `launch`) so a fresh build log exists. |
| Code in `didFinishLaunching` (or anything behind a "running unit tests?" check) never runs under hotreload-ios, so a `print` there never shows, even after `r`; SDKs such as Firebase don't start | Fixed in 1.5.0 (D37). InjectionNext's bundle links XCTest, so `XCTestCase` exists in the app and a check like `NSClassFromString("XCTestCase") != nil` said "tests are running". The helper now hides XCTest's classes from the app (`🔥 AutoReload: hid XCTestCase from the app …` at launch), so the check answers no, as under ⌘R. `HOTRELOAD_HIDE_XCTEST=0` turns this off. A check of `ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"]` was never affected. |
| `❌ X.swift: compile error, not injected` | Fix the error shown below it and save again. No restart needed. |
| `ℹ️ … add a build setting … EMIT_FRONTEND_COMMAND_LINES` / `-Xlinker -interposable` (only with `--verbose`) | **Ignore it.** Both are passed on the command line, not stored in the project file. |
| `Class _TtC6ShopRx… is implemented in both …` (only with `--verbose`) | **Ignore it.** It is expected; InjectionNext prints "Ignore messages about duplicate classes" right after. |
| App crashes after an injection | You probably changed a stored property or added a method to a class. The script restarts the app automatically. |
| `The app stopped within 10s of launching…` | Read the `Why:` lines above it (see "Why the app stopped" in section 3). For a crash, fix the code, save, and press **`r`**. For `simctl couldn't launch the app`, just press **`r`**. The `Details:` file has the full console, crash stack and Simulator log. |
| `dyld: Symbol not found` … `Referenced from: …/A.framework` … `Expected in: …/B.framework` right after launch (⌘R runs fine) | Fixed in 1.2.3: update hotreload-ios (1.2.4 or later) and check `hotreload-ios --version`. The missing symbol was a function the linker had merged into an identical one (often a protocol witness and its getter). `-interposable` made the app look it up by name, but the merged copy isn't exported. hotreload-ios now also passes `-no_deduplicate`. If it still happens, open the `Details:` report and send the `Symbol not found` lines. |
| `domain:dyld(6) code:1 (launch failed)` · `Library not loaded: @rpath/ABC.framework/ABC` (⌘R runs fine) | Fixed in 1.2.4: update hotreload-ios. The app links framework ABC but doesn't contain it (it isn't embedded, e.g. missing from the embed phase or set to "Do Not Embed"). ⌘R and hotreload-ios find it where it was built, but a launch from the home screen will fail. Embed it in the app target to fix that. |
| `Could not read build settings for scheme X` | The lines under `xcodebuild said:` are `xcodebuild`'s own error. A first run may also hit this while Swift packages are still downloading; run again. |
| `Build failed. Fix the code, save, then press r.` | Fix the compile errors shown above it, save, and press **`r`**. |
| Screen behaves strangely after many reloads | Some state lives outside the screen (services, coordinators, singletons) and isn't reset by a reload. Press **`r`** for a clean start. |
| App launches on a simulator you aren't watching | Several simulators are open and the script couldn't ask (e.g. it wasn't run from a terminal). Pick one when asked, or set `SIM_ID` (see section 3). |
| `No iPhone simulator found` | Install an iOS simulator runtime in Xcode › Settings › Components. |
| `No .xcodeproj or .xcworkspace found…` | Run `hotreload-ios` inside the project folder (or a subfolder), or pass `--project <path>`. |
| `Scheme X does not build an app` | The chosen scheme is a framework or test scheme. Use `--scheme <AppScheme>` or `SCHEME=` in `.hotreload-ios`. |
| `No build configuration named 'X' in …` | `--configuration`, `CONFIGURATION` or `.hotreload-ios` names a configuration the app's project doesn't have. Use one from the list in the message, or remove the setting to build with the scheme's own. |
| `No schemes found` | Xcode creates schemes when the project is first opened. Open it in Xcode once, or share a scheme. |
| `InjectionNext ignores files under ~/Library, /tmp and hidden folders…` | Move the project to a normal folder such as `~/Developer` or `~/Desktop`. |
| SwiftUI screen doesn't update | Expected; see "SwiftUI screens" in section 5. |
| `✗ InjectionNext file changed since download` | The cached InjectionNext doesn't match the release. Delete `~/Library/Caches/InjectionNext-cli/2.0.2RC6` and run `hotreload-ios setup` to download it again. |
| `✗ … has no valid code signature` / `… is signed by team …` | The InjectionNext given by `INJECTION_APP` (or in `/Applications`) was modified or isn't from InjectionNext's author. Remove it to use the checked download. |
| `🛡 Blocked InjectionNext: …` | InjectionNext tried to reach another machine and was stopped. Hot reload still works. If you need it (e.g. you run InjectionNext.app on another Mac), run with `HOTRELOAD_NETWORK_GUARD=0`. |
| You built or ran from Xcode (⌘R) in between | Xcode's build doesn't use the injection settings. Press **`r`** (or run the script again) before using hot reload. |

For more detail, show InjectionNext's raw lines with `--verbose`, and add `SIMCTL_CHILD_INJECTION_DETAIL=1`
for even more:

```bash
SIMCTL_CHILD_INJECTION_DETAIL=1 hotreload-ios --verbose
```

---

## 8. Removing it

Nothing is installed into your projects, so the command can remove everything itself:

```bash
hotreload-ios uninstall         # remove the command + downloaded InjectionNext; keep the tool folder
hotreload-ios uninstall --all   # same, and also delete ~/Developer/hotreload-ios
```

It lists what it will remove and asks `Remove? [y/N]` first. Add `--yes` (`-y`) to skip the question, for example in a script; without a terminal it refuses unless `--yes` is given.

| What | `uninstall` | `uninstall --all` |
|---|---|---|
| `hotreload-ios` command (`~/.local/bin/hotreload-ios`, plus an old `hotreload` link that points to this tool) | removed | removed |
| Downloaded InjectionNext + compiled helper + "why the app stopped" reports (`~/Library/Caches/InjectionNext-cli`, about 40 MB) | removed | removed |
| InjectionIII download from older versions of this tool (`~/Library/Caches/InjectionIII-cli`), if still there | removed | removed |
| Tool folder `~/Developer/hotreload-ios` | kept, so you can run `install.sh` again later | deleted |

Safety checks:
- If `hotreload-ios` is still running in another terminal, the list shows it as `session … stopped first`. After you answer `y` (or with `--yes`), it stops that session the same way `q` does: the app is closed and its temporary files are removed. A session in the middle of a build has its build stopped too. One that still hasn't stopped after 10 seconds is force-stopped, and its app may stay open in the Simulator. Answering `n` leaves it running.
- With `--all` it warns if the folder has uncommitted changes or commits not pushed to GitHub, because those would be lost.
- It only removes links that point to this tool; other files in `~/.local/bin` are left alone.

Never touched (remove them yourself if you want):
- `/Applications/InjectionNext.app` (or `InjectionIII.app`), if you installed it separately.
- `.hotreload-ios` files in your projects.
- The `export PATH="$HOME/.local/bin:$PATH"` line in `~/.zshrc`, if you added it (other tools may use that folder).
- Your apps in the Simulator and Xcode's DerivedData (they're normal Xcode builds; the DerivedData logs folder also holds `hotreload-ios-commands.xcactivitylog`, see D31).

`~/Developer/hotreload-ios/install.sh --uninstall` does the same as `hotreload-ios uninstall` and accepts the same `--all` / `--yes`. It's handy when the command is already gone.

To use it again later: `~/Developer/hotreload-ios/install.sh` (after `uninstall`), or clone the repo again and run `install.sh` (after `uninstall --all`).

---

## 9. Limitations

- **Simulator only.** On a real device you'd have to change the app's code (InjectionNext's `copy_bundle.sh` build phase or Swift package), which this setup avoids on purpose.
- **Debug builds only.** Release builds optimise across files, and InjectionNext can't inject into that.
- **Standalone mode only.** InjectionNext's faster modes (launching Xcode from InjectionNext.app, or its compiler "proxy") need the app running, and that's what this command avoids. Standalone mode reads compile commands from the build log, as InjectionIII did.
