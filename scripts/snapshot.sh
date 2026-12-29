#!/usr/bin/env bash
# 运行时快照：把“装好依赖后的 ComfyUI + custom_nodes”打包到 Drive 的 Runtime/snapshots/<runtime>/。
# 其它账号新会话可以 restore --from-snapshot 直接解压到 /content，跳过 git clone 和 pip install。
# 快照只含代码与编译产物，不含模型、不含 /content/venv（torch 由系统提供，venv 很小可重装）。
# 用法：
#   bash scripts/snapshot.sh            # 创建快照并保留最近 3 份
#   bash scripts/snapshot.sh --list     # 列出快照
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs

KEEP="${SNAPSHOT_KEEP:-3}"

if [[ "${1:-}" == "--list" ]]; then
  ls -lh "$SNAPSHOT_DIR" 2>/dev/null || echo "（没有快照）"
  exit 0
fi

require_cmd tar
[[ -d "$COMFY_HOME" ]] || die "找不到 $COMFY_HOME，先跑 bootstrap"
[[ -x "$VENV_DIR/bin/python" || -x "$VENV_DIR/Scripts/python.exe" ]] || die "找不到 venv，先跑 install_dependencies.sh"

STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$SNAPSHOT_DIR/comfy-$STAMP.tar.gz"
HASH="$(cat "$STATE_DIR/manifest.sha256" 2>/dev/null || echo unknown)"

log "打包快照：$OUT（runtime=$RUNTIME_ID）"
# 快照只含 ComfyUI 代码（不含 .git / 临时目录 / 账号数据），venv 重装很快不打包。
# COMFY_HOME 的父目录当作 tar 根，这样解压到 COMFY_HOME 的父目录即可。
COMFY_PARENT="$(dirname "$COMFY_HOME")"
COMFY_BASE="$(basename "$COMFY_HOME")"
tar -C "$COMFY_PARENT" -czf "$OUT" \
  --exclude='ComfyUI/.git' \
  --exclude="$COMFY_BASE/.git" \
  --exclude="$COMFY_BASE/temp" \
  --exclude="$COMFY_BASE/user" \
  --exclude="$COMFY_BASE/output" \
  --exclude="$COMFY_BASE/input" \
  --exclude='__pycache__' \
  --exclude='*.pyc' \
  "$COMFY_BASE" || { rm -f "$OUT"; die "快照打包失败"; }

printf '%s\n' "$HASH" > "$SNAPSHOT_DIR/latest.manifest"
printf '%s\n' "$(version_sig)" > "$SNAPSHOT_DIR/latest.version"
printf '%s\n' "$(basename "$OUT")" > "$SNAPSHOT_DIR/latest.tar"
ok "快照完成：$OUT（$(du -h "$OUT" | cut -f1)）"

# 保留最近 KEEP 份
if [[ "$KEEP" =~ ^[0-9]+$ && "$KEEP" -gt 0 ]]; then
  ls -1t "$SNAPSHOT_DIR"/comfy-*.tar.gz 2>/dev/null | tail -n +"$((KEEP + 1))" | while IFS= read -r old; do
    rm -f "$old" && log "清理旧快照：$(basename "$old")"
  done
fi
