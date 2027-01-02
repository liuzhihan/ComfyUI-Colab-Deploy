#!/usr/bin/env python3
"""交互选择项目：列出 configs/projects/*.json，等用户输入编号，
然后调用 projects.sh --use <id> 只下载/加载所选项目的模型。

由 scripts/select_project.sh 调用（单独放文件，避免 bash heredoc 占用 stdin，
否则 input() 读不到用户输入）。
"""
import glob
import json
import os
import subprocess
import sys


def main():
    repo = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    arg = sys.argv[2] if len(sys.argv) > 2 else ""

    projects = []
    for path in sorted(glob.glob(os.path.join(repo, "configs", "projects", "*.json"))):
        if os.path.basename(path).startswith("_"):
            continue
        try:
            cfg = json.load(open(path, encoding="utf-8"))
        except Exception as e:
            print("跳过无法解析的项目清单 %s：%s" % (path, e))
            continue
        if cfg.get("id"):
            projects.append(cfg)

    try:
        manifest = json.load(open(os.path.join(repo, "configs", "models_manifest.json"), encoding="utf-8"))
        by_name = {m.get("name"): m for m in manifest.get("models", [])}
    except Exception:
        by_name = {}

    projects.sort(key=lambda c: (not c.get("default", False), c.get("name", "")))
    default_id = next((c["id"] for c in projects if c.get("default")), projects[0]["id"] if projects else "")

    print("可选项目：")
    for i, p in enumerate(projects, 1):
        names = p.get("models", [])
        total = sum(int(by_name.get(n, {}).get("size") or 0) for n in names)
        tag = "（默认）" if p.get("default") else ""
        print("  %d. %s%s" % (i, p.get("name", p["id"]), tag))
        print("       id=%s · 模型 %d 个 · 约 %.1f GiB" % (p["id"], len(names), total / (1024 ** 3)))
        if p.get("description"):
            print("       %s" % p["description"])

    if arg == "--list":
        return 0

    if not projects:
        print("没有找到任何项目（configs/projects/*.json）", file=sys.stderr)
        return 1

    if arg:
        if arg in [p["id"] for p in projects]:
            choice = arg
        elif arg.isdigit() and 1 <= int(arg) <= len(projects):
            choice = projects[int(arg) - 1]["id"]
        else:
            print("无效项目：%s（可用：%s）" % (arg, ", ".join(p["id"] for p in projects)), file=sys.stderr)
            return 1
    else:
        choice = ""
        try:
            raw = input("请输入项目编号 [1-%d，直接回车 = 默认 %s]: " % (len(projects), default_id)).strip()
        except EOFError:
            print("没有读到输入（stdin 不是交互终端）。请在 Python 单元格里运行，或直接传项目 id。", file=sys.stderr)
            return 1
        if raw.isdigit() and 1 <= int(raw) <= len(projects):
            choice = projects[int(raw) - 1]["id"]
        elif raw:
            if raw in [p["id"] for p in projects]:
                choice = raw
            else:
                print("输入无效，使用默认项目：", default_id)
                choice = default_id
        else:
            # 空回车 = 默认项目（交互场景下用户明确敲了回车）
            choice = default_id

    print("已选择项目：", choice)
    return subprocess.run(["bash", os.path.join(repo, "scripts", "projects.sh"), "--use", choice]).returncode


if __name__ == "__main__":
    sys.exit(main())
