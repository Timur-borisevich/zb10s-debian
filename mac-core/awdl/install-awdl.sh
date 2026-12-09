#!/bin/sh
# Установка службы ZB10S AWDL (нужен пароль администратора):
#   sudo sh install-awdl.sh            установить
#   sudo sh install-awdl.sh --remove   удалить и включить awdl0
set -e
[ "$(id -u)" = 0 ] || { echo "запустите через sudo" >&2; exit 1; }
DIR="$(cd "$(dirname "$0")" && pwd)"
DST="/Library/Application Support/ZB10S"
PL=/Library/LaunchDaemons/com.zb10s.awdl.plist
launchctl bootout system "$PL" 2>/dev/null || true
if [ "${1:-}" = "--remove" ]; then
    rm -f "$PL" "$DST/zb10s-awdl.sh"
    ifconfig awdl0 up 2>/dev/null || true
    echo "служба удалена, awdl0 включён"; exit 0
fi
mkdir -p "$DST" /Users/Shared/ZB10S
chmod 1777 /Users/Shared/ZB10S
install -m 755 -o root -g wheel "$DIR/zb10s-awdl.sh" "$DST/zb10s-awdl.sh"
install -m 644 -o root -g wheel "$DIR/com.zb10s.awdl.plist" "$PL"
launchctl bootstrap system "$PL"
echo "служба установлена: AWDL выключается только пока подключён экран «ZB10S WiFi»"
echo "журнал: /Library/Logs/zb10s-awdl.log"
