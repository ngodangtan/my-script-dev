#!/usr/bin/env bash
# hotreload-ios: hot reload any iOS app in the Simulator with InjectionNext,
# without adding anything to the project.
#
#   cd MyApp && hotreload-ios            build, launch with hot reload, stream logs
#   hotreload-ios launch                 relaunch the last build (no rebuild)
#   hotreload-ios setup                  only download InjectionNext + build the helper
#   hotreload-ios uninstall [--all]      remove the command and downloads (--all: this folder too)
#   hotreload-ios version                this tool's version, where it is installed, and whether GitHub has a newer one
#   hotreload-ios --version              only the version line
#   hotreload-ios --help                 all options
#
# While it runs:  r = restart (rebuild changed files + relaunch)   q = quit
# Each save prints one line: "🔥 Injected X.swift in 0.6s" or "❌ X.swift: compile error".
# Your first save after a launch works too (see log-filter.pl).
# If the app stops on its own (e.g. a crash), it says why (and saves a report),
# then rebuilds and relaunches it.
# Saving a new or renamed .swift file rebuilds and relaunches it too.
#
# How it works:
#   1. Finds the .xcworkspace / .xcodeproj in the current folder (or a parent),
#      the app scheme, and the app target's bundle id from its build settings.
#   2. Builds with xcodebuild, passing the settings injection needs on the
#      command line (the project file is never edited):
#        EMIT_FRONTEND_COMMAND_LINES=YES  (InjectionNext reads compile commands from the build log)
#        OTHER_LDFLAGS += -Xlinker -interposable  (lets struct/final methods be replaced)
#                         -Xlinker -no_deduplicate  (keeps -interposable from binding merged
#                                                    functions by name; DECISIONS.md D24)
#   3. Launches the app with DYLD_INSERT_LIBRARIES set to InjectionNext's
#      iOSInjection bundle and the AutoReload helper. You don't need the
#      InjectionNext package or `Bundle(path:).load()` in your code, and you don't
#      need to open InjectionNext.app: when the bundle finds no app to connect to,
#      it runs "standalone" (InjectionLite), watching files and recompiling
#      inside the simulator. Like Xcode's ⌘R, it also sets DYLD_FRAMEWORK_PATH
#      and DYLD_LIBRARY_PATH to the folders the frameworks were built in.
#   4. Edit a .swift file in any editor and save: the change is injected and the
#      visible screen is rebuilt.
#
# Settings, highest priority first: command-line flags, environment variables,
# a `.hotreload-ios` file in the project folder (KEY=VALUE lines), auto-detection.
set -euo pipefail

# This tool's version (semantic versioning, see DECISIONS.md D19). Bump it with every change you release.
TOOL_VERSION="1.6.0"

log() { printf '\033[1;35m▸ %s\033[0m\n' "$*"; }
err() { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; }
die() { err "$*"; exit 1; }

usage() {
    printf 'hotreload-ios %s: ' "$TOOL_VERSION"
    cat <<'EOF'
hot reload an iOS app in the Simulator with InjectionNext (no project changes)

Usage:  hotreload-ios [run|launch|setup|uninstall|version] [options] [-- app arguments]

Commands:
  run       (default) build, install and launch with hot reload
  launch    reinstall and relaunch the last build, without building
  setup     only download InjectionNext and build the helper
  uninstall remove the hotreload-ios command and the InjectionNext download
            (asks first; stops hotreload-ios running in other terminals;
             --all also deletes the tool folder, -y skips the question)
  version   print this tool's version, where it is installed, and whether the
            GitHub repository it was cloned from has a newer one

Options:
  -p, --project PATH        project folder, .xcodeproj or .xcworkspace (default: current folder or a parent)
  -s, --scheme NAME         scheme to build (default: the only scheme, or ask)
      --sim NAME|UDID       simulator to run on, e.g. "iPhone 17 Pro" or "iPhone 17 Pro (iOS 26.5)"
                            (default: the open one, or ask); a device type with no simulator yet is created
      --open-url URL        open this link in the app each time it has launched (e.g. myapp://cart)
  -e, --env KEY=VALUE       set an environment variable in the app (repeatable)
  -- ARGS…                  launch arguments for the app (e.g. -- -FeatureX YES)
  -c, --configuration NAME  build configuration (default: the one the scheme's Run action uses)
  -v, --verbose             also show InjectionNext's raw log lines
      --all                 with uninstall: also delete the tool folder
  -y, --yes                 with uninstall: don't ask for confirmation
  -V, --version             only print the version line (no update check)
  -h, --help                show this help

While it runs:  r = restart app (rebuild changed files)   q = quit
Saving a new or renamed .swift file rebuilds and relaunches the app by itself (AUTO_RESTART=0 turns that off).

Environment variables: SCHEME, SIM_ID, CONFIGURATION, VERBOSE, AUTO_RESTART, OPEN_URL, APP_ARGS, CRASH_WINDOW,
  INJECTION_APP, INJECTION_VERSION, SIMCTL_CHILD_<KEY> (passed to the app as <KEY>),
  HOTRELOAD_NETWORK_GUARD=0 (let InjectionNext use the network),
  HOTRELOAD_HIDE_XCTEST=0 (let the app see XCTest, which InjectionNext loads), HOTRELOAD_SKIP_VERIFY=1 (skip the file check).
Project defaults: a `.hotreload-ios` file in the project folder with lines like
  SCHEME=MyApp
  CONTAINER=MyApp.xcworkspace
  SIM_ID=iPhone 17 Pro                      (a name or a UDID)
  CONFIGURATION=Debug-Staging
  VERBOSE=1
  AUTO_RESTART=0
  OPEN_URL=myapp://cart
  APP_ARGS=-FeatureX YES -Title "Two words"
  APP_ENV_API_URL=https://staging.example.com   (the app gets API_URL)
EOF
}

# The command is usually a symlink (e.g. ~/.local/bin/hotreload): find the real folder.
resolve_dir() {
    local path="$1" dir
    while [[ -L "$path" ]]; do
        dir="$(cd "$(dirname "$path")" && pwd)"
        path="$(readlink "$path")"
        [[ "$path" == /* ]] || path="$dir/$path"
    done
    cd "$(dirname "$path")" && pwd
}
TOOL_DIR="$(resolve_dir "${BASH_SOURCE[0]}")"

# MARK: - Arguments

COMMAND="run"
ARG_PROJECT="" ARG_SCHEME="" ARG_SIM="" ARG_CONFIGURATION=""
ARG_ALL=0 ARG_YES=0 ARG_VERBOSE="" ARG_OPEN_URL=""
ARG_ENV=() ARG_APP_ARGS=() ARG_APP_ARGS_GIVEN=0
while (( $# )); do
    case "$1" in
        run|launch|setup|uninstall|version) COMMAND="$1" ;;
        -V|--version)       COMMAND="version-line" ;;
        -p|--project)       ARG_PROJECT="${2:?--project needs a path}"; shift ;;
        -s|--scheme)        ARG_SCHEME="${2:?--scheme needs a name}"; shift ;;
        --sim)              ARG_SIM="${2:?--sim needs a simulator name or UDID}"; shift ;;
        --open-url)         ARG_OPEN_URL="${2:?--open-url needs a URL}"; shift ;;
        -e|--env)           ARG_ENV+=("${2:?--env needs KEY=VALUE}"); shift ;;
        --)                 shift; ARG_APP_ARGS=("$@"); ARG_APP_ARGS_GIVEN=1; break ;;
        -c|--configuration) ARG_CONFIGURATION="${2:?--configuration needs a name}"; shift ;;
        -v|--verbose)       ARG_VERBOSE=1 ;;
        --all)              ARG_ALL=1 ;;
        -y|--yes)           ARG_YES=1 ;;
        -h|--help)          usage; exit 0 ;;
        *)                  die "Unknown argument: $1 (see hotreload-ios --help)" ;;
    esac
    shift
done

PINNED_VERSION="2.0.2RC6"   # the audited release (hashes below)
INJECTION_VERSION="${INJECTION_VERSION:-$PINNED_VERSION}"
CACHE_DIR="$HOME/Library/Caches/InjectionNext-cli"
OLD_CACHE_DIR="$HOME/Library/Caches/InjectionIII-cli"   # used before the move to InjectionNext
if [[ -z "${INJECTION_APP:-}" ]]; then
    # An installed InjectionNext.app only if it has the bundle (an old one may not):
    # ensure_injection only downloads into the cache folder.
    if [[ -f /Applications/InjectionNext.app/Contents/Resources/iOSInjection.bundle/iOSInjection ]]; then
        INJECTION_APP=/Applications/InjectionNext.app
    else
        INJECTION_APP="$CACHE_DIR/$INJECTION_VERSION/InjectionNext.app"
    fi
fi
INJECTION_LIB="$INJECTION_APP/Contents/Resources/iOSInjection.bundle/iOSInjection"
HELPER_LIB="$CACHE_DIR/AutoReload.dylib"
DERIVED_DATA="$HOME/Library/Developer/Xcode/DerivedData"
SIM_PLATFORM_DEV="$(xcode-select -p 2>/dev/null || echo /Applications/Xcode.app/Contents/Developer)/Platforms/iPhoneSimulator.platform/Developer"

# MARK: - Small helpers

# Asks the user to pick one of several items. Sets PICKED to the chosen index.
#   $1 = question, $2 = default index, rest = labels
PICKED=0
choose() {
    local question="$1" default="$2"; shift 2
    local labels=("$@") i choice
    log "$question"
    for i in "${!labels[@]}"; do
        printf '   %d) %s\n' $((i + 1)) "${labels[$i]}"
    done
    read -r -p "   Choose [$((default + 1))]: " choice || true
    choice="${choice:-$((default + 1))}"
    [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#labels[@]} )) \
        || die "Invalid choice: $choice"
    PICKED=$((choice - 1))
}

is_interactive() { [[ -t 0 && -t 1 ]]; }

# A path under your home folder written as ~/…, to keep messages short.
short_path() {
    if [[ "$1" == "$HOME/"* ]]; then printf '~/%s' "${1#"$HOME"/}"; else printf '%s' "$1"; fi
}

# Reports (why the app stopped, D23; why a file has no compile command, D30).
REPORTS_DIR="$CACHE_DIR/reports"
REPORTS_KEPT=20

# Saves a report and prints its summary, indented, with the report's path.
#   $1 = file name suffix   $2 = title   $3 = summary
# The report's own lines come on stdin, after a common header. Only the newest
# REPORTS_KEPT reports are kept.
write_report() {
    local name="$1" title="$2" summary="$3" report
    mkdir -p "$REPORTS_DIR"
    report="$REPORTS_DIR/$(date +%Y-%m-%d-%H%M%S)-$name.txt"
    {
        echo "hotreload-ios: $title"
        echo
        echo "Date:          $(date '+%Y-%m-%d %H:%M:%S %z')"
        echo "Tool:          hotreload-ios $TOOL_VERSION · InjectionNext $INJECTION_VERSION ($INJECTION_APP)"
        echo "Xcode:         $(xcodebuild -version 2>/dev/null | paste -sd' ' - || true)"
        cat
    } > "$report"
    { ls -t "$REPORTS_DIR"/*.txt 2>/dev/null || true; } | tail -n +$((REPORTS_KEPT + 1)) \
        | while IFS= read -r old; do rm -f "$old"; done
    sed 's/^/   /' <<<"$summary" >&2
    printf '   Details:      %s\n' "$(short_path "$report")" >&2
}

# MARK: - InjectionNext + helper

# Standalone mode (used here, with no InjectionNext.app running) is only tested
# on Apple Silicon. hw.optional.arm64 is 1 on Apple Silicon even when the shell
# runs under Rosetta.
check_mac() {
    if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != "1" ]]; then
        err "This is an Intel Mac. hotreload-ios is only tested on Apple Silicon. If saves aren't injected,"
        err "open InjectionNext.app and pick the project folder with its \"…or Watch Project\" menu item."
    fi
}

# While InjectionNext.app runs, the bundle connects to it instead of running
# standalone, so this command's file watcher, status lines and first-save fix
# don't apply.
check_injection_app_not_running() {
    if pgrep -xq InjectionNext; then
        err "InjectionNext.app is running. Your app will connect to it instead of hot reloading through this command."
        err "Quit InjectionNext.app (menu bar icon › Quit), then press r."
    fi
}

ensure_injection() {
    if [[ -f "$INJECTION_LIB" ]]; then return; fi
    # Only ever download into the cache: a copy elsewhere (INJECTION_APP) is yours.
    [[ "$INJECTION_APP" == "$CACHE_DIR/$INJECTION_VERSION/InjectionNext.app" ]] \
        || die "No iOSInjection bundle in $INJECTION_APP. Reinstall it, or unset INJECTION_APP to use the download in $CACHE_DIR."
    log "Downloading InjectionNext $INJECTION_VERSION → $(dirname "$INJECTION_APP")"
    local dest; dest="$(dirname "$INJECTION_APP")"
    mkdir -p "$dest"
    local zip="$dest/InjectionNext.zip" unpacked expected actual
    curl -fL --proto '=https' --tlsv1.2 --progress-bar -o "$zip" \
        "https://github.com/johnno1962/InjectionNext/releases/download/$INJECTION_VERSION/InjectionNext.zip" \
        || { rm -f "$zip"; die "Couldn't download InjectionNext $INJECTION_VERSION. Check the network and try again."; }
    # Check the download before unpacking it.
    expected="$(known_zip_sha256 "$INJECTION_VERSION")"
    if [[ -n "$expected" ]]; then
        actual="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
        if [[ "$actual" != "$expected" ]]; then
            rm -f "$zip"
            die "The InjectionNext download doesn't match the published release (SHA-256 $actual, expected $expected). Nothing was installed."
        fi
    fi
    # Unpack next to it, then move the app in, so an interrupted unpack leaves no half app.
    unpacked="$(mktemp -d "$dest/.unpack.XXXXXX")"
    if ! ditto -x -k "$zip" "$unpacked" || [[ ! -f "$unpacked/InjectionNext.app/Contents/Resources/iOSInjection.bundle/iOSInjection" ]]; then
        rm -rf "$unpacked" "$zip"
        die "iOSInjection bundle not found in the InjectionNext $INJECTION_VERSION download. Nothing was installed."
    fi
    rm -rf "$INJECTION_APP"
    mv "$unpacked/InjectionNext.app" "$INJECTION_APP"
    rm -rf "$unpacked" "$zip"
}

# MARK: - Security checks on InjectionNext
#
# InjectionNext's code runs inside your app, so before each launch the files that
# get loaded are checked:
#   - Known release (PINNED_VERSION): the loaded binary must match the published
#     release byte for byte (SHA-256). Any change, e.g. tampering in the cache
#     folder, stops the launch.
#   - Any other copy (INJECTION_APP / INJECTION_VERSION): it must carry a valid
#     Apple signature from InjectionNext's author (Team ID below), and it must not
#     use the higher-level network APIs (URLSession etc.) that the guard can't
#     attribute to it.
# At runtime, NetworkGuard.c (in the helper) only lets InjectionNext reach this Mac.

INJECTION_TEAM_ID="9V5A8WE85E"   # Developer ID Application: John Holdsworth

# SHA-256 of InjectionNext.zip as published on GitHub (the release's asset digest).
known_zip_sha256() {
    case "$1" in
        2.0.2RC6) echo d15862e31df0cffa893cfa37900f60ced957bb3554fcded475af35e4352b52f8 ;;
    esac
}

# SHA-256 of the binaries the app loads, taken from that same release.
# (SwiftTrace is built into iOSInjection in InjectionNext; there are no frameworks.)
KNOWN_BINARY_COUNT=1
known_binary_sha256() {
    case "$1" in
        iOSInjection) echo 9dd8120efbad0074093591fa0c12604038230b1e54193d22cbdf05f969a7484c ;;
    esac
}

# Prints the code files inside the iOSInjection bundle (the binary + any frameworks).
injection_binaries() {
    local bundle; bundle="$(dirname "$INJECTION_LIB")"
    echo "$INJECTION_LIB"
    find "$bundle/Frameworks" -type f -perm -u+x -path '*.framework/*' ! -name '*.h' 2>/dev/null || true
}

verify_injection() {
    if [[ "${HOTRELOAD_SKIP_VERIFY:-}" == 1 ]]; then
        err "Not checking the InjectionNext files (HOTRELOAD_SKIP_VERIFY=1)."
        return 0
    fi
    local bundle file name expected actual all_known=1 count=0
    bundle="$(dirname "$INJECTION_LIB")"
    while IFS= read -r file; do
        count=$((count + 1))
        name="$(basename "$file")"
        expected="$(known_binary_sha256 "$name")"
        actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
        if [[ -z "$expected" || "$actual" != "$expected" ]]; then
            all_known=0
            # A file with a known name but different content is only acceptable
            # when using a different InjectionNext on purpose.
            if [[ -n "$expected" && "$INJECTION_APP" == "$CACHE_DIR/$PINNED_VERSION/"* ]]; then
                die "InjectionNext file changed since download: $file
  Delete $CACHE_DIR/$PINNED_VERSION and run hotreload-ios setup to download it again."
            fi
        fi
    done < <(injection_binaries)
    (( count == KNOWN_BINARY_COUNT && all_known )) && return 0

    # Not the pinned release: check who signed it and which network APIs it uses.
    local team
    codesign --verify --deep --strict "$bundle" 2>/dev/null \
        || die "InjectionNext at $INJECTION_APP has no valid code signature, so it may have been modified. Not loading it."
    team="$(codesign -dv "$bundle" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$team" == "$INJECTION_TEAM_ID" ]] \
        || die "InjectionNext at $INJECTION_APP is signed by team '${team:-none}', not by InjectionNext's author ($INJECTION_TEAM_ID). Not loading it."
    local apis=""
    while IFS= read -r file; do
        apis+="$(nm -u "$file" 2>/dev/null | grep -E 'NSURLSession|NSURLConnection|URLSession|CFNetwork|CFStream|CFSocket|CFHTTP|_nw_|Network10|WebSocket' | sort -u || true)"
    done < <(injection_binaries)
    if [[ -n "$apis" ]]; then
        err "This InjectionNext uses network APIs that hotreload-ios can't restrict:"
        printf '   %s\n' $(sort -u <<<"$apis" | head -10) >&2
        die "Not loading it. Use the default release ($PINNED_VERSION in $CACHE_DIR), or set HOTRELOAD_SKIP_VERIFY=1 if you trust this copy."
    fi
    log "InjectionNext at $INJECTION_APP: signed by its author; not the audited release, the network guard still applies."
}

ensure_helper() {
    local srcs=("$TOOL_DIR/AutoReload.m" "$TOOL_DIR/NetworkGuard.c" "$TOOL_DIR/XCTestGuard.m") src fresh=1
    for src in "${srcs[@]}" "$TOOL_DIR/Interpose.h"; do
        [[ -f "$HELPER_LIB" && "$HELPER_LIB" -nt "$src" ]] || fresh=0
    done
    (( fresh )) && return 0
    log "Building AutoReload helper"
    mkdir -p "$CACHE_DIR"
    xcrun -sdk iphonesimulator clang -fobjc-arc -dynamiclib -Werror -Wall \
        -arch arm64 -arch x86_64 -mios-simulator-version-min=15.0 \
        -framework UIKit -framework Foundation \
        -install_name @rpath/AutoReload.dylib \
        -o "$HELPER_LIB" "${srcs[@]}"
}

# MARK: - Project

PROJECT_DIR="" CONTAINER="" CONTAINER_ARGS=() SCHEME_NAME="" CONFIG_NAME=""
FILE_SCHEME="" FILE_CONTAINER="" FILE_SIM_ID="" FILE_CONFIGURATION="" FILE_VERBOSE="" FILE_AUTO_RESTART=""
FILE_OPEN_URL="" FILE_APP_ARGS="" FILE_APP_ENV=()

# Finds the folder holding the .xcworkspace / .xcodeproj: --project, else the
# current folder or the nearest parent that has one.
find_project_dir() {
    local dir="${ARG_PROJECT:-$PWD}"
    if [[ "$dir" == *.xcodeproj || "$dir" == *.xcworkspace ]]; then
        CONTAINER="$(cd "$dir" && pwd -P)"
        dir="$(dirname "$CONTAINER")"
    fi
    [[ -d "$dir" ]] || die "Not a folder: $dir"
    dir="$(cd "$dir" && pwd -P)"
    while [[ "$dir" != "/" ]]; do
        if compgen -G "$dir/*.xcworkspace" >/dev/null || compgen -G "$dir/*.xcodeproj" >/dev/null; then
            PROJECT_DIR="$dir"
            return
        fi
        [[ -n "$ARG_PROJECT" ]] && break
        dir="$(dirname "$dir")"
    done
    die "No .xcodeproj or .xcworkspace found in ${ARG_PROJECT:-$PWD} or its parent folders. Run hotreload-ios inside your project folder, or pass --project."
}

# Reads KEY=VALUE lines from <project>/.hotreload-ios (no shell code is run).
load_project_file() {
    local file="$PROJECT_DIR/.hotreload-ios" key value raw
    if [[ ! -f "$file" && -f "$PROJECT_DIR/.hotreload" ]]; then
        file="$PROJECT_DIR/.hotreload"   # name used before the rename
        err "Reading $file. Rename it to .hotreload-ios; the old name will stop working in a later version."
    fi
    [[ -f "$file" ]] || return 0
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        key="$(tr -d '[:space:]' <<<"$key")"
        value="${value#"${value%%[![:space:]]*}"}"; value="${value%"${value##*[![:space:]]}"}"
        raw="$value"   # APP_ARGS keeps its quotes: they group words
        value="${value%\"}"; value="${value#\"}"
        case "$key" in
            SCHEME)        FILE_SCHEME="$value" ;;
            CONTAINER)     FILE_CONTAINER="$value" ;;
            SIM_ID)        FILE_SIM_ID="$value" ;;
            CONFIGURATION) FILE_CONFIGURATION="$value" ;;
            VERBOSE)       FILE_VERBOSE="$value" ;;
            AUTO_RESTART)  FILE_AUTO_RESTART="$value" ;;
            OPEN_URL)      FILE_OPEN_URL="$value" ;;
            APP_ARGS)      FILE_APP_ARGS="$raw" ;;
            APP_ENV_?*)    FILE_APP_ENV+=("${key#APP_ENV_}=$value") ;;
            ''|\#*)        ;;
            *)             err "Ignoring unknown key in $(basename "$file"): $key" ;;
        esac
    done < "$file"
    log "Using settings from $file"
}

# InjectionNext's file watcher ignores some locations; warn early.
check_project_location() {
    case "$PROJECT_DIR/" in
        "$HOME/Library/"*|/tmp/*|/private/tmp/*|/private/var/*|*/.*/*)
            err "InjectionNext ignores files under ~/Library, /tmp and hidden folders, so saves in"
            err "$PROJECT_DIR won't be injected. Move the project to a normal folder (e.g. ~/Developer)." ;;
    esac
}

# Picks the .xcworkspace (preferred, e.g. CocoaPods) or .xcodeproj.
choose_container() {
    local candidates=() labels=() c
    if [[ -z "$CONTAINER" && -n "$FILE_CONTAINER" ]]; then
        CONTAINER="$PROJECT_DIR/$FILE_CONTAINER"
        [[ -e "$CONTAINER" ]] || die ".hotreload-ios: CONTAINER not found: $CONTAINER"
    fi
    if [[ -z "$CONTAINER" ]]; then
        for c in "$PROJECT_DIR"/*.xcworkspace; do [[ -e "$c" ]] && candidates+=("$c"); done
        if (( ${#candidates[@]} == 0 )); then
            for c in "$PROJECT_DIR"/*.xcodeproj; do [[ -e "$c" ]] && candidates+=("$c"); done
        fi
        if (( ${#candidates[@]} == 1 )); then
            CONTAINER="${candidates[0]}"
        elif is_interactive; then
            for c in "${candidates[@]}"; do labels+=("$(basename "$c")"); done
            choose "Several projects/workspaces found. Which one?" 0 "${labels[@]}"
            CONTAINER="${candidates[$PICKED]}"
            log "Tip: add CONTAINER=$(basename "$CONTAINER") to $PROJECT_DIR/.hotreload-ios to skip this question."
        else
            die "Several projects/workspaces in $PROJECT_DIR. Use --project or CONTAINER= in .hotreload-ios."
        fi
    fi
    if [[ "$CONTAINER" == *.xcworkspace ]]; then
        CONTAINER_ARGS=(-workspace "$CONTAINER")
    else
        CONTAINER_ARGS=(-project "$CONTAINER")
    fi
}

# Picks the scheme: --scheme, SCHEME, .hotreload-ios, the only one, or ask.
# Only app schemes are offered (D21): a scheme whose .xcscheme file launches an
# .app. In a CocoaPods workspace that hides every pod's scheme. The scheme named
# like the project is offered first.
choose_scheme() {
    SCHEME_NAME="${ARG_SCHEME:-${SCHEME:-$FILE_SCHEME}}"
    [[ -n "$SCHEME_NAME" ]] && return 0
    local schemes=() line hidden=0
    while IFS= read -r line; do
        if [[ "$line" == HIDDEN=* ]]; then
            hidden="${line#HIDDEN=}"
        elif [[ -n "$line" ]]; then
            schemes+=("$line")
        fi
    done < <(xcodebuild -list -json "${CONTAINER_ARGS[@]}" 2>/dev/null | list_app_schemes "$CONTAINER" || true)
    (( ${#schemes[@]} > 0 )) || die "No schemes found in $(basename "$CONTAINER"). Open it in Xcode once (or share a scheme) and try again."
    if (( hidden > 0 )); then
        log "Showing app schemes only; $hidden other schemes (pods, tests, frameworks) hidden. Use --scheme NAME for one of those."
    fi
    if (( ${#schemes[@]} == 1 )) || ! is_interactive; then
        SCHEME_NAME="${schemes[0]}"
        (( ${#schemes[@]} == 1 )) || log "Several schemes; using $SCHEME_NAME (use --scheme to choose)."
    else
        choose "Which scheme should be built?" 0 "${schemes[@]}"
        SCHEME_NAME="${schemes[$PICKED]}"
        log "Tip: add SCHEME=$SCHEME_NAME to $PROJECT_DIR/.hotreload-ios to skip this question."
    fi
}

# Reads `xcodebuild -list -json` on stdin; prints the schemes to offer, one per
# line, then HIDDEN=<n>. $1 = the .xcworkspace or .xcodeproj.
#   app:   its .xcscheme (shared or user, in the container or any project the
#          workspace references) launches an .app → offered.
#   dep:   in a project under a Pods/ folder, or named Pods-* → hidden.
#   other: anything else (framework/test scheme, or a scheme Xcode generates on
#          the fly, which has no file) → offered only if there's no app scheme.
# If nothing is left, every scheme is offered, so a scheme is never lost.
list_app_schemes() {
    /usr/bin/python3 -c '
import glob, json, os, sys
import xml.etree.ElementTree as ET

container = sys.argv[1].rstrip("/")
try:
    info = json.load(sys.stdin)
except ValueError:
    sys.exit()
schemes = (info.get("workspace") or info.get("project") or {}).get("schemes", [])

def resolve(location, group_dir, ws_dir):
    kind, _, path = location.partition(":")
    if kind == "group":
        return os.path.join(group_dir, path)
    if kind == "container":
        return os.path.join(ws_dir, path)
    if kind == "absolute":
        return path
    return None

projects = []
if container.endswith(".xcodeproj"):
    projects.append(container)
else:
    ws_dir = os.path.dirname(container)
    def walk(node, group_dir):
        for child in node:
            loc = resolve(child.get("location", ""), group_dir, ws_dir)
            if child.tag == "Group":
                walk(child, loc or group_dir)
            elif child.tag == "FileRef" and loc and loc.endswith(".xcodeproj"):
                projects.append(os.path.normpath(loc))
    try:
        walk(ET.parse(os.path.join(container, "contents.xcworkspacedata")).getroot(), ws_dir)
    except (OSError, ET.ParseError):
        pass

# Scheme name → (file, project). Shared schemes win over user schemes.
files = {}
for owner in [container] + projects:
    for sub in ("xcshareddata/xcschemes", "xcuserdata/*.xcuserdatad/xcschemes"):
        for f in sorted(glob.glob(os.path.join(glob.escape(owner), sub, "*.xcscheme"))):
            files.setdefault(os.path.basename(f)[:-len(".xcscheme")], (f, owner))

def launches_app(path):
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError):
        return False
    refs = root.findall("./LaunchAction/BuildableProductRunnable/BuildableReference")
    if not refs:
        refs = [e.find("BuildableReference") for e in root.findall("./BuildAction/BuildActionEntries/BuildActionEntry")
                if e.get("buildForRunning") == "YES"]
    return any(r is not None and (r.get("BuildableName") or "").endswith(".app") for r in refs)

def is_dep(name, owner):
    if name.startswith("Pods-"):
        return True
    return owner is not None and "Pods" in os.path.relpath(owner, os.path.dirname(container)).split(os.sep)[:-1]

apps, others = [], []
for s in schemes:
    f, owner = files.get(s, (None, None))
    if f and launches_app(f):
        apps.append(s)
    elif not is_dep(s, owner):
        others.append(s)
offered = apps or others or schemes
base = os.path.basename(container).rsplit(".", 1)[0]
offered.sort(key=lambda s: (s != base, s.lower()))
print("\n".join(offered))
print("HIDDEN=%d" % (len(schemes) - len(offered)))
' "$1"
}

# Prints the build configurations of an .xcodeproj as "A, B, C". Read from the
# project file: `xcodebuild -list -project` would resolve the project's Swift
# packages a second time when the build goes through a workspace.
list_configurations() {
    plutil -convert json -o - "$1/project.pbxproj" 2>/dev/null | /usr/bin/python3 -c '
import json, sys
try:
    objects = json.load(sys.stdin)
    root = objects["objects"][objects["rootObject"]]
    configs = objects["objects"][root["buildConfigurationList"]]["buildConfigurations"]
    print(", ".join(objects["objects"][c]["name"] for c in configs))
except (ValueError, KeyError):
    pass
' || true
}

# The end of what xcodebuild wrote to stderr ($1), indented, after a newline; nothing
# if it wrote nothing. Removes the file.
xcodebuild_errors() {
    local lines
    lines="$(grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -12 | sed 's/^/    /' || true)"
    rm -f "$1"
    if [[ -n "$lines" ]]; then printf '\n  xcodebuild said:\n%s' "$lines"; fi
}

# Reads the app target's build settings: built app path, bundle id, build logs
# folder, the target's Swift file list and the build configuration.
#
# The configuration (D22): with none given (--configuration, CONFIGURATION,
# .hotreload-ios), xcodebuild is asked without -configuration and answers with the
# one the scheme's Run action uses, as Xcode's Run button does. That name is then
# passed to every build. A name the app's project doesn't have is refused here:
# xcodebuild would silently build the app with the project's default
# configuration (often a Release one) and the Swift packages with the given name.
APP_PATH="" BUNDLE_ID="" LOGS_DIR="" SWIFT_FILE_LISTS_GLOB="" CONFIG_DIR="" APP_MODULE="" TARGET_NAME=""
load_build_settings() {
    local key value actual_config="" project_file="" config_args=() available
    local errors="$CACHE_DIR/prime/$$.settings-errors"   # xcodebuild's stderr, shown if it fails
    mkdir -p "$CACHE_DIR/prime"
    if [[ -n "$CONFIG_NAME" ]]; then config_args=(-configuration "$CONFIG_NAME"); fi
    while IFS='=' read -r key value; do
        case "$key" in
            APP_PATH)  APP_PATH="$value" ;;
            BUNDLE_ID) BUNDLE_ID="$value" ;;
            LOGS_DIR)  LOGS_DIR="$value" ;;
            FILE_LISTS) SWIFT_FILE_LISTS_GLOB="$value" ;;
            CONFIG_DIR) CONFIG_DIR="$value" ;;
            MODULE)    APP_MODULE="$value" ;;
            TARGET)    TARGET_NAME="$value" ;;
            CONFIG)    actual_config="$value" ;;
            PROJECT)   project_file="$value" ;;
            ERROR)     die "$value$(xcodebuild_errors "$errors")" ;;
        esac
    done < <(xcodebuild "${CONTAINER_ARGS[@]}" -scheme "$SCHEME_NAME" ${config_args[@]+"${config_args[@]}"} \
                 -destination "id=$SIM_ID" -showBuildSettings -json 2>"$errors" | /usr/bin/python3 -c '
import json, os, sys
try:
    targets = json.load(sys.stdin)
except ValueError:
    print("ERROR=Could not read build settings for scheme %s (does it exist?)." % sys.argv[1]); sys.exit()
apps = [t for t in targets if t["buildSettings"].get("WRAPPER_EXTENSION") == "app"]
if not apps:
    print("ERROR=Scheme %s does not build an app. Choose the app scheme with --scheme." % sys.argv[1]); sys.exit()
b = apps[0]["buildSettings"]
if "iphonesimulator" not in b.get("SUPPORTED_PLATFORMS", ""):
    print("ERROR=Target %s does not support the iOS Simulator." % apps[0]["target"]); sys.exit()
print("APP_PATH=%s/%s" % (b["TARGET_BUILD_DIR"], b["WRAPPER_NAME"]))
print("BUNDLE_ID=%s" % b["PRODUCT_BUNDLE_IDENTIFIER"])
print("LOGS_DIR=%s/Logs/Build" % b["BUILD_DIR"].rsplit("/Build/Products", 1)[0])
# Every target writes <Module>.SwiftFileList under <intermediates>/<Project>.build/
# <Config>-iphonesimulator/<Target>.build/Objects-normal/<arch>/ (pods and Swift
# packages too, the latter in <Target>-t.build). Any configuration: a project
# of the workspace that lacks the configuration is built with its default
# one (usually Release) and writes its lists there (D27).
config_dir = os.path.dirname(os.path.dirname(b["OBJECT_FILE_DIR_normal"]))
print("FILE_LISTS=%s/*.build/*-iphonesimulator/*.build/Objects-normal/*/*.SwiftFileList"
      % os.path.dirname(os.path.dirname(config_dir)))
print("CONFIG_DIR=%s" % os.path.basename(config_dir))
print("MODULE=%s" % (b.get("PRODUCT_MODULE_NAME") or apps[0]["target"]))
print("TARGET=%s" % apps[0]["target"])
print("CONFIG=%s" % b.get("CONFIGURATION", ""))
print("PROJECT=%s" % b.get("PROJECT_FILE_PATH", ""))
' "$SCHEME_NAME")
    [[ -n "$APP_PATH" && -n "$BUNDLE_ID" ]] \
        || die "Could not read build settings for scheme $SCHEME_NAME.$(xcodebuild_errors "$errors")"
    rm -f "$errors"
    if [[ -n "$CONFIG_NAME" && -n "$actual_config" && "$actual_config" != "$CONFIG_NAME" ]]; then
        available=""
        if [[ -n "$project_file" ]]; then available="$(list_configurations "$project_file")"; fi
        die "No build configuration named '$CONFIG_NAME' in $(basename "${project_file:-$CONTAINER}").
  Available: ${available:-see xcodebuild -list}
  Use --configuration NAME, or leave it out to use the one scheme $SCHEME_NAME runs with."
    fi
    CONFIG_NAME="${actual_config:-$CONFIG_NAME}"
    [[ -n "$CONFIG_NAME" ]] || die "Could not read the build configuration of scheme $SCHEME_NAME. Pass one with --configuration."
    log "Project: $(basename "$CONTAINER") · scheme $SCHEME_NAME ($CONFIG_NAME) · target $TARGET_NAME · $BUNDLE_ID"
}

# MARK: - Simulator

# Lists simulators as "udid|name (iOS x.y)", most recently used first.
#   $1 = booted  → only simulators that are running now
#   $1 = iphones → every available iPhone simulator
list_simulators() {
    xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json, re, sys
mode = sys.argv[1]
rows = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    # com.apple.CoreSimulator.SimRuntime.iOS-26-2 (or iOS-27-2-iPhone19-4) → iOS 26.2
    m = re.search(r"SimRuntime\.([A-Za-z]+)-(\d+)-(\d+)", runtime)
    os_name = "%s %s.%s" % m.groups() if m else runtime.split(".")[-1]
    for d in devices:
        if mode == "booted" and d["state"] != "Booted":
            continue
        if mode == "iphones" and "iPhone" not in d["deviceTypeIdentifier"]:
            continue
        rows.append((d.get("lastUsedAt", ""), d["udid"], "%s (%s)" % (d["name"], os_name)))
for _, udid, label in sorted(rows, reverse=True):
    print("%s|%s" % (udid, label))
' "$1"
}

# Opens the window that shows simulators: DeviceHub.app in Xcode 27+,
# Simulator.app in older Xcode versions.
open_simulator_window() {
    local developer; developer="$(xcode-select -p)"
    local app
    for app in "${developer%/Developer}/Applications/DeviceHub.app" \
               "$developer/Applications/Simulator.app"; do
        if [[ -d "$app" ]]; then
            open "$app" --args -CurrentDeviceUDID "$SIM_ID" 2>/dev/null || true
            return
        fi
    done
}

is_udid() { [[ "$1" =~ ^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$ ]]; }

# Reads `xcrun simctl list -j` on stdin and finds the iOS simulator named $1
# (case and spacing ignored), optionally with its iOS version: "iPhone 17 Pro"
# or "iPhone 17 Pro (iOS 26.5)" / "iPhone 17 Pro (26.5)". Prints one line:
#   device|<udid>|<label>|<how many matched>   an available simulator: a booted
#                                             one first, then the newest iOS
#   create|<device type id>|<runtime id>|<label>
#                                             none, but a device type has that
#                                             name: the newest iOS that supports it
#   none|<iOS versions it exists with>|<similar names>
#                                             nothing: when the name exists with
#                                             other versions, those; else the
#                                             closest names, comma-separated
match_simulator() {
    /usr/bin/python3 -c '
import difflib, json, re, sys
want = sys.argv[1]
data = json.load(sys.stdin)
norm = lambda s: " ".join(s.split()).lower()
vkey = lambda v: tuple(int(x) for x in re.findall(r"\d+", v))
def ios(r):
    return r.get("isAvailable", True) and (r.get("platform") == "iOS" or r.get("name", "").startswith("iOS "))
runtimes = {r["identifier"]: r for r in data.get("runtimes", []) if ios(r)}

def find(name, version):
    fits = lambda r: version is None or vkey(r.get("version", ""))[:len(vkey(version))] == vkey(version)
    found = []
    for rid, devices in data.get("devices", {}).items():
        r = runtimes.get(rid)
        if not r or not fits(r):
            continue
        for d in devices:
            if d.get("isAvailable", True) and norm(d["name"]) == norm(name):
                found.append((d.get("state") == "Booted", vkey(r.get("version", "")), d.get("lastUsedAt", ""),
                              d["udid"], "%s (%s)" % (d["name"], r["name"])))
    if found:
        found.sort(reverse=True)
        return "device|%s|%s|%d" % (found[0][3], found[0][4], len(found))
    for t in data.get("devicetypes", []):
        if norm(t["name"]) != norm(name):
            continue
        usable = [r for r in runtimes.values() if fits(r)
                  and ("supportedDeviceTypes" not in r
                       or any(s.get("identifier") == t["identifier"] for s in r["supportedDeviceTypes"]))]
        if usable:
            # the newest iOS; for equal versions the general runtime (it supports more devices)
            r = max(usable, key=lambda r: (vkey(r.get("version", "")), len(r.get("supportedDeviceTypes", []))))
            return "create|%s|%s|%s (%s)" % (t["identifier"], r["identifier"], t["name"], r["name"])
    return None

# "Name (iOS 26.5)" / "Name (26.5)" names a version, unless no simulator matches
# that way and one is called exactly so.
m = re.match(r"^(.*?)\s*\(\s*(?:iOS\s*)?(\d+(?:\.\d+)*)\s*\)\s*$", want, re.I)
answer = (m and find(m.group(1), m.group(2))) or find(want, None)
if not answer:
    name = m.group(1) if m else want
    versions = sorted({r["name"] for rid, ds in data.get("devices", {}).items() if rid in runtimes
                       for d in ds if d.get("isAvailable", True) and norm(d["name"]) == norm(name)
                       for r in [runtimes[rid]]}, key=vkey)
    names = {norm(d["name"]): d["name"] for rid, ds in data.get("devices", {}).items() if rid in runtimes
             for d in ds if d.get("isAvailable", True)}
    names.update({norm(t["name"]): t["name"] for t in data.get("devicetypes", [])})
    similar = [names[n] for n in difflib.get_close_matches(norm(name), list(names), n=3, cutoff=0.6)]
    answer = "none|%s|%s" % (", ".join(versions), ", ".join(similar))
print(answer)
' "$1"
}

# Sets SIM_ID to the simulator named $1 (see match_simulator), creating it
# when only its device type exists.
resolve_simulator_name() {
    local line kind id label extra
    line="$(xcrun simctl list -j | match_simulator "$1")" || die "Couldn't read the list of simulators (xcrun simctl list)."
    IFS='|' read -r kind id label extra <<<"$line"
    case "$kind" in
        device)   # id = UDID, label = "Name (iOS x.y)", extra = how many matched
            SIM_ID="$id"
            if (( extra > 1 )); then
                log "$extra simulators are named \"$1\"; using $label. To pick another, add its iOS version: --sim \"$1 (iOS x.y)\""
            fi ;;
        create)   # id = device type, label = runtime, extra = "Name (iOS x.y)"
            log "No simulator named \"$1\" yet; creating $extra"
            SIM_ID="$(xcrun simctl create "${extra% (*}" "$id" "$label")" \
                || die "Couldn't create the simulator $extra (see above)."
            log "Created simulator $extra ($SIM_ID). Delete it with: xcrun simctl delete $SIM_ID" ;;
        *)        # id = the iOS versions the name exists with, label = similar names
            if [[ -n "$id" ]]; then
                die "No \"${1% (*}\" simulator with that iOS version. It exists with: $id"
            fi
            die "No iOS simulator or device type named \"$1\".${label:+ Did you mean: $label?} List them with: xcrun simctl list devices available" ;;
    esac
}

# Picks the simulator to run on:
#   1. --sim / SIM_ID / .hotreload-ios: a UDID, or a name (resolve_simulator_name)
#   2. the simulator that is open (booted); if several are, ask which one
#      (or use the most recently used one when there's no terminal to ask in)
#   3. otherwise boot the iPhone simulator you used most recently
ensure_simulator() {
    local booted=() labels=() line
    SIM_ID="${ARG_SIM:-${SIM_ID:-$FILE_SIM_ID}}"
    if [[ -n "$SIM_ID" ]] && ! is_udid "$SIM_ID"; then resolve_simulator_name "$SIM_ID"; fi
    if [[ -z "$SIM_ID" ]]; then
        while IFS= read -r line; do booted+=("$line"); done < <(list_simulators booted)

        if (( ${#booted[@]} == 1 )); then
            SIM_ID="${booted[0]%%|*}"
        elif (( ${#booted[@]} > 1 )); then
            if is_interactive; then
                for line in "${booted[@]}"; do labels+=("${line#*|}"); done
                choose "Several simulators are open. Which one should the app run on?" 0 "${labels[@]}"
                SIM_ID="${booted[$PICKED]%%|*}"
            else
                SIM_ID="${booted[0]%%|*}"
                log "Several simulators are open; using the most recently used one (use --sim to choose)."
            fi
        fi
    fi

    if [[ -z "$SIM_ID" ]]; then
        line="$(list_simulators iphones | head -1)"
        [[ -n "$line" ]] || die "No iPhone simulator found. Install one in Xcode › Settings › Components."
        SIM_ID="${line%%|*}"
    fi

    # Read whole lists: `grep -q` could end simctl with SIGPIPE, which pipefail
    # turns into "not found".
    local devices; devices="$(xcrun simctl list devices available)"
    grep -F -- "($SIM_ID)" <<<"$devices" >/dev/null \
        || die "No available simulator with UDID $SIM_ID (from --sim, SIM_ID or .hotreload-ios). Give its name instead (--sim \"iPhone 17 Pro\"), or list them with: xcrun simctl list devices available"
    if ! xcrun simctl list devices booted | grep -F -- "$SIM_ID" >/dev/null; then
        log "Booting $(grep -F -- "$SIM_ID" <<<"$devices" | sed -E 's/^ +//; s/ \(Shutdown\)//')"
        xcrun simctl boot "$SIM_ID" 2>/dev/null || true
        open_simulator_window
    fi
    xcrun simctl bootstatus "$SIM_ID" -b >/dev/null \
        || die "Simulator $SIM_ID didn't finish booting. Try again, or pick another one with --sim."
    log "Simulator: $(xcrun simctl list devices | grep -F -- "$SIM_ID" | sed -E 's/^ +//')"
}

# MARK: - Build

# -no_deduplicate (D24): the linker otherwise merges identical functions, e.g. a
# getter and its protocol witness, leaving the witness as a local alias. With
# -interposable a reference to it can become a bind by name that dyld can't
# resolve ("Symbol not found" at launch). Xcode passes it too for unoptimized
# targets (LD_DONT_RUN_DEDUPLICATION); here it applies to every target.
# $1 = scheme (default: the app's)
xcodebuild_run() {
    local args=("${CONTAINER_ARGS[@]}" -scheme "${1:-$SCHEME_NAME}" -configuration "$CONFIG_NAME"
                -destination "id=$SIM_ID"
                EMIT_FRONTEND_COMMAND_LINES=YES
                SWIFT_COMPILATION_MODE=singlefile SWIFT_WHOLE_MODULE_OPTIMIZATION=NO
                COMPILATION_CACHE_ENABLE_CACHING=NO
                'OTHER_LDFLAGS=$(inherited) -Xlinker -interposable -Xlinker -no_deduplicate')
    local status=0
    if command -v xcbeautify >/dev/null; then
        xcodebuild "${args[@]}" build | xcbeautify --quieter || status=$?
    else
        xcodebuild "${args[@]}" build -quiet || status=$?
    fi
    archive_commands
    return "$status"
}

# xcodebuild keeps only the newest few build logs of a project (6 with Xcode 27)
# and deletes older ones, and with them the compile commands of every file
# that hasn't been recompiled since. Keep each file's newest -primary-file
# command in a log of our own in the same folder, which xcodebuild leaves
# alone and InjectionNext reads like the others. Its date is set far back so
# InjectionNext (newest log first) only gets to it when the real logs have
# nothing (D31).
COMMANDS_ARCHIVE_NAME="hotreload-ios-commands.xcactivitylog"
archive_commands() {
    local archive="$LOGS_DIR/$COMMANDS_ARCHIVE_NAME" tmp f
    [[ -n "$LOGS_DIR" && -d "$LOGS_DIR" ]] || return 0
    tmp="$(mktemp "$LOGS_DIR/.hotreload-ios-commands.XXXXXX")" || return 0
    if {
        { ls -t "$LOGS_DIR"/*.xcactivitylog 2>/dev/null || true; } | { grep -Fv "/$COMMANDS_ARCHIVE_NAME" || true; } \
            | while IFS= read -r f; do gunzip -c "$f" 2>/dev/null | tr '\r' '\n' || true; done
        if [[ -f "$archive" ]]; then gunzip -c "$archive" 2>/dev/null || true; fi
    } | perl -ne 'next unless /swift-frontend -frontend/ && / -primary-file / && !m{llvmcas://|builtin-ScanDependencies};
                  my $new = 0; while (/ -primary-file ((?:[^ \\]|\\.)+)/g) { $new = 1 unless $seen{$1}++ }
                  print if $new' | gzip > "$tmp" \
       && mv -f "$tmp" "$archive"; then
        chmod 644 "$archive"; touch -t 200001010000 "$archive"
    else
        rm -f "$tmp"
    fi
}

# The targets the app's last build log names (the newest log if the app wasn't
# built in this session) (`Target 'X'`, also in a build that had
# nothing to do): every target the scheme builds, implicit dependencies, other
# projects of the workspace and Swift packages included (D27). Cached per log.
BUILT_TARGETS="" BUILT_TARGETS_LOG="" APP_BUILD_LOG=""
built_targets() {
    local log="$APP_BUILD_LOG"
    if [[ -z "$log" || ! -f "$log" ]]; then
        log="$(ls -t "$LOGS_DIR"/*.xcactivitylog 2>/dev/null | head -1 || true)"
    fi
    if [[ -n "$log" && "$log" != "$BUILT_TARGETS_LOG" ]]; then
        BUILT_TARGETS="$(gunzip -c "$log" 2>/dev/null | tr '\r' '\n' \
                         | grep -aoE "Target '[^']+'" | sed -E "s/^Target '//; s/'$//" | sort -u || true)"
        BUILT_TARGETS_LOG="$log"
    fi
}

# Sets LIST_TARGET and LIST_MODULE from a .SwiftFileList path:
# <intermediates>/<Project>.build/<Config>-iphonesimulator/<Target>.build (a
# Swift package's: <Target>-t.build)/Objects-normal/<arch>/<Module>.SwiftFileList.
# Sets variables instead of printing, so the loops over every list don't fork.
LIST_TARGET="" LIST_MODULE=""
parse_list() {
    LIST_TARGET="${1%/Objects-normal/*}"; LIST_TARGET="${LIST_TARGET##*/}"
    LIST_TARGET="${LIST_TARGET%.build}"; LIST_TARGET="${LIST_TARGET%-t}"
    LIST_MODULE="${1##*/}"; LIST_MODULE="${LIST_MODULE%.SwiftFileList}"
}
# The files of file list $1, one per line (Xcode escapes spaces and backslashes in it).
list_files() { sed -E 's/\\(.)/\1/g' "$1"; }
# Whether file list $1 has file $2. grep reads to the end (no -q): with pipefail,
# an early exit would make sed fail on the closed pipe and turn a match into "no".
list_has() { list_files "$1" | grep -Fx -- "$2" >/dev/null; }

# The Swift file lists, one per target and architecture, of the targets the
# last build built (any configuration). If the log names no targets (other
# Xcode wording), those of this configuration.
all_file_lists() {
    local list
    built_targets
    while IFS= read -r list; do
        [[ -n "$list" ]] || continue
        parse_list "$list"
        if [[ -n "$BUILT_TARGETS" ]]; then
            if grep -Fxq -- "$LIST_TARGET" <<<"$BUILT_TARGETS"; then printf '%s\n' "$list"; fi
        elif [[ "$list" == */"$CONFIG_DIR"/* ]]; then
            printf '%s\n' "$list"
        fi
    done < <(compgen -G "$SWIFT_FILE_LISTS_GLOB" || true)
}

# Every .swift file the build compiles, as "file list<TAB>file" lines: those of
# every target the build compiles (the app, its frameworks, pods, other projects
# of the workspace, Swift packages). Without target names in the log, only the
# app target and the frameworks embedded in the app.
built_swift_files() {
    local list
    built_targets
    while IFS= read -r list; do
        [[ -n "$list" ]] || continue
        parse_list "$list"
        if [[ -n "$BUILT_TARGETS" || "$LIST_MODULE" == "$APP_MODULE" || -d "$APP_PATH/Frameworks/$LIST_MODULE.framework" ]]; then
            list_files "$list" | L="$list" perl -pe 's/^/$ENV{L}\t/'
        fi
    done < <(all_file_lists) || true
}

# Folders outside the project folder that hold Swift files the build compiles:
# development pods (`pod 'X', :path => '../X'`), local Swift packages and
# projects of the workspace kept next to the project (D34). InjectionNext only
# watches INJECTION_DIRECTORIES, so without them a save there does nothing.
# Each is the nearest folder above a file that has a .podspec, Package.swift or
# .xcodeproj, or else the common folder of the target's files there; never one
# that holds the project folder, nor DerivedData, ~/Library or a system folder
# (remote packages and generated files). One per line; worked out once per
# build log.
SOURCE_DIRS="" SOURCE_DIRS_LOG="-"
find_source_dirs() {
    built_targets
    [[ "$SOURCE_DIRS_LOG" != "$BUILT_TARGETS_LOG" ]] || return 0
    SOURCE_DIRS="$(built_swift_files | /usr/bin/python3 -c '
import os, sys
project, home, derived, logs = sys.argv[1:5]
def under(p, d):
    return p == d or p.startswith(d.rstrip("/") + "/")
blocked = [derived, logs, os.path.join(home, "Library"), "/Applications", "/Library", "/System",
           "/usr", "/opt", "/private", "/var", "/tmp", "/bin", "/sbin", "/dev"]
listing = {}
def has_marker(d):
    if d not in listing:
        try:
            names = os.listdir(d)
        except OSError:
            names = []
        listing[d] = any(n.endswith((".podspec", ".podspec.json", ".xcodeproj")) or n == "Package.swift"
                         for n in names)
    return listing[d]
def allowed(d):
    # not the home folder, the root, or a folder that holds the project folder
    return d not in ("/", home) and not under(project, d) and not under(d, project)
roots, loose = set(), {}
for line in sys.stdin:
    lst, _, f = line.rstrip("\n").partition("\t")
    if not f.startswith("/") or under(f, project) or any(under(f, b) for b in blocked) \
       or "/SourcePackages/checkouts/" in f or "/.build/checkouts/" in f:
        continue
    d = os.path.dirname(f)
    while allowed(d):
        if has_marker(d):
            roots.add(d); break
        d = os.path.dirname(d)
    else:
        loose.setdefault(lst, []).append(os.path.dirname(f))
for lst, dirs in loose.items():
    common = os.path.commonpath(dirs)
    roots.update([common] if allowed(common) else dirs)
kept = []
for d in sorted(roots):
    if not any(under(d, k) for k in kept):
        kept.append(d)
print("\n".join(kept))
' "$PROJECT_DIR" "$HOME" "$DERIVED_DATA" "${LOGS_DIR%/Logs/Build}" || true)"
    SOURCE_DIRS_LOG="$BUILT_TARGETS_LOG"
}

# Keeps the paths on stdin that are files you can edit: in the project folder
# but not under Pods/ (CocoaPods' read-only copies), or in a SOURCE_DIRS folder.
own_paths() {
    { grep -F -f <(printf '%s/\n' "$PROJECT_DIR"; if [[ -n "$SOURCE_DIRS" ]]; then sed 's#$#/#' <<<"$SOURCE_DIRS"; fi) || true; } \
        | { grep -Fv "$PROJECT_DIR/Pods/" || true; }
}
# Whether $1 is a file you can edit (see own_paths)
is_own_path() {
    [[ -n "$(own_paths <<<"$1")" ]]
}

# The .swift files you can edit and hot reload: those the build compiles (see
# built_swift_files) that are in the project folder but not under Pods/, or in
# a development pod or package outside it (SOURCE_DIRS). Remote packages are
# checked out in DerivedData.
own_swift_files() {
    find_source_dirs
    built_swift_files | cut -f2- | own_paths | sort -u || true
}

# The logged swift-frontend commands of every build log, one per line.
# Unpacking every log takes seconds on a big project, and callers ask often
# (wait_for_command polls it), so the result is kept in COMMANDS_CACHE until a
# log is added, removed or changed (name, mtime to the nanosecond, size).
COMMANDS_CACHE="$CACHE_DIR/prime/$$.commands"
frontend_commands() {
    local key f tmp
    key="$(stat -f '%N %Fm %z' "$LOGS_DIR"/*.xcactivitylog 2>/dev/null | cksum || true)"
    if [[ -f "$COMMANDS_CACHE" && -f "$COMMANDS_CACHE.key" && "$(cat "$COMMANDS_CACHE.key")" == "$key" ]]; then
        cat "$COMMANDS_CACHE"
        return 0
    fi
    mkdir -p "${COMMANDS_CACHE%/*}"
    tmp="$(mktemp "$COMMANDS_CACHE.XXXXXX")" || return 0
    for f in "$LOGS_DIR"/*.xcactivitylog; do
        if [[ -f "$f" ]]; then gunzip -c "$f" 2>/dev/null || true; fi
    done | tr '\r' '\n' | { grep -a 'swift-frontend -frontend' || true; } > "$tmp"
    mv -f "$tmp" "$COMMANDS_CACHE"
    printf '%s\n' "$key" > "$COMMANDS_CACHE.key"
    cat "$COMMANDS_CACHE"
}

# The files that are the -primary-file of a logged command, unescaped, one per
# line (once per command). $1 = usable: only commands InjectionNext can use,
# not those compiled with Compilation Caching (D29).
primary_files() {
    frontend_commands | if [[ "${1:-}" == usable ]]; then grep -avF 'llvmcas://'; else cat; fi \
        | grep -aoE -- '-primary-file ([^ \\]|\\.)+\.swift( |$)' \
        | sed -E 's/^-primary-file //; s/ $//; s/\\(.)/\1/g' || true
}

# Sets MISSING_FILES to those files that are the -primary-file of none of the
# logged commands (a function, not $(...), so WMO_FILES survives).
# InjectionNext can only recompile a file it finds as -primary-file in a logged
# swift-frontend command. A whole-module command has none (and with many files
# the paths aren't even in the log, only a -filelist), so InjectionNext says
# "Could not locate command ... not compatible with Whole Module Compilation
# Mode", or falls back to compiling the file with the app module's command.
# That is why the build passes SWIFT_COMPILATION_MODE=singlefile (D26). A build only logs the files it
# actually compiled; ⌘R builds log none (no EMIT_FRONTEND_COMMAND_LINES).
# Files of modules compiled whole-module all the same (SWIFT_OPTIMIZATION_LEVEL
# = -Owholemodule, or -wmo in OTHER_SWIFT_FLAGS: their commands have no
# -primary-file) go to $WMO_FILES instead, as recompiling can't help them.
MISSING_FILES=""
WMO_FILES=""
WMO_MODULES=""
check_compile_commands() {
    local files commands primary missing list
    MISSING_FILES=""; WMO_FILES=""; WMO_MODULES=""
    files="$(own_swift_files)"
    [[ -n "$files" ]] || return 0
    commands="$(frontend_commands)"
    primary="$(primary_files | sort -u)"
    missing="$(grep -Fxv -f <(printf '%s\n' "$primary") <<<"$files" || true)"
    [[ -n "$missing" ]] || return 0
    # Modules with a whole-module command and no -primary-file command in any log
    WMO_MODULES="$(comm -23 \
        <(grep -a -- ' -c ' <<<"$commands" | grep -av -- '-primary-file' \
              | grep -aoE -- '-module-name [^ ]+' | cut -d' ' -f2 | sort -u || true) \
        <(grep -a -- '-primary-file' <<<"$commands" \
              | grep -aoE -- '-module-name [^ ]+' | cut -d' ' -f2 | sort -u || true))"
    if [[ -n "$WMO_MODULES" ]]; then
        while IFS= read -r list; do
            [[ -n "$list" ]] || continue
            parse_list "$list"
            if grep -Fxq -- "$LIST_MODULE" <<<"$WMO_MODULES"; then
                WMO_FILES+="$(list_files "$list" | grep -Fx -f <(printf '%s\n' "$missing") || true)"$'\n'
            fi
        done < <(all_file_lists)
        WMO_FILES="$(sed '/^$/d' <<<"$WMO_FILES" | sort -u)"
    fi
    MISSING_FILES="$(grep -Fxv -f <(printf '%s\n' "$WMO_FILES") <<<"$missing" || true)"
}

# Tells you, once per build, which of your modules are still compiled
# whole-module and so can't be hot reloaded.
warn_wmo_files() {
    [[ -n "$WMO_FILES" ]] || return 0
    local modules
    modules="$(while IFS= read -r list; do
                   [[ -n "$list" ]] || continue
                   if list_files "$list" | grep -Fx -f <(printf '%s\n' "$WMO_FILES") >/dev/null; then
                       parse_list "$list"; printf '%s\n' "$LIST_MODULE"
                   fi
               done < <(all_file_lists) | sort -u | paste -sd, - | sed 's/,/, /g')"
    err "${modules:-Some modules} still compile whole-module (SWIFT_OPTIMIZATION_LEVEL = -Owholemodule, or -wmo in OTHER_SWIFT_FLAGS), so their $(wc -l <<<"$WMO_FILES" | tr -d ' ') file(s) can't be hot reloaded. Choose another Optimization Level for that target's $CONFIG_NAME configuration."
}

# Frameworks the app uses (embedded in it, or imported: a static framework or
# library is linked in, not embedded) that the app's scheme doesn't build
# (another scheme of the workspace builds them, e.g. with Find Implicit
# Dependencies off). Their compile commands only reach the build logs when that
# scheme is built with the injection flags (D28, D29). Prints "target<TAB>file
# list" lines.
other_scheme_lists() {
    local list target module imports cand="" picked="" added=1
    built_targets
    while IFS= read -r list; do
        [[ -n "$list" ]] || continue
        parse_list "$list"
        if ! grep -Fxq -- "$LIST_TARGET" <<<"$BUILT_TARGETS" \
           && [[ -n "$(list_files "$list" | own_paths)" ]]; then
            cand+="$LIST_TARGET	$LIST_MODULE	$list"$'\n'   # has files of yours (not only Pods/)
        fi
    done < <(compgen -G "$SWIFT_FILE_LISTS_GLOB" || true)
    [[ -n "$cand" ]] || return 0
    # Used by the app: embedded in it, or imported by a file the build compiles or by
    # another such target (a static framework or library is linked in, not embedded)
    imports="$(own_swift_files | swift_imports)"
    while [[ "$added" == 1 ]]; do
        added=0
        while IFS=$'\t' read -r target module list; do
            [[ -n "$list" ]] || continue
            if grep -Fxq -- "$list" <<<"$picked"; then continue; fi
            if [[ -d "$APP_PATH/Frameworks/$module.framework" ]] || grep -Fxq -- "$module" <<<"$imports"; then
                picked+="$list"$'\n'; added=1
                printf '%s\t%s\n' "$target" "$list"
                imports+=$'\n'"$(list_files "$list" | own_paths | swift_imports)"
            fi
        done <<<"$cand"
    done
}
# Module names the Swift files listed on stdin import
swift_imports() {
    local files; files="$(cat)"
    [[ -n "$files" ]] || return 0
    tr '\n' '\0' <<<"$files" | xargs -0 perl -ne \
        'print "$1\n" if /^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_]\w*)/' \
        2>/dev/null | sort -u || true
}

# The scheme that builds target $1: a shared or user scheme of a project in the
# project folder (not Pods/) whose build action lists it, the one named like the
# target first.
scheme_for_target() {
    local schemes
    schemes="$(find "$PROJECT_DIR" -maxdepth 6 -path "$PROJECT_DIR/Pods" -prune -o \
                    -name '*.xcscheme' -path '*.xcodeproj/*' -print 2>/dev/null \
               | while IFS= read -r f; do
                     if grep -Fq -- "BlueprintName = \"$1\"" "$f"; then printf '%s\n' "$f"; fi
                 done || true)"
    [[ -n "$schemes" ]] || return 0
    if grep -q "/$1\.xcscheme$" <<<"$schemes"; then printf '%s\n' "$1"; return 0; fi
    schemes="$(head -1 <<<"$schemes")"; schemes="${schemes##*/}"; printf '%s\n' "${schemes%.xcscheme}"
}

# The own files (see own_paths) of the other-scheme targets that are
# the -primary-file of no logged command, as "target<TAB>file" lines.
other_scheme_missing() {
    local lines primary target list
    find_source_dirs
    lines="$(other_scheme_lists)"
    [[ -n "$lines" ]] || return 0
    primary="$(primary_files | sort -u)"
    while IFS=$'\t' read -r target list; do
        list_files "$list" | own_paths \
            | grep -Fxv -f <(printf '%s\n' "$primary") | sed "s/^/$target	/" || true
    done <<<"$lines" | sort -u
}

# Builds, with the injection flags, the scheme of each target in $1
# ("target<TAB>file" lines), after touching those files. Returns non-zero if a
# target has no scheme or a build fails.
build_other_schemes() {
    local targets target scheme files f built="" status=0
    targets="$(cut -f1 <<<"$1" | sort -u)"
    while IFS= read -r target; do
        [[ -n "$target" ]] || continue
        files="$(awk -F'\t' -v t="$target" '$1 == t { print $2 }' <<<"$1")"
        scheme="$(scheme_for_target "$target")"
        if [[ -z "$scheme" ]]; then
            err "$target is used by the app, but scheme $SCHEME_NAME doesn't build it and no scheme in the project folder does, so its files can't be hot reloaded. Add it to scheme $SCHEME_NAME's Build list (or turn on Find Implicit Dependencies)."
            status=1; continue
        fi
        while IFS= read -r f; do if [[ -n "$f" ]]; then touch "$f"; fi; done <<<"$files"
        if grep -Fxq -- "$scheme" <<<"$built"; then continue; fi
        log "Building scheme $scheme ($CONFIG_NAME) so InjectionNext can find the compile commands of $target (scheme $SCHEME_NAME doesn't build it)"
        xcodebuild_run "$scheme" || { status=1; continue; }
        built+="$scheme"$'\n'
    done <<<"$targets"
    return "$status"
}

# Builds the app. Returns non-zero (instead of exiting) when the build fails, so
# a restart can wait for you to fix the code.
build_app() {
    log "Building $SCHEME_NAME ($CONFIG_NAME) with injection flags"
    xcodebuild_run || return 1
    APP_BUILD_LOG="$(ls -t "$LOGS_DIR"/*.xcactivitylog 2>/dev/null | head -1 || true)"
    built_targets; find_source_dirs   # here, not in a subshell, so the caches are kept
    local missing count f
    check_compile_commands; missing="$MISSING_FILES"
    if [[ -n "$missing" ]]; then
        count="$(wc -l <<<"$missing" | tr -d ' ')"
        log "Recompiling $count file(s) so InjectionNext can find their compile commands"
        while IFS= read -r f; do touch "$f"; done <<<"$missing"
        xcodebuild_run || return 1
        APP_BUILD_LOG="$(ls -t "$LOGS_DIR"/*.xcactivitylog 2>/dev/null | head -1 || true)"
        built_targets; find_source_dirs
        check_compile_commands; missing="$MISSING_FILES"
        if [[ -n "$missing" ]]; then
            count="$(wc -l <<<"$missing" | tr -d ' ')"
            err "Still no compile command for $count file(s), e.g. $(head -3 <<<"$missing" | sed 's#.*/##' | paste -sd, - | sed 's/,/, /g'). Saving one rebuilds and relaunches once."
        fi
    fi
    warn_wmo_files
    missing="$(other_scheme_missing)"
    if [[ -n "$missing" ]]; then
        build_other_schemes "$missing" || true
    fi
}

install_app() {
    [[ -d "$APP_PATH" ]] || { err "Built app not found at $APP_PATH. Run without 'launch' first."; return 1; }
    log "Installing $(basename "$APP_PATH")"
    xcrun simctl install "$SIM_ID" "$APP_PATH"
}

# MARK: - Running the app

APP_PID=""          # pid of `simctl launch --console-pty`; it lives as long as the app
LAUNCHED_AT=0
CRASH_WINDOW="${CRASH_WINDOW:-10}"   # an app that stops sooner than this after launch isn't auto-restarted

# InjectionNext ignores the first file change after each launch (it uses it to
# find the build log). log-filter.pl writes a throwaway file into this private
# folder once InjectionNext is ready, so your first real save injects.
# The folder is per session: other sessions don't watch it.
PRIME_DIR="$CACHE_DIR/prime/$$"

# log-filter.pl appends a saved file here when InjectionNext can't compile it
# because it isn't in the last build (a new or renamed file); watch_app then
# rebuilds and relaunches. Outside PRIME_DIR, so InjectionNext doesn't watch it.
NEW_FILES="$CACHE_DIR/prime/$$.new-files"
NOT_IN_TARGET=""    # files a rebuild didn't compile, one per line; cleared by r
REBUILT_FOR=""      # files already rebuilt for once because they had no compile command; cleared by r

# The current launch's console output, unfiltered (log-filter.pl hides some lines).
# diagnose_stop puts its end in the report when the app stops.
CONSOLE_LOG="$CACHE_DIR/prime/$$.console.log"

# Prints the folders the build put frameworks in, ':'-separated, the way Xcode
# passes them to an app it runs: the build products folder, each subfolder that
# holds a framework (CocoaPods builds every pod into <products>/<Pod>/), and
# PackageFrameworks (Swift packages). See DECISIONS.md D24.
built_products_dirs() {
    local products="$1" dirs="$1" d
    for d in "$products"/*/; do
        d="${d%/}"
        case "${d##*/}" in
            *.*|PackageFrameworks|XCFrameworkIntermediates) continue ;;
        esac
        if compgen -G "$d/*.framework" >/dev/null; then dirs="$dirs:$d"; fi
    done
    printf '%s' "$dirs:$products/PackageFrameworks"
}

# Sets WATCH_DIRS to the folders InjectionNext watches, comma-separated
# (INJECTION_DIRECTORIES):
# the project folder, DerivedData, the prime folder and the development pods and
# packages outside the project folder that the build compiles (D34). Says which
# of the latter it watches whenever they change.
WATCH_DIRS="" WATCHED_SOURCE_DIRS="-"
watched_dirs() {
    local dirs="$PROJECT_DIR,$DERIVED_DATA,$PRIME_DIR" d shown=""
    find_source_dirs
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        if [[ "$d" == *,* ]]; then
            err "Not watching $(short_path "$d"): InjectionNext can't watch a folder with a comma in its path, so its files won't hot reload."
            continue
        fi
        dirs+=",$d"; shown+="${shown:+, }$(short_path "$d")"
    done <<<"$SOURCE_DIRS"
    if [[ "$SOURCE_DIRS" != "$WATCHED_SOURCE_DIRS" && -n "$shown" ]]; then
        log "Also watching (outside the project folder): $shown"
    fi
    WATCHED_SOURCE_DIRS="$SOURCE_DIRS"
    WATCH_DIRS="$dirs"
}

start_app() {
    rm -rf "$PRIME_DIR"; mkdir -p "$PRIME_DIR"
    local new_files=""
    [[ -n "$AUTO_RESTART_ON" ]] && new_files="$NEW_FILES"
    # SIMCTL_CHILD_* variables are passed to the app process inside the simulator.
    # stdin is /dev/null so the key reader below keeps the terminal.
    # The app's output goes through log-filter.pl: your print/NSLog lines pass
    # unchanged, InjectionNext's lines become one status line per save. tee keeps
    # an unfiltered copy in CONSOLE_LOG.
    # $! is still simctl's pid (the filter runs in a process substitution; env
    # execs simctl). env adds the variables of --env / APP_ENV_* (D41), and the
    # app's launch arguments follow its bundle id. AutoReload opens
    # HOTRELOAD_OPEN_URL in the app once it is active (D42).
    # The bundle links XCTest (InjectionNext can re-run tests after an injection);
    # its copy_bundle.sh copies XCTest into the app, here dyld finds it in Xcode.
    # DYLD_FRAMEWORK_PATH / DYLD_LIBRARY_PATH: like Xcode's ⌘R, frameworks load
    # from the folders they were built in first (DECISIONS.md D24). An app that
    # links a framework it doesn't embed, or embeds an older copy, runs as under
    # ⌘R instead of stopping with "Library not loaded" / "Symbol not found".
    local build_dirs; build_dirs="$(built_products_dirs "$(dirname "$APP_PATH")")"
    watched_dirs
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$INJECTION_LIB:$HELPER_LIB" \
    SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$build_dirs" \
    SIMCTL_CHILD_DYLD_LIBRARY_PATH="$build_dirs" \
    SIMCTL_CHILD_DYLD_FALLBACK_FRAMEWORK_PATH="$SIM_PLATFORM_DEV/Library/Frameworks:/Library/Frameworks:/System/Library/Frameworks" \
    SIMCTL_CHILD_DYLD_FALLBACK_LIBRARY_PATH="$SIM_PLATFORM_DEV/usr/lib:/usr/local/lib:/usr/lib" \
    SIMCTL_CHILD_INJECTION_DIRECTORIES="$WATCH_DIRS" \
    SIMCTL_CHILD_HOTRELOAD_GUARD_DIR="$(dirname "$INJECTION_LIB")" \
    SIMCTL_CHILD_HOTRELOAD_NETWORK_GUARD="${HOTRELOAD_NETWORK_GUARD:-1}" \
    SIMCTL_CHILD_HOTRELOAD_GUARD_VERBOSE="$VERBOSE_ON" \
    SIMCTL_CHILD_HOTRELOAD_XCTEST_DIR="$SIM_PLATFORM_DEV/" \
    SIMCTL_CHILD_HOTRELOAD_HIDE_XCTEST="${HOTRELOAD_HIDE_XCTEST:-1}" \
    SIMCTL_CHILD_HOTRELOAD_OPEN_URL="$OPEN_URL_ON" \
        env ${APP_ENV_ARGS[@]+"${APP_ENV_ARGS[@]}"} \
        xcrun simctl launch --console-pty --terminate-running-process "$SIM_ID" "$BUNDLE_ID" \
            ${APP_LAUNCH_ARGS[@]+"${APP_LAUNCH_ARGS[@]}"} </dev/null \
        > >(tee "$CONSOLE_LOG" \
              | HR_VERBOSE="$VERBOSE_ON" HR_PRIME_DIR="$PRIME_DIR" HR_BUNDLE_ID="$BUNDLE_ID" HR_NEW_FILES="$new_files" \
                HR_PROJECT_DIR="$PROJECT_DIR" HR_SOURCE_DIRS="$SOURCE_DIRS" \
                perl "$TOOL_DIR/log-filter.pl") 2>&1 &
    APP_PID=$!
    LAUNCHED_AT=$(date +%s)
    log "Launching with hot reload…   Keys: r = restart app · q = quit"
    check_injection_app_not_running
}

stop_app() {
    if [[ -n "$BUNDLE_ID" ]]; then
        xcrun simctl terminate "$SIM_ID" "$BUNDLE_ID" 2>/dev/null || true
    fi
    if [[ -n "$APP_PID" ]]; then
        local i
        for i in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$APP_PID" 2>/dev/null || break
            sleep 0.3
        done
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
        APP_PID=""
    fi
}

# Stop the app, rebuild only what changed, reinstall and relaunch.
# Returns non-zero if the build or install failed.
restart_app() {
    stop_app
    rm -f "$NEW_FILES"   # requests from the old launch; this build covers them
    build_and_install || return 1
    start_app
}

# Builds and installs the app; on failure says which of the two failed and returns non-zero.
build_and_install() {
    if ! build_app; then
        err "Build failed. Fix the code, save, then press r."
        return 1
    fi
    if ! install_app; then
        err "Couldn't install the app in the Simulator (see above). Press r to try again."
        return 1
    fi
}

# Whether $1 is compiled by the app's last build (into the app or any target it
# builds). Answers from the targets' file lists (only a build updates them).
# $2 = the answer when there's no list to check: yes or no (default).
in_built_target() {
    local lists list
    lists="$(all_file_lists)"
    if [[ -z "$lists" ]]; then
        if [[ "${2:-no}" == yes ]]; then return 0; else return 1; fi
    fi
    # grep reads to the end (no -q), see list_has.
    while IFS= read -r list; do list_files "$list"; done <<<"$lists" | grep -Fx -- "$1" >/dev/null
}
# Whether a build log has a -primary-file command for $1 that InjectionNext can use
has_command() {
    primary_files usable | grep -Fx -- "$1" >/dev/null
}

# Waits (up to 15 s) until a build log has a command with $1 as -primary-file:
# xcodebuild can exit before Xcode has written the build's log.
wait_for_command() {
    local i
    for ((i = 0; i < 30; i++)); do
        if has_command "$1"; then return 0; fi
        sleep 0.5
    done
    err "No build log has a -primary-file command for $(basename "$1") 15 s after the build."
    return 1
}

# Writes $1's own content back into it, so InjectionNext sees a change and tries
# again: it doesn't react to `touch` (a metadata-only file event).
resave() {
    local tmp
    tmp="$(mktemp "$CACHE_DIR/prime/resave.XXXXXX")" || return 0
    if cp "$1" "$tmp"; then cat "$tmp" > "$1"; fi
    rm -f "$tmp"
}

# The target (of another scheme, see other_scheme_lists) whose file list has $1.
other_scheme_target() {
    local target list
    while IFS=$'\t' read -r target list; do
        [[ -n "$list" ]] || continue
        if list_has "$list" "$1"; then
            printf '%s\n' "$target"; return 0
        fi
    done < <(other_scheme_lists)
}
# The target whose file list (any configuration) has $1 when the app's last
# build compiled none of them: a target the app neither builds nor uses
# (another app, an unused framework, tests). Empty if the build log names no
# targets.
unbuilt_target_of() {
    local list first=""
    built_targets
    [[ -n "$BUILT_TARGETS" ]] || return 0
    while IFS= read -r list; do
        [[ -n "$list" ]] || continue
        if list_has "$list" "$1"; then
            parse_list "$list"
            if grep -Fxq -- "$LIST_TARGET" <<<"$BUILT_TARGETS"; then return 0; fi
            if [[ -z "$first" ]]; then first="$LIST_TARGET"; fi
        fi
    done < <(compgen -G "$SWIFT_FILE_LISTS_GLOB" || true)
    if [[ -n "$first" ]]; then printf '%s\n' "$first"; fi
}
# Whether target $1 builds an app of its own (a .app in any simulator products folder)
is_app_target() {
    [[ -n "$APP_PATH" && "$1" != "$TARGET_NAME" ]] || return 1
    compgen -G "${APP_PATH%/*/*}/*-iphonesimulator/$1.app" >/dev/null
}
# Whether a project file in the project folder changed after the app's last
# build (a target membership or scheme may have changed); yes if unknown.
project_changed_since_build() {
    local log="${APP_BUILD_LOG:-$BUILT_TARGETS_LOG}"
    [[ -n "$log" && -f "$log" ]] || return 0
    [[ -n "$(find "$PROJECT_DIR" -maxdepth 6 -path "$PROJECT_DIR/Pods" -prune -o \
                  -name project.pbxproj -newer "$log" -print 2>/dev/null | head -1)" ]]
}
# Why InjectionNext has no compile command for $1: prints a short block and
# saves the details to the reports folder (D30). $2 = what the script does next.
explain_no_command() {
    local f="$1" next="$2" esc="${1// /\\ }" lists="" list target="" module="" commands
    local in_build="no" used="no" scheme="" primary usable named cached=0 wmo=0 logs summary
    local facts cause fix name inj_dirs
    while IFS= read -r list; do
        [[ -n "$list" ]] || continue
        if list_has "$list" "$f"; then
            lists+="$list"$'\n'
            parse_list "$list"
            if [[ -z "$target" ]]; then target="$LIST_TARGET"; module="$LIST_MODULE"; fi
        fi
    done < <(compgen -G "$SWIFT_FILE_LISTS_GLOB" || true)
    built_targets
    commands="$(frontend_commands)"
    logs="$(compgen -G "$LOGS_DIR/*.xcactivitylog" | grep -c . || true)"
    primary="$(primary_files | grep -Fxc -- "$f" || true)"
    usable=0; if has_command "$f"; then usable=1; fi
    named="$(grep -aFc -- "$esc" <<<"$commands" || true)"
    if [[ -n "$module" ]]; then
        cached="$(grep -aF -- " -module-name $module " <<<"$commands" | grep -ac -- '-cache-compile-job' || true)"
        wmo="$(grep -aF -- " -module-name $module " <<<"$commands" | grep -a -- ' -c ' | grep -avc -- '-primary-file' || true)"
        if grep -Fxq -- "$target" <<<"$BUILT_TARGETS"; then in_build="yes"; fi
        if [[ "$module" == "$APP_MODULE" ]]; then used="it's the app's own module"
        elif [[ -d "$APP_PATH/Frameworks/$module.framework" ]]; then used="embedded in the app"
        elif own_swift_files | swift_imports | grep -Fx -- "$module" >/dev/null; then used="imported by a file the app's build compiles"
        fi
        if [[ "$in_build" == yes ]]; then scheme="$SCHEME_NAME builds it"
        else scheme="$(scheme_for_target "$target")"
        fi
    fi
    name="$(basename "$f")"
    facts="File:         $(short_path "$f")"
    facts+=$'\n'"Target:       ${target:-none} ${module:+(module $module)}"
    facts+=$'\n'"App's build:  ${target:+$([[ "$in_build" == yes ]] && echo "compiles $target" || echo "doesn't compile $target")} (scheme $SCHEME_NAME)"
    facts+=$'\n'"Used by app:  $used"
    facts+=$'\n'"Own scheme:   ${scheme:-none found}"
    facts+=$'\n'"Build logs:   ${logs:-0}; -primary-file commands for the file: ${primary:-0} (usable: ${usable:-0}), commands naming it: ${named:-0}, $module commands with caching: ${cached:-0}, whole-module: ${wmo:-0}"
    # The folders InjectionNext reads build logs from, as it printed them
    inj_dirs="$(tr -d '\r' 2>/dev/null < "${CONSOLE_LOG:-/dev/null}" | grep -aoE 'Setting derivedLog: .*' \
                | sed -E 's/^Setting derivedLog: //; s#/[^/]*$##' | sort -u || true)"
    if [[ -z "$target" ]]; then
        cause="No target built in this DerivedData folder compiles $name: it isn't a member of any target, or its target was never built from this workspace (only from another project or DerivedData folder)."
        fix="Check $name's Target Membership in Xcode. If it has one, build that target's scheme once from $CONTAINER (⌘B), then press r."
        if [[ "$(add_to_target_hint "$f")" == *"pod install"* ]]; then fix="$(add_to_target_hint "$f")"; fi
    elif [[ "${usable:-0}" -gt 0 ]]; then
        if [[ -n "$inj_dirs" ]] && ! grep -Fx -- "$LOGS_DIR" <<<"$inj_dirs" >/dev/null; then
            cause="The build logs in $(short_path "$LOGS_DIR") have a usable command for $name, but InjectionNext reads the logs in $(short_path "$(head -1 <<<"$inj_dirs")")."
            fix="Send the Details file: InjectionNext is looking in the wrong DerivedData folder."
        else
            cause="A build log has a usable command for $name now, but it wasn't there when you saved: the build that wrote it finished after the save."
            fix="Save $name again."
        fi
    elif [[ "${cached:-0}" -gt 0 ]]; then
        cause="Target $target was compiled with Compilation Caching, so its commands don't name the source files and InjectionNext can't use them. That build didn't come from hotreload-ios (e.g. ⌘R), which turns caching off."
        fix="Press r to rebuild with hotreload-ios."
    elif [[ "${wmo:-0}" -gt 0 ]]; then
        cause="Target $target is compiled whole-module, so no command compiles $name on its own. hotreload-ios asks for single-file builds, but SWIFT_OPTIMIZATION_LEVEL = -Owholemodule (or -wmo in OTHER_SWIFT_FLAGS) in $target's $CONFIG_NAME configuration overrides that."
        fix="Set $target's Optimization Level for $CONFIG_NAME to -Onone or -O (or remove -wmo), then press r."
    elif [[ "$in_build" == no && "$used" == no ]] && is_app_target "$target"; then
        cause="$name belongs to $target, a separate app ($target.app), not to the app that's running ($TARGET_NAME, scheme $SCHEME_NAME). $target's code never runs in $TARGET_NAME, so the edit can't reach it, and rebuilding $SCHEME_NAME doesn't compile it."
        fix="Make the change in $TARGET_NAME's own files, or hot reload $target instead: press q, then run hotreload-ios --scheme ${scheme:-<a scheme that runs $target>}."
    elif [[ "$in_build" == no && "$used" == no ]]; then
        cause="Scheme $SCHEME_NAME doesn't build target $target, and no Swift file the app's build compiles imports $module, so hotreload-ios doesn't build it either."
        fix="If the app uses $target, add it to scheme $SCHEME_NAME's Build list (or turn on Find Implicit Dependencies), then press r."
    elif [[ "$in_build" == no && -z "$scheme" ]]; then
        cause="The app uses target $target ($used), but scheme $SCHEME_NAME doesn't build it and no scheme in the project folder does, so nothing compiles $name with hotreload-ios's flags."
        fix="Add $target to scheme $SCHEME_NAME's Build list (Edit Scheme › Build), turn on Find Implicit Dependencies, or share a scheme for $target; then press r."
    elif [[ "$in_build" == no ]]; then
        cause="Scheme $SCHEME_NAME doesn't build target $target; scheme $scheme does, but no build log has a command for $name from it."
        fix="Check that scheme $scheme builds $target in $CONFIG_NAME for the Simulator, and that $name is in $target. The Details file has $module's commands."
    elif [[ "${logs:-0}" -eq 0 ]]; then
        cause="There are no build logs in $(short_path "$LOGS_DIR") (deleted, or cleaned by Xcode), so InjectionNext has no compile commands at all."
        fix="A rebuild writes them again (press r if it doesn't happen by itself)."
    else
        cause="Scheme $SCHEME_NAME compiles target $target, but no build log has a command for $name: xcodebuild keeps only its newest few build logs and deleted the one that compiled it, or it was last compiled by Xcode (⌘R doesn't log commands), or it is new."
        fix="A build with hotreload-ios's flags fixes it (it runs by itself; press r if it doesn't)."
    fi
    summary="Cause:        $cause"$'\n'"Fix:          $fix"$'\n'"Now:          $next"
    {
        echo "Project:       $CONTAINER · scheme $SCHEME_NAME ($CONFIG_NAME) · target $TARGET_NAME"
        echo "App:           $APP_PATH"
        echo "Logs:          $LOGS_DIR"
        echo
        echo "== Summary =="
        echo "$summary"
        echo
        echo "== Facts =="
        echo "$facts"
        echo "InjectionNext reads logs in: ${inj_dirs:-(not printed yet)}"
        echo
        echo "== File lists that have the file =="
        echo "${lists:-(none)}"
        echo "== Targets in the app's build log =="
        echo "${BUILT_TARGETS:-(none found)}"
        echo
        echo "== Targets of other schemes the app uses (target, file list) =="
        other_scheme_lists || true
        echo
        echo "== Compile commands that name the file (first 3, cut to 600 characters) =="
        grep -aF -- "$esc" <<<"$commands" | head -3 | cut -c1-600 || true
        if [[ -n "$module" ]]; then
            echo
            echo "== Compile commands of module $module (first 3, cut to 600 characters) =="
            grep -aF -- " -module-name $module " <<<"$commands" | head -3 | cut -c1-600 || true
        fi
    } | write_report "nocommand-$(basename "$f" .swift)" "why InjectionNext has no compile command for a file" "$summary"
}

# A saved .swift file InjectionNext has no compile command for can't be injected:
# a new or renamed file, or a file of a framework whose last build was ⌘R's.
# log-filter.pl lists such files in NEW_FILES; rebuild and relaunch once for
# them, which logs their command. A file the rebuild doesn't compile (a test
# file, a file in no target), or one still without a command after a rebuild,
# only gets a message from then on, until you press r.
restart_for_new_files() {
    [[ -s "$NEW_FILES" ]] || return 0
    sleep 1   # Xcode may still be writing the project file; renames save several files
    local files f restart="" inject="" name t other
    files="$(sort -u "$NEW_FILES")"
    rm -f "$NEW_FILES"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        name="$(basename "$f")"
        if ! is_own_path "$f"; then
            err "$name isn't in the last build (it's outside the project folder and the development pods and packages it builds). Press r to rebuild, then save again."
        elif ! grep -Fxq -- "$f" <<<"$REBUILT_FOR" && other="$(other_scheme_target "$f")" && [[ -n "$other" ]]; then
            # A framework another scheme builds: build that scheme (no restart),
            # then touch the file so InjectionNext tries again (D28)
            REBUILT_FOR+="$f"$'\n'
            if build_other_schemes "$other	$f" && wait_for_command "$f"; then
                resave "$f"
            else
                explain_no_command "$f" "nothing; save again or press r"
            fi
        elif grep -Fxq -- "$f" <<<"$NOT_IN_TARGET"; then
            err "$name isn't compiled by scheme $SCHEME_NAME (not in the app target or a target it builds), so it can't be hot reloaded. If you just added it to a target, press r."
            explain_no_command "$f" "nothing (not compiled by scheme $SCHEME_NAME)"
        elif grep -Fxq -- "$f" <<<"$WMO_FILES"; then
            err "$name is compiled whole-module, so it can't be hot reloaded (see the warning at start-up). Press r to rebuild and relaunch with the change."
        elif grep -Fxq -- "$f" <<<"$REBUILT_FOR"; then
            err "$name still has no compile command InjectionNext can use after a rebuild, so it can't be hot reloaded. Press r to rebuild and relaunch with the change."
            explain_no_command "$f" "nothing (already rebuilt once for it)"
        elif in_built_target "$f"; then
            inject+="$f"$'\n'   # a file the app's build already compiles: no restart needed (D31)
        elif t="$(unbuilt_target_of "$f")" && [[ -n "$t" ]] && ! project_changed_since_build; then
            # Only in targets the app neither builds nor uses (another app, an
            # unused framework): a rebuild wouldn't compile it, so don't restart (D36)
            if is_app_target "$t"; then
                err "$name is in $t, a different app from the one running ($TARGET_NAME), so it can't be hot reloaded here. Not restarting."
            else
                err "$name is in target $t, which scheme $SCHEME_NAME doesn't build and the app doesn't use, so it can't be hot reloaded. Not restarting."
            fi
            explain_no_command "$f" "nothing (rebuilding $SCHEME_NAME wouldn't compile it)"
        else
            restart+="$f"$'\n'
        fi
    done <<<"$files"
    if [[ -n "$inject" ]]; then
        REBUILT_FOR+="$inject"
        log "No compile command for $(sed '/^$/d; s#.*/##' <<<"$inject" | paste -sd, - | sed 's/,/, /g') in the build logs (last compiled by Xcode, or new to the logs). Building $SCHEME_NAME without restarting, then hot reloading…"
        while IFS= read -r f; do if [[ -n "$f" ]]; then touch "$f"; fi; done <<<"$inject"
        if xcodebuild_run; then
            while IFS= read -r f; do
                [[ -n "$f" ]] || continue
                if wait_for_command "$f"; then
                    resave "$f"
                else
                    explain_no_command "$f" "nothing; press r to rebuild and relaunch with the change"
                fi
            done <<<"$inject"
        else
            err "The build failed (see above). Fix it and save again, or press r."
        fi
    fi
    [[ -n "$restart" ]] || return 0
    log "No compile command yet for $(sed '/^$/d; s#.*/##' <<<"$restart" | paste -sd, - | sed 's/,/, /g') (new or renamed, or last built by ⌘R). Rebuilding and restarting…"
    while IFS= read -r f; do
        if [[ -n "$f" ]]; then explain_no_command "$f" "rebuild scheme $SCHEME_NAME and restart the app"; fi
    done <<<"$restart"
    REBUILT_FOR+="$restart"
    restart_app || return 0
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if ! in_built_target "$f" yes; then
            NOT_IN_TARGET+="$f"$'\n'
            err "$(basename "$f") isn't compiled by scheme $SCHEME_NAME (not in the app target or a target it builds), so it can't be hot reloaded. $(add_to_target_hint "$f")"
            explain_no_command "$f" "nothing (the rebuild didn't compile it)"
        fi
    done <<<"$restart"
}

# How to get $1 compiled: a file of a development pod (a folder with a
# .podspec above it) only joins the Pods project at `pod install`.
add_to_target_hint() {
    local d; d="$(dirname "$1")"
    while [[ "$d" != "/" && "$d" != "$HOME" && "$d" != "$PROJECT_DIR" ]]; do
        if compgen -G "$d/*.podspec" >/dev/null || compgen -G "$d/*.podspec.json" >/dev/null; then
            printf 'It belongs to development pod %s: run pod install so the Pods project lists it, then press r.' \
                "$(basename "$(compgen -G "$d/*.podspec*" | head -1)" | sed -E 's/\.podspec(\.json)?$//')"
            return 0
        fi
        d="$(dirname "$d")"
    done
    printf 'If it should be, add it to a target in Xcode, then press r.'
}

# MARK: - Why the app stopped

# When the app stops without being asked to, diagnose_stop prints why and saves a
# report with the details (D23). Its sources:
#   - simctl's exit status: not 0 only when simctl couldn't launch the app at all
#   - launchctl in the simulator: is the app in fact still running?
#   - the Simulator log: SpringBoard's "Process exited" line (crash signal, exit()
#     or termination by the system) and launchd's exit status (from runningboardd)
#   - the crash report in ~/Library/Logs/DiagnosticReports (written ~10 s after a crash)
#   - the app's unfiltered console output (CONSOLE_LOG)
# The report goes to REPORTS_DIR (write_report).

# Reads crash reports (.ips files: a JSON header line, then a JSON body).
#   find BUNDLE_ID PID SINCE  newest report of that app process written since SINCE (epoch s)
#   summary PATH              KEY<tab>value lines: EXCEPTION, MESSAGE, WHERE, INJECTION
#   details PATH              readable text: exception, messages, the crashed thread's frames
crash_report() {
    /usr/bin/python3 - "$@" 2>/dev/null <<'PY' || true
import glob, json, os, sys

def load(path):
    with open(path) as f:
        head = json.loads(f.readline())
        return head, json.loads(f.read())

mode, args = sys.argv[1], sys.argv[2:]
if mode == "find":
    bundle, pid, since = args[0], args[1], float(args[2])
    found = []
    for path in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*.ips")):
        try:
            mtime = os.path.getmtime(path)
            if mtime < since:
                continue
            head, body = load(path)
        except (OSError, ValueError):
            continue
        if head.get("bundleID") == bundle and (not pid or str(body.get("pid")) == pid):
            found.append((mtime, path))
    if found:
        print(max(found)[1])
    sys.exit()

head, body = load(args[0])
images = body.get("usedImages", [])
threads = body.get("threads", [])
crashed = next((t for t in threads if t.get("triggered")), None)
if crashed is None and threads:
    crashed = threads[min(body.get("faultingThread", 0), len(threads) - 1)]
frames = (crashed or {}).get("frames", [])

def image(frame):
    i = frame.get("imageIndex", -1)
    return images[i] if 0 <= i < len(images) else {}

def in_app(frame):
    return "/Containers/Bundle/Application/" in image(frame).get("path", "")

def in_hot_reload(frame):   # InjectionNext's bundle or the AutoReload helper
    img = image(frame)
    return "iOSInjection" in img.get("path", "") or img.get("name") == "AutoReload.dylib"

def frame_text(frame):
    img = image(frame)
    name = img.get("name") or os.path.basename(img.get("path", "")) or "???"
    if "symbol" in frame:
        text = "%s + %d" % (frame["symbol"], frame.get("symbolLocation", 0))
    else:
        text = "0x%x" % frame.get("imageOffset", 0)
    if not frame.get("sourceFile", "<").startswith("<"):   # not "<compiler-generated>"
        text += " (%s:%s)" % (os.path.basename(frame["sourceFile"]), frame.get("sourceLine", "?"))
    return "%s · %s" % (name, text)

exc, term = body.get("exception", {}), body.get("termination", {})
exception = exc.get("type", "")
if exc.get("signal"):
    exception += " (%s)" % exc["signal"]
if exc.get("subtype"):
    exception += ": " + exc["subtype"]
messages = [m.strip() for ms in body.get("asi", {}).values() for m in ms if m.strip()]
messages += [d.strip() for d in term.get("details", []) if d.strip()]
# The innermost frame in code that isn't the system's: the app's or hot reload's.
where = next((f for f in frames if in_app(f) or in_hot_reload(f)), frames[0] if frames else None)

if mode == "summary":
    if exception:
        print("EXCEPTION\t" + exception)
    if messages:
        print("MESSAGE\t" + messages[0].splitlines()[0][:300])
    if where:
        print("WHERE\t" + frame_text(where))
        if in_hot_reload(where):
            print("INJECTION\t" + image(where).get("name", "?"))
else:
    print("Exception:   " + (exception or "?"))
    if term:
        print("Termination: %s %s%s" % (term.get("namespace", ""), term.get("indicator", term.get("code", "")),
                                        " (sent by %s)" % term["byProc"] if term.get("byProc") else ""))
    for m in messages:
        print("Message:     " + m.replace("\n", "\n             "))
    if crashed is not None:
        label = crashed.get("name") or crashed.get("queue") or ""
        print("Crashed thread %d%s:" % (threads.index(crashed), " (%s)" % label if label else ""))
        for i, f in enumerate(frames[:40]):
            print("  %2d  %s" % (i, frame_text(f)))
        if len(frames) > 40:
            print("  … %d more frames" % (len(frames) - 40))
PY
}

# Prints why the app stopped and saves a report with everything that was found.
#   $1 = simctl's exit status   $2 = seconds since launch
#   $3 = 1 when the app won't be restarted (start-up stop): then it's worth waiting
#        for the crash report
diagnose_stop() {
    local status="$1" elapsed="$2" early="$3"
    local pid="" running="" all_log="" end_log="" app_log="" context="" pending="" launchd=""
    local exit_code="" signal="" crashed="" reason="" hint="" launch_error="" output_line=""
    local crash="" exception="" message="" where="" injection="" key value i summary exe
    err "The app stopped ${elapsed}s after launching."

    # Is the app in fact still running? Then only simctl ended.
    pid="$(xcrun simctl spawn "$SIM_ID" launchctl list 2>/dev/null \
           | awk -v label="UIKitApplication:$BUNDLE_ID[" '$1 ~ /^[0-9]+$/ && index($3, label) == 1 { print $1; exit }' \
           || true)"
    if [[ -n "$pid" ]]; then running=1; fi

    if [[ -z "$running" ]]; then
        # How it ended (SpringBoard, runningboardd), and the app's own errors and faults.
        exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist" 2>/dev/null \
               || basename "$APP_PATH" .app)"
        all_log="$(xcrun simctl spawn "$SIM_ID" log show --style compact \
            --start "$(date -r $((LAUNCHED_AT - 2)) '+%Y-%m-%d %H:%M:%S')" \
            --predicate "(eventMessage CONTAINS \"app<$BUNDLE_ID\" AND ((process == \"SpringBoard\" AND (eventMessage CONTAINS \"Process exited\" OR eventMessage CONTAINS \"pending exit\")) OR (process == \"runningboardd\" AND eventMessage CONTAINS \"termination reported\"))) OR (process == \"$exe\" AND (messageType == error OR messageType == fault))" \
            2>/dev/null || true)"
        # The app's pid: from the last "Process exited" line, else from simctl's
        # "<bundle id>: <pid>" line (simctl only prints it when it exits normally).
        pid="$(sed -nE "s/.*Process exited: .*app<$BUNDLE_ID>:([0-9]+).*/\1/p" <<<"$all_log" | tail -1 || true)"
        if [[ -z "$pid" ]]; then
            pid="$(tr -d '\r' 2>/dev/null < "$CONSOLE_LOG" | awk -v p="$BUNDLE_ID: " '
                index($0, p) == 1 && substr($0, length(p) + 1) ~ /^[0-9]+$/ { pid = substr($0, length(p) + 1) }
                END { print pid }' || true)"
        fi
    fi

    # No pid and a failing simctl: the app never started.
    if [[ -z "$pid" ]] && (( status != 0 )); then
        launch_error="$(tr -d '\r' 2>/dev/null < "$CONSOLE_LOG" | sed -n '/An error was encountered/,$p' \
                        | sed -E 's/^[[:space:]]+//' | head -8 || true)"
    fi

    if [[ -n "$pid" && -z "$running" ]]; then
        end_log="$(grep -E '^[0-9]{4}-[^ ]+ [^ ]+ +[A-Za-z]+ +(SpringBoard|runningboardd)\[' <<<"$all_log" \
                   | grep -F ">:$pid" || true)"
        app_log="$(grep -vE '^Timestamp|^[0-9]{4}-[^ ]+ [^ ]+ +[A-Za-z]+ +(SpringBoard|runningboardd)\[' <<<"$all_log" \
                   | tail -100 || true)"
        # "<RBSProcessExitContext| voluntary>" or "… domain:signal(2) code:SIGSEGV(11)>>"
        context="$(sed -nE 's/.*Process exited: .*<RBSProcessExitContext\| *(.*)>\.?$/\1/p' <<<"$end_log" | head -1 || true)"
        if [[ "$context" == *domain:* ]]; then
            context="$(sed -E 's/.*(domain:[^>]*).*/\1/' <<<"$context")"
        fi
        pending="$(sed -nE 's/.*pending exit for reason: (.*)$/\1/p' <<<"$end_log" | head -1 || true)"
        if [[ "$pending" == "workspace client connection invalidated" ]]; then pending=""; fi
        # launchd's (domain, code, wait status); domain 0 is a normal exit.
        launchd="$(sed -nE 's/.*termination reported by launchd \(([0-9]+), ([0-9]+), ([0-9]+)\).*/\1 \3/p' \
                   <<<"$end_log" | head -1 || true)"
        if [[ "$launchd" == "0 "* ]]; then exit_code=$(( ${launchd#0 } >> 8 & 255 )); fi
    fi

    signal="$(sed -nE 's/.*code:(SIG[A-Z]+).*/\1/p' <<<"$context")"
    case "$signal" in
        SIGSEGV|SIGBUS|SIGILL|SIGFPE|SIGTRAP|SIGABRT|SIGSYS) crashed=1 ;;
    esac

    # A crash report is written about 10 s after a crash. Waited for only when the
    # app won't be restarted anyway and the stop was, or may have been, a crash.
    if [[ -n "$pid" && -z "$running" && ( -n "$crashed" || -z "$context" ) ]]; then
        crash="$(crash_report find "$BUNDLE_ID" "$pid" $((LAUNCHED_AT - 2)))"
        if [[ -z "$crash" && -n "$early" ]]; then
            printf '   Waiting for the crash report (the Simulator takes about 10 s to write it)…\n' >&2
            for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
                sleep 1
                crash="$(crash_report find "$BUNDLE_ID" "$pid" $((LAUNCHED_AT - 2)))"
                if [[ -n "$crash" ]]; then break; fi
            done
        fi
    fi
    if [[ -n "$crash" ]]; then
        while IFS=$'\t' read -r key value; do
            case "$key" in
                EXCEPTION) exception="$value" ;;
                MESSAGE)   message="$value" ;;
                WHERE)     where="$value" ;;
                INJECTION) injection="$value" ;;
            esac
        done < <(crash_report summary "$crash")
    fi

    # The app's last words, if it printed a fatal error.
    output_line="$(tr -d '\r' 2>/dev/null < "$CONSOLE_LOG" \
        | grep -aE 'Fatal error|dyld\[[0-9]+\]|uncaught exception|Assertion failure|Precondition failed' \
        | tail -1 | cut -c1-300 || true)"

    if [[ -z "$pid" ]] && (( status != 0 )); then
        reason="simctl couldn't launch the app (exit status $status)."
        hint="If it was just installed, the Simulator may still be registering it (big apps take longer). Press r to try again."
    elif [[ -n "$running" ]]; then
        reason="The app is still running (pid $pid). Only simctl, which streams its console, ended (exit status $status)."
        hint="Press r to relaunch it with hot reload."
    elif [[ -n "$crashed" ]]; then
        reason="The app crashed ($signal)."
        case "$signal" in
            SIGTRAP) hint="A Swift runtime error (fatalError, force-unwrapping nil, index out of range, …) or a trap." ;;
            SIGABRT) hint="abort(): an uncaught exception, a failed assertion, or a library dyld couldn't load." ;;
            SIGSEGV|SIGBUS) hint="A bad memory access." ;;
        esac
    else
        case "$context" in
            voluntary)
                reason="The app quit by itself (exit code ${exit_code:-unknown}). It didn't crash."
                hint="Something in the app called exit(). Some apps, or security SDKs in them, quit on purpose when they find injected libraries (DYLD_INSERT_LIBRARIES) or XCTest loaded; hot reload needs both." ;;
            *SIGKILL*)
                reason="The app was killed (SIGKILL)${pending:+: $pending}."
                hint="By the system or another process. No crash report is written for this." ;;
            *signal*)
                reason="The app was stopped by a signal from another process ($signal)${pending:+: $pending}."
                hint="Not a crash. Killing simctl, for example, passes SIGTERM on to the app." ;;
            *force-quit*)
                reason="The app was terminated from outside (simctl terminate, Xcode, or swiped away in the app switcher)." ;;
            *watchdog*|*8badf00d*)
                reason="The system killed the app because it was unresponsive for too long ($context)."
                hint="Its main thread was blocked, for example during launch." ;;
            *jetsam*)
                reason="The system killed the app for using too much memory ($context)." ;;
            "")
                if [[ -n "$exception" ]]; then reason="The app crashed: $exception."
                else reason="The Simulator log doesn't say why the app stopped."; fi ;;
            *)
                reason="The app was stopped: $context${pending:+ ($pending)}." ;;
        esac
    fi
    if [[ -n "$injection" ]]; then
        hint="It crashed inside $injection, hot reload's code rather than the app's. Please report it with the report file below."
    fi

    summary="Why:          $reason"
    if [[ -n "$hint" ]]; then summary+=$'\n'"              $hint"; fi
    if [[ -n "$launch_error" ]]; then
        summary+=$'\n'"simctl said:  $(sed '2,$s/^/              /' <<<"$launch_error")"
    fi
    if [[ -n "${output_line:-$message}" ]]; then summary+=$'\n'"Message:      ${output_line:-$message}"; fi
    if [[ -n "$where" ]]; then summary+=$'\n'"Crashed in:   $where"; fi
    if [[ -n "$crash" ]]; then summary+=$'\n'"Crash report: $(short_path "$crash")"; fi

    {
        echo "macOS:         $(sw_vers -productVersion 2>/dev/null || true) ($(uname -m))"
        echo "Simulator:     $(xcrun simctl list devices 2>/dev/null \
                               | awk -v id="$SIM_ID" '/^-- / { rt = $0 } index($0, id) { sub(/^ +/, ""); print $0 " " rt }' || true)"
        echo "Project:       $CONTAINER · scheme $SCHEME_NAME ($CONFIG_NAME) · target $TARGET_NAME"
        echo "App:           $BUNDLE_ID · $APP_PATH"
        echo "Launched:      $(date -r "$LAUNCHED_AT" '+%H:%M:%S'), stopped after ${elapsed}s"
        echo "simctl status: $status"
        echo "App pid:       ${pid:-unknown}${running:+ (still running)}"
        echo "Network guard: ${HOTRELOAD_NETWORK_GUARD:-1}"
        echo "Hide XCTest:   ${HOTRELOAD_HIDE_XCTEST:-1}"
        echo
        echo "== Summary =="
        echo "$summary"
        echo
        echo "== Simulator log: how the app ended =="
        echo "${end_log:-(nothing found)}"
        echo
        echo "== Crash report =="
        if [[ -n "$crash" ]]; then
            echo "$crash"
            crash_report details "$crash"
        else
            echo "None found. A crash report appears in ~/Library/Logs/DiagnosticReports about 10 s after a crash;"
            echo "none is written when the app quits by itself or is killed with SIGKILL."
        fi
        echo
        echo "== App console, last 200 lines (unfiltered) =="
        tr -d '\r' 2>/dev/null < "$CONSOLE_LOG" | tail -200 || true
        echo
        echo "== Simulator log: errors and faults from the app process =="
        echo "${app_log:-(none)}"
    } | write_report "$BUNDLE_ID" "why the app stopped" "$summary"
}

# Watches the keyboard and the app until you quit:
#   r → restart (rebuild changed files + relaunch)      q → quit
#   app stopped on its own (e.g. crashed) → restart automatically, unless it
#   stopped within CRASH_WINDOW seconds of launching (likely a crash on start-up).
watch_app() {
    local key interactive=0 status elapsed fails=0 fails_at=$SECONDS
    [[ -t 0 ]] && interactive=1
    while true; do
        if (( interactive )); then
            key="" status=0
            IFS= read -rsn1 -t 1 key || status=$?
            # A terminal that closed without a SIGHUP reaching us (an expect that
            # exits, a killed terminal app) makes read fail at once, forever: the
            # loop would spin at full CPU. bash 3.2 returns 1 for a timeout too,
            # so tell them apart by time: a timeout takes a second, so five
            # failures within one second mean the terminal is gone.
            if (( status != 0 )); then
                if (( SECONDS == fails_at )); then fails=$((fails + 1)); else fails=1 fails_at=$SECONDS; fi
                if (( fails >= 5 )); then quit; fi
            fi
            case "$key" in
                r|R) log "Restarting…"; NOT_IN_TARGET=""; REBUILT_FOR=""; restart_app || true ;;
                q|Q) quit ;;
            esac
        else
            sleep 1
        fi

        if [[ -n "$APP_PID" ]]; then restart_for_new_files || true; fi

        if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            status=0
            wait "$APP_PID" 2>/dev/null || status=$?
            APP_PID=""
            elapsed=$(( $(date +%s) - LAUNCHED_AT ))
            if (( elapsed < CRASH_WINDOW )); then
                diagnose_stop "$status" "$elapsed" 1
                err "The app stopped within ${CRASH_WINDOW}s of launching, so it isn't restarted automatically (to avoid a crash loop)."
                err "Fix the cause above, save, then press r."
                if (( ! interactive )); then exit 1; fi   # cleanup removes the session's files
            else
                diagnose_stop "$status" "$elapsed" ""
                err "Restarting…"
                restart_app || true
            fi
        fi
    done
}

