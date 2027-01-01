(() => {
  document.documentElement.classList.add("js");

  const body = document.body;
  const menuButton = document.querySelector(".menu-button");
  const closeTargets = document.querySelectorAll("[data-close-nav]");
  const tocLinks = [...document.querySelectorAll("[data-toc-link]")];

  function setNav(open) {
    body.classList.toggle("nav-open", open);
    if (menuButton) menuButton.setAttribute("aria-expanded", String(open));
  }

  if (menuButton) {
    menuButton.addEventListener("click", () => setNav(!body.classList.contains("nav-open")));
  }
  closeTargets.forEach((el) => el.addEventListener("click", () => setNav(false)));
  tocLinks.forEach((link) => link.addEventListener("click", () => setNav(false)));
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape") setNav(false);
  });

  async function copyText(text, button) {
    const original = button.textContent;
    try {
      if (navigator.clipboard && window.isSecureContext) {
        await navigator.clipboard.writeText(text);
      } else {
        const area = document.createElement("textarea");
        area.value = text;
        area.style.position = "fixed";
        area.style.opacity = "0";
        document.body.appendChild(area);
        area.select();
        document.execCommand("copy");
        area.remove();
      }
      button.textContent = "已复制";
      button.classList.add("copied");
    } catch {
      button.textContent = "复制失败";
    }
    window.setTimeout(() => {
      button.textContent = original;
      button.classList.remove("copied");
    }, 1600);
  }

  document.querySelectorAll("[data-copy]").forEach((button) => {
    button.addEventListener("click", () => copyText(button.dataset.copy || "", button));
  });

  document.querySelectorAll(".codehilite").forEach((block) => {
    const pre = block.querySelector("pre");
    if (!pre) return;
    const code = block.querySelector("code");
    const languageClass = [...(code?.classList || [])].find((name) => name.startsWith("language-"));
    const language = languageClass ? languageClass.replace("language-", "") : "code";
    const toolbar = document.createElement("div");
    toolbar.className = "code-toolbar";
    const label = document.createElement("span");
    label.textContent = language === "python" ? "Python" : language === "bash" ? "Shell" : language;
    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy-button";
    button.textContent = "复制";
    button.addEventListener("click", () => copyText(pre.innerText.trim(), button));
    toolbar.append(label, button);
    block.prepend(toolbar);
  });

  document.querySelectorAll(
    ".prose > h2, .prose > h3, .prose > p, .prose > ul, .prose > ol, .prose > blockquote, .prose > .table-wrap, .prose > .codehilite"
  ).forEach((el) => el.classList.add("reveal"));

  const reveals = [...document.querySelectorAll(".reveal")];
  if ("IntersectionObserver" in window && reveals.length) {
    const revealObserver = new IntersectionObserver((entries, observer) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add("is-visible");
          observer.unobserve(entry.target);
        }
      });
    }, { threshold: 0.12 });
    reveals.forEach((el) => revealObserver.observe(el));
  } else {
    reveals.forEach((el) => el.classList.add("is-visible"));
  }

  const headings = [...document.querySelectorAll(".prose h2[id], .prose h3[id]")];
  const linkById = new Map(tocLinks.map((link) => [link.getAttribute("href")?.slice(1), link]));
  if ("IntersectionObserver" in window && headings.length) {
    const visible = new Map();
    const spy = new IntersectionObserver((entries) => {
      entries.forEach((entry) => visible.set(entry.target.id, entry.isIntersecting));
      const active = headings.find((heading) => visible.get(heading.id)) || headings[0];
      tocLinks.forEach((link) => link.classList.toggle("active", link === linkById.get(active.id)));
    }, { rootMargin: "-14% 0px -74% 0px", threshold: 0 });
    headings.forEach((heading) => spy.observe(heading));
  }

  const backTop = document.querySelector(".back-top");
  if (backTop) {
    const updateBackTop = () => backTop.classList.toggle("visible", window.scrollY > 720);
    window.addEventListener("scroll", updateBackTop, { passive: true });
    backTop.addEventListener("click", () => window.scrollTo({ top: 0, behavior: "smooth" }));
    updateBackTop();
  }

  document.querySelectorAll(".heading-anchor").forEach((anchor) => {
    anchor.addEventListener("click", (event) => {
      event.preventDefault();
      const id = anchor.getAttribute("href")?.slice(1);
      if (!id) return;
      history.replaceState(null, "", `#${id}`);
      const button = document.createElement("span");
      copyText(location.href, button);
      anchor.textContent = "已复制";
      window.setTimeout(() => { anchor.textContent = "#"; }, 1200);
    });
  });
})();
