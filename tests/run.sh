#!/usr/bin/env bash
# Offline tests for hotreload-ios: no simulator is booted, nothing is built,
# downloaded or installed, and no project is touched. Run from anywhere:
#   tests/run.sh
# It sources hotreload-ios.sh (which then only defines its functions) with HOME
# set to a temporary folder, so the real cache (~/Library/Caches/InjectionNext-cli)
# is never read or written. Needs Xcode (the helper is compiled for the Simulator
# and `simctl list` is read).
set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$(dirname "$TESTS_DIR")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hotreload-ios-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PASSED=0 FAILED=0
ok()   { PASSED=$((PASSED + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAILED=$((FAILED + 1)); printf '  \033[31m✗ %s\033[0m\n' "$1"; if [[ -n "${2:-}" ]]; then printf '%s\n' "$2" | sed 's/^/      /'; fi; }
# check NAME COMMAND...: passes when the command succeeds
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
# same NAME EXPECTED ACTUAL
same()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "expected:"$'\n'"$2"$'\n'"got:"$'\n'"$3"; fi; }
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }
gz()    { gzip -c > "$1"; }   # writes stdin gzip-compressed, as xcodebuild writes its logs

# MARK: - Syntax

section "Syntax"
check "hotreload-ios.sh parses (bash -n)" bash -n "$TOOL/hotreload-ios.sh"
check "install.sh parses (bash -n)" bash -n "$TOOL/install.sh"
check "log-filter.pl compiles (perl -c)" perl -c "$TOOL/log-filter.pl" 2>/dev/null

# MARK: - log-filter.pl

# Runs the filter on $1 with the given environment; prints its output without
# colours, with durations replaced by "N" (they depend on timing).
filter() {
    local input="$1"; shift
    printf '%s\n' "$input" | env HR_PRIME_DIR= HR_VERBOSE= HR_BUNDLE_ID=com.example.App HR_PROJECT_DIR= \
        HR_SOURCE_DIRS= HR_NEW_FILES= "$@" perl "$TOOL/log-filter.pl" \
        | perl -pe 's/\e\[[0-9;]*m//g; s/ in [0-9.]+s\b/ in Ns/'
}

