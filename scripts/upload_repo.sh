#!/usr/bin/env bash
# 首次把本仓库推送到你自己的 GitHub 私有仓库（ComfyUI-Colab-Deploy）。
# 之后 Colab 笔记本只需要用同一个仓库 URL 拉代码。
# 用法：
#   GITHUB_TOKEN=ghp_xxx bash scripts/upload_repo.sh OWNER/ComfyUI-Colab-Deploy
# 或者先 export GITHUB_OWNER=你的用户名 GITHUB_TOKEN=... 再跑。
# 说明：
#   - 不传 OWNER 时尝试用 GitHub API 查 token 对应的登录名
#   - 仓库不存在则创建（private），存在则跳过创建
#   - 首次提交包含 configs/version.lock.json（如果已经生成）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime
require_cmd git

REPO_SLUG="${1:-${GITHUB_REPO:-}}"
TOKEN="${GITHUB_TOKEN:-}"
[[ -n "$TOKEN" ]] || die "需要 GITHUB_TOKEN（GitHub -> Settings -> Developer settings -> Personal access tokens，勾 repo 权限）"

if [[ -z "$REPO_SLUG" ]]; then
  OWNER="$(curl -fsSL -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" https://api.github.com/user | "$PY_BIN" -c 'import sys,json; print(json.load(sys.stdin)["login"])')" || die "无法用 token 获取 GitHub 用户名"
  REPO_SLUG="$OWNER/ComfyUI-Colab-Deploy"
fi
OWNER="${REPO_SLUG%%/*}"
REPO_NAME="${REPO_SLUG##*/}"
[[ -n "$OWNER" && -n "$REPO_NAME" && "$OWNER" != "$REPO_SLUG" ]] || die "仓库名格式应为 OWNER/REPO"

log "目标仓库：$REPO_SLUG"

# 1) 创建仓库（已存在则继续）
code="$(curl -s -o /tmp/gh_repo_check.json -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO_SLUG")"
if [[ "$code" == "404" ]]; then
  log "创建私有仓库 $REPO_SLUG ..."
  curl -fsSL -X POST -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
    https://api.github.com/user/repos \
    -d "{\"name\":\"$REPO_NAME\",\"private\":true,\"description\":\"ComfyUI Colab multi-account deploy kit\"}" >/dev/null \
    || die "创建仓库失败"
elif [[ "$code" == "200" ]]; then
  log "仓库已存在，跳过创建"
else
  cat /tmp/gh_repo_check.json >&2 || true
  die "查询仓库失败（HTTP $code）"
fi

# 2) 初始化 git 并提交
cd "$REPO_ROOT"
if [[ ! -d .git ]]; then
  git init -b main >/dev/null
fi
git config user.name "${GIT_USER_NAME:-$(git config user.name || echo Colab Deploy Bot)}"
git config user.email "${GIT_USER_EMAIL:-$(git config user.email || echo colab-deploy@users.noreply.github.com)}"

# 确保脚本可执行位
chmod +x scripts/*.sh 2>/dev/null || true

git add -A
if git diff --cached --quiet; then
  log "没有需要提交的改动"
else
  git commit -m "chore: ComfyUI Colab deploy kit" >/dev/null
fi

REMOTE_URL="https://x-access-token:${TOKEN}@github.com/${REPO_SLUG}.git"
if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "$REMOTE_URL"
else
  git remote add origin "$REMOTE_URL"
fi
git push -u origin HEAD:main || die "git push 失败"

# 避免 token 留在 .git/config 明文里（Colab 每次都会重新 clone，用不到它）
git remote set-url origin "https://github.com/${REPO_SLUG}.git"
ok "已推送：https://github.com/$REPO_SLUG"
