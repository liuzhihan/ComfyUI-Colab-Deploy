#!/usr/bin/env bash
# 启动 ComfyUI（后台或前台），可选 cloudflared quick tunnel。
# 用法：
#   bash scripts/launch.sh             # 后台启动 + 打印 URL，日志在 Drive Accounts/<account>/logs
#   bash scripts/launch.sh --fg        # 前台运行（Ctrl-C 停止）
#   bash scripts/launch.sh --stop      # 停止当前账号的 ComfyUI 与 cloudflared
#   bash scripts/launch.sh --status    # 查看状态
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

MODE="bg"
for arg in "$@"; do
  case "$arg" in
    --fg) MODE="fg" ;;
    --stop) MODE="stop" ;;
    --status) MODE="status" ;;
    -h|--help) echo "用法：bash scripts/launch.sh [--fg|--stop|--status]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs

VPY="$VENV_DIR/bin/python"
[[ -x "$VPY" ]] || VPY="$VENV_DIR/Scripts/python.exe"
[[ -x "$VPY" ]] || die "找不到 $VPY，先跑 bash scripts/bootstrap.sh"
[[ -f "$COMFY_HOME/main.py" ]] || die "找不到 $COMFY_HOME/main.py，先跑 bash scripts/restore.sh"

PIDFILE="$LOG_DIR/comfyui.pid"
CF_PIDFILE="$LOG_DIR/cloudflared.pid"
COMFY_LOG="$LOG_DIR/comfyui.log"
CF_LOG="$LOG_DIR/cloudflared.log"

stop_pidfile() {
  local pf="$1"
  [[ -f "$pf" ]] || return 0
  local pid; pid="$(cat "$pf" 2>/dev/null || true)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$pf"
}

do_stop() {
  stop_pidfile "$CF_PIDFILE"
  stop_pidfile "$PIDFILE"
  ok "已停止（账号 $COMFY_ACCOUNT）"
}

port_pid() {
  # 返回监听 $PORT 的 pid（没有则空）
  if command -v ss >/dev/null 2>&1; then
    ss -ltnp 2>/dev/null | awk -v p=":$PORT" '$4 ~ p {print $NF}' | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -n1
  elif command -v lsof >/dev/null 2>&1; then
    lsof -ti tcp:"$PORT" -sTCP:LISTEN 2>/dev/null | head -n1
  fi
}

do_status() {
  local cp cfp url
  cp="$(port_pid || true)"
  cfp="$(cat "$CF_PIDFILE" 2>/dev/null || true)"
  echo "账号：$COMFY_ACCOUNT"
  echo "ComfyUI：$([[ -n "$cp" ]] && echo "运行中 (pid $cp) http://$LISTEN_ADDR:$PORT" || echo '未运行')"
  echo "cloudflared：$([[ -n "$cfp" ]] && kill -0 "$cfp" 2>/dev/null && echo "运行中 (pid $cfp)" || echo '未运行')"
  url="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null | tail -n1 || true)"
  [[ -n "$url" ]] && echo "公网 URL：$url"
  [[ -f "$COMFY_LOG" ]] && echo "ComfyUI 日志：$COMFY_LOG（最后 5 行）" && tail -n 5 "$COMFY_LOG"
}

if [[ "$MODE" == "stop" ]]; then do_stop; exit 0; fi
if [[ "$MODE" == "status" ]]; then do_status; exit 0; fi

# 已有实例在跑就不重复启动
EXISTING="$(port_pid || true)"
if [[ -n "$EXISTING" && "$MODE" != "fg" ]]; then
  warn "端口 $PORT 已有进程（pid $EXISTING）。如需重启：bash scripts/launch.sh --stop && bash scripts/launch.sh"
  do_status
  exit 0
fi

# ---------- cloudflared 二进制 ----------
# Drive 挂载点（/content/drive）在 Colab 里是 noexec 的，二进制放在 Drive 上会
# `Permission denied`。所以 cloudflared 一律装到本地可执行目录（默认 /content/.comfy-bin），
# Drive 上的 BIN_DIR 只当下载缓存：本地没有时从 Drive 拷过来 chmod +x，或者重新下载。
CF_LOCAL_DIR="${COMFY_BIN_DIR:-/content/.comfy-bin}"
ensure_cloudflared() {
  local local_bin="$CF_LOCAL_DIR/cloudflared"
  local cached_bin="$BIN_DIR/cloudflared"
  mkdir -p "$CF_LOCAL_DIR" 2>/dev/null || true
  if [[ -x "$local_bin" ]] && "$local_bin" --version >/dev/null 2>&1; then
    printf '%s' "$local_bin"
    return 0
  fi
  # 从 Drive 缓存拷一份（Drive 是 noexec，不能直接跑，必须拷到本地）
  if [[ -f "$cached_bin" ]]; then
    cp -f "$cached_bin" "$local_bin.tmp" 2>/dev/null && chmod +x "$local_bin.tmp" 2>/dev/null \
      && mv -f "$local_bin.tmp" "$local_bin" 2>/dev/null \
      && "$local_bin" --version >/dev/null 2>&1 \
      && { printf '%s' "$local_bin"; return 0; }
    rm -f "$local_bin.tmp"
  fi
  require_cmd curl
  log "下载 cloudflared 到 $local_bin ..."
  curl -fsSL --retry 3 --retry-delay 2 -m 180 -o "$local_bin.tmp" \
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64" \
    || { rm -f "$local_bin.tmp"; return 1; }
  chmod +x "$local_bin.tmp"
  mv -f "$local_bin.tmp" "$local_bin"
  "$local_bin" --version >/dev/null 2>&1 || { rm -f "$local_bin"; return 1; }
  # 顺手在 Drive 存一份缓存，下次新会话直接拷（不直接从 Drive 执行）
  if [[ -d "$BIN_DIR" && -w "$BIN_DIR" ]]; then
    cp -f "$local_bin" "$cached_bin" 2>/dev/null && chmod +x "$cached_bin" 2>/dev/null || true
  fi
  printf '%s' "$local_bin"
}

