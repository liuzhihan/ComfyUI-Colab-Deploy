#!/usr/bin/env bash
# 公共函数库：日志、运行时探测、路径解析、JSON 读取。
# 用法：source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

if [[ -n "${_COMMON_SH_LOADED:-}" ]]; then
  return 0
fi
_COMMON_SH_LOADED=1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# ---------- 日志 ----------
if [[ -t 1 ]]; then
  _C_RESET=$'\033[0m'; _C_INFO=$'\033[36m'; _C_WARN=$'\033[33m'
  _C_ERR=$'\033[31m'; _C_OK=$'\033[32m'
else
  _C_RESET=""; _C_INFO=""; _C_WARN=""; _C_ERR=""; _C_OK=""
fi

_ts() { date '+%H:%M:%S'; }
log()  { printf '%s %s[INFO]%s %s\n' "$(_ts)" "$_C_INFO" "$_C_RESET" "$*"; }
ok()   { printf '%s %s[ OK ]%s %s\n' "$(_ts)" "$_C_OK" "$_C_RESET" "$*"; }
warn() { printf '%s %s[WARN]%s %s\n' "$(_ts)" "$_C_WARN" "$_C_RESET" "$*" >&2; }
die()  { printf '%s %s[FAIL]%s %s\n' "$(_ts)" "$_C_ERR" "$_C_RESET" "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"
}

# ---------- 环境变量 ----------
load_env() {
  local env_file="$REPO_ROOT/configs/colab.env"
  [[ -f "$env_file" ]] || die "找不到 $env_file"
  # 允许调用方用环境变量覆盖（例如 COMFY_ACCOUNT=acc_b bash scripts/launch.sh）
  local _keys=(
    MASTER_DIR MASTER_DIRNAME COMFY_ACCOUNT COMFY_HOME VENV_DIR TEMP_DIR PREVIEWS_DIR
    COMFY_OUTPUT_DIR PORT LISTEN_ADDR TUNNEL TUNNEL_HOSTNAME EXPECTED_RUNTIME STRICT_RUNTIME
    USE_UV UV_BIN COMFY_EXTRA_ARGS PIP_INDEX_URL PIP_EXTRA_INDEX_URL INSTALL_GIT_SUBMODULES
    PIP_CACHE_DIR
    WHEELHOUSE_SYNC WHEELHOUSE_PULL PREVIEW_METHOD SNAPSHOT_MAX_AGE_DAYS SKIP_INSTALL_PY
    HF_ENDPOINT GIT_CLONE_DEPTH MODELS_MODE MODELS_LOCAL_DIR RUN_INSTALL_PY PY_BIN
    COMFY_BIN_DIR TUNNEL_FALLBACK LT_HOST LT_CONNS
    MAX_UPLOAD_SIZE_MB MODEL_STORE_CAP_GB MODEL_STORE_DIR MODEL_STORE_KEEP
  )
  local _preserved=() _k
  for _k in "${_keys[@]}"; do
    if [[ -n "${!_k+x}" ]]; then _preserved+=("$_k=${!_k}"); fi
  done
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a
  local _kv
  for _kv in "${_preserved[@]}"; do export "$_kv"; done

  MASTER_DIRNAME="${MASTER_DIRNAME:-AI_ComfyUI_Master}"
  COMFY_ACCOUNT="${COMFY_ACCOUNT:-default}"
  COMFY_HOME="${COMFY_HOME:-/content/ComfyUI}"
  VENV_DIR="${VENV_DIR:-/content/venv}"
  TEMP_DIR="${TEMP_DIR:-/content/comfy-temp}"
  PREVIEWS_DIR="${PREVIEWS_DIR:-/content/comfy-previews}"
  PORT="${PORT:-8188}"
  LISTEN_ADDR="${LISTEN_ADDR:-127.0.0.1}"
  TUNNEL="${TUNNEL:-localtunnel}"
  TUNNEL_PROTOCOL="${TUNNEL_PROTOCOL:-http2}"
  TUNNEL_FALLBACK="${TUNNEL_FALLBACK-cloudflared}"
  LT_HOST="${LT_HOST:-https://loca.lt}"
  LT_CONNS="${LT_CONNS:-8}"
  EXPECTED_RUNTIME="${EXPECTED_RUNTIME:-py313_torch211}"
  STRICT_RUNTIME="${STRICT_RUNTIME:-0}"
  USE_UV="${USE_UV:-1}"
  COMFY_EXTRA_ARGS="${COMFY_EXTRA_ARGS:-}"
  MAX_UPLOAD_SIZE_MB="${MAX_UPLOAD_SIZE_MB:-102400}"
  PIP_INDEX_URL="${PIP_INDEX_URL:-}"
  PIP_EXTRA_INDEX_URL="${PIP_EXTRA_INDEX_URL:-}"
  INSTALL_GIT_SUBMODULES="${INSTALL_GIT_SUBMODULES:-1}"
  WHEELHOUSE_SYNC="${WHEELHOUSE_SYNC:-1}"
  TUNNEL_HOSTNAME="${TUNNEL_HOSTNAME:-}"
  PREVIEW_METHOD="${PREVIEW_METHOD:-latent2rgb}"
  SNAPSHOT_MAX_AGE_DAYS="${SNAPSHOT_MAX_AGE_DAYS:-30}"
  SKIP_INSTALL_PY="${SKIP_INSTALL_PY:-}"
  HF_ENDPOINT="${HF_ENDPOINT:-}"
  GIT_CLONE_DEPTH="${GIT_CLONE_DEPTH:-1}"
  MODELS_MODE="${MODELS_MODE:-drive}"
  MODELS_LOCAL_DIR="${MODELS_LOCAL_DIR:-/content/models}"
  WHEELHOUSE_PULL="${WHEELHOUSE_PULL:-1}"
  RUN_INSTALL_PY="${RUN_INSTALL_PY:-0}"
  MODEL_STORE_CAP_GB="${MODEL_STORE_CAP_GB:-40}"
  MODEL_STORE_KEEP="${MODEL_STORE_KEEP:-0}"
  export MASTER_DIRNAME COMFY_ACCOUNT COMFY_HOME VENV_DIR TEMP_DIR PREVIEWS_DIR
  export PORT LISTEN_ADDR TUNNEL TUNNEL_PROTOCOL TUNNEL_FALLBACK LT_HOST LT_CONNS EXPECTED_RUNTIME STRICT_RUNTIME USE_UV COMFY_EXTRA_ARGS PIP_INDEX_URL
  export PIP_EXTRA_INDEX_URL INSTALL_GIT_SUBMODULES WHEELHOUSE_SYNC TUNNEL_HOSTNAME
  export PREVIEW_METHOD SNAPSHOT_MAX_AGE_DAYS SKIP_INSTALL_PY
  export HF_ENDPOINT GIT_CLONE_DEPTH
  export MODELS_MODE MODELS_LOCAL_DIR WHEELHOUSE_PULL
  export RUN_INSTALL_PY
  export MAX_UPLOAD_SIZE_MB
  export MODEL_STORE_CAP_GB
  export MODEL_STORE_KEEP
  # Colab 上建议把 pip 缓存放本地盘；uv 也用同一个缓存目录
  export UV_CACHE_DIR="${UV_CACHE_DIR:-/content/.cache/uv}"
}

