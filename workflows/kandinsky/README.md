# Kandinsky 超分工作流（项目二）

| 文件 | 说明 |
|---|---|
| `kandinsky_image_sr_t4.json` | 图像超分 x4，T4 适配版（主用） |
| `kandinsky_video_sr_t4.json` | 视频超分 x2，T4 适配版（主用） |
| `upstream/kandinsky_image_sr.json` | 上游原版，只做对照 |
| `upstream/kandinsky_video_sr.json` | 上游原版，只做对照 |

上游：<https://github.com/PedroMarinhoDev/ComfyUI-KandinskySR/tree/main/example_workflows>

## 和上游的差别（以及为什么）

| 改动 | 原因 |
|---|---|
| 图像 transformer 换成 `int8_convrot` | bf16 版峰值显存约 12GB，T4 只有 15GB，容易 OOM；int8 版约 7GB |
| 视频 DiT 换成 `int8_convrot` | 同上，int8 版 2.0GB / bf16 版 3.2GB |
| `kernels`: `fast` → `exact` | fast 内核要 **CUDA sm80+ 且有 Triton**（节点里 `available(device)` 判的是 `get_device_capability() >= (8, 0)`）。T4 是 sm75，跑不了 fast，只能走 exact（plain torch） |
| 视频 `window_frames`: 361 → 121 | T4 显存小，窗口小峰值低很多。必须是 `1 + 8k`，121 = 1 + 8×15 |
| `stitch` 保持 `pixels` | `stitch=latent` 要求 `kernels=fast`；exact 下节点会打 warning 并自动回退成 pixels，写死更诚实 |
| 输入素材换成本仓库自带 | 上游引用的 `image_c_640x424.png` / `kandinsky_vsr_airship_768x512.mkv` 仓库里没有 |
| `LoadVideo` 只留 `file` 一个输入 | 对齐 ComfyUI 0.50 的 schema（upload 变成 Combo 内置能力） |

改完用 `python3 scripts/lib/make_kandinsky_workflows.py <上游目录> <输出目录>` 重新生成。

## 测试素材

| 文件 | 内容 |
|---|---|
| `assets/kandinsky/test_image_640x424.png` | 640x424，来自 Kandinsky-SR-ComfyUI 的 showcase 原图裁切 |
| `assets/kandinsky/test_video_480x270.mp4` | 480x270 / 24fps / 73 帧（= 1+8×9）/ 带静音音轨，由上面那张图做缓慢推近生成 |

`scripts/projects.sh --use kandinsky-sr` 会把这两个素材复制到 ComfyUI 的输入目录，
并把两个工作流复制到前端的 workflow 库里。

## 跑之前先确认

- 当前项目是 `kandinsky-sr`（`bash scripts/projects.sh --status`）
- 模型齐了（`bash scripts/projects.sh --plan kandinsky-sr`）
- 显存够：图像约 7GB，视频 480x270 x2 约 8~10GB（T4 15GB 够用）
- 视频用 `SaveVideo` 的 `format=auto`：Colab T4 有 NVENC，优先走硬件编码；没有就退回 x264