# ---------- ComfyUI 启动参数 ----------
COMFY_ARGS=(
  main.py
  --listen "$LISTEN_ADDR"
  --port "$PORT"
  --models-directory "$MODELS_DIR"
  --output-directory "$OUTPUTS_DIR"
  --input-directory "$INPUT_DIR"
  --temp-directory "$TEMP_DIR"
  --user-directory "$USER_DIR"
  --preview-method "$PREVIEW_METHOD"
  --disable-auto-launch
)
# COMFY_EXTRA_ARGS 按空格拆分（不支持带空格的参数值）
if [[ -n "$COMFY_EXTRA_ARGS" ]]; then
  # shellcheck disable=SC2206
  EXTRA=( $COMFY_EXTRA_ARGS )
  COMFY_ARGS+=("${EXTRA[@]}")
fi

export COMFYUI_PATH="$COMFY_HOME"
export COMFYUI_MODEL_PATH="$MODELS_DIR"
# ComfyUI main.py 会把脚本目录插入 sys.path[0]，venv 的 site-packages 在 sys.path 里
# 排在系统 site-packages 之前（venv 机制），所以 venv 里装的包会优先于系统包。
export HF_HOME="${HF_HOME:-/content/.cache/huggingface}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/content/.cache}"
export TORCH_HOME="${TORCH_HOME:-/content/.cache/torch}"
export HF_HUB_DISABLE_TELEMETRY=1
if [[ -n "$HF_ENDPOINT" ]]; then export HF_ENDPOINT; fi

start_cloudflared() {
  [[ "$TUNNEL" == "cloudflared" ]] || return 0
  local bin
  bin="$(ensure_cloudflared || true)"
  if [[ -z "${bin:-}" ]]; then
    warn "cloudflared 下载失败；仅本地可访问 http://$LISTEN_ADDR:$PORT"
    return 0
  fi
  local attempt url="" i
  for attempt in 1 2 3; do
    : > "$CF_LOG"
    nohup "$bin" tunnel --no-autoupdate --protocol "$TUNNEL_PROTOCOL" --url "http://$LISTEN_ADDR:$PORT" >"$CF_LOG" 2>&1 &
    echo $! > "$CF_PIDFILE"
    url=""
    for i in $(seq 1 45); do
      url="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null | head -n1 || true)"
      [[ -n "$url" ]] && break
      # 进程已退出就不必等满 45 秒
      kill -0 "$(cat "$CF_PIDFILE" 2>/dev/null)" 2>/dev/null || break
      sleep 1
    done
    if [[ -n "$url" ]]; then
      ok "公网 URL：$url"
      printf '%s\n' "$url" > "$LOG_DIR/public_url.txt"
      return 0
    fi
    warn "第 $attempt 次尝试没拿到 trycloudflare URL，cloudflared 日志末尾："
    tail -n 15 "$CF_LOG" >&2 || true
    stop_pidfile "$CF_PIDFILE"
    sleep 2
  done
  warn "cloudflared 三次都没成功（quick tunnel 可能被网络限制/限流）。可用 Colab 内置端口代理访问，见 README"
  return 1
}

wait_ready() {
  local i code=""
  for i in $(seq 1 120); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://$LISTEN_ADDR:$PORT/api/system_stats" 2>/dev/null || true)"
    [[ "$code" == "200" ]] && return 0
    sleep 1
  done
  return 1
}

cd "$COMFY_HOME"

if [[ "$MODE" == "fg" ]]; then
  log "前台启动 ComfyUI：http://$LISTEN_ADDR:$PORT"
  if [[ "$TUNNEL" == "cloudflared" ]]; then
    start_cloudflared
  fi
  exec "$VPY" "${COMFY_ARGS[@]}"
fi

# 后台模式
: > "$COMFY_LOG"
nohup "$VPY" "${COMFY_ARGS[@]}" >"$COMFY_LOG" 2>&1 &
echo $! > "$PIDFILE"
log "ComfyUI 后台启动中（pid $(cat "$PIDFILE")），日志：$COMFY_LOG"

if wait_ready; then
  ok "ComfyUI 已就绪：http://$LISTEN_ADDR:$PORT"
else
  warn "120 秒内未就绪，最后 40 行日志："
  tail -n 40 "$COMFY_LOG" >&2 || true
  die "ComfyUI 启动失败，见 $COMFY_LOG"
fi

start_cloudflared
do_status
log "停止：bash scripts/launch.sh --stop"