# ---------- 运行时指纹 ----------
# RUNTIME_ID 用来给 venv / wheelhouse / 快照分目录：Colab 换 Python 或 torch 版本时，
# 自动切到新目录，不会污染旧环境。
detect_runtime() {
  PY_BIN="${PY_BIN:-python3}"
  require_cmd "$PY_BIN"

  PY_TAG="$("$PY_BIN" -c 'import sys; print(f"{sys.version_info.major}{sys.version_info.minor}")')"
  TORCH_TAG="$("$PY_BIN" -c 'import torch; print("".join(torch.__version__.split("+")[0].split(".")[:2]))' 2>/dev/null || true)"
  if [[ -z "$TORCH_TAG" ]]; then
    warn "当前 python 里没有 torch：确认运行时选了 GPU（不是 CPU/TPU）"
    TORCH_TAG="notorch"
  fi
  RUNTIME_ID="py${PY_TAG}_torch${TORCH_TAG}"
  export PY_BIN PY_TAG TORCH_TAG RUNTIME_ID

  if [[ -n "$EXPECTED_RUNTIME" && "$RUNTIME_ID" != "$EXPECTED_RUNTIME" ]]; then
    local msg="运行时指纹 ${RUNTIME_ID} 与期望的 ${EXPECTED_RUNTIME} 不一致"
    if [[ "$STRICT_RUNTIME" == "1" ]]; then
      die "$msg（STRICT_RUNTIME=1）。请在 Colab 里把运行时版本固定为 2026.10，或改 configs/colab.env 的 EXPECTED_RUNTIME"
    fi
    warn "$msg：将使用独立目录 ${RUNTIME_ID}，不会复用旧环境（首次会重新装依赖）"
  fi
}

