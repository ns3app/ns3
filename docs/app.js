const RELEASES_URL = 'https://github.com/ns3app/ns3/releases';
const API_URL = 'https://api.github.com/repos/ns3app/ns3/releases/latest';

const primaryButton = document.querySelector('#download-button');
const cardButton = document.querySelector('#card-download');
const status = document.querySelector('#release-status');

function formatDate(value) {
  if (!value) return 'Latest stable release';
  return new Intl.DateTimeFormat(undefined, { year: 'numeric', month: 'short', day: 'numeric' })
    .format(new Date(value));
}

function connectButton(button, url, external = false) {
  button.href = url;
  if (external) {
    button.target = '_blank';
    button.rel = 'noreferrer';
  }
}

async function loadRelease() {
  try {
    const response = await fetch(API_URL, { headers: { Accept: 'application/vnd.github+json' } });
    if (!response.ok) throw new Error(`GitHub returned ${response.status}`);
    const release = await response.json();
    const apkAssets = (release.assets || []).filter((asset) => asset.name.toLowerCase().endsWith('.apk'));
    const apk = apkAssets.find((asset) => /ns3/i.test(asset.name) && /arm64/i.test(asset.name))
      || apkAssets.find((asset) => /ns3/i.test(asset.name))
      || apkAssets[0];
    const version = release.tag_name || 'Latest stable release';

    document.querySelector('#version-label').textContent = version;
    document.querySelector('#release-date').textContent = formatDate(release.published_at);
    document.querySelector('#download-detail').textContent = apk
      ? `${version} · ${(apk.size / (1024 * 1024)).toFixed(1)} MB`
      : `${version} · APK not attached yet`;
    document.querySelector('#card-download-label').textContent = apk ? 'Download APK' : 'View release';
    connectButton(cardButton, apk ? apk.browser_download_url : release.html_url, true);
    status.textContent = apk
      ? `Latest release: ${version}. APK hosted on GitHub.`
      : `Latest release ${version} does not include an APK yet.`;

    if (apk) {
      connectButton(primaryButton, apk.browser_download_url);
      document.querySelector('#download-label').textContent = 'Download ns3 APK';
    } else {
      connectButton(primaryButton, release.html_url, true);
      document.querySelector('#download-label').textContent = 'Open latest release';
    }
  } catch (error) {
    console.warn('Could not load the latest ns3 release:', error);
    document.querySelector('#download-detail').textContent = 'Open GitHub Releases';
    document.querySelector('#card-download-label').textContent = 'View releases';
    document.querySelector('#release-date').textContent = 'See GitHub Releases';
    document.querySelector('#version-label').textContent = 'Latest stable release';
    document.querySelector('#download-label').textContent = 'Browse ns3 releases';
    connectButton(primaryButton, RELEASES_URL, true);
    connectButton(cardButton, RELEASES_URL, true);
    status.textContent = 'GitHub release details are unavailable right now. Browse all releases to download ns3.';
  }
}

loadRelease();
