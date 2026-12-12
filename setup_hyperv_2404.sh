#!/bin/bash

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root."
  exit 1
fi

CURRENT_USER=${SUDO_USER:-$USER}
CURRENT_HOME=$(getent passwd "$CURRENT_USER" | cut -d: -f6)
CURRENT_HOME=${CURRENT_HOME:-/home/$CURRENT_USER}

run_as_current_user() {
    local uid runtime_dir
    local -a env_args

    uid=$(id -u "$CURRENT_USER")
    runtime_dir=/run/user/$uid
    env_args=(HOME="$CURRENT_HOME" XDG_RUNTIME_DIR="$runtime_dir")

    if [ -S "$runtime_dir/bus" ]; then
        env_args+=(DBUS_SESSION_BUS_ADDRESS="unix:path=$runtime_dir/bus")
    fi

    sudo -u "$CURRENT_USER" env "${env_args[@]}" "$@"
}

if pgrep -u "$CURRENT_USER" -x "xrdp-chansrv" > /dev/null; then
    echo "ABORT: Enhanced Session (XRDP) detected for user: $CURRENT_USER!"
    echo "Your Hyper-V Enhanced Session is already fully functional."
    exit 1
fi

echo "--- Starting Smart Configuration for Ubuntu 24.04 on Hyper-V ---"

echo "[1/9] Checking Packages..."
REQUIRED_PKGS="xrdp tigervnc-standalone-server tigervnc-xorg-extension linux-tools-virtual-hwe-24.04 linux-cloud-tools-virtual-hwe-24.04"
NEEDS_INSTALL=false

for pkg in $REQUIRED_PKGS; do
    if [ "$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null)" != "install ok installed" ]; then
        echo "  -> Missing package: $pkg"
        NEEDS_INSTALL=true
    fi
done

if [ "$NEEDS_INSTALL" = true ]; then
    echo "  -> Installing missing packages..."
    apt update && apt install -y $REQUIRED_PKGS
else
    echo "  -> All packages already installed."
fi

# Abort if the Xvnc backend is not actually available after installation.
if ! command -v Xvnc >/dev/null 2>&1; then
    cat >&2 <<'EOF'
ERROR: Xvnc was not found.
       Aborting now, before any xrdp configuration is modified.

See the apt output above for the actual cause. If the 'universe' repository 
is disabled, enable it and install the backend:

    sudo add-apt-repository universe
    sudo apt update
    sudo apt install -y tigervnc-standalone-server

Then re-run this script.
EOF
    exit 1
fi

echo "[2/9] Configuring xrdp.ini..."
INI_FILE="/etc/xrdp/xrdp.ini"

if ! grep -q "port=vsock://-1:3389" "$INI_FILE"; then
    echo "  -> Setting port to vsock..."
    sed -i -e 's/^port=3389/port=vsock:\/\/-1:3389/g' "$INI_FILE"
fi

if ! grep -q "security_layer=rdp" "$INI_FILE"; then
    echo "  -> Setting security_layer to rdp..."
    sed -i -e 's/security_layer=negotiate/security_layer=rdp/g' "$INI_FILE"
fi

if ! grep -q "crypt_level=none" "$INI_FILE"; then
    echo "  -> Setting crypt_level to none..."
    sed -i -e 's/crypt_level=high/crypt_level=none/g' "$INI_FILE"
fi

if ! grep -q "bitmap_compression=false" "$INI_FILE"; then
    echo "  -> Disabling bitmap compression..."
    sed -i -e 's/bitmap_compression=true/bitmap_compression=false/g' "$INI_FILE"
fi