section "log-filter.pl"
same "a save becomes one status line; the app's own output passes" \
"App started
🔥 Injected HomeViewController.swift in Ns · reloaded HomeViewController (Rx bindings reset)
after" \
"$(filter "App started
🔥 🔄 [HomeViewController.swift] Recompiling
🔥 ⚡ Compiled in 512ms
🔥 ✅ Hot reload complete
🔥 AutoReload: reloaded ShopRx.HomeViewController (2 view properties recreated, old Rx bindings disposed)
after")"

same "a status line is finished at the end even without AutoReload's line" \
"🔥 Injected Model.swift in Ns" \
"$(filter "🔥 🔄 [Model.swift] Recompiling
🔥 ✅ Hot reload complete")"

same "a failed compile and InjectionNext's retry are reported once, with the errors" \
"❌ Foo.swift: compile error, not injected. Fix it and save again.
/p/Foo.swift:3:5: error: cannot find 'x' in scope" \
"$(filter "🔥 🔄 [Foo.swift] Recompiling
🔥 ❌ Compilation failed
/p/Foo.swift:3:5: error: cannot find 'x' in scope
🔥 🔄 [Foo.swift] Recompiling
🔥 ❌ Compilation failed
/p/Foo.swift:3:5: error: cannot find 'x' in scope")"

same "noise, the helper's banner and simctl's pid line are hidden" \
"" \
"$(filter "🔥 AutoReload helper loaded: the visible screen reloads after each injection.
🔥  Setting derivedLog: /x/Logs/Build
🔥 Unable to connect to app, running standalone
🔥 Processing command: swift-frontend -frontend -c

com.example.App: 4242")"

same "a SwiftUI notice is shown as is" \
"🔥 AutoReload: App.ContentHost is a SwiftUI screen; it isn't rebuilt automatically." \
"$(filter "🔥 AutoReload: App.ContentHost is a SwiftUI screen; it isn't rebuilt automatically.")"

same "other InjectionNext lines pass through (errors too)" \
"🔥 Something failed badly" \
"$(filter "🔥 Something failed badly")"

: > "$WORK/new-files"
out="$(filter "🔥 ⚠️ Could not locate command for /p/Bar.swift. Rebuild?
🔥 ⚠️ Could not locate command for /p/Bar.swift. Rebuild?" HR_NEW_FILES="$WORK/new-files")"
same "a file with no compile command is handed to the script, once, silently" "" "$out"
same "  … and written to HR_NEW_FILES" "/p/Bar.swift" "$(cat "$WORK/new-files")"

mkdir -p "$WORK/proj/Sources/Deep" "$WORK/proj/Pods/X"
touch "$WORK/proj/Pods/X/New.swift"; sleep 0.05; touch "$WORK/proj/Sources/Deep/New.swift"
: > "$WORK/new-files"
filter "🔥 🔄 [New.swift] Recompiling
🔥 ⚠️ Valid object path not found for New.swift" HR_NEW_FILES="$WORK/new-files" HR_PROJECT_DIR="$WORK/proj" >/dev/null
same "a new file's bare name is resolved to its path in the project, Pods/ skipped" \
"$WORK/proj/Sources/Deep/New.swift" "$(cat "$WORK/new-files")"

mkdir -p "$WORK/prime"
out="$(filter "🔥 InjectionNext: Watching for source changes under /a,$WORK/prime" HR_PRIME_DIR="$WORK/prime")"
same "once InjectionNext watches, the prime file is written and readiness shown" \
"🔥 Hot reload ready: save a .swift file to inject." "$out"
check "  … the prime file exists" test -f "$WORK/prime/hotreload-ios-prime.swift"

same "OPEN_URL: AutoReload's 'opened' line becomes a short one" "🔗 Opened myapp://cart?id=1" \
"$(filter "🔥 AutoReload: opened myapp://cart?id=1")"
same "  … and a link the app can't take is shown as an error" \
"❌ Couldn't open x://y: no app handles its scheme (add it to CFBundleURLTypes in Info.plist)" \
"$(filter "🔥 AutoReload: couldn't open x://y: no app handles its scheme (add it to CFBundleURLTypes in Info.plist)")"

# MARK: - hotreload-ios.sh functions

export HOME="$WORK/home"
mkdir -p "$HOME"
set --
# shellcheck source=../hotreload-ios.sh
source "$TOOL/hotreload-ios.sh"
set +e   # the script turns on errexit; the checks below look at failures themselves

section "Arguments"
parsed="$(set -- run --sim "iPhone 17 Pro" --open-url "myapp://cart?id=1" -e A=1 --env "B=two words" -- -Flag "two words" --sim x
          source "$TOOL/hotreload-ios.sh"
          printf '%s|' "$COMMAND" "$ARG_SIM" "$ARG_OPEN_URL" "${ARG_ENV[@]}" "$ARG_APP_ARGS_GIVEN" "${ARG_APP_ARGS[@]}")"
same "--sim takes a name; --open-url, -e/--env, and everything after -- goes to the app" \
"run|iPhone 17 Pro|myapp://cart?id=1|A=1|B=two words|1|-Flag|two words|--sim|x|" "$parsed"
parsed="$(set -- --; source "$TOOL/hotreload-ios.sh"; printf '%s|%s' "$ARG_APP_ARGS_GIVEN" "${#ARG_APP_ARGS[@]}")"
same "a bare -- gives the app no arguments (overriding APP_ARGS)" "1|0" "$parsed"

section "Small helpers"
same "short_path shortens paths under HOME" "~/a/b" "$(short_path "$HOME/a/b")"
same "short_path leaves other paths alone" "/opt/x" "$(short_path /opt/x)"
parse_list "/dd/App.build/Debug-iphonesimulator/My Kit.build/Objects-normal/arm64/MyKit.SwiftFileList"
same "parse_list: target and module of a target's list" "My Kit|MyKit" "$LIST_TARGET|$LIST_MODULE"
parse_list "/dd/Pkg.build/Debug-iphonesimulator/Pkg-t.build/Objects-normal/arm64/Pkg.SwiftFileList"
same "parse_list: a Swift package's target (-t.build)" "Pkg|Pkg" "$LIST_TARGET|$LIST_MODULE"

section ".hotreload-ios file"
PROJECT_DIR="$WORK/settings"; mkdir -p "$PROJECT_DIR"
printf '# comment\n SCHEME = My App \nCONFIGURATION="Debug-Staging"\nBOGUS=1\n\nVERBOSE=1\nSIM_ID=ABC' > "$PROJECT_DIR/.hotreload-ios"
errors="$(load_project_file 2>&1 >/dev/null)"
load_project_file >/dev/null 2>&1
same "values are trimmed and unquoted; a last line without newline is read" \
"My App|Debug-Staging|1|ABC" "$FILE_SCHEME|$FILE_CONFIGURATION|$FILE_VERBOSE|$FILE_SIM_ID"
check "an unknown key is reported" grep -q "Ignoring unknown key in .hotreload-ios: BOGUS" <<<"$errors"
printf 'OPEN_URL="myapp://cart"\nAPP_ARGS="-Title" "Two words"\nAPP_ENV_API_URL = https://x.example/a=b\nAPP_ENV_DEBUG=1\nSIM_ID=iPhone 17 Pro (iOS 26.5)\n' > "$PROJECT_DIR/.hotreload-ios"
FILE_APP_ENV=()
load_project_file >/dev/null 2>&1
same "OPEN_URL, APP_ARGS (quotes kept), APP_ENV_* and a simulator name are read" \
"myapp://cart|\"-Title\" \"Two words\"|API_URL=https://x.example/a=b|DEBUG=1|iPhone 17 Pro (iOS 26.5)" \
"$FILE_OPEN_URL|$FILE_APP_ARGS|${FILE_APP_ENV[0]}|${FILE_APP_ENV[1]}|$FILE_SIM_ID"

section "Launch settings"
# Runs load_launch_settings in a subshell and prints what it set, then its messages.
launch_settings() {
    ( load_launch_settings >"$WORK/launch.err" 2>&1
      printf '%s|' "$OPEN_URL_ON" "${#APP_LAUNCH_ARGS[@]}" ${APP_LAUNCH_ARGS[@]+"${APP_LAUNCH_ARGS[@]}"} \
                   ${APP_ENV_ARGS[@]+"${APP_ENV_ARGS[@]}"}; echo )
    perl -pe 's/\e\[[0-9;]*m//g' "$WORK/launch.err" 2>/dev/null
}
ARG_OPEN_URL="" OPEN_URL="" ARG_APP_ARGS=() ARG_APP_ARGS_GIVEN=0 APP_ARGS="" ARG_ENV=()
same "from .hotreload-ios: link, quoted arguments split like a shell, environment" \
"myapp://cart|2|-Title|Two words|SIMCTL_CHILD_API_URL=https://x.example/a=b|SIMCTL_CHILD_DEBUG=1|" \
"$(launch_settings 2>/dev/null | head -1)"
same "options win: --open-url, the words after --, a later --env for the same key" \
"x://y|1|-A b|SIMCTL_CHILD_API_URL=https://x.example/a=b|SIMCTL_CHILD_DEBUG=1|SIMCTL_CHILD_DEBUG=0|" \
"$(ARG_OPEN_URL="x://y"; ARG_APP_ARGS=("-A b"); ARG_APP_ARGS_GIVEN=1; ARG_ENV=(DEBUG=0); launch_settings | head -1)"
same "APP_ARGS from the environment beats the file; an empty word is kept" \
"myapp://cart|3|-X|1||" \
"$(APP_ARGS="-X 1 ''"; FILE_APP_ENV=(); launch_settings | head -1)"
out="$(FILE_APP_ENV=(); launch_settings | tail -n +2)"
check "it says what the app gets (arguments quoted as for a shell)" \
    eval 'grep -qF "App arguments: -Title Two\\ words" <<<"$out" && grep -qF "Opens myapp://cart in the app after each launch" <<<"$out"'
check "  … naming environment variables, not their values" \
    eval '[[ "$(launch_settings | grep "App environment")" == *"App environment: API_URL, DEBUG" ]]'
# stops NAME MESSAGE: load_launch_settings (in a subshell, with the settings
# assigned before the call) exits 1 and says MESSAGE.
stops() {
    local out status
    out="$(load_launch_settings 2>&1)"; status=$?
    if [[ $status == 1 ]] && grep -q -- "$2" <<<"$out"; then ok "$1"; else bad "$1" "status $status: $out"; fi
}
(APP_ARGS='-A "oops'; stops "an unmatched quote in APP_ARGS stops it" "Can't split APP_ARGS")
(ARG_OPEN_URL="cart/1"; stops "a link without a scheme stops it" "OPEN_URL needs a full link")
(ARG_ENV=(NOVALUE); stops "--env without = stops it" "needs KEY=VALUE")
(ARG_ENV=(DYLD_INSERT_LIBRARIES=/x); stops "--env can't change DYLD_*/INJECTION_*/HOTRELOAD_* variables" "DYLD_INSERT_LIBRARIES can't be set")
FILE_OPEN_URL="" FILE_APP_ARGS="" FILE_APP_ENV=()
same "nothing set: no link, no arguments, no variables" "|0|" "$(launch_settings | head -1)"

section "Simulator names"
cat > "$WORK/simctl.json" <<'JSON'
{ "runtimes": [
    { "identifier": "rt.iOS-26-5", "name": "iOS 26.5", "version": "26.5", "platform": "iOS", "isAvailable": true,
      "supportedDeviceTypes": [ {"identifier": "dt.17pro"}, {"identifier": "dt.16"}, {"identifier": "dt.14pro"} ] },
    { "identifier": "rt.iOS-27-2", "name": "iOS 27.2", "version": "27.2", "platform": "iOS", "isAvailable": true,
      "supportedDeviceTypes": [ {"identifier": "dt.17pro"}, {"identifier": "dt.16"}, {"identifier": "dt.14pro"} ] },
    { "identifier": "rt.iOS-27-2-special", "name": "iOS 27.2", "version": "27.2", "platform": "iOS", "isAvailable": true,
      "supportedDeviceTypes": [ {"identifier": "dt.14pro"} ] },
    { "identifier": "rt.iOS-28-0", "name": "iOS 28.0", "version": "28.0", "platform": "iOS", "isAvailable": false,
      "supportedDeviceTypes": [ {"identifier": "dt.17pro"} ] },
    { "identifier": "rt.watchOS-12-0", "name": "watchOS 12.0", "version": "12.0", "platform": "watchOS", "isAvailable": true } ],
  "devicetypes": [ {"identifier": "dt.17pro", "name": "iPhone 17 Pro"}, {"identifier": "dt.16", "name": "iPhone 16"},
                   {"identifier": "dt.14pro", "name": "iPhone 14 Pro"} ],
  "devices": {
    "rt.iOS-26-5": [ {"name": "iPhone 17 Pro", "udid": "U-17-265", "state": "Shutdown", "isAvailable": true},
                     {"name": "iPhone 16", "udid": "U-16-265", "state": "Booted", "isAvailable": true},
                     {"name": "Test (2)", "udid": "U-TEST", "state": "Shutdown", "isAvailable": true} ],
    "rt.iOS-27-2": [ {"name": "iPhone 17 Pro", "udid": "U-17-272", "state": "Shutdown", "isAvailable": true},
                     {"name": "iPhone 16", "udid": "U-16-272", "state": "Shutdown", "isAvailable": true},
                     {"name": "iPhone 15", "udid": "U-15-272", "state": "Shutdown", "isAvailable": false} ],
    "rt.iOS-28-0": [ {"name": "iPhone 17 Pro", "udid": "U-17-280", "state": "Shutdown", "isAvailable": true} ],
    "rt.watchOS-12-0": [ {"name": "iPhone 17 Pro", "udid": "U-WATCH", "state": "Booted", "isAvailable": true} ] } }
JSON
match() { match_simulator "$1" < "$WORK/simctl.json"; }
same "a name: the newest iOS (unavailable runtimes and other platforms skipped)" \
    "device|U-17-272|iPhone 17 Pro (iOS 27.2)|2" "$(match "iPhone 17 Pro")"
same "case and spacing don't matter; (iOS x.y) picks the version" \
    "device|U-17-265|iPhone 17 Pro (iOS 26.5)|1" "$(match "iphone  17 PRO (iOS 26.5)")"
same "  … and so does (x.y)" "device|U-17-265|iPhone 17 Pro (iOS 26.5)|1" "$(match "iPhone 17 Pro (26)")"
same "a booted one comes first" "device|U-16-265|iPhone 16 (iOS 26.5)|2" "$(match "iPhone 16")"
same "a name that ends like a version still matches as is" "device|U-TEST|Test (2) (iOS 26.5)|1" "$(match "Test (2)")"
same "only a device type: create it on the newest iOS, the general runtime" \
    "create|dt.14pro|rt.iOS-27-2|iPhone 14 Pro (iOS 27.2)" "$(match "iPhone 14 Pro")"
same "a version it doesn't exist with: the versions it has" \
    "none|iOS 26.5, iOS 27.2|iPhone 17 Pro, iPhone 14 Pro, iPhone 16" "$(match "iPhone 17 Pro (18.0)")"
same "an unknown name: the closest names, closest first" "none||iPhone 16, iPhone 17 Pro, iPhone 14 Pro" "$(match "iPhone 61")"
same "an unavailable simulator doesn't count" "none||iPhone 16, iPhone 17 Pro, iPhone 14 Pro" "$(match "iPhone 15")"

# resolve_simulator_name with simctl replaced: nothing is created for real.
fake_xcrun() {
    xcrun() {
        case "$1 $2" in
            "simctl list")   cat "$WORK/simctl.json" ;;
            "simctl create") echo "$*" >> "$WORK/created"; echo "NEW-UDID" ;;
            *)               return 1 ;;
        esac
    }
}
out="$(fake_xcrun; resolve_simulator_name "iPhone 17 Pro" 2>&1; echo "SIM_ID=$SIM_ID")"
check "resolve_simulator_name: picks the newest and says how to choose another" \
    eval 'grep -q "^SIM_ID=U-17-272$" <<<"$out" && grep -q "2 simulators are named \"iPhone 17 Pro\"; using iPhone 17 Pro (iOS 27.2)" <<<"$out"'
