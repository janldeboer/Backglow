// Keep the no-script tour available if WebGL or the local model cannot be loaded.
const preference = matchMedia('(prefers-reduced-motion: reduce)');
let stop;
let generation = 0;
const fallback = document.createElement('link');
fallback.rel = 'stylesheet';
fallback.href = '/orbit.css';

async function configure() {
  const request = ++generation;
  stop?.();
  stop = null;
  fallback.remove();
  if (preference.matches) return;
  const canvas = document.createElement('canvas');
  canvas.setAttribute('aria-hidden', 'true');
  function recover() {
    if (request !== generation) return;
    generation++;
    stop?.();
    stop = null;
    document.head.append(fallback);
  }
  try {
    const gl = canvas.getContext('webgl2', {
      alpha: false,
      antialias: true,
      powerPreference: 'low-power',
    });
    if (!gl) return recover();
    canvas.addEventListener('webglcontextlost', recover, { once: true });
    const module = await import('./studio.js');
    if (request !== generation) return;
    const cleanup = await module.start(canvas, gl, recover, () => request === generation);
    if (request === generation) stop = cleanup;
    else cleanup?.();
  } catch (error) {
    console.warn('Using the rendered camera path.', error);
    recover();
  }
}
preference.addEventListener('change', configure);
configure();
