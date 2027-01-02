#!/usr/bin/env bash
# 启动 ComfyUI（后台或前台），可选公网隧道：localtunnel（loca.lt，默认）或 cloudflared（备用）。
# 用法：
#   bash scripts/launch.sh             # 后台启动 + 打印 URL，日志在 Drive Accounts/<account>/logs
#   bash scripts/launch.sh --fg        # 前台运行（Ctrl-C 停止）
#   bash scripts/launch.sh --stop      # 停止当前账号的 ComfyUI 与隧道进程
#   bash scripts/launch.sh --status    # 查看状态
#   TUNNEL=localtunnel bash scripts/launch.sh   # 强制走 loca.lt 主通道
#   TUNNEL=cloudflared bash scripts/launch.sh   # 强制走 trycloudflare 备用通道
#   TUNNEL=none bash scripts/launch.sh          # 不开公网，只用本地/Colab 内置代理
#   TUNNEL=auto bash scripts/launch.sh          # 先 localtunnel，失败自动切 cloudflared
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
LT_PIDFILE="$LOG_DIR/localtunnel.pid"
COMFY_LOG="$LOG_DIR/comfyui.log"
CF_LOG="$LOG_DIR/cloudflared.log"
LT_LOG="$LOG_DIR/localtunnel.log"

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
  stop_pidfile "$LT_PIDFILE"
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
  local cp cfp ltp cf_alive=0 lt_alive=0 url url2 ip proj
  cp="$(port_pid || true)"
  cfp="$(cat "$CF_PIDFILE" 2>/dev/null || true)"
  ltp="$(cat "$LT_PIDFILE" 2>/dev/null || true)"
  [[ -n "$cfp" ]] && kill -0 "$cfp" 2>/dev/null && cf_alive=1
  [[ -n "$ltp" ]] && kill -0 "$ltp" 2>/dev/null && lt_alive=1
  echo "账号：$COMFY_ACCOUNT"
  proj="$("$PY_BIN" "$SCRIPT_DIR/lib/projects.py" active 2>/dev/null || true)"
  [[ -n "$proj" ]] && echo "项目：$proj（换项目：bash scripts/projects.sh --use <id>）"
  echo "ComfyUI：$([[ -n "$cp" ]] && echo "运行中 (pid $cp) http://$LISTEN_ADDR:$PORT" || echo '未运行')"
  echo "cloudflared：$([[ "$cf_alive" == "1" ]] && echo "运行中 (pid $cfp)" || echo '未运行')"
  echo "localtunnel：$([[ "$lt_alive" == "1" ]] && echo "运行中 (pid $ltp)" || echo '未运行')"
  url="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null | tail -n1 || true)"
  url2="$(grep -Eo 'https://[a-z0-9-]+\.loca\.lt' "$LT_LOG" 2>/dev/null | tail -n1 || true)"
  [[ "$cf_alive" == "1" && -n "$url" ]] && echo "公网 URL（cloudflared）：$url"
  [[ "$lt_alive" == "1" && -n "$url2" ]] && echo "公网 URL（localtunnel）：$url2"
  ip="$(grep -Eo 'endpoint ip: [0-9.]+' "$LT_LOG" 2>/dev/null | tail -n1 | awk '{print $3}' || true)"
  [[ "$lt_alive" == "1" && -n "$url2" && -n "$ip" ]] && echo "Tunnel Endpoint IP：$ip（loca.lt 首次提示页填这个）"
  [[ -f "$COMFY_LOG" ]] && echo "ComfyUI 日志：$COMFY_LOG（最后 5 行）" && tail -n 5 "$COMFY_LOG"
}