rm -f "$WORK/created"
out="$(fake_xcrun; resolve_simulator_name "iphone 14 pro" 2>&1; echo "SIM_ID=$SIM_ID")"
same "  … creates a missing one with the device type's own name" \
    "simctl create iPhone 14 Pro dt.14pro rt.iOS-27-2" "$(cat "$WORK/created" 2>/dev/null)"
check "  … uses it, and says how to delete it" \
    eval 'grep -q "^SIM_ID=NEW-UDID$" <<<"$out" && grep -q "xcrun simctl delete NEW-UDID" <<<"$out"'
out="$(fake_xcrun; resolve_simulator_name "iPhone 17 Pro (18)" 2>&1)"
check "  … names the versions there are" grep -q 'No "iPhone 17 Pro" simulator with that iOS version. It exists with: iOS 26.5, iOS 27.2' <<<"$out"
out="$(fake_xcrun; resolve_simulator_name "iPhone 61" 2>&1)"
check "  … suggests close names" grep -q 'named "iPhone 61". Did you mean: iPhone 16, ' <<<"$out"
check "is_udid tells UDIDs from names" eval 'is_udid 1F455E9E-0FD1-47C8-8F4E-E78FE232F284 && ! is_udid "iPhone 17 Pro"'

section "Build logs and compile commands"
LOGS_DIR="$WORK/dd/Logs/Build"; mkdir -p "$LOGS_DIR"
COMMANDS_CACHE="$WORK/cache/commands"
fe="/Xcode/usr/bin/swift-frontend -frontend -c"
printf "Build target App\rTarget 'App' in project 'App'\r%s -primary-file /p/A.swift /p/B.swift -module-name App -o a.o\r%s /p/W1.swift /p/W2.swift -module-name Whole -o w.o\r" "$fe" "$fe" \
    | gz "$LOGS_DIR/one.xcactivitylog"
