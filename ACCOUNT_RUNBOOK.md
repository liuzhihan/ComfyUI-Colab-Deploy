# ComfyUI Colab 多账号操作手册

> 核验日期：2027-01-01  
> 部署仓库：<https://github.com/liuzhihan/ComfyUI-Colab-Deploy>  
> 当前远端版本：`580283e`

在线版本：<https://liuzhihan.github.io/ComfyUI-Colab-Deploy/>

网页版会在 `main` 分支更新后自动重新构建；收藏在线地址即可查看最新操作手册。

## 0. 先记住这套系统怎么分工

- **GitHub**：保存 ComfyUI 代码、16 个自定义节点（全部全局叠加）、部署脚本、依赖清单、模型清单、项目清单和版本锁。
- **A 账号 Google Drive**：保存共享主目录 `AI_ComfyUI_Master`，包括模型下载记录、工作流备份、运行时快照、输出文件和账号日志。
- **Colab 临时盘**：每个账号每次新会话都有自己的 `/content`。里面的 `/content/ComfyUI`、`/content/venv`、`/content/models` 会随运行时会话结束而清空。
- **A 账号是共享主目录的所有者**：负责把 `AI_ComfyUI_Master` 共享给 B/C/D/E/F。
- **B/C/D/E/F 是使用者**：首次通过“共享给我 → 添加快捷方式到我的云端硬盘根目录”使用 A 的目录；之后每次会话按相同命令启动。
- **输出集中保存**：所有账号生成的图片/视频都会写到 A 账号的 `AI_ComfyUI_Master/Outputs/`，便于统一管理。
- **模型默认放 Colab 本地盘**：当前 `MODELS_MODE=local`，不占 A 的 15 GB Drive 配额，但每次新 Colab 会话都要重新下载。
- **节点和依赖全量加载，模型按项目动态加载**：项目一 `Qwen-2.1-图像编辑`（默认，13 个模型约 18.93 GiB）；项目二 `Kandinsky 图片视频超分放大`（6 个模型约 14.27 GiB）。切项目用 `bash scripts/projects.sh --use <项目id>`，或在 ComfyUI 右上角「项目」面板里点。
- **节点不分项目**：提示词小助手 `ComfyUI-Prompt-Assistant`（翻译 / 润色扩写 / 图片视频反推 / 提示词收藏，5 个节点 + 界面面板）和 `ComfyUI-KandinskySR` 都是全局节点，任何项目、任何工作流都能用。只有模型会随项目切换。
- **上传限制已放宽**：`MAX_UPLOAD_SIZE_MB=102400`，即单文件上限约 100 GB，由 `launch.sh` 自动传入 ComfyUI。
- **同一时间只操作一个账号的 Colab 会话**，避免多人同时更新快照或覆盖共享状态。

---

## 一、A 账号：主账号流程

### 1. A 账号首次初始化（通常只需一次）

1. 用 A 账号登录 <https://colab.research.google.com/>。
2. 新建笔记本，设置运行时：
   - Python 3
   - T4 GPU
   - 运行时版本 `2026.10`
3. A 账号使用自己的 `MyDrive`，不需要给自己共享或创建快捷方式。
4. 按下面“A 账号每次新会话流程”执行。
5. 初始化成功并验证工作流后，执行一次 `backup.sh` 和 `snapshot.sh`。
6. 如果还要使用 B/C/D/E/F，在 Google Drive 中把 `AI_ComfyUI_Master` 共享给这些账号，权限选 **编辑者**。

### 2. A 账号每次新会话流程

每次 Colab 运行时被清空或重新打开，都按以下顺序执行。

#### 第 1 格：挂载 Drive 并确认 T4

```python
from google.colab import drive
drive.mount('/content/drive')

!nvidia-smi --query-gpu=name,memory.total --format=csv,noheader
!python3 -c "import sys, torch; print(sys.version.split()[0], torch.__version__, torch.cuda.is_available(), torch.version.cuda)"
```

预期看到 `Tesla T4`、`True`、`13.0`。

#### 第 2 格：克隆或更新部署仓库

```python
import os

repo = "/content/ComfyUI-Colab-Deploy"
if os.path.isdir(os.path.join(repo, ".git")):
    !git -C {repo} pull --ff-only origin main
else:
    !git clone --depth 1 https://github.com/liuzhihan/ComfyUI-Colab-Deploy.git {repo}

%cd /content/ComfyUI-Colab-Deploy
!git log -1 --oneline
```

