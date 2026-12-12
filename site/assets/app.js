(() => {
  const root = document.documentElement;
  const themeBtn = document.getElementById("theme-toggle");
  const savedTheme = localStorage.getItem("facet-theme");
  if (savedTheme === "light") root.setAttribute("data-theme", "light");

  if (themeBtn) {
    const syncIcon = () => {
      themeBtn.textContent = root.getAttribute("data-theme") === "light" ? "☾" : "☀";
    };
    syncIcon();
    themeBtn.addEventListener("click", () => {
      const next = root.getAttribute("data-theme") === "light" ? "dark" : "light";
      if (next === "light") {
        root.setAttribute("data-theme", "light");
      } else {
        root.removeAttribute("data-theme");
      }
      localStorage.setItem("facet-theme", next);
      syncIcon();
    });
  }

  // Mobile sidebar drawer
  const menuBtn = document.getElementById("menu-toggle");
  const sidebar = document.getElementById("docs-sidebar");
  if (menuBtn && sidebar) {
    menuBtn.addEventListener("click", () => sidebar.classList.toggle("open"));
  }

  // Copy code buttons
  document.querySelectorAll(".doc-article pre").forEach((pre) => {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "copy-btn";
    btn.textContent = "Copy";
    btn.addEventListener("click", async () => {
      const code = pre.querySelector("code")?.textContent || pre.textContent;
      try {
        await navigator.clipboard.writeText(code);
        btn.textContent = "Copied";
        btn.classList.add("copied");
        setTimeout(() => {
          btn.textContent = "Copy";
          btn.classList.remove("copied");
        }, 1500);
      } catch (_) {}
    });
    pre.appendChild(btn);
  });

  // Search modal
  const backdrop = document.getElementById("search-modal");
  const openBtn = document.getElementById("search-open");
  const input = document.getElementById("search-input");
  const resultsEl = document.getElementById("search-results");
  let indexData = null;

  const loadIndex = async () => {
    if (indexData) return indexData;
    const base = document.body.dataset.basePath || "";
    const res = await fetch(`${base}/search-index.json`);
    indexData = await res.json();
    return indexData;
  };

  const renderResults = (items) => {
    if (!resultsEl) return;
    resultsEl.innerHTML = "";
    items.slice(0, 12).forEach((item) => {
      const li = document.createElement("li");
      const a = document.createElement("a");
      a.href = item.url;
      a.innerHTML = `${item.title}<span class="search-meta">${item.section}</span>`;
      a.addEventListener("click", () => backdrop.classList.remove("open"));
      li.appendChild(a);
      resultsEl.appendChild(li);
    });
  };

  const openSearch = async () => {
    if (!backdrop) return;
    backdrop.classList.add("open");
    input?.focus();
    const data = await loadIndex();
    renderResults(data);
  };

  openBtn?.addEventListener("click", openSearch);
  backdrop?.addEventListener("click", (e) => {
    if (e.target === backdrop) backdrop.classList.remove("open");
  });
  document.addEventListener("keydown", (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      openSearch();
    } else if (e.key === "Escape") {
      backdrop?.classList.remove("open");
    }
  });

  input?.addEventListener("input", async () => {
    const q = input.value.trim().toLowerCase();
    const data = await loadIndex();
    if (!q) return renderResults(data);
    renderResults(
      data.filter(
        (item) =>
          item.title.toLowerCase().includes(q) ||
          item.section.toLowerCase().includes(q)
      )
    );
  });
})();
