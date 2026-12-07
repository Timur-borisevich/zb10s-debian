#!/bin/bash
# Substitutes the real user name and uid into the installed files.
#
# The repository ships files written for the placeholder account
# `zbuser` (uid 1001).  This script rewrites them in place for the account
# created by create-user.sh (values come from /etc/zb10s/user.env).
#
# Run on the tablet as root:
#     sudo ./zb-apply-user.sh [--dry-run]
#
# It touches only these locations:
#   /usr/local/bin/zb-*.py, /usr/local/bin/zb-*.sh, /usr/local/bin/uxplay-run.sh
#   /etc/systemd/system/zb-*.service
#   /etc/greetd/config.toml
#   $ZB_HOME/.config/systemd/user/*.service
#   $ZB_HOME/.local/share/gnome-shell/extensions/zb-ws-watch@local/extension.js
# Backups are written next to each file as <name>.bak-user.
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (sudo ./zb-apply-user.sh)" >&2
    exit 1
fi

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

ENVFILE=/etc/zb10s/user.env
if [ ! -f "$ENVFILE" ]; then
    echo "Missing $ENVFILE - run create-user.sh first." >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$ENVFILE"

: "${ZB_USER:?ZB_USER is not set in $ENVFILE}"
: "${ZB_UID:?ZB_UID is not set in $ENVFILE}"
ZB_HOME="${ZB_HOME:-/home/$ZB_USER}"

files=""
add() { [ -f "$1" ] && files="$files $1"; }

for f in /usr/local/bin/zb-*.py /usr/local/bin/zb-*.sh /usr/local/bin/uxplay-run.sh; do
    add "$f"
done
for f in /etc/systemd/system/zb-*.service; do
    add "$f"
done
add /etc/greetd/config.toml
for f in "$ZB_HOME"/.config/systemd/user/*.service; do
    add "$f"
done
add "$ZB_HOME/.local/share/gnome-shell/extensions/zb-ws-watch@local/extension.js"

if [ -z "$files" ]; then
    echo "Nothing to rewrite: no matching files found." >&2
    exit 0
fi

echo "User: $ZB_USER (uid $ZB_UID, home $ZB_HOME)"
echo "Files:$(echo "$files" | wc -w)"

# name: whole word only, so nothing else is touched
SED_ARGS=(-e "s/\<zbuser\>/$ZB_USER/g")

# uid: only in the patterns that actually carry it
if [ "$ZB_UID" != "1001" ]; then
    SED_ARGS+=(
        -e "s|/run/user/1001|/run/user/$ZB_UID|g"
        -e "s|--reuid=1001|--reuid=$ZB_UID|g"
        -e "s|--regid=1001|--regid=$ZB_UID|g"
    )
fi

for f in $files; do
    if [ "$DRY" = "1" ]; then
        echo "would rewrite $f"
        continue
    fi
    cp -a "$f" "$f.bak-user"
    sed -i "${SED_ARGS[@]}" "$f"
    echo "rewrote $f"
done

if [ "$DRY" = "1" ]; then
    echo "Dry run, nothing changed."
    exit 0
fi

systemctl daemon-reload || true
echo
echo "Done. Reboot the tablet (systemctl reboot) so the session and the"
echo "user services pick up the new account."
