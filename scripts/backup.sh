#!/usr/bin/env bash
# 把“小文件、难重建”的东西打包到 Drive 的 Backup/：
#   - 工作流 JSON（从 ComfyUI 的 user/default/workflows 与各账号 user 目录）
#   - custom_nodes 的配置文件（*.json / *.yaml / *.yml / *.ini / *.toml，排除巨大数据）
#   - version.lock.json、notebook、scripts、configs、requirements
# 不备份：模型、venv、wheelhouse、输出视频（这些已经在 Drive 上，或在别处）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs

require_cmd tar
require_cmd git

STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$BACKUP_DIR/backup-$STAMP.tar.gz"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
STAGE="$TMP/stage"
mkdir -p "$STAGE"

# 1) 仓库自身（排除 .git 与本地临时）
log "打包仓库配置与脚本 ..."
mkdir -p "$STAGE/repo"
tar -C "$REPO_ROOT" \
  --exclude='./.git' --exclude='./scratch' --exclude='./tmp' --exclude='__pycache__' \
  -cf - . | tar -C "$STAGE/repo" -xf -

# 2) 工作流 JSON（仓库里可能放了工作流；ComfyUI user 目录在 Drive Accounts/*/user）
log "打包工作流与节点配置 ..."
mkdir -p "$STAGE/workflows"
find "$REPO_ROOT" -maxdepth 3 -type f -name '*.json' \
  ! -path '*/.git/*' ! -path '*/configs/*' ! -path '*/scratch/*' \
  -exec cp --parents {} "$STAGE/workflows/" \; 2>/dev/null || true

if [[ -d "$MASTER_DIR/Accounts" ]]; then
  while IFS= read -r -d '' f; do
    rel="${f#"$MASTER_DIR/Accounts/"}"
    mkdir -p "$STAGE/accounts/$(dirname "$rel")"
    cp -f "$f" "$STAGE/accounts/$rel"
  # 排除 Prompt Assistant 的用户配置：user/default/prompt-assistant/config/config.json
  # 里存着大模型 API Key（明文），不能进 Drive/Backup 共享包。
  done < <(find "$MASTER_DIR/Accounts" -type f \( -name '*.json' -o -name '*.yaml' -o -name '*.yml' -o -name '*.ini' -o -name '*.toml' \) \
    ! -path '*/prompt-assistant/*' -size -20M -print0 2>/dev/null || true)
fi

# 3) 各 custom_node 的小配置文件（例如 Easy-Use 的 config.yaml、Impact 的 config）
if [[ -d "$COMFY_HOME/custom_nodes" ]]; then
  while IFS= read -r -d '' f; do
    rel="${f#"$COMFY_HOME/custom_nodes/"}"
    mkdir -p "$STAGE/nodes/$(dirname "$rel")"
    cp -f "$f" "$STAGE/nodes/$rel"
  done < <(find "$COMFY_HOME/custom_nodes" -maxdepth 2 -type f \( -name 'config.yaml' -o -name 'config.json' -o -name '*.ini' \) -size -2M -print0 2>/dev/null || true)
fi

# 4) 打包
tar -C "$STAGE" -czf "$OUT" .
ok "备份完成：$OUT（$(du -h "$OUT" | cut -f1)）"

# 5) 清理超过 N 天的旧备份
if [[ "$SNAPSHOT_MAX_AGE_DAYS" =~ ^[0-9]+$ && "$SNAPSHOT_MAX_AGE_DAYS" -gt 0 ]]; then
  find "$BACKUP_DIR" -maxdepth 1 -type f -name 'backup-*.tar.gz' -mtime +"$((SNAPSHOT_MAX_AGE_DAYS - 1))" -print -delete 2>/dev/null || true
fi
