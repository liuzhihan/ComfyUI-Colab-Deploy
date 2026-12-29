#!/usr/bin/env bash
# 从 GitHub 恢复 ComfyUI 源码与 custom_nodes 到本地 /content/ComfyUI
# Drive 只负责模型/缓存/输出，不在这里碰。
# 用法：
#   bash scripts/restore.sh                 # 正常同步
#   bash scripts/restore.sh --from-snapshot # 优先从 Drive 快照解压（更快），没有快照则回退 git
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

FROM_SNAPSHOT=0
[[ "${1:-}" == "--from-snapshot" ]] && FROM_SNAPSHOT=1

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs

require_cmd git

# 快照恢复：Drive/Runtime/snapshots/<runtime>/latest.tar + latest.manifest
try_snapshot_restore() {
  local tar_name manifest_name want_sig got_sig
  [[ -f "$SNAPSHOT_DIR/latest.tar" && -f "$SNAPSHOT_DIR/latest.manifest" ]] || return 1
  tar_name="$(cat "$SNAPSHOT_DIR/latest.tar")"
  manifest_name="$(cat "$SNAPSHOT_DIR/latest.manifest")"
  [[ -f "$SNAPSHOT_DIR/$tar_name" ]] || return 1
  # 快照的代码版本必须与当前仓库的 version.json/lock 一致，否则回退 git 同步
  if [[ -f "$SNAPSHOT_DIR/latest.version" ]]; then
    want_sig="$(version_sig)"
    got_sig="$(cat "$SNAPSHOT_DIR/latest.version")"
    if [[ "$want_sig" != "$got_sig" ]]; then
      warn "快照代码版本（${got_sig:0:12}）与当前仓库（${want_sig:0:12}）不一致，改用 git 同步"
      return 1
    fi
  else
    warn "快照缺少版本标记，无法确认代码版本一致，改用 git 同步"
    return 1
  fi
  log "发现快照 $tar_name（创建时清单 ${manifest_name:0:12}），解压到 /content ..."
  rm -rf "$COMFY_HOME"
  mkdir -p "$(dirname "$COMFY_HOME")"
  tar -C "$(dirname "$COMFY_HOME")" -xzf "$SNAPSHOT_DIR/$tar_name" || { warn "快照解压失败，回退 git"; return 1; }
  [[ -f "$COMFY_HOME/main.py" ]] || { warn "快照里没有 main.py，回退 git"; return 1; }
  ok "已从快照恢复：$COMFY_HOME"
  return 0
}

if [[ "$FROM_SNAPSHOT" == "1" ]] && try_snapshot_restore; then
  exit 0
fi

# 用 Drive 上的 mirrors 做 git 缓存（有就加速，没有就正常 clone）
use_mirror() {
  local url="$1" dest="$2"
  local key; key="$(printf '%s' "$url" | sed 's#[/:]#_#g')"
  local mirror="$MIRROR_DIR/$key.git"
  if [[ -d "$mirror" ]]; then
    printf '%s' "$mirror"
  fi
}

sync_repo() {
  local name="$1" url="$2" ref="$3" dest="$4"
  ref="${ref//$'\r'/}"
  local src="$url"
  # 带 token 的 URL 不能直接用作 key，mirror 只对 https://github.com 的公开 URL 生效
  if [[ "$url" == https://github.com/* ]]; then
    local mirror; mirror="$(use_mirror "$url" "$dest")"
    [[ -n "$mirror" ]] && src="$mirror"
  fi
  if [[ -d "$dest/.git" ]]; then
    git -C "$dest" remote set-url origin "$url"
    if [[ -n "$ref" ]]; then
      git -C "$dest" fetch --depth 1 origin "$ref" >/dev/null 2>&1 \
        || git -C "$dest" fetch --tags --force origin >/dev/null 2>&1 \
        || die "$name: git fetch 失败：$url"
      git -C "$dest" checkout --force --detach "$ref" >/dev/null 2>&1 \
        || git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 \
        || die "$name: 无法 checkout $ref"
    else
      git -C "$dest" fetch --depth 1 origin HEAD >/dev/null 2>&1 \
        || git -C "$dest" fetch --tags --force origin >/dev/null 2>&1 \
        || die "$name: git fetch 失败：$url"
      git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 \
        || die "$name: 无法 checkout FETCH_HEAD"
    fi
  else
    mkdir -p "$(dirname "$dest")"
    rm -rf "$dest"
    if [[ -n "$ref" && "$ref" =~ ^[0-9a-fA-F]{40}$ ]]; then
      # lock 里是 commit sha：直接 init + fetch --depth 1 origin <sha>（GitHub 支持按 sha 浅取）
      # 比 `git clone --branch <sha>` 失败后回退全量 clone 快很多
      mkdir -p "$dest"
      git -C "$dest" init -q
      git -C "$dest" remote add origin "$src"
      if git -C "$dest" fetch --depth 1 origin "$ref" >/dev/null 2>&1; then
        git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 \
          || die "$name: 无法 checkout $ref"
      else
        rm -rf "$dest"
        git clone "$src" "$dest" >/dev/null 2>&1 \
          && git -C "$dest" checkout --force --detach "$ref" >/dev/null 2>&1 \
          || die "$name: git clone 失败：$src"
      fi
    elif [[ -n "$ref" ]]; then
      git clone --depth 1 --branch "$ref" "$src" "$dest" >/dev/null 2>&1 \
        || { git clone "$src" "$dest" >/dev/null 2>&1 && git -C "$dest" checkout --force --detach "$ref" >/dev/null 2>&1; } \
        || die "$name: git clone 失败：$src"
    else
      git clone --depth 1 "$src" "$dest" >/dev/null 2>&1 || die "$name: git clone 失败：$src"
    fi
    git -C "$dest" remote set-url origin "$url"
  fi
  if [[ "$INSTALL_GIT_SUBMODULES" == "1" && -f "$dest/.gitmodules" ]]; then
    git -C "$dest" submodule update --init --recursive --depth 1 >/dev/null 2>&1 \
      || warn "$name: submodule 更新失败（不影响主功能，可忽略）"
  fi
  ok "$name @ $(git -C "$dest" rev-parse --short HEAD 2>/dev/null || echo '?')"
}

log "恢复 ComfyUI 到 $COMFY_HOME"
mkdir -p "$COMFY_HOME"

while IFS=$'\t' read -r name url ref; do
  [[ -z "$name" ]] && continue
  if [[ "$name" == "ComfyUI" ]]; then
    sync_repo "$name" "$url" "$ref" "$COMFY_HOME"
  else
    sync_repo "$name" "$url" "$ref" "$COMFY_HOME/custom_nodes/$name"
  fi
done < <(read_repos)

# custom_nodes 里如果存在旧版残留目录（不在清单里的），保留不动，避免误删用户自己装的节点
ok "代码恢复完成：$COMFY_HOME"