touch -t 202612010000 "$LOGS_DIR/one.xcactivitylog"
same "primary_files lists each command's -primary-file" "/p/A.swift" "$(primary_files)"
check "has_command: yes for a file with a command" has_command /p/A.swift
check "has_command: no for a file without one" eval '! has_command /p/B.swift'
check "the commands are cached" test -s "$COMMANDS_CACHE"
printf '%s -primary-file /p/My\\ File.swift -module-name App\r%s -primary-file /p/C.swift -cache-compile-job llvmcas://1234\r' "$fe" "$fe" \
    | gz "$LOGS_DIR/two.xcactivitylog"
check "a new log invalidates the cache (escaped spaces unescaped)" has_command "/p/My File.swift"
check "a command compiled with Compilation Caching isn't usable" eval '! has_command /p/C.swift'
same "  … but is still listed by primary_files" "1" "$(primary_files | grep -cFx /p/C.swift)"

archive_commands
archive="$LOGS_DIR/$COMMANDS_ARCHIVE_NAME"
check "archive_commands writes the archive" test -s "$archive"
same "  … with each usable command once, cached ones left out" \
"/p/A.swift
/p/My File.swift" \
"$(gunzip -c "$archive" | grep -aoE -- '-primary-file ([^ \\]|\\.)+\.swift' | sed -E 's/^-primary-file //; s/\\(.)/\1/g' | sort)"
same "  … dated 2000, so InjectionNext reads real logs first" "2000" "$(stat -f %Sm -t %Y "$archive")"
archive_commands
same "  … and running it again adds no duplicates" "1" "$(gunzip -c "$archive" | grep -ac -- '-primary-file /p/A.swift ')"