# ---------- Drive 主目录 ----------
resolve_master() {
  local soft=0 create=0 arg
  for arg in "$@"; do
    case "$arg" in
      --soft) soft=1 ;;
      --create) create=1 ;;
    esac
  done
  local cand
  local candidates=()
  if [[ -n "${MASTER_DIR:-}" ]]; then
    candidates+=("$MASTER_DIR")
  fi
  candidates+=("/content/drive/MyDrive/$MASTER_DIRNAME")
  # 其他账号把共享文件夹加进来后，可能出现在 Shareddrives 或 MyDrive 的子目录里
  local d
  for d in /content/drive/Shareddrives/*/; do
    [[ -d "${d}${MASTER_DIRNAME}" ]] && candidates+=("${d}${MASTER_DIRNAME}")
  done
  for d in /content/drive/MyDrive/*/; do
    [[ -d "${d}${MASTER_DIRNAME}" ]] && candidates+=("${d}${MASTER_DIRNAME}")
  done

  MASTER_DIR=""
  for cand in "${candidates[@]}"; do
    if [[ -d "$cand" ]]; then
      MASTER_DIR="$(cd "$cand" && pwd)"
      break
    fi
  done

  if [[ -z "$MASTER_DIR" ]]; then
    # 首个账号首次运行：MyDrive 已挂载时直接建出主目录
    if [[ "$create" == "1" && -d /content/drive/MyDrive ]]; then
      mkdir -p "/content/drive/MyDrive/$MASTER_DIRNAME"
      MASTER_DIR="/content/drive/MyDrive/$MASTER_DIRNAME"
      log "已创建 Drive 主目录：$MASTER_DIR"
      export MASTER_DIR
      return 0
    fi
    local msg="找不到 Drive 目录 $MASTER_DIRNAME。先运行笔记本里的挂载单元格；如果是共享文件夹，请让主账号把它共享给你，并在你的 Drive 里给 $MASTER_DIRNAME 建一个快捷方式"
    if [[ "$soft" == "1" ]]; then
      warn "$msg"
      return 1
    fi
    die "$msg"
  fi
  export MASTER_DIR
}

# ---------- 派生路径 ----------
setup_paths() {
  resolve_account
  MODELS_DIR="$MASTER_DIR/Models"
  # MODELS_MODE=local：模型下载到 Colab 本地盘，不占 Drive 配额
  if [[ "${MODELS_MODE:-drive}" == "local" ]]; then
    MODELS_DIR="$MODELS_LOCAL_DIR"
  fi
  OUTPUTS_DIR="${COMFY_OUTPUT_DIR:-$MASTER_DIR/Outputs}"
  BACKUP_DIR="$MASTER_DIR/Backup"
  RUNTIME_DIR="$MASTER_DIR/Runtime"
  MIRROR_DIR="$RUNTIME_DIR/mirrors"
  BIN_DIR="$RUNTIME_DIR/bin"
  STATE_DIR="$RUNTIME_DIR/state/$RUNTIME_ID"
  # MODEL_STORE_KEEP=1 时，切走项目的模型缓存在这里（默认和 Models/ 同级，搬动是 rename）；
  # 默认 MODEL_STORE_KEEP=0：切走直接删旧模型，只保留当前项目一套，不占双份空间。
  MODEL_STORE_DIR="${MODEL_STORE_DIR:-${MODELS_DIR}_store}"
  # 当前选中的项目（项目选择功能的落点）
  PROJECT_STATE_DIR="$STATE_DIR/project"
  SNAPSHOT_DIR="$RUNTIME_DIR/snapshots/$RUNTIME_ID"
  WHEELHOUSE="$MASTER_DIR/wheelhouse/$RUNTIME_ID"
  ACCOUNT_DIR="$MASTER_DIR/Accounts/$COMFY_ACCOUNT"
  USER_DIR="$ACCOUNT_DIR/user"
  INPUT_DIR="$ACCOUNT_DIR/input"
  LOG_DIR="$ACCOUNT_DIR/logs"
  SESSION_DIR="$RUNTIME_DIR/sessions"
  export MODELS_DIR OUTPUTS_DIR BACKUP_DIR RUNTIME_DIR MIRROR_DIR BIN_DIR STATE_DIR
  export SNAPSHOT_DIR WHEELHOUSE ACCOUNT_DIR USER_DIR INPUT_DIR LOG_DIR SESSION_DIR
  export MODEL_STORE_DIR PROJECT_STATE_DIR
}

