#!/usr/bin/env bash
# hotreload-ios: hot reload any iOS app in the Simulator with InjectionNext,
# without adding anything to the project.
#
#   cd MyApp && hotreload-ios            build, launch with hot reload, stream logs
#   hotreload-ios launch                 relaunch the last build (no rebuild)
#   hotreload-ios setup                  only download InjectionNext + build the helper
#   hotreload-ios uninstall [--all]      remove the command and downloads (--all: this folder too)
#   hotreload-ios --version              this tool's version and the InjectionNext release it uses
#   hotreload-ios --help                 all options
#
# While it runs:  r = restart (rebuild changed files + relaunch)   q = quit
# Each save prints one line: "🔥 Injected X.swift in 0.6s" or "❌ X.swift: compile error".
# Your first save after a launch works too (see log-filter.pl).
# If the app stops on its own (e.g. a crash), it is rebuilt and relaunched.
# Saving a new or renamed .swift file rebuilds and relaunches it too.
#
# How it works:
#   1. Finds the .xcworkspace / .xcodeproj in the current folder (or a parent),
#      the app scheme, and the app target's bundle id from its build settings.
#   2. Builds with xcodebuild, passing the settings injection needs on the
#      command line (the project file is never edited):
#        EMIT_FRONTEND_COMMAND_LINES=YES  (InjectionNext reads compile commands from the build log)
#        OTHER_LDFLAGS += -Xlinker -interposable  (lets struct/final methods be replaced)
#   3. Launches the app with DYLD_INSERT_LIBRARIES set to InjectionNext's
#      iOSInjection bundle and the AutoReload helper. You don't need the
#      InjectionNext package or `Bundle(path:).load()` in your code, and you don't
#      need to open InjectionNext.app: when the bundle finds no app to connect to,
#      it runs "standalone" (InjectionLite), watching files and recompiling
#      inside the simulator.
#   4. Edit a .swift file in any editor and save: the change is injected and the
#      visible screen is rebuilt.
#
# Settings, highest priority first: command-line flags, environment variables,
# a `.hotreload-ios` file in the project folder (KEY=VALUE lines), auto-detection.
set -euo pipefail

# This tool's version (semantic versioning, see DECISIONS.md D19). Bump it with every change you release.
TOOL_VERSION="1.1.2"

log() { printf '\033[1;35m▸ %s\033[0m\n' "$*"; }
err() { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; }
die() { err "$*"; exit 1; }