section "Targets and file lists"
APP_BUILD_LOG="$LOGS_DIR/one.xcactivitylog"
CONFIG_DIR="Debug-iphonesimulator" APP_MODULE="App" APP_PATH="$WORK/dd/Products/App.app" TARGET_NAME="App"
SWIFT_FILE_LISTS_GLOB="$WORK/dd/*.build/*-iphonesimulator/*.build/Objects-normal/*/*.SwiftFileList"
mkdir -p "$WORK/dd/App.build/Debug-iphonesimulator/App.build/Objects-normal/arm64" \
         "$WORK/dd/App.build/Debug-iphonesimulator/Other.build/Objects-normal/arm64"
printf '/p/A.swift\n/p/My\\ File.swift\n' > "$WORK/dd/App.build/Debug-iphonesimulator/App.build/Objects-normal/arm64/App.SwiftFileList"
printf '/p/O.swift\n' > "$WORK/dd/App.build/Debug-iphonesimulator/Other.build/Objects-normal/arm64/Other.SwiftFileList"
built_targets
same "built_targets reads the targets the log names" "App" "$BUILT_TARGETS"
check "in_built_target: a file of a built target (escaped in the list)" in_built_target "/p/My File.swift"
check "in_built_target: not a file of a target the build skipped" eval '! in_built_target /p/O.swift'
same "unbuilt_target_of names the skipped target" "Other" "$(unbuilt_target_of /p/O.swift)"
same "unbuilt_target_of: nothing for a file the build compiles" "" "$(unbuilt_target_of /p/A.swift)"
SWIFT_FILE_LISTS_GLOB="$WORK/none/*.SwiftFileList"
check "in_built_target without lists: no by default" eval '! in_built_target /p/X.swift'
check "in_built_target without lists: yes when asked" in_built_target /p/X.swift yes

