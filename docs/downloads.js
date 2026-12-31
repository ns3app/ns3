(function () {
  const repo = "ns3app/ns3";
  const latestEl = document.getElementById("latest");
  const olderSection = document.getElementById("older");
  const olderList = document.getElementById("olderList");
  const releasesPage = "https://github.com/ns3app/ns3/releases";

  function esc(value) {
    return String(value).replace(/[&<>"']/g, function (char) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[char];
    });
  }
  function date(value) {
    if (!value) return "Date unavailable";
    return new Intl.DateTimeFormat(undefined, { year: "numeric", month: "long", day: "numeric" }).format(new Date(value));
  }
  function size(bytes) {
    return bytes >= 1048576 ? (bytes / (1024 * 1024)).toFixed(1) + " MB" : Math.max(1, Math.round(bytes / 1024)) + " KB";
  }
  function count(value) {
    return Number(value || 0).toLocaleString();
  }
  function rank(name) {
    const value = name.toLowerCase();
    if (/arm64|aarch64/.test(value)) return 0;
    if (/universal|all-arch/.test(value)) return 1;
    if (/arm32|armeabi/.test(value)) return 2;
    return 3;
  }
  function label(name) {
    const value = name.toLowerCase();
    if (/arm64|aarch64/.test(value)) return "arm64 APK";
    if (/arm32|armeabi/.test(value)) return "arm32 APK";
    if (/universal|all-arch/.test(value)) return "Universal APK";
    if (/\.apk$/i.test(name)) return "Android APK";
    return name;
  }
  function isApk(asset) { return /\.apk$/i.test(asset.name); }
  function isVerify(asset) { return /(\.sha256|\.sha256sum|sha256sums\.txt)$/i.test(asset.name); }
  function sortedApks(release) {
    return (release.assets || []).filter(isApk).sort(function (a, b) {
      return rank(a.name) - rank(b.name) || a.name.localeCompare(b.name);
    });
  }
  function renderFiles(assets, detailed) {
    if (!assets.length) return '<p class="loading">No APK files are attached to this release.</p>';
    const rows = assets.map(function (asset) {
      const detail = detailed ? size(asset.size) + " · " + count(asset.download_count) + " downloads · " + asset.name : size(asset.size);
      return '<li><a href="' + esc(asset.browser_download_url) + '"><span class="ms">download</span>' + esc(label(asset.name)) + ' <small>' + esc(detail) + "</small></a></li>";
    }).join("");
    return '<ul class="files">' + rows + "</ul>";
  }
  function inline(markdown) {
    return esc(markdown)
      .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noreferrer">$1</a>')
  }
  function markdown(source) {
    const output = [];
    let listOpen = false;
    String(source || "").replace(/\r/g, "").split("\n").forEach(function (raw) {
      const line = raw.trim();
      if (!line) {
        if (listOpen) { output.push("</ul>"); listOpen = false; }
        return;
      }
      const heading = line.match(/^#{1,2}\s+(.*)$/);
      const item = line.match(/^[-*]\s+(.*)$/);
      if (!item && listOpen) { output.push("</ul>"); listOpen = false; }
      if (heading) { output.push("<h3>" + inline(heading[1]) + "</h3>"); return; }
      if (item) {
        if (!listOpen) { output.push("<ul>"); listOpen = true; }
        output.push("<li>" + inline(item[1]) + "</li>");
        return;
      }
      output.push("<p>" + inline(line) + "</p>");
    });
    if (listOpen) output.push("</ul>");
    return output.join("");
  }
  function renderDownloadRows(assets) {
    if (!assets.length) return '<ul><li class="loading">No APK files are attached. <a href="' + releasesPage + '">View the release on GitHub</a>.</li></ul>';
    return '<ul>' + assets.map(function (asset) {
      return '<li><a href="' + esc(asset.browser_download_url) + '"><span class="ms">android</span><span><b>' + esc(label(asset.name)) + '</b><small>' + esc(size(asset.size)) + " · " + esc(count(asset.download_count)) + " downloads · " + esc(asset.name) + '</small></span><span class="ms go">download</span></a></li>';
    }).join("") + "</ul>";
  }
  function renderLatest(release) {
    const assets = sortedApks(release);
    const verify = (release.assets || []).filter(isVerify);
    latestEl.innerHTML =
      '<div class="latest">' +
        '<div class="latest-top"><h2>' + esc(release.tag_name || "Latest release") + "</h2>" +
        '<span class="pill' + (release.prerelease ? " pre" : "") + '">' + (release.prerelease ? "Pre-release" : "Latest release") + "</span>" +
        '<time datetime="' + esc(release.published_at || "") + '">' + date(release.published_at) + "</time></div>" +
        '<ul class="dl grouped"><li class="os"><span class="os-name">Android</span>' + renderDownloadRows(assets) + "</li></ul>" +
        (verify.length ? '<p class="verify"><span>Verify your download:</span>' + verify.map(function (asset) {
          return '<a href="' + esc(asset.browser_download_url) + '">' + esc(asset.name) + "</a>";
        }).join("") + "</p>" : "") +
        (release.body ? '<div class="log"><button class="btn tonal small" type="button" id="logBtn" aria-expanded="false" aria-controls="logBody"><span class="ms">notes</span>Show changelog</button><div class="log-body md" id="logBody" hidden>' + markdown(release.body) + "</div></div>" : "") +
      "</div>";
    const button = document.getElementById("logBtn");
    if (button) button.addEventListener("click", function () {
      const body = document.getElementById("logBody");
      body.hidden = !body.hidden;
      button.setAttribute("aria-expanded", String(!body.hidden));
      button.lastChild.textContent = body.hidden ? "Show changelog" : "Hide changelog";
    });
  }
  function renderOlder(releases) {
    if (!releases.length) return;
    olderSection.hidden = false;
    olderList.innerHTML = releases.map(function (release) {
      const assets = sortedApks(release);
      return '<details><summary><b>' + esc(release.tag_name || "Release") + '</b>' +
        (release.prerelease ? '<span class="pill pre">Pre-release</span>' : "") +
        '<time datetime="' + esc(release.published_at || "") + '">' + date(release.published_at) + '</time><span class="ms">expand_more</span></summary>' +
        '<div class="inner">' + renderFiles(assets, false) +
        (release.body ? '<div class="md">' + markdown(release.body) + "</div>" : "") + "</div></details>";
    }).join("");
  }
  async function load() {
    try {
      const response = await fetch("https://api.github.com/repos/" + repo + "/releases?per_page=12", {
        headers: { Accept: "application/vnd.github+json" }
      });
      if (!response.ok) throw new Error("GitHub returned " + response.status);
      return await response.json();
    } catch (_) {
      latestEl.innerHTML = '<p class="loading">Could not load releases right now. <a href="' + releasesPage + '" target="_blank" rel="noreferrer">Open ns3 releases on GitHub</a>.</p>';
      return null;
    }
  }
  load().then(function (releases) {
    if (!releases) return;
    if (!releases.length) {
      latestEl.innerHTML = '<p class="loading">No releases found yet. <a href="' + releasesPage + '">Check GitHub Releases</a>.</p>';
      return;
    }
    renderLatest(releases[0]);
    renderOlder(releases.slice(1));
  });
})();