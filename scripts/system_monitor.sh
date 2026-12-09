#!/usr/bin/env bash
# ==============================================================================
# Script Name : system_monitor.sh
# Description : Monitors Linux CPU, Memory, Disk usage, and top processes,
#               prints a formatted health report, and logs results with
#               timestamps to scripts/logs/system_monitor.log.
# ==============================================================================

set -u

# Resolve paths relative to this script using pure Bash parameter expansion
_script_path="${BASH_SOURCE[0]}"
case "$_script_path" in
    */*) _script_dir="${_script_path%/*}" ;;
    *)   _script_dir="." ;;
esac
SCRIPT_DIR="$(cd "$_script_dir" && pwd)"
LOG_DIR="${SCRIPT_DIR}/logs"
LOG_FILE="${LOG_DIR}/system_monitor.log"

# Default thresholds (can be overridden via environment variables or CLI flags)
CPU_THRESHOLD="${CPU_THRESHOLD:-80}"
MEMORY_THRESHOLD="${MEMORY_THRESHOLD:-80}"
DISK_THRESHOLD="${DISK_THRESHOLD:-80}"

# ------------------------------------------------------------------------------
# Print usage instructions
# ------------------------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Monitor Linux system health (CPU, Memory, Disk, Top Processes).

Options:
  -c <percent>   CPU warning threshold percentage (1-100, default: 80)
  -m <percent>   Memory warning threshold percentage (1-100, default: 80)
  -d <percent>   Disk warning threshold percentage (1-100, default: 80)
  -h             Show this help message and exit

Environment overrides:
  CPU_THRESHOLD, MEMORY_THRESHOLD, DISK_THRESHOLD
EOF
}

# ------------------------------------------------------------------------------
# Validate that a threshold value is an integer between 1 and 100
# ------------------------------------------------------------------------------
validate_threshold() {
    local name="$1"
    local value="$2"

    if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ] || [ "$value" -gt 100 ]; then
        echo "Error: $name must be an integer between 1 and 100 (got '$value')." >&2
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Append a timestamped entry to the log file
# ------------------------------------------------------------------------------
log_message() {
    local level="$1"
    local message="$2"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 'UNKNOWN-TIME')"

    if ! mkdir -p "$LOG_DIR" 2>/dev/null; then
        echo "Error: Failed to create log directory '$LOG_DIR'." >&2
        return 1
    fi

    printf '[%s] [%s] %s\n' "$timestamp" "$level" "$message" >> "$LOG_FILE" 2>/dev/null || {
        echo "Error: Cannot write to log file '$LOG_FILE'." >&2
        return 1
    }
}

# ------------------------------------------------------------------------------
# Verify required Linux commands are available
# ------------------------------------------------------------------------------
check_dependencies() {
    local missing=()
    local cmd

    for cmd in hostname date awk free df ps sleep; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        echo "Error: Missing required command(s): ${missing[*]}" >&2
        if command -v mkdir >/dev/null 2>&1; then
            log_message "ERROR" "Missing required command(s): ${missing[*]}" || true
        fi
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Measure CPU utilization percentage using /proc/stat (two samples 1s apart)
# ------------------------------------------------------------------------------
get_cpu_usage() {
    local cpu_line1 cpu_line2

    if [ ! -r /proc/stat ]; then
        return 1
    fi

    read -r cpu_line1 < /proc/stat || return 1
    sleep 1
    read -r cpu_line2 < /proc/stat || return 1

    awk -v line1="$cpu_line1" -v line2="$cpu_line2" '
    BEGIN {
        split(line1, a, /[[:space:]]+/)
        split(line2, b, /[[:space:]]+/)
        # Fields: cpu user nice system idle iowait irq softirq steal
        idle1 = a[5] + a[6]
        idle2 = b[5] + b[6]
        total1 = 0
        total2 = 0
        for (i = 2; i <= 9; i++) {
            total1 += (a[i] + 0)
            total2 += (b[i] + 0)
        }
        diff_total = total2 - total1
        diff_idle = idle2 - idle1
        if (diff_total <= 0) {
            print "0"
        } else {
            usage = ((diff_total - diff_idle) * 100.0) / diff_total
            printf "%.0f", usage
        }
    }'
}

# ------------------------------------------------------------------------------
# Measure Memory utilization from free -m
# Output format: "<percent>|<used_mb>|<total_mb>"
# ------------------------------------------------------------------------------
get_memory_info() {
    local mem_line
    mem_line="$(LC_ALL=C free -m 2>/dev/null | awk '/^Mem:/ { print $2, $3 }')" || return 1

    if [ -z "$mem_line" ]; then
        return 1
    fi

    awk -v line="$mem_line" '
    BEGIN {
        split(line, m, /[[:space:]]+/)
        total = m[1] + 0
        used = m[2] + 0
        if (total <= 0) {
            exit 1
        }
        pct = (used * 100.0) / total
        printf "%.0f|%d|%d", pct, used, total
    }'
}

# ------------------------------------------------------------------------------
# Measure root filesystem disk utilization from df -P /
# Output format: "<percent>|<used>|<total>"
# ------------------------------------------------------------------------------
get_disk_info() {
    local disk_line
    disk_line="$(LC_ALL=C df -Ph / 2>/dev/null | awk 'NR==2 { gsub(/%/, "", $5); print $5 "|" $3 "|" $2 }')" || return 1

    if [ -z "$disk_line" ]; then
        return 1
    fi

    printf '%s' "$disk_line"
}

# ------------------------------------------------------------------------------
# Evaluate status against threshold
# ------------------------------------------------------------------------------
evaluate_status() {
    local usage="$1"
    local threshold="$2"

    if ! [[ "$usage" =~ ^[0-9]+$ ]]; then
        printf 'UNKNOWN'
        return 2
    fi

    if [ "$usage" -gt "$threshold" ]; then
        printf 'WARNING'
        return 1
    fi

    printf 'NORMAL'
    return 0
}

# ------------------------------------------------------------------------------
# Main execution
# ------------------------------------------------------------------------------
main() {
    while getopts ":c:m:d:h" opt; do
        case "$opt" in
            c) CPU_THRESHOLD="$OPTARG" ;;
            m) MEMORY_THRESHOLD="$OPTARG" ;;
            d) DISK_THRESHOLD="$OPTARG" ;;
            h)
                usage
                exit 0
                ;;
            :)
                echo "Error: Option -$OPTARG requires an argument." >&2
                usage >&2
                exit 1
                ;;
            \?)
                echo "Error: Invalid option -$OPTARG." >&2
                usage >&2
                exit 1
                ;;
        esac
    done

    validate_threshold "CPU threshold" "$CPU_THRESHOLD" || exit 1
    validate_threshold "Memory threshold" "$MEMORY_THRESHOLD" || exit 1
    validate_threshold "Disk threshold" "$DISK_THRESHOLD" || exit 1

    if ! check_dependencies; then
        exit 1
    fi

    local host_name current_date overall_status="HEALTHY"
    host_name="$(hostname 2>/dev/null || echo 'Unknown-Host')"
    current_date="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 'Unknown-Date')"

    # Collect CPU metrics
    local cpu_usage="N/A" cpu_status="UNKNOWN"
    if cpu_usage="$(get_cpu_usage)" && [[ "$cpu_usage" =~ ^[0-9]+$ ]]; then
        cpu_status="$(evaluate_status "$cpu_usage" "$CPU_THRESHOLD")" || overall_status="WARNING"
    else
        cpu_usage="N/A"
        cpu_status="ERROR"
        overall_status="WARNING"
        log_message "ERROR" "Failed to retrieve CPU usage." || true
    fi

    # Collect Memory metrics
    local mem_raw mem_usage="N/A" mem_used="N/A" mem_total="N/A" mem_status="UNKNOWN"
    if mem_raw="$(get_memory_info)" && [ -n "$mem_raw" ]; then
        IFS='|' read -r mem_usage mem_used mem_total <<< "$mem_raw"
        mem_status="$(evaluate_status "$mem_usage" "$MEMORY_THRESHOLD")" || overall_status="WARNING"
    else
        mem_status="ERROR"
        overall_status="WARNING"
        log_message "ERROR" "Failed to retrieve Memory usage." || true
    fi

    # Collect Disk metrics
    local disk_raw disk_usage="N/A" disk_used="N/A" disk_total="N/A" disk_status="UNKNOWN"
    if disk_raw="$(get_disk_info)" && [ -n "$disk_raw" ]; then
        IFS='|' read -r disk_usage disk_used disk_total <<< "$disk_raw"
        disk_status="$(evaluate_status "$disk_usage" "$DISK_THRESHOLD")" || overall_status="WARNING"
    else
        disk_status="ERROR"
        overall_status="WARNING"
        log_message "ERROR" "Failed to retrieve Disk usage." || true
    fi

    # Collect Top 5 CPU and Memory processes
    local top_cpu top_mem
    if ! top_cpu="$(LC_ALL=C ps -eo pid,comm,%cpu,%mem --sort=-%cpu 2>/dev/null | head -n 6)" || [ -z "$top_cpu" ]; then
        top_cpu="Unable to retrieve CPU process list."
        log_message "ERROR" "Failed to retrieve top CPU processes." || true
    fi

    if ! top_mem="$(LC_ALL=C ps -eo pid,comm,%mem,%cpu --sort=-%mem 2>/dev/null | head -n 6)" || [ -z "$top_mem" ]; then
        top_mem="Unable to retrieve memory process list."
        log_message "ERROR" "Failed to retrieve top memory processes." || true
    fi

    # Format display strings
    local cpu_display mem_display disk_display
    if [[ "$cpu_usage" =~ ^[0-9]+$ ]]; then
        cpu_display="${cpu_usage}%"
    else
        cpu_display="$cpu_usage"
    fi

    if [[ "$mem_usage" =~ ^[0-9]+$ ]]; then
        mem_display="${mem_usage}% (${mem_used}MB / ${mem_total}MB)"
    else
        mem_display="$mem_usage"
    fi

    if [[ "$disk_usage" =~ ^[0-9]+$ ]]; then
        disk_display="${disk_usage}% (${disk_used} / ${disk_total})"
    else
        disk_display="$disk_usage"
    fi

    local report
    report=$(cat <<EOF
========== SYSTEM HEALTH REPORT ==========

Hostname       : ${host_name}
Date           : ${current_date}

CPU Usage      : ${cpu_display}
CPU Status     : ${cpu_status} (Threshold: ${CPU_THRESHOLD}%)

Memory Usage   : ${mem_display}
Memory Status  : ${mem_status} (Threshold: ${MEMORY_THRESHOLD}%)

Disk Usage     : ${disk_display}
Disk Status    : ${disk_status} (Threshold: ${DISK_THRESHOLD}%)

Top CPU Processes:
${top_cpu}

Top Memory Processes:
${top_mem}

Overall Status : ${overall_status}

===========================================
EOF
)

    printf '%s\n' "$report"

    # Log summary and any warnings with timestamps
    log_message "INFO" "Host=${host_name} CPU=${cpu_display}(${cpu_status}) Memory=${mem_display}(${mem_status}) Disk=${disk_display}(${disk_status}) Overall=${overall_status}" || true

    if [ "$cpu_status" = "WARNING" ]; then
        log_message "WARNING" "CPU usage (${cpu_usage}%) exceeded threshold (${CPU_THRESHOLD}%)." || true
    fi
    if [ "$mem_status" = "WARNING" ]; then
        log_message "WARNING" "Memory usage (${mem_usage}%) exceeded threshold (${MEMORY_THRESHOLD}%)." || true
    fi
    if [ "$disk_status" = "WARNING" ]; then
        log_message "WARNING" "Disk usage (${disk_usage}%) exceeded threshold (${DISK_THRESHOLD}%)." || true
    fi
}

main "$@"