section "Own files"
PROJECT_DIR="/p" SOURCE_DIRS="/ext/Kit"
same "own_paths keeps the project (not Pods/) and development pods outside it" \
"/p/A.swift
/ext/Kit/K.swift" \
"$(printf '/p/A.swift\n/p/Pods/X/X.swift\n/ext/Kit/K.swift\n/other/O.swift\n' | own_paths)"

section "Reports"
REPORTS_KEPT=3
for i in 1 2 3 4 5; do echo "body $i" | write_report "r$i" "test report" "Why:  test $i" 2>/dev/null; done
same "write_report keeps only the newest REPORTS_KEPT reports" "3" "$(ls "$REPORTS_DIR" | grep -c .)"
newest="$(ls -t "$REPORTS_DIR"/*.txt | head -1)"
check "  … each with the common header and its own lines" \
    eval 'grep -q "^hotreload-ios: test report" "$newest" && grep -q "^Tool:          hotreload-ios $TOOL_VERSION" "$newest" && grep -q "^body 5" "$newest"'

section "Sessions"
mkdir -p "$CACHE_DIR/prime/99999999" "$CACHE_DIR/prime/$$"
touch "$CACHE_DIR/prime/99999999.console.log" "$CACHE_DIR/prime/$$.console.log" "$CACHE_DIR/prime/resave.abc"
clean_stale_sessions
check "clean_stale_sessions removes a gone session's files" eval '[[ ! -e "$CACHE_DIR/prime/99999999" && ! -e "$CACHE_DIR/prime/99999999.console.log" ]]'
check "  … and keeps this session's and other files" eval '[[ -d "$CACHE_DIR/prime/$$" && -e "$CACHE_DIR/prime/$$.console.log" && -e "$CACHE_DIR/prime/resave.abc" ]]'
COMMANDS_CACHE="$CACHE_DIR/prime/$$.commands"; touch "$COMMANDS_CACHE" "$COMMANDS_CACHE.key" "$NEW_FILES"
(cleanup)
check "cleanup removes this session's files" eval '[[ ! -e "$PRIME_DIR" && ! -e "$CONSOLE_LOG" && ! -e "$NEW_FILES" && ! -e "$COMMANDS_CACHE" && ! -e "$COMMANDS_CACHE.key" ]]'

