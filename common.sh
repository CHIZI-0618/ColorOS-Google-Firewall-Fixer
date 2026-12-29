#!/system/bin/sh

if [ -z "$SCRIPT_DIR" ]; then
    SCRIPT_DIR="$(cd "$(dirname "$0")" 2> /dev/null && pwd)"
    [ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="${0%/*}"
fi

LOGFILE="${SCRIPT_DIR}/reject_rules.log"
BAKLOG="${SCRIPT_DIR}/reject_rules.log.bak"
MAX_LOG_BYTES=262144

STATE_DIR="/dev/.google-services-firewall-cleaner"
CLEAN_LOCK="${STATE_DIR}/clean.lock"
WORKER_LOCK="${STATE_DIR}/worker.lock"
RESCAN_FLAG="${STATE_DIR}/rescan"
WATCHER_PID_FILE="${STATE_DIR}/watcher.pid"

TARGET_CHAINS="fw_INPUT fw_OUTPUT fw_OUTPUT_oplus_dns zte_fw_gms"

ensure_state_dir() {
    mkdir -p "$STATE_DIR" 2> /dev/null
    chmod 700 "$STATE_DIR" 2> /dev/null
}

rotate_log_if_needed() {
    [ -f "$LOGFILE" ] || return 0
    local size
    size=$(wc -c < "$LOGFILE" 2> /dev/null)
    size=${size:-0}
    if [ "$size" -ge "$MAX_LOG_BYTES" ] 2> /dev/null; then
        mv -f "$LOGFILE" "$BAKLOG" 2> /dev/null
        echo "[$(date)] 日志超过限制已轮转，继续记录" > "$LOGFILE"
    fi
}

log_msg() {
    rotate_log_if_needed
    echo "[$(date)] $1" >> "$LOGFILE"
}

acquire_clean_lock() {
    ensure_state_dir
    local waited=0
    local max_wait=15

    while ! mkdir "$CLEAN_LOCK" 2> /dev/null; do
        local owner
        owner=$(cat "${CLEAN_LOCK}/pid" 2> /dev/null)
        if [ -n "$owner" ] && ! kill -0 "$owner" 2> /dev/null; then
            rm -rf "$CLEAN_LOCK" 2> /dev/null
            continue
        fi
        waited=$((waited + 1))
        if [ "$waited" -ge "$max_wait" ]; then
            return 1
        fi
        sleep 1
    done

    echo "$$" > "${CLEAN_LOCK}/pid" 2> /dev/null
    return 0
}

release_clean_lock() {
    rm -rf "$CLEAN_LOCK" 2> /dev/null
}

# 清理单条链中的 REJECT/DROP 规则，返回删除数量到全局变量 LAST_DELETED_COUNT
remove_block_rules() {
    local table="${1:-filter}"
    local chain="$2"
    local proto="${3:-ipv4}" # ipv4 或 ipv6
    local mode="${4:-verbose}" # verbose 或 auto

    LAST_DELETED_COUNT=0

    local cmd=""
    case "$proto" in
        ipv4)
            cmd="iptables"
            ;;
        ipv6)
            cmd="ip6tables"
            ;;
        *)
            log_msg "错误：不支持的协议 $proto"
            return 1
            ;;
    esac

    if ! command -v "$cmd" > /dev/null 2>&1; then
        [ "$mode" != "auto" ] && log_msg "跳过 $proto：$cmd 命令不存在"
        return 0
    fi

    ensure_state_dir
    local tmp_rules="${STATE_DIR}/rules_${proto}_${chain}.tmp"

    # 仅获取一次链内容，跳过表头两行，匹配 target 为 REJECT/DROP 的规则（倒序删除避免行号错位）
    # IPv6 fw_OUTPUT 中保留 Android 原生 !lo ::1 防回环泄漏规则
    $cmd -w 10 -t "$table" -nvL "$chain" --line-numbers 2> /dev/null \
        | awk -v proto="$proto" -v chain="$chain" '
            NR > 2 && $1 ~ /^[0-9]+$/ && ($4 == "REJECT" || $4 == "DROP") {
                if (proto == "ipv6" && chain == "fw_OUTPUT" && $0 ~ /!lo/ && $0 ~ /::1/ && $0 !~ /bpf/) {
                    next
                }
                print $0
            }
        ' \
        | sort -rn > "$tmp_rules"

    if [ ! -s "$tmp_rules" ]; then
        rm -f "$tmp_rules" 2> /dev/null
        [ "$mode" != "auto" ] && log_msg "$proto: $chain 链中未发现 REJECT/DROP 规则"
        return 0
    fi

    local deleted_count=0
    local line line_num full_rule
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        line_num=$(printf '%s\n' "$line" | awk '{print $1}')
        [ -n "$line_num" ] || continue
        full_rule=$(printf '%s\n' "$line" | awk '{sub(/^[ \t]*[0-9]+[ \t]+/, ""); print}')

        if $cmd -w 10 -t "$table" -D "$chain" "$line_num" 2> /dev/null; then
            log_msg "已删除 ($proto) $chain 第 ${line_num} 行: ${full_rule:-REJECT/DROP规则}"
            deleted_count=$((deleted_count + 1))
        else
            log_msg "删除失败 ($proto) $chain 第 ${line_num} 行: ${full_rule:-REJECT/DROP规则}"
        fi
    done < "$tmp_rules"

    rm -f "$tmp_rules" 2> /dev/null

    LAST_DELETED_COUNT=$deleted_count
    if [ "$deleted_count" -gt 0 ] || [ "$mode" != "auto" ]; then
        log_msg "$proto: $chain 链共删除 ${deleted_count} 条 REJECT/DROP 规则"
    fi
    return 0
}

