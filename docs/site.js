// Older builds linked to help topics on the site root. Preserve those bookmarks.
if (document.querySelector('.hero')) {
  function guideLink() {
    if (['#use', '#setup', '#install', '#permissions', '#languages', '#try-it', '#shortcuts', '#number-keys', '#paste-last',
         '#writing-tools', '#translate', '#gemma', '#history', '#dictionary', '#files', '#help'].includes(location.hash)) {
      location.replace('guide.html' + location.hash);
    }
  }
  guideLink();
  window.addEventListener('hashchange', guideLink);
}

// The Mac app bundles only the Mac pages. Other links go to the website.
// Keep relative links when previewing the complete site from a local folder.
if (location.protocol === 'file:' && location.pathname.includes('.app/Contents/Resources/')) {
  for (const link of document.querySelectorAll('a[href="iphone.html"], a[href="iphone-privacy.html"], a[href="about.html"]')) {
    link.href = new URL(link.getAttribute('href'), 'https://siloquy.jeunj.com/');
  }
}

// The same two Bézier curves as SetupKeyArt in Siloquy.
const strands = document.querySelector('#strands');
if (strands) {
  for (let i = 0; i <= 34; i++) {
    const t = i / 34;
    const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    path.setAttribute('d', [
      'M', -24, 194 + 35*t,
      'C', 95, 191 - 51*t, 73 + 51*t, -141 + 554*t, 187 + 42*t, 123 + 105*t,
      'C', 290 + 40*t, 369 - 419*t, 333 + 24*t, 391 - 245*t, 462, 130 + 58*t
    ].join(' '));
    strands.append(path);
  }
}

// All examples remain readable when scripting is unavailable.
for (const group of document.querySelectorAll('.choices')) {
  const buttons = group.querySelectorAll('button');
  function select(selected) {
    for (const button of buttons) {
      const active = button === selected;
      button.setAttribute('aria-pressed', String(active));
      document.getElementById(button.getAttribute('aria-controls')).hidden = !active;
    }
  }
  for (const button of buttons) button.addEventListener('click', () => select(button));
  select(buttons[0]);
  group.hidden = false;
}

// Use native fragment navigation so app links, Back and offline pages work alike.
const guide = document.querySelector('.guide');
if (guide) {
  const links = Array.from(guide.querySelectorAll('.contents a'));
  const mast = guide.querySelector('.mast');
  const topics = guide.querySelector('.topics');
  if (topics) {
    topics.hidden = false;
    topics.addEventListener('click', () => {
      topics.setAttribute('aria-expanded', String(topics.getAttribute('aria-expanded') !== 'true'));
    });
    // Collapse before following the link so the heading lands below the masthead.
    document.getElementById(topics.getAttribute('aria-controls')).addEventListener('click', event => {
      if (event.target.closest('a')) topics.setAttribute('aria-expanded', 'false');
    });
  }
  function currentChapter() {
    const top = mast.offsetHeight + 24;
    const last = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 2;
    const visible = links.filter(link => document.querySelector(link.hash).getClientRects().length);
    const current = last ? visible.at(-1) : visible.filter(link =>
      document.querySelector(link.hash).getBoundingClientRect().top <= top
    ).at(-1) || visible[0];

    for (const link of links) {
      if (link === current) link.setAttribute('aria-current', 'location');
      else link.removeAttribute('aria-current');
    }
    // Only the Mac guide alternates between two chapters on one page.
    if (!guide.querySelector('.for-use')) return;
    const page = current?.hash === '#help' ? '#help' : current?.closest('.for-setup') ? '#setup' : '#use';
    for (const link of mast.querySelectorAll('nav a')) {
      if (link.pathname === location.pathname && link.hash === page) link.setAttribute('aria-current', 'location');
      else link.removeAttribute('aria-current');
    }
  }
  window.addEventListener('scroll', currentChapter, { passive: true });
  window.addEventListener('resize', currentChapter);
  window.addEventListener('hashchange', currentChapter);
  window.addEventListener('pageshow', currentChapter);
  currentChapter();
}
