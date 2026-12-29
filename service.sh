#!/system/bin/sh

until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done

SCRIPT_DIR="$(cd "$(dirname "$0")" 2> /dev/null && pwd)"
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="${0%/*}"

. "${SCRIPT_DIR}/common.sh"

if [ -f "$LOGFILE" ]; then
    cp -f "$LOGFILE" "$BAKLOG"
    echo "[$(date)] 日志已备份，开始新日志记录" > "$LOGFILE"
else
    echo "[$(date)] 日志开始记录" > "$LOGFILE"
fi

# 启动切网事件监听，网络切换导致系统重新下发拦截规则时自动清理
start_net_watcher

# 开机后分阶段补查，兼顾早/晚加载规则的机型（15s / 60s / 120s）
sleep 15
clean_all_chains "boot" "开机首次清理"

sleep 45
clean_all_chains "auto" "开机60秒复查"

sleep 60
clean_all_chains "auto" "开机120秒复查"
