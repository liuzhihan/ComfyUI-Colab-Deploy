#!/usr/bin/env python3
"""生成 ComfyUI-Colab.ipynb（保持 JSON 结构简单、可被 nbformat 校验）。"""
import json
import os
import sys


def md(text):
    return {"cell_type": "markdown", "metadata": {}, "source": text.strip("\n").splitlines(True)}


def code(text):
    return {
        "cell_type": "code",
        "execution_count": None,
        "metadata": {},
        "outputs": [],
        "source": text.strip("\n").splitlines(True),
    }


CELLS = [
    md("""
# ComfyUI Colab 一键部署（多账号轮换）

**架构**：GitHub（代码/脚本/配置） + Google Drive（模型/缓存/输出/账号状态） + Colab 临时运行时（T4 GPU / Python 3 / 运行时 2026.10）

**使用顺序**：从上到下依次运行每个单元格即可。

- 首次用主账号：仓库已设为 public，直接从上到下跑第 1~6 格即可（第 2 格的 `REPO_URL` 已填好）。
- 换其它账号：把主账号的 `AI_ComfyUI_Master` 共享给该账号（在对方 Drive 的“共享给我”里给 `AI_ComfyUI_Master` 建快捷方式放到“我的云端硬盘”根目录），然后同样从上到下跑第 1~6 格即可，不需要任何 GitHub 凭据。
- 每个账号的 `user/input/logs` 由 `COMFY_ACCOUNT`（默认 `auto`）自动隔离，互不覆盖；模型、输出、wheelhouse 共用。
"""),
    md("## 1. 挂载 Google Drive 并确认 GPU 运行时"),
    code("""
# 挂载 Drive（首次会弹授权，按提示点完即可）
from google.colab import drive
drive.mount('/content/drive')

# 看看当前 GPU（应显示 Tesla T4）；没有就菜单：运行时 -> 更改运行时类型 -> T4 GPU
!nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader
!python3 -c "import sys, torch; print(sys.version.split()[0], torch.__version__, torch.cuda.is_available(), torch.version.cuda)"
"""),
    md("""
## 2. 拉取部署脚本

仓库已设为 **public**，直接用 HTTPS 克隆即可，不需要任何 GitHub 凭据，也不需要配置 Colab Secrets。
如果以后改回 private，把 PAT 放进 Colab Secrets（左侧钥匙图标，名字 `GH_TOKEN`，勾 `repo` 权限），下面的代码会自动用它拼 URL。
"""),
    code("""
import os, subprocess

REPO_URL = "https://github.com/liuzhihan/ComfyUI-Colab-Deploy.git"
REPO_DIR = "/content/ComfyUI-Colab-Deploy"

# 仓库是 public：下面的 GH_TOKEN 逻辑默认不会触发（读不到就跳过），保留只为以后改回 private
try:
    from google.colab import userdata
    tok = userdata.get('GH_TOKEN')
    if tok and REPO_URL.startswith('https://github.com/'):
        REPO_URL = REPO_URL.replace('https://github.com/', f'https://x-access-token:{tok}@github.com/', 1)
except Exception as e:
    print('未使用 Colab Secrets（public 仓库不需要，可忽略）:', e)

if os.path.isdir(os.path.join(REPO_DIR, '.git')):
    !git -C {REPO_DIR} fetch --depth 1 origin main && git -C {REPO_DIR} reset --hard origin/main
else:
    !git clone --depth 1 {REPO_URL} {REPO_DIR}

!chmod +x {REPO_DIR}/scripts/*.sh
!ls -la {REPO_DIR}/scripts
"""),
    md("""
## 3. 运行环境体检

确认 GPU、Python/torch、Drive 主目录、模型清单是否就绪。

> **首次运行（账号 A）**：Drive 里还没有 `AI_ComfyUI_Master`，doctor 会报 `[FAIL] 找不到 Drive 目录 AI_ComfyUI_Master`，这是预期的（doctor 只读、不建目录）。直接跑第 4 格 `bootstrap.sh`，它会创建主目录和全部子目录。
>
> **其它账号（B/C…）**：主账号已经建好并共享了 `AI_ComfyUI_Master`，你需要先在“我的云端硬盘”根目录给它建快捷方式，doctor 才会通过。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!bash {REPO_DIR}/scripts/doctor.sh
"""),
    md("""
## 4. 一键部署（首次会安装依赖，约 3~8 分钟；之后换账号走快照/缓存会快很多）

`bootstrap.sh` 会：探测运行时指纹 -> 找 Drive -> 同步 GitHub 上的 ComfyUI 与 16 个 custom_nodes（含提示词小助手 Prompt Assistant）-> 装上项目选择器 -> 创建 `/content/venv`（继承 Colab 的 torch）-> 过滤安装依赖（固定用 pip，不重装 torch/numpy）-> 记录状态。**这一步不下载任何模型**，模型要等下一节你选完项目后再按选择下载（想旧行为按当前项目直接下，可加 `--with-models`）。

`ComfyUI-LG_HotReload` 已彻底移除，因为它的缓存 monkey patch 会让新版 ComfyUI 在运行工作流时触发 `cache_key_set KeyError`。恢复脚本会同时清理旧目录和 `.disabled` 残留。

可选：如果你在 GitHub 仓库里提交了 `configs/version.lock.json`，所有账号会按同一组 commit 检出，环境完全一致。

**模型放哪由 `configs/colab.env` 的 `MODELS_MODE` 决定**：

- `local`（默认）：模型下载到 Colab 本地盘 `/content/models`，**不占 Drive 配额**；只有你在第 5 节选定项目后才下载该项目要用的那批（Qwen 项目 13 个文件约 18.9GB，Kandinsky 项目 6 个文件约 14.27 GiB，Colab 连 HuggingFace 通常 2~5 分钟）。切项目时旧模型会被删除、再下新项目的那批（`MODEL_STORE_KEEP=0`）。
- `drive`：直接用 Drive 的 `Models/`，所有账号共享一份，但需要 Drive 有 23GB 以上空间。

上传限制由 `MAX_UPLOAD_SIZE_MB` 控制，默认 `102400`（100GB），`launch.sh` 会自动传给 ComfyUI。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!bash {REPO_DIR}/scripts/bootstrap.sh
"""),
    md("""
## 5. 选择项目（节点和环境全量加载，模型跟着项目走）

节点和 pip 依赖**始终全量加载**，一次装好所有项目要的东西；**模型按项目动态切换**。

`✨提示词小助手`（ComfyUI-Prompt-Assistant v2.0.7）也是全局节点：翻译、润色扩写、图片/视频反推、提示词收藏，所有项目、所有工作流都能用。它需要先在设置里填自己的大模型 API Key（或本地 Ollama 地址），Key 只保存在本账号的 `user/default/prompt-assistant/` 里，不会进仓库。

| 项目 | 内容 | 模型 |
|---|---|---|
| `qwen21-image-edit`（默认） | Qwen-2.1-图像编辑 —— 原来的那套，一模一样 | 13 个，约 18.9GB |
| `kandinsky-sr` | Kandinsky 图片视频超分放大 | 6 个，约 14.27 GiB |

切项目时：默认**切走旧项目就删掉旧模型**，再下载目标项目的模型，`/content/models` 永远只占当前项目一套（112G 盘不叠加）。如果设 `MODEL_STORE_KEEP=1`，则旧模型挪进模型仓库缓存、切回秒切不重下（占两套空间）。ComfyUI 正在跑工作流时会拒绝切换，先停掉再切。

下一格会列出项目并**等你输入编号**（1 = Qwen，2 = Kandinsky；必须输入编号才会继续，回车/空输入会重新提示），然后**只下载你选的那个项目的模型**——不会提前把默认项目的模型下下来。

以后加新项目也是同一套规则：节点和依赖往 `configs/version.json` 里叠加，模型往 `configs/models_manifest.json` 里登记，再复制 `configs/projects/_TEMPLATE.json` 写一份项目清单，最后 `--validate` 校验。详见 `configs/projects/README.md`。

界面右上角也有一个「项目」面板（本仓库自带的 `comfyui-project-loader` 节点），效果一样。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy

import glob, json, os, subprocess

repo = "/content/ComfyUI-Colab-Deploy"
projects = []
for path in sorted(glob.glob(repo + "/configs/projects/*.json")):
    if os.path.basename(path).startswith("_"):
        continue
    try:
        cfg = json.load(open(path, encoding="utf-8"))
    except Exception:
        continue
    if cfg.get("id"):
        projects.append(cfg)

try:
    manifest = json.load(open(repo + "/configs/models_manifest.json", encoding="utf-8"))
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

choice = ""
while not choice:
    raw = input("请输入项目编号 [1-%d]（必须输入编号，回车不选）: " % len(projects)).strip()
    if raw.isdigit() and 1 <= int(raw) <= len(projects):
        choice = projects[int(raw) - 1]["id"]
    elif raw in [p["id"] for p in projects]:
        choice = raw
    else:
        print("请输入 1-%d 之间的编号（或项目 id）。" % len(projects))

print("已选择项目：", choice)
subprocess.run(["bash", repo + "/scripts/projects.sh", "--use", choice], check=False)
subprocess.run(["bash", repo + "/scripts/projects.sh", "--status"], check=False)
"""),
    md("""
## 6. 启动 ComfyUI + 公网链接

后台启动，等 `/system_stats` 返回 200 后打印公网链接。默认走 **localtunnel**（`https://xxxx.loca.lt`，纯 Python 实现，不依赖 Node.js），并验证公网确实可以访问；失败时自动切到 cloudflared 备用通道（`https://xxxx.trycloudflare.com`）。**链接每次重启都会变，而且知道链接的人就能用你的 GPU**，用完在 Colab 里停止运行时即可失效。

**loca.lt 首次打开会看到 “Tunnel website ahead!” 提示页**，要填 `Tunnel Endpoint IP`（当前 Colab 的公网 IP，`launch.sh` 输出里已打印 `endpoint ip: x.x.x.x`，`bash scripts/launch.sh --status` 也会显示）。填一次，同一浏览器 7 天内有效。

想手动指定隧道：

```bash
TUNNEL=localtunnel bash scripts/launch.sh   # 主通道（默认）
TUNNEL=cloudflared bash scripts/launch.sh   # 备用通道
TUNNEL=auto bash scripts/launch.sh          # 先 localtunnel，失败自动切 cloudflared
TUNNEL=none bash scripts/launch.sh          # 只开本地，用下面的 Colab 内置代理
```

**两种隧道都不通时用 Colab 内置端口代理**：保持 ComfyUI 运行（上一步的 `launch.sh` 已经启动它），在**新单元格**里执行（`serve_kernel_port_as_iframe` 要求 `LISTEN_ADDR` 是 127.0.0.1，当前默认就是）：

```python
from google.colab import output
output.serve_kernel_port_as_iframe(8188, height='100%')
```

它会直接在当前 Colab 页面里嵌入 ComfyUI 界面，走的是 Colab 自己的通道，不依赖 cloudflared。想开新标签页（`proxyPort` 在 Colab 前端注入，需要浏览器里可用）则用：

```python
from google.colab import output
print(output.eval_js('google.colab.kernel.proxyPort(8188)'))
```
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!bash {REPO_DIR}/scripts/launch.sh
"""),
    md("""
## 7. 自检（运行环境、模型、节点、版本锁和 API）

会检查 GPU/torch、Drive、**当前项目**的模型、17 个版本锁、16 个 custom_nodes + 项目选择器（并确认 `ComfyUI-LG_HotReload` 无残留）、`deis_2m` 采样器、`comfyui-rb-bridge`、`QwenImage21SageAttentionT8` 节点、KandinskySR 节点、Prompt Assistant 的 5 个节点和它需要的 `httpx`/`imageio`/`imageio-ffmpeg`，以及 T4 上该 Sage 节点的安全直通补丁。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!/content/venv/bin/python {REPO_DIR}/scripts/verify_colab.py
"""),
    md("""
## 8. 备份工作流/配置，并创建运行时快照

`backup.sh` 把工作流 JSON、节点配置和脚本保存到 Drive 的 `Backup/`；`snapshot.sh` 把已安装的 ComfyUI 与 custom_nodes 保存到 Drive 的 `Runtime/snapshots/`，供新账号加 `--from-snapshot` 加速恢复。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!bash {REPO_DIR}/scripts/backup.sh
!bash {REPO_DIR}/scripts/snapshot.sh
"""),
    md("""
## 9. 检查版本锁（只读，不改文件）

`configs/version.lock.json` 已经固定了 17 个仓库的 commit。本单元格只检查上游默认分支有没有新提交，不会修改文件，也不需要 GitHub 凭据。

如果提示有 `changed`，只说明上游出现了新提交；当前这套已验证的环境仍按 lock 使用，不需要立刻升级。
"""),
    code("""
%cd /content/ComfyUI-Colab-Deploy
!bash {REPO_DIR}/scripts/pin_versions.sh --check || echo "版本锁与上游 HEAD 有差异；当前环境继续使用已固定的 lock，无需提交或升级"
"""),
    md("""
## 10. 换账号 / 重开会话时的最小操作

新会话只需要跑：**第 1 格（挂载） -> 第 2 格（拉脚本） -> 第 4 格（bootstrap，只装环境不下载模型） -> 第 5 格（选项目，按选择下载模型）-> 第 6 格（launch）**。

`bootstrap.sh` 会检测当前 `/content/venv/.deps.sha256` 与清单是否一致：同一会话重复执行时跳过 pip；新账号的本地 venv 不存在标记，会重新核对并安装缺失依赖，不会误用 Drive 上其它账号留下的安装记录。

如果第 8 步创建了匹配的快照，可以把第 4 格改成 `bash scripts/bootstrap.sh --from-snapshot`；快照版本不匹配时会自动回退 GitHub 同步。快照不包含 venv 和模型，新会话会创建本地 venv，优先复用 wheelhouse，并补齐所需依赖；模型仍然由第 5 节选完项目后按选择下载。

停止：`!bash {REPO_DIR}/scripts/launch.sh --stop`
"""),
]


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "..", "ComfyUI-Colab.ipynb")
    nb = {
        "cells": CELLS,
        "metadata": {
            "accelerator": "GPU",
            "colab": {"name": "ComfyUI-Colab.ipynb", "provenance": [], "toc_visible": True},
            "kernelspec": {"display_name": "Python 3", "name": "python3"},
            "language_info": {"name": "python"},
        },
        "nbformat": 4,
        "nbformat_minor": 0,
    }
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(nb, f, ensure_ascii=False, indent=1)
        f.write("\n")
    print("wrote", os.path.abspath(out), "cells=%d" % len(CELLS))


if __name__ == "__main__":
    main()
