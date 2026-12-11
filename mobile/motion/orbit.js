import { animate as anime, stagger } from 'animejs';
import { animate as motion } from 'framer-motion/dom';

const palette = ['#e7c8ff', '#bd8bff', '#f3a5dc'];

function element(parent, css) {
  const node = document.createElement('span');
  node.style.cssText = css;
  parent.append(node);
  return node;
}

// The Flutter canvas owns the dialog, text and controls. This layer only
// paints a short celebration over the space reserved for the orbit artwork.
export function playOrbit(left, top, width, height) {
  if (width <= 0 || height <= 0 || matchMedia('(prefers-reduced-motion: reduce)').matches) return null;
  const root = element(document.body, [
    'position:fixed;display:block;z-index:999;pointer-events:none;overflow:hidden',
    `left:${left}px;top:${top}px;width:${width}px;height:${height}px`,
  ].join(';'));
  root.setAttribute('aria-hidden', 'true');
  root.setAttribute('data-orbit-burst', '');

  const tracks = [-23, 18, -43].map((angle, index) => {
    const track = element(root, `position:absolute;inset:30% 11%;transform:rotate(${angle}deg)`);
    const ring = element(track, [
      'position:absolute;inset:0;border-radius:50%;opacity:0',
      `border:1px solid ${palette[index]};box-shadow:0 0 12px ${palette[index]}55`,
    ].join(';'));
    return motion(ring, { opacity: [0, 0.8, 0], scale: [0.55, 1, 1.15] }, {
      duration: 0.82, delay: index * 0.065, ease: [0.16, 1, 0.3, 1],
    });
  });
  const sparks = Array.from({ length: width < 360 ? 10 : 14 }, (_, index) => {
    const color = palette[index % palette.length];
    return element(root, [
      'position:absolute;left:50%;top:51%;border-radius:50%;opacity:0',
      `background:${color};box-shadow:0 0 10px ${color}`,
      `width:${index % 4 === 0 ? 5 : 3}px;aspect-ratio:1`,
    ].join(';'));
  });
  const angle = index => index / sparks.length * Math.PI * 2;
  const particles = anime(sparks, {
    x: (_, index) => [0, Math.cos(angle(index)) * width * (0.32 + index % 3 * 0.045)],
    y: (_, index) => [0, Math.sin(angle(index)) * height * 0.39],
    opacity: [0, 1, 0],
    scale: [0.6, 1.4, 0.2],
    duration: 680,
    delay: stagger(21, { from: 'center' }),
    ease: 'outCubic',
  });

  function stop() {
    clearTimeout(cleanup);
    window.removeEventListener('resize', stop);
    tracks.forEach(track => track.stop());
    particles.cancel();
    root.remove();
  }
  const cleanup = setTimeout(stop, 1040);
  window.addEventListener('resize', stop, { once: true });
  return stop;
}
