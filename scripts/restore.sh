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

# 已从部署清单移除的节点。无论从旧快照还是已有 /content 恢复，都清掉残留。
remove_retired_nodes() {
  local removed=0
  if [[ -d "$COMFY_HOME/custom_nodes/ComfyUI-LG_HotReload" ]]; then
    rm -rf -- "$COMFY_HOME/custom_nodes/ComfyUI-LG_HotReload"
    removed=1
  fi
  if [[ -d "$COMFY_HOME/custom_nodes/ComfyUI-LG_HotReload.disabled" ]]; then
    rm -rf -- "$COMFY_HOME/custom_nodes/ComfyUI-LG_HotReload.disabled"
    removed=1
  fi
  # 注意：不要写成 `[[ ... ]] && ok ...`。本脚本是 set -e，
  # 当没有旧节点可清（removed=0）时这行返回 1，会让整个 restore 静默退出。
  if [[ "$removed" == "1" ]]; then
    ok "已清理废弃节点：ComfyUI-LG_HotReload"
  fi
}

patch_t8_for_t4() {
  local nodes_py="$COMFY_HOME/custom_nodes/Comfyui-Qwen-Image-2.1-BlockCache-T8/nodes.py"
  [[ -f "$nodes_py" ]] || return 0
  "$PY_BIN" "$SCRIPT_DIR/lib/patch_t8_t4.py" "$nodes_py" \
    || die "Qwen T8 插件 T4 兼容补丁失败"
  ok "已确保 Qwen T8 Sage 节点在 T4 上安全直通"
}

# 本仓库自带的节点（不在上游清单里，所以不走 version.json）：
# 项目选择器 —— 界面里切项目，模型跟着换。
install_project_selector() {
  local src="$REPO_ROOT/nodes/comfyui-project-loader"
  local dst="$COMFY_HOME/custom_nodes/comfyui-project-loader"
  [[ -d "$src" ]] || return 0
  mkdir -p "$dst"
  rm -rf "$dst/web"
  cp -r "$src/." "$dst/" || die "项目选择器节点安装失败"
  printf '%s\n' "$REPO_ROOT" > "$dst/deploy_repo.txt"
  ok "已安装项目选择器节点：comfyui-project-loader"
}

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
  remove_retired_nodes
  patch_t8_for_t4
  install_project_selector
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
  # 该仓库在 version.json 里声明了 sparse_exclude：跳过 example_workflows/workflows 这类大目录
  local sparse_list=()
  if [[ -n "$(repo_sparse_exclude "$name" 2>/dev/null || true)" ]]; then
    while IFS= read -r _sp; do [[ -n "$_sp" ]] && sparse_list+=("$_sp"); done < <(repo_sparse_exclude "$name")
  fi
  # 带 token 的 URL 不能直接用作 key，mirror 只对 https://github.com 的公开 URL 生效
  if [[ "$url" == https://github.com/* ]]; then
    local mirror; mirror="$(use_mirror "$url" "$dest")"
    if [[ -n "$mirror" ]]; then
      src="$mirror"
    fi
  fi
  if [[ -d "$dest/.git" ]]; then
    git -C "$dest" remote set-url origin "$url"
    # 已存在目录：如果该仓库声明了 sparse_exclude，继续用 partial clone 拉取，避免把大目录重新拉下来
    local _fetch_filter=()
    if [[ "${#sparse_list[@]}" -gt 0 ]]; then
      _fetch_filter=(--filter=blob:none)
      if ! git -C "$dest" config core.sparseCheckout >/dev/null 2>&1; then
        git -C "$dest" sparse-checkout init --no-cone >/dev/null 2>&1 || true
        {
          printf '/*\n'
          local _sp2
          for _sp2 in "${sparse_list[@]}"; do printf '!/%s/\n' "$_sp2"; done
        } > "$dest/.git/info/sparse-checkout"
      fi
    fi
    if [[ -n "$ref" ]]; then
      git -C "$dest" fetch --depth 1 "${_fetch_filter[@]}" origin "$ref" >/dev/null 2>&1 \
        || git -C "$dest" fetch --tags --force origin >/dev/null 2>&1 \
        || die "$name: git fetch 失败：$url"
      git -C "$dest" checkout --force --detach "$ref" >/dev/null 2>&1 \
        || git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 \
        || die "$name: 无法 checkout $ref"
    else
      git -C "$dest" fetch --depth 1 "${_fetch_filter[@]}" origin HEAD >/dev/null 2>&1 \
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
      local fetch_ok=0
      if [[ "${#sparse_list[@]}" -gt 0 ]]; then
        # partial clone + sparse-checkout：只拉 .py，不拉 example_workflows/workflows
        if git -C "$dest" fetch --depth 1 --filter=blob:none origin "$ref" >/dev/null 2>&1; then
          git -C "$dest" sparse-checkout init --no-cone >/dev/null 2>&1 || true
          {
            printf '/*\n'
            local _sp
            for _sp in "${sparse_list[@]}"; do printf '!/%s/\n' "$_sp"; done
          } > "$dest/.git/info/sparse-checkout"
          git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 && fetch_ok=1
        fi
        if [[ "$fetch_ok" != "1" ]]; then
          # 老 git 不支持 partial clone 时回退普通浅取（会多拉大目录，但能用）
          rm -rf "$dest"
          mkdir -p "$dest"
          git -C "$dest" init -q
          git -C "$dest" remote add origin "$src"
          if git -C "$dest" fetch --depth 1 origin "$ref" >/dev/null 2>&1; then
            git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 && fetch_ok=1
          fi
        fi
      else
        if git -C "$dest" fetch --depth 1 origin "$ref" >/dev/null 2>&1; then
          git -C "$dest" checkout --force --detach FETCH_HEAD >/dev/null 2>&1 && fetch_ok=1
        fi
      fi
      if [[ "$fetch_ok" == "1" ]]; then
        :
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

remove_retired_nodes
patch_t8_for_t4
install_project_selector

# custom_nodes 里如果存在旧版残留目录（不在清单里的），保留不动，避免误删用户自己装的节点
ok "代码恢复完成：$COMFY_HOME"