#### 第 3 格：从 A 账号 Drive 最新快照恢复环境（bootstrap）

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/bootstrap.sh --from-snapshot
```

它会依次完成：

- 找到 `MyDrive/AI_ComfyUI_Master/Runtime/snapshots/py313_torch211/` 最新快照；
- 恢复 ComfyUI 与 16 个自定义节点（含 `ComfyUI-Prompt-Assistant` 提示词小助手、`ComfyUI-KandinskySR`）+ 项目选择器；
- 应用 T4 Sage 安全直通补丁；
- 创建 `/content/venv` 并安装依赖；
- **不下载模型**；等你运行第 4 格选择项目后，按所选项目下载对应模型并校验 SHA-256（Qwen 13 个 / Kandinsky 6 个）。

如果 A 的 Drive 暂时没有可用快照，脚本会自动回退到 GitHub 恢复代码，但速度会稍慢。

#### 第 4 格：选择项目（交互输入编号后才下载对应模型）

```python
%cd /content/ComfyUI-Colab-Deploy
# 直接运行笔记本第 5 节（select_project.sh）：会列出项目并等你输入编号
#   1 = Qwen-2.1-图像编辑（默认）
#   2 = Kandinsky 图片视频超分放大
# 输入 1 或 2 回车；直接回车 = 默认项目
```

也可以在命令行自己切：

```python
%cd /content/ComfyUI-Colab-Deploy
PROJECT = "kandinsky-sr"          # 或 "qwen21-image-edit"
!bash scripts/projects.sh --use {PROJECT}
```

不跑这一格就没有模型（`bootstrap.sh` 默认不下载模型）；选完后只下载你选的项目那一套。
切项目只换模型：默认切走旧项目就删掉旧模型，再下载目标项目的模型（只保留当前项目一套）；节点和依赖不动。

#### 第 5 格：启动 ComfyUI 和 LocalTunnel

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh
```

等待输出：

```text
[ OK ] ComfyUI 已就绪：http://127.0.0.1:8188
[ OK ] 公网 URL（localtunnel）：https://....loca.lt
Tunnel Endpoint IP：x.x.x.x
```

打开新的 LocalTunnel 地址；首次访问按页面提示填入本次输出的 `Tunnel Endpoint IP`。每次重启 URL 都会变化。

> **提示词小助手**（`ComfyUI-Prompt-Assistant` v2.0.7）已经在环境里，打开 ComfyUI 后右上角会出现小助手按钮，节点菜单 `✨Prompt Assistant` 分类下能看到 5 个节点。它不是本项目专属：Qwen 工作流和 Kandinsky 工作流都能直接用它。第一次使用在它自己的设置里填你的大模型 API Key（或本地 Ollama 地址）；Key 存在当前账号的 `user/default/prompt-assistant/`，不会进 GitHub，`backup.sh` 也会跳过这个目录，不进 Drive 共享备份包。

#### 第 6 格：自检（推荐）

```python
%cd /content/ComfyUI-Colab-Deploy
!/content/venv/bin/python scripts/verify_colab.py
```

预期关键输出：

```text
active project: qwen21-image-edit | Qwen-2.1-图像编辑
summary: project=qwen21-image-edit total=13 missing=0 bad_size=0
KSampler samplers: 65 | deis_2m: True
comfyui-rb-bridge: LOADED
QwenImage21SageAttentionT8: LOADED
ProjectSelector: LOADED
KandinskySR: LOADED
T8 T4 Sage fallback: OK
[OK] 全部自检通过
```

### 3. A 账号日常使用

- 打开 `launch.sh` 打印的 LocalTunnel 地址使用 ComfyUI。
- 第一次运行工作流较慢，包含模型首次加载和首次编译；同一会话第二次运行才是采样速度对比基准。
- 在 ComfyUI 中保存工作流后，工作流 JSON 会进入 A 的 Drive 账号目录。
- 图片、视频等生成结果自动保存到：

```text
/content/drive/MyDrive/AI_ComfyUI_Master/Outputs/
```

- 只生成图片/视频、没有改环境或工作流时，不需要每次手动备份，输出会实时写入 Drive。

### 4. A 账号使用后的维护

#### 只改了工作流并保存

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/backup.sh
```

#### 改了节点、依赖、脚本、补丁或环境

不要直接在 ComfyUI Manager 或 venv 里长期手工安装。先联系维护者把改动写入 GitHub，然后在一个账号中执行：

```python
%cd /content/ComfyUI-Colab-Deploy
!git pull --ff-only origin main
!bash scripts/launch.sh --stop
!bash scripts/restore.sh
!WHEELHOUSE_SYNC=0 bash scripts/install_dependencies.sh
!bash scripts/launch.sh
!/content/venv/bin/python scripts/verify_colab.py
```

确认自检通过后，再生成最终备份和快照：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/backup.sh
!bash scripts/snapshot.sh
```

### 5. A 账号共享给新账号

只在新增 B/C/D/E/F 时操作：

1. A 打开 Google Drive，右键 `AI_ComfyUI_Master`。
2. 选择“共享”，输入新账号邮箱。
3. 权限选择 **编辑者**。
4. 通知新账号在“共享给我”中把该文件夹创建为快捷方式，放到其“我的云端硬盘”根目录。

### 6. A 账号停止使用

先在 ComfyUI 中停止正在运行的任务，然后执行：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --stop
```

之后可在 Colab 选择“运行时 → 断开连接”或“断开并删除运行时”。A 的 Drive 数据不会丢；Colab 临时盘里的模型和 venv 会清空。

---

## 二、B/C/D/E/F 账号：普通账号流程

### 1. 每个普通账号首次配置（只做一次）

1. 确认 A 已把 `AI_ComfyUI_Master` 共享给该账号，权限为“编辑者”。
2. 用该账号登录 Google Drive，打开“共享给我”。
3. 右键 `AI_ComfyUI_Master` → **添加快捷方式到“我的云端硬盘”**，放在根目录。
4. 确认“我的云端硬盘”根目录下能看到 `AI_ComfyUI_Master`，不要新建同名的独立普通文件夹。
5. 用该账号打开 Colab，选择 Python 3、T4 GPU、运行时 `2026.10`。
6. 运行下面“B/C/D/E/F 每次新会话流程”。

快捷方式建好后会一直保留，以后同一账号不需要再次共享或创建快捷方式。

### 2. B/C/D/E/F 每次新会话流程

与 A 账号基本相同，区别只是 Drive 数据来自 A 的共享快捷方式。

#### 第 1 格：挂载 Drive、确认共享目录和 T4

```python
from google.colab import drive
drive.mount('/content/drive')

!nvidia-smi --query-gpu=name,memory.total --format=csv,noheader
!python3 -c "import sys, torch; print(sys.version.split()[0], torch.__version__, torch.cuda.is_available(), torch.version.cuda)"

import os
shared_root = '/content/drive/MyDrive/AI_ComfyUI_Master'
print('shared folder visible:', os.path.isdir(shared_root))
if os.path.isdir(shared_root):
    print('entries:', sorted(os.listdir(shared_root)))
```

预期看到：

```text
shared folder visible: True
entries: ['Accounts', 'Backup', 'Models', 'Outputs', 'Runtime', 'wheelhouse']
```

#### 第 2 格：克隆或更新部署仓库

```python
import os

repo = "/content/ComfyUI-Colab-Deploy"
if os.path.isdir(os.path.join(repo, ".git")):
    !git -C {repo} pull --ff-only origin main
else:
    !git clone --depth 1 https://github.com/liuzhihan/ComfyUI-Colab-Deploy.git {repo}

%cd /content/ComfyUI-Colab-Deploy
!git log -1 --oneline
```

#### 第 3 格：从共享快照恢复环境

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/bootstrap.sh --from-snapshot
```

看到下面这句才算完成：

```text
bootstrap 完成。下一步：bash scripts/launch.sh
```

#### 第 4 格：选择项目（可选）

```python
%cd /content/ComfyUI-Colab-Deploy
# 运行笔记本第 5 节，按提示输入编号（1=Qwen，2=Kandinsky，回车=默认）
```

不跑就是默认项目 `qwen21-image-edit`，和以前一样。切项目只换模型，节点和依赖不动。

#### 第 5 格：启动

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh
```

打开新打印的 LocalTunnel URL，首次填入本次 `Tunnel Endpoint IP`。

#### 第 6 格：自检（推荐）

```python
%cd /content/ComfyUI-Colab-Deploy
!/content/venv/bin/python scripts/verify_colab.py
```

看到 `[OK] 全部自检通过` 后再运行工作流。

### 3. B/C/D/E/F 日常使用

- 工作流、节点、模型的使用方式与 A 完全一致。
- 所有输出仍会写入 A 的 `AI_ComfyUI_Master/Outputs/`，不会写到该账号独立的输出目录。
- 每个账号的日志、user、input 目录由脚本自动隔离在：

```text
/content/drive/MyDrive/AI_ComfyUI_Master/Accounts/<COMFY_ACCOUNT>/
```

- 新会话在选完项目后只下载**所选项目**的模型（Qwen 13 个约 18.93 GiB；`kandinsky-sr` 6 个约 14.27 GiB）到该账号自己的 `/content/models`，这是 Colab 临时盘，不是 Drive。

### 4. B/C/D/E/F 使用后的维护

- 仅生成图片/视频：不需要备份，输出已经写入 A 的 Drive。
- 保存了新的工作流：建议由当前账号执行：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/backup.sh
```

