#!/usr/bin/env python3
"""项目（project）与模型的动态装配核心。

三份数据各司其职：
  - configs/projects/<id>.json   项目清单：叫什么、用哪些模型/节点/工作流
  - configs/models_manifest.json 模型登记表：url / sha256 / size 的唯一真源
  - Runtime/state/<runtime>/project/project.json  当前选中的项目

模型可见性靠"切走即删 + 按需下载"实现（不用软链，Google Drive 的 FUSE 不支持）：
  - ComfyUI 看的是 $MODELS_DIR（--models-directory）
  - 当前项目的模型放在 $MODELS_DIR/<target>，路径与 v0.1.0 完全一致
  - 默认（MODEL_STORE_KEEP=0）：切走旧项目时直接删除它的模型，再下载目标项目的模型，
    /content/models 永远只占当前项目一套，不随项目数量叠加
  - 可选（MODEL_STORE_KEEP=1）：切走的模型挪到 $MODELS_STORE/<project>/<target>，
    切回来直接搬回不用重下，但会占两套空间（受 MODEL_STORE_CAP_GB 限制）

本模块被 scripts/projects.sh、scripts/sync_models.sh、scripts/verify_colab.py
以及 ComfyUI 内置的项目选择器节点共用。
"""
import json
import os
import shutil
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import modelsync  # noqa: E402


REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PROJECTS_DIR = os.path.join(REPO_ROOT, "configs", "projects")
MANIFEST_PATH = os.path.join(REPO_ROOT, "configs", "models_manifest.json")


# ---------- 路径 ----------
def models_dir():
    return os.environ.get("MODELS_DIR") or "/content/models"


def store_dir():
    env = os.environ.get("MODELS_STORE_DIR")
    if env:
        return env
    return models_dir().rstrip("/") + "_store"


def keep_store():
    """是否在模型仓库里保留切走项目的模型（默认 0 = 切走就删，只保留当前项目一套）。

    设为 1 时恢复旧行为：切走的模型挪进 Models_store/<项目id>/，切回来秒切不重下，
    但会同时占用当前项目 + 旧项目缓存的空间。
    """
    return (os.environ.get("MODEL_STORE_KEEP", "0") or "0").strip().lower() in ("1", "true", "yes", "on")


def project_state_dir():
    env = os.environ.get("PROJECT_STATE_DIR")
    if env:
        return env
    state = os.environ.get("STATE_DIR")
    if state:
        return os.path.join(state, "project")
    # 兜底：在 Drive 的 Runtime/state 下找运行时目录（verify_colab.py 会用到）
    master = os.environ.get("MASTER_DIR")
    if not master:
        default = "/content/drive/MyDrive/AI_ComfyUI_Master"
        master = default if os.path.isdir(default) else ""
    if master:
        root = os.path.join(master, "Runtime", "state")
        if os.path.isdir(root):
            for name in sorted(os.listdir(root)):
                cand = os.path.join(root, name, "project")
                if os.path.isdir(cand):
                    return cand
    return "/content/state/project"


def state_path():
    return os.path.join(project_state_dir(), "project.json")


# ---------- 读取配置 ----------
def load_manifest():
    with open(MANIFEST_PATH, encoding="utf-8") as f:
        return json.load(f)


def load_projects():
    """读取 configs/projects/ 下的项目清单，按文件名排序返回。"""
    projects = {}
    if not os.path.isdir(PROJECTS_DIR):
        return projects
    for name in sorted(os.listdir(PROJECTS_DIR)):
        if not name.endswith(".json") or name.startswith("_"):
            continue
        with open(os.path.join(PROJECTS_DIR, name), encoding="utf-8") as f:
            cfg = json.load(f)
        pid = cfg.get("id") or os.path.splitext(name)[0]
        cfg["id"] = pid
        projects[pid] = cfg
    return projects


def default_project_id():
    for pid, cfg in load_projects().items():
        if cfg.get("default"):
            return pid
    ids = list(load_projects())
    return ids[0] if ids else ""


def project_model_names(project, include_optional=False):
    names = list(project.get("models") or [])
    if include_optional:
        names += list(project.get("optional_models") or [])
    return names


def project_entries(project, include_optional=False):
    """项目用到的模型条目（从 models_manifest 里按名字取）。"""
    manifest = load_manifest()
    by_name = {m.get("name"): m for m in manifest.get("models", [])}
    entries = []
    missing = []
    for name in project_model_names(project, include_optional):
        entry = by_name.get(name)
        if entry is None:
            missing.append(name)
            continue
        entries.append(entry)
    if missing:
        raise KeyError(
            "项目 %s 引用了 models_manifest 里没有的模型：%s"
            % (project.get("id"), ", ".join(missing))
        )
    return entries