# 账号标签：
#   1) /content/.comfy_account（笔记本里可写，临时覆盖）
#   2) 环境变量 / colab.env 里显式写死的 COMFY_ACCOUNT
#   3) auto：在本账号自己的 MyDrive 根目录放一个随机标记文件，每个 Google 账号得到稳定且不同的标签
#   4) 兜底 default
resolve_account() {
  local marker_override="/content/.comfy_account"
  local marker_home="/content/drive/MyDrive/.comfy_colab_account"
  if [[ -s "$marker_override" ]]; then
    COMFY_ACCOUNT="$(tr -cd 'A-Za-z0-9_.-' < "$marker_override")"
  fi
  if [[ -z "$COMFY_ACCOUNT" || "$COMFY_ACCOUNT" == "auto" ]]; then
    if [[ -d /content/drive/MyDrive ]]; then
      if [[ ! -s "$marker_home" ]]; then
        local rnd
        rnd="$(head -c 3 /dev/urandom 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n' || true)"
        [[ -n "$rnd" ]] && printf 'acc_%s\n' "$rnd" > "$marker_home" 2>/dev/null || true
      fi
      [[ -s "$marker_home" ]] && COMFY_ACCOUNT="$(tr -cd 'A-Za-z0-9_.-' < "$marker_home")"
    fi
    [[ -z "$COMFY_ACCOUNT" || "$COMFY_ACCOUNT" == "auto" ]] && COMFY_ACCOUNT="default"
  fi
  COMFY_ACCOUNT="$(printf '%s' "$COMFY_ACCOUNT" | tr -cd 'A-Za-z0-9_.-')"
  [[ -n "$COMFY_ACCOUNT" ]] || COMFY_ACCOUNT="default"
  export COMFY_ACCOUNT
}

ensure_dirs() {
  local dirs=(
    "$MODELS_DIR" "$OUTPUTS_DIR" "$BACKUP_DIR"
    "$MIRROR_DIR" "$BIN_DIR" "$STATE_DIR" "$SNAPSHOT_DIR" "$WHEELHOUSE"
    "$SESSION_DIR" "$USER_DIR" "$INPUT_DIR" "$LOG_DIR"
  )
  local d
  for d in "${dirs[@]}"; do
    mkdir -p "$d"
  done
  # 模型子目录按清单建好，ComfyUI 扫描空目录不会报错，但建好方便你往里丢文件
  if [[ -f "$REPO_ROOT/configs/models_manifest.json" ]]; then
    "$PY_BIN" - "$REPO_ROOT" "$MODELS_DIR" <<'PY' || true
import glob, json, os, sys
repo, root = sys.argv[1], sys.argv[2]
dirs = []
try:
    dirs += json.load(open(os.path.join(repo, "configs", "models_manifest.json"), encoding="utf-8")).get("model_dirs", [])
except Exception:
    pass
# 项目自己的 model_dirs 也建上（新项目可能用到新的模型类别目录）
for path in glob.glob(os.path.join(repo, "configs", "projects", "*.json")):
    try:
        dirs += json.load(open(path, encoding="utf-8")).get("model_dirs", []) or []
    except Exception:
        pass
for rel in dict.fromkeys(dirs):
    os.makedirs(os.path.join(root, rel), exist_ok=True)
PY
  fi
}

# ---------- 版本清单 ----------
# 输出：name<TAB>url<TAB>ref（ref 为空 = 默认分支）
read_repos() {
  # tr -d '\r'：Windows 上 Python 的 print 会输出 \r\n，带进 ref 会让 git checkout 失败
  "$PY_BIN" - "$REPO_ROOT/configs/version.json" "$REPO_ROOT/configs/version.lock.json" <<'PY' | tr -d '\r'
import json, os, sys

cfg = json.load(open(sys.argv[1], encoding="utf-8"))
lock_path = sys.argv[2]
resolved = {}
if os.path.exists(lock_path):
    resolved = json.load(open(lock_path, encoding="utf-8")).get("resolved", {})

repos = [dict(cfg["comfyui"], name=cfg["comfyui"].get("name", "ComfyUI"))]
repos += list(cfg.get("custom_nodes", []))
for r in repos:
    ref = resolved.get(r["name"]) or r.get("ref", "")
    print("\t".join([r["name"], r["url"], ref]))
PY
}

