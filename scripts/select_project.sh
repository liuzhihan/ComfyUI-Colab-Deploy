#!/usr/bin/env bash
# 交互式选择项目：列出 configs/projects/*.json，等用户输入编号后，
# 只下载/加载所选项目的模型（切走旧项目的模型默认删除，见 MODEL_STORE_KEEP）。
#
# 用法：
#   bash scripts/select_project.sh          # 列出项目并等待输入
#   bash scripts/select_project.sh <id>     # 直接按项目 id 选择（脚本化场景）
#   bash scripts/select_project.sh --list   # 只列出，不选择
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "用法：bash scripts/select_project.sh [<项目id>] [--list]"
  echo "  （不带参数时列出项目并等待输入编号；必须输入编号才会继续）"
  exit 0
fi

# `!bash ...` / 管道等非交互 stdin 里 input() 会立即 EOF；此时不要静默走默认，
# 否则用户看起来像“没选就自动选了默认”。要求显式传项目 id，或改用 Python 单元格交互选择。
if [[ -z "${1:-}" && ! -t 0 ]]; then
  die "select_project.sh 需要在交互终端里运行（Colab 请用 Python 单元格里的 input()，或直接传项目 id：bash scripts/select_project.sh <id>）"
fi

# 注意：这里必须调用独立 .py 文件，不能用 `python - <<'PY'` heredoc。
# heredoc 会把 stdin 占成脚本内容，Python 的 input() 读不到用户输入，直接 EOF。
"$PY_BIN" "$SCRIPT_DIR/lib/select_project.py" "$REPO_ROOT" "${1:-}"
