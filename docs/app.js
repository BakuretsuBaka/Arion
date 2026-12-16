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
  : /Windows/.test(ua) ? 'windows'
  : /Mac OS X/.test(ua) && !/iPhone|iPad/.test(ua) && navigator.maxTouchPoints < 2 ? 'mac'
  : /Linux/.test(ua) ? 'linux'
  : null;

if (os) {
  const card = document.querySelector(`.card[data-os="${os}"]`);
  card.classList.add('yours');
  const button = document.getElementById('smart');
  button.textContent = `Download for ${card.querySelector('h3').textContent} — free`;
}
