#!/usr/bin/env bash
# Installs the `hotreload-ios` command: a symlink in ~/.local/bin pointing to this folder.
#   ./install.sh            install (or update the link)
#   ./install.sh --uninstall
set -euo pipefail
TOOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
LINK="$BIN_DIR/hotreload-ios"
OLD_LINK="$BIN_DIR/hotreload"   # name used before the rename

# Remove the old `hotreload` link, but only if it points to this tool
# (old layout: .../hotreload/hotreload.sh, or this folder).
remove_old_link() {
    local target
    [[ -L "$OLD_LINK" ]] || return 0
    target="$(readlink "$OLD_LINK")"
    if [[ "$target" == */hotreload/hotreload.sh || "$target" == "$TOOL_DIR/"* ]]; then
        rm -f "$OLD_LINK"
        echo "Removed the old command name: $OLD_LINK"
    fi
}

if [[ "${1:-}" == "--uninstall" ]]; then
    rm -f "$LINK"
    remove_old_link
    echo "Removed $LINK. Downloaded InjectionIII stays in ~/Library/Caches/InjectionIII-cli (delete it if you like)."
    exit 0
fi

chmod +x "$TOOL_DIR/hotreload-ios.sh"
mkdir -p "$BIN_DIR"
ln -sfn "$TOOL_DIR/hotreload-ios.sh" "$LINK"
remove_old_link
echo "Installed: $LINK → $TOOL_DIR/hotreload-ios.sh"

case ":$PATH:" in
    *":$BIN_DIR:"*) echo "Run it inside any iOS project folder:  hotreload-ios" ;;
    *) echo "Add ~/.local/bin to your PATH, e.g.:"
       echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc" ;;
esac
"$TOOL_DIR/hotreload-ios.sh" setup
