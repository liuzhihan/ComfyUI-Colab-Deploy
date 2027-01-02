# 项目清单（configs/projects/）

每个项目一个 `<id>.json`。文件名以 `_` 开头的（比如 `_TEMPLATE.json`）会被忽略。

## 规则（所有项目一样）

1. **节点和 pip 依赖只叠加**：新项目要的节点写进 `configs/version.json` 的 `custom_nodes`，
   并在 `version.lock.json` 里 pin 住 commit。所有项目共用同一份环境，谁也不卸载谁。
   节点**不分项目**：装一次就全工作流可用，项目清单里的 `nodes` 只是“这个项目来自哪些节点”的说明，不控制加载。
   当前全局节点 = v0.1.0 的 14 个 + `ComfyUI-Prompt-Assistant`（提示词小助手）+ `ComfyUI-KandinskySR`（超分）
   + 本仓库自带的 `comfyui-project-loader`（项目选择器）。
2. **模型按项目动态走**：每个项目在 `models` 里列出自己用到的模型（名字必须在
   `configs/models_manifest.json` 里登记过）。切到该项目时，只把这批模型放进 `Models/`，
   切走旧项目时**默认直接删除旧项目的模型**（`MODEL_STORE_KEEP=0`），再下载目标项目的模型，
   所以 `/content/models` 永远只占当前项目一套。若设 `MODEL_STORE_KEEP=1`，旧模型改为挪到
   `Models_store/<项目id>/` 缓存（切回秒切不重下，但会占两套空间，总量受 `MODEL_STORE_CAP_GB=40` 限制）。
3. **一个项目一个模型命名空间**：不同项目的模型 `target` 路径不能撞车。建议放子目录，例如
   `diffusion_models/kandinsky-sr/xxx.safetensors`。

## 加一个新项目的步骤

### 1) 节点（只加不删）

```bash
# 编辑 configs/version.json，往 custom_nodes 里加一条：
#   { "name": "ComfyUI-XXX", "url": "https://github.com/OWNER/ComfyUI-XXX.git", "ref": "" }
# 然后把它 pin 进 version.lock.json（或跑 scripts/pin_versions.sh）
```

节点自己声明 pip 依赖的（仓库里有 `requirements.txt`），`install_dependencies.sh` 会自动收集安装；
没有 `requirements.txt` 的（像 ComfyUI-KandinskySR）就零成本。

### 2) 模型（登记到 models_manifest.json）

往 `configs/models_manifest.json` 的 `models` 里加条目：

```json
{
  "name": "xxx.safetensors",
  "target": "diffusion_models/my-project/xxx.safetensors",
  "url": "https://huggingface.co/.../resolve/main/xxx.safetensors",
  "sha256": "……",
  "size": 123456789,
  "note": "干什么用的"
}
```

sha256 / size 从 HuggingFace 的 `lfs.oid` / `size` 拿：
`https://huggingface.co/api/models/<repo>/tree/main?recursive=1`。
如果模型要用新的模型类别目录，把目录名加进 `model_dirs`。

### 3) 项目清单

复制 `_TEMPLATE.json` 成 `<新项目id>.json`，改 `id` / `name` / `models` / `nodes` / `workflows` / `inputs`。
`default` 只能是 `false`（默认项目只能有一个，现在是 `qwen21-image-edit`）。

### 4) 工作流与测试素材

工作流放 `workflows/<项目>/`，素材放 `assets/<项目>/`，在项目清单里登记相对路径。
`projects.sh --use <id>` 会把它们复制到 ComfyUI 的输入目录和前端工作流库。

### 5) 校验并切过去

```bash
bash scripts/projects.sh --validate          # 自洽性检查：模型/节点/文件都在不在
bash scripts/projects.sh --plan <id>         # 看缺哪些模型、多大
bash scripts/projects.sh --use <id>          # 切过去（缺的自动下载）
```

`--validate` 会检查：模型是否都在 manifest 里、不同项目的 target 是否撞车、节点是否都在
`version.json` 里、工作流/素材文件是否存在、是否恰好只有一个 default 项目。

## 现在的两个项目

| id | 名称 | 模型 | 大小 |
|---|---|---|---|
| `qwen21-image-edit` | Qwen-2.1-图像编辑（默认） | 13 个 | 18.93 GiB |
| `kandinsky-sr` | Kandinsky 图片视频超分放大 | 6 个 | 14.27 GiB |