if grep -q "^\[Xorg\]" "$INI_FILE"; then
    echo "  -> Commenting out [Xorg] block to enforce TigerVNC..."
    perl -i -pe '
        $in_block = 0 if $in_block && /^\[/;
        $in_block = 1 if /^\[Xorg\]/;
        s/^/;/ if $in_block && !/^\s*([;#]|\z)/;
    ' "$INI_FILE"
fi

if getent group ssl-cert >/dev/null 2>&1; then
    if id -nG xrdp | tr ' ' '\n' | grep -qx ssl-cert; then
        echo "  -> xrdp already belongs to ssl-cert."
    else
        echo "  -> Adding xrdp to ssl-cert group..."
        usermod -aG ssl-cert xrdp
    fi
fi

echo "[3/9] Configuring sesman.ini..."
SESMAN_FILE="/etc/xrdp/sesman.ini"

if ! grep -q "FuseMountName=shared-drives" "$SESMAN_FILE"; then
    echo "  -> Renaming drives to shared-drives..."
    sed -i -e 's/FuseMountName=thinclient_drives/FuseMountName=shared-drives/g' "$SESMAN_FILE"
fi

if ! grep -q "^param=-CompareFB$" "$SESMAN_FILE"; then
    echo "  -> Configuring TigerVNC backend parameters..."
    perl -0777 -i -pe 's/(\[Xvnc\][^\[]*?)(\n+)(?=\[|\z)/$1\nparam=-geometry\nparam=1920x1080\nparam=-CompareFB\nparam=1\nparam=-ZlibLevel\nparam=0\n$2/g' "$SESMAN_FILE"
fi

if ! grep -q "UserWindowManager=startubuntu" "$SESMAN_FILE"; then
    echo "  -> Pointing window manager to startubuntu.sh..."
    sed -i -e 's/startwm/startubuntu/g' "$SESMAN_FILE"
fi

echo "[4/9] Checking startup script..."
START_SCRIPT="/etc/xrdp/startubuntu.sh"
EXPECTED_SCRIPT="#!/bin/sh
export GNOME_SHELL_SESSION_MODE=ubuntu
export XDG_CURRENT_DESKTOP=ubuntu:GNOME
exec /etc/xrdp/startwm.sh"

if [ ! -f "$START_SCRIPT" ] || [ "$(cat "$START_SCRIPT")" != "$EXPECTED_SCRIPT" ]; then
    echo "  -> Creating/Updating startubuntu.sh..."
    echo "$EXPECTED_SCRIPT" > "$START_SCRIPT"
    chmod a+x "$START_SCRIPT"
else
    echo "  -> Startup script verified."
fi

# GNOME Shell 46 can stall at 1920x1080 while the overview startup animation
# waits for overview controls. Skip that animation and force one compositor
# frame if the Shell never presents anything (black screen with only a cursor).
DOCK_SCHEMA="org.gnome.shell.extensions.dash-to-dock"
DOCK_KEY="disable-overview-on-startup"
if run_as_current_user gsettings list-schemas 2>/dev/null | grep -qx "$DOCK_SCHEMA"; then
    if [ "$(run_as_current_user gsettings get "$DOCK_SCHEMA" "$DOCK_KEY" 2>/dev/null)" != "true" ]; then
        echo "  -> Disabling GNOME overview startup animation..."
        run_as_current_user gsettings set "$DOCK_SCHEMA" "$DOCK_KEY" true 2>/dev/null || true
    fi
fi

GNOME_EXT_DIR="$CURRENT_HOME/.local/share/gnome-shell/extensions/xrdp-startup-frame@local"
# Created as the user, so any missing parent (extensions/ itself on a fresh
# install) belongs to the user and not to root.
run_as_current_user mkdir -p "$GNOME_EXT_DIR"

cat > "$GNOME_EXT_DIR/metadata.json" <<'JSON'
{
  "uuid": "xrdp-startup-frame@local",
  "name": "XRDP Startup Frame",
  "description": "Forces the first compositor frame on Xvnc session start.",
  "shell-version": ["46"],
  "session-modes": ["user", "unlock-dialog"]
}
JSON

cat > "$GNOME_EXT_DIR/extension.js" <<'JS'
// An Xvnc session can leave the Shell with a mapped stage but zero presented
// frames. schedule_update_now() forces the first frame; normal scheduling
// recovers afterwards. Only acts while the frame counter is still 0.
import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const RETRY_MS = [1500, 3000, 6000, 10000, 20000, 30000];

export default class XrdpStartupFrameExtension extends Extension {
    enable() {
        this._ids = new Set();

        for (const ms of RETRY_MS) {
            const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
                this._ids.delete(id);
                this._kick();
                return GLib.SOURCE_REMOVE;
            });

            this._ids.add(id);
        }
    }

    disable() {
        for (const id of this._ids)
            GLib.source_remove(id);

        this._ids.clear();
    }

    _kick() {
        const stage = global.stage;

        if (!stage || stage.get_frame_counter() > 0)
            return;

        const [view] = stage.peek_stage_views();

        if (view) {
            log('xrdp-startup-frame: forcing first frame');
            view.schedule_update_now();
        }
    }
}
JS

chown -R "$CURRENT_USER": "$GNOME_EXT_DIR"

ENABLED=$(run_as_current_user gsettings get org.gnome.shell enabled-extensions 2>/dev/null || true)
case "$ENABLED" in
    *xrdp-startup-frame@local*) ;;
    '[]'|'@as []'|'') run_as_current_user gsettings set org.gnome.shell enabled-extensions "['xrdp-startup-frame@local']" ;;
    *) run_as_current_user gsettings set org.gnome.shell enabled-extensions "${ENABLED%]}, 'xrdp-startup-frame@local']" ;;
