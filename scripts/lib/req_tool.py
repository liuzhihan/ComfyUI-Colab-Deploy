#!/usr/bin/env python3
"""收集并过滤 ComfyUI / custom_nodes 的 requirements。

用法：
  python3 req_tool.py collect <comfy_home> <repo_root> <out_dir>

输出：
  <out_dir>/base.txt            ComfyUI 根 requirements（已过滤）
  <out_dir>/extra.txt           requirements/requirements-colab.txt（已过滤）
  <out_dir>/nodes/<name>.txt    每个 custom_node 的 requirements（已过滤 + 跨文件去重）
  <out_dir>/report.txt          被过滤/去重/替换的条目，方便排查
"""
import os
import re
import sys

# 这些包由 Colab 系统环境提供（venv 用 --system-site-packages 继承），
# 节点 requirements 里出现它们一律跳过，避免把 torch / numpy 再装一份进 venv。
# numpy 也在保护名单里：Colab 2026.10 的系统 numpy（2.x）与 torch 2.11 / ComfyUI 兼容，
# 而节点里常见的 `numpy<2.6` 之类约束如果装进 venv，会把系统 numpy 遮住。
# 只有你明确想换 numpy 版本时，才在 requirements-colab.txt 里写，并把 USE_UV / 过滤逻辑当作例外处理。
PROTECTED = {
    "torch", "torchvision", "torchaudio", "numpy", "triton",
    "pytorch-triton", "xformers", "flash-attn", "flash-attention",
    "cupy", "cupy-cuda12x", "cupy-cuda13x",
}
PROTECTED_PREFIXES = ("nvidia-", "pytorch-triton-")

# 包名替换：Colab 无显示器，opencv-python 会缺 libGL，统一换成 headless
REPLACE = {
    "opencv-python": "opencv-python-headless",
    "opencv-contrib-python": "opencv-python-headless",
    "opencv-contrib-python-headless": "opencv-python-headless",
}

# 裸包名的版本上限：requirements 里常见只写包名、不写版本（如 tokenizers）。
# 上游新主版本可能在 Colab 2026.10 的 Python 3.13 + torch 2.11 上不兼容，
# 这里只对“没有任何上界”的条目追加一个保守上界；已有 == / ~= / < 的条目不动。
EXTRA_CONSTRAINTS = {
    "tokenizers": "<1.0",
    "transformers": "<6.0",
    "huggingface-hub": "<2.0",
    "diffusers": "<1.0",
    "accelerate": "<2.0",
    "peft": "<1.0",
    "safetensors": "<1.0",
    "onnxruntime": "<2.0",
    "onnxruntime-gpu": "<2.0",
    "onnx": "<2.0",
    "numba": "<0.70",
    "mediapipe": "<2.0",
    "ultralytics": "<9.0",
    "opencv-python-headless": "<5.0",
    "rembg": "<3.0",
    "pillow": "<14.0",
    "scipy": "<2.0",
    "matplotlib": "<4.0",
    "pydantic": "<3.0",
    "tqdm": "<5.0",
    "aiohttp": "<4.0",
    "uvicorn": "<1.0",
    # ComfyUI-Prompt-Assistant（yawiii v2.0.7）：requirements.txt 里是裸包名
    "httpx": "<1.0",
    "imageio": "<3.0",
    "imageio-ffmpeg": "<1.0",
}

NAME_RE = re.compile(r"^\s*([A-Za-z0-9][A-Za-z0-9._-]*)")