if [[ "$MODE" == "stop" ]]; then do_stop; exit 0; fi
if [[ "$MODE" == "status" ]]; then do_status; exit 0; fi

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
  --max-upload-size "$MAX_UPLOAD_SIZE_MB"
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
# 项目选择器节点要靠这几个环境变量找到部署仓库和模型目录
export COMFY_DEPLOY_REPO="$REPO_ROOT"
export MODELS_DIR MODEL_STORE_DIR PROJECT_STATE_DIR INPUT_DIR USER_DIR
# ComfyUI main.py 会把脚本目录插入 sys.path[0]，venv 的 site-packages 在 sys.path 里
# 排在系统 site-packages 之前（venv 机制），所以 venv 里装的包会优先于系统包。
export HF_HOME="${HF_HOME:-/content/.cache/huggingface}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/content/.cache}"
export TORCH_HOME="${TORCH_HOME:-/content/.cache/torch}"
export HF_HUB_DISABLE_TELEMETRY=1
if [[ -n "$HF_ENDPOINT" ]]; then export HF_ENDPOINT; fi

start_cloudflared() {
  local bin
  bin="$(ensure_cloudflared || true)"
  if [[ -z "${bin:-}" ]]; then
    warn "cloudflared 下载失败"
    return 1
  fi
  local attempt url="" i code=""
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
      log "已生成候选 URL，正在验证公网连通性：$url"
      for i in $(seq 1 6); do
        code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 4 "$url/api/system_stats" 2>/dev/null || true)"
        [[ "$code" == "200" ]] && break
        kill -0 "$(cat "$CF_PIDFILE" 2>/dev/null)" 2>/dev/null || break
        sleep 1
      done
      if [[ "$code" == "200" ]]; then
        ok "公网 URL：$url（公网连通性验证通过）"
        printf '%s\n' "$url" > "$LOG_DIR/public_url.txt"
        return 0
      fi
      warn "第 $attempt 次尝试生成了 URL，但公网不可用（HTTP ${code:-000}）：$url"
      tail -n 20 "$CF_LOG" >&2 || true
      stop_pidfile "$CF_PIDFILE"
      sleep 2
      continue
    fi
    warn "第 $attempt 次尝试没拿到 trycloudflare URL，cloudflared 日志末尾："
    tail -n 15 "$CF_LOG" >&2 || true
    stop_pidfile "$CF_PIDFILE"
    sleep 2
  done
  warn "cloudflared 三次都没成功（quick tunnel 可能被网络限制/限流）。可用 Colab 内置端口代理访问，见 README"
  return 1
}

# ---------- localtunnel（loca.lt）主通道 ----------
# 纯 Python 实现（scripts/lib/localtunnel.py），不依赖 Node.js，Colab 上 python3 直接可用。
# 与 cloudflared 的区别：URL 形如 https://xxx.loca.lt；浏览器首次打开会有一个提示页，
# 要填 “Tunnel Endpoint IP”（= 当前 Colab 公网 IP，脚本已打印）。
start_localtunnel() {
  local py="${PY_BIN:-python3}"
  local script="$SCRIPT_DIR/lib/localtunnel.py"
  [[ -f "$script" ]] || { warn "找不到 $script"; return 1; }
  : > "$LT_LOG"
  nohup "$py" -u "$script" --port "$PORT" --local-host "$LISTEN_ADDR" \
    --conns "${LT_CONNS:-8}" --host "${LT_HOST:-https://loca.lt}" \
    --url-file "$LOG_DIR/public_url.txt" >"$LT_LOG" 2>&1 &
  echo $! > "$LT_PIDFILE"
  local i url="" ip="" code=""
  for i in $(seq 1 40); do
    url="$(grep -Eo 'https://[a-z0-9-]+\.loca\.lt' "$LT_LOG" 2>/dev/null | head -n1 || true)"
    [[ -n "$url" ]] && break
    kill -0 "$(cat "$LT_PIDFILE" 2>/dev/null)" 2>/dev/null || break
    sleep 1
  done
  if [[ -n "$url" ]]; then
    log "已生成候选 URL，正在验证公网连通性：$url"
    for i in $(seq 1 6); do
      code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 4 \
        -H 'bypass-tunnel-reminder: 1' "$url/api/system_stats" 2>/dev/null || true)"
      [[ "$code" == "200" ]] && break
      kill -0 "$(cat "$LT_PIDFILE" 2>/dev/null)" 2>/dev/null || break
      sleep 1
    done
    if [[ "$code" != "200" ]]; then
      warn "localtunnel 生成了 URL，但公网不可用（HTTP ${code:-000}）：$url"
      tail -n 15 "$LT_LOG" >&2 || true
      stop_pidfile "$LT_PIDFILE"
      return 1
    fi
    ip="$(grep -Eo 'endpoint ip: [0-9.]+' "$LT_LOG" 2>/dev/null | head -n1 | awk '{print $3}' || true)"
    ok "公网 URL（localtunnel）：$url（公网连通性验证通过）"
    if [[ -n "$ip" ]]; then
      log "首次打开会看到 loca.lt 提示页：Tunnel Endpoint IP 填 $ip（同一浏览器 7 天内只需一次）"
    fi
    return 0
  fi
  warn "localtunnel 没拿到 URL，日志末尾："
  tail -n 15 "$LT_LOG" >&2 || true
  stop_pidfile "$LT_PIDFILE"
  return 1
}

