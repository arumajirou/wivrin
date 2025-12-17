mkdir -p ~/bin
cat > ~/bin/vr-wivrn-wlx.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

# ====== 設定（必要ならここだけ編集） ======
WIVRN_APP="io.github.wivrn.wivrn"

WLX_DIR="/home/az/apps/wlx-overlay-s"
WLX_APPIMAGE="$WLX_DIR/WlxOverlay-S-v25.4.2-x86_64.AppImage"
WLX_APPRUN="$WLX_DIR/squashfs-root/AppRun"

# KDEで「クリックが効かなくなる」既知症状の保険：
# 0 なら無効、例: 45 なら45分ごとにWlxを再起動（暫定ワークアラウンド）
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
  # WiVRn Flatpak から WLX_DIR を読めるようにする（初回だけでOK、何回やっても害なし）
  log "Ensuring flatpak override: allow read-only access to $WLX_DIR"
  flatpak override --user "$WIVRN_APP" --filesystem="$WLX_DIR:ro" >/dev/null 2>&1 || true
}

download_openxr_actions_if_missing() {
  # OpenXR Bindings をユーザー側で上書きできるように（後述の「邪魔な手/コントローラ対策」に使う）
  # 公式Wiki: ~/.config/wlxoverlay/openxr_actions.json5 に置く（conf.dではない） 
  local cfgdir="$HOME/.config/wlxoverlay"
  local f="$cfgdir/openxr_actions.json5"
  mkdir -p "$cfgdir"
  if [[ -f "$f" ]]; then
    return 0
  fi
  log "Downloading default WlxOverlay-S OpenXR bindings to $f"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -o "$f" "https://raw.githubusercontent.com/galister/wlx-overlay-s/refs/heads/main/wlx-overlay-s/src/backend/openxr/openxr_actions.json5"
  else
    wget -qO "$f" "https://raw.githubusercontent.com/galister/wlx-overlay-s/refs/heads/main/wlx-overlay-s/src/backend/openxr/openxr_actions.json5"
  fi
}

stop_wlx() {
  if pid_is_running "$WLX_PIDFILE"; then
    local p; p="$(cat "$WLX_PIDFILE")"
    log "Stopping WlxOverlay-S (pid $p)"
    kill "$p" 2>/dev/null || true
  fi
  rm -f "$WLX_PIDFILE"
  # 念のためホスト側に残ってるのも掃除（完全一致ではないので保険）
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

get_wivrn_runtime_json_inside_flatpak() {
  # Flatpak内の OpenXR runtime json を探す
  flatpak run --command=sh "$WIVRN_APP" -lc \
    'ls -1 /app/share/openxr/1/*.json 2>/dev/null | grep -i wivrn | head -n1'
}

start_wivrn_bg() {
  if pid_is_running "$WIVRN_PIDFILE"; then
    log "WiVRn already running."
    return 0
  fi

  log "Starting WiVRn (Flatpak) ..."
  # GUIアプリなので nohup でログは捨てつつバックグラウンド起動
  nohup flatpak run "$WIVRN_APP" >"$STATE_DIR/wivrn.out" 2>"$STATE_DIR/wivrn.err" &
  echo $! >"$WIVRN_PIDFILE"
}

start_wlx_bg() {
  stop_wlx

  local rt
  rt="$(get_wivrn_runtime_json_inside_flatpak || true)"
  if [[ -z "${rt:-}" ]]; then
    log "ERROR: Could not find WiVRn OpenXR runtime json inside flatpak."
    log "Try: flatpak run --command=sh $WIVRN_APP -lc 'ls -al /app/share/openxr/1'"
    exit 1
  fi

  log "Using OpenXR runtime inside flatpak: $rt"

  # WlxOverlay-S は /tmp/wlx.log にもログ出します（公式Troubleshooting） 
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

  log "Starting watchdog: restart Wlx every ${AUTO_RESTART_MINUTES} minutes (KDE workaround)"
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
case "$cmd" in
  start)
    stop_watchdog
    stop_wlx
    stop_wivrn
    ensure_wlx_extracted
    ensure_flatpak_override
    download_openxr_actions_if_missing
    start_wivrn_bg
    # WiVRnの起動直後は環境が落ち着くまで少し待つ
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
  $0 start         # 全停止→初期化→WiVRn起動→Wlx起動
  $0 stop          # 全停止
  $0 restart-wlx   # Wlxだけ再起動（KDEクリック死んだ時の復活用）
  $0 logs          # /tmp/wlx.log を監視
Env:
  AUTO_RESTART_MINUTES=45 $0 start   # 45分ごとにWlx再起動（暫定）
USAGE
    exit 2
    ;;
esac
EOF

chmod +x ~/bin/vr-wivrn-wlx.sh