clean_all_chains() {
    local mode="${1:-verbose}" # verbose / auto / manual
    local reason="${2:-清理}"

    if ! acquire_clean_lock; then
        [ "$mode" != "auto" ] && log_msg "${reason}: 获取清理锁超时，跳过本次执行"
        return 1
    fi

    if [ "$mode" != "auto" ]; then
        log_msg "开始${reason} IPv4 和 IPv6 中的 REJECT/DROP 规则..."
    fi

    local total_deleted=0
    local chain
    for chain in $TARGET_CHAINS; do
        remove_block_rules "filter" "$chain" "ipv4" "$mode"
        total_deleted=$((total_deleted + LAST_DELETED_COUNT))
        remove_block_rules "filter" "$chain" "ipv6" "$mode"
        total_deleted=$((total_deleted + LAST_DELETED_COUNT))
    done

    if [ "$mode" = "auto" ]; then
        if [ "$total_deleted" -gt 0 ]; then
            log_msg "${reason}自动清理完成，共删除 ${total_deleted} 条规则"
        fi
    else
        log_msg "${reason}完成，共删除 ${total_deleted} 条规则"
    fi

    release_clean_lock

    if [ "$mode" = "manual" ]; then
        echo "清理完成，共删除 ${total_deleted} 条拦截规则（详情见 reject_rules.log）"
    fi

    return 0
}

find_inotifyd() {
    if [ -x /system/bin/inotifyd ]; then
        echo "/system/bin/inotifyd"
        return 0
    fi
    if command -v inotifyd > /dev/null 2>&1; then
        command -v inotifyd
        return 0
    fi
    local bb
    for bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
        if [ -x "$bb" ] && "$bb" --list 2> /dev/null | grep -qx "inotifyd"; then
            echo "$bb inotifyd"
            return 0
        fi
    done
    return 1
}

stop_net_watcher() {
    if [ -f "$WATCHER_PID_FILE" ]; then
        local old_pid
        old_pid=$(cat "$WATCHER_PID_FILE" 2> /dev/null)
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2> /dev/null; then
            kill "$old_pid" 2> /dev/null
        fi
        rm -f "$WATCHER_PID_FILE" 2> /dev/null
    fi
}

start_net_watcher() {
    ensure_state_dir

    local watch_dir="/data/misc/net"
    local watch_handler="${SCRIPT_DIR}/net_watch.sh"

    if [ ! -f "$watch_handler" ]; then
        log_msg "未找到网络监听脚本: $watch_handler，跳过自动监听"
        return 1
    fi

    chmod 755 "$watch_handler" 2> /dev/null

    local inotify_cmd
    inotify_cmd=$(find_inotifyd)
    if [ -z "$inotify_cmd" ]; then
        log_msg "未找到可用的 inotifyd，无法启动切网自动监听"
        return 1
    fi

    local wait_cnt=0
    while [ ! -d "$watch_dir" ] && [ "$wait_cnt" -lt 20 ]; do
        sleep 2
        wait_cnt=$((wait_cnt + 1))
    done
    if [ ! -d "$watch_dir" ]; then
        log_msg "监听目录不存在: $watch_dir，跳过切网自动监听"
        return 1
    fi

    stop_net_watcher

    # w: 写完关闭, m/y: 移入移出(兼容 toybox 与 busybox), n: 新建文件
    (
        trap '' HUP
        exec $inotify_cmd "$watch_handler" "${watch_dir}:wmyn"
    ) < /dev/null > /dev/null 2>&1 &
    local watcher_pid=$!
    echo "$watcher_pid" > "$WATCHER_PID_FILE" 2> /dev/null
    log_msg "已启动切网自动监听 (PID: ${watcher_pid}, 后端: ${inotify_cmd}, 目录: ${watch_dir})"
    return 0
}

schedule_auto_clean() {
    local reason="${1:-网络变化}"
    ensure_state_dir

    # 清理异常退出残留的 worker 锁
    if [ -d "$WORKER_LOCK" ]; then
        local wpid
        wpid=$(cat "${WORKER_LOCK}/pid" 2> /dev/null)
        if [ -n "$wpid" ] && ! kill -0 "$wpid" 2> /dev/null; then
            rm -rf "$WORKER_LOCK" 2> /dev/null
        fi
    fi

    # 已有后台清理任务在排队或执行，标记重扫后立即返回，避免阻塞 inotifyd
    if ! mkdir "$WORKER_LOCK" 2> /dev/null; then
        : > "$RESCAN_FLAG"
        return 0
    fi

    (
        trap '' HUP
        trap 'rm -rf "$WORKER_LOCK" 2> /dev/null' EXIT INT TERM
        while :; do
            sleep 2
            rm -f "$RESCAN_FLAG"
            if [ ! -d "$SCRIPT_DIR" ] || [ -f "${SCRIPT_DIR}/disable" ] || [ -f "${SCRIPT_DIR}/remove" ]; then
                break
            fi
            clean_all_chains "auto" "${reason}"
            sleep 6
            if [ ! -d "$SCRIPT_DIR" ] || [ -f "${SCRIPT_DIR}/disable" ] || [ -f "${SCRIPT_DIR}/remove" ]; then
                break
            fi
            clean_all_chains "auto" "${reason}复查"
            [ -f "$RESCAN_FLAG" ] || break
        done
        rm -rf "$WORKER_LOCK" 2> /dev/null
    ) < /dev/null > /dev/null 2>&1 &
    echo "$!" > "${WORKER_LOCK}/pid" 2> /dev/null
    return 0
}
