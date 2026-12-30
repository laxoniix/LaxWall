'use strict';

const find = selector => document.querySelector(selector);
const hero = find('.hero');
const controls = find('.controls');
const scene = find('#scene');
const surface = find('#water');
const paint = surface.getContext('2d', { alpha: false });
const play = find('#play');
const sceneButtons = [...document.querySelectorAll('[data-scene]')];
const picker = find('#file');
const video = find('#local');
const feedback = find('.feedback');
const motion = matchMedia('(prefers-reduced-motion: reduce)');

let userClip = '';
let selected = 'night';
let running = !motion.matches;
let onScreen = true;
let animation = 0;
let last = 0;
let elapsed = 0;
let messageTimer;
let change = 0;

function announce(text) {
  clearTimeout(messageTimer);
  feedback.textContent = text;
  messageTimer = setTimeout(() => { feedback.textContent = ''; }, 6500);
}

// Only repaint the water. Depth changes both the scale and speed of the ripples.
function ripple(time) {
  if (time - last > 1000 / 24 && scene.complete && scene.naturalWidth) {
    elapsed += Math.min(65, time - last) / 1000;
    last = time;
    const { width, height } = surface;
    const scale = scene.naturalWidth / width;
    for (let y = 0; y < height; y += 2) {
      const z = (y + 1) / height;
      const phase = 146 * Math.sqrt(z);
      const vertical = Math.sin(phase - elapsed * 2.2) + .66 * Math.sin(phase * 2.37 - elapsed * 3.1);
      const horizontal = Math.cos(phase * .41 + elapsed * 1.4) + Math.sin(phase * 1.3 - elapsed * 2.9);
      const x = 10 + 5 * horizontal * z;
      const src = scene.naturalHeight - (height - y) * scale + vertical * z * 5;
      paint.drawImage(scene, x, Math.min(scene.naturalHeight - 2 * scale, src),
        scene.naturalWidth - 20, 2 * scale, 0, y, width, 2);
    }
    surface.hidden = false;
  }
  animation = requestAnimationFrame(ripple);
}

function update() {
  cancelAnimationFrame(animation);
  const active = running && onScreen && !document.hidden;
  if (active && !userClip && paint) animation = requestAnimationFrame(ripple);
  if (active && userClip) {
    video.play().catch(error => {
      if (error.name === 'NotAllowedError') {
        running = false;
        update();
      }
    });
  } else video.pause();
  play.classList.toggle('paused', !running);
  play.title = running ? 'Pause wallpaper' : 'Play wallpaper';
  play.setAttribute('aria-label', play.title);
  play.disabled = !userClip && !paint;
}

function releaseClip() {
  if (!userClip) return;
  video.pause();
  video.removeAttribute('src');
  video.load();
  URL.revokeObjectURL(userClip);
  userClip = '';
  hero.classList.remove('local');
  find('#choose span').textContent = 'Try your own video';
}

function select(name) {
  const request = ++change;
  const next = new Image();
  next.onload = () => {
    if (request !== change) return;
    releaseClip();
    selected = name;
    surface.hidden = true;
    scene.src = next.src;
    sceneButtons.forEach(button => button.setAttribute('aria-pressed', button.dataset.scene === name));
    if (!motion.matches && scene.animate) {
      scene.animate([{ opacity: .38 }, { opacity: 1 }], { duration: 420, easing: 'ease-out' });
    }
    update();
  };
  next.onerror = () => { if (request === change) announce('Couldn’t load that preview. Please try again.'); };
  next.src = name + '.webp';
}

sceneButtons.forEach(button => {
  button.addEventListener('click', () => select(button.dataset.scene));
});
play.addEventListener('click', () => {
  running = !running;
  update();
});
find('#choose').addEventListener('click', () => picker.click());
picker.addEventListener('change', () => {
  const file = picker.files[0];
  picker.value = '';
  if (!file) return;
  if (!file.type.startsWith('video/')) {
    announce('Choose a video file that your browser can play.');
    return;
  }
  ++change;
  releaseClip();
  userClip = URL.createObjectURL(file);
  video.src = userClip;
  video.muted = true;
  video.load();
  hero.classList.add('local');
  find('#choose span').textContent = 'Choose another video';
  sceneButtons.forEach(button => button.setAttribute('aria-pressed', 'false'));
  feedback.textContent = '';
  update();
});
video.addEventListener('error', () => {
  if (!userClip || !video.error) return;
  releaseClip();
  select(selected);
  announce('This browser can’t play that video. Try an H.264 MP4.');
});
motion.addEventListener('change', () => {
  running = !motion.matches;
  update();
});
document.addEventListener('visibilitychange', update);
if ('IntersectionObserver' in window) {
  new IntersectionObserver(([entry]) => {
    onScreen = entry.isIntersecting;
    update();
  }).observe(hero);
  const reveal = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) {
        entry.target.classList.add('arrive');
        reveal.unobserve(entry.target);
      }
    }
  });
  reveal.observe(find('.screens'));
  reveal.observe(find('.slots'));
}
surface.hidden = true;
controls.hidden = false;
update();

const pan = find('#pan');
const display = find('.tall');
const photo = find('.tall img');
let drag;

function frame() {
  photo.style.objectPosition = pan.value + '% 50%';
}
pan.addEventListener('input', frame);
display.addEventListener('pointerdown', event => {
  display.setPointerCapture(event.pointerId);
  drag = { x: event.clientX, position: Number(pan.value) };
});
display.addEventListener('pointermove', event => {
  if (!drag || !display.hasPointerCapture(event.pointerId)) return;
  const overflow = display.clientHeight * 16 / 9 - display.clientWidth;
  pan.value = drag.position + (drag.x - event.clientX) * 100 / overflow;
  frame();
});
display.addEventListener('lostpointercapture', () => { drag = null; });
find('figcaption').hidden = false;

const copy = find('.copy');
let copyTimer;
copy.hidden = false;
copy.addEventListener('click', async () => {
  const script = find('#script');
  try {
    await navigator.clipboard.writeText(script.textContent);
    copy.textContent = 'Copied';
  } catch {
    const range = document.createRange();
    range.selectNodeContents(script);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    copy.textContent = 'Selected for copying';
  }
  clearTimeout(copyTimer);
  copyTimer = setTimeout(() => { copy.textContent = 'Copy commands'; }, 2400);
});
