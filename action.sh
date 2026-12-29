#!/system/bin/sh

SCRIPT_DIR="$(cd "$(dirname "$0")" 2> /dev/null && pwd)"
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="${0%/*}"

. "${SCRIPT_DIR}/common.sh"

clean_all_chains "manual" "手动清理"

# 若切网监听未运行且模块未禁用，顺手补拉一次
if [ ! -f "${SCRIPT_DIR}/disable" ] && [ ! -f "${SCRIPT_DIR}/remove" ]; then
    watcher_pid=$(cat "$WATCHER_PID_FILE" 2> /dev/null)
    if [ -z "$watcher_pid" ] || ! kill -0 "$watcher_pid" 2> /dev/null; then
        start_net_watcher
    fi
fi
