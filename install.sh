#!/bin/sh
# Installs Tachyon for the current user on 64-bit Fedora KDE, or removes it with: sh install.sh --remove
# Everything goes in your home folder. Only the firewall step uses sudo, and it asks first.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
data="${XDG_DATA_HOME:-$HOME/.local/share}"
program="$data/tachyon/tachyon-app"
entry="$data/applications/tachyon.desktop"
icons="$data/icons/hicolor"

refresh() {
    command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$data/applications" >/dev/null 2>&1 || true
    # Tells the desktop to read its icons again.
    command -v dbus-send >/dev/null 2>&1 && dbus-send --session --type=signal /KIconLoader org.kde.KIconLoader.iconChanged int32:0 >/dev/null 2>&1 || true
    command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 >/dev/null 2>&1 || true
}

if [ "${1:-}" = "--remove" ]; then
    rm -f "$program" "$entry" "$icons"/*/apps/tachyon.png "$icons/scalable/apps/tachyon.svg"
    rmdir "$data/tachyon" 2>/dev/null || true
    refresh
    echo "Removed. Your paired devices are still saved in ~/.config/tachyon."
    exit 0
fi

if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    echo "This installer is for 64-bit Intel or AMD Linux." >&2
    exit 1
fi
if ldd "$here/bin/tachyon-app" | grep -q "not found"; then
    echo "Some of the Qt parts that come with KDE are missing. Install them, then run this again:" >&2
    echo "    sudo dnf install qt6-qtdeclarative qt6-qtwayland kf6-kwindowsystem" >&2
    ldd "$here/bin/tachyon-app" | grep "not found" >&2
    exit 1
fi

mkdir -p "$data/tachyon" "$(dirname "$entry")"
# Replaces the file instead of writing into it, so updating works while the app is open.
cp "$here/bin/tachyon-app" "$program.new"
chmod 755 "$program.new"
mv -f "$program.new" "$program"
for png in "$here"/apps/linux/icons/*.png; do
    n=$(basename "$png" .png)
    mkdir -p "$icons/${n}x$n/apps"
    cp "$png" "$icons/${n}x$n/apps/tachyon.png"
done
rm -f "$icons/scalable/apps/tachyon.svg" # the first version's icon
cat > "$entry" <<EOF
[Desktop Entry]
Type=Application
Name=Tachyon
Comment=Send files straight to your other devices
Exec="$program" %U
Icon=tachyon
Terminal=false
Categories=Network;FileTransfer;Qt;KDE;
StartupWMClass=tachyon
EOF
refresh
echo "Installed. Open Tachyon from your app menu."

# Sending works without this. Receiving needs the firewall to let other devices in.
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    if ! firewall-cmd --query-port=47810/tcp >/dev/null 2>&1 || ! firewall-cmd --query-port=47810/udp >/dev/null 2>&1; then
        echo
        echo "To receive files, Fedora's firewall has to allow port 47810 (TCP, and UDP for iPhones),"
        printf "and mDNS so devices can find each other. Allow both now? (y/n) "
        read -r answer || answer=n
        case "$answer" in
            y|Y|yes)
                for keep in "" "--permanent"; do
                    sudo firewall-cmd $keep --add-port=47810/tcp --add-port=47810/udp --add-service=mdns >/dev/null
                done
                echo "Done." ;;
            *) echo "Skipped. Run this again any time to do it." ;;
        esac
    fi
fi
