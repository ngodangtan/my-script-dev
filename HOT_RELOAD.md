# Hot Reload Guide (InjectionIII)

This guide shows how to run **any iOS app project** in the Simulator with live code reloading,
using the `hotreload-ios` command. Examples use the ShopRx sample app (UIKit + RxSwift).
You edit a `.swift` file, save it, and a few seconds later the running app shows the change. You don't rebuild or relaunch, and you lose no navigation state.

It uses [InjectionIII](https://github.com/johnno1962/InjectionIII) **without adding anything to the Xcode project**:
- no Swift package
- no `Bundle(path:).load()` line in the code
- no changes to build settings or the scheme

A single command does all of it. It lives in `~/Developer/hotreload-ios`, outside your projects.

---

## 1. Requirements

| Requirement | Notes |
|---|---|
| Mac with **Apple Silicon** | InjectionIII's standalone mode doesn't work on Intel Macs (see [Xcode versions](#xcode-versions)) |
| Xcode **16.3 or later** | Tested with Xcode 27.2. Xcode 26 is expected to work (see below) |
| An iPhone simulator | Install one in Xcode › Settings › Components if `xcrun simctl list devices available` shows none |
| Internet (first run only) | The script downloads the InjectionIII release (about 30 MB) once |
| `xcbeautify` *(optional)* | `brew install xcbeautify` gives shorter build output |

You do **not** need to install or open InjectionIII.app yourself.

### Xcode versions

| Xcode | Status | Notes |
|---|---|---|
| **27.x** | ✅ Tested (27.2) | Simulators are shown in `DeviceHub.app`, which the script opens when it boots a simulator |
| **26.x** | ✅ Expected to work, not run here | InjectionIII 5.2.1RC5 is built with Xcode 26.1.1. The script opens `Simulator.app` (Xcode 26 has no DeviceHub), and that fallback was checked with a simulated Xcode 26 layout. |
| 16.3 – 16.x | Should work | Same build settings. `EMIT_FRONTEND_COMMAND_LINES` is needed from 16.3 on. |
| Older than 16 | ❌ | The project format (`objectVersion 77`) needs Xcode 16+ |

**Intel Macs** (Xcode 26 still runs on them): InjectionIII's standalone mode only works on Apple Silicon.
The script detects this and prints a warning. To hot reload on Intel, open InjectionIII.app
(`~/Library/Caches/InjectionIII-cli/5.2.1RC5/InjectionIII.app`) and select the project folder
in its menu before saving files. This path hasn't been tested.

If you have several Xcode versions, choose one with `sudo xcode-select -s /Applications/Xcode-26.app`,
or for a single run with `DEVELOPER_DIR=/Applications/Xcode-26.app/Contents/Developer hotreload-ios`.

---

## 2. Install and quick start

Install once:

```bash
~/Developer/hotreload-ios/install.sh      # creates ~/.local/bin/hotreload-ios, downloads InjectionIII
```

Then, in **any** iOS project folder (or a subfolder of it):

```bash
cd ~/path/to/MyApp
hotreload-ios
```

The command:
1. Finds the project. It looks for a `.xcworkspace` first (e.g. CocoaPods), then a `.xcodeproj`, in the current folder or a parent folder.
2. Finds the app scheme, the app target and its bundle ID. If there are several schemes, it asks.
3. Picks the simulator that's open. If several are open, it asks.
4. Builds the app with the injection settings, installs it and launches it with hot reload on.

```
▸ Project: ShopRx.xcodeproj · scheme ShopRx · target ShopRx · com.example.ShopRx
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
- **One status line per save,** instead of InjectionIII's step-by-step lines:

  | Line | Meaning |
  |---|---|
  | `🔥 Injected X.swift in 0.6s · reloaded HomeViewController` | Done. The time is from your save to the screen reload. |
  | `❌ X.swift: compile error, not injected. Fix it and save again.` (red, followed by the compiler message) | The app keeps running the old code. Fix the error and save. |
  | `▸ New or renamed file: X.swift. Rebuilding and restarting…` | New files need one rebuild before they can be injected, so the script does it for you (see "New and renamed files" below). |
  | `✗ X.swift isn't part of target MyApp, so it can't be hot reloaded…` | The rebuild didn't add the file to the app (e.g. a test file). Saving it again only prints this line. |
  | `🔥 AutoReload: X is a SwiftUI screen; …` | See "SwiftUI screens" in section 5. |

  Other InjectionIII warnings are still shown (yellow), and errors in red.
- **Hidden:** InjectionIII's routine lines (`Compiling`, `Loading .dylib`, `Injected type #…`), and messages that
  are noise or wrong here: "-interposable linker flag" (the script passes it on the command line), "implemented
  in both" while a change loads, and "Unable to connect to InjectionIII app". To see everything, run
  `hotreload-ios --verbose` (or put `VERBOSE=1` in `.hotreload-ios`); the status lines still appear.

**Your first save works.** InjectionIII ignores the first file change after each launch, because it uses that
change to find the build log. The script makes that first change for you: as soon as InjectionIII is ready
it writes a throwaway `prime.swift` into a private folder (`~/Library/Caches/InjectionIII-cli/prime/<pid>`)
that only this session watches, then prints `🔥 Hot reload ready`. This repeats after every launch, `r`
and automatic restart. The folder is removed when you quit.

**New and renamed files.** InjectionIII can only recompile a file whose compile command is in the last build,
so a new or renamed `.swift` file can't be injected. When you save one, the script rebuilds and relaunches the
app by itself (`▸ New or renamed file: X.swift. Rebuilding and restarting…`); the app then runs with the new
file, and later saves to it inject as usual. If the file is still not part of the app target after that
rebuild (a test file, or a file not ticked for the app target in an older-style project), the script says so
and doesn't restart for that file again; press `r` once you've added it to the target. Files outside the
project folder only get a message. Deleting a file doesn't trigger anything: press `r`. To press `r` yourself
instead, set `AUTO_RESTART=0` (environment or `.hotreload-ios`); you then get the old
`❌ X.swift isn't in the last build … Press r` line.

---

## 3. Commands

```bash
hotreload-ios                 # (default "run") build + install + launch with hot reload
hotreload-ios launch          # reinstall + relaunch the last build, no rebuild
hotreload-ios setup           # only download InjectionIII and build the helper
hotreload-ios uninstall       # remove the command and the download (see "Removing it")
hotreload-ios --help          # all options
```

| Option | Purpose |
|---|---|
| `-p, --project PATH` | Project folder, `.xcodeproj` or `.xcworkspace` (default: current folder or a parent) |
| `-s, --scheme NAME` | Scheme to build (default: the only scheme, or ask) |
| `--sim UDID` | Simulator to run on (default: the open one, or ask) |
| `-c, --configuration NAME` | Build configuration (default: `Debug`) |
| `-v, --verbose` | Also show InjectionIII's raw log lines (see [What the terminal shows](#what-the-terminal-shows)) |

### Per-project defaults: `.hotreload-ios`

To skip the questions for a project, put a `.hotreload-ios` file in its folder. It's plain
`KEY=VALUE` lines, it's never run as code, and the Xcode project isn't touched:

```
SCHEME=MyApp
CONTAINER=MyApp.xcworkspace
SIM_ID=C9B3DC7C-296D-4F2A-B4EC-C52B9A2B150B
CONFIGURATION=Debug
VERBOSE=1
AUTO_RESTART=0
```

Priority: command-line options, then environment variables (`SCHEME`, `SIM_ID`, `CONFIGURATION`),
then `.hotreload-ios`, then auto-detection. After you answer a question, the script prints the line to add.

### Projects with several schemes

If the project has more than one scheme and none is set, the command asks:

```
▸ Which scheme should be built?
   1) MyApp
   2) MyApp-Dev
   3) MyApp-Staging
   4) Pods-MyApp
   Choose [1]: 2
▸ Tip: add SCHEME=MyApp-Dev to /path/MyApp/.hotreload-ios to skip this question.
```

- The scheme named like the project comes first and is the default. CocoaPods `Pods-*` schemes come last.
- To always use one scheme, save it once: `echo 'SCHEME=MyApp-Dev' > .hotreload-ios`.
- To use a different scheme for one run: `hotreload-ios --scheme MyApp-Staging`.
- The name must match exactly. `xcodebuild -list` in the project folder shows them.
- A scheme that doesn't build an app (framework, tests, `Pods-*`) is refused with `Scheme X does not build an app`.
- Without a terminal to ask in (run from another script), it takes the first scheme in the list
  and prints `Several schemes; using X (use --scheme to choose)`. Set the scheme explicitly there.
- If your environments are build configurations in one scheme rather than separate schemes,
  choose the configuration too: `--configuration Staging` or `CONFIGURATION=Staging`. Hot reload
  needs a debug-style (unoptimized) configuration; Release builds can't be injected.
- If the folder has several `.xcodeproj` / `.xcworkspace` files, it asks for that first
  (`CONTAINER=MyApp.xcworkspace` saves the answer).

Example setup for a project with many schemes:

```bash
cd ~/path/to/MyApp
printf 'SCHEME=MyApp-Dev\nCONFIGURATION=Debug\n' > .hotreload-ios
hotreload-ios
```

### Keys while it runs

```
▸ Hot reload on. Save a .swift file to inject.   Keys: r = restart app · q = quit
```

| Key | What happens |
|---|---|
| **`r`** | **Restart.** Stops the app, rebuilds **only the files you changed** (usually a few seconds), reinstalls and relaunches it with hot reload on. Use it for changes that can't be hot reloaded (see section 5). |
| **`q`** or Ctrl-C | Stops the app and the script. |

You don't need to press Enter.

**Automatic restart.** If the app stops on its own, for example because injected code crashed after you added a stored property, the script notices, rebuilds and relaunches it:

```
✗ The app stopped unexpectedly. Restarting…
```

**Crash-loop guard.** If the app stops within 10 seconds of launching, it's probably crashing on start-up, so the script **doesn't** restart it again:

```
✗ The app stopped within 10s of launching, so it isn't restarted automatically (to avoid a crash loop).
✗ Fix the code, save, then press r.
```

**Build errors.** If a restart's build fails, the errors are shown and the script keeps running. Fix the code, save, and press `r` again.

After a restart the app opens on its first screen, so navigate back to the screen you were working on.

### Options (environment variables)

| Variable | Default | Purpose |
|---|---|---|
| `SIM_ID` | the simulator that's open (see below) | Run on this simulator instead of picking one automatically |
| `CONFIGURATION` | `Debug` | Build configuration (keep it `Debug`) |
| `INJECTION_APP` | `/Applications/InjectionIII.app` if present, otherwise the cached download | Use a specific InjectionIII.app |
| `INJECTION_VERSION` | `5.2.1RC5` | Release to download |
| `AUTO_RESTART` | `1` | `0` stops the automatic rebuild + relaunch when you save a new or renamed file (see [What the terminal shows](#what-the-terminal-shows)) |
| `CRASH_WINDOW` | `10` | Seconds after launch during which a stop counts as a start-up crash (not restarted automatically) |
| `HOTRELOAD_NETWORK_GUARD` | `1` | `0` turns off the network guard (see section 6, "Security"); for troubleshooting only |
| `HOTRELOAD_SKIP_VERIFY` | unset | `1` skips the check of InjectionIII's files before launch; only for a copy you trust |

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

To skip the question, or to use a simulator that isn't open, set `SIM_ID`:

```bash
xcrun simctl list devices available          # find the UDID
SIM_ID=C9B3DC7C-296D-4F2A-B4EC-C52B9A2B150B hotreload-ios
```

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
| Rx bindings and operators in `bindViewModel()` / `transform()` | Adding or renaming **files**: restarted automatically on save. Deleting a file: press `r` |
| Struct and enum methods (the script enables `-interposable`) | Changes to `AppDelegate` / `SceneDelegate` start-up code (it already ran) |
| `private` helpers, if the function that calls them is in the same file | Changes to code that has already run and that no screen rebuild runs again (e.g. singletons) |

**How the screen refresh works:** after each injection, the screen on top is rebuilt:
1. **RxSwift projects only:** if the screen has a `disposeBag` property, it's replaced with a new one. That disposes the old Rx bindings so the old code stops running. Projects without RxSwift skip this step.
2. Its subviews are removed.
3. `viewDidLoad()`, `viewWillAppear()` and `viewDidAppear()` run again, so `bindViewModel()` calls the **new** `transform()`.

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
            InjectionIII recompiles that one file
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
| **Build** | Runs `xcodebuild` with two settings **on the command line**, so `project.pbxproj` never changes:<br>• `EMIT_FRONTEND_COMMAND_LINES=YES`: Xcode 16.3+ only logs compile commands when this is set, and InjectionIII reads them from the log<br>• `OTHER_LDFLAGS += -Xlinker -interposable`: needed to replace methods of structs and final classes<br>If a source file's compile command isn't in any build log, the script touches that file and builds again. |
| **Launch** | `xcrun simctl launch` with `DYLD_INSERT_LIBRARIES` pointing to InjectionIII's `iOSInjection.bundle` and the helper. This loads injection into the app without any code in the project. |
| **Restart and crash watch** | The app runs in the background while the script reads keys (`r`, `q`) and checks once a second that the app is still running. Before each build, it checks that every `.swift` file in the app target's `SwiftFileList` has its compile command in a build log, and touches only the files that are missing so the build records them. |
| **Standalone mode** | The bundle runs the file watcher and recompiling inside the simulator, so InjectionIII.app never needs to run. It watches only the project folder and DerivedData. |
| `AutoReload.m` | A small Objective-C helper, compiled into `~/Library/Caches/InjectionIII-cli/AutoReload.dylib`. It listens for `INJECTION_BUNDLE_NOTIFICATION`. It then replaces the top view controller's `disposeBag` with a new RxSwift `DisposeBag` (only if the app uses RxSwift), which it creates through RxSwift's exported Swift symbols at runtime, and rebuilds that screen. SwiftUI hosting screens are skipped. Thanks to it, the app needs no `@objc func injected()` methods. |

Nothing from these tools is in the app target, so Release builds and archives aren't affected.

### Security: InjectionIII can't send data off this Mac

InjectionIII's code runs **inside your app**, where it can see everything the app can. Two checks keep it
from sending anything to the internet:

1. **Before every launch, the files are checked.** The download must match the SHA-256 that GitHub publishes for
   release 5.2.1RC5, and it's checked *before* it's unpacked. Before each launch, the two binaries the app
   loads (`iOSInjection` and `SwiftTrace`) must still match that release byte for byte. If anything changed,
   the launch stops:
   ```
   ✗ InjectionIII file changed since download: …/iOSInjection
   ```
   A different copy (`INJECTION_APP`, `INJECTION_VERSION`, or `/Applications/InjectionIII.app`) must have a
   valid Apple signature from InjectionIII's author (Team ID `9V5A8WE85E`), and it must not use URLSession or
   other higher-level network APIs.
2. **While the app runs, a network guard** (`NetworkGuard.c`, built into the helper) wraps `connect`, `sendto`,
   `sendmsg`, `bind` and the name lookups. When InjectionIII's own code calls them, it may only reach **this
   Mac** (`127.0.0.1`, `::1`, `localhost`). Anything else is refused and printed once:
   ```
   🛡 Blocked InjectionIII: connect to 203.0.113.7:443 (only this Mac is allowed)
   ```
   A server socket it opens on "all interfaces" is moved to `127.0.0.1`, so other machines can't connect to it.
   **Your app's own networking is not affected.** With `--verbose`, the connections it allows are listed too.

What the audited release does on the network: it imports only the low-level socket functions (no URLSession).
In the Simulator it tries `localhost:8898` (InjectionIII.app, which isn't running), and the code that searches
the local network for a Mac is meant for real devices. So the guard normally prints nothing.

Limits: the guard tells callers apart by which binary called the function directly. That covers how
InjectionIII talks to the network, but it isn't a sandbox: code inside a process can always get around an
in-process check. The file check is what makes sure the code is the published, audited release.

---

## 7. Troubleshooting

| Symptom / message | Fix |
|---|---|
| Nothing happens after saving | Wait for `🔥 Hot reload ready` before the first save. Make sure the app is in the **foreground**, because changes are ignored while it's in the background. Check that the file is under the project folder. |
| Nothing ever injects (project was moved or copied) | Standalone InjectionIII ignores files under `~/Library` and hidden (`.`) folders, and paths through a symlink such as `/tmp` don't match the build log. Keep the project in a normal folder such as `~/Desktop` or `~/Developer`. |
| A view model change doesn't show up | Make sure the terminal shows `🔥 AutoReload: reloaded … (old Rx bindings disposed)`. If it shows `reloaded …` **without** "(old Rx bindings disposed)", the screen has no `disposeBag` property (not a `BaseViewController` subclass), so the old bindings keep running. Re-run the script. |
| `▸ New or renamed file: X.swift. Rebuilding and restarting…` (raw: `⚠️ Could not locate compile command for "...swift"`) | Expected for a new or renamed file. It also happens when the build log no longer has that file's compile command (for example, Xcode or another `xcodebuild` run replaced it); the rebuild records it again. With `AUTO_RESTART=0` you get `❌ X.swift isn't in the last build` instead: press **`r`**. |
| `✗ X.swift isn't part of target MyApp…` | The file isn't compiled into the app (a test file, or not ticked for the app target). Add it to the target in Xcode if it should be, then press **`r`**. |
| `⚠️ Build log for project not found` | Press **`r`** (or use `run`, not `launch`) so a fresh build log exists. |
| `❌ X.swift: compile error, not injected` | Fix the error shown below it and save again. No restart needed. |
| `⚠️ Project file ... does not contain the -interposable linker flag` (only with `--verbose`) | **Ignore it.** The flag is passed on the command line, not stored in the project file. |
| `Class _TtC6ShopRx… is implemented in both …` (only with `--verbose`) | **Ignore it.** It is expected; InjectionIII prints "Ignore any duplicate class warning" right after. |
| App crashes after an injection | You probably changed a stored property or added a method to a class. The script restarts the app automatically. |
| `The app stopped within 10s of launching…` | The app crashes on start-up. Look at the crash output above it, fix the code, save, and press **`r`**. |
| `Build failed. Fix the code, save, then press r.` | Fix the compile errors shown above it, save, and press **`r`**. |
| Screen behaves strangely after many reloads | Some state lives outside the screen (services, coordinators, singletons) and isn't reset by a reload. Press **`r`** for a clean start. |
| App launches on a simulator you aren't watching | Several simulators are open and the script couldn't ask (e.g. it wasn't run from a terminal). Pick one when asked, or set `SIM_ID` (see section 3). |
| `No iPhone simulator found` | Install an iOS simulator runtime in Xcode › Settings › Components. |
| `No .xcodeproj or .xcworkspace found…` | Run `hotreload-ios` inside the project folder (or a subfolder), or pass `--project <path>`. |
| `Scheme X does not build an app` | The chosen scheme is a framework or test scheme. Use `--scheme <AppScheme>` or `SCHEME=` in `.hotreload-ios`. |
| `No schemes found` | Xcode creates schemes when the project is first opened. Open it in Xcode once, or share a scheme. |
| `InjectionIII ignores files under ~/Library, /tmp and hidden folders…` | Move the project to a normal folder such as `~/Developer` or `~/Desktop`. |
| SwiftUI screen doesn't update | Expected; see "SwiftUI screens" in section 5. |
| `✗ InjectionIII file changed since download` | The cached InjectionIII doesn't match the release. Delete `~/Library/Caches/InjectionIII-cli/5.2.1RC5` and run `hotreload-ios setup` to download it again. |
| `✗ … has no valid code signature` / `… is signed by team …` | The InjectionIII given by `INJECTION_APP` (or in `/Applications`) was modified or isn't from InjectionIII's author. Remove it to use the checked download. |
| `🛡 Blocked InjectionIII: …` | InjectionIII tried to reach another machine and was stopped. Hot reload still works. If you need it (e.g. you run InjectionIII.app on another Mac), run with `HOTRELOAD_NETWORK_GUARD=0`. |
| You built or ran from Xcode (⌘R) in between | Xcode's build doesn't use the injection settings. Press **`r`** (or run the script again) before using hot reload. |

For more detail, show InjectionIII's raw lines with `--verbose`, and add `SIMCTL_CHILD_INJECTION_DETAIL=1`
for even more:

```bash
SIMCTL_CHILD_INJECTION_DETAIL=1 hotreload-ios --verbose
```

---

## 8. Removing it

Nothing is installed into your projects, so the command can remove everything itself:

```bash
hotreload-ios uninstall         # remove the command + downloaded InjectionIII; keep the tool folder
hotreload-ios uninstall --all   # same, and also delete ~/Developer/hotreload-ios
```

It lists what it will remove and asks `Remove? [y/N]` first. Add `--yes` (`-y`) to skip the question, for example in a script; without a terminal it refuses unless `--yes` is given.

| What | `uninstall` | `uninstall --all` |
|---|---|---|
| `hotreload-ios` command (`~/.local/bin/hotreload-ios`, plus an old `hotreload` link that points to this tool) | removed | removed |
| Downloaded InjectionIII + compiled helper (`~/Library/Caches/InjectionIII-cli`, about 50 MB) | removed | removed |
| Tool folder `~/Developer/hotreload-ios` | kept, so you can run `install.sh` again later | deleted |

Safety checks:
- It refuses while `hotreload-ios` is still running in another terminal. Press `q` there first.
- With `--all` it warns if the folder has uncommitted changes or commits not pushed to GitHub, because those would be lost.
- It only removes links that point to this tool; other files in `~/.local/bin` are left alone.

Never touched (remove them yourself if you want):
- `/Applications/InjectionIII.app`, if you installed it separately.
- `.hotreload-ios` files in your projects.
- The `export PATH="$HOME/.local/bin:$PATH"` line in `~/.zshrc`, if you added it (other tools may use that folder).
- Your apps in the Simulator and Xcode's DerivedData (they're normal Xcode builds).

`~/Developer/hotreload-ios/install.sh --uninstall` does the same as `hotreload-ios uninstall` and accepts the same `--all` / `--yes`. It's handy when the command is already gone.

To use it again later: `~/Developer/hotreload-ios/install.sh` (after `uninstall`), or clone the repo again and run `install.sh` (after `uninstall --all`).

---

## 9. Limitations

- **Simulator only.** On a real device you'd have to change the app's code (InjectionIII's `copy_bundle.sh` build phase), which this setup avoids on purpose.
- **Debug builds only.** Release builds optimise across files, and InjectionIII can't inject into that.
- InjectionIII also has a newer successor, [InjectionNext](https://github.com/johnno1962/InjectionNext). Consider it if InjectionIII stops working with a future Xcode.