# A terminal that closes without a SIGHUP reaching the script (an expect that
# exits, a killed terminal app): watch_app must stop, not spin reading nothing.
if command -v expect >/dev/null; then
    cat > "$WORK/session.sh" <<'EOF'
#!/bin/bash
export HOME="$1"
tool="$2"
set --
source "$tool/hotreload-ios.sh"
trap quit HUP INT TERM
trap cleanup EXIT
mkdir -p "$PRIME_DIR"; touch "$CONSOLE_LOG"
sleep 1000 &   # stands in for the app
APP_PID=$!; LAUNCHED_AT=$(date +%s)
echo "SESSION $$ $APP_PID"
watch_app
EOF
    cat > "$WORK/session.exp" <<'EOF'
set timeout 10
spawn -ignore HUP bash [lindex $argv 0] [lindex $argv 1] [lindex $argv 2]
expect -re {SESSION (\d+) (\d+)}
puts "$expect_out(1,string) $expect_out(2,string)"
close
EOF
    mkdir -p "$WORK/home2"
    read -r spid sapp < <(expect -f "$WORK/session.exp" "$WORK/session.sh" "$WORK/home2" "$TOOL" 2>/dev/null | tail -1)
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do kill -0 "$spid" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$spid" 2>/dev/null; then
        bad "a session whose terminal closed stops by itself" "still running, CPU $(ps -o %cpu= -p "$spid")%"
        kill "$spid" 2>/dev/null
    else
        ok "a session whose terminal closed stops by itself"
    fi
    check "  … stopping the app and removing its files" \
        eval '! kill -0 "$sapp" 2>/dev/null && [[ -z "$(ls -A "$WORK/home2/Library/Caches/InjectionNext-cli/prime" 2>/dev/null)" ]]'
    kill "$sapp" 2>/dev/null

    # And with the terminal open, timeouts of the key reader don't end it: it
    # waits for q.
    cat > "$WORK/session-q.exp" <<'EOF'
