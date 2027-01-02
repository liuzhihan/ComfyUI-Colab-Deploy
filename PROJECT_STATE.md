# ComfyUI Colab Deploy 项目状态与升级路线

> 当前版本：`v0.2.0`（已验证） · 基线：`v0.1.0`
> 记录日期：2027-01-02  
> 仓库：<https://github.com/liuzhihan/ComfyUI-Colab-Deploy>  
> 在线操作手册：<https://liuzhihan.github.io/ComfyUI-Colab-Deploy/>

本文是跨对话交接用的项目状态快照。新窗口继续开发前，先读本文件、`ACCOUNT_RUNBOOK.md`、`README.md` 和最近 Git 提交记录。

## 1. 当前已冻结的基线：v0.1.0

这是第一个“完整雏形”版本，功能包括：

- Google Colab `Python 3.13.16` / PyTorch `2.11.0+cu130` / CUDA `13.0` / Tesla T4 / 运行时 `2026.10`
- GitHub 保存 ComfyUI 代码、14 个 custom nodes、部署脚本、依赖清单和版本锁
- A 主账号 Google Drive 的 `AI_ComfyUI_Master` 作为共享数据主目录
- B/C/D/E/F 等账号通过 Drive 快捷方式复用 A 的共享目录
- LocalTunnel 默认主通道，Cloudflare 备用通道
- 14 个 custom nodes、15 个版本锁仓库（含 ComfyUI）、13 个模型清单文件（约 18.93 GiB）
- `MODELS_MODE=local`，模型下载到每个 Colab 的 `/content/models`，不占 15 GB Drive 配额
- `MAX_UPLOAD_SIZE_MB=102400`（约 100 GB）
- 账号操作手册 `ACCOUNT_RUNBOOK.md` 和自动发布的 GitHub Pages 网页
- 工作流/配置备份 `Backup/` 与代码快照 `Runtime/snapshots/py313_torch211/`

已解决并写入部署的兼容问题：

1. `ComfyUI-LG_HotReload` 与当前 ComfyUI 缓存不兼容，已从节点清单和版本锁彻底移除；恢复脚本会清理正常目录与 `.disabled` 残留。
2. `QwenImage21SageAttentionT8` 在 T4（SM75）上无法运行 SageAttention 内核；`scripts/lib/patch_t8_t4.py` 会在 SM<80 时让该节点安全直通原生注意力，SM80+ 仍走 SageAttention。
3. `onnxruntime<2` 已固定进 Colab 依赖；自检会自动切到 `/content/venv/bin/python`。
4. 依赖安装状态只以当前 `/content/venv/.deps.sha256` 判断，避免共享 Drive 的全局状态让新账号误跳过安装。
5. 模型下载使用 HTTP/1.1 + 断点续传 + 重试，`curl rc=92` 可重跑 `sync_models.sh` 从 `.part` 继续。

已验证工作流基线：

- Qwen-Image-2.1 工作流已跑通。
- 同一 T4、25 步基线约 `11:42–13:38` 总耗时，采样约 `28–29 秒/步`。
- `Qwen Image 2.1 T8: full=19 cache=5 spectrum=4`
- `sage=0 kitchen=0` 是 T4 直通后的正常现象。
- 首次运行较慢来自模型首次下载/加载/内核编译，后续同会话运行才是采样性能对照基准。

## 2. 当前版本：v0.2.0（已在真实 Colab T4 上验证 · main @ 38f20cb）

目标形态（已确认的设计）：

1. 节点和 pip 依赖**全量加载**，一次装好所有项目要的东西，只叠加不卸载。
2. `configs/projects/<project_id>.json` 是项目目录：每个项目声明自己的模型、节点、工作流、测试素材。
3. 项目列表在 **Colab 单元输出**和 **ComfyUI 界面面板**两处都能看到（两个都做）。
4. 用户选择项目后，只把**该项目**的模型放进 ComfyUI 看得见的目录；切走旧项目时删掉它的模型（默认），只保留当前项目一套。
5. 切换时处理旧模型释放、缺失模型下载/校验、模型目录可见性和工作流/素材就位。
6. 兼顾 Colab T4 15 GB 显存、Colab 本地盘容量和 A 账号 Drive 15 GB 配额。

已定下来的设计决策：

