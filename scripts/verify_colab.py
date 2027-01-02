#!/usr/bin/env python3
"""Colab 端自检：检查运行时、Drive、模型、节点、版本锁和 ComfyUI API。

用法：python3 scripts/verify_colab.py（Colab 中会自动切到 /content/venv）
"""
import importlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request


REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VENV_DIR = "/content/venv"


def use_runtime_python():
    """从系统 python3 启动时，切到 ComfyUI 实际使用的 venv。"""
    venv_python = os.path.join(VENV_DIR, "bin", "python")
    if not os.path.isfile(venv_python) or not os.access(venv_python, os.X_OK):
        return
    if os.path.realpath(sys.prefix) == os.path.realpath(VENV_DIR):
        return
    print("[INFO] 切换到运行环境：", venv_python)
    os.execv(venv_python, [venv_python, os.path.abspath(__file__), *sys.argv[1:]])


use_runtime_python()


def section(title):
    print("\n== %s ==" % title)


def fail(problems, message):
    problems.append(message)
    print("[FAIL]", message)


def load_colab_env(path):
    values = {}
    if not os.path.isfile(path):
        return values
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            key = key.strip()
            if not re.match(r"^[A-Z0-9_]+$", key):
                continue
            value = value.strip()
            if value.startswith('"'):
                value = value[1:].split('"', 1)[0]
            elif value.startswith("'"):
                value = value[1:].split("'", 1)[0]
            else:
                value = value.split("#", 1)[0].strip()
            values[key] = value
    return values


def setting(env, key, default=""):
    return os.environ.get(key, env.get(key, default))


def get_json(url, timeout=5):
    with urllib.request.urlopen(url, timeout=timeout) as response:
        return response.status, json.loads(response.read().decode("utf-8"))


