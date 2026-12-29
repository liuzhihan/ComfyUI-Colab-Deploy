#!/usr/bin/env python3
"""Make the Qwen-Image-2.1 T8 SageAttention node a safe pass-through on pre-SM80 GPUs."""

import pathlib
import sys


MARKER = "T4_T8_SAGE_FALLBACK"
OLD = '''    @classmethod
    def execute(cls, model, backend_mode="sage"):
        require_qwen21(model)
        if backend_mode not in ("sage", "sage_kitchen"):
            raise ValueError("backend_mode must be sage or sage_kitchen")
        if not native_attention.SAGE_ATTENTION_IS_AVAILABLE:
            raise RuntimeError("SageAttention is not installed in this ComfyUI Python environment")
        return io.NodeOutput(install(model, "sage", True if backend_mode == "sage" else backend_mode))
'''
NEW = '''    @classmethod
    def execute(cls, model, backend_mode="sage"):
        require_qwen21(model)
        if backend_mode not in ("sage", "sage_kitchen"):
            raise ValueError("backend_mode must be sage or sage_kitchen")
        # T4_T8_SAGE_FALLBACK: SageAttention kernels require SM80+.
        import logging
        import torch
        if torch.cuda.is_available() and torch.cuda.get_device_capability()[0] < 8:
            major, minor = torch.cuda.get_device_capability()
            logging.warning(
                "QwenImage21SageAttentionT8: SM%d%d is unsupported by SageAttention; "
                "passing the model through unchanged", major, minor
            )
            return io.NodeOutput(model)
        if not native_attention.SAGE_ATTENTION_IS_AVAILABLE:
            raise RuntimeError("SageAttention is not installed in this ComfyUI Python environment")
        return io.NodeOutput(install(model, "sage", True if backend_mode == "sage" else backend_mode))
'''


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_t8_t4.py <nodes.py>")
    path = pathlib.Path(sys.argv[1])
    if not path.is_file():
        raise SystemExit("missing target: %s" % path)
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print("T8 T4 Sage fallback already applied")
        return
    if OLD not in text:
        raise SystemExit("unexpected nodes.py contents; refusing to patch %s" % path)
    path.write_text(text.replace(OLD, NEW, 1), encoding="utf-8")
    print("T8 T4 Sage fallback applied")


if __name__ == "__main__":
    main()
