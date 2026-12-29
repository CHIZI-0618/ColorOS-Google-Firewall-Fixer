#!/system/bin/sh

SCRIPT_DIR="$(cd "$(dirname "$0")" 2> /dev/null && pwd)"
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="${0%/*}"

. "${SCRIPT_DIR}/common.sh"

# 模块被禁用或移除时，顺手结束监听进程并退出
if [ ! -d "$SCRIPT_DIR" ] || [ -f "${SCRIPT_DIR}/disable" ] || [ -f "${SCRIPT_DIR}/remove" ]; then
    stop_net_watcher
    exit 0
fi

events="$1"
subfile="$3"

# 忽略 netd_pid，其余 /data/misc/net 下的变更（主要是 rt_tables）均触发防抖清理
case "$subfile" in
    netd_pid)
        exit 0
        ;;
esac

schedule_auto_clean "网络变化(${events:-event})"
exit 0
