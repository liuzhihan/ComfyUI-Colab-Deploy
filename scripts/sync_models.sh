#!/usr/bin/env bash
# 按 configs/models_manifest.json 把缺失的模型下载到 Drive 的 Models/ 目录，并校验 sha256（填了才校验）。
# 用法：
#   bash scripts/sync_models.sh            # 只下载缺失的
#   bash scripts/sync_models.sh --dry-run  # 只打印计划
#   bash scripts/sync_models.sh --verify   # 只校验已有文件
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

load_env
detect_runtime
resolve_master
setup_paths
ensure_dirs
require_cmd curl

MODE="download"
for arg in "$@"; do
  case "$arg" in
    --dry-run) MODE="dry" ;;
    --verify) MODE="verify" ;;
    -h|--help) echo "用法：bash scripts/sync_models.sh [--dry-run|--verify]"; exit 0 ;;
    *) die "未知参数：$arg" ;;
  esac
done

"$PY_BIN" - "$REPO_ROOT/configs/models_manifest.json" "$MODELS_DIR" "$MODE" "$HF_ENDPOINT" <<'PY'
import hashlib, json, os, subprocess, sys

cfg = json.load(open(sys.argv[1], encoding="utf-8"))
root, mode, hf_endpoint = sys.argv[2], sys.argv[3], (sys.argv[4] or "").rstrip("/")
models = cfg.get("models", [])
rc = 0

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def rewrite(url):
    if hf_endpoint and "huggingface.co" in url:
        return url.replace("https://huggingface.co", hf_endpoint, 1)
    return url

for m in models:
    target = os.path.join(root, m["target"])
    exists = os.path.isfile(target) and os.path.getsize(target) > 0
    print("\n== %s -> %s" % (m["name"], m["target"]))
    if mode == "dry":
        print("   exists=%s url=%s sha256=%s" % (exists, m.get("url") or "(none)", m.get("sha256") or "(none)"))
        continue
    if exists:
        if m.get("sha256"):
            got = sha256(target)
            if got.lower() == m["sha256"].lower():
                print("   OK sha256 %s" % got[:16])
            else:
                print("   MISMATCH sha256 got=%s want=%s" % (got, m["sha256"]))
                rc = 1
        else:
            print("   exists (%.1f MB), 未配置 sha256，跳过校验" % (os.path.getsize(target) / 1048576))
        continue
    if mode == "verify":
        print("   MISSING"); rc = 1; continue
    url = m.get("url") or ""
    if not url:
        print("   SKIP：manifest 里没有 url，请手动放到该路径，或补 url/sha256")
        continue
    os.makedirs(os.path.dirname(target), exist_ok=True)
    tmp = target + ".part"
    cmd = [
        "curl", "-fL", "--http1.1", "--retry", "5",
        "--retry-all-errors", "--retry-delay", "3",
        "-C", "-", "-o", tmp, rewrite(url),
    ]
    print("   downloading:", rewrite(url))
    r = subprocess.run(cmd)
    if r.returncode != 0:
        print("   FAIL curl rc=%d（保留 .part，可重跑断点续传）" % r.returncode); rc = 1; continue
    if m.get("sha256"):
        got = sha256(tmp)
        if got.lower() != m["sha256"].lower():
            print("   SHA256 MISMATCH got=%s want=%s（保留 .part 供检查）" % (got, m["sha256"])); rc = 1; continue
    os.replace(tmp, target)
    print("   DONE %.1f MB" % (os.path.getsize(target) / 1048576))
sys.exit(rc)
PY