- **模型隔离默认"切走即删"**：当前项目的模型放在 `Models/<target>`（路径和 v0.1.0 一模一样）；
  切走旧项目时直接 `os.remove()` 删除它的模型文件，再下载目标项目的模型。
  `/content/models` 永远只占当前项目一套（约 13~19 GiB），项目再多也不会叠加，112G Colab 本地盘够用。
- **可选缓存模式**：`MODEL_STORE_KEEP=1` 时恢复旧行为——切走的模型挪到 `Models_store/<project_id>/<target>`（同盘 rename），
  切回来直接搬回不重下；但会占两套空间，总量受 `MODEL_STORE_CAP_GB=40` 限制，超了按最久未用删整个项目缓存。
  默认 `MODEL_STORE_KEEP=0`。
- **正在跑工作流时拒绝切换**（`/queue` 有任务就返回 409 / 退出码 1），加 `--force` 可强切。
- **KandinskySR 节点进 `version.json` + `version.lock.json`**（commit `a5ab6935`），
  和其它节点同源同管；它**零 pip 依赖**（`pyproject.toml` 里 `dependencies = []`），环境叠加成本为零。
- **项目选择器节点**（`nodes/comfyui-project-loader/`）是本仓库自带的，不进上游 pin，
  由 `restore.sh` 安装，写进 `deploy_repo.txt` 指向部署仓库。
- **T4 适配**：fast 内核要 CUDA sm80+ 且有 Triton，T4 是 sm75 → 工作流里 `kernels` 固定 `exact`；
  图像/视频模型用 int8 ConvRot；视频 `window_frames=121`、`scale=2x`、`stitch=pixels`。
- **全局节点再叠加一个：`ComfyUI-Prompt-Assistant`**（yawiii，v2.0.7，commit `7c40382d`），
  提示词小助手：5 个 V3 节点（`PromptTranslate` / `PromptExpand` / `ImageCaptionNode` / `VideoCaptionNode` / `KontextPresetNode`）
  + 前端面板。**所有项目共用，不随项目切换**。pip 依赖 `httpx` / `imageio` / `imageio-ffmpeg`
  （`req_tool.py` 给裸包名加保守上界 `<1.0` / `<3.0` / `<1.0`）；前端 `comfyui-frontend-package` 继续由锁定版 ComfyUI 管（`==1.62.4`），
  不重复写入 `requirements-colab.txt`。API Key 由用户在插件面板里填，存本账号 `user/default/prompt-assistant/`，不进仓库。
  `verify_colab.py` 会检查这 5 个节点、插件 `/api/version` 和 3 个依赖的 import。

## 3. 实现进度

| # | 内容 | 状态 |
|---|---|---|
| 1 | 项目目录模型（`configs/projects/*.json`） | 已完成 |
| 2 | `scripts/projects.sh --list/--status/--plan/--use/--prune` + `scripts/lib/projects.py` | 已完成 |
| 3 | 模型可见性（搬文件方案）+ `scripts/lib/modelsync.py` | 已完成 |
| 4 | Notebook 增加“选择项目”单元（现共 10 节 / 20 格） | 已完成 |
| 5 | ComfyUI 界面项目面板（`nodes/comfyui-project-loader/`） | 已完成 |
| 6 | `verify_colab.py` 增加项目/模型/新节点检查（含 Prompt Assistant） | 已完成 |
| 7 | KandinskySR 部署 + 两个 T4 适配工作流 + 测试素材 | 已完成 |
| 8 | 全局叠加 `ComfyUI-Prompt-Assistant` v2.0.7（节点 + 依赖 + 自检 + 文档） | 已完成 |
| 9 | 账号手册与 README 更新 | 已完成 |
| 10 | **真实 Colab T4 上跑通两个工作流 + 验证项目切换 + Prompt Assistant 面板/节点** | **已完成** |
| 11 | 打 `v0.2.0` 标签 | 已完成 |

真机验证结果（2027-01-02，A 账号，Tesla T4 / Python 3.13.16 / torch 2.11.0+cu130）：

