#!/usr/bin/env bash
# 一键准备 Colab 运行环境：探测运行时 -> 找 Drive -> 建目录 -> 同步代码 -> 安装依赖
# 默认【不下载模型】：模型等用户在第 5 节选完项目后，由 projects.sh --use 按选择下载。
# 用法：bash scripts/bootstrap.sh [--force-install] [--skip-install] [--from-snapshot] [--with-models]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

FORCE_INSTALL=0
SKIP_INSTALL=0
FROM_SNAPSHOT=0
WITH_MODELS=0
for arg in "$@"; do
  case "$arg" in
    --force-install) FORCE_INSTALL=1 ;;
    --skip-install)  SKIP_INSTALL=1 ;;
    --from-snapshot) FROM_SNAPSHOT=1 ;;
    --with-models)   WITH_MODELS=1 ;;
    -h|--help) echo "用法：bash scripts/bootstrap.sh [--force-install] [--skip-install] [--from-snapshot] [--with-models]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime
resolve_master --create
setup_paths

# 安全护栏：主目录是刚新建的空目录时给出醒目提醒。
# 其它账号（B/C）如果没把主账号共享的 AI_ComfyUI_Master 加为“我的云端硬盘”快捷方式，
# resolve_master --create 会在本账号自己的 Drive 里新建一个空主目录，导致 wheelhouse/模型全部找不到。
NEW_MASTER=0
[[ -d "$MASTER_DIR/Runtime" ]] || NEW_MASTER=1
ensure_dirs
if [[ "$NEW_MASTER" == "1" ]]; then
  warn "=================================================================="
  warn "主目录 $MASTER_DIR 是刚新建的空目录（没有 Runtime/state、没有 wheelhouse）。"
  warn "如果你不是第一个部署的账号（A 已经建过 AI_ComfyUI_Master），说明你还没把"
  warn "主账号共享的 AI_ComfyUI_Master 加为“我的云端硬盘”根目录的快捷方式。"
  warn "现在按 Ctrl-C / 停止此单元格，先处理共享，再重新运行 bootstrap。"
  warn "=================================================================="
fi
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

# 4) 模型：默认不下载，等用户选项目后再按选择下载（避免首次就下默认项目、白等/白占磁盘）。
export MODELS_DIR MODEL_STORE_DIR PROJECT_STATE_DIR INPUT_DIR USER_DIR
if [[ "$WITH_MODELS" == "1" ]]; then
  PROJECT="$("$PY_BIN" "$SCRIPT_DIR/lib/projects.py" active)"
  [[ -n "$PROJECT" ]] || die "找不到项目清单（configs/projects/）"
  log "当前项目：$PROJECT"
  if [[ "${MODELS_MODE:-drive}" == "local" ]]; then
    log "MODELS_MODE=local：把项目 $PROJECT 的模型下载到 $MODELS_DIR（不占 Drive 配额；下次新会话需重新下载）"
    bash "$SCRIPT_DIR/sync_models.sh" --project "$PROJECT" \
      || warn "模型同步有失败项（见上方输出），可稍后重跑 bash scripts/sync_models.sh --project $PROJECT"
  else
    log "MODELS_MODE=drive：模型放在 $MODELS_DIR（所有账号共享），切项目时用 bash scripts/projects.sh --use <id> 补齐"
  fi
else
  log "模型尚未下载：下一步运行 bash scripts/select_project.sh 选择项目，按选择下载对应模型"
fi

log "bootstrap 完成。下一步：bash scripts/select_project.sh（选择项目并下载对应模型）"