# 读取 version.json 的 _skip_install_py 列表（换行输出）
read_skip_install_py() {
  "$PY_BIN" - "$REPO_ROOT/configs/version.json" <<'PY' | tr -d '\r'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
for n in cfg.get("_skip_install_py", []):
    print(n)
PY
}

# 读取 version.json 里某个仓库的 sparse_exclude（每行一个目录名）。
# 用途：像 RES4LYF 这种仓库自带 200MB+ 的 example_workflows/workflows 图片，
# 但运行只要几 MB 的 .py —— 浅取时用 partial clone + sparse-checkout 跳过这些目录。
repo_sparse_exclude() {
  "$PY_BIN" - "$REPO_ROOT/configs/version.json" "$1" <<'PY' | tr -d '\r'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
name = sys.argv[2]
for r in [cfg.get("comfyui", {})] + list(cfg.get("custom_nodes", [])):
    if r.get("name") == name:
        for p in r.get("sparse_exclude", []) or []:
            print(p)
        break
PY
}

manifest_hash() {
  {
    cat "$REPO_ROOT/configs/version.json"
    [[ -f "$REPO_ROOT/configs/version.lock.json" ]] && cat "$REPO_ROOT/configs/version.lock.json"
    cat "$REPO_ROOT/requirements/requirements-colab.txt"
    cat "$REPO_ROOT/scripts/install_dependencies.sh"
    cat "$REPO_ROOT/scripts/lib/common.sh"
  } | sha256sum | cut -d' ' -f1
}

state_is_current() {
  local want="$1" file="$VENV_DIR/.deps.sha256"
  [[ -f "$file" ]] || return 1
  [[ "$(cat "$file")" == "$want" ]]
}

# 只反映“代码版本”（version.json + version.lock.json）的指纹，用于判断快照是否过期
version_sig() {
  {
    cat "$REPO_ROOT/configs/version.json"
    [[ -f "$REPO_ROOT/configs/version.lock.json" ]] && cat "$REPO_ROOT/configs/version.lock.json"
  } | sha256sum | cut -d' ' -f1
}

# ---------- 工具链 ----------
# 创建继承系统包的 venv。两个 Colab 坑都绕开了：
#   1) Python 3.13 里 ensurepip 可能失败 -> 用 --without-pip 建 venv
#   2) --system-site-packages 在 Colab 上不一定把 dist-packages 带进来（torch/pip 都在那）
#      -> 把系统 torch/pip/numpy 所在目录显式写进 venv 的 .pth
# 用法：make_venv <venv_dir>，成功时 stdout 输出 venv 的 python 路径
make_venv() {
  local dir="$1"
  rm -rf "$dir"
  "$PY_BIN" -m venv --system-site-packages --without-pip "$dir" >/dev/null 2>&1 || true
  local vpy="$dir/bin/python"
  [[ -x "$vpy" ]] || vpy="$dir/Scripts/python.exe"
  if [[ ! -x "$vpy" ]]; then
    rm -rf "$dir"
    "$PY_BIN" -m venv --system-site-packages "$dir" || return 1
    vpy="$dir/bin/python"
    [[ -x "$vpy" ]] || vpy="$dir/Scripts/python.exe"
  fi
  [[ -x "$vpy" ]] || return 1

  local sp
  sp="$("$vpy" -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])' 2>/dev/null || true)"
  if [[ -n "$sp" ]]; then
    mkdir -p "$sp"
    "$PY_BIN" - "$sp/_system_site.pth" <<'PY' >/dev/null 2>&1 || true
import os, site, sys
paths = []
try:
    paths += list(site.getsitepackages())
except Exception:
    pass
try:
    paths.append(site.getusersitepackages())
except Exception:
    pass
# 直接按模块定位目录，最稳（Colab 的 torch/pip 在 dist-packages）
for m in ("torch", "pip", "numpy"):
    try:
        mod = __import__(m)
        paths.append(os.path.dirname(os.path.dirname(os.path.abspath(mod.__file__))))
    except Exception:
        pass
seen = []
for p in paths:
    if p and os.path.isdir(p) and p not in seen:
        seen.append(p)
open(sys.argv[1], "w", encoding="utf-8").write("\n".join(seen) + "\n")
PY
  fi

  "$vpy" -m pip --version >/dev/null 2>&1 || return 1
  "$vpy" -c "import torch" >/dev/null 2>&1 || return 1
  printf '%s' "$vpy"
}

