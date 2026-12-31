(function () {
  const root = document.documentElement;
  const themeButton = document.getElementById("theme");
  const themeIcon = document.getElementById("themeIcon");
  const themeModes = ["auto", "light", "dark"];
  const themeIcons = { auto: "brightness_auto", light: "light_mode", dark: "dark_mode" };

  function savedTheme() {
    try {
      const value = localStorage.getItem("ns3-theme");
      return themeModes.includes(value) ? value : "auto";
    } catch (_) {
      return "auto";
    }
  }

  let mode = savedTheme();
  function applyTheme() {
    if (mode === "auto") root.removeAttribute("data-theme");
    else root.setAttribute("data-theme", mode);
    if (themeIcon) themeIcon.textContent = themeIcons[mode];
    const next = themeModes[(themeModes.indexOf(mode) + 1) % themeModes.length];
    if (themeButton) {
      themeButton.setAttribute("aria-label", "Switch to " + next + " theme");
      themeButton.title = "Switch to " + next + " theme";
    }
    const dark = mode === "dark" || (mode === "auto" && window.matchMedia("(prefers-color-scheme: dark)").matches);
    document.querySelectorAll(".brand-logo").forEach(function (logo) {
      const source = dark ? logo.dataset.dark : logo.dataset.light;
      if (source) logo.src = source;
    });
    const favicon = document.getElementById("theme-favicon");
    if (favicon) favicon.href = dark ? "assets/ns3-logo-dark.png" : "assets/ns3-logo-light.png";
    document.querySelectorAll('meta[name="theme-color"]').forEach(function (meta) {
      meta.content = dark ? "#11140f" : "#f8faf0";
    });
  }

  applyTheme();
  if (themeButton) themeButton.addEventListener("click", function () {
    mode = themeModes[(themeModes.indexOf(mode) + 1) % themeModes.length];
    try { localStorage.setItem("ns3-theme", mode); } catch (_) {}
    applyTheme();
  });

  const systemTheme = window.matchMedia("(prefers-color-scheme: dark)");
  systemTheme.addEventListener?.("change", function () { if (mode === "auto") applyTheme(); });

  const bar = document.getElementById("bar");
  function updateBar() {
    if (bar) bar.classList.toggle("scrolled", window.scrollY > 8);
  }
  window.addEventListener("scroll", updateBar, { passive: true });
  updateBar();

  const menuButton = document.getElementById("menuBtn");
  const menu = document.getElementById("menuSheet");
  if (menuButton && menu) {
    menuButton.addEventListener("click", function () {
      menu.hidden = !menu.hidden;
      menuButton.setAttribute("aria-expanded", String(!menu.hidden));
      menuButton.querySelector(".ms").textContent = menu.hidden ? "menu" : "close";
    });
    menu.querySelectorAll("a").forEach(function (link) {
      link.addEventListener("click", function () {
        menu.hidden = true;
        menuButton.setAttribute("aria-expanded", "false");
        menuButton.querySelector(".ms").textContent = "menu";
      });
    });
  }

  const year = document.getElementById("year");
  if (year) year.textContent = String(new Date().getFullYear());

  const releaseList = document.getElementById("getList");
  const heroDownload = document.getElementById("heroDownload");
  const releaseStatus = document.getElementById("releaseStatus");
  const releaseTitle = document.getElementById("getTitle");
  const releaseMeta = document.getElementById("getMeta");
  const releasesUrl = "https://github.com/ns3app/ns3/releases";
  const latestUrl = "https://api.github.com/repos/ns3app/ns3/releases/latest";

  function escapeHtml(value) {
    return String(value).replace(/[&<>"']/g, function (char) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[char];
    });
  }
  function formatSize(bytes) {
    return bytes >= 1048576 ? (bytes / (1024 * 1024)).toFixed(1) + " MB" : Math.max(1, Math.round(bytes / 1024)) + " KB";
  }
  function apkRank(name) {
    const value = name.toLowerCase();
    if (/arm64|aarch64/.test(value)) return 0;
    if (/universal|all-arch/.test(value)) return 1;
    if (/arm32|armeabi/.test(value)) return 2;
    return 3;
  }
  function apkLabel(name) {
    const value = name.toLowerCase();
    if (/arm64|aarch64/.test(value)) return "arm64 APK";
    if (/arm32|armeabi/.test(value)) return "arm32 APK";
    if (/universal|all-arch/.test(value)) return "Universal APK";
    return "Android APK";
  }
  function formatDate(value) {
    if (!value) return "Latest release";
    return new Intl.DateTimeFormat(undefined, { year: "numeric", month: "long", day: "numeric" }).format(new Date(value));
  }

  async function loadHomeRelease() {
    if (!releaseList) return;
    const controller = new AbortController();
    const timer = setTimeout(function () { controller.abort(); }, 6500);
    try {
      const response = await fetch(latestUrl, { headers: { Accept: "application/vnd.github+json" }, signal: controller.signal });
      if (!response.ok) throw new Error("GitHub returned " + response.status);
      const release = await response.json();
      const assets = (release.assets || []).filter(function (asset) { return /\.apk$/i.test(asset.name); });
      assets.sort(function (a, b) { return apkRank(a.name) - apkRank(b.name) || a.name.localeCompare(b.name); });
      if (releaseTitle) releaseTitle.textContent = "Get ns3 " + String(release.tag_name || "").replace(/^v/i, "");
      if (releaseMeta) releaseMeta.textContent = "Released " + formatDate(release.published_at) + " · APK downloads hosted on GitHub";
      if (!assets.length) {
        releaseList.innerHTML = '<li class="loading">This release has no APK attached yet. <a href="' + releasesUrl + '" target="_blank" rel="noreferrer">Open GitHub Releases</a>.</li>';
        if (heroDownload) heroDownload.href = release.html_url || releasesUrl;
        if (releaseStatus) releaseStatus.textContent = "The latest release does not include an APK yet.";
        return;
      }
      const rows = assets.map(function (asset) {
        return '<li><a href="' + escapeHtml(asset.browser_download_url) + '"><span class="ms">android</span><span><b>' + escapeHtml(apkLabel(asset.name)) + '</b><small>' + escapeHtml(formatSize(asset.size)) + " · " + escapeHtml(asset.name) + '</small></span><span class="ms go">download</span></a></li>';
      }).join("");
      releaseList.innerHTML = '<li class="os"><span class="os-name">Android</span><ul>' + rows + "</ul></li>";
      if (heroDownload) heroDownload.href = assets[0].browser_download_url;
      if (releaseStatus) releaseStatus.textContent = "Latest release " + String(release.tag_name || "") + " is ready to download.";
    } catch (_) {
      if (releaseTitle) releaseTitle.textContent = "Get ns3 for Android";
      if (releaseMeta) releaseMeta.textContent = "Browse the latest APK and release notes on GitHub.";
      releaseList.innerHTML = '<li class="loading"><a href="' + releasesUrl + '" target="_blank" rel="noreferrer">Open ns3 releases on GitHub</a></li>';
      if (heroDownload) heroDownload.href = releasesUrl;
      if (releaseStatus) releaseStatus.textContent = "GitHub release details are unavailable right now.";
    } finally {
      clearTimeout(timer);
    }
  }

  loadHomeRelease();
})();