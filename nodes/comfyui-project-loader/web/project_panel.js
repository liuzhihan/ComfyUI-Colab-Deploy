(function () {
  const API = "/api/comfyui-project-loader";
  const PANEL_ID = "comfyui-project-loader-panel";

  function make(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function ensurePanel() {
    let panel = document.getElementById(PANEL_ID);
    if (panel) return panel;

    panel = make("div");
    panel.id = PANEL_ID;
    panel.innerHTML = [
      '<style>',
      '#comfyui-project-loader-panel{position:fixed;top:12px;right:12px;z-index:1200;width:236px;',
      'font:12px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;',
      'color:#e6e6e6;background:#1f1f21;border:1px solid #3a3a3c;border-radius:8px;',
      'box-shadow:0 6px 24px rgba(0,0,0,.35);overflow:hidden}',
      '#comfyui-project-loader-panel .plp-head{display:flex;align-items:center;gap:6px;padding:7px 10px;',
      'background:#262628;border-bottom:1px solid #3a3a3c}',
      '#comfyui-project-loader-panel .plp-title{flex:1;font-weight:600;letter-spacing:.2px}',
      '#comfyui-project-loader-panel .plp-toggle{background:none;border:0;color:#9a9a9c;cursor:pointer;',
      'font-size:14px;line-height:1;padding:2px 4px;border-radius:4px}',
      '#comfyui-project-loader-panel .plp-toggle:hover{background:#333;color:#e6e6e6}',
      '#comfyui-project-loader-panel .plp-body{padding:10px;display:flex;flex-direction:column;gap:8px}',
      '#comfyui-project-loader-panel.collapsed .plp-body{display:none}',
      '#comfyui-project-loader-panel select{width:100%;padding:6px 8px;border-radius:6px;',
      'border:1px solid #454548;background:#171719;color:#e6e6e6;font-size:12px}',
      '#comfyui-project-loader-panel button.switch{width:100%;padding:7px 8px;border-radius:6px;',
      'border:1px solid #4d7cff;background:#3d6ae0;color:#fff;font-size:12px;font-weight:600;cursor:pointer}',
      '#comfyui-project-loader-panel button.switch:hover:not(:disabled){background:#4b78ef}',
      '#comfyui-project-loader-panel button.switch:disabled{opacity:.55;cursor:progress}',
      '#comfyui-project-loader-panel .plp-status{color:#9a9a9c;font-size:11px;word-break:break-all}',
      '#comfyui-project-loader-panel .plp-current{color:#cfd6ff;font-size:11px}',
      '#comfyui-project-loader-panel .plp-status.err{color:#ff8a80}',
      '#comfyui-project-loader-panel .plp-status.ok{color:#9ccc65}',
      '</style>',
    ].join("");

    const head = make("div", "plp-head");
    const title = make("div", "plp-title", "项目");
    const toggle = make("button", "plp-toggle", "–");
    toggle.title = "收起 / 展开";
    head.appendChild(title);
    head.appendChild(toggle);

    const body = make("div", "plp-body");
    const current = make("div", "plp-current", "");
    const select = make("select");
    const button = make("button", "switch", "切换到该项目");
    const status = make("div", "plp-status", "读取中…");

    body.appendChild(current);
    body.appendChild(select);
    body.appendChild(button);
    body.appendChild(status);

    panel.appendChild(head);
    panel.appendChild(body);
    document.body.appendChild(panel);

    toggle.addEventListener("click", () => {
      panel.classList.toggle("collapsed");
      toggle.textContent = panel.classList.contains("collapsed") ? "+" : "–";
    });

    panel._plp = { current, select, button, status };
    return panel;
  }

  function setStatus(text, kind) {
    const panel = ensurePanel();
    const status = panel._plp.status;
    status.textContent = text || "";
    status.className = "plp-status" + (kind ? " " + kind : "");
  }

  async function refresh() {
    const panel = ensurePanel();
    let data;
    try {
      const res = await fetch(API + "/status");
      data = await res.json();
    } catch (e) {
      setStatus("读不到项目状态：" + e, "err");
      return;
    }
    if (!data.ok) {
      setStatus(data.error || "项目功能不可用", "err");
      return;
    }
    const select = panel._plp.select;
    const current = data.active;
    select.innerHTML = "";
    (data.projects || []).forEach((p) => {
      const opt = make("option", null, p.name + (p.default ? "（默认）" : ""));
      opt.value = p.id;
      opt.title = p.description || p.id;
      if (p.id === current) opt.selected = true;
      select.appendChild(opt);
    });
    const activeProject = (data.projects || []).find((p) => p.id === current);
    panel._plp.current.textContent = "当前：" + (activeProject ? activeProject.name : current);
    if (data.busy) {
      setStatus("ComfyUI 队列里还有任务，停止后才能切。", "err");
    } else {
      setStatus("模型目录：" + (data.models_dir || ""), "");
    }
  }

  async function switchTo() {
    const panel = ensurePanel();
    const project = panel._plp.select.value;
    if (!project) return;
    panel._plp.button.disabled = true;
    setStatus("切换中…（缺模型会现场下载，可能要几分钟）", "");
    try {
      const res = await fetch(API + "/switch", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ project: project, download: true }),
      });
      const data = await res.json();
      if (data.ok) {
        setStatus("已切换到 " + (data.name || project) + "，刷新页面让模型下拉框更新。", "ok");
      } else {
        setStatus("切换失败：" + (data.error || "未知原因"), "err");
      }
    } catch (e) {
      setStatus("切换失败：" + e, "err");
    } finally {
      panel._plp.button.disabled = false;
      refresh();
    }
  }

  function boot() {
    if (!document.body) {
      setTimeout(boot, 250);
      return;
    }
    const panel = ensurePanel();
    panel._plp.button.addEventListener("click", switchTo);
    refresh();
  }

  app.registerExtension({
    name: "ComfyUI.ProjectLoader",
    async setup() {
      boot();
    },
  });
})();
