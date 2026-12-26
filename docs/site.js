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

// Highlight the current chapter without changing the URL as people read.
const chapters = Array.from(document.querySelectorAll('.contents a'));
if (chapters.length) {
  const sections = chapters.map(link => document.querySelector(link.hash));
  function currentChapter() {
    const last = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 2;
    const index = last ? sections.length - 1 : Math.max(0, sections.filter(s => s.getBoundingClientRect().top <= 100).length - 1);
    chapters.forEach((link, i) => {
      if (i === index) link.setAttribute('aria-current', 'location');
      else link.removeAttribute('aria-current');
    });
  }
  window.addEventListener('scroll', currentChapter, { passive: true });
  window.addEventListener('resize', currentChapter);
  window.addEventListener('pageshow', currentChapter);
  currentChapter();
}
