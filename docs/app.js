// Desktop screenshot switcher.
const shot = document.getElementById('shot');
const link = document.getElementById('shot-link');
const caption = document.getElementById('cap');
const tabs = document.querySelectorAll('.tabs button');

for (const tab of tabs) {
  tab.addEventListener('click', () => {
    for (const t of tabs) t.setAttribute('aria-pressed', String(t === tab));
    shot.src = link.href = `img/${tab.dataset.img}.jpg`;
    shot.alt = `Arion desktop screenshot: ${tab.textContent}`;
    caption.textContent = tab.dataset.cap;
  });
}

// Point the main button and one download card at the visitor's system.
const ua = navigator.userAgent;
const os = /Android/.test(ua) ? 'android'
  : /iPhone/.test(ua) ? 'ios'
  : /Windows/.test(ua) ? 'windows'
  : /Mac OS X/.test(ua) && !/iPhone|iPad/.test(ua) && navigator.maxTouchPoints < 2 ? 'mac'
  : /Linux/.test(ua) ? 'linux'
  : null;

function pointAtYours() {
  const card = os && document.querySelector(`.card[data-os="${os}"]`);
  if (!card || card.hidden) return;
  card.classList.add('yours');
  const button = document.getElementById('smart');
  button.textContent = `Download for ${card.querySelector('h3').textContent} — free`;
}
pointAtYours();

// iPhone shows up once the latest release has a build for it, so that nothing
// here links to a file that isn't there yet.
function showIos() {
  const card = document.querySelector('.card[data-os="ios"]');
  if (!card) return;
  card.hidden = false;
  document.getElementById('platforms').textContent = 'Android · iPhone · macOS · Windows · Linux';
  document.getElementById('platform-count').textContent = '5';
  pointAtYours();
}

// How often Arion has been downloaded, counted by GitHub across all releases.
(async () => {
  const out = document.getElementById('count');
  if (!out) return;
  const show = n => {
    out.textContent = `Downloaded ${n.toLocaleString('en')} times from GitHub so far.`;
    out.hidden = false;
  };
  try {
    const kept = JSON.parse(localStorage.getItem('arion-downloads') || 'null');
    if (kept && Date.now() - kept.at < 3600e3) return show(kept.n);
  } catch {}
  try {
    let n = 0;
    for (let page = 1; page <= 5; page++) {
      const r = await fetch(`https://api.github.com/repos/BakuretsuBaka/Arion/releases?per_page=100&page=${page}`);
      if (!r.ok) return;
      const releases = await r.json();
      for (const release of releases) for (const a of release.assets) n += a.download_count;
      if (releases.length < 100) break;
    }
    show(n);
    try { localStorage.setItem('arion-downloads', JSON.stringify({ n, at: Date.now() })); } catch {}
  } catch {}
})();

// The version shown is the latest GitHub release; the text in the page is what
// is shown if GitHub can't be reached.
(async () => {
  const out = document.getElementById('version');
  if (!out) return;
  const show = (tag, ios) => {
    if (/^\d+(\.\d+)+$/.test(tag)) out.textContent = tag;
    if (ios) showIos();
  };
  try {
    const kept = JSON.parse(localStorage.getItem('arion-version') || 'null');
    if (kept && Date.now() - kept.at < 600e3) return show(kept.tag, kept.ios);
  } catch {}
  try {
    const r = await fetch('https://api.github.com/repos/BakuretsuBaka/Arion/releases/latest');
    if (!r.ok) return;
    const release = await r.json();
    const tag = String(release.tag_name || '').replace(/^v/, '');
    const ios = (release.assets || []).some(a => a.name === 'Arion-ios-unsigned.ipa');
    show(tag, ios);
    try { localStorage.setItem('arion-version', JSON.stringify({ tag, ios, at: Date.now() })); } catch {}
  } catch {}
})();
