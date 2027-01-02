#!/usr/bin/env python3
"""从上游 example_workflows 生成 T4 适配版工作流。

改动点（原因都写在这里，方便以后自己再调）：
  - KandinskyImageSRLoader / KandinskyVideoSRLoader 的 dit 换成 int8 ConvRot 文件
    （bf16 图像版峰值约 12GB，bf16 视频版在 T4 上更容易爆）
  - kernels: fast -> exact
    （fast 内核要 CUDA sm80+ 且有 Triton；T4 是 sm75，跑不了，只能走 exact）
  - 视频 window_frames: 361 -> 121
    （T4 只有 15GB 显存，窗口小一点峰值低很多；121 帧 = 1+8*15，符合节点要求）
  - stitch 保持 pixels
    （stitch=latent 需要 kernels=fast，exact 下会自动回退成 pixels，写死更诚实）
  - 输入素材换成仓库自带的测试图 / 测试视频
  - LoadVideo 的输入按 ComfyUI 0.50 的 schema 只留 file

用法：python3 scripts/lib/make_kandinsky_workflows.py <上游目录> <输出目录>
"""
import json
import os
import sys


IMAGE_NOTE = """## Kandinsky ImageSR 2.0：图像超分 x4（T4 适配版）

一次前向出一整块 1024px 输出瓦片（25% 重叠后融合）。无需随机种子。

| 文件 | 目录 |
|---|---|
| kandinsky_image_sr_2.0_int8_convrot.safetensors | models/diffusion_models/kandinsky-sr |
| ae.safetensors（FLUX.1 VAE） | models/vae |

- **scale**：2x 或 4x（同一个模型都支持）。
- **creativity**：0-8，4 是官方默认值，越大越会"编"细节。
- **tile_batch_size**（高级）：一次前向处理几块瓦片。
- **kernels**：这里固定 **exact**。fast 内核要 RTX 30 系以上 + Triton，T4（sm75）跑不了。
- **T4 提示**：int8 文件峰值显存约 7GB，15GB 的 T4 够用；bf16 版要 12GB，别开。

测试输入：test_image_640x424.png（仓库自带 assets/kandinsky/）。

模型：PedroMarinhoDev/Kandinsky-SR-ComfyUI · 节点：PedroMarinhoDev/ComfyUI-KandinskySR
"""


VIDEO_NOTE = """## Kandinsky 6.0 Video SR 2.0：视频超分 x2（T4 适配版）

整片先过 KVAE 编码，每块瓦片在 latent 空间放大，DiT 两步 pi-Flow 精修，KVAE 解码后融合成片，音频原样带走。

| 文件 | 目录 |
|---|---|
| kandinsky6_vsr_2.0_distilled2steps_int8_convrot.safetensors | models/diffusion_models/kandinsky-sr |
| kandinsky_kvae_3d_2.0_t4s16_bf16.safetensors | models/vae/kandinsky-sr |
| kandinsky6_sr_latent_upscaler_x2_bf16.safetensors | models/latent_upscale_models/kandinsky-sr |

- **scale**：2x / 2.25x / 4x。
- **seed 42**：官方参考默认值；tile i 用 seed + i。
- **overlap 0.2**：瓦片之间至少重叠的比例，越大越平滑、越慢。
- **encoder auto**：优先 NVENC，退回 x264。
- **kernels**：这里固定 **exact**。fast 内核要 RTX 30 系以上 + Triton，T4（sm75）跑不了。
- **window_frames 121**：T4 显存只有 15GB，窗口从 361 降到 121 峰值低很多。必须是 1+8k（121 = 1+8*15）。
- **stitch pixels**：stitch=latent 需要 kernels=fast，exact 下会自动回退。

测试输入：test_video_480x270.mp4（480x270 / 24fps / 73 帧，仓库自带 assets/kandinsky/）。

模型：PedroMarinhoDev/Kandinsky-SR-ComfyUI · 节点：PedroMarinhoDev/ComfyUI-KandinskySR
"""


def find_node(wf, node_type):
    for node in wf.get("nodes", []):
        if node.get("type") == node_type:
            return node
    raise KeyError("工作流里没有 %s 节点" % node_type)