- `verify_colab.py`：`[OK] 全部自检通过`（17 个版本锁、16 个 custom_nodes + 项目选择器、Prompt Assistant 5 节点 + API 2.0.7、Qwen 13 个模型、T4 T8 Sage 直通、前端 1.62.4）。
- 项目二 Kandinsky 超分：图像工作流、视频工作流均跑通（视频 2 秒片段可通；T4 显存有限，长视频需调小 `window_frames`）。
- 项目切换：切到 Kandinsky 后 Qwen 模型被删除，`/content/models` 仅 15G；切回 Qwen 后 Kandinsky 模型被删除并重下 Qwen，`/content/models` 仅 19G；`models_store` 为空（`MODEL_STORE_KEEP=0`）。
- Prompt Assistant 面板/节点全局可用，与项目切换无关。

真机验证清单：

1. `bootstrap.sh`（只装环境，不下载模型）→ 第 5 节选 Qwen → 下 Qwen 的 13 个模型，ComfyUI 起得来，`deis_2m` / `RB_StringBridge` / `QwenImage21SageAttentionT8` 都在。
2. `projects.sh --use kandinsky-sr` → 切走 Qwen 模型、下 6 个 Kandinsky 模型（约 14.27 GiB）、界面模型下拉框只剩 Kandinsky 的。
3. 图像工作流 `workflows/kandinsky/kandinsky_image_sr_t4.json` 跑通，输出 2560x1696。
4. 视频工作流 `workflows/kandinsky/kandinsky_video_sr_t4.json` 跑通，输出 960x540 带音轨。
5. `projects.sh --use qwen21-image-edit` → 默认删掉 Kandinsky 的 6 个模型，重新下载 Qwen 的 13 个（约 18.93 GiB）；若设了 `MODEL_STORE_KEEP=1` 则从仓库搬回、不重下。

## 3.1 以后新增项目：固定规则

规则对所有项目都一样，新增项目不用改任何脚本：

1. **节点只叠加**：新节点写进 `configs/version.json` → pin 进 `version.lock.json`。`install_dependencies.sh` 自动收它的 `requirements.txt`。
2. **模型登记**：新模型写进 `configs/models_manifest.json`（`name`/`target`/`url`/`sha256`/`size`），`target` 放自己的子目录。
3. **项目清单**：复制 `configs/projects/_TEMPLATE.json` → `configs/projects/<id>.json`，填 `name`/`models`/`nodes`/`workflows`/`inputs`。
4. **校验**：`bash scripts/projects.sh --validate`（查模型在不在 manifest、target 撞不撞车、节点在不在 version.json、文件在不在、default 是否唯一）。
5. **切换**：`bash scripts/projects.sh --use <id>`，切走旧项目的模型会被删除（默认），再自动下载目标项目的模型；
   设 `MODEL_STORE_KEEP=1` 时旧模型改为挪进 `Models_store/<id>/` 保留。

说明文档：`configs/projects/README.md`。

## 4. 当前仓库重要文件

| 文件 | 作用 |
|---|---|
| `ACCOUNT_RUNBOOK.md` | A 主账号与 B–F 普通账号完整操作手册 |
| `README.md` | 项目说明、部署、恢复、故障排查 |
| `ComfyUI-Colab.ipynb` | Colab 操作入口 |
| `configs/version.json` | ComfyUI + 16 个 custom nodes 仓库地址（含全局的 Prompt Assistant / KandinskySR） |
| `configs/version.lock.json` | 17 个仓库固定 commit |
| `configs/models_manifest.json` | 21 个模型登记表（Qwen 13 + Kandinsky 8） |
| `configs/projects/*.json` | 项目清单（两个项目 + `_TEMPLATE.json` 新项目模板） |
| `configs/projects/README.md` | 新增项目的固定流程与规则 |
| `configs/baseline/v0.1.0/` | v0.1.0 基线冻结（节点锁 + 模型清单） |
| `nodes/comfyui-project-loader/` | ComfyUI 界面里的项目选择面板（本仓库自带节点） |
| `workflows/kandinsky/` | Kandinsky 两个 T4 适配工作流（+ upstream 原版对照） |
| `assets/kandinsky/` | Kandinsky 测试图 / 测试视频 |
| `configs/colab.env` | 运行时、隧道、模型模式、上传上限等 |
| `requirements/requirements-colab.txt` | Colab 额外依赖，含 `onnxruntime<2`（Prompt Assistant 的 `httpx`/`imageio`/`imageio-ffmpeg` 由其节点 requirements 自动收集，`req_tool.py` 只给裸包名加 `<1.0`/`<3.0` 上界） |
| `scripts/bootstrap.sh` | 恢复 + 安装依赖（默认不下载模型；`--with-models` 才按当前项目下模型） |
| `scripts/select_project.sh` | 交互选择项目：列出项目并等你输入编号，再下载对应模型 |
| `scripts/restore.sh` | GitHub/快照恢复，清理废弃节点，应用 T4 补丁，装项目选择器 |
| `scripts/launch.sh` | 启动 ComfyUI 与 LocalTunnel/Cloudflare |
| `scripts/projects.sh` | 项目选择：`--list/--status/--plan/--use/--prune/--validate` |
| `scripts/sync_models.sh` | 模型下载/校验，可加 `--project <id>` |
| `scripts/freeze_baseline.sh` | 冻结当前环境（pip freeze + 节点锁 + 模型清单） |
| `scripts/lib/projects.py` / `scripts/lib/modelsync.py` | 项目装配 + 模型下载核心 |
| `scripts/lib/make_kandinsky_workflows.py` | 从上游生成 T4 适配工作流 |
| `scripts/verify_colab.py` | 完整自检 |
| `scripts/snapshot.sh` / `scripts/backup.sh` | Drive 快照与备份 |
| `scripts/lib/patch_t8_t4.py` | T4 SageAttention 安全直通补丁 |
| `scripts/build_docs_site.py` | Markdown → 静态网页生成 |
| `.github/workflows/pages.yml` | 推送 `main` 后自动构建/发布 GitHub Pages |
| `docs-site/style.css` / `docs-site/app.js` | 网页样式与交互 |