usage() {
    printf 'hotreload-ios %s: ' "$TOOL_VERSION"
    cat <<'EOF'
hot reload an iOS app in the Simulator with InjectionNext (no project changes)

Usage:  hotreload-ios [run|launch|setup|uninstall|version] [options]

Commands:
  run       (default) build, install and launch with hot reload
  launch    reinstall and relaunch the last build, without building
  setup     only download InjectionNext and build the helper
  uninstall remove the hotreload-ios command and the InjectionNext download
            (asks first; stops hotreload-ios running in other terminals;
             --all also deletes the tool folder, -y skips the question)
  version   print this tool's version and the InjectionNext release it uses

Options:
  -p, --project PATH        project folder, .xcodeproj or .xcworkspace (default: current folder or a parent)
  -s, --scheme NAME         scheme to build (default: the only scheme, or ask)
      --sim UDID            simulator to run on (default: the open one, or ask)
  -c, --configuration NAME  build configuration (default: the one the scheme's Run action uses)
  -v, --verbose             also show InjectionNext's raw log lines
      --all                 with uninstall: also delete the tool folder
  -y, --yes                 with uninstall: don't ask for confirmation
  -V, --version             same as the version command
  -h, --help                show this help

While it runs:  r = restart app (rebuild changed files)   q = quit
Saving a new or renamed .swift file rebuilds and relaunches the app by itself (AUTO_RESTART=0 turns that off).

Environment variables: SCHEME, SIM_ID, CONFIGURATION, VERBOSE, AUTO_RESTART, CRASH_WINDOW, INJECTION_APP, INJECTION_VERSION,
  HOTRELOAD_NETWORK_GUARD=0 (let InjectionNext use the network), HOTRELOAD_SKIP_VERIFY=1 (skip the file check).
Project defaults: a `.hotreload-ios` file in the project folder with lines like
  SCHEME=MyApp
  CONTAINER=MyApp.xcworkspace
  SIM_ID=C9B3DC7C-296D-4F2A-B4EC-C52B9A2B150B
  CONFIGURATION=Debug-Staging
  VERBOSE=1
  AUTO_RESTART=0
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
ARG_ALL=0 ARG_YES=0 ARG_VERBOSE=""
while (( $# )); do
    case "$1" in
        run|launch|setup|uninstall|version) COMMAND="$1" ;;
        -V|--version)       COMMAND="version" ;;
        -p|--project)       ARG_PROJECT="${2:?--project needs a path}"; shift ;;
        -s|--scheme)        ARG_SCHEME="${2:?--scheme needs a name}"; shift ;;
        --sim)              ARG_SIM="${2:?--sim needs a simulator UDID}"; shift ;;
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
    if [[ -d /Applications/InjectionNext.app ]]; then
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
    log "Downloading InjectionNext $INJECTION_VERSION → $(dirname "$INJECTION_APP")"
    local dest; dest="$(dirname "$INJECTION_APP")"
    mkdir -p "$dest"
    local zip="$dest/InjectionNext.zip" expected actual
    curl -fL --proto '=https' --tlsv1.2 --progress-bar -o "$zip" \
        "https://github.com/johnno1962/InjectionNext/releases/download/$INJECTION_VERSION/InjectionNext.zip"
    # Check the download before unpacking it.
    expected="$(known_zip_sha256 "$INJECTION_VERSION")"
    if [[ -n "$expected" ]]; then
        actual="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
        if [[ "$actual" != "$expected" ]]; then
            rm -f "$zip"
            die "The InjectionNext download doesn't match the published release (SHA-256 $actual, expected $expected). Nothing was installed."
        fi
    fi
    ditto -x -k "$zip" "$dest"
    rm -f "$zip"
    [[ -f "$INJECTION_LIB" ]] || die "iOSInjection bundle not found in $INJECTION_APP"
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
    local srcs=("$TOOL_DIR/AutoReload.m" "$TOOL_DIR/NetworkGuard.c") src fresh=1
    for src in "${srcs[@]}"; do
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
    local file="$PROJECT_DIR/.hotreload-ios" key value
    if [[ ! -f "$file" && -f "$PROJECT_DIR/.hotreload" ]]; then
        file="$PROJECT_DIR/.hotreload"   # name used before the rename
        err "Reading $file. Rename it to .hotreload-ios; the old name will stop working in a later version."
    fi
    [[ -f "$file" ]] || return 0
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        key="$(tr -d '[:space:]' <<<"$key")"
        value="${value#"${value%%[![:space:]]*}"}"; value="${value%"${value##*[![:space:]]}"}"
        value="${value%\"}"; value="${value#\"}"
        case "$key" in
            SCHEME)        FILE_SCHEME="$value" ;;
            CONTAINER)     FILE_CONTAINER="$value" ;;
            SIM_ID)        FILE_SIM_ID="$value" ;;
            CONFIGURATION) FILE_CONFIGURATION="$value" ;;
            VERBOSE)       FILE_VERBOSE="$value" ;;
            AUTO_RESTART)  FILE_AUTO_RESTART="$value" ;;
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