quit() {
    trap - HUP INT TERM
    { echo; log "Stopping"; } 2>/dev/null || true   # the terminal may be gone
    exit 0   # cleanup (the EXIT trap) stops the app and removes the session's files
}

# However the script ends (q, Ctrl-C, a closed terminal, an error): stop the app
# it launched and remove this session's files. Runs once; subshells don't run it.
cleanup() {
    trap - EXIT
    set +e   # every step runs, even if one fails (e.g. writing to a closed terminal)
    stop_app
    rm -rf "$PRIME_DIR" "$NEW_FILES" "$CONSOLE_LOG" "$COMMANDS_CACHE" "$COMMANDS_CACHE".*
}

# Removes the files of sessions that ended without cleaning up (killed with
# SIGKILL, or from before cleanup existed): the <pid> and <pid>.* entries of the
# prime folder whose process is gone.
clean_stale_sessions() {
    local entry pid
    for entry in "$CACHE_DIR"/prime/*; do
        [[ -e "$entry" ]] || continue
        pid="${entry##*/}"; pid="${pid%%.*}"
        [[ "$pid" =~ ^[0-9]+$ && "$pid" != "$$" ]] || continue
        if ! kill -0 "$pid" 2>/dev/null; then rm -rf "$entry"; fi
    done
}