## 5. 新对话如何无缝衔接

### 5.1 必须在同一个项目文件夹中打开

新对话仍打开本地项目目录：

```text
E:\project\ComfyUI-Colab-Deploy
```

确保工作目录一致即可共享同一份 Git 仓库、脚本、配置和未提交改动。若换电脑或换路径，先 clone：

```powershell
git clone https://github.com/liuzhihan/ComfyUI-Colab-Deploy.git
cd ComfyUI-Colab-Deploy
git fetch --tags
```

### 5.2 新对话第一条消息直接发这段

```text
项目目录：E:\project\ComfyUI-Colab-Deploy
基线版本：v0.1.0
请先阅读仓库根目录的 PROJECT_STATE.md、ACCOUNT_RUNBOOK.md、README.md，
并执行 git status、git log -5 --oneline、git tag --list。
当前阶段目标是“节点和环境全加载，模型按项目动态加载”：
启动后列出项目列表，用户选择项目后只加载对应模型。
在修改任何节点/依赖/脚本前，先说明方案并确认，不要破坏 v0.1.0 的已验证环境。
```

### 5.3 新对话开始前建议执行的本地命令

```powershell
git status
git log -5 --oneline
git tag --list
```

如果工作区有未提交改动，先告诉新代理这些改动属于谁、是否需要保留；不要直接丢弃。

## 6. 新窗口工作约束

- 不要自动升级 `configs/version.lock.json`；上游有新提交只表示可测试，不代表要升级。
- 任何节点/依赖/脚本变更都要在真实 Colab T4 上验证后，再更新快照和版本标签。
- 不要把模型提交到 GitHub；不要提交 Google/GitHub 凭据、Cookie、Token、公开隧道 URL。
- 不要把模型放进 Drive，除非用户升级 Drive 空间或明确改变 `MODELS_MODE`；当前模型放 `/content/models`。
- 每个新账号首次使用仍需 A 共享 `AI_ComfyUI_Master` 并创建 Drive 快捷方式。
- 重要输出已集中写入 A 账号 Drive 的 `AI_ComfyUI_Master/Outputs/`。

## 7. 版本记录规则

- `v0.1.0`：当前第一个完整雏形基线。
- `v0.2.0`：节点和环境全量叠加（含 Prompt Assistant、KandinskySR、项目选择器），模型按项目动态加载；默认切走旧项目即删旧模型（`MODEL_STORE_KEEP=0`），可选 `MODEL_STORE_KEEP=1` 保留会话内缓存；Notebook 第 5 节交互选择项目；已在真实 Colab T4 上验证两个项目。
- 以后每完成一组可验证的功能（例如项目目录、动态模型加载、Notebook 交互），更新 `PROJECT_STATE.md`、提交并打新标签；必要时创建 GitHub Release。
- 网页发布不需要手动触发：推送 `main` 后 `.github/workflows/pages.yml` 自动更新在线手册。
