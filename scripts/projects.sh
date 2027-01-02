#!/usr/bin/env bash
# 项目（project）选择：切项目 = 换一批模型。节点和环境始终全量加载，不动。
#
# 用法：
#   bash scripts/projects.sh --list                 # 列出所有项目
#   bash scripts/projects.sh --status               # 当前项目 + 各项目概况
#   bash scripts/projects.sh --plan <id>            # 看某个项目缺哪些模型
#   bash scripts/projects.sh --use <id>             # 切换项目：默认删旧模型、下新模型（MODEL_STORE_KEEP=1 时保留缓存）
#   bash scripts/projects.sh --prune                # 默认清掉残留缓存；MODEL_STORE_KEEP=1 时按上限清理
#   bash scripts/projects.sh --validate             # 检查项目清单是否自洽（新增项目后必跑）
#
# 常用参数：
#   --include-optional   连同可选模型一起下载（如 Kandinsky 的 bf16 大模型）
#   --no-download        只切换，不下载（缺模型会列出来）
#   --force              ComfyUI 正在跑工作流时也强制切换
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

CMD=""
TARGET=""
INCLUDE_OPTIONAL=0
NO_DOWNLOAD=0
FORCE=0

# 注意：这里必须用 while + shift 手动步进，不能用 `for arg in "$@"`。
# `for` 在循环开始时就把 "$@" 快照成固定列表，循环体里的 shift 不影响它，
# 会导致 `--use <id>` 的下一轮把 <id> 当成未知参数（实际踩过）。
while [[ $# -gt 0 ]]; do
  arg="$1"
  case "$arg" in
    --list) CMD="list"; shift ;;
    --status) CMD="status"; shift ;;
    --prune) CMD="prune"; shift ;;
    --validate) CMD="validate"; shift ;;
    --use) CMD="use"; TARGET="${2:-}"; shift 2 ;;
    --plan) CMD="plan"; TARGET="${2:-}"; shift 2 ;;
    --use=*) CMD="use"; TARGET="${arg#--use=}"; shift ;;
    --plan=*) CMD="plan"; TARGET="${arg#--plan=}"; shift ;;
    --include-optional) INCLUDE_OPTIONAL=1; shift ;;
    --no-download) NO_DOWNLOAD=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help)
      echo "用法：bash scripts/projects.sh [--list|--status|--plan <id>|--use <id>|--prune|--validate] [--include-optional] [--no-download] [--force]"
      exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

[[ -n "$CMD" ]] || die "要做什么？用 --list / --status / --plan <id> / --use <id> / --prune / --validate"

load_env
detect_runtime
if resolve_master --soft; then
  setup_paths
  ensure_dirs
else
  # 没挂 Drive（本地/离线）：--list / --status / --validate 仍可用
  MODELS_DIR="${MODELS_DIR:-/content/models}"
  MODEL_STORE_DIR="${MODEL_STORE_DIR:-${MODELS_DIR}_store}"
  PROJECT_STATE_DIR="${PROJECT_STATE_DIR:-${TMPDIR:-/tmp}/comfy-project-state}"
  export MODELS_DIR MODEL_STORE_DIR PROJECT_STATE_DIR
  if [[ "$CMD" == "use" || "$CMD" == "prune" ]]; then
    die "找不到 Drive 主目录 $MASTER_DIRNAME：先运行笔记本第 1 格挂载 Drive（或设置 MASTER_DIR）"
  fi
fi

export MODELS_DIR MODEL_STORE_DIR PROJECT_STATE_DIR INPUT_DIR USER_DIR PORT LISTEN_ADDR

case "$CMD" in
  list)
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" list
    ;;
  status)
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" status
    ;;
  plan)
    [[ -n "$TARGET" ]] || die "--plan 要给项目 id"
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" plan "$TARGET"
    ;;
  prune)
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" prune --cap-gb "$MODEL_STORE_CAP_GB"
    ;;
  validate)
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" validate
    ;;
  use)
    [[ -n "$TARGET" ]] || die "--use 要给项目 id"

    # ComfyUI 正在排队/跑工作流时拒绝切换：换模型会让这一轮输出错乱。
    # projects.py busy 的约定：忙 -> 退出码 0（if 成立），不忙/没起服务 -> 退出码 1。
    if [[ "$FORCE" != "1" ]]; then
      if "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" busy; then
        warn "ComfyUI 队列里还有任务，先在界面里点停止，再切项目（或加 --force 强切）"
        exit 1
      fi
    fi

    # ComfyUI 已经在跑：让服务进程自己换（顺带卸载显存里的旧模型），前端不用重启
    if "$PY_BIN" - "$TARGET" "$INCLUDE_OPTIONAL" "$NO_DOWNLOAD" <<'PY'
import json, os, sys, urllib.error, urllib.request
pid, inc, nodl = sys.argv[1], sys.argv[2] == "1", sys.argv[3] == "1"
port = os.environ.get("PORT", "8188")
addr = os.environ.get("LISTEN_ADDR", "127.0.0.1")
url = "http://%s:%s/api/comfyui-project-loader/switch" % (addr, port)
body = json.dumps({"project": pid, "include_optional": inc, "download": not nodl}).encode()
req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"})
try:
    with urllib.request.urlopen(req, timeout=1800) as resp:
        data = json.loads(resp.read().decode("utf-8"))
except Exception:
    sys.exit(1)
print(json.dumps(data, ensure_ascii=False, indent=2))
sys.exit(0 if data.get("ok") else 1)
PY
    then
      ok "已切换到项目：$TARGET（ComfyUI 进程内完成，显存里的旧模型已卸载）"
      "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" prune --cap-gb "$MODEL_STORE_CAP_GB" || true
      log "刷新一下 ComfyUI 页面，模型下拉框就会换成新项目的。"
      exit 0
    fi

    # ComfyUI 没在跑：直接本地切（下次启动就按新项目加载）
    ARGS=(activate "$TARGET")
    [[ "$INCLUDE_OPTIONAL" == "1" ]] && ARGS+=(--include-optional)
    [[ "$NO_DOWNLOAD" == "1" ]] && ARGS+=(--no-download)
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" "${ARGS[@]}"
    "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" prune --cap-gb "$MODEL_STORE_CAP_GB" || true
    ok "已切换到项目：$TARGET"
    log "ComfyUI 没在运行，下次 bash scripts/launch.sh 启动就会按新项目加载模型。"
    ;;
esac
