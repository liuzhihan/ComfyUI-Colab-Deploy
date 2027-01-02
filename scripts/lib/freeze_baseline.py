#!/usr/bin/env python3
"""把当前环境冻结成一份可复原的基线记录（节点 / 模型 / 运行时）。"""
import argparse
import json
import os
import platform
import subprocess
import sys

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(REPO_ROOT, "scripts", "lib"))

import projects  # noqa: E402


def main():
    # 写到 configs/baseline/<tag>/：nodes.json / models.json / baseline.json / runtime.json
    ap = argparse.ArgumentParser()
    ap.add_argument("--tag", default="v0.1.0")
    ap.add_argument("--out", default="")
    ap.add_argument("--git-ref", default="", help="从某个 git 提交/标签读配置（留空 = 当前工作区）")
    args = ap.parse_args()
    out = args.out or os.path.join(REPO_ROOT, "configs", "baseline", args.tag)
    os.makedirs(out, exist_ok=True)

    def read_config(rel, fallback=None):
        if args.git_ref:
            try:
                raw = subprocess.run(
                    ["git", "-C", REPO_ROOT, "show", "%s:%s" % (args.git_ref, rel)],
                    capture_output=True,
                    text=True,
                    check=True,
                ).stdout
                return json.loads(raw)
            except Exception as e:
                if fallback is None:
                    raise
                print("warn: 读不到 %s@%s（%s），用工作区的" % (rel, args.git_ref, e), file=sys.stderr)
        path = os.path.join(REPO_ROOT, rel)
        if not os.path.isfile(path):
            return {} if fallback is None else fallback
        with open(path, encoding="utf-8") as f:
            return json.load(f)

    version = read_config("configs/version.json")
    resolved = read_config("configs/version.lock.json", fallback={}).get("resolved", {})

    nodes = []
    comfyui = version.get("comfyui", {})
    nodes.append(
        {
            "name": comfyui.get("name", "ComfyUI"),
            "url": comfyui.get("url", ""),
            "commit": resolved.get(comfyui.get("name", "ComfyUI"), ""),
        }
    )
    for node in version.get("custom_nodes", []):
        nodes.append({"name": node["name"], "url": node.get("url", ""), "commit": resolved.get(node["name"], "")})
    with open(os.path.join(out, "nodes.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump({"tag": args.tag, "nodes": nodes}, f, ensure_ascii=False, indent=2)
        f.write("\n")

    if args.git_ref:
        entries = read_config("configs/models_manifest.json").get("models", [])
    else:
        all_projects = projects.load_projects()
        project = all_projects.get("qwen21-image-edit")
        entries = projects.project_entries(project) if project else projects.load_manifest().get("models", [])
    total = sum(int(e.get("size") or 0) for e in entries)
    with open(os.path.join(out, "models.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(
            {"tag": args.tag, "total_bytes": total, "models": entries},
            f,
            ensure_ascii=False,
            indent=2,
        )
        f.write("\n")

    baseline = {
        "tag": args.tag,
        "comfyui_commit": resolved.get("ComfyUI", ""),
        "node_count": len(nodes) - 1,
        "model_count": len(entries),
        "model_total_bytes": total,
        "model_total_gib": round(total / 2**30, 2),
        "note": "项目一「Qwen-2.1-图像编辑」的复原依据：节点按 nodes.json 的 commit 检出，模型按 models.json 下载到 target 路径。",
    }
    with open(os.path.join(out, "baseline.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(baseline, f, ensure_ascii=False, indent=2)
        f.write("\n")

    runtime = {"python": sys.version, "platform": platform.platform()}
    try:
        import torch

        runtime["torch"] = torch.__version__
        runtime["cuda"] = torch.version.cuda
        runtime["cuda_available"] = torch.cuda.is_available()
        if torch.cuda.is_available():
            runtime["device"] = torch.cuda.get_device_name(0)
    except Exception as e:
        runtime["torch_error"] = str(e)
    with open(os.path.join(out, "runtime.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(runtime, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