# 检查已有 venv 是否可用（能调 pip 且能 import torch）
venv_ok() {
  local vpy="$1"
  [[ -x "$vpy" ]] || return 1
  "$vpy" -m pip --version >/dev/null 2>&1 || return 1
  "$vpy" -c "import torch" >/dev/null 2>&1 || return 1
  return 0
}

# 注意：这里刻意不用 uv 做安装器。实测 uv 0.14 在 venv --system-site-packages 下
# 看不见系统 site-packages 里的 torch/numpy，会把 torch 2.16 CPU 版装进 venv，
# 直接覆盖掉 Colab 的 CUDA torch。pip 会正确识别“系统已安装”，因此固定用 venv 里的 pip。
pip_install() {
  # 用法：pip_install <venv_python> <args...>
  local vpy="$1"; shift
  "$vpy" -m pip install --disable-pip-version-check "$@"
}

# 当前 venv 里的 pip 缓存目录（wheelhouse 落地用）
pip_cache_dir() {
  printf '%s' "${PIP_CACHE_DIR:-/content/.cache/pip}"
}

pip_index_args() {
  if [[ -n "$PIP_INDEX_URL" ]]; then
    printf '%s\n' "--index-url" "$PIP_INDEX_URL"
  fi
  if [[ -n "$PIP_EXTRA_INDEX_URL" ]]; then
    printf '%s\n' "--extra-index-url" "$PIP_EXTRA_INDEX_URL"
  fi
}

# 同步一个目录：若 $1 是 git 仓库则 fetch + reset --hard 到 $3；否则 clone
# 用法：sync_git_repo <dir> <url> <ref>
sync_git_repo() {
  local dir="$1" url="$2" ref="$3"
  local label; label="$(basename "$dir")"
  local git_dir="$dir/.git"
  if [[ -d "$git_dir" ]]; then
    git -C "$dir" remote set-url origin "$url"
    if ! git -C "$dir" fetch --depth 1 origin ${ref:-HEAD} >/dev/null 2>&1; then
      warn "$label: fetch 失败，尝试拉取完整历史"
      git -C "$dir" fetch --tags --force origin >/dev/null 2>&1 || die "$label: git fetch 失败：$url"
    fi
    if [[ -n "$ref" ]]; then
      git -C "$dir" checkout --force --detach "$ref" >/dev/null 2>&1 \
        || git -C "$dir" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 \
        || die "$label: 无法 checkout $ref"
    else
      git -C "$dir" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 || die "$label: 无法 checkout FETCH_HEAD"
    fi
  else
    mkdir -p "$(dirname "$dir")"
    rm -rf "$dir"
    if [[ -n "$ref" ]]; then
      git clone --depth 1 --branch "$ref" "$url" "$dir" >/dev/null 2>&1 \
        || { git clone "$url" "$dir" >/dev/null 2>&1 && git -C "$dir" checkout --force "$ref" >/dev/null 2>&1; } \
        || die "$label: git clone 失败：$url"
    else
      git clone --depth 1 "$url" "$dir" >/dev/null 2>&1 || die "$label: git clone 失败：$url"
    fi
  fi

  if [[ "$INSTALL_GIT_SUBMODULES" == "1" && -f "$dir/.gitmodules" ]]; then
    git -C "$dir" submodule update --init --recursive --depth 1 >/dev/null 2>&1 \
      || warn "$label: submodule 更新失败（不影响主功能，可忽略）"
  fi
}

# ---------- 会话标记（防止两个账号同时写同一份共享目录）----------
mark_session() {
  mkdir -p "$SESSION_DIR"
  date -Iseconds > "$SESSION_DIR/$COMFY_ACCOUNT.started"
  local f other
  for f in "$SESSION_DIR"/*.started; do
    [[ -e "$f" ]] || continue
    other="$(basename "$f" .started)"
    [[ "$other" == "$COMFY_ACCOUNT" ]] && continue
    if [[ -n "$(find "$f" -mmin -720 2>/dev/null)" ]]; then
      warn "账号 $other 在 12 小时内启动过会话；如果它还在跑，两个会话会共用 custom_nodes，可能互相覆盖缓存"
    fi
  done
}