# Reads the app target's build settings: built app path, bundle id, build logs
# folder, the target's Swift file list and the build configuration.
#
# The configuration (D22): with none given (--configuration, CONFIGURATION,
# .hotreload-ios), xcodebuild is asked without -configuration and answers with the
# one the scheme's Run action uses, as Xcode's Run button does. That name is then
# passed to every build. A name the app's project doesn't have is refused here:
# xcodebuild would silently build the app with the project's default
# configuration (often a Release one) and the Swift packages with the given name.
APP_PATH="" BUNDLE_ID="" LOGS_DIR="" SWIFT_FILE_LIST_GLOB="" TARGET_NAME=""
load_build_settings() {
    local key value actual_config="" project_file="" config_args=() available
    if [[ -n "$CONFIG_NAME" ]]; then config_args=(-configuration "$CONFIG_NAME"); fi
    while IFS='=' read -r key value; do
        case "$key" in
            APP_PATH)  APP_PATH="$value" ;;
            BUNDLE_ID) BUNDLE_ID="$value" ;;
            LOGS_DIR)  LOGS_DIR="$value" ;;
            FILE_LIST) SWIFT_FILE_LIST_GLOB="$value" ;;
            TARGET)    TARGET_NAME="$value" ;;
            CONFIG)    actual_config="$value" ;;
            PROJECT)   project_file="$value" ;;
            ERROR)     die "$value" ;;
        esac
    done < <(xcodebuild "${CONTAINER_ARGS[@]}" -scheme "$SCHEME_NAME" ${config_args[@]+"${config_args[@]}"} \
                 -destination "id=$SIM_ID" -showBuildSettings -json 2>/dev/null | /usr/bin/python3 -c '
import json, sys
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
print("FILE_LIST=%s/*/%s.SwiftFileList" % (b["OBJECT_FILE_DIR_normal"], b.get("PRODUCT_MODULE_NAME") or apps[0]["target"]))
print("TARGET=%s" % apps[0]["target"])
print("CONFIG=%s" % b.get("CONFIGURATION", ""))
print("PROJECT=%s" % b.get("PROJECT_FILE_PATH", ""))
' "$SCHEME_NAME")
    [[ -n "$APP_PATH" && -n "$BUNDLE_ID" ]] || die "Could not read build settings for scheme $SCHEME_NAME."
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

# Picks the simulator to run on:
#   1. --sim / SIM_ID / .hotreload-ios
#   2. the simulator that is open (booted); if several are, ask which one
#      (or use the most recently used one when there's no terminal to ask in)
#   3. otherwise boot the iPhone simulator you used most recently
ensure_simulator() {
    local booted=() labels=() line
    SIM_ID="${ARG_SIM:-${SIM_ID:-$FILE_SIM_ID}}"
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

    if ! xcrun simctl list devices booted | grep -q "$SIM_ID"; then
        log "Booting $(xcrun simctl list devices | grep "$SIM_ID" | sed -E 's/^ +//; s/ \(Shutdown\)//')"
        xcrun simctl boot "$SIM_ID" 2>/dev/null || true
        open_simulator_window
    fi
    xcrun simctl bootstatus "$SIM_ID" -b >/dev/null
    log "Simulator: $(xcrun simctl list devices | grep "$SIM_ID" | sed -E 's/^ +//')"
}

# MARK: - Build

xcodebuild_run() {
    local args=("${CONTAINER_ARGS[@]}" -scheme "$SCHEME_NAME" -configuration "$CONFIG_NAME"
                -destination "id=$SIM_ID"
                EMIT_FRONTEND_COMMAND_LINES=YES
                'OTHER_LDFLAGS=$(inherited) -Xlinker -interposable')
    if command -v xcbeautify >/dev/null; then
        xcodebuild "${args[@]}" build | xcbeautify --quieter
    else
        xcodebuild "${args[@]}" build -quiet
    fi
}

# Prints the app target's .swift files (inside the project folder) whose compile
# command is in none of the build logs. InjectionNext can only recompile a file
# it finds there, and a build only logs the files it actually compiled.
files_missing_compile_commands() {
    local file_list logged
    file_list="$(compgen -G "$SWIFT_FILE_LIST_GLOB" | head -1 || true)"
    [[ -n "$file_list" ]] || return 0
    logged="$(for f in "$LOGS_DIR"/*.xcactivitylog; do
                  [[ -f "$f" ]] && gunzip -c "$f" 2>/dev/null
              done | tr '\r' '\n' \
                   | grep -aoE -- '-primary-file ([^ \\]|\\.)+' \
                   | sed -E 's/^-primary-file //; s/\\(.)/\1/g' | sort -u || true)"
    sed -E 's/\\(.)/\1/g' "$file_list" | grep -F "$PROJECT_DIR/" \
        | grep -Fxv -f <(printf '%s\n' "$logged") || true
}

