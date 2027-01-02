# v0.1.0 基线快照（项目一「Qwen-2.1-图像编辑」的复原依据）

这份目录是 **v0.1.0（commit d0b9488）** 那套已验证环境的冻结记录。
项目一被选中时，用它保证环境跟以前**逐项一致**，只多一层选择。

| 文件 | 内容 |
|---|---|
| `nodes.json` | ComfyUI + 14 个 custom_nodes 的仓库地址与锁定 commit（从 `v0.1.0:configs/version.json` / `version.lock.json` 提取） |
| `models.json` | 13 个 Qwen-Image-2.1 相关模型的 url / sha256 / size / 落地路径（从 `v0.1.0:configs/models_manifest.json` 提取） |
| `baseline.json` | 汇总：ComfyUI commit、节点数、模型数、模型总体积 |
| `runtime.json` | 冻结时所在机器的 python / torch / CUDA 信息 |
| `requirements.freeze.txt` | 冻结时 venv 的完整 `pip freeze`（**需要在 Colab 上跑一次 `scripts/freeze_baseline.sh v0.1.0` 才会生成**） |

## 怎么复原

节点和依赖本来就是按 `configs/version.json` + `configs/version.lock.json` 装的，
所以复原项目一只要：

1. `bash scripts/restore.sh` —— 节点按 lock 检出（ComfyUI 0.50.0 + 14 个节点）
2. `bash scripts/install_dependencies.sh` —— 依赖按 `requirements/requirements-colab.txt` + 各节点 requirements 装
3. `bash scripts/projects.sh --use qwen21-image-edit` —— 模型按 `models.json` 下载到对应路径
4. `bash scripts/bootstrap.sh --from-snapshot` —— 如果 Drive 上有匹配的代码快照，走快照更快

`models.json` 里的 `target` 就是模型最终要放的位置，和 v0.1.0 一模一样
（例如 `diffusion_models/qwen_image_2.1_int8_convrot.safetensors`）。

## 重新冻结

```bash
bash scripts/freeze_baseline.sh v0.1.0          # 当前工作区
bash scripts/freeze_baseline.sh v0.2.0          # 下一个版本
```

`configs/baseline/` 是生成物，确认无误后再提交进 git。
