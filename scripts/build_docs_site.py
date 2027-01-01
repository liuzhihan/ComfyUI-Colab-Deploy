#!/usr/bin/env python3
"""Build the static GitHub Pages site from ACCOUNT_RUNBOOK.md."""

from __future__ import annotations

import argparse
import html
import os
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path

import markdown
from bs4 import BeautifulSoup
from pygments.formatters import HtmlFormatter


REPO_URL = "https://github.com/liuzhihan/ComfyUI-Colab-Deploy"
SITE_URL = "https://liuzhihan.github.io/ComfyUI-Colab-Deploy/"


def git_value(*args: str, fallback: str = "") -> str:
    try:
        return subprocess.check_output(
            ["git", *args], text=True, stderr=subprocess.DEVNULL
        ).strip()
    except Exception:
        return fallback


def render_toc(tokens: list[dict]) -> str:
    parts = ['<ul class="toc-list">']
    for item in tokens:
        level = int(item.get("level", 2))
        name = html.escape(item.get("name", ""))
        anchor = html.escape(item.get("id", ""), quote=True)
        parts.append(
            f'<li class="toc-item toc-level-{level}">'
            f'<a href="#{anchor}" data-toc-link>{name}</a>'
        )
        children = item.get("children") or []
        if children:
            parts.append(render_toc(children))
        parts.append("</li>")
    parts.append("</ul>")
    return "".join(parts)


def build(source: Path, output: Path, assets: Path) -> None:
    raw = source.read_text(encoding="utf-8")
    md = markdown.Markdown(
        extensions=[
            "extra",
            "sane_lists",
            "toc",
            "codehilite",
        ],
        extension_configs={
            "toc": {"toc_depth": "2-3", "permalink": False},
            "codehilite": {"css_class": "codehilite", "guess_lang": False},
        },
    )
    body_html = md.convert(raw)
    toc_tokens = md.toc_tokens

    soup = BeautifulSoup(body_html, "html.parser")
    first_h1 = soup.find("h1")
    if first_h1:
        first_h1.decompose()

    for table in soup.find_all("table"):
        wrapper = soup.new_tag("div", attrs={"class": "table-wrap", "tabindex": "0"})
        table.wrap(wrapper)

    for panel in soup.select(".codehilite"):
        panel["data-ui"] = "command-panel"

    # Long-form manual: fenced examples followed by a new subsection are not
    # kicker labels. Mark the prose so the visual linter can distinguish it.
    article = soup.find("article") or soup
    for node in article.find_all(["h2", "h3", "pre", "p", "li"]):
        node["data-doc"] = "true"

    for rule in soup.find_all("hr"):
        spacer = soup.new_tag("div", attrs={"class": "section-break", "aria-hidden": "true"})
        rule.replace_with(spacer)

    for heading in soup.find_all(["h2", "h3"]):
        heading_id = heading.get("id")
        for code in heading.find_all("code"):
            code["class"] = ["heading-code"]
        if heading_id:
            anchor = soup.new_tag(
                "a",
                href=f"#{heading_id}",
                attrs={"class": "heading-anchor", "aria-label": "复制此节链接"},
            )
            anchor.string = "#"
            heading.append(" ")
            heading.append(anchor)

    content_html = str(soup)
    toc_html = render_toc(toc_tokens)

    short_sha = (
        os.environ.get("GITHUB_SHA", "")[:7]
        or git_value("rev-parse", "--short", "HEAD", fallback="local")
    )
    updated_at = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    pygments_css = HtmlFormatter(style="monokai").get_style_defs(".codehilite")

    output.mkdir(parents=True, exist_ok=True)
    out_assets = output / "assets"
    out_assets.mkdir(parents=True, exist_ok=True)
    shutil.copy2(assets / "style.css", out_assets / "style.css")
    shutil.copy2(assets / "app.js", out_assets / "app.js")
    (output / ".nojekyll").write_text("", encoding="utf-8")

    page = f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="ComfyUI Colab 多账号操作手册：A 主账号与 B/C/D/E/F 普通账号的部署、维护、备份与故障处理。">
  <meta name="theme-color" content="#0d060b">
  <title>ComfyUI Colab 多账号操作手册</title>
  <link rel="canonical" href="{SITE_URL}">
  <link rel="preconnect" href="https://api.fontshare.com">
  <link rel="preconnect" href="https://cdn.fontshare.com" crossorigin>
  <link href="https://api.fontshare.com/v2/css?f[]=switzer@400,500,600,700&display=swap" rel="stylesheet">
  <link rel="stylesheet" href="./assets/style.css">
  <style>{pygments_css}</style>