# Builds the app. Returns non-zero (instead of exiting) when the build fails, so
# a restart can wait for you to fix the code.
build_app() {
    log "Building $SCHEME_NAME ($CONFIG_NAME) with injection flags"
    xcodebuild_run || return 1
    local missing count
    missing="$(files_missing_compile_commands)"
    if [[ -n "$missing" ]]; then
        count="$(wc -l <<<"$missing" | tr -d ' ')"
        log "Recompiling $count file(s) so InjectionNext can find their compile commands"
        while IFS= read -r f; do touch "$f"; done <<<"$missing"
        xcodebuild_run || return 1
        missing="$(files_missing_compile_commands)"
        [[ -z "$missing" ]] || err "Still no compile command for: $(tr '\n' ' ' <<<"$missing")"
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
NOT_IN_TARGET=""    # files a rebuild didn't add to the app target, one per line; cleared by r

start_app() {
    rm -rf "$PRIME_DIR"; mkdir -p "$PRIME_DIR"
    local new_files=""
    [[ -n "$AUTO_RESTART_ON" ]] && new_files="$NEW_FILES"
    # SIMCTL_CHILD_* variables are passed to the app process inside the simulator.
    # stdin is /dev/null so the key reader below keeps the terminal.
    # The app's output goes through log-filter.pl: your print/NSLog lines pass
    # unchanged, InjectionNext's lines become one status line per save.
    # $! is still simctl's pid (the filter runs in a process substitution).
    # The bundle links XCTest (InjectionNext can re-run tests after an injection);
    # its copy_bundle.sh copies XCTest into the app, here dyld finds it in Xcode.
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$INJECTION_LIB:$HELPER_LIB" \
    SIMCTL_CHILD_DYLD_FALLBACK_FRAMEWORK_PATH="$SIM_PLATFORM_DEV/Library/Frameworks:/Library/Frameworks:/System/Library/Frameworks" \
    SIMCTL_CHILD_DYLD_FALLBACK_LIBRARY_PATH="$SIM_PLATFORM_DEV/usr/lib:/usr/local/lib:/usr/lib" \
    SIMCTL_CHILD_INJECTION_DIRECTORIES="$PROJECT_DIR,$DERIVED_DATA,$PRIME_DIR" \
    SIMCTL_CHILD_HOTRELOAD_GUARD_DIR="$(dirname "$INJECTION_LIB")" \
    SIMCTL_CHILD_HOTRELOAD_NETWORK_GUARD="${HOTRELOAD_NETWORK_GUARD:-1}" \
    SIMCTL_CHILD_HOTRELOAD_GUARD_VERBOSE="$VERBOSE_ON" \
        xcrun simctl launch --console-pty --terminate-running-process "$SIM_ID" "$BUNDLE_ID" </dev/null \
        > >(HR_VERBOSE="$VERBOSE_ON" HR_PRIME_DIR="$PRIME_DIR" HR_BUNDLE_ID="$BUNDLE_ID" HR_NEW_FILES="$new_files" \
              HR_PROJECT_DIR="$PROJECT_DIR" \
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
    if build_app && install_app; then
        start_app
    else
        err "Build failed. Fix the code, save, then press r."
        return 1
    fi
}

# Is this file compiled into the app target? Answers from the last build's file
# list (only a build updates it); yes when there's no list to check.
in_app_target() {
    local list
    list="$(compgen -G "$SWIFT_FILE_LIST_GLOB" | head -1 || true)"
    [[ -n "$list" ]] || return 0
    sed -E 's/\\(.)/\1/g' "$list" | grep -Fxq -- "$1"
}

# A saved .swift file that isn't in the last build (a new or renamed file) can't
# be injected: InjectionNext has no compile command for it. log-filter.pl lists
# such files in NEW_FILES; rebuild and relaunch once for them. A file the rebuild
# doesn't add to the app target (a test file, a file not ticked for the target)
# only gets a message from then on, until you press r.
restart_for_new_files() {
    [[ -s "$NEW_FILES" ]] || return 0
    sleep 1   # Xcode may still be writing the project file; renames save several files
    local files f restart="" name
    files="$(sort -u "$NEW_FILES")"
    rm -f "$NEW_FILES"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        name="$(basename "$f")"
        if [[ "$f" != "$PROJECT_DIR/"* ]]; then
            err "$name isn't in the last build (it's outside the project folder). Press r to rebuild, then save again."
        elif grep -Fxq -- "$f" <<<"$NOT_IN_TARGET"; then
            err "$name isn't part of target $TARGET_NAME, so it can't be hot reloaded. If you just added it to the target, press r."
        else
            restart+="$f"$'\n'
        fi
    done <<<"$files"
    [[ -n "$restart" ]] || return 0
    log "New or renamed file: $(sed '/^$/d; s#.*/##' <<<"$restart" | paste -sd, - | sed 's/,/, /g'). Rebuilding and restarting…"
    restart_app || return 0
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if ! in_app_target "$f"; then
            NOT_IN_TARGET+="$f"$'\n'
            err "$(basename "$f") isn't part of target $TARGET_NAME, so it can't be hot reloaded. If it should be, add it to the target in Xcode, then press r."
        fi
    done <<<"$restart"
}

# Watches the keyboard and the app until you quit:
#   r → restart (rebuild changed files + relaunch)      q → quit
#   app stopped on its own (e.g. crashed) → restart automatically, unless it
#   stopped within CRASH_WINDOW seconds of launching (likely a crash on start-up).
watch_app() {
    local key interactive=0
    [[ -t 0 ]] && interactive=1
    while true; do
        if (( interactive )); then
            key=""
            IFS= read -rsn1 -t 1 key || true
            case "$key" in
                r|R) log "Restarting…"; NOT_IN_TARGET=""; restart_app || true ;;
                q|Q) quit ;;
            esac
        else
            sleep 1
        fi

        if [[ -n "$APP_PID" ]]; then restart_for_new_files || true; fi

        if [[ -n "$APP_PID" ]] && ! kill -0 "$APP_PID" 2>/dev/null; then
            wait "$APP_PID" 2>/dev/null || true
            APP_PID=""
            if (( $(date +%s) - LAUNCHED_AT < CRASH_WINDOW )); then
                err "The app stopped within ${CRASH_WINDOW}s of launching, so it isn't restarted automatically (to avoid a crash loop)."
                err "Fix the code, save, then press r."
                (( interactive )) || exit 1
            else
                err "The app stopped unexpectedly. Restarting…"
                restart_app || true
            fi
        fi
    done
}