def set_widget(node, name, value):
    """改一个 widget 的值，并保持 widgets_values 的位置顺序。

    widgets_values_named 是 JSON 对象，键的顺序就是控件顺序（ComfyUI 前端按名字取值），
    更新已有键不会改变它的位置，所以直接按这个顺序重建 widgets_values 就不会错位。
    """
    named = node.setdefault("widgets_values_named", {})
    named[name] = value
    values = [named[k] for k in named]
    if len(values) == 1 and not isinstance(node.get("widgets_values"), list):
        node["widgets_values"] = values[0]
    else:
        node["widgets_values"] = values


def adapt_image(wf):
    loader = find_node(wf, "KandinskyImageSRLoader")
    set_widget(
        loader,
        "model",
        "kandinsky-sr/kandinsky_image_sr_2.0_int8_convrot.safetensors",
    )

    vae = find_node(wf, "VAELoader")
    set_widget(vae, "vae_name", "ae.safetensors")

    load = find_node(wf, "LoadImage")
    set_widget(load, "image", "test_image_640x424.png")

    up = find_node(wf, "KandinskyImageSRUpscale")
    set_widget(up, "scale", "4x")
    set_widget(up, "creativity", 4)
    set_widget(up, "tile_batch_size", 1)
    set_widget(up, "kernels", "exact")

    note = find_node(wf, "MarkdownNote")
    set_widget(note, "text", IMAGE_NOTE)
    return wf


def adapt_video(wf):
    loader = find_node(wf, "KandinskyVideoSRLoader")
    set_widget(
        loader,
        "dit",
        "kandinsky-sr/kandinsky6_vsr_2.0_distilled2steps_int8_convrot.safetensors",
    )
    set_widget(loader, "kvae", "kandinsky-sr/kandinsky_kvae_3d_2.0_t4s16_bf16.safetensors")
    set_widget(loader, "upscaler_x2", "kandinsky-sr/kandinsky6_sr_latent_upscaler_x2_bf16.safetensors")
    set_widget(loader, "upscaler_x4", "kandinsky-sr/kandinsky6_sr_latent_upscaler_x4_bf16.safetensors")
    set_widget(loader, "second_gpu", "none")

    # ComfyUI 0.50 的 LoadVideo 只有 file 一个输入（upload 变成 Combo 内置能力）
    load = find_node(wf, "LoadVideo")
    load["inputs"] = [
        {
            "localized_name": "file",
            "name": "file",
            "type": "COMBO",
            "widget": {"name": "file"},
            "link": None,
        }
    ]
    load["widgets_values"] = ["test_video_480x270.mp4"]
    load["widgets_values_named"] = {"file": "test_video_480x270.mp4"}

    up = find_node(wf, "KandinskyVideoSRUpscale")
    set_widget(up, "scale", "2x")
    set_widget(up, "seed", 42)
    set_widget(up, "control_after_generate", "fixed")
    set_widget(up, "overlap", 0.2)
    set_widget(up, "encoder", "auto")
    set_widget(up, "fps", 24)
    set_widget(up, "kernels", "exact")
    set_widget(up, "window_frames", 121)
    set_widget(up, "stitch", "pixels")

    note = find_node(wf, "MarkdownNote")
    set_widget(note, "text", VIDEO_NOTE)
    return wf


def main():
    src_dir = sys.argv[1] if len(sys.argv) > 1 else "scratch/ksr"
    out_dir = sys.argv[2] if len(sys.argv) > 2 else "workflows/kandinsky"
    os.makedirs(out_dir, exist_ok=True)

    with open(os.path.join(src_dir, "kandinsky_image_sr.json"), encoding="utf-8") as f:
        image = json.load(f)
    with open(os.path.join(src_dir, "kandinsky_video_sr.json"), encoding="utf-8") as f:
        video = json.load(f)

    adapt_image(image)
    adapt_video(video)

    with open(os.path.join(out_dir, "kandinsky_image_sr_t4.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(image, f, ensure_ascii=False, indent=2)
        f.write("\n")
    with open(os.path.join(out_dir, "kandinsky_video_sr_t4.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(video, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("wrote", out_dir)


if __name__ == "__main__":
    main()
