#!/usr/bin/env bash
# 创建/复用 Colab 本地 venv，安装 ComfyUI 与 custom_nodes 依赖。
# 原则：
#   - venv 用 --system-site-packages 继承 Colab 预装的 torch/torchvision/numpy，不重装
#   - 过滤 requirements 里的 torch/torchvision/torchaudio/numpy/triton/nvidia-*
#   - opencv-python -> opencv-python-headless
#   - 跨文件按包名去重，保留第一次出现的版本约束
#   - 成功后在 venv 内写状态指纹；只对当前 Colab 实例的 venv 跳过安装
#   - 依赖装进 /content/venv，不往 Drive 写十万个小文件；wheel 缓存同步到 Drive 的 wheelhouse
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "用法：bash scripts/install_dependencies.sh [--force]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs

WANT_HASH="$(manifest_hash)"
STATE_WAS_CURRENT=0
state_is_current "$WANT_HASH" && STATE_WAS_CURRENT=1

if [[ "$FORCE" != "1" ]] && state_is_current "$WANT_HASH" && [[ -x "$VENV_DIR/bin/python" || -x "$VENV_DIR/Scripts/python.exe" ]] && [[ -f "$COMFY_HOME/main.py" ]]; then
  ok "依赖已是当前清单（$WANT_HASH），跳过安装。需要重装用 --force"
  exit 0
fi

[[ -f "$COMFY_HOME/requirements.txt" ]] || die "找不到 $COMFY_HOME/requirements.txt，先跑 bash scripts/restore.sh"

require_cmd git

# ---------- 1) venv ----------
VPY="$VENV_DIR/bin/python"
# Windows 测试环境里 venv 是 Scripts/python.exe；Linux/Colab 是 bin/python
if [[ ! -x "$VPY" && -x "$VENV_DIR/Scripts/python.exe" ]]; then
  VPY="$VENV_DIR/Scripts/python.exe"
fi
if ! venv_ok "$VPY"; then
  log "创建 venv：$VENV_DIR（--system-site-packages）"
  # 先走 --without-pip（Colab 的 Python 3.13 里 ensurepip 可能失败），再校验 venv 能调用 pip
  VPY="$(make_venv "$VENV_DIR")" || die "venv 创建失败：python -m venv 或 venv 内 pip 不可用"
fi

# 确认 venv 里的 torch 来自系统（没有被装进 venv）
if ! "$VPY" -c "import torch" >/dev/null 2>&1; then
  die "venv 里 import torch 失败：确认 Colab 运行时选的是 GPU，且 /content/venv 是 --system-site-packages 建的"
fi
log "venv Python：$("$VPY" --version 2>&1)；torch $("$VPY" -c 'import torch; print(torch.__version__, "cuda=" + str(torch.cuda.is_available()))')"

# 说明：不使用 uv 安装依赖。uv 0.14 在 --system-site-packages 的 venv 里看不到系统
# torch/numpy，会把 torch 2.16.0+cpu 装进 venv 覆盖 Colab 的 CUDA torch（实测）。
# 这里固定用 venv 自带的 pip，它能正确识别系统 site-packages 里已满足的包。

# ---------- 3) 收集并过滤 requirements ----------
REQ_OUT="$VENV_DIR/.reqs"
rm -rf "$REQ_OUT"
mkdir -p "$REQ_OUT"
"$PY_BIN" "$SCRIPT_DIR/lib/req_tool.py" collect "$COMFY_HOME" "$REPO_ROOT" "$REQ_OUT" \
  || die "requirements 收集失败"
if [[ -s "$REQ_OUT/report.txt" ]]; then
  log "requirements 过滤/替换/去重明细（前 20 行，完整见 $REQ_OUT/report.txt）："
  head -n 20 "$REQ_OUT/report.txt"
fi

# 把 wheelhouse 的目录喂给 pip/uv 作为 --find-links（只读复用 Drive 上已有的 wheel）
FIND_LINKS_ARGS=()
if [[ "$WHEELHOUSE_PULL" == "1" && -d "$WHEELHOUSE" ]]; then
  FIND_LINKS_ARGS+=(--find-links "$WHEELHOUSE")
fi

# 索引参数
INDEX_ARGS=()
while IFS= read -r line; do [[ -n "$line" ]] && INDEX_ARGS+=("$line"); done < <(pip_index_args)

# 统一环境变量
export PIP_CACHE_DIR="${PIP_CACHE_DIR:-/content/.cache/pip}"
export HF_HUB_DISABLE_TELEMETRY=1
export PIP_DISABLE_PIP_VERSION_CHECK=1

install_file() {
  local label="$1" file="$2"
  [[ -s "$file" ]] || { log "跳过 $label（无需求）"; return 0; }
  local n; n="$(grep -cve '^\s*$' "$file" || true)"
  log "安装 $label（$n 个包）..."
  local logfile="$LOG_DIR/install-$(printf '%s' "$label" | tr '/ :' '___').log"
  local rc=0
  pip_install "$VPY" "${INDEX_ARGS[@]}" "${FIND_LINKS_ARGS[@]}" -r "$file" >"$logfile" 2>&1 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    ok "$label 安装完成"
  else
    warn "$label 安装失败，见 $logfile"
    tail -n 30 "$logfile" >&2 || true
    die "$label 依赖安装失败：$file"
  fi
}

# ---------- 4) 基础依赖：ComfyUI 自身 + requirements-colab.txt ----------
install_file "ComfyUI" "$REQ_OUT/base.txt"
install_file "requirements-colab" "$REQ_OUT/extra.txt"