quit() {
    trap - INT TERM
    echo
    log "Stopping"
    stop_app
    rm -rf "$PRIME_DIR" "$NEW_FILES"
    exit 0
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
        items+=("download  $CACHE_DIR ($(du -sh "$CACHE_DIR" 2>/dev/null | cut -f1 | tr -d ' '), InjectionNext + helper)")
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
}

trap quit INT TERM

case "$COMMAND" in
    version)
        commit="$(git -C "$TOOL_DIR" describe --always --dirty 2>/dev/null || true)"
        printf 'hotreload-ios %s (InjectionNext %s%s)\n' "$TOOL_VERSION" "$INJECTION_VERSION" "${commit:+, commit $commit}"
        exit 0 ;;
    uninstall)
        uninstall; exit 0 ;;
    setup)
        ensure_injection; verify_injection; ensure_helper; log "Ready: hotreload-ios $TOOL_VERSION · $INJECTION_APP" ;;
    launch)
        ensure_injection; verify_injection; ensure_helper; check_mac
        prepare_project; ensure_simulator; load_build_settings
        install_app || exit 1
        start_app; watch_app ;;
    run)
        ensure_injection; verify_injection; ensure_helper; check_mac
        prepare_project; ensure_simulator; load_build_settings
        stop_app   # a running copy's file watcher would react to the build
        if build_app && install_app; then
            start_app
        else
            is_interactive || die "Build failed."
            err "Build failed. Fix the code, save, then press r."
        fi
        watch_app ;;
esac