</head>
<body>
  <header class="topbar">
    <a class="wordmark" href="#top" aria-label="返回页首">ComfyUI / Colab</a>
    <nav class="topnav" aria-label="主要导航">
      <a href="#a-账号主账号流程">A 主账号</a>
      <a href="#b-c-d-e-f-账号普通账号流程">B–F 账号</a>
      <a href="#五常见故障处理">故障排查</a>
      <a href="{REPO_URL}" target="_blank" rel="noreferrer">GitHub</a>
    </nav>
    <button class="menu-button" type="button" aria-controls="sidebar" aria-expanded="false">
      <span></span><span></span><span></span>
      <span class="sr-only">打开目录</span>
    </button>
  </header>

  <main id="top">
    <section class="hero" aria-labelledby="page-title">
      <div class="hero-grid">
        <div class="tile tile-title reveal">
          <h1 id="page-title">多账号<br>操作手册</h1>
          <p class="tile-label">Google Colab · T4 · 2026.10</p>
          <p class="hero-lead">从首次部署到换账号恢复，再到备份、停止与故障排查，一页查完。</p>
        </div>

        <div class="tile tile-meta reveal">
          <div class="meta-grid">
            <div><span class="meta-value"><code>{html.escape(short_sha)}</code></span><span class="meta-name">版本</span></div>
            <div><span class="meta-value">{updated_at}</span><span class="meta-name">更新</span></div>
            <div><span class="meta-value">14</span><span class="meta-name">节点</span></div>
            <div><span class="meta-value">13 · 18.9 GiB</span><span class="meta-name">模型</span></div>
          </div>
          <a class="tile-link" href="{REPO_URL}/blob/main/ACCOUNT_RUNBOOK.md" target="_blank" rel="noreferrer">查看 Markdown 原文</a>
        </div>

        <div class="tile tile-command reveal">
          <div class="command-head">
            <span>每次新会话的核心命令</span>
            <button class="copy-button copy-hero" type="button" data-copy="cd /content/ComfyUI-Colab-Deploy && bash scripts/bootstrap.sh --from-snapshot && bash scripts/launch.sh">复制</button>
          </div>
          <pre><code><span>cd</span> /content/ComfyUI-Colab-Deploy
<span>bash</span> scripts/bootstrap.sh --from-snapshot
<span>bash</span> scripts/launch.sh</code></pre>
        </div>

        <div class="tile tile-roles reveal">
          <p class="tile-label">先选你的账号</p>
          <a href="#a-账号主账号流程"><strong>A 主账号</strong><span>拥有共享网盘 · 负责共享与维护</span></a>
          <a href="#b-c-d-e-f-账号普通账号流程"><strong>B–F 普通账号</strong><span>添加快捷方式 · 复用快照启动</span></a>
        </div>
      </div>
    </section>

    <div class="page-shell">
      <aside class="sidebar" id="sidebar" aria-label="本页目录">
        <div class="sidebar-inner">
          <p class="sidebar-title">本页目录</p>
          <nav class="toc" aria-label="章节目录">{toc_html}</nav>
          <div class="sidebar-links">
            <a href="{REPO_URL}" target="_blank" rel="noreferrer">GitHub 仓库</a>
            <a href="{REPO_URL}/blob/main/ACCOUNT_RUNBOOK.md" target="_blank" rel="noreferrer">Markdown 原稿</a>
          </div>
        </div>
      </aside>
      <div class="sidebar-scrim" data-close-nav></div>

      <article class="prose" id="article">
        {content_html}
      </article>
    </div>
  </main>

  <footer class="footer">
    <div class="footer-grid">
      <div class="footer-tile footer-brand">
        <p class="tile-label">ComfyUI Colab Deploy</p>
        <p>同一套环境，多个账号轮换。</p>
      </div>
      <div class="footer-tile">
        <p class="tile-label">仓库版本</p>
        <p><code>{html.escape(short_sha)}</code></p>
        <p>更新于 {updated_at}</p>
      </div>
      <div class="footer-tile footer-actions">
        <a href="#top">返回页首</a>
        <a href="{REPO_URL}" target="_blank" rel="noreferrer">GitHub</a>
        <a href="{SITE_URL}" aria-current="page">在线手册</a>
      </div>
    </div>
  </footer>

  <button class="back-top" type="button" aria-label="返回页首">↑</button>
  <script src="./assets/app.js" defer></script>
</body>
</html>
"""
    (output / "index.html").write_text(page, encoding="utf-8")
    print(f"Built {output / 'index.html'} ({len(page.encode('utf-8'))} bytes, version {short_sha})")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", default="ACCOUNT_RUNBOOK.md")
    parser.add_argument("--output", default="site")
    parser.add_argument("--assets", default="docs-site")
    args = parser.parse_args()
    build(Path(args.source), Path(args.output), Path(args.assets))


if __name__ == "__main__":
    main()