def main():
    problems = []
    env = load_colab_env(os.path.join(REPO_ROOT, "configs", "colab.env"))
    active = ""
    # ComfyUI 的源码在 /content/ComfyUI，不在 venv 的 site-packages 里；
    # 不加进 sys.path，下面 `from comfy.ldm.modules import attention` 必然报 No module named 'comfy'。
    comfy_home = "/content/ComfyUI"
    if os.path.isdir(comfy_home) and comfy_home not in sys.path:
        sys.path.insert(0, comfy_home)

    section("Python / OS")
    print("python", sys.version.split()[0], "|", platform.platform())
    print("executable:", sys.executable)
    try:
        out = subprocess.run(
            ["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        gpu = out.stdout.strip() or out.stderr.strip()
        print("gpu:", gpu)
        if out.returncode != 0 or not out.stdout.strip():
            fail(problems, "nvidia-smi 没有返回可用 GPU")
    except Exception as e:
        fail(problems, "nvidia-smi 不可用：%s" % e)

    section("torch / CUDA")
    try:
        torch = importlib.import_module("torch")
        cuda_ok = torch.cuda.is_available()
        print("torch", torch.__version__, "| cuda", torch.version.cuda, "| available", cuda_ok)
        if cuda_ok:
            print("device", torch.cuda.get_device_name(0))
        else:
            fail(problems, "torch.cuda.is_available() 为 False")
    except Exception as e:
        fail(problems, "torch import 失败：%s" % e)
    for mod in ("numpy", "transformers", "safetensors", "cv2", "onnxruntime",
                "httpx", "imageio", "imageio_ffmpeg"):
        try:
            m = importlib.import_module(mod)
            print("%-12s %s" % (mod, getattr(m, "__version__", "?")))
        except Exception as e:
            print("%-12s MISSING (%s)" % (mod, e))
            fail(problems, "%s 无法导入：%s" % (mod, e))
    try:
        from comfy.ldm.modules import attention as comfy_attention
        sage_ok = bool(comfy_attention.SAGE_ATTENTION_IS_AVAILABLE)
        print("ComfyUI SageAttention:", "AVAILABLE" if sage_ok else "UNAVAILABLE")
        if not sage_ok:
            print("[INFO] SageAttention 未安装；T4 上 T8 节点将直通原生注意力")
    except Exception as e:
        fail(problems, "检查 ComfyUI SageAttention 失败：%s" % e)

    # Prompt Assistant v2.0.7 的前端交互依赖 ComfyUI Frontend 1.59+ 的样式修复；
    # 这里确认锁定版 ComfyUI requirements.txt 指定的前端包确实装到了 venv/系统里。
    try:
        from importlib import metadata
        have = metadata.version("comfyui-frontend-package")
        print("comfyui-frontend-package:", have)
        comfy_req = os.path.join("/content/ComfyUI", "requirements.txt")
        if os.path.isfile(comfy_req):
            want = ""
            with open(comfy_req, encoding="utf-8", errors="replace") as f:
                for raw in f:
                    line = raw.split("#", 1)[0].strip()
                    if line.lower().startswith("comfyui-frontend-package"):
                        want = line.split("==")[-1].strip()
                        break
            if want and have != want:
                fail(problems, "comfyui-frontend-package 版本 %s 与 ComfyUI 固定版本 %s 不一致" % (have, want))
    except Exception:
        print("comfyui-frontend-package: (ComfyUI 自带前端，或包名不可用)")

    section("Colab 环境变量")
    for key in ("COLAB_GPU", "COLAB_TPU_ADDR", "COLAB_RELEASE_TAG", "COLAB_JUPYTER_IP"):
        print("%-20s %s" % (key, os.environ.get(key, "(unset)")))

    section("Drive 目录")
    drive = "/content/drive/MyDrive"
    master = os.path.join(drive, setting(env, "MASTER_DIRNAME", "AI_ComfyUI_Master"))
    if os.path.isdir(drive):
        print("MyDrive:", drive)
        print("master:", master, "exists=" + str(os.path.isdir(master)))
        if os.path.isdir(master):
            print("entries:", sorted(os.listdir(master))[:20])
        else:
            fail(problems, "找不到 Drive 主目录：%s" % master)
    else:
        fail(problems, "未挂载 Drive（先运行笔记本的挂载单元格）")

    section("本地路径")
    paths = (
        "/content/ComfyUI",
        "/content/ComfyUI/main.py",
        "/content/venv/bin/python",
        "/content/venv/pyvenv.cfg",
    )
    for path in paths:
        exists = os.path.exists(path)
        print("%-32s %s" % (path, "OK" if exists else "MISSING"))
        if not exists:
            fail(problems, "缺少本地路径：%s" % path)
    if os.path.isfile("/content/venv/pyvenv.cfg"):
        print(open("/content/venv/pyvenv.cfg", encoding="utf-8", errors="replace").read().strip())

    section("版本锁")
    lock_path = os.path.join(REPO_ROOT, "configs", "version.lock.json")
    try:
        lock = json.load(open(lock_path, encoding="utf-8"))
        resolved = lock.get("resolved", {})
        print("lock:", lock_path)
        print("generated_at:", lock.get("generated_at", "(unknown)"))
        print("pinned repos:", len(resolved))
        if len(resolved) < 17:
            fail(problems, "version.lock.json 只有 %d 个仓库，预期至少 17 个" % len(resolved))
    except Exception as e:
        resolved = {}
        fail(problems, "读取 version.lock.json 失败：%s" % e)

    section("项目 / 模型清单")
    manifest_path = os.path.join(REPO_ROOT, "configs", "models_manifest.json")
    try:
        manifest = json.load(open(manifest_path, encoding="utf-8"))
        mode = setting(env, "MODELS_MODE", "local")
        if mode == "local":
            models_dir = setting(env, "MODELS_LOCAL_DIR", "/content/models")
        else:
            models_dir = os.path.join(master, "Models")
        print("mode:", mode, "| models_dir:", models_dir)

        # 项目选择：只看当前项目的模型（切走的模型在模型仓库里，不算缺）
        os.environ["MODELS_DIR"] = models_dir
        os.environ.setdefault("MODELS_STORE_DIR", models_dir.rstrip("/") + "_store")
        os.environ.setdefault("MASTER_DIR", master)
        sys.path.insert(0, os.path.join(REPO_ROOT, "scripts", "lib"))
        import projects as proj_lib

        active = proj_lib.active_project_id()
        all_projects = proj_lib.load_projects()
        print("active project:", active, "|", all_projects.get(active, {}).get("name", ""))
        for pid, cfg in all_projects.items():
            mark = "*" if pid == active else " "
            print("  %s %-24s %s" % (mark, pid, cfg.get("name", "")))
        models = proj_lib.project_entries(all_projects[active]) if active in all_projects else manifest.get("models", [])

        missing = 0
        bad_size = 0
        for model in models:
            path = os.path.join(models_dir, model["target"])
            expected = int(model.get("size") or 0)
            if not os.path.isfile(path):
                print("[MISSING]", model["target"])
                missing += 1
                continue
            actual = os.path.getsize(path)
            if expected and actual != expected:
                print("[BAD SIZE] %s got=%d want=%d" % (model["target"], actual, expected))
                bad_size += 1
            else:
                print("[OK] %-72s %.1f MB" % (model["target"], actual / 1048576))
        print("summary: project=%s total=%d missing=%d bad_size=%d" % (active, len(models), missing, bad_size))
        if missing:
            fail(problems, "项目 %s 缺少 %d 个模型（该项目共 %d 个）" % (active, missing, len(models)))
        if bad_size:
            fail(problems, "%d 个模型大小与清单不一致" % bad_size)
    except Exception as e:
        fail(problems, "检查模型清单失败：%s" % e)

    section("Custom Nodes")
    nodes_dir = "/content/ComfyUI/custom_nodes"
    custom_nodes = [name for name in resolved if name != "ComfyUI"]
    # 项目选择器是本仓库自带的，不在 version.lock 里，单独检查
    custom_nodes.append("comfyui-project-loader")
    missing_nodes = []
    for name in custom_nodes:
        exists = os.path.isdir(os.path.join(nodes_dir, name))
        print("[%s] %s" % ("OK" if exists else "MISSING", name))
        if not exists:
            missing_nodes.append(name)
    if missing_nodes:
        fail(problems, "缺少 %d 个节点目录：%s" % (len(missing_nodes), ", ".join(missing_nodes)))
    for removed_name in ("ComfyUI-LG_HotReload", "ComfyUI-LG_HotReload.disabled"):
        if os.path.exists(os.path.join(nodes_dir, removed_name)):
            fail(problems, "废弃节点仍有残留：%s" % removed_name)

    section("ComfyUI HTTP")
    port = int(setting(env, "PORT", "8188"))
    base = "http://127.0.0.1:%d" % port
    try:
        status, data = get_json(base + "/api/system_stats")
        print("GET /api/system_stats ->", status)
        print(json.dumps(data, ensure_ascii=False)[:600])
    except Exception as e:
        fail(problems, "GET /api/system_stats 失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/KSampler")
        node = data.get("KSampler", {})
        samplers = node.get("input", {}).get("required", {}).get("sampler_name", [[]])[0]
        print("KSampler samplers:", len(samplers), "| deis_2m:", "deis_2m" in samplers)
        if "deis_2m" not in samplers:
            fail(problems, "KSampler 缺少采样器 deis_2m（检查 RES4LYF 是否加载）")
    except Exception as e:
        fail(problems, "检查 KSampler/deis_2m 失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/RB_StringBridge")
        present = "RB_StringBridge" in data
        print("comfyui-rb-bridge:", "LOADED" if present else "MISSING")
        if not present:
            fail(problems, "comfyui-rb-bridge 节点没有加载（RB_StringBridge 不存在）")
    except Exception as e:
        fail(problems, "检查 comfyui-rb-bridge 失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/QwenImage21SageAttentionT8")
        present = "QwenImage21SageAttentionT8" in data
        print("QwenImage21SageAttentionT8:", "LOADED" if present else "MISSING")
        if not present:
            fail(problems, "QwenImage21SageAttentionT8 节点没有加载")
    except Exception as e:
        fail(problems, "检查 QwenImage21SageAttentionT8 失败：%s" % e)
    try:
        t8_nodes = "/content/ComfyUI/custom_nodes/Comfyui-Qwen-Image-2.1-BlockCache-T8/nodes.py"
        patched = os.path.isfile(t8_nodes) and "T4_T8_SAGE_FALLBACK" in open(
            t8_nodes, encoding="utf-8", errors="replace"
        ).read()
        print("T8 T4 Sage fallback:", "OK" if patched else "MISSING")
        if not patched:
            fail(problems, "Qwen T8 插件缺少 T4 安全直通补丁（重跑 restore.sh）")
    except Exception as e:
        fail(problems, "检查 Qwen T8 T4 兼容补丁失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/HotReload_Terminal")
        if "HotReload_Terminal" in data:
            fail(problems, "ComfyUI-LG_HotReload 已移除，但仍在 ComfyUI 中加载")
    except Exception as e:
        fail(problems, "检查 ComfyUI-LG_HotReload 移除状态失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/ProjectSelector")
        print("ProjectSelector:", "LOADED" if "ProjectSelector" in data else "MISSING")
        if "ProjectSelector" not in data:
            fail(problems, "项目选择器节点没有加载（ProjectSelector 不存在）")
    except Exception as e:
        fail(problems, "检查 ProjectSelector 失败：%s" % e)
    try:
        status, data = get_json(base + "/api/object_info/KandinskyImageSRLoader")
        has_image = "KandinskyImageSRLoader" in data
        has_video = "KandinskyVideoSRLoader" in data
        # Kandinsky 的 V3 节点在 define_schema() 里按 /content/models 的文件列表生成下拉选项；
        # 默认策略（MODEL_STORE_KEEP=0）下切到 Qwen 时会删掉 Kandinsky 模型，
        # VideoSRLoader 的 schema 在空列表时会抛错，导致该扩展的节点不注册——这是预期行为，
        # 所以只有当前项目是 kandinsky-sr 时才把节点缺失当成失败。
        if has_image and has_video:
            print("KandinskySR: LOADED")
        elif active == "kandinsky-sr":
            print("KandinskySR: PARTIAL/MISSING")
            if not has_image:
                fail(problems, "KandinskyImageSRLoader 没有加载（当前项目是 kandinsky-sr，检查 ComfyUI-KandinskySR 与模型文件）")
            if not has_video:
                fail(problems, "KandinskyVideoSRLoader 没有加载（当前项目是 kandinsky-sr，检查 ComfyUI-KandinskySR 与模型文件）")
        else:
            print("KandinskySR: 未加载（当前项目 %s 未使用 Kandinsky 模型，节点可能随模型一起未注册；切到 kandinsky-sr 后会加载）" % (active or "?"))
    except Exception as e:
        fail(problems, "检查 KandinskySR 节点失败：%s" % e)
    try:
        pa_nodes = [
            "PromptTranslate",
            "ImageCaptionNode",
            "KontextPresetNode",
            "PromptExpand",
            "VideoCaptionNode",
        ]
        loaded, lost = [], []
        for node_id in pa_nodes:
            try:
                status, data = get_json(base + "/api/object_info/" + node_id)
                (loaded if node_id in data else lost).append(node_id)
            except Exception:
                lost.append(node_id)
        print("Prompt Assistant:", "LOADED (%d)" % len(loaded) if not lost else "PARTIAL/MISSING (%s)" % ", ".join(lost))
        if lost:
            fail(problems, "ComfyUI-Prompt-Assistant 节点没有加载：%s" % ", ".join(lost))
    except Exception as e:
        fail(problems, "检查 Prompt Assistant 节点失败：%s" % e)
    try:
        status, data = get_json(base + "/api/ComfyUI-Prompt-Assistant/api/version")
        print("Prompt Assistant API version:", json.dumps(data, ensure_ascii=False)[:200])
        if status != 200:
            fail(problems, "Prompt Assistant API 返回状态 %s" % status)
    except Exception as e:
        fail(problems, "Prompt Assistant API 不可用：%s" % e)

    section("磁盘")
    for path in ("/content", "/content/drive/MyDrive"):
        if os.path.isdir(path):
            total, used, free = shutil.disk_usage(path)
            print("%s: total=%.1fGB free=%.1fGB" % (path, total / 2**30, free / 2**30))

    section("结果")
    if problems:
        print("[FAIL] 自检发现 %d 个问题：" % len(problems))
        for problem in problems:
            print(" -", problem)
        sys.exit(1)
    print("[OK] 全部自检通过")


if __name__ == "__main__":
    main()