set timeout 4
spawn bash [lindex $argv 0] [lindex $argv 1] [lindex $argv 2]
expect -re {SESSION \d+ \d+}
expect {
    "Stopping" { puts "ENDED EARLY"; exit 1 }
    eof        { puts "ENDED EARLY"; exit 1 }
    timeout    { }
}
send "q"
set timeout 10
expect {
    "Stopping" { expect eof; puts "QUIT OK" }
    timeout    { puts "NO QUIT"; exit 1 }
}
EOF
    mkdir -p "$WORK/home3"
    out="$(expect -f "$WORK/session-q.exp" "$WORK/session.sh" "$WORK/home3" "$TOOL" 2>&1 | tr -d '\r' | tail -1)"
    same "with the terminal open it keeps running, then q quits it" "QUIT OK" "$out"
else
    echo "  (expect not found: terminal-close check skipped)"
fi

section "Guards"
out="$(INJECTION_APP="$WORK/Elsewhere/InjectionNext.app"; INJECTION_LIB="$INJECTION_APP/Contents/Resources/iOSInjection.bundle/iOSInjection"; ensure_injection 2>&1)"
check "ensure_injection never downloads outside the cache folder" eval 'grep -q "No iOSInjection bundle in" <<<"$out" && [[ ! -e "$WORK/Elsewhere" ]]'
out="$(SIM_ID=00000000-0000-0000-0000-000000000000; ARG_SIM="$SIM_ID"; ensure_simulator 2>&1)"
check "ensure_simulator refuses a UDID that doesn't exist" grep -q "No available simulator with UDID 00000000-" <<<"$out"
out="$(build_app() { return 0; }; APP_PATH="$WORK/missing.app"; build_and_install 2>&1)"
check "a failed install isn't reported as a failed build" eval 'grep -q "Couldn.t install the app" <<<"$out" && ! grep -q "Build failed" <<<"$out"'
out="$(build_app() { return 1; }; build_and_install 2>&1)"
check "a failed build is reported as one" grep -q "Build failed. Fix the code" <<<"$out"

section "Helper"
HELPER_LIB="$WORK/AutoReload.dylib"
if ensure_helper >/dev/null 2>&1; then
    ok "AutoReload.dylib builds with -Werror -Wall"
    same "  … for both simulator architectures" "x86_64 arm64" "$(lipo -archs "$HELPER_LIB")"
    check "  … with the interposing section" eval 'otool -l "$HELPER_LIB" | grep -q "sectname __interpose"'
    check "  … and isn't rebuilt when nothing changed" eval '[[ -z "$(ensure_helper 2>&1)" ]]'
else
    bad "AutoReload.dylib builds with -Werror -Wall" "$(ensure_helper 2>&1 | tail -20)"
fi

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
(( FAILED == 0 ))