- 有节点/依赖/脚本/模型清单变更：不要在普通账号中自行改环境，联系维护者更新 GitHub；等更新推送后，由维护者指定一个账号执行：

```python
%cd /content/ComfyUI-Colab-Deploy
!git pull --ff-only origin main
!bash scripts/launch.sh --stop
!bash scripts/restore.sh
!WHEELHOUSE_SYNC=0 bash scripts/install_dependencies.sh
!bash scripts/launch.sh
!/content/venv/bin/python scripts/verify_colab.py
```

确认通过后再由该账号执行一次：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/backup.sh
!bash scripts/snapshot.sh
```

### 5. B/C/D/E/F 停止使用

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --stop
```

然后断开或删除 Colab 运行时。A 的 Drive 数据、输出和快照不会丢；该账号的 `/content/models` 和 `/content/venv` 会清空。

---

## 三、通用日常命令速查

### 查看状态

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --status
```

### 只重启 ComfyUI 和隧道

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --stop && bash scripts/launch.sh
```

重启后 URL 会变化。

### 查看日志

先找到当前账号目录：

```python
!ls /content/drive/MyDrive/AI_ComfyUI_Master/Accounts
```

再查看对应日志，例如账号 `acc_xxxxxx`：

```python
!tail -n 80 /content/drive/MyDrive/AI_ComfyUI_Master/Accounts/acc_xxxxxx/logs/comfyui.log
```

### 检查模型是否完整

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/projects.sh --plan qwen21-image-edit     # 看缺哪些（missing 那一列）
!bash scripts/sync_models.sh --verify --project qwen21-image-edit
```

### 切换项目（模型跟着换，节点和依赖不动）

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/projects.sh --list                 # 有哪些项目
!bash scripts/projects.sh --status               # 当前是哪个
!bash scripts/projects.sh --plan kandinsky-sr    # 某个项目缺哪些模型
!bash scripts/projects.sh --use kandinsky-sr     # 切过去（缺的现场下载）
!bash scripts/projects.sh --use qwen21-image-edit  # 切回默认项目（默认会删掉当前项目模型并重新下载 Qwen 的 13 个）
```

ComfyUI 已经在跑的时候，`--use` 会让服务进程自己换（卸载显存里的旧模型 + 搬文件 + 清模型列表缓存），不用重启；
切完刷新一下浏览器页面，模型下拉框就变了。正在跑工作流时会拒绝切换，先点停止。
界面右上角也有一个「项目」面板，效果一样。

### 检查版本锁（只读，不修改）

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/pin_versions.sh --check || echo "上游有更新，但当前环境继续使用固定版本，不要自动升级"
```

### 列出快照

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/snapshot.sh --list
```

### 模型或依赖下载中断后继续

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/projects.sh --use kandinsky-sr
```

`--use` 会把缺的模型补下（已保留的 `.part` 自动断点续传，完成后校验 SHA-256）。
只想重下当前项目的模型：`bash scripts/sync_models.sh --project <项目id>`。

---

## 四、什么时候需要备份

### 新增第三个/第四个项目的固定做法

规则永远一样：**节点和依赖只叠加，模型按项目动态走**。

1. 节点：把新节点加进 `configs/version.json` 的 `custom_nodes`，并在 `configs/version.lock.json` 里 pin 住 commit。
   节点自带的 `requirements.txt` 会被 `install_dependencies.sh` 自动收集安装；没有的就零成本。
2. 模型：把新模型登记进 `configs/models_manifest.json`（`name` / `target` / `url` / `sha256` / `size`）。
   `target` 放自己的子目录，别和已有项目撞车（例如 `diffusion_models/my-project/xxx.safetensors`）。
3. 项目：复制 `configs/projects/_TEMPLATE.json` 成 `configs/projects/<新项目id>.json`，
   填 `name` / `models` / `nodes` / `workflows` / `inputs`。`default` 保持 `false`。
4. 工作流放 `workflows/<项目>/`，素材放 `assets/<项目>/`，在项目清单里登记。
5. 校验并切换：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/projects.sh --validate
!bash scripts/projects.sh --plan my-new-project
!bash scripts/projects.sh --use my-new-project
```

详细说明见 `configs/projects/README.md`。老项目不用动，节点环境继续叠加，模型继续按选择走。

---

## 四、什么时候需要备份