def project_targets(project, include_optional=True):
    return set(m.get("target") for m in project_entries(project, include_optional))


# ---------- 当前项目状态 ----------
def read_state():
    path = state_path()
    if os.path.isfile(path):
        try:
            with open(path, encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return {}


def write_state(state):
    os.makedirs(project_state_dir(), exist_ok=True)
    tmp = state_path() + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, state_path())


def active_project_id():
    state = read_state()
    pid = state.get("active") or ""
    projects = load_projects()
    if pid in projects:
        return pid
    return default_project_id()


# ---------- 计划 / 状态 ----------
def plan(project_id, include_optional=False):
    projects = load_projects()
    if project_id not in projects:
        raise KeyError("没有这个项目：%s（可用：%s）" % (project_id, ", ".join(projects)))
    project = projects[project_id]
    root = models_dir()
    store = store_dir()
    items = []
    for entry in project_entries(project, include_optional):
        target = entry["target"]
        in_view = os.path.isfile(os.path.join(root, target))
        in_store = keep_store() and os.path.isfile(os.path.join(store, project_id, target))
        if in_view:
            where = "active"
        elif in_store:
            where = "store"
        else:
            where = "missing"
        items.append(
            {
                "name": entry.get("name"),
                "target": target,
                "size": entry.get("size", 0),
                "state": where,
            }
        )
    total = sum(i["size"] for i in items)
    return {
        "id": project_id,
        "name": project.get("name", project_id),
        "items": items,
        "total_bytes": total,
        "missing": [i for i in items if i["state"] == "missing"],
        "stored": [i for i in items if i["state"] == "store"],
    }


def status():
    projects = load_projects()
    active = active_project_id()
    out = {"active": active, "projects": []}
    for pid, cfg in projects.items():
        info = {
            "id": pid,
            "name": cfg.get("name", pid),
            "default": bool(cfg.get("default")),
            "description": cfg.get("description", ""),
            "nodes": cfg.get("nodes", []),
            "workflows": cfg.get("workflows", []),
            "inputs": cfg.get("inputs", []),
            "model_count": len(cfg.get("models", [])),
            "active": pid == active,
        }
        out["projects"].append(info)
    return out


def validate():
    """检查项目清单是否自洽。新增项目后跑一遍，免得切过去才发现少东西。"""
    problems = []
    projects = load_projects()
    manifest = load_manifest()
    by_name = {m.get("name"): m for m in manifest.get("models", [])}

    with open(os.path.join(REPO_ROOT, "configs", "version.json"), encoding="utf-8") as f:
        version = json.load(f)
    known_nodes = {n.get("name") for n in version.get("custom_nodes", [])}

    seen_targets = {}
    for pid, cfg in projects.items():
        for name in project_model_names(cfg, include_optional=True):
            if name not in by_name:
                problems.append("%s: 模型 %s 不在 models_manifest.json 里" % (pid, name))
                continue
            target = by_name[name]["target"]
            if target in seen_targets and seen_targets[target] != pid:
                problems.append("%s: 模型路径 %s 和项目 %s 撞了" % (pid, target, seen_targets[target]))
            seen_targets[target] = pid
        for node in cfg.get("nodes", []):
            if node not in known_nodes:
                problems.append("%s: 节点 %s 不在 version.json 里" % (pid, node))
        for item in cfg.get("workflows", []) + cfg.get("inputs", []):
            rel = item.get("file") if isinstance(item, dict) else item
            if rel and not os.path.isfile(os.path.join(REPO_ROOT, rel)):
                problems.append("%s: 文件不存在 %s" % (pid, rel))
        if not cfg.get("models"):
            problems.append("%s: models 为空" % pid)

    defaults = [pid for pid, cfg in projects.items() if cfg.get("default")]
    if len(defaults) != 1:
        problems.append("必须恰好有一个 default 项目，现在是 %d 个：%s" % (len(defaults), defaults))

    return {"ok": not problems, "problems": problems, "projects": list(projects)}


