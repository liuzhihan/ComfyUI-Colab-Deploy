#!/usr/bin/env bash
# 环境体检：GPU、Python/torch、Drive 目录、脚本、仓库 URL、模型清单。
# 用法：bash scripts/doctor.sh [--check-urls]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

CHECK_URLS=0
for arg in "$@"; do
  case "$arg" in
    --check-urls) CHECK_URLS=1 ;;
    -h|--help) echo "用法：bash scripts/doctor.sh [--check-urls]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

load_env
detect_runtime

FAILS=0
pass() { ok "$*"; }
fail() { printf '%s %s[FAIL]%s %s\n' "$(date '+%H:%M:%S')" "$_C_ERR" "$_C_RESET" "$*" >&2; FAILS=$((FAILS+1)); }

log "运行时：$RUNTIME_ID（期望 $EXPECTED_RUNTIME）"

# 1) GPU
if command -v nvidia-smi >/dev/null 2>&1; then
  if nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -n1 | grep -qi .; then
    pass "GPU：$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -n1)"
  else
    fail "nvidia-smi 无输出"
  fi
else
  warn "没有 nvidia-smi（本地测试环境可忽略；Colab 上请在 运行时 -> 更改运行时类型 选 T4 GPU）"
fi

# 2) Python / torch
if "$PY_BIN" - <<'PY'
import sys
try:
    import torch
except Exception as e:
    print("torch import 失败:", e); sys.exit(1)
print("python", sys.version.split()[0], "torch", torch.__version__, "cuda_available", torch.cuda.is_available(),
      "cuda", torch.version.cuda)
if torch.cuda.is_available():
    print("device", torch.cuda.get_device_name(0))
PY
then
  pass "Python/torch 可用"
else
  fail "Python/torch 不可用"
fi

# 3) 必需命令
for c in git curl tar sha256sum; do
  command -v "$c" >/dev/null 2>&1 && pass "命令：$c" || fail "缺少命令：$c"
done

# 4) Drive 目录（doctor 只读：不建目录。首次账号直接跑 bootstrap.sh，它会创建主目录）
HAVE_DRIVE=0
if resolve_master --soft 2>/dev/null; then
  HAVE_DRIVE=1
  pass "Drive 主目录：$MASTER_DIR"
  setup_paths
  ensure_dirs
  pass "目录已就绪：$MASTER_DIR/{Models,wheelhouse,Runtime,Outputs,Backup,Accounts}"
else
  fail "找不到 Drive 目录 $MASTER_DIRNAME：首次账号直接跑 bootstrap.sh（会自动创建）；共享账号请先在“我的云端硬盘”根目录给 $MASTER_DIRNAME 建快捷方式"
fi

# 5) 模型清单（只看当前项目：别的项目的模型本来就不该在 Models/ 里）
if [[ "$HAVE_DRIVE" == "1" && -f "$REPO_ROOT/configs/models_manifest.json" ]]; then
  "$PY_BIN" - "$REPO_ROOT" "$MODELS_DIR" <<'PY'
import json, os, sys
repo, root = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(repo, "scripts", "lib"))
try:
    import projects
    all_projects = projects.load_projects()
    active = projects.active_project_id()
    entries = projects.project_entries(all_projects[active])
    print("当前项目：%s（%s）" % (active, all_projects[active].get("name", "")))
except Exception as e:
    print("读项目清单失败（%s），退回全量清单" % e)
    active = ""
    entries = json.load(open(os.path.join(repo, "configs", "models_manifest.json"), encoding="utf-8")).get("models", [])
missing = []
for m in entries:
    p = os.path.join(root, m["target"])
    if os.path.isfile(p) and os.path.getsize(p) > 0:
        print("OK   %-55s %.1f MB" % (m["target"], os.path.getsize(p) / 1048576))
    else:
        missing.append(m["target"])
        print("MISS %-55s %s" % (m["target"], ("url=" + m["url"]) if m.get("url") else "(manifest 里没填 url)"))
print("当前项目缺失 %d / %d 个模型（首次 bootstrap 前为预期）" % (len(missing), len(entries)))
PY
elif [[ "$HAVE_DRIVE" == "0" ]]; then
  warn "跳过模型清单检查（没有 Drive 主目录）"
else
  fail "缺少 configs/models_manifest.json"
fi

# 6) version.lock.json
if [[ -f "$REPO_ROOT/configs/version.lock.json" ]]; then
  pass "存在 version.lock.json（$(grep -c '": "' "$REPO_ROOT/configs/version.lock.json" || true) 条）"
else
  warn "还没有 configs/version.lock.json：所有账号会跟随上游默认分支，可能不同步。建议跑 bash scripts/pin_versions.sh"
fi

# 7) 仓库 URL 可达性
if [[ "$CHECK_URLS" == "1" ]]; then
  log "检查仓库 URL（git ls-remote）..."
  while IFS=$'\t' read -r name url ref; do
    [[ -z "$name" ]] && continue
    if timeout 25 git ls-remote --exit-code "$url" HEAD >/dev/null 2>&1; then
      pass "URL：$name"
    else
      fail "URL 不可达或仓库不存在：$name -> $url"
    fi
  done < <(read_repos)
fi

echo
if [[ "$FAILS" -eq 0 ]]; then
  ok "doctor 全部通过"
else
  die "doctor 发现 $FAILS 个问题"
fi
