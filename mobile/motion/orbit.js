import { animate as anime, stagger } from 'animejs';
import { animate as motion } from 'framer-motion/dom';



function element(parent, css) {
  const node = document.createElement('span');
  node.style.cssText = css;
  parent.append(node);
  return node;
}

// The Flutter canvas owns the dialog, text and controls. This layer only
// paints a short celebration over the space reserved for the orbit artwork.
export function playOrbit(left, top, width, height, color) {
  const palette = ['#' + (color >>> 0).toString(16).slice(-6), '#ffffff'];
  if (width <= 0 || height <= 0 || matchMedia('(prefers-reduced-motion: reduce)').matches) return null;
  const root = element(document.body, [
    'position:fixed;display:block;z-index:999;pointer-events:none;overflow:hidden;contain:strict',
    `left:${left}px;top:${top}px;width:${width}px;height:${height}px`,
  ].join(';'));
  root.setAttribute('aria-hidden', 'true');
  root.setAttribute('data-orbit-burst', '');

  const compact = innerWidth < 760;
  const tracks = (compact ? [0,1] : [0,1,2]).map(index => {
    const heart = element(root, [
      'position:absolute;left:50%;top:50%;translate:-50% -50%;opacity:0;will-change:transform,opacity',
      'font:64px/1 sans-serif;color:' + palette[0],
    ].join(';'));
    heart.textContent = '♥';
    return motion(heart, {opacity:[0,.8,0],scale:[.4,1,1.3],y:[0,-22,-55]}, {
      duration:.72,delay:index*.08,ease:'easeInOut',
    });
  });
  const sparks = Array.from({ length: compact ? 8 : 14 }, (_, index) => {
    const color = palette[index % palette.length];
    return element(root, [
      'position:absolute;left:50%;top:51%;border-radius:50%;opacity:0;will-change:transform,opacity',
      `background:${color};box-shadow:0 0 5px ${color}`,
      `width:${index % 4 === 0 ? 5 : 3}px;aspect-ratio:1`,
    ].join(';'));
  });
  const angle = index => index / sparks.length * Math.PI * 2;
  const particles = anime(sparks, {
    x: (_, index) => [0, Math.cos(angle(index)) * width * (0.32 + index % 3 * 0.045)],
    y: (_, index) => [0, Math.sin(angle(index)) * height * 0.39],
    opacity: [0, 1, 0],
    scale: [0.6, 1.4, 0.2],
    duration: 820,
    delay: stagger(21, { from: 'center' }),
    ease: 'inOutSine',
  });

  function stop() {
    clearTimeout(cleanup);
    window.removeEventListener('resize', stop);
    tracks.forEach(track => track.stop());
    particles.cancel();
    root.remove();
  }
  const cleanup = setTimeout(stop, 1200);
  window.addEventListener('resize', stop, { once: true });
  return stop;
}
