"""ComfyUI 项目选择器：界面里切项目，模型跟着换；节点和环境始终不动。

这个节点是本仓库自带的（不在 configs/version.json 的上游清单里），
由 scripts/restore.sh 装到 ComfyUI/custom_nodes/comfyui-project-loader/。
"""
import asyncio
import json
import os
import sys

NODE_DIR = os.path.dirname(os.path.abspath(__file__))
WEB_DIR = os.path.join(NODE_DIR, "web")
# ComfyUI 靠这个属性找到前端扩展（服务在 /extensions/comfyui-project-loader/）
WEB_DIRECTORY = "./web"

API_PREFIX = "/comfyui-project-loader"


def find_repo():
    """找到部署仓库（里面有 scripts/lib/projects.py）。"""
    candidates = []
    env = os.environ.get("COMFY_DEPLOY_REPO")
    if env:
        candidates.append(env)
    marker = os.path.join(NODE_DIR, "deploy_repo.txt")
    if os.path.isfile(marker):
        try:
            with open(marker, encoding="utf-8") as f:
                candidates.append(f.read().strip())
        except OSError:
            pass
    here = NODE_DIR
    for _ in range(8):
        here = os.path.dirname(here)
        candidates.append(here)
    for cand in candidates:
        if cand and os.path.isfile(os.path.join(cand, "scripts", "lib", "projects.py")):
            return cand
    return None


REPO_ROOT = find_repo()
if REPO_ROOT:
    _lib = os.path.join(REPO_ROOT, "scripts", "lib")
    if _lib not in sys.path:
        sys.path.insert(0, _lib)

try:
    import projects as _projects
except Exception:  # 仓库不在旁边时，节点照常加载，只是不能切项目
    _projects = None


FALLBACK_PROJECTS = [
    {"id": "qwen21-image-edit", "name": "Qwen-2.1-图像编辑", "default": True},
]


def project_ids():
    if _projects is None:
        return [p["id"] for p in FALLBACK_PROJECTS]
    try:
        return list(_projects.load_projects().keys())
    except Exception:
        return [p["id"] for p in FALLBACK_PROJECTS]


def active_id():
    if _projects is None:
        return FALLBACK_PROJECTS[0]["id"]
    try:
        return _projects.active_project_id()
    except Exception:
        return FALLBACK_PROJECTS[0]["id"]


def status_payload():
    if _projects is None:
        return {
            "ok": False,
            "error": "找不到部署仓库（scripts/lib/projects.py），项目切换不可用",
            "active": active_id(),
            "projects": FALLBACK_PROJECTS,
        }
    try:
        data = _projects.status()
    except Exception as e:
        return {"ok": False, "error": str(e), "active": active_id(), "projects": FALLBACK_PROJECTS}
    data["ok"] = True
    data["models_dir"] = _projects.models_dir()
    data["store_dir"] = _projects.store_dir()
    data["busy"] = queue_busy_inprocess()
    return data


def queue_busy_inprocess():
    """直接读 ComfyUI 自己的队列，不走 HTTP（同一事件循环里发请求会自己卡住自己）。"""
    try:
        from server import PromptServer

        pq = getattr(PromptServer.instance, "prompt_queue", None)
        if pq is None:
            return False
        if hasattr(pq, "get_tasks_remaining"):
            return bool(pq.get_tasks_remaining())
        if hasattr(pq, "get_current_queue_volatile"):
            running, pending = pq.get_current_queue_volatile()
            return bool(running) or bool(pending)
        if hasattr(pq, "get_current_queue"):
            running, pending = pq.get_current_queue()
            return bool(running) or bool(pending)
    except Exception:
        pass
    try:
        if _projects is not None:
            return _projects.queue_busy()
    except Exception:
        pass
    return False


def unload_models():
    """把显存里驻留的模型卸掉，否则切项目后旧模型还占着显存。"""
    notes = []
    try:
        import comfy.model_management as mm

        mm.unload_all_models()
        mm.soft_empty_cache()
        notes.append("已卸载显存中的旧模型")
    except Exception as e:
        notes.append("卸载模型失败（不影响切换）：%s" % e)
    try:
        import folder_paths

        folder_paths.filename_list_cache.clear()
        notes.append("已清空模型列表缓存")
    except Exception:
        pass
    return notes


def do_switch(project, include_optional=False, download=True):
    if _projects is None:
        raise RuntimeError("找不到部署仓库，无法切换项目")
    projects = _projects.load_projects()
    if project not in projects:
        raise KeyError("没有这个项目：%s" % project)
    # 先卸掉显存里的旧模型，再搬文件
    notes = unload_models()
    result = _projects.activate(project, include_optional=include_optional, download=False)
    if download:
        ok, failed = _projects.download_project(
            project, include_optional=include_optional, hf_endpoint=os.environ.get("HF_ENDPOINT", "")
        )
        result["failed"] = failed
        result["ok"] = result.get("ok", True) and ok
    result["notes"] = notes
    result["active"] = project
    result["name"] = projects[project].get("name", project)
    return result


class ProjectSelector:
    """在界面里查看/切换当前项目。真正好用的是前端面板，这个节点方便放进工作流做留档。"""

    @classmethod
    def INPUT_TYPES(cls):
        return {
            "required": {
                "project": (project_ids(), {"default": active_id()}),
                "action": (["切换项目", "只看状态"], {"default": "切换项目"}),
            }
        }

    RETURN_TYPES = ("STRING",)
    RETURN_NAMES = ("结果",)
    FUNCTION = "run"
    CATEGORY = "项目/Project"
    DESCRIPTION = "切换 ComfyUI 的项目（模型跟着换，节点和环境不动）"

    def run(self, project, action):
        if action == "只看状态":
            payload = status_payload()
            return (json.dumps(payload, ensure_ascii=False, indent=2),)
        if _projects is None:
            return ("项目切换不可用：找不到部署仓库",)
        try:
            result = do_switch(project)
        except Exception as e:
            return ("切换失败：%s" % e,)
        return (json.dumps(result, ensure_ascii=False, indent=2),)


NODE_CLASS_MAPPINGS = {"ProjectSelector": ProjectSelector}
NODE_DISPLAY_NAME_MAPPINGS = {"ProjectSelector": "项目选择器 (Project Selector)"}


def _register_routes():
    try:
        from aiohttp import web
        from server import PromptServer
    except Exception:
        return

    @PromptServer.instance.routes.get(API_PREFIX + "/status")
    async def _status(request):
        return web.json_response(status_payload())

    @PromptServer.instance.routes.post(API_PREFIX + "/switch")
    async def _switch(request):
        try:
            data = await request.json()
        except Exception:
            data = {}
        project = data.get("project") or ""
        include_optional = bool(data.get("include_optional"))
        want_download = bool(data.get("download", True))
        if not project:
            return web.json_response({"ok": False, "error": "缺少 project"}, status=400)
        if queue_busy_inprocess():
            return web.json_response(
                {"ok": False, "error": "ComfyUI 队列里还有任务，先停止再切项目"}, status=409
            )
        try:
            loop = asyncio.get_event_loop()
            result = await loop.run_in_executor(
                None, do_switch, project, include_optional, want_download
            )
        except Exception as e:
            return web.json_response({"ok": False, "error": str(e)}, status=500)
        return web.json_response(result)


_register_routes()
