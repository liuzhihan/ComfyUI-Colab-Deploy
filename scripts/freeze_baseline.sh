#!/usr/bin/env bash
# 冻结当前运行环境：pip freeze + 节点清单 + 模型清单，存到 configs/baseline/<tag>/。
#
# 用法：bash scripts/freeze_baseline.sh [tag]
# 例：  bash scripts/freeze_baseline.sh v0.1.0
#
# 用途：项目一「Qwen-2.1-图像编辑」被选中的时候，用这份基线快速复原原环境。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

TAG="${1:-v0.1.0}"
load_env
detect_runtime

OUT="$REPO_ROOT/configs/baseline/$TAG"
mkdir -p "$OUT"

VPY="$VENV_DIR/bin/python"
[[ -x "$VPY" ]] || VPY="$VENV_DIR/Scripts/python.exe"

if [[ -x "$VPY" ]]; then
  log "冻结 pip 环境..."
  "$VPY" -m pip freeze --disable-pip-version-check > "$OUT/requirements.freeze.txt"
  ok "已写 $OUT/requirements.freeze.txt"
else
  warn "找不到 venv（$VPY），跳过 pip freeze"
fi

"$PY_BIN" "$REPO_ROOT/scripts/lib/freeze_baseline.py" --tag "$TAG" --out "$OUT" \
  || die "冻结节点/模型清单失败"

ok "基线已冻结：$OUT"
echo
echo "提醒：configs/baseline/ 是生成物，确认无误后再提交进 git。"