start_tunnel() {
  case "$TUNNEL" in
    none|"") return 0 ;;
    localtunnel|lt)
      if ! start_localtunnel; then
        if [[ "${TUNNEL_FALLBACK-cloudflared}" == "cloudflared" ]]; then
          warn "localtunnel 失败，切到备用通道 cloudflared（TUNNEL_FALLBACK=cloudflared）"
          start_cloudflared || warn "cloudflared 也没成功，只能用本地地址 / Colab 内置端口代理"
        fi
      fi
      ;;
    auto)
      if ! start_localtunnel; then
        warn "localtunnel 不可用，自动切到 cloudflared 备用通道"
        start_cloudflared || warn "cloudflared 也没成功，只能用本地地址 / Colab 内置端口代理"
      fi
      ;;
    cloudflared)
      if ! start_cloudflared; then
        if [[ "${TUNNEL_FALLBACK-localtunnel}" == "localtunnel" ]]; then
          warn "cloudflared 失败，切到备用通道 localtunnel（TUNNEL_FALLBACK=localtunnel）"
          start_localtunnel || warn "localtunnel 也没成功，只能用本地地址 / Colab 内置端口代理"
        fi
      fi
      ;;
    *) warn "未知 TUNNEL=$TUNNEL（可选 cloudflared | localtunnel | auto | none）" ;;
  esac
}

# 已有 ComfyUI 实例时不重复启动它，但如果隧道没在跑就补启动隧道的。
EXISTING="$(port_pid || true)"
if [[ -n "$EXISTING" && "$MODE" != "fg" ]]; then
  warn "端口 $PORT 已有 ComfyUI 进程（pid $EXISTING），不重复启动"
  tunnel_alive=0
  case "$TUNNEL" in
    none|"") ;;
    cloudflared)
      cfp="$(cat "$CF_PIDFILE" 2>/dev/null || true)"
      ltp="$(cat "$LT_PIDFILE" 2>/dev/null || true)"
      [[ -n "$cfp" ]] && kill -0 "$cfp" 2>/dev/null && tunnel_alive=1
      [[ -n "$ltp" ]] && kill -0 "$ltp" 2>/dev/null && tunnel_alive=1
      ;;
    localtunnel|lt)
      ltp="$(cat "$LT_PIDFILE" 2>/dev/null || true)"
      [[ -n "$ltp" ]] && kill -0 "$ltp" 2>/dev/null && tunnel_alive=1
      ;;
    auto)
      cfp="$(cat "$CF_PIDFILE" 2>/dev/null || true)"
      ltp="$(cat "$LT_PIDFILE" 2>/dev/null || true)"
      [[ -n "$cfp" ]] && kill -0 "$cfp" 2>/dev/null && tunnel_alive=1
      [[ -n "$ltp" ]] && kill -0 "$ltp" 2>/dev/null && tunnel_alive=1
      ;;
  esac
  if [[ "$tunnel_alive" == "0" ]]; then
    log "当前没有可用的公网隧道，补启动（TUNNEL=$TUNNEL）..."
    start_tunnel || true
  fi
  do_status
  exit 0
fi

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
  start_tunnel || true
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

start_tunnel || true
do_status
log "停止：bash scripts/launch.sh --stop"
