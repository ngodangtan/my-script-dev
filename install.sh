#!/usr/bin/env bash
# Installs the `hotreload` command: a symlink in ~/.local/bin pointing to this folder.
#   ./install.sh            install (or update the link)
#   ./install.sh --uninstall
set -euo pipefail
TOOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
LINK="$BIN_DIR/hotreload"

if [[ "${1:-}" == "--uninstall" ]]; then
    rm -f "$LINK"
    echo "Removed $LINK. Downloaded InjectionIII stays in ~/Library/Caches/InjectionIII-cli (delete it if you like)."
    exit 0
fi

chmod +x "$TOOL_DIR/hotreload.sh"
mkdir -p "$BIN_DIR"
ln -sfn "$TOOL_DIR/hotreload.sh" "$LINK"
echo "Installed: $LINK → $TOOL_DIR/hotreload.sh"

case ":$PATH:" in
    *":$BIN_DIR:"*) echo "Run it inside any iOS project folder:  hotreload" ;;
    *) echo "Add ~/.local/bin to your PATH, e.g.:"
       echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc" ;;
esac
"$TOOL_DIR/hotreload.sh" setup