| 操作 | 是否需要手动备份 |
|---|---|
| 只运行工作流并生成图片/视频 | 不需要，输出已实时保存到 `Outputs/` |
| 修改并保存工作流 | 执行 `backup.sh` |
| 新增/更新节点、依赖、脚本、T4 补丁 | 先提交 GitHub，再执行 `restore.sh`、依赖安装、自检，最后 `backup.sh` + `snapshot.sh` |
| 只关闭 Colab、停止使用 | 不需要额外备份；Drive 已有内容会保留 |
| 想替换现有快照 | 验证成功后执行 `snapshot.sh` |

`backup.sh` 和 `snapshot.sh` 都可以在 ComfyUI 运行时执行，不会中断当前工作流。

---

## 五、常见故障处理

### 1. `503 - Tunnel Unavailable` 或公网地址打不开

先确认 ComfyUI 本机是否活着：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --status
!curl -sS -o /dev/null -w "local HTTP %{http_code}\n" http://127.0.0.1:8188/api/system_stats
```

- 若 `local HTTP 200`：ComfyUI 正常，只需重启隧道：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --stop
!bash scripts/launch.sh
```

- 若 LocalTunnel 仍不稳定，改用 Cloudflare 备用通道：

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/launch.sh --stop
!TUNNEL=cloudflared bash scripts/launch.sh
```

- 若本机也连不上：ComfyUI 进程已退出，直接重新运行 `!bash scripts/launch.sh`。只有提示 `/content/ComfyUI` 或 `/content/venv` 不存在时，才重新运行 `bootstrap.sh --from-snapshot`。

### 2. 运行工作流时缺少模型

```python
%cd /content/ComfyUI-Colab-Deploy
!bash scripts/sync_models.sh
!bash scripts/sync_models.sh --verify
```

如果某次下载报 `curl: (92)`，重跑同一命令会从 `.part` 继续，不要手动删除 `.part`。

### 3. 离开电脑时怕 Colab 闲置断开

- 让电脑保持不休眠、Colab 标签页保持打开。
- Chrome 可将 `colab.research.google.com` 设为始终允许保持活动。
- 在 ComfyUI 启动后，可以保留一个正在运行的保活单元格：

```python
import time
from datetime import datetime

while True:
    print(datetime.now().strftime("%Y-%m-%d %H:%M:%S"), "keepalive", flush=True)
    time.sleep(60)
```

- 免费 Colab 仍有会话时长和闲置回收限制，保活单元格不能突破平台限制；重要任务优先使用 Colab Pro 后台执行。

### 4. Colab 达到使用时长自动退出

- Colab 临时盘里的 `/content/ComfyUI`、`/content/venv`、`/content/models` 会丢失。
- A 的 Drive 中 `Outputs/`、`Backup/`、`Runtime/snapshots/`、`Accounts/` 会保留。
- 有可用配额后重新打开 Colab，按对应账号的“每次新会话流程”重新挂载、拉仓库、`bootstrap.sh --from-snapshot`、`launch.sh` 即可。

### 5. `QwenImage21SageAttentionT8` 出现 SM75 / SageAttention 提示

- 当前环境是 T4（SM75），SageAttention 的硬件内核要求 SM80+。
- 部署脚本会在 T4 上让该节点安全直通原生注意力。
- 日志出现 `passing the model through unchanged` 或 `sage=0` 是正常现象，不是错误；不要安装 SageAttention 2.x。

---

## 六、快速判断：A 与 B/C/D/E/F 的唯一区别

| 项目 | A 账号 | B/C/D/E/F 账号 |
|---|---|---|
| 首次共享 | A 负责把 `AI_ComfyUI_Master` 共享给别人 | 接收共享，并在“我的云端硬盘”根目录创建快捷方式 |
| 每次挂载路径 | `/content/drive/MyDrive/AI_ComfyUI_Master` | 同一个路径，通过快捷方式指向 A 的目录 |
| 每次启动命令 | 挂载 → 拉仓库 → `bootstrap.sh --from-snapshot` → `launch.sh` | 完全相同 |
| 输出位置 | A 的 `AI_ComfyUI_Master/Outputs/` | 实际写入 A 的 `AI_ComfyUI_Master/Outputs/` |
| 模型位置 | 各自 Colab 的 `/content/models` | 各自 Colab 的 `/content/models` |
| 备份/快照 | 可执行，写入 A 的 Drive | 可执行，实际写入 A 的 Drive |
| 账号隔离 | `Accounts/` 下自动分目录 | `Accounts/` 下自动分目录 |

只要 A 的共享链接和 B/C/D/E/F 的快捷方式不变，后续每次新会话都不需要重新配置共享关系。
