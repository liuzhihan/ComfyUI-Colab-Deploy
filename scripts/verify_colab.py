#!/usr/bin/env python3
"""Colab 端自检：打印运行环境、路径和 ComfyUI 就绪状态，便于贴回排查。

用法：python3 scripts/verify_colab.py
"""
import importlib
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import urllib.request


def section(title):
    print("\n== %s ==" % title)


def main():
    section("Python / OS")
    print("python", sys.version.split()[0], "|", platform.platform())
    try:
        out = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader"],
                             capture_output=True, text=True, timeout=10)
        print("gpu:", out.stdout.strip() or out.stderr.strip())
    except Exception as e:
        print("gpu: nvidia-smi 不可用（%s）" % e)

    section("torch / CUDA")
    try:
        torch = importlib.import_module("torch")
        print("torch", torch.__version__, "| cuda", torch.version.cuda, "| available", torch.cuda.is_available())
        if torch.cuda.is_available():
            print("device", torch.cuda.get_device_name(0))
    except Exception as e:
        print("torch import 失败:", e)
    for mod in ("numpy", "transformers", "safetensors", "cv2", "onnxruntime"):
        try:
            m = importlib.import_module(mod)
            print("%-12s %s" % (mod, getattr(m, "__version__", "?")))
        except Exception as e:
            print("%-12s MISSING (%s)" % (mod, e))

    section("Colab 环境变量")
    for k in ("COLAB_GPU", "COLAB_TPU_ADDR", "COLAB_RELEASE_TAG", "COLAB_JUPYTER_IP"):
        print("%-20s %s" % (k, os.environ.get(k, "(unset)")))

    section("Drive 目录")
    drive = "/content/drive/MyDrive"
    if os.path.isdir(drive):
        master = os.path.join(drive, os.environ.get("MASTER_DIRNAME", "AI_ComfyUI_Master"))
        print("MyDrive:", drive)
        print("master:", master, "exists=" + str(os.path.isdir(master)))
        if os.path.isdir(master):
            print("entries:", sorted(os.listdir(master))[:20])
    else:
        print("未挂载 Drive（先运行笔记本的挂载单元格）")

    section("本地路径")
    for p in ("/content/ComfyUI", "/content/ComfyUI/main.py", "/content/venv/bin/python",
              "/content/venv/pyvenv.cfg"):
        print("%-32s %s" % (p, "OK" if os.path.exists(p) else "MISSING"))
    if os.path.isfile("/content/venv/pyvenv.cfg"):
        print(open("/content/venv/pyvenv.cfg", encoding="utf-8", errors="replace").read().strip())

    section("ComfyUI HTTP")
    port = int(os.environ.get("PORT", "8188"))
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/api/system_stats" % port, timeout=3) as r:
            data = json.loads(r.read().decode("utf-8"))
            print("GET /api/system_stats ->", r.status)
            print(json.dumps(data, ensure_ascii=False)[:600])
    except Exception as e:
        print("GET /api/system_stats 失败:", e)

    section("磁盘")
    for p in ("/content", "/content/drive/MyDrive"):
        if os.path.isdir(p):
            total, used, free = shutil.disk_usage(p)
            print("%s: total=%.1fGB free=%.1fGB" % (p, total / 2**30, free / 2**30))


if __name__ == "__main__":
    main()
