mkdir -p ~/bin
cat > ~/bin/vr-wivrn-wlx.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

WIVRN_APP="io.github.wivrn.wivrn"

# ====== WlxOverlay-S の場所（自動検出） ======
pick_wlx_dir() {
  local c
  for c in "$HOME/apps/wlx-overlay-s" "/home/az/apps/wlx-overlay-s" ; do
    if [[ -d "$c" ]]; then
      echo "$c"
      return 0
    fi
  done
  echo "$HOME/apps/wlx-overlay-s"
}

WLX_DIR="${WLX_DIR:-$(pick_wlx_dir)}"
WLX_APPIMAGE="${WLX_APPIMAGE:-$WLX_DIR/WlxOverlay-S-v25.4.2-x86_64.AppImage}"
WLX_APPRUN="${WLX_APPRUN:-$WLX_DIR/squashfs-root/AppRun}"

# AUTO_RESTART_MINUTES は
#   1) 環境変数で指定
#   2) start の第2引数で指定（例: start 45）
AUTO_RESTART_MINUTES="${AUTO_RESTART_MINUTES:-0}"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/wivrn-wlx"
mkdir -p "$STATE_DIR"
WIVRN_PIDFILE="$STATE_DIR/wivrn.pid"
WLX_PIDFILE="$STATE_DIR/wlx.pid"
WATCHDOG_PIDFILE="$STATE_DIR/wlx-watchdog.pid"

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }

pid_is_running() {
  local f="$1"
  [[ -f "$f" ]] || return 1
  local p; p="$(cat "$f" 2>/dev/null || true)"
  [[ -n "${p:-}" ]] || return 1
  kill -0 "$p" 2>/dev/null
}

ensure_tmp_log() {
  mkdir -p /tmp 2>/dev/null || true
  chmod 1777 /tmp 2>/dev/null || true
  touch /tmp/wlx.log 2>/dev/null || true
}

ensure_wlx_extracted() {
  if [[ -x "$WLX_APPRUN" ]]; then
    return 0
  fi
  [[ -f "$WLX_APPIMAGE" ]] || { log "ERROR: AppImage not found: $WLX_APPIMAGE"; exit 1; }

  log "Extracting AppImage (FUSE回避): $WLX_APPIMAGE"
  ( cd "$WLX_DIR" && "$WLX_APPIMAGE" --appimage-extract >/dev/null )
  chmod +x "$WLX_APPRUN"
}

ensure_flatpak_override() {
  log "Ensuring flatpak override: allow read-only access to $WLX_DIR"
  flatpak override --user "$WIVRN_APP" --filesystem="$WLX_DIR:ro" >/dev/null 2>&1 || true
}

get_wivrn_runtime_json_inside_flatpak() {
  flatpak run --command=sh "$WIVRN_APP" -lc \
    'ls -1 /app/share/openxr/1/*.json 2>/dev/null | grep -i wivrn | head -n1'
}

stop_wlx() {
  if pid_is_running "$WLX_PIDFILE"; then
    local p; p="$(cat "$WLX_PIDFILE")"
    log "Stopping WlxOverlay-S (pid $p)"
    kill "$p" 2>/dev/null || true
  fi
  rm -f "$WLX_PIDFILE"
  pkill -f "WlxOverlay-S" 2>/dev/null || true
  pkill -f "$WLX_APPRUN" 2>/dev/null || true
}

stop_wivrn() {
  if pid_is_running "$WIVRN_PIDFILE"; then
    local p; p="$(cat "$WIVRN_PIDFILE")"
    log "Stopping WiVRn (pid $p)"
    kill "$p" 2>/dev/null || true
  fi
  rm -f "$WIVRN_PIDFILE"
  flatpak kill "$WIVRN_APP" 2>/dev/null || true
}

stop_watchdog() {
  if pid_is_running "$WATCHDOG_PIDFILE"; then
    local p; p="$(cat "$WATCHDOG_PIDFILE")"
    log "Stopping watchdog (pid $p)"
    kill "$p" 2>/dev/null || true
  fi
  rm -f "$WATCHDOG_PIDFILE"
}

start_wivrn_bg() {
  if pid_is_running "$WIVRN_PIDFILE"; then
    log "WiVRn already running."
    return 0
  fi
  log "Starting WiVRn (Flatpak) ..."
  nohup flatpak run "$WIVRN_APP" >"$STATE_DIR/wivrn.out" 2>"$STATE_DIR/wivrn.err" &
  echo $! >"$WIVRN_PIDFILE"
}

start_wlx_bg() {
  stop_wlx
  ensure_tmp_log

  local rt
  rt="$(get_wivrn_runtime_json_inside_flatpak || true)"
  if [[ -z "${rt:-}" ]]; then
    log "ERROR: Could not find WiVRn OpenXR runtime json inside flatpak."
    log "Try: flatpak run --command=sh $WIVRN_APP -lc 'ls -al /app/share/openxr/1'"
    exit 1
  fi

  log "Using OpenXR runtime inside flatpak: $rt"
  log "Launching: $WLX_APPIMAGE (via extracted AppRun: $WLX_APPRUN)"

  # WiVRn と同じ Flatpak 環境内で Wlx を起動（OpenXR runtime を確実に掴む）
  nohup flatpak run --command=sh "$WIVRN_APP" -lc \
    "XR_RUNTIME_JSON='$rt' '$WLX_APPRUN' --openxr --show --replace" \
    >"$STATE_DIR/wlx.out" 2>"$STATE_DIR/wlx.err" &

  echo $! >"$WLX_PIDFILE"
  log "WlxOverlay-S started. Logs: /tmp/wlx.log (and $STATE_DIR/wlx.err)"
}

start_watchdog_if_needed() {
  stop_watchdog
  if [[ "${AUTO_RESTART_MINUTES}" == "0" ]]; then
    return 0
  fi

  log "Starting watchdog: restart Wlx every ${AUTO_RESTART_MINUTES} minutes"
  (
    while true; do
      sleep "$((AUTO_RESTART_MINUTES * 60))"
      log "Watchdog: restarting WlxOverlay-S"
      start_wlx_bg
    done
  ) &
  echo $! >"$WATCHDOG_PIDFILE"
}

cmd="${1:-start}"
if [[ "$cmd" == "start" && "${2:-}" =~ ^[0-9]+$ ]]; then
  AUTO_RESTART_MINUTES="$2"
fi

case "$cmd" in
  start)
    stop_watchdog
    stop_wlx
    stop_wivrn
    ensure_wlx_extracted
    ensure_flatpak_override
    start_wivrn_bg
    sleep 1
    start_wlx_bg
    start_watchdog_if_needed
    log "Done."
    ;;
  stop)
    stop_watchdog
    stop_wlx
    stop_wivrn
    log "Stopped."
    ;;
  restart-wlx)
    ensure_wlx_extracted
    ensure_flatpak_override
    start_wlx_bg
    log "Wlx restarted."
    ;;
  logs)
    log "Tail /tmp/wlx.log (Ctrl+C to stop)"
    tail -f /tmp/wlx.log
    ;;
  *)
    cat >&2 <<USAGE
Usage:
  $0 start            # 全停止→WiVRn起動→Wlx起動
  $0 start 45         # 45分ごとにWlx再起動（暫定）
  $0 stop
  $0 restart-wlx
  $0 logs
USAGE
    exit 2
    ;;
esac
EOF

chmod +x ~/bin/vr-wivrn-wlx.sh
