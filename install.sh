#!/bin/sh
# Installs Lan Drop for the current user on 64-bit Fedora KDE, or removes it with: sh install.sh --remove
# Everything goes in your home folder. Only the firewall step uses sudo, and it asks first.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
data="${XDG_DATA_HOME:-$HOME/.local/share}"
program="$data/lan-drop/lan-drop-app"
entry="$data/applications/lan-drop.desktop"
icon="$data/icons/hicolor/scalable/apps/lan-drop.svg"

refresh() {
    command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$data/applications" >/dev/null 2>&1 || true
    command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 >/dev/null 2>&1 || true
}

if [ "${1:-}" = "--remove" ]; then
    rm -f "$program" "$entry" "$icon"
    rmdir "$data/lan-drop" 2>/dev/null || true
    refresh
    echo "Removed. Your paired devices are still saved in ~/.config/lan-drop."
    exit 0
fi

if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    echo "This installer is for 64-bit Intel or AMD Linux." >&2
    exit 1
fi
if ldd "$here/bin/lan-drop-app" | grep -q "not found"; then
    echo "Some of the Qt parts that come with KDE are missing. Install them, then run this again:" >&2
    echo "    sudo dnf install qt6-qtdeclarative qt6-qtwayland kf6-kwindowsystem" >&2
    ldd "$here/bin/lan-drop-app" | grep "not found" >&2
    exit 1
fi

mkdir -p "$data/lan-drop" "$(dirname "$entry")" "$(dirname "$icon")"
# Replaces the file instead of writing into it, so updating works while the app is open.
cp "$here/bin/lan-drop-app" "$program.new"
chmod 755 "$program.new"
mv -f "$program.new" "$program"
cp "$here/apps/linux/icon.svg" "$icon"
cat > "$entry" <<EOF
[Desktop Entry]
Type=Application
Name=Lan Drop
Comment=Send files straight to your other devices
Exec="$program" %U
Icon=lan-drop
Terminal=false
Categories=Network;FileTransfer;Qt;KDE;
StartupWMClass=lan-drop
EOF
refresh
echo "Installed. Open Lan Drop from your app menu."

# Sending works without this. Receiving needs the firewall to let other devices in.
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    if ! firewall-cmd --query-port=47810/tcp >/dev/null 2>&1; then
        echo
        echo "To receive files, Fedora's firewall has to allow TCP port 47810,"
        printf "and mDNS so devices can find each other. Allow both now? (y/n) "
        read -r answer || answer=n
        case "$answer" in
            y|Y|yes)
                for keep in "" "--permanent"; do
                    sudo firewall-cmd $keep --add-port=47810/tcp --add-service=mdns >/dev/null
                done
                echo "Done." ;;
            *) echo "Skipped. Run this again any time to do it." ;;
        esac
    fi
fi