# ---------- 文件搬移 ----------
def find_in_store(target, store, prefer=None):
    if prefer:
        path = os.path.join(store, prefer, target)
        if os.path.isfile(path):
            return path
    if not os.path.isdir(store):
        return None
    for pid in sorted(os.listdir(store)):
        path = os.path.join(store, pid, target)
        if os.path.isfile(path):
            return path
    return None


def ensure_model_dirs(project):
    root = models_dir()
    for rel in project.get("model_dirs") or []:
        os.makedirs(os.path.join(root, rel), exist_ok=True)


def stage_inputs(project, log=print):
    """把项目的测试素材复制到 ComfyUI 的输入目录，工作流开箱即用。"""
    input_dir = os.environ.get("INPUT_DIR")
    if not input_dir:
        return []
    staged = []
    for item in project.get("inputs") or []:
        rel = item.get("file") if isinstance(item, dict) else item
        if not rel:
            continue
        src = os.path.join(REPO_ROOT, rel)
        if not os.path.isfile(src):
            log("   缺少素材：%s" % rel)
            continue
        dst = os.path.join(input_dir, os.path.basename(rel))
        try:
            os.makedirs(input_dir, exist_ok=True)
            if not os.path.isfile(dst) or os.path.getsize(dst) != os.path.getsize(src):
                shutil.copy2(src, dst)
            staged.append(os.path.basename(rel))
        except OSError as e:
            log("   素材复制失败 %s：%s" % (rel, e))
    if staged:
        log("   已把 %d 个测试素材放到输入目录：%s" % (len(staged), input_dir))
    return staged


def stage_workflows(project, log=print):
    """把项目的工作流复制到 ComfyUI 的 user 目录，前端里能直接打开。"""
    user_dir = os.environ.get("USER_DIR")
    if not user_dir:
        return []
    target = os.path.join(user_dir, "default", "workflows")
    staged = []
    for item in project.get("workflows") or []:
        rel = item.get("file") if isinstance(item, dict) else item
        if not rel:
            continue
        src = os.path.join(REPO_ROOT, rel)
        if not os.path.isfile(src):
            log("   缺少工作流：%s" % rel)
            continue
        try:
            os.makedirs(target, exist_ok=True)
            dst = os.path.join(target, os.path.basename(rel))
            shutil.copy2(src, dst)
            staged.append(os.path.basename(rel))
        except OSError as e:
            log("   工作流复制失败 %s：%s" % (rel, e))
    if staged:
        log("   已把 %d 个工作流放到前端工作流库：%s" % (len(staged), target))
    return staged


def move_out(project, log=print):
    """切走时处理当前项目的模型：默认直接删除（只保留当前项目一套）；
    MODEL_STORE_KEEP=1 时挪进模型仓库，切回来不用重下。"""
    root = models_dir()
    store = store_dir()
    keep = keep_store()
    moved = 0
    for entry in project_entries(project, include_optional=True):
        target = entry["target"]
        src = os.path.join(root, target)
        dst = os.path.join(store, project["id"], target)
        if not os.path.isfile(src):
            continue
        if not keep:
            try:
                os.remove(src)
                moved += 1
            except OSError as e:
                log("   删除旧模型失败 %s：%s" % (target, e))
            continue
        if os.path.isfile(dst):
            try:
                if os.path.getsize(src) == os.path.getsize(dst):
                    os.remove(src)
                else:
                    os.replace(src, dst)
            except OSError:
                pass
        else:
            modelsync.move_file(src, dst)
        moved += 1
    if moved:
        if keep:
            log("   已把 %d 个模型挪到仓库：%s" % (moved, os.path.join(store, project["id"])))
        else:
            log("   已删除 %d 个旧项目模型（只保留当前项目，节省磁盘）" % moved)
    return moved


def move_in(project, log=print):
    """把模型仓库里属于该项目的模型搬回 Models/（仅 MODEL_STORE_KEEP=1 时仓库里才会有缓存）。"""
    root = models_dir()
    store = store_dir()
    moved = 0
    for entry in project_entries(project, include_optional=True):
        target = entry["target"]
        dst = os.path.join(root, target)
        if os.path.isfile(dst):
            continue
        src = find_in_store(target, store, prefer=project["id"])
        if not src:
            continue
        if modelsync.move_file(src, dst):
            moved += 1
    if moved:
        log("   已从仓库搬回 %d 个模型" % moved)
    return moved


