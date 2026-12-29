#!/usr/bin/env bash
# 一键准备 Colab 运行环境：探测运行时 -> 找 Drive -> 建目录 -> 同步代码 -> 安装依赖 -> 校验
# 用法：bash scripts/bootstrap.sh [--force-install] [--skip-install]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

FORCE_INSTALL=0
SKIP_INSTALL=0
FROM_SNAPSHOT=0
for arg in "$@"; do
  case "$arg" in
    --force-install) FORCE_INSTALL=1 ;;
    --skip-install)  SKIP_INSTALL=1 ;;
    --from-snapshot) FROM_SNAPSHOT=1 ;;
    -h|--help) echo "用法：bash scripts/bootstrap.sh [--force-install] [--skip-install] [--from-snapshot]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime
resolve_master --create
setup_paths
ensure_dirs
mark_session

log "仓库：$REPO_ROOT"
log "Drive：$MASTER_DIR"
log "运行时：$RUNTIME_ID（Python $("$PY_BIN" --version 2>&1)）"

# 1) 同步 GitHub 代码（ComfyUI + custom_nodes）
if [[ "$FROM_SNAPSHOT" == "1" ]]; then
  bash "$SCRIPT_DIR/restore.sh" --from-snapshot
else
  bash "$SCRIPT_DIR/restore.sh"
fi

# 2) 安装依赖
if [[ "$SKIP_INSTALL" == "1" ]]; then
  warn "跳过依赖安装（--skip-install）"
else
  if [[ "$FORCE_INSTALL" == "1" ]]; then
    bash "$SCRIPT_DIR/install_dependencies.sh" --force
  else
    bash "$SCRIPT_DIR/install_dependencies.sh"
  fi
fi

# 3) 生成/更新本地辅助配置（ComfyUI 的 extra_model_paths 不需要，直接用 CLI 参数）
mkdir -p "$COMFY_HOME" "$VENV_DIR" "$TEMP_DIR" "$PREVIEWS_DIR"
log "bootstrap 完成。下一步：bash scripts/launch.sh"
