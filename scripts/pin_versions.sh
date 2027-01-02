#!/usr/bin/env bash
# 把所有仓库的当前默认分支 HEAD commit 写进 configs/version.lock.json。
# 之后所有账号都按 lock 里的 commit 检出，保证“同一环境”。
# 用法：
#   bash scripts/pin_versions.sh          # 解析并写入 lock（已有 lock 时会被刷新）
#   bash scripts/pin_versions.sh --check  # 只检查当前 lock 是否与远端一致，不改文件
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime
require_cmd git

MODE="write"
if [[ "${1:-}" == "--check" ]]; then
  MODE="check"
fi

CFG="$REPO_ROOT/configs/version.json"
LOCK="$REPO_ROOT/configs/version.lock.json"

"$PY_BIN" - "$CFG" "$LOCK" "$MODE" <<'PY'
import json, os, subprocess, sys, datetime

cfg_path, lock_path, mode = sys.argv[1], sys.argv[2], sys.argv[3]
cfg = json.load(open(cfg_path, encoding="utf-8"))
repos = [dict(cfg["comfyui"], name=cfg["comfyui"].get("name", "ComfyUI"))] + list(cfg.get("custom_nodes", []))

old = {}
if os.path.exists(lock_path):
    old = json.load(open(lock_path, encoding="utf-8")).get("resolved", {})

resolved = dict(old)
changed = 0
failed = 0
for r in repos:
    name, url = r["name"], r["url"]
    ref = r.get("ref") or ""
    cmd = ["git", "ls-remote", "--exit-code", url, ref or "HEAD"]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        print("FAIL  %-42s %s" % (name, (p.stderr or "").strip().splitlines()[-1:] or "ls-remote failed"))
        failed += 1
        continue
    sha = p.stdout.strip().split()[0] if p.stdout.strip() else ""
    if not sha:
        print("FAIL  %-42s empty ls-remote output" % name)
        failed += 1
        continue
    mark = "same" if old.get(name) == sha else "NEW "
    if old.get(name) != sha:
        changed += 1
    resolved[name] = sha
    print("%s  %-42s %s" % (mark, name, sha[:12]))

if mode == "check":
    print("\ncheck: %d changed, %d failed (lock not modified)" % (changed, failed))
    sys.exit(1 if changed else 0)

if failed:
    print("\n%d repo(s) failed to resolve; lock NOT written (keep previous lock)" % failed, file=sys.stderr)
    sys.exit(1)

data = {
    "_comment": "由 scripts/pin_versions.sh 生成；所有账号按这里的 commit 检出。删掉本文件即回到跟随默认分支。",
    "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "resolved": {r["name"]: resolved[r["name"]] for r in repos if r["name"] in resolved},
}
with open(lock_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
print("\nlock written: %s (%d repos, %d changed)" % (lock_path, len(data["resolved"]), changed))
PY