def download_missing(project, include_optional=False, hf_endpoint="", log=print):
    """下载该项目还缺的模型。返回 (成功数, 失败数)。"""
    root = models_dir()
    store = store_dir()
    keep = keep_store()
    entries = project_entries(project, include_optional)
    todo = []
    for entry in entries:
        target = os.path.join(root, entry["target"])
        if os.path.isfile(target) and os.path.getsize(target) > 0:
            continue
        todo.append(entry)
    if not todo:
        return 0, 0
    tmp_manifest = os.path.join(project_state_dir(), "manifest-%s.json" % project["id"])
    os.makedirs(project_state_dir(), exist_ok=True)
    with open(tmp_manifest, "w", encoding="utf-8") as f:
        json.dump({"models": todo}, f, ensure_ascii=False, indent=2)
    log("   需要下载 %d 个模型（%.1f GB）..." % (len(todo), sum(e.get("size", 0) for e in todo) / 2**30))
    if keep:
        ok = modelsync.sync_manifest(
            tmp_manifest, root, mode="download", hf_endpoint=hf_endpoint, store=store, project=project["id"]
        )
    else:
        ok = modelsync.sync_manifest(tmp_manifest, root, mode="download", hf_endpoint=hf_endpoint)
    return (len(todo), 0) if ok else (0, len(todo))


def download_project(project_id, include_optional=False, hf_endpoint="", log=print):
    """下载指定项目缺失的模型。返回 (是否全部成功, 失败条数)。"""
    projects = load_projects()
    if project_id not in projects:
        raise KeyError("没有这个项目：%s" % project_id)
    _, failed = download_missing(
        projects[project_id], include_optional=include_optional, hf_endpoint=hf_endpoint, log=log
    )
    return failed == 0, failed


def activate(project_id, include_optional=False, download=True, hf_endpoint="", log=print):
    """切换到指定项目：搬模型 -> 补下载 -> 写状态。"""
    projects = load_projects()
    if project_id not in projects:
        raise KeyError("没有这个项目：%s（可用：%s）" % (project_id, ", ".join(projects)))
    project = projects[project_id]
    current = active_project_id()
    root = models_dir()
    os.makedirs(root, exist_ok=True)
    os.makedirs(store_dir(), exist_ok=True)
    ensure_model_dirs(project)

    if current != project_id:
        log("切换项目：%s -> %s" % (current, project_id))
        if current in projects:
            move_out(projects[current], log=log)
        if keep_store():
            move_in(project, log=log)
    else:
        if keep_store():
            move_in(project, log=log)

    failed = 0
    if download:
        _, failed = download_missing(project, include_optional=include_optional, hf_endpoint=hf_endpoint, log=log)

    stage_inputs(project, log=log)
    stage_workflows(project, log=log)

    state = read_state()
    history = list(state.get("history") or [])
    history.append({"project": project_id, "at": time.strftime("%Y-%m-%dT%H:%M:%S%z")})
    state = {
        "active": project_id,
        "name": project.get("name", project_id),
        "updated_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "history": history[-20:],
    }
    write_state(state)
    return {"ok": failed == 0, "failed": failed, "project": project_id, "keep_store": keep_store()}


def prune(cap_gb=40.0, log=print):
    """模型仓库超过上限时，按最久未用删掉整个项目的缓存。"""
    if not keep_store():
        # 默认模式不保留旧项目缓存：顺手清掉以前残留的 Models_store，避免白占磁盘。
        store = store_dir()
        if os.path.isdir(store):
            for pid in sorted(os.listdir(store)):
                path = os.path.join(store, pid)
                if os.path.isdir(path):
                    shutil.rmtree(path, ignore_errors=True)
                    log("   已清理旧项目缓存：%s" % pid)
        return []
    store = store_dir()
    if not os.path.isdir(store):
        return []
    cap = int(cap_gb * 2**30)

    def dir_size(path):
        total = 0
        for root, _dirs, files in os.walk(path):
            for name in files:
                try:
                    total += os.path.getsize(os.path.join(root, name))
                except OSError:
                    pass
        return total

    entries = []
    for pid in sorted(os.listdir(store)):
        path = os.path.join(store, pid)
        if not os.path.isdir(path):
            continue
        try:
            mtime = max(os.path.getmtime(os.path.join(root, f)) for root, _d, fs in os.walk(path) for f in fs)
        except Exception:
            mtime = 0
        entries.append((mtime, pid, path, dir_size(path)))
    entries.sort()
    total = sum(e[3] for e in entries)
    removed = []
    for _mtime, pid, path, size in entries:
        if total <= cap:
            break
        if pid == active_project_id():
            continue
        shutil.rmtree(path, ignore_errors=True)
        total -= size
        removed.append(pid)
        log("   已清理模型仓库缓存：%s（%.1f GB）" % (pid, size / 2**30))
    return removed


