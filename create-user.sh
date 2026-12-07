#!/bin/bash
# Creates the desktop user for this build and rewrites the shipped files so
# they point at that user instead of the `zbuser` placeholder.
#
# Run on the tablet as root:
#     sudo ./create-user.sh <username> [--uid N]
#
# No user account is shipped with this repository: the files in it use the
# placeholder name `zbuser` and uid 1001.  This script creates the real
# account and then calls zb-apply-user.sh to substitute the name and uid.
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (sudo ./create-user.sh <username>)" >&2
    exit 1
fi

ZB_USER="${1:-}"
ZB_UID=1001

shift || true
while [ $# -gt 0 ]; do
    case "$1" in
        --uid) ZB_UID="${2:-}"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

if [ -z "$ZB_USER" ]; then
    read -r -p "Username (lowercase, no spaces): " ZB_USER
fi

case "$ZB_USER" in
    [a-z][a-z0-9_-]*) ;;
    *) echo "Invalid username: $ZB_USER" >&2; exit 1 ;;
esac

if id "$ZB_USER" >/dev/null 2>&1; then
    echo "User $ZB_USER already exists, keeping it."
    ZB_UID="$(id -u "$ZB_USER")"
else
    echo "Creating user $ZB_USER with uid $ZB_UID ..."
    useradd -m -u "$ZB_UID" -s /bin/bash "$ZB_USER"
    for g in sudo video input render audio plugdev netdev tty; do
        getent group "$g" >/dev/null 2>&1 && usermod -aG "$g" "$ZB_USER"
    done
    echo "Set the password for $ZB_USER:"
    passwd "$ZB_USER"
fi

ZB_HOME="/home/$ZB_USER"
ZB_RUNTIME="/run/user/$ZB_UID"

mkdir -p /etc/zb10s
cat > /etc/zb10s/user.env <<EOF
# Written by create-user.sh - consumed by zb-apply-user.sh and the services.
ZB_USER=$ZB_USER
ZB_UID=$ZB_UID
ZB_HOME=$ZB_HOME
ZB_RUNTIME=$ZB_RUNTIME
EOF
chmod 644 /etc/zb10s/user.env
echo "Wrote /etc/zb10s/user.env"

HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -x "$HERE/zb-apply-user.sh" ]; then
    "$HERE/zb-apply-user.sh"
else
    echo "zb-apply-user.sh not found next to this script - run it manually." >&2
fi

echo
echo "Done. Reboot or re-login as $ZB_USER, then check the services:"
echo "  systemctl status zb-powerkey zb-screen-guard zb-doubletap"
