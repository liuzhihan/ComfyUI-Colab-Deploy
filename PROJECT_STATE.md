# ComfyUI Colab Deploy 项目状态与升级路线

> 基线版本：`v0.1.0`  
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

## 2. 下一阶段目标（尚未实现，待新窗口继续）

用户计划继续扩展节点，以运行更多类型的工作流，但 Colab 本地盘和 Drive 空间有限，不能一次加载全部模型。目标形态：

1. 保留现有节点和基础环境全量加载。
2. 维护一个项目/工作流目录（project catalog），每个项目声明所需节点、依赖和模型清单。
3. ComfyUI 启动后，向用户输出一张可选项目列表。
4. 用户选择某个项目后，只动态加载该项目需要的模型，不把其它项目的大模型全部放入 `/content/models`。
5. 项目切换时处理旧模型释放、缺失模型下载/校验、ComfyUI 模型目录可见性和工作流加载。
6. 需要兼顾 Colab T4 15 GB 显存、Colab 本地盘容量和 A 账号 Drive 15 GB 配额。

尚未确定、开工前需要与用户确认的设计点：

- 项目列表展示在 Colab 输出、ComfyUI 自定义节点/面板，还是两者都有。
- 模型是首次选择时下载到 `/content/models`，还是保留在 Drive/外部缓存并按需复制；当前 `MODELS_MODE=local`。
- 切换项目时是否自动停止当前工作流、清理未使用模型，以及是否保留最近使用的模型缓存。
- 项目元数据的格式：建议 `configs/projects/<project_id>.json` 或 `configs/projects.json`，记录 `workflow`、`nodes`、`models`、`vram_gb`、`notes`。
- 是否需要项目级工作流目录、模型分组和校验（sha256）。
- 是否需要兼容现有 `configs/models_manifest.json` 的 13 个模型作为默认项目。

## 3. 建议的实现顺序

1. **先建立项目目录模型**：在 `configs/` 下设计项目 manifest，不破坏现有 `models_manifest.json`。
2. **增加项目列表命令**：例如 `scripts/projects.sh --list`，读取项目目录并输出编号、名称、所需模型、预计大小、当前已加载状态。
3. **增加项目选择/加载命令**：例如 `scripts/projects.sh --use <id>`，只下载并校验该项目模型，写入当前项目状态。
4. **处理模型可见性**：ComfyUI 的 `--models-directory` 需要能按项目看到对应模型；评估符号链接、独立模型根目录或动态目录切换，避免重复占用本地盘。
5. **接入 Notebook**：在 `ComfyUI-Colab.ipynb` 增加“列出项目 → 选择项目 → 加载模型 → 启动 ComfyUI”的单元格。
6. **接入自检**：`verify_colab.py` 增加当前项目、模型完整性、节点依赖检查。
7. **更新账号手册和 Pages**：`ACCOUNT_RUNBOOK.md` 增加项目选择流程，推送后自动更新网页。
8. **在真实 T4 上做一次项目切换和完整工作流验证**，通过后再打下一个版本标签（建议 `v0.2.0`）。

## 4. 当前仓库重要文件

| 文件 | 作用 |
|---|---|
| `ACCOUNT_RUNBOOK.md` | A 主账号与 B–F 普通账号完整操作手册 |
| `README.md` | 项目说明、部署、恢复、故障排查 |
| `ComfyUI-Colab.ipynb` | Colab 操作入口 |
| `configs/version.json` | ComfyUI + 14 个 custom nodes 仓库地址 |
| `configs/version.lock.json` | 15 个仓库固定 commit |
| `configs/models_manifest.json` | 当前 13 个模型清单与校验 |
| `configs/colab.env` | 运行时、隧道、模型模式、上传上限等 |
| `requirements/requirements-colab.txt` | Colab 额外依赖，含 `onnxruntime<2` |
| `scripts/bootstrap.sh` | 恢复 + 安装依赖 + 同步模型 |
| `scripts/restore.sh` | GitHub/快照恢复，清理废弃节点，应用 T4 补丁 |
| `scripts/launch.sh` | 启动 ComfyUI 与 LocalTunnel/Cloudflare |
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
- 以后每完成一组可验证的功能（例如项目目录、动态模型加载、Notebook 交互），更新 `PROJECT_STATE.md`、提交并打新标签；必要时创建 GitHub Release。
- 网页发布不需要手动触发：推送 `main` 后 `.github/workflows/pages.yml` 自动更新在线手册。