# ---------- ComfyUI 运行状态 ----------
def comfy_base_url():
    port = os.environ.get("PORT", "8188")
    addr = os.environ.get("LISTEN_ADDR", "127.0.0.1")
    return "http://%s:%s" % (addr, port)


def queue_busy(timeout=3):
    """ComfyUI 队列里有任务就返回 True。没起服务返回 False（不阻塞切换）。"""
    for path in ("/api/queue", "/queue"):
        try:
            with urllib.request.urlopen(comfy_base_url() + path, timeout=timeout) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            return bool(data.get("queue_running")) or bool(data.get("queue_pending"))
        except Exception:
            continue
    return False


# ---------- 命令行 ----------
def main(argv=None):
    import argparse

    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("list")
    sub.add_parser("status")
    sub.add_parser("active")

    p = sub.add_parser("show")
    p.add_argument("project")

    p = sub.add_parser("plan")
    p.add_argument("project")
    p.add_argument("--include-optional", action="store_true")

    p = sub.add_parser("activate")
    p.add_argument("project")
    p.add_argument("--include-optional", action="store_true")
    p.add_argument("--no-download", action="store_true")
    p.add_argument("--hf-endpoint", default=os.environ.get("HF_ENDPOINT", ""))

    p = sub.add_parser("emit")
    p.add_argument("project")
    p.add_argument("--out", required=True)
    p.add_argument("--include-optional", action="store_true")

    p = sub.add_parser("prune")
    p.add_argument("--cap-gb", type=float, default=float(os.environ.get("MODEL_STORE_CAP_GB", "40")))

    sub.add_parser("busy")
    sub.add_parser("validate")

    args = ap.parse_args(argv)

    if args.cmd == "list":
        projects = load_projects()
        active = active_project_id()
        by_name = {m.get("name"): m for m in load_manifest().get("models", [])}
        for pid, cfg in projects.items():
            mark = "（当前）" if pid == active else ""
            flag = " [默认]" if cfg.get("default") else ""
            names = list(cfg.get("models") or [])
            total = sum(int(by_name.get(n, {}).get("size") or 0) for n in names)
            print(
                "%-24s %s%s%s · %d 个模型 · %.2f GiB"
                % (pid, cfg.get("name", pid), flag, mark, len(names), total / 2**30)
            )
            print("    %s" % cfg.get("description", ""))
        return 0

    if args.cmd == "status":
        print(json.dumps(status(), ensure_ascii=False, indent=2))
        return 0

    if args.cmd == "active":
        print(active_project_id())
        return 0

    if args.cmd == "show":
        projects = load_projects()
        if args.project not in projects:
            print("没有这个项目：%s" % args.project)
            return 1
        print(json.dumps(projects[args.project], ensure_ascii=False, indent=2))
        return 0

    if args.cmd == "plan":
        info = plan(args.project, include_optional=args.include_optional)
        print(json.dumps(info, ensure_ascii=False, indent=2))
        return 0

    if args.cmd == "activate":
        result = activate(
            args.project,
            include_optional=args.include_optional,
            download=not args.no_download,
            hf_endpoint=args.hf_endpoint,
        )
        print(json.dumps(result, ensure_ascii=False))
        return 0 if result["ok"] else 1

    if args.cmd == "emit":
        projects = load_projects()
        if args.project not in projects:
            print("没有这个项目：%s" % args.project)
            return 1
        entries = project_entries(projects[args.project], include_optional=args.include_optional)
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump({"models": entries}, f, ensure_ascii=False, indent=2)
            f.write("\n")
        print(args.out)
        return 0

    if args.cmd == "prune":
        removed = prune(cap_gb=args.cap_gb)
        print(json.dumps({"removed": removed}, ensure_ascii=False))
        return 0

    if args.cmd == "busy":
        # 与 shell 的 `if projects.py busy; then` 用法对齐：
        # 忙 -> 退出码 0（if 成立），不忙 -> 退出码 1（if 不成立）。
        # 之前写反了：连接被拒绝（不忙）返回 0，被 projects.sh 误判成“队列里还有任务”。
        return 0 if queue_busy() else 1

    if args.cmd == "validate":
        result = validate()
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0 if result["ok"] else 1

    return 1


if __name__ == "__main__":
    sys.exit(main())
