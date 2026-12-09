#!/usr/bin/env bash
# ==============================================================================
# Script Name : app_health_checker.sh
# Description : Checks whether an HTTP/HTTPS application is UP or DOWN using
#               curl, measures response time, prints a formatted report, and
#               logs every check with timestamps to scripts/logs/app_health.log.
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
LOG_FILE="${LOG_DIR}/app_health.log"

# Default timeout in seconds (customizable via -t or TIMEOUT env var)
TIMEOUT="${TIMEOUT:-10}"
INSECURE_TLS=false

# ------------------------------------------------------------------------------
# Print usage instructions
# ------------------------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] <URL>

Check application availability by inspecting its HTTP status code.

Arguments:
  <URL>          Target HTTP or HTTPS URL (e.g., http://localhost:4499)

Options:
  -t <seconds>   Request timeout in positive integer seconds (default: 10)
  -k             Allow self-signed/insecure TLS certificates (HTTPS only)
  -h             Show this help message and exit

Environment overrides:
  TIMEOUT        Request timeout in seconds (default: 10)
EOF
}

# ------------------------------------------------------------------------------
# Append a timestamped entry to scripts/logs/app_health.log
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
# Check that required commands (curl, date) are installed
# ------------------------------------------------------------------------------
check_dependencies() {
    local missing=()
    local cmd

    for cmd in curl date; do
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
# Validate timeout is a positive integer
# ------------------------------------------------------------------------------
validate_timeout() {
    local value="$1"

    if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ]; then
        echo "Error: Timeout must be a positive integer in seconds (got '$value')." >&2
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Validate URL syntax (must begin with http:// or https:// and have a host)
# ------------------------------------------------------------------------------
validate_url() {
    local url="$1"

    if [ -z "$url" ]; then
        echo "Error: Application URL is required." >&2
        usage >&2
        return 1
    fi

    if [[ "$url" =~ [[:space:]] ]] || ! [[ "$url" =~ ^https?://[A-Za-z0-9.\-]+(:[0-9]{1,5})?(/.*)?$ ]]; then
        echo "Error: Invalid URL '$url'. Expected format: http(s)://hostname[:port][/path]" >&2
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Map curl exit codes to concise, beginner-friendly failure reasons
# ------------------------------------------------------------------------------
describe_curl_failure() {
    local exit_code="$1"

    case "$exit_code" in
        6)  printf 'DNS Resolution Failed' ;;
        7)  printf 'Connection Refused' ;;
        28) printf 'Request Timeout (%ss)' "$TIMEOUT" ;;
        35|51|60) printf 'TLS/SSL Handshake Failed' ;;
        *)  printf 'Connection Failed' ;;
    esac
}

# ------------------------------------------------------------------------------
# Main execution
# ------------------------------------------------------------------------------
main() {
    while getopts ":t:kh" opt; do
        case "$opt" in
            t) TIMEOUT="$OPTARG" ;;
            k) INSECURE_TLS=true ;;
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
    shift $((OPTIND - 1))

    if [ "$#" -gt 1 ]; then
        echo "Error: Unexpected extra arguments. Provide a single application URL." >&2
        usage >&2
        exit 1
    fi

    local app_url="${1:-}"

    if ! check_dependencies; then
        exit 1
    fi

    if ! validate_timeout "$TIMEOUT"; then
        log_message "ERROR" "Invalid timeout configured: '$TIMEOUT'." || true
        exit 1
    fi

    if ! validate_url "$app_url"; then
        log_message "ERROR" "Invalid or missing URL argument: '${app_url:-<empty>}'." || true
        exit 1
    fi

    local curl_args=(-s -o /dev/null -w "%{http_code}|%{time_total}" --connect-timeout "$TIMEOUT" --max-time "$TIMEOUT")
    if [ "$INSECURE_TLS" = true ]; then
        curl_args+=(-k)
    fi

    local curl_output curl_exit=0
    curl_output="$(curl "${curl_args[@]}" "$app_url" 2>/dev/null)" || curl_exit=$?

    local http_code="000" response_time="0.000"
    if [ -n "$curl_output" ]; then
        IFS='|' read -r http_code response_time <<< "$curl_output"
    fi

    local status_display app_status="DOWN" reason=""
    if [ "$curl_exit" -eq 0 ] && [[ "$http_code" =~ ^[0-9]{3}$ ]] && [ "$http_code" -ge 200 ] && [ "$http_code" -le 299 ]; then
        app_status="UP"
        status_display="$http_code"
    elif [ "$curl_exit" -eq 0 ] && [[ "$http_code" =~ ^[0-9]{3}$ ]] && [ "$http_code" -ge 300 ] && [ "$http_code" -le 599 ]; then
        app_status="DOWN"
        status_display="$http_code"
        reason="Non-2xx HTTP status ($http_code)"
    else
        app_status="DOWN"
        reason="$(describe_curl_failure "$curl_exit")"
        status_display="${http_code} (${reason})"
    fi

    local current_date
    current_date="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 'Unknown-Date')"

    cat <<EOF
======= APPLICATION HEALTH CHECK =======

Application URL : ${app_url}
HTTP Status     : ${status_display}
Response Time   : ${response_time} seconds
Application     : ${app_status}
Date            : ${current_date}

========================================
EOF

    if [ "$app_status" = "UP" ]; then
        log_message "INFO" "URL=${app_url} Status=${app_status} HTTP=${http_code} ResponseTime=${response_time}s" || true
        exit 0
    else
        log_message "WARNING" "URL=${app_url} Status=${app_status} HTTP=${http_code} ResponseTime=${response_time}s Reason=\"${reason}\"" || true
        exit 1
    fi
}

main "$@"