esac

if [ "$(run_as_current_user gsettings get org.gnome.shell disable-user-extensions 2>/dev/null)" = "true" ]; then
    echo "  -> WARNING: user extensions are disabled; the startup fix will not load." >&2
fi

echo "  -> GNOME startup frame extension installed."

echo "[5/9] Checking PAM configuration..."
PAM_FILE="/etc/pam.d/xrdp-sesman"
EXPECTED_PAM=$(cat <<'EOF'
#%PAM-1.0
auth required pam_env.so readenv=1
auth required pam_env.so readenv=1 envfile=/etc/default/locale
@include common-auth
-auth optional pam_gnome_keyring.so
-auth optional pam_kwallet5.so
@include common-account
@include common-password
session required pam_limits.so
session required pam_loginuid.so
session optional pam_lastlog.so quiet
@include common-session
-session optional pam_gnome_keyring.so auto_start
-session optional pam_kwallet5.so auto_start
EOF
)

if [ "$(cat "$PAM_FILE" 2>/dev/null)" != "$EXPECTED_PAM" ]; then
    echo "  -> Applying PAM fix for keyring..."
    printf '%s\n' "$EXPECTED_PAM" > "$PAM_FILE"
else
    echo "  -> PAM configuration verified."
fi

echo "[6/9] Checking Kernel Modules..."
if ! grep -q "blacklist vmw_vsock_vmci_transport" /etc/modprobe.d/blacklist-vmw_vsock_vmci_transport.conf 2>/dev/null; then
    echo "  -> Blacklisting VMW module..."
    echo "blacklist vmw_vsock_vmci_transport" > /etc/modprobe.d/blacklist-vmw_vsock_vmci_transport.conf
fi

if ! grep -q "hv_sock" /etc/modules-load.d/hv_sock.conf 2>/dev/null; then
    echo "  -> Loading hv_sock module..."
    echo "hv_sock" > /etc/modules-load.d/hv_sock.conf
fi

echo "[7/9] Checking KVP Daemon paths..."
mkdir -p /usr/libexec/hypervkvpd/
if [ ! -L "/usr/libexec/hypervkvpd/hv_get_dhcp_info" ]; then
    echo "  -> Creating DHCP info symlink..."
    ln -s /usr/sbin/hv_get_dhcp_info /usr/libexec/hypervkvpd/hv_get_dhcp_info
fi
if [ ! -L "/usr/libexec/hypervkvpd/hv_get_dns_info" ]; then
    echo "  -> Creating DNS info symlink..."
    ln -s /usr/sbin/hv_get_dns_info /usr/libexec/hypervkvpd/hv_get_dns_info
fi

echo "[8/9] Checking Xwrapper config..."
if ! grep -q "allowed_users=anybody" /etc/X11/Xwrapper.config; then
    echo "  -> Allowing anybody to start X..."
    sed -i -e 's/allowed_users=console/allowed_users=anybody/g' /etc/X11/Xwrapper.config
fi

echo "[9/9] Restarting services..."
systemctl daemon-reload
systemctl enable xrdp xrdp-sesman
systemctl restart xrdp xrdp-sesman

echo "--- Configuration Complete ---"
echo "If this is a fresh install or kernel modules were changed, please POWER OFF the VM completely and start it again."