# MARK: - Uninstall

# Command links that point to this tool: the current name and the old `hotreload`.
tool_links() {
    local link target
    for link in "$HOME/.local/bin/hotreload-ios" "$HOME/.local/bin/hotreload" \
                "$(command -v hotreload-ios 2>/dev/null || true)"; do
        [[ -L "$link" ]] || continue
        target="$(readlink "$link")"
        if [[ "$target" == "$TOOL_DIR/"* || "$target" == */hotreload/hotreload.sh ]]; then
            echo "$link"
        fi
    done | awk '!seen[$0]++'
}

# Other hotreload-ios sessions still running (not this uninstall): the pid of
# each session's main shell. Its subshells (key reader, process substitutions)
# are left out; they end with it.
running_sessions() {
    ps -Ao pid=,ppid=,command= | awk -v me=$$ '
        $1 != me && /hotreload(-ios)?(\.sh)?( |$)/ && !/ uninstall/ && !/awk / { parent[$1] = $2 }
        END { for (p in parent) if (!(parent[p] in parent)) print p }'
}

# A process and everything it started, children first.
process_tree() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null || true); do process_tree "$child"; done
    echo "$1"
}

# Which of the given pids are still running, in SESSIONS_ALIVE; waits up to
# $1 tenths of a second for all of them to end.
SESSIONS_ALIVE=()
wait_sessions() {
    local tenths="$1" pid i; shift
    for i in $(seq 0 3 "$tenths"); do
        SESSIONS_ALIVE=()
        for pid in "$@"; do
            if kill -0 "$pid" 2>/dev/null; then SESSIONS_ALIVE+=("$pid"); fi
        done
        (( ${#SESSIONS_ALIVE[@]} )) || return 0
        sleep 0.3
    done
    return 1
}

# Signal everything the given sessions started (not the sessions themselves).
signal_children() {
    local sig="$1" pid child; shift
    for pid in "$@"; do
        while IFS= read -r child; do
            if [[ "$child" != "$pid" ]]; then kill "-$sig" "$child" 2>/dev/null || true; fi
        done < <(process_tree "$pid")
    done
}

# Stop other sessions the way q does: TERM runs their quit(), which terminates
# the app and removes their temporary files (D20). Bash runs that trap only when
# its foreground command ends, so a session still busy after 3 s (in a build)
# also gets TERM for what it started; one still running after 10 s is killed.
stop_sessions() {
    log "Stopping hotreload-ios in the other terminal(s)…"
    kill -TERM "$@" 2>/dev/null || true
    wait_sessions 30 "$@" && return 0
    signal_children TERM "${SESSIONS_ALIVE[@]}"
    wait_sessions 70 "${SESSIONS_ALIVE[@]}" && return 0
    local stuck=("${SESSIONS_ALIVE[@]}")
    signal_children KILL "${stuck[@]}"
    kill -KILL "${stuck[@]}" 2>/dev/null || true
    err "Had to force-stop session(s) ${stuck[*]}; their app may still be open in the Simulator."
}

uninstall() {
    local links=() items=() sessions=() link pid
    while IFS= read -r link; do [[ -n "$link" ]] && links+=("$link"); done < <(tool_links)
    while IFS= read -r pid; do [[ -n "$pid" ]] && sessions+=("$pid"); done < <(running_sessions)

    for pid in ${sessions[@]+"${sessions[@]}"}; do
        items+=("session   hotreload-ios running in another terminal (pid $pid, $(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ' || true)): stopped first")
    done
    for link in ${links[@]+"${links[@]}"}; do items+=("command   $link"); done
    if [[ -d "$CACHE_DIR" ]]; then
        items+=("download  $CACHE_DIR ($(du -sh "$CACHE_DIR" 2>/dev/null | cut -f1 | tr -d ' '), InjectionNext + helper + reports)")
    fi
    if [[ -d "$OLD_CACHE_DIR" ]]; then
        items+=("download  $OLD_CACHE_DIR ($(du -sh "$OLD_CACHE_DIR" 2>/dev/null | cut -f1 | tr -d ' '), InjectionIII from older versions)")
    fi
    if (( ARG_ALL )); then
        # Refuse anything that doesn't look like this tool's folder.
        [[ -f "$TOOL_DIR/hotreload-ios.sh" && -f "$TOOL_DIR/AutoReload.m" && "$TOOL_DIR" != "$HOME" ]] \
            || die "Not deleting $TOOL_DIR: it doesn't look like the hotreload-ios folder."
        items+=("folder    $TOOL_DIR (scripts and docs)")
    fi

    if (( ${#items[@]} == 0 )); then
        log "Nothing to remove: hotreload-ios is not installed."
        return 0
    fi

    log "This will remove:"
    printf '   %s\n' "${items[@]}"
    if (( ARG_ALL )) && [[ -d "$TOOL_DIR/.git" ]]; then
        local changed unpushed
        changed="$(git -C "$TOOL_DIR" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
        # Commits not on GitHub yet; with no upstream, every commit counts.
        unpushed="$(git -C "$TOOL_DIR" rev-list --count '@{u}..HEAD' 2>/dev/null \
                    || git -C "$TOOL_DIR" rev-list --count HEAD 2>/dev/null || echo 0)"
        if (( changed > 0 )); then
            err "The folder has $changed uncommitted change(s); they will be lost."
        fi
        if (( unpushed > 0 )); then
            err "The folder has $unpushed commit(s) not pushed to GitHub; they will be lost."
        fi
    fi
    if (( ! ARG_YES )); then
        is_interactive || die "Run with --yes to uninstall without asking."
        local answer
        read -r -p "   Remove? [y/N] " answer || true
        [[ "$answer" == [yY]* ]] || { log "Nothing removed."; return 0; }
    fi

    if (( ${#sessions[@]} )); then stop_sessions "${sessions[@]}"; fi

    for link in ${links[@]+"${links[@]}"}; do rm -f "$link"; done
    rm -rf "$CACHE_DIR" "$OLD_CACHE_DIR"
    log "Removed the hotreload-ios command and the InjectionNext download."

    echo "   Not touched (remove them yourself if you like):"
    local app
    for app in /Applications/InjectionNext.app /Applications/InjectionIII.app; do
        if [[ -d "$app" ]]; then echo "   - $app (installed separately, not by this tool)"; fi
    done
    echo "   - .hotreload-ios files in your projects"
    echo "   - the PATH line for ~/.local/bin in ~/.zshrc, if you added it (other tools may use it)"
    if (( ARG_ALL )); then
        cd "$HOME"
        rm -rf "$TOOL_DIR"
        log "Deleted $TOOL_DIR."
    else
        echo "   - the tool folder: $TOOL_DIR (hotreload-ios uninstall --all deletes it too)"
        echo "   To install again: $TOOL_DIR/install.sh"
    fi
}

# MARK: - Main

prepare_project() {
    find_project_dir
    load_project_file
    check_project_location
    choose_container
    choose_scheme
    # Empty = not chosen: load_build_settings takes the scheme's Run configuration.
    CONFIG_NAME="${ARG_CONFIGURATION:-${CONFIGURATION:-${FILE_CONFIGURATION:-}}}"
    VERBOSE_ON="${ARG_VERBOSE:-${VERBOSE:-${FILE_VERBOSE:-}}}"
    [[ "$VERBOSE_ON" == 1 || "$VERBOSE_ON" == [yY]* || "$VERBOSE_ON" == true ]] && VERBOSE_ON=1 || VERBOSE_ON=""
    AUTO_RESTART_ON="${AUTO_RESTART:-${FILE_AUTO_RESTART:-1}}"
    [[ "$AUTO_RESTART_ON" == 0 || "$AUTO_RESTART_ON" == [nN]* || "$AUTO_RESTART_ON" == false ]] && AUTO_RESTART_ON="" || AUTO_RESTART_ON=1
    load_launch_settings
}

# MARK: - What the app is launched with

OPEN_URL_ON=""        # link opened in the app after each launch (D42)
APP_LAUNCH_ARGS=()    # the app's launch arguments (D41)
APP_ENV_ARGS=()       # SIMCTL_CHILD_KEY=VALUE for each variable set with --env / APP_ENV_KEY (D41)

# Splits $1 into words the way a shell does (quotes group words; nothing is
# expanded or run), one per line, each prefixed with "w:" so an empty word
# ("") still shows. Fails, saying why, on an unmatched quote.
split_words() {
    /usr/bin/python3 -c '
import shlex, sys
try:
    words = shlex.split(sys.argv[1])
except ValueError as e:
    sys.exit(str(e))
if any("\n" in w for w in words):
    sys.exit("a line break inside an argument")
for w in words:
    print("w:" + w)
' "$1"
}

# Sets OPEN_URL_ON, APP_LAUNCH_ARGS and APP_ENV_ARGS from the options, the
# environment and .hotreload-ios (in that order), and says what they are.
#   launch arguments: everything after `--`, else APP_ARGS (split like a shell)
#   environment: APP_ENV_<KEY> lines of .hotreload-ios, then each --env (a later
#   one wins); exported SIMCTL_CHILD_<KEY> variables reach the app as well.
load_launch_settings() {
    local raw words w entry key names=""
    OPEN_URL_ON="${ARG_OPEN_URL:-${OPEN_URL:-$FILE_OPEN_URL}}"
    if [[ -n "$OPEN_URL_ON" && ! "$OPEN_URL_ON" =~ ^[A-Za-z][A-Za-z0-9+.-]*: ]]; then
        die "OPEN_URL needs a full link with a scheme, like myapp://cart (got: $OPEN_URL_ON)"
    fi

    APP_LAUNCH_ARGS=()
    if (( ARG_APP_ARGS_GIVEN )); then
        APP_LAUNCH_ARGS=(${ARG_APP_ARGS[@]+"${ARG_APP_ARGS[@]}"})
    else
        raw="${APP_ARGS:-$FILE_APP_ARGS}"
        words="$(split_words "$raw" 2>&1)" || die "Can't split APP_ARGS into arguments ($words): $raw"
        while IFS= read -r w; do
            if [[ -n "$w" ]]; then APP_LAUNCH_ARGS+=("${w#w:}"); fi
        done <<<"$words"
    fi

    APP_ENV_ARGS=()
    for entry in ${FILE_APP_ENV[@]+"${FILE_APP_ENV[@]}"} ${ARG_ENV[@]+"${ARG_ENV[@]}"}; do
        key="${entry%%=*}"
        if [[ "$entry" != *=* || ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            die "An app environment variable needs KEY=VALUE, with a KEY of letters, digits and _ (got: $entry)"
        fi
        case "$key" in
            DYLD_*|INJECTION_*|HOTRELOAD_*)
                die "$key can't be set for the app: hotreload-ios sets the DYLD_*, INJECTION_* and HOTRELOAD_* variables itself." ;;
        esac
        APP_ENV_ARGS+=("SIMCTL_CHILD_$entry")
        case ",$names," in *",$key,"*) ;; *) names+="${names:+,}$key" ;; esac
    done

    if (( ${#APP_LAUNCH_ARGS[@]} )); then log "App arguments:$(printf ' %q' "${APP_LAUNCH_ARGS[@]}")"; fi
    if [[ -n "$names" ]]; then log "App environment: ${names//,/, }"; fi
    if [[ -n "$OPEN_URL_ON" ]]; then log "Opens $OPEN_URL_ON in the app after each launch"; fi
}

# MARK: - Version

version_line() {
    local commit
    commit="$(git -C "$TOOL_DIR" describe --always --dirty 2>/dev/null || true)"
    printf 'hotreload-ios %s (InjectionNext %s%s)\n' "$TOOL_VERSION" "$INJECTION_VERSION" "${commit:+, commit $commit}"
}

# The TOOL_VERSION in hotreload-ios.sh at git revision $1 of the tool folder.
version_at() {
    git -C "$TOOL_DIR" show "$1:hotreload-ios.sh" 2>/dev/null \
        | sed -nE 's/^TOOL_VERSION="([^"]+)".*/\1/p' | head -1 || true
}

# Runs git with $@ in the tool folder, printing its output, giving up after 15 s
# and never asking for a password (so `version` can't hang).
git_quick() {
    local out pid i status=124
    out="$(mktemp "${TMPDIR:-/tmp}/hotreload-ios-git.XXXXXX")" || return 1
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10" \
        git -C "$TOOL_DIR" "$@" >"$out" 2>/dev/null &
    pid=$!
    for ((i = 0; i < 150; i++)); do
        if ! kill -0 "$pid" 2>/dev/null; then status=0; wait "$pid" || status=$?; break; fi
        sleep 0.1
    done
    if [[ "$status" == 124 ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    cat "$out"; rm -f "$out"
    return "$status"
}

# `hotreload-ios version`: the version line, which copy of the tool runs, and
# whether the GitHub repository it was cloned from has a newer version on its
# branch (D32). Read-only: it fetches, it never pulls.
version_details() {
    local cmd link branch upstream remote_ref changed behind ahead remote_version main_version heads=""
    version_line
    cmd="$(command -v hotreload-ios 2>/dev/null || true)"
    if [[ -n "$cmd" ]]; then
        link="$(readlink "$cmd" 2>/dev/null || true)"
        printf '  Command:   %s%s\n' "$(short_path "$cmd")" "${link:+ → $(short_path "$link")}"
    else
        printf '  Command:   not on PATH (run ./install.sh)\n'
    fi
    printf '  Running:   %s\n' "$(short_path "$TOOL_DIR/hotreload-ios.sh")"
    if ! git -C "$TOOL_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        printf '  Updates:   can'"'"'t check: %s isn'"'"'t a git clone\n' "$(short_path "$TOOL_DIR")"
        return 0
    fi
    branch="$(git -C "$TOOL_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    upstream="$(git -C "$TOOL_DIR" rev-parse --abbrev-ref '@{u}' 2>/dev/null || true)"
    changed="$(git -C "$TOOL_DIR" status --porcelain 2>/dev/null | grep -c . || true)"
    printf '  Branch:    %s%s%s\n' "$branch" "${upstream:+ (tracks $upstream)}" \
        "$([[ "${changed:-0}" -gt 0 ]] && printf ', %s file(s) changed and not committed' "$changed")"
    if ! git -C "$TOOL_DIR" remote get-url origin >/dev/null 2>&1; then
        printf '  Updates:   can'"'"'t check: the clone has no remote named origin\n'
        return 0
    fi
    # Compare with the branch it tracks; without one, with the same branch on origin
    remote_ref="$upstream"
    if [[ -z "$remote_ref" || "$remote_ref" != origin/* ]]; then remote_ref="origin/$branch"; fi
    printf '  Checking:  %s …\n' "$(git -C "$TOOL_DIR" remote get-url origin 2>/dev/null)"
    if ! heads="$(git_quick ls-remote --heads origin)"; then
        if git -C "$TOOL_DIR" rev-parse --verify --quiet "$remote_ref" >/dev/null; then
            printf '  Network:   ⚠️ couldn'"'"'t reach origin (no network or no access); comparing with the copy of %s fetched earlier\n' "$remote_ref"
        else
            printf '  Updates:   ⚠️ couldn'"'"'t reach origin (no network or no access)\n'
            return 0
        fi
    elif ! grep -q "[[:space:]]refs/heads/${remote_ref#origin/}\$" <<<"$heads"; then
        printf '  Updates:   branch %s isn'"'"'t on origin (not pushed)\n' "${remote_ref#origin/}"
        remote_ref=""
    else
        git_quick fetch --quiet origin "${remote_ref#origin/}" >/dev/null || true
    fi
    if [[ -z "$remote_ref" ]]; then
        :
    elif ! git -C "$TOOL_DIR" rev-parse --verify --quiet "$remote_ref" >/dev/null; then
        printf '  Updates:   %s isn'"'"'t known here yet\n' "$remote_ref"
    else
        behind="$(git -C "$TOOL_DIR" rev-list --count "HEAD..$remote_ref" 2>/dev/null || echo 0)"
        ahead="$(git -C "$TOOL_DIR" rev-list --count "$remote_ref..HEAD" 2>/dev/null || echo 0)"
        remote_version="$(version_at "$remote_ref")"
        if [[ "$behind" -eq 0 && "$ahead" -eq 0 ]]; then
            printf '  Updates:   ✓ up to date with %s (%s)\n' "$remote_ref" "${remote_version:-?}"
        elif [[ "$behind" -gt 0 && "$ahead" -eq 0 ]]; then
            printf '  Updates:   ⬆️ %s has %s (%s newer commit(s)). Update with:\n' "$remote_ref" "${remote_version:-?}" "$behind"
            printf '               git -C %q pull\n' "$TOOL_DIR"
        elif [[ "$behind" -eq 0 ]]; then
            printf '  Updates:   %s commit(s) here aren'"'"'t on %s yet (%s there)\n' "$ahead" "$remote_ref" "${remote_version:-?}"
        else
            printf '  Updates:   ⚠️ this clone and %s have both changed (%s here, %s there: %s). Merge or reset by hand.\n' \
                "$remote_ref" "$ahead" "$behind" "${remote_version:-?}"
        fi
    fi
    # On another branch than main, also say what main has
    if [[ "$remote_ref" != origin/main && -n "$heads" ]] && grep -q "[[:space:]]refs/heads/main\$" <<<"$heads" \
       && git_quick fetch --quiet origin main >/dev/null \
       && git -C "$TOOL_DIR" rev-parse --verify --quiet origin/main >/dev/null; then
        main_version="$(version_at origin/main)"
        printf '  main:      origin/main has %s\n' "${main_version:-?}"
    fi
}

# Sourced (tests/run.sh): only define the functions.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then return 0; fi

trap quit HUP INT TERM
trap cleanup EXIT

case "$COMMAND" in
    version-line)
        version_line; exit 0 ;;
    version)
        version_details; exit 0 ;;
    uninstall)
        uninstall; exit 0 ;;
    setup)
        ensure_injection; verify_injection; ensure_helper; log "Ready: hotreload-ios $TOOL_VERSION · $INJECTION_APP" ;;
    launch)
        ensure_injection; verify_injection; ensure_helper; check_mac; clean_stale_sessions
        prepare_project; ensure_simulator; load_build_settings
        install_app || exit 1
        start_app; watch_app ;;
    run)
        ensure_injection; verify_injection; ensure_helper; check_mac; clean_stale_sessions
        prepare_project; ensure_simulator; load_build_settings
        stop_app   # a running copy's file watcher would react to the build
        if build_and_install; then
            start_app
        else
            is_interactive || exit 1
        fi
        watch_app ;;
esac