# ---------- 5) custom_nodes 依赖（按文件名排序，跨文件去重已在 req_tool 完成） ----------
for f in "$REQ_OUT"/nodes/*.txt; do
  [[ -e "$f" ]] || continue
  name="$(basename "$f" .txt)"
  install_file "node:$name" "$f"
done

# ---------- 6) 可选：执行节点 install.py ----------
# 默认不跑（Impact-Pack 的 install.py 会下载 375MB SAM 并删掉自带的 subpack 目录）。
if [[ "$RUN_INSTALL_PY" == "1" ]]; then
  log "RUN_INSTALL_PY=1：执行 custom_nodes 的 install.py（失败只告警）"
  SKIP_LIST=",$(printf '%s,' "$SKIP_INSTALL_PY")$(read_skip_install_py | tr '\n' ',')"
  for d in "$COMFY_HOME"/custom_nodes/*/; do
    [[ -f "${d}install.py" ]] || continue
    n="$(basename "$d")"
    if [[ "$SKIP_LIST" == *",$n,"* ]]; then
      log "跳过 $n/install.py（SKIP_INSTALL_PY）"
      continue
    fi
    log "运行 $n/install.py ..."
    ( cd "$d" && COMFYUI_PATH="$COMFY_HOME" COMFYUI_MODEL_PATH="$MODELS_DIR" "$VPY" install.py ) \
      >>"$LOG_DIR/install-py-$n.log" 2>&1 || warn "$n/install.py 失败（可忽略），见 $LOG_DIR/install-py-$n.log"
  done
fi

# ---------- 7) 依赖自检 ----------
log "校验关键 import ..."
if ! "$VPY" - <<'PY' >"$LOG_DIR/import-check.log" 2>&1
import importlib, sys
mods = ["torch", "torchvision", "numpy", "aiohttp", "safetensors", "PIL", "transformers", "einops", "yaml", "cv2"]
bad = []
for m in mods:
    try:
        importlib.import_module(m)
    except Exception as e:
        bad.append("%s: %s" % (m, e))
if bad:
    print("\n".join(bad), file=sys.stderr)
    sys.exit(1)
print("torch=%s numpy=%s cuda=%s" % (importlib.import_module("torch").__version__,
      importlib.import_module("numpy").__version__,
      importlib.import_module("torch").cuda.is_available()))
PY
then
  tail -n 40 "$LOG_DIR/import-check.log" >&2 || true
  die "关键依赖 import 失败，详见 $LOG_DIR/import-check.log"
fi
cat "$LOG_DIR/import-check.log"
ok "关键依赖 import 通过"

# ---------- 8) 把 venv 里新增的 wheel 复制到 Drive wheelhouse ----------
if [[ "$WHEELHOUSE_SYNC" == "1" && "$STATE_WAS_CURRENT" == "1" && "$FORCE" != "1" ]]; then
  ok "Drive 上已有当前清单的 wheelhouse 状态（$WANT_HASH），跳过 wheel 同步"
elif [[ "$WHEELHOUSE_SYNC" == "1" ]]; then
  # pip 的 HTTP 缓存不保留 .whl 文件名，不能直接喂给 --find-links。
  # 改用“从安装日志里抽出 包==版本，按已装版本用 pip download --no-deps”落盘；
  # 已经装进 venv 的包从日志里逐行解析，只下 wheel（不重装），失败不致命。
  log "同步 wheel 到 $WHEELHOUSE（按安装日志回放 pip download，较慢，可设 WHEELHOUSE_SYNC=0 关闭）..."
  copied=0
  : > "$WHEELHOUSE/.download.log"
  for lf in "$LOG_DIR"/install-*.log; do
    [[ -f "$lf" ]] || continue
    # 只取 “Successfully installed a-1.0 b-2.0 ...” 这一行里的 包==版本 列表
    pkgs="$(grep -E '^Successfully installed ' "$lf" | tail -n1 | sed 's/^Successfully installed //' || true)"
    [[ -n "$pkgs" ]] || continue
    for spec in $pkgs; do
      case "$spec" in
        torch-*|torchvision-*|torchaudio-*|numpy-*|triton-*|nvidia-*|flash_attn-*|xformers-*) continue ;;
      esac
      # spec 形如 name-1.2.3；拆成 name==version
      name="${spec%-*}"
      ver="${spec##*-}"
      whl_guess="$(ls "$WHEELHOUSE" 2>/dev/null | grep -iE "^$(printf '%s' "$name" | tr '-' '_' | tr 'A-Z' 'a-z')-$(printf '%s' "$ver" | tr '-' '_')" | head -n1 || true)"
      [[ -n "$whl_guess" ]] && continue
      "$VPY" -m pip download --no-deps --disable-pip-version-check "${INDEX_ARGS[@]}" -d "$WHEELHOUSE" "${name}==${ver}" >>"$WHEELHOUSE/.download.log" 2>&1 \
        && copied=$((copied+1)) || true
    done
  done
  ok "wheelhouse 新增 $copied 个 wheel（目录：$WHEELHOUSE；失败明细：$WHEELHOUSE/.download.log）"
fi

# ---------- 9) 记录成功状态 ----------
# 跳过安装必须依赖 venv 的本地指纹：Drive 上的状态会被多个账号共享，
# 不能证明当前实例的 /content/venv 已装过同一组依赖。
printf '%s\n' "$WANT_HASH" > "$VENV_DIR/.deps.sha256"
printf '%s\n' "$WANT_HASH" > "$STATE_DIR/manifest.sha256"
date -Iseconds > "$STATE_DIR/installed_at"
"$VPY" -c 'import torch; print("torch", torch.__version__, "cuda", torch.cuda.is_available())' > "$STATE_DIR/env.info" 2>&1 || true
ok "依赖安装完成并已记录状态：$VENV_DIR/.deps.sha256"
