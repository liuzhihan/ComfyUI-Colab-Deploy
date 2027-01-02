#!/usr/bin/env bash
# 按 configs/models_manifest.json 把缺失的模型下载到 Models/ 目录，并校验 sha256（填了才校验）。
#
# 用法：
#   bash scripts/sync_models.sh                  # 下载清单里的全部模型
#   bash scripts/sync_models.sh --project <id>   # 只下载某个项目用到的模型
#   bash scripts/sync_models.sh --dry-run        # 只打印计划
#   bash scripts/sync_models.sh --verify         # 只校验已有文件
#
# 默认（MODEL_STORE_KEEP=0）模型仓库不保留旧项目缓存；设 MODEL_STORE_KEEP=1 时，
# 切到模型仓库里的文件 --project 会直接搬回来，不重新下载。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

MODE="download"
PROJECT=""
# 注意：用 while + shift 手动步进；`for arg in "$@"` 的 shift 不影响已经展开的列表，
# 会把 `--project <id>` 的 <id> 误判成未知参数。
while [[ $# -gt 0 ]]; do
  arg="$1"
  case "$arg" in
    --dry-run) MODE="dry"; shift ;;
    --verify) MODE="verify"; shift ;;
    --project)
      PROJECT="${2:-}"
      [[ -n "$PROJECT" ]] || die "--project 后面要跟项目 id"
      shift 2 ;;
    --project=*)
      PROJECT="${arg#--project=}"
      [[ -n "$PROJECT" ]] || die "--project 后面要跟项目 id"
      shift ;;
    -h|--help)
      echo "用法：bash scripts/sync_models.sh [--dry-run|--verify] [--project <id>]"
      exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs
require_cmd curl

export MODELS_DIR MODEL_STORE_DIR PROJECT_STATE_DIR

MANIFEST="$REPO_ROOT/configs/models_manifest.json"
if [[ -n "$PROJECT" ]]; then
  MANIFEST="$PROJECT_STATE_DIR/manifest-$PROJECT.json"
  "$PY_BIN" "$SCRIPT_DIR/lib/projects.py" emit "$PROJECT" --out "$MANIFEST" >/dev/null \
    || die "项目 $PROJECT 不存在"
  log "只同步项目 $PROJECT 的模型"
fi

SYNC_ARGS=(
  --manifest "$MANIFEST"
  --root "$MODELS_DIR"
  --mode "$MODE"
  --hf-endpoint "$HF_ENDPOINT"
)
if [[ "${MODEL_STORE_KEEP:-0}" == "1" ]]; then
  SYNC_ARGS+=(--store "$MODEL_STORE_DIR" --project "$PROJECT")
fi
"$PY_BIN" "$SCRIPT_DIR/lib/modelsync.py" "${SYNC_ARGS[@]}"