def norm_name(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def parse_lines(path: str):
    """产出 (原始行, 包名, 规范化后的需求行) 或 None（表示整行跳过）。"""
    if not os.path.isfile(path):
        return
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            # 去掉行尾注释（保守处理：只处理 " #"）
            line = re.sub(r"\s+#.*$", "", line).strip()
            if not line:
                continue
            # 选项行（-i / --index-url / -r / --extra-index-url ...）一律不进入包列表
            if line.startswith("-"):
                yield (raw.rstrip(), None, None)
                continue
            # 环境标记（; python_version < "3.13"）由 pip 自己判断，保留
            m = NAME_RE.match(line)
            if not m:
                yield (raw.rstrip(), None, None)
                continue
            pkg = norm_name(m.group(1))
            rest = line[m.end():]
            if pkg in PROTECTED or any(pkg.startswith(p) for p in PROTECTED_PREFIXES):
                yield (raw.rstrip(), pkg, None)
                continue
            if pkg in REPLACE:
                newpkg = REPLACE[pkg]
                yield (raw.rstrip(), pkg, newpkg + rest)
                continue
            yield (raw.rstrip(), pkg, line)


def cmd_collect(comfy_home: str, repo_root: str, out_dir: str) -> int:
    nodes_out = os.path.join(out_dir, "nodes")
    os.makedirs(nodes_out, exist_ok=True)
    for f in os.listdir(nodes_out):
        os.remove(os.path.join(nodes_out, f))

    report = []
    seen = {}  # pkg -> (where, line)

    # 版本上限约束（见上方 EXTRA_CONSTRAINTS）：给裸包名加一个上界，
    # 防止 2026 年底出现的新主版本（如 tokenizers 1.x）破坏 2026.10 运行时的兼容性。
    def apply_ceiling(line: str, pkg: str) -> str:
        if pkg not in EXTRA_CONSTRAINTS:
            return line
        ceiling = EXTRA_CONSTRAINTS[pkg]
        if "==" in line or "~=" in line or "<" in line:
            return line
        if ">=" in line:
            return line + "," + ceiling
        if ">" in line:
            return line + "," + ceiling
        return line + ceiling

    def collect_file(label: str, path: str, out_path: str, dedupe: bool):
        kept = []
        if not os.path.isfile(path):
            return 0
        for raw, pkg, line in parse_lines(path):
            if line is None:
                if pkg:
                    report.append("SKIP-PROTECTED  %s: %s" % (label, raw))
                else:
                    report.append("SKIP-OPTION     %s: %s" % (label, raw))
                continue
            if pkg in REPLACE:
                report.append("REPLACE         %s: %s -> %s" % (label, raw, line))
            capped = apply_ceiling(line, pkg)
            if capped != line:
                report.append("CAP             %s: %s -> %s" % (label, line, capped))
                line = capped
            if dedupe and pkg in seen:
                where, old = seen[pkg]
                if norm_name(old) != norm_name(line):
                    report.append("DEDUPE-KEEP     %s: %s (already %s from %s)" % (label, line, old, where))
                continue
            if dedupe:
                seen[pkg] = (label, line)
            kept.append(line)
        with open(out_path, "w", encoding="utf-8") as f:
            f.write("\n".join(kept) + ("\n" if kept else ""))
        return len(kept)

    n_base = collect_file("ComfyUI", os.path.join(comfy_home, "requirements.txt"),
                          os.path.join(out_dir, "base.txt"), dedupe=True)
    n_extra = collect_file("requirements-colab",
                           os.path.join(repo_root, "requirements", "requirements-colab.txt"),
                           os.path.join(out_dir, "extra.txt"), dedupe=True)

    nodes_dir = os.path.join(comfy_home, "custom_nodes")
    n_nodes = 0
    if os.path.isdir(nodes_dir):
        for name in sorted(os.listdir(nodes_dir)):
            if name.startswith(".") or name == "__pycache__":
                continue
            req = os.path.join(nodes_dir, name, "requirements.txt")
            if not os.path.isfile(req):
                continue
            n = collect_file(name, req, os.path.join(nodes_out, name + ".txt"), dedupe=True)
            if n:
                n_nodes += 1

    with open(os.path.join(out_dir, "report.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(report) + ("\n" if report else ""))

    print("collected: base=%d extra=%d node_files=%d" % (n_base, n_extra, n_nodes))
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == "collect":
        if len(argv) != 5:
            print(__doc__, file=sys.stderr)
            return 2
        return cmd_collect(argv[2], argv[3], argv[4])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
