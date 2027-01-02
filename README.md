# ComfyUI-Colab-Deploy

在 Google Colab（Python 3 / T4 GPU / 运行时 2026.10）上，用**多个 Google 账号轮换**快速拉起同一套 ComfyUI 环境。

多账号日常操作、维护和故障处理见独立手册：[ACCOUNT_RUNBOOK.md](ACCOUNT_RUNBOOK.md)。

在线阅读：[ComfyUI Colab 多账号操作手册](https://liuzhihan.github.io/ComfyUI-Colab-Deploy/)

项目状态、基线版本和下一阶段“按项目动态加载模型”的升级路线见：[PROJECT_STATE.md](PROJECT_STATE.md)。

**项目选择**：节点和 pip 依赖**全量加载**，**模型按项目动态切换**。目前有两个项目：
`Qwen-2.1-图像编辑`（默认，就是原来那套，一模一样）和 `Kandinsky 图片视频超分放大`。
切项目用 `bash scripts/projects.sh --use <项目id>`，或在 ComfyUI 界面右上角的「项目」面板里点。
默认**切走旧项目就删掉旧模型**，只保留当前项目一套（`/content/models` 永远只占一套模型的空间）；
想会话内缓存旧项目、切回秒切，可设 `MODEL_STORE_KEEP=1`。

```
GitHub（ComfyUI 源码 + 16 个 custom_nodes + 脚本 + 配置 + 项目清单）
        │  git clone / fetch（每个新会话只拉小文件，几十秒）
        ▼
Colab 临时运行时（/content/ComfyUI + /content/venv，每次会话清空）
        │  按运行时指纹隔离，复用系统 torch 2.11.0+cu130 / Python 3.13.16
        ▼
Google Drive / AI_ComfyUI_Master（模型、wheelhouse、Runtime 状态/快照、输出、账号隔离目录、备份）
```

## 为什么换账号也能快

Colab 每次会话本地盘都会清空，所以“快”不靠保留 `/content`，而靠三件事：

1. **GitHub 只存代码**：ComfyUI + 节点每次 `git clone --depth 1` 或 `fetch --depth 1`，体积小、稳定、可回滚到 `version.lock.json` 里的 commit。
2. **Drive 存大文件和状态**：
   - `Models/`：模型只下一份，所有账号共用（ComfyUI 通过 `--models-directory` 直接读 Drive）。
   - `wheelhouse/py313_torch211/`：依赖 wheel 缓存，第二个账号安装时走本地缓存。
   - `Runtime/state/py313_torch211/`：保存最近一次成功安装的元数据，并用于标记快照；是否跳过 pip 只由当前实例的 `/content/venv/.deps.sha256` 决定，避免账号间串用状态。
   - `Runtime/snapshots/py313_torch211/`：打包好的 ComfyUI 目录，`restore.sh --from-snapshot` 直接解压，跳过 git。
   - `Accounts/<COMFY_ACCOUNT>/`：每个账号独立的 `user/input/logs`，互不覆盖工作流和设置。
3. **不重装 torch / numpy**：`/content/venv` 用 `--system-site-packages` 继承 Colab 预装的 torch 2.11.0+cu130 / CUDA 13.0，只装 ComfyUI 和节点额外依赖。

## 目录结构

```
ComfyUI-Colab-Deploy
├── ComfyUI-Colab.ipynb          # 在 Colab 里打开这个，从上到下运行
├── configs/
│   ├── colab.env                # 运行参数（账号标签、端口、隧道、运行时指纹…）
│   ├── version.json             # ComfyUI + 16 个 custom_nodes 的地址
│   ├── version.lock.json        # 17 个仓库的 commit 锁定（保证所有账号一致）
│   ├── models_manifest.json     # 模型登记表（目标路径 / 下载 URL / sha256）
│   ├── projects/                # 项目清单（每个项目用什么模型/节点/工作流）
│   └── baseline/v0.1.0/         # v0.1.0 基线快照（项目一的复原依据）
├── nodes/comfyui-project-loader/  # 本仓库自带的节点：界面里的项目选择面板
├── workflows/kandinsky/         # 项目二的 T4 适配工作流（+ upstream 原版对照）
├── assets/kandinsky/            # 项目二的测试图 / 测试视频
├── requirements/requirements-colab.txt   # 节点 requirements 之外统一控制的额外包
├── scripts/
│   ├── bootstrap.sh             # 一键：restore + install
│   ├── restore.sh               # GitHub -> /content/ComfyUI（可选 --from-snapshot）
│   ├── install_dependencies.sh  # 建 venv、过滤 requirements、安装、写状态指纹、同步 wheelhouse
│   ├── launch.sh                # 启动 ComfyUI（后台/--fg/--stop/--status）+ localtunnel/cloudflared
│   ├── snapshot.sh              # 把 /content/ComfyUI 打成快照放 Drive
│   ├── backup.sh                # 把工作流/配置/仓库打包到 Drive/Backup
│   ├── pin_versions.sh          # 写 version.lock.json
│   ├── doctor.sh                # 体检（可加 --check-urls）
│   ├── select_project.sh        # 交互选择项目：列出项目并等你输入编号，再下载对应模型
│   ├── sync_models.sh           # 按 models_manifest 下载缺失模型 + sha256 校验（可加 --project）
│   ├── projects.sh              # 项目选择：--list / --status / --plan / --use / --prune
│   ├── freeze_baseline.sh       # 冻结当前环境（pip freeze + 节点锁 + 模型清单）
│   ├── verify_colab.py          # Colab 端环境/模型/节点/API 自检（含 Prompt Assistant）
│   ├── upload_repo.sh           # 首次把仓库推到 GitHub（需要 GITHUB_TOKEN）
│   └── lib/{common.sh, req_tool.py, make_notebook.py, projects.py, modelsync.py}
└── .gitattributes / .gitignore
```

Drive 侧（首次 `bootstrap.sh` 自动创建）：

```
MyDrive/AI_ComfyUI_Master
├── Models/{checkpoints,loras,controlnet,embeddings,diffusion_models,vae,text_encoders,clip_vision,upscale_models,latent_upscale_models,ultralytics/bbox}
├── Models_store/<项目id>/         # 仅 MODEL_STORE_KEEP=1 时使用：切走项目的模型缓存（默认切走直接删）
├── wheelhouse/py313_torch211/
├── Runtime/{state/py313_torch211, snapshots/py313_torch211, sessions, mirrors, bin}
│   └── state/py313_torch211/project/project.json   # 当前选中的项目
├── Accounts/<COMFY_ACCOUNT>/{user,input,logs}
├── Outputs/
└── Backup/
```

## 一次性准备（主账号）

### 1. 创建 GitHub 仓库并推送

在 GitHub 建一个私有仓库 `ComfyUI-Colab-Deploy`，然后本地（或 Colab 终端）执行：

```bash
GITHUB_TOKEN=ghp_xxx bash scripts/upload_repo.sh OWNER/ComfyUI-Colab-Deploy
```

没有 token 也可以手动：

```bash
git init -b main
git add -A && git commit -m "init"
git remote add origin https://github.com/OWNER/ComfyUI-Colab-Deploy.git
git push -u origin main
```

> 模型、venv、wheel、`__pycache__` 已被 `.gitignore` / `.gitattributes` 排除，不要提交进 GitHub。

### 2. 模型放哪（两种模式）

`configs/colab.env` 的 `MODELS_MODE` 决定模型位置：

- `local`（当前默认）：模型下载到 Colab 本地盘 `/content/models`，**不占 Drive 配额**。`bootstrap.sh` 默认**不下载模型**；你在第 5 节用 `select_project.sh` 选定项目后，才只下载该项目那批（Qwen 13 个文件约 18.93 GiB；Kandinsky 6 个文件约 14.27 GiB，另 2 个 bf16 可选件约 11.4 GiB）。基础 3 个 Qwen 文件来自 `Comfy-Org/Qwen-Image-2.1`（约 17.3 GB），其余是 LoRA / YOLO。
- `drive`：模型放 `MyDrive/AI_ComfyUI_Master/Models/`，所有账号共享一份；Drive 只有 15GB 时放不下（需升级）。
- 上传上限：`configs/colab.env` 的 `MAX_UPLOAD_SIZE_MB`（默认 `102400`，即 100GB），`launch.sh` 会传 `--max-upload-size`。

Drive 模式对应路径：

```
diffusion_models/qwen_image_2.1_int8_convrot.safetensors
vae/qwen_image_2.1_vae_bf16.safetensors
text_encoders/qwen3vl_8b_int8_convrot.safetensors
ultralytics/bbox/face_yolov8n.pt
```

`configs/models_manifest.json` 已填好 13 个模型的 HuggingFace 直链、文件大小和 sha256，`bash scripts/sync_models.sh` 会按清单下载并校验。

### 3. 检查版本锁

```bash
bash scripts/pin_versions.sh --check   # 只读：检查上游 HEAD 是否移动，不修改 lock
```

`configs/version.lock.json` 已经固定了 17 个仓库的 commit，所有账号都按 lock 检出。`--check` 显示 `changed` 只表示上游有新提交；不要为了追新而改动已经跑通的环境。确认需要升级时再执行 `bash scripts/pin_versions.sh`，检查差异、提交并测试。

## 日常使用（每个账号 / 每次新会话）

1. 用浏览器登录该账号打开 `ComfyUI-Colab.ipynb`（从 GitHub 打开）。
2. 运行时 -> 更改运行时类型：Python 3 + T4 GPU。
3. 第 1 格：挂载 Drive。
4. 第 2 格：直接跑，拉取脚本（仓库是 public，不需要任何 GitHub 凭据；改回 private 才需要 Colab Secrets `GH_TOKEN`）。
5. 第 4 格：`bash scripts/bootstrap.sh`。
   - 首次：git clone + pip 安装（约 3~8 分钟），结束后状态指纹写到 Drive。
   - 之后同账号/其它账号（清单没变）：跳过 pip，只 git 同步（几十秒）。
6. 第 5 格：`bash scripts/launch.sh`，拿到 `https://xxxx.loca.lt`。
7. 用完：`bash scripts/launch.sh --stop`，或在 Colab 里“断开并删除运行时”。

> **默认隧道是 localtunnel（loca.lt）**：纯 Python 实现，不依赖 Node.js。启动后会验证公网 `/api/system_stats` 确实返回 200，验证失败则自动切到 cloudflared（`--protocol http2`，最多重试 3 次）。也可以手动指定：
>
> ```bash
> TUNNEL=localtunnel bash scripts/launch.sh     # 主通道（默认）
> TUNNEL=cloudflared bash scripts/launch.sh     # 备用通道
> TUNNEL=auto bash scripts/launch.sh            # 先 localtunnel，失败自动切 cloudflared
> TUNNEL=none bash scripts/launch.sh            # 只开本地，用 Colab 内置代理
> ```
>
> **loca.lt 首次打开会有一个“Tunnel website ahead!”提示页**，要求填 `Tunnel Endpoint IP`（就是当前 Colab 的公网 IP）。`launch.sh` 启动时会把 IP 打印出来（`Tunnel Endpoint IP：34.42.65.29` 这种），填进去点 Continue 即可；同一浏览器 7 天内只需填一次。`bash scripts/launch.sh --status` 也会回显 `公网 URL（localtunnel）` 和 `Tunnel Endpoint IP`。
>
> 再不行还有 **Colab 内置端口代理**（你上次看到的那种“通道”，不经过任何隧道）：
>
> ```python
> from google.colab import output
> output.serve_kernel_port_as_iframe(8188, height='100%')
> ```
>
> 前提是 ComfyUI 已在本机 8188 跑着（`LISTEN_ADDR=127.0.0.1`，默认如此）。或者 `TUNNEL=none bash scripts/launch.sh` 只开本地，再用 iframe 嵌入。

命令行等价：

```bash
COMFY_ACCOUNT=auto bash scripts/bootstrap.sh
bash scripts/launch.sh
bash scripts/launch.sh --status
bash scripts/launch.sh --stop
```

## 多账号共享 Drive 的正确姿势

主账号：右键 `AI_ComfyUI_Master` -> 共享 -> 输入其它 Google 账号邮箱 -> 权限选 **编辑者**（其它账号需要写 `Accounts/`、`Runtime/state/`、`wheelhouse/`、`Outputs/`）。

其它账号：打开共享邮件里的链接 -> 在“共享给我”里右键 `AI_ComfyUI_Master` -> **添加快捷方式到“我的云端硬盘”**（根目录）。`resolve_master` 会找到 `/content/drive/MyDrive/AI_ComfyUI_Master` 这个快捷方式目录（Drive 在 Colab 里把快捷方式呈现为同名目录）。

账号隔离：`COMFY_ACCOUNT="auto"` 时，每个账号第一次运行会在自己的 `MyDrive` 根目录生成 `.comfy_colab_account`（如 `acc_9f2a1c`），之后固定使用 `Accounts/acc_9f2a1c/{user,input,logs}`。想手动指定就 `COMFY_ACCOUNT=work bash scripts/launch.sh` 或在笔记本里 `echo work > /content/.comfy_account`。

> **并发提示**：Google 账号轮换通常意味着旧会话已经到期；如果两个账号的 Colab 同时在跑，它们会共用同一份 `Models/`、`Outputs/`、`wheelhouse/`，`mark_session` 会打印 12 小时内启动过的其它账号作为提醒。`Runtime/state` 的写入是最后写入者生效，一般无碍，但不要让两个会话同时跑 `install_dependencies.sh --force`。

## 运行时指纹

`detect_runtime` 用当前 `python3` 算出 `py<主次版本>_torch<主次版本>`，你给的 Colab 2026.10 是：

```
Python 3.13.16 + torch 2.11.0+cu130 + CUDA 13.0 + Tesla T4  ->  py313_torch211
```

与 `configs/colab.env` 的 `EXPECTED_RUNTIME="py313_torch211"` 不一致时：

- 默认 `STRICT_RUNTIME="0"`：只告警，并自动切到独立目录 `Runtime/.../py<xx>_torch<yy>`，不会污染旧环境；
- `STRICT_RUNTIME="1"`：直接中止，强制你回到 2026.10 运行时。

Colab 如果升级了运行时（比如 Python 3.14 / torch 2.14），改 `EXPECTED_RUNTIME` 或把 `STRICT_RUNTIME` 打开即可，旧账号的 wheelhouse/快照不会被误用。

## 依赖安装规则（install_dependencies.sh）

- venv：`/content/venv`，`python3 -m venv --system-site-packages`，继承系统 torch/torchvision/torchaudio/numpy。
- 过滤：ComfyUI、各节点 `requirements.txt`、`requirements-colab.txt` 里的 `torch` / `torchvision` / `torchaudio` / `numpy` / `triton` / `nvidia-*` / `flash-attn` 一律跳过，不重装。
- 替换：`opencv-python` / `opencv-contrib-python` -> `opencv-python-headless`（Colab 无显示器，避免 `libGL.so.1` 报错）。
- 去重：按规范化包名跨文件去重，先出现的版本约束生效；过滤/去重/替换明细写到 `$VENV_DIR/.reqs/report.txt`。
- 安装器：**固定用 venv 自带的 pip**。实测 uv 0.14 在 `--system-site-packages` 的 venv 里看不到系统 torch/numpy，会把 `torch 2.16.0+cpu` 装进 venv 覆盖 Colab 的 CUDA torch（`USE_UV` 字段保留但不再启用）。
- 版本上限：`req_tool.py` 的 `EXTRA_CONSTRAINTS` 会给裸包名加保守上界（`tokenizers<1.0`、`transformers<6.0`、`diffusers<1.0`、`numba<0.70` 等），避免上游新主版本破坏 2026.10 运行时。
- 缓存：pip HTTP 缓存在 `/content/.cache/pip`；`WHEELHOUSE_SYNC=1` 时安装结束后按日志里的 `包==版本` 用 `pip download --no-deps` 把 `.whl` 落到 `Drive/wheelhouse/py313_torch211/`（首次约 2~3 分钟；只想快点启动可设 `WHEELHOUSE_SYNC=0`）。
- 复用：安装成功后写 `/content/venv/.deps.sha256`；只有当前实例的 venv 指纹与清单一致才跳过。新会话或新账号没有本地指纹，会创建自己的 venv 并让 pip 补齐缺失依赖。`--force` 强制重装；Drive 上的 `Runtime/state/` 只记录最近一次成功安装供快照标记。
- 不跑节点 `install.py`（`RUN_INSTALL_PY=0`）。`ComfyUI-Impact-Pack/install.py` 会删掉自带 subpack 并下载 375MB SAM；它的 `requirements.txt` 已经由脚本安装。

## 快照 / 缓存 加速（可选，但推荐）

环境跑通后，在第一个账号里：

```bash
bash scripts/snapshot.sh          # 打包 /content/ComfyUI -> Drive/Runtime/snapshots/py313_torch211/
bash scripts/snapshot.sh --list
```

其它账号新会话：

```bash
bash scripts/bootstrap.sh --from-snapshot   # 解压快照 + 检查/补装依赖（通常直接跳过 pip）
```

快照保留最近 3 份（`SNAPSHOT_KEEP`）。注意：快照只含 ComfyUI 代码和节点，不含 `/content/venv` 与模型；如果依赖清单变了，`install_dependencies.sh` 会按新清单补装。

## 模型下载 / 校验

```bash
bash scripts/sync_models.sh --dry-run   # 看清单里哪些缺
bash scripts/sync_models.sh             # 下载缺失的（断点续传，校验 sha256）
bash scripts/sync_models.sh --verify    # 只校验已有文件
bash scripts/sync_models.sh --project kandinsky-sr   # 只同步某个项目用到的模型
```

已存在的模型不会重下；`sha256` 留空的条目只检查文件存在。

## 项目选择（节点全量加载，模型按项目走）

环境是**静态叠加**的：ComfyUI + 16 个 custom_nodes + pip 依赖一次装好，所有项目共用，谁也不卸载谁。
**模型是动态的**：ComfyUI 只看得到当前项目的那批文件。

节点不分项目：**提示词小助手**（`ComfyUI-Prompt-Assistant` v2.0.7，翻译/润色扩写/图片视频反推/提示词收藏）
和 `ComfyUI-KandinskySR` 都是全局加载的，任何项目、任何工作流都能直接搜到、直接连线。只有模型会被切走。
小助手的 API Key 在它自己的配置面板里填，存在本账号的 `user/default/prompt-assistant/`，不写进仓库；`backup.sh` 也会跳过这个目录，不进 Drive 共享备份包。

```bash
bash scripts/projects.sh --list              # 有哪些项目
bash scripts/projects.sh --status            # 当前是哪个
bash scripts/projects.sh --plan kandinsky-sr # 某个项目缺哪些模型
bash scripts/projects.sh --use kandinsky-sr  # 切过去（缺的现场下载）
bash scripts/projects.sh --prune             # 默认清掉残留缓存；MODEL_STORE_KEEP=1 时按上限（40GB）清理
bash scripts/select_project.sh               # 交互：列出项目并等你输入编号，再按选择下载模型
```

ComfyUI 已经启动时，`--use` 会让服务进程自己换：卸掉显存里的旧模型、搬模型文件、清模型列表缓存，
**不用重启 ComfyUI**；前端刷新一下页面，模型下拉框就换成新项目的了。正在跑工作流时会拒绝切换（先停掉）。

也可以直接用 ComfyUI 界面右上角的「项目」面板（下拉 + 切换按钮），效果一样。

Colab 笔记本第 5 节也是交互的：运行后列出项目并**等你输入编号**（1 = Qwen-2.1-图像编辑，2 = Kandinsky；
必须输入编号 1 或 2 才会继续），再按你的选择调用 `projects.sh --use`，加载对应那批模型。

模型是怎么隔离的：`Models/` 里只放当前项目的文件。默认（`MODEL_STORE_KEEP=0`）切走项目时**直接删除**旧项目的模型文件，
再下载目标项目的模型，所以任何时刻只占一套模型的空间（`/content/models` 约 13~19 GiB，不会随项目数量叠加，112G 盘够用）。
如果设了 `MODEL_STORE_KEEP=1`，则旧行为：切走的挪到 `Models_store/<项目id>/`（同盘 rename，不复制），
切回来直接搬回不重下，但会同时占用当前项目 + 旧项目缓存（总量受 `MODEL_STORE_CAP_GB=40` 限制，超了按最久未用清理）。
Drive 模式同理。

| 项目 | 模型 | 说明 |
|---|---|---|
| `qwen21-image-edit`（默认） | 13 个，18.9GB | 原来的 Qwen-2.1 图像编辑那套，行为与 v0.1.0 完全一致 |
| `kandinsky-sr` | 6 个，14.27 GiB | Kandinsky 图像 x2/x4、视频 x2/x2.25/x4 超分；工作流在 `workflows/kandinsky/` |

## 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| `找不到 Drive 目录 AI_ComfyUI_Master` | 没挂载 Drive，或其它账号没把共享文件夹添加快捷方式到“我的云端硬盘”根目录 |
| 提示 `运行时指纹 ... 不一致` | Colab 运行时变了；确认运行时是 2026.10，或改 `EXPECTED_RUNTIME` |
| `import torch` 失败 | 运行时选成了 CPU/TPU；改为 T4 GPU 后重开 |
| 节点 import 报 `libGL.so.1` | 某个节点 requirements 写了 `opencv-python`；`req_tool.py` 已替换成 headless，重跑 `install_dependencies.sh --force` |
| 节点报 `numpy` 版本不兼容 | 确认没有把 numpy 装进 `/content/venv`；`req_tool.py` 已过滤 numpy。若确实需要改版本，在 `requirements-colab.txt` 里显式写并调整过滤逻辑 |
| `trycloudflare.com` 链接打不开 | 备用 cloudflared 隧道没有真正注册：`bash scripts/launch.sh --stop && bash scripts/launch.sh`；或看 `Accounts/<acc>/logs/cloudflared.log`。默认应使用 localtunnel：`TUNNEL=localtunnel bash scripts/launch.sh` |
| `loca.lt` 打开显示 “Tunnel website ahead!” 511 | 正常：loca.lt 的反滥用提示页，把页面上显示的 IP 填进输入框（或直接点 `endpoint-ip` 复制）。这个 IP 就是 `launch.sh` 打印的 `Tunnel Endpoint IP`；同一浏览器 7 天内只需填一次。脚本/API 调用方可以带 `bypass-tunnel-reminder` 请求头跳过 |
| `loca.lt` 提示 502 / 连接很慢 | localtunnel 免费服务端有并发限制，`LT_CONNS`（默认 8）是客户端并发隧道数；也可以临时切换：`TUNNEL=cloudflared bash scripts/launch.sh` |
| ComfyUI 启动超时 | 看 `Accounts/<acc>/logs/comfyui.log` 最后 40 行；常见是节点缺依赖，单独重跑 `install_dependencies.sh --force` |
| 运行工作流报 `cache_key_set` / `KeyError` / `Event loop is closed` | 旧版 `ComfyUI-LG_HotReload` 与当前 ComfyUI 缓存不兼容；该节点已从部署清单彻底移除。更新仓库后重跑 `restore.sh` 并重启，脚本会清理正常目录和 `.disabled` 残留 |
| `QwenImage21SageAttentionT8` 报 `SageAttention is not installed` 或 Triton SM75 编译错误 | SageAttention 内核要求 SM80+，T4(SM75) 无法运行。更新仓库后重跑 `restore.sh`，脚本会给 T8 插件应用安全直通补丁（节点保留但自动使用原生注意力），确认自检显示 `T8 T4 Sage fallback: OK`，再重启 ComfyUI |
| KSampler 报缺少采样器 `deis_2m` / `res_2m` | 这是 RES4LYF 节点注册的采样器名（不是 ComfyUI 内置）。`version.json` 已加入 `RES4LYF`，跑一次 `restore.sh`（或 `bootstrap.sh`）后重启 `launch.sh`；日志里应有 `[OK] RES4LYF @ ...` 和 `(RES4LYF) Importing beta samplers.` |
| 想只在本机看（不开公网） | `TUNNEL=none bash scripts/launch.sh` |
| 隧道进程状态/URL | `bash scripts/launch.sh --status`（同时列出 cloudflared 与 localtunnel 两个 URL 及 Endpoint IP） |
| GitHub 仓库 URL 有误 | `bash scripts/doctor.sh --check-urls` 会逐个 `git ls-remote` 检查 `version.json` 里 17 个仓库 |
| 找不到 `✨Prompt Translate` / `✨Prompt Enhance` / `✨Image Caption (VLM)` 等节点 | 重跑 `scripts/restore.sh`（会按 lock 检出 `ComfyUI-Prompt-Assistant`）、`scripts/install_dependencies.sh`，重启 `launch.sh`；`verify_colab.py` 会逐项检查这 5 个节点 |
| 提示词小助手面板能出来但请求报错 | 先在插件设置里填好 API Key（或本地 Ollama 地址）；`httpx`/`imageio`/`imageio-ffmpeg` 缺失时 `verify_colab.py` 会报出来 |
| 切项目后模型下拉框还是旧的 | 刷新一下 ComfyUI 页面；`bash scripts/projects.sh --status` 确认当前项目 |
| Kandinsky 超分报显存不够 | T4 只有 15GB：图像用 int8 模型（不要换 bf16），视频 `window_frames` 调小（121 或更低）、`scale` 用 2x |
| Kandinsky 超分很慢/内核报错 | T4 是 sm75，跑不了 fast 内核，工作流里已经固定 `kernels=exact`。这是预期行为（exact 是参考实现的算术，慢但准） |
| Kandinsky 视频流程报 `stitch=latent needs kernels=fast` | `stitch=latent` 只在 fast 内核下可用；exact 下节点自动回退成 pixels，属正常提示 |

## 安全提醒

- `cloudflared` quick tunnel 与 `localtunnel`（loca.lt）的 URL 都是公开可达的，**没有鉴权**；知道链接的人可以提交任务、看输出。用完即 `--stop` 或断开 Colab 运行时。不要把 URL 发到公开群。
- 仓库当前为 public；若改回 private，`GH_TOKEN` 只放 Colab Secrets 或本机环境变量，不要写进 `configs/`（`configs/colab.local.env`、`*.token` 已被 `.gitignore` 忽略）。
- 共享 Drive 文件夹给其它账号时选“编辑者”；模型很大，不要给“查看者”以外的陌生账号。
