#!/usr/bin/env python3
"""按清单下载模型：断点续传 + sha256 校验 + 从模型仓库恢复。

从 v0.1.0 的 scripts/sync_models.sh 内联脚本抽出来，改成可复用模块，
给 scripts/sync_models.sh 和 scripts/lib/projects.py 共用。
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def rewrite_url(url, hf_endpoint):
    if hf_endpoint and "huggingface.co" in url:
        return url.replace("https://huggingface.co", hf_endpoint, 1)
    return url


def move_file(src, dst):
    """把 src 挪到 dst。优先 rename（同盘），跨盘退回 copy+delete。"""
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    try:
        os.replace(src, dst)
        return True
    except OSError:
        pass
    try:
        import shutil

        shutil.move(src, dst)
        return True
    except Exception:
        return False


def restore_from_store(entry, root, store, project):
    """模型仓库里有就直接搬回来，不用重新下载。"""
    if not store or not project:
        return False
    cached = os.path.join(store, project, entry["target"])
    if not os.path.isfile(cached):
        return False
    target = os.path.join(root, entry["target"])
    if os.path.isfile(target):
        return False
    if not move_file(cached, target):
        print("   FAIL 从模型仓库恢复失败：%s" % cached)
        return False
    print("   RESTORED 从模型仓库恢复（未重新下载）")
    return True


def sync_entry(entry, root, mode, hf_endpoint, store=None, project=None):
    """处理一个模型条目。返回 True 表示这条没问题。"""
    target = os.path.join(root, entry["target"])
    exists = os.path.isfile(target) and os.path.getsize(target) > 0
    print("\n== %s -> %s" % (entry.get("name", entry["target"]), entry["target"]))

    if mode == "dry":
        print(
            "   exists=%s url=%s sha256=%s"
            % (exists, entry.get("url") or "(none)", entry.get("sha256") or "(none)")
        )
        return True

    if exists:
        if entry.get("sha256"):
            got = sha256_file(target)
            if got.lower() == entry["sha256"].lower():
                print("   OK sha256 %s" % got[:16])
                return True
            print("   MISMATCH sha256 got=%s want=%s" % (got, entry["sha256"]))
            return False
        print("   exists (%.1f MB), 未配置 sha256，跳过校验" % (os.path.getsize(target) / 1048576))
        return True

    if mode == "verify":
        print("   MISSING")
        return False

    # 仓库里已有就直接恢复，省一次几十 GB 的下载
    if restore_from_store(entry, root, store, project):
        return True

    url = entry.get("url") or ""
    if not url:
        print("   SKIP：manifest 里没有 url，请手动放到该路径，或补 url/sha256")
        return False

    os.makedirs(os.path.dirname(target), exist_ok=True)
    tmp = target + ".part"
    cmd = [
        "curl",
        "-fL",
        "--http1.1",
        "--retry",
        "5",
        "--retry-all-errors",
        "--retry-delay",
        "3",
        "-C",
        "-",
        "-o",
        tmp,
        rewrite_url(url, hf_endpoint),
    ]
    print("   downloading:", rewrite_url(url, hf_endpoint))
    rc = subprocess.run(cmd).returncode
    if rc != 0:
        print("   FAIL curl rc=%d（保留 .part，可重跑断点续传）" % rc)
        return False
    if entry.get("sha256"):
        got = sha256_file(tmp)
        if got.lower() != entry["sha256"].lower():
            print("   SHA256 MISMATCH got=%s want=%s（保留 .part 供检查）" % (got, entry["sha256"]))
            return False
    os.replace(tmp, target)
    print("   DONE %.1f MB" % (os.path.getsize(target) / 1048576))
    return True


def sync_manifest(manifest, root, mode="download", hf_endpoint="", store=None, project=None):
    """按清单同步模型。返回 True 表示全部通过。"""
    with open(manifest, encoding="utf-8") as f:
        cfg = json.load(f)
    rc = 0
    for entry in cfg.get("models", []):
        if not sync_entry(entry, root, mode, hf_endpoint, store=store, project=project):
            rc = 1
    return rc == 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--root", required=True)
    ap.add_argument("--mode", default="download", choices=["download", "dry", "verify"])
    ap.add_argument("--hf-endpoint", default="")
    ap.add_argument("--store", default="")
    ap.add_argument("--project", default="")
    args = ap.parse_args()
    ok = sync_manifest(
        args.manifest,
        args.root,
        mode=args.mode,
        hf_endpoint=args.hf_endpoint,
        store=args.store or None,
        project=args.project or None,
    )
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
