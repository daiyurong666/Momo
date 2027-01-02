#!/usr/bin/env bash
# LTX 增量监控守护：每 300 秒检查 sitemap 新增番号并同步写回 Resources/LTXCatalog.json
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MOM="$(cd "$HERE/../.." && pwd)"
PID_FILE="$HERE/monitor.pid"
LOG_DIR="$HERE/logs"
LOG_FILE="$LOG_DIR/monitor.log"
mkdir -p "$LOG_DIR"

is_running() {
  if [ -f "$PID_FILE" ]; then
    local pid
    pid="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
  fi
  return 1
}

case "${1:-status}" in
  start)
    if is_running; then
      echo "LTX 监控已在运行 pid=$(cat "$PID_FILE")"
      exit 0
    fi
    nohup python3 "$HERE/ltx_sync.py" \
      --watch --interval "${LTX_MONITOR_INTERVAL:-300}" \
      --no-rotate --min-interval "${LTX_MONITOR_MIN_INTERVAL:-0.4}" \
      --catalog "$MOM/Resources/LTXCatalog.json" \
      --report "$HERE/last_monitor_report.json" \
      >> "$LOG_FILE" 2>&1 &
    echo $! > "$PID_FILE"
    echo "LTX 监控已启动 pid=$(cat "$PID_FILE") log=$LOG_FILE"
    ;;
  stop)
    if is_running; then
      pid="$(cat "$PID_FILE")"
      kill -TERM "$pid" 2>/dev/null || true
      for _ in $(seq 1 10); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5
      done
      if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null || true; fi
      rm -f "$PID_FILE"
      echo "LTX 监控已停止 pid=$pid"
    else
      rm -f "$PID_FILE"
      echo "LTX 监控未运行"
    fi
    ;;
  status)
    if is_running; then
      echo "running pid=$(cat "$PID_FILE")"
      tail -5 "$LOG_FILE" 2>/dev/null || true
    else
      echo "stopped"
      exit 1
    fi
    ;;
  *)
    echo "用法: $0 start|stop|status"
    exit 2
    ;;
esac