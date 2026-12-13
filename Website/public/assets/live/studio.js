import * as T from '../vendor/three.module.min.js';
import {
  vertex,
  fragment,
  visibility,
  ledVertex,
  ledFragment,
  insetVertex,
  insetFragment,
} from './materials.js';

const LEDS = 108;
const RATE = 60;
const ROWS = 600;

async function binary(name) {
  const response = await fetch(new URL(name, import.meta.url));
  if (!response.ok) throw new Error(name);
  return response.arrayBuffer();
}

// Decode the Blender export into one indexed draw for all rigid surfaces.
function unpack(buffer) {
  const [count, length] = new Uint32Array(buffer, 0, 2);
  if (buffer.byteLength !== 8 + count * 10 + length * 2 + LEDS * 12)
    throw new Error('Invalid studio');
  const xyz = new Int16Array(buffer, 8, count * 3);
  const packed = new Int8Array(buffer, 8 + count * 6, count * 4);
  const positions = new Float32Array(count * 3);
  const normals = new Int8Array(count * 3);
  const ids = new Uint8Array(count);
  for (let i = 0; i < count; i++) {
    ids[i] = packed[4 * i + 3];
    const scale = ids[i] === 4 || ids[i] === 5 ? 8000 : 32767;
    for (let k = 0; k < 3; k++) {
      positions[3 * i + k] = xyz[3 * i + k] / scale;
      normals[3 * i + k] = packed[4 * i + k];
    }
  }
  const geo = new T.BufferGeometry();
  geo.setAttribute('position', new T.BufferAttribute(positions, 3));
  geo.setAttribute('normal', new T.BufferAttribute(normals, 3, true));
  geo.setAttribute('surface', new T.BufferAttribute(ids, 1));
  geo.setIndex(new T.BufferAttribute(new Uint16Array(buffer, 8 + count * 10, length), 1));
  const centers = new Float32Array(buffer.slice(8 + count * 10 + length * 2));
  return { geo, centers };
}

function smooth(value, a = 0, b = 1) {
  const t = Math.min(1, Math.max(0, (value - a) / (b - a)));
  return t * t * (3 - 2 * t);
}

// Match the Cycles lens and shift, then descend toward the more colorful lower rail.
function position(camera, t) {
  const angle = ((130 * Math.PI) / 180) * smooth(t, 0, 0.94);
  const radius = 2.14 * Math.exp(-1.98 * smooth(t, 0.1, 1) ** 1.35);
  const x = 0.264 * smooth(t, 0.3, 0.96);
  const y = -0.002 * smooth(t, 0.35, 1);
  const z = 0.191 + 0.05 * smooth(t, 0, 0.42) - 0.145 * smooth(t, 0.43, 1);
  camera.position.set(
    x + radius * Math.sin(angle),
    y - radius * Math.cos(angle),
    z + radius * (0.15748 + 0.132 * Math.sin(Math.PI * t)),
  );
  camera.lookAt(x, y, z);
  camera.updateMatrixWorld();
}

export async function start(canvas, context, recover, active) {
  const [model, colors, desktop] = await Promise.all([
    binary('studio.bin'),
    binary('strip.bin'),
    new T.TextureLoader().loadAsync(new URL('desk.webp', import.meta.url).href),
  ]);
  if (!active()) {
    desktop.dispose();
    return;
  }
  if (colors.byteLength !== ROWS * LEDS * 3) throw new Error('Invalid LED track');
  const { geo, centers } = unpack(model);
  const tour = document.querySelector('.tour');
  const host = tour.querySelector('.scene');
  const video = host.querySelector('video');
  const motion = tour.querySelector('.motion input');
  const light = tour.querySelector('.preview input');
  const renderer = new T.WebGLRenderer({ canvas, context, antialias: true });
  renderer.setClearColor(0x060b14);
  const scene = new T.Scene();
  const camera = new T.PerspectiveCamera((360 / Math.PI) * Math.atan(9 / 58), 2, 0.075, 8);
  camera.up.set(0, 0, 1);
  camera.projectionMatrix.elements[8] = -1 / 3;
  camera.projectionMatrixInverse.copy(camera.projectionMatrix).invert();
  position(camera, 0);

  // Expand the Adalight RGB stream once. WebGL2 uses sized RGBA8 storage.
  const rgb = new Uint8Array(colors);
  const rgba = new Uint8Array(ROWS * LEDS * 4);
  for (let i = 0; i < ROWS * LEDS; i++) {
    rgba[4 * i] = rgb[3 * i];
    rgba[4 * i + 1] = rgb[3 * i + 1];
    rgba[4 * i + 2] = rgb[3 * i + 2];
    rgba[4 * i + 3] = 255;
  }
  // Approximate diffusion on the plaster with a wider footprint than the lenses.
  const blurred = new Uint8Array(rgba.length);
  for (let i = 0; i < LEDS * ROWS; i++) {
    for (let channel = 0; channel < 3; channel++) {
      let sum = 0;
      for (let j = -5; j <= 5; j++) {
        const next = i - (i % LEDS) + ((i + j + LEDS) % LEDS);
        sum += rgba[next * 4 + channel] * (6 - Math.abs(j));
      }
      blurred[4 * i + channel] = Math.round(sum / 36);
    }
    blurred[4 * i + 3] = 255;
  }
  const bounce = new T.DataTexture(blurred, LEDS, ROWS, T.RGBAFormat);
  bounce.minFilter = bounce.magFilter = T.LinearFilter;
  bounce.wrapT = T.RepeatWrapping;
  bounce.needsUpdate = true;
  const strip = new T.DataTexture(rgba, LEDS, ROWS, T.RGBAFormat);
  strip.minFilter = strip.magFilter = T.LinearFilter;
  strip.wrapT = T.RepeatWrapping;
  strip.needsUpdate = true;
  const film = new T.VideoTexture(video);
  // A phone can defer video loading until a user gesture. Keep the tour usable.
  const posters = [host.querySelector('.unlit'), host.querySelector('img')].map((img) => {
    const texture = new T.Texture(img);
    texture.minFilter = T.LinearFilter;
    texture.generateMipmaps = false;
    return texture;
  });
  // The geometry is static. Determine which surfaces the Cycles camera saw once,
  // so its animated lighting can be sampled on the moving model without
  // projecting the monitor onto the wall or the keyboard onto the desk.
  const reference = new T.WebGLRenderTarget(1920, 960, {
    minFilter: T.NearestFilter,
    magFilter: T.NearestFilter,
  });
  const uniforms = {
    visibleSurface: { value: reference.texture },
    desktop: { value: desktop },
    original: {
      value: new T.Matrix4().multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse),
    },
    poster: { value: 0 },
    narrow: { value: 0 },
    movie: { value: film },
    bounce: { value: bounce },
    leds: { value: strip },
    lit: { value: 1 },
    timeRow: { value: 0 },
    progress: { value: 0 },
  };
  const studio = new T.Mesh(
    geo,
    new T.ShaderMaterial({
      uniforms,
      vertexShader: vertex,
      fragmentShader: fragment,
      side: T.DoubleSide,
    }),
  );
  scene.add(studio);
  const surfacePass = new T.ShaderMaterial({
    uniforms: { original: uniforms.original },
    vertexShader: vertex,
    fragmentShader: visibility,
    side: T.DoubleSide,
  });
  const quad = new T.PlaneGeometry(0.046, 0.046);
  const bulbs = new T.InstancedBufferGeometry().copy(quad);
  bulbs.setAttribute('center', new T.InstancedBufferAttribute(centers, 3));
  bulbs.setAttribute(
    'pixel',
    new T.InstancedBufferAttribute(
      Float32Array.from({ length: LEDS }, (_, i) => i),
      1,
    ),
  );
  bulbs.instanceCount = LEDS;
  const glow = new T.Mesh(
    bulbs,
    new T.ShaderMaterial({
      uniforms,
      vertexShader: ledVertex,
      fragmentShader: ledFragment,
      transparent: true,
      depthWrite: false,
      side: T.DoubleSide,
      blending: T.AdditiveBlending,
      forceSinglePass: true,
    }),
  );
  glow.frustumCulled = false;
  scene.add(glow);
  const inset = new T.Mesh(
    quad,
    new T.ShaderMaterial({
      uniforms,
      vertexShader: insetVertex,
      fragmentShader: insetFragment,
      transparent: true,
      depthWrite: false,
      depthTest: false,
    }),
  );
  inset.frustumCulled = false;
  inset.renderOrder = 2;
  scene.add(inset);

  let running = true,
    visible = true,
    pending = 0,
    target = 0,
    t = 0,
    travel = 1;
  let previous = 0,
    lastTime = -1,
    dirty = true,
    failed = false,
    // Safari can hand WebGL a black frame from a video that never played, for
    // example when Low Power Mode blocks autoplay. Show the still until then.
    decoded = false,
    blocked = false;
  const events = new AbortController();
  const options = { signal: events.signal, passive: true };
  const label = motion.getAttribute('aria-label');
  const labels =
    document.documentElement.lang === 'de'
      ? ['Film abspielen', 'Film pausieren']
      : ['Play movie', 'Pause movie'];
  const originalTitle = motion.parentElement.title;
  function refreshLabel() {
    const text = labels[Number(motion.checked)];
    motion.setAttribute('aria-label', text);
    motion.parentElement.title = text;
  }
  function schedule() {
    if (running && visible && !document.hidden && !pending) pending = requestAnimationFrame(draw);
  }
  function update() {
    dirty = true;
    schedule();
  }
  function scroll() {
    target = Math.min(1, Math.max(0, -tour.getBoundingClientRect().top / travel));
    schedule();
  }
  function resize() {
    travel = Math.max(1, parseFloat(getComputedStyle(tour, '::after').height) || 1);
    const width = Math.min(1920, Math.round(host.clientWidth * Math.min(devicePixelRatio, 1.8)));
    uniforms.narrow.value = Number(innerWidth <= 900);
    renderer.setSize(width, Math.round(width / 2), false);
    scroll();
    update();
  }
  function playback() {
    if (!running) return;
    if (!motion.checked || !visible || document.hidden) video.pause();
    else if (video.paused)
      video.play().catch((error) => {
        if (running && error.name !== 'AbortError') {
          motion.checked = false;
          blocked = error.name === 'NotAllowedError';
          refreshLabel();
        }
      });
    refreshLabel();
    update();
  }
  // Where muted autoplay is blocked, the first tap or key press starts the movie.
  function retry(event) {
    if (!blocked || event.target.closest?.('.motion')) return;
    blocked = false;
    motion.checked = true;
    playback();
  }
  function noteFrame() {
    if (decoded || video.paused || !(video.currentTime > 0)) return;
    decoded = true;
    update();
  }
  renderer.debug.onShaderError = (gl, program, vs, fs) => {
    console.warn(gl.getProgramInfoLog(program), gl.getShaderInfoLog(vs), gl.getShaderInfoLog(fs));
    failed = true;
  };
  scene.overrideMaterial = surfacePass;
  glow.visible = inset.visible = false;
  renderer.setRenderTarget(reference);
  renderer.render(scene, camera);
  renderer.setRenderTarget(null);
  scene.overrideMaterial = null;
  surfacePass.dispose();

  function draw(now) {
    pending = 0;
    if (!running || !visible || document.hidden) return;
    const dt = Math.min(50, now - previous);
    previous = now;
    const moving = t !== target;
    t += (target - t) * (1 - Math.exp(-dt / 63));
    if (Math.abs(t - target) < 0.00015) t = target;
    // The same opaque canvas owns the view from the very first frame.
    const poster = video.readyState < 2 || !decoded;
    const still = posters[Number(light.checked)];
    if (poster && !still.image.naturalWidth) {
      canvas.hidden = true;
      return;
    }
    const time = poster ? 0 : video.currentTime;
    if (dirty || moving || time !== lastTime) {
      if (poster && !still.version) still.needsUpdate = true;
      uniforms.poster.value = Number(poster);
      uniforms.movie.value = poster ? still : film;
      position(camera, t);
      uniforms.progress.value = t;
      uniforms.lit.value = Number(light.checked);
      uniforms.timeRow.value = (time * RATE + 0.5) / ROWS;
      inset.visible = t > 0.55;
      glow.visible = light.checked && t > 0.57;
      try {
        renderer.render(scene, camera);
      } catch (error) {
        console.warn(error);
        failed = true;
      }
      if (failed) return recover();
      canvas.hidden = false;
      lastTime = time;
      dirty = false;
    }
    if (t !== target || (!frameClock && !poster && !video.paused)) schedule();
  }
  // At rest, only draw when the decoder delivers a frame. Scrolling still
  // runs at the display refresh rate, including while playback is paused.
  const frameClock = typeof video.requestVideoFrameCallback === 'function';
  let frameHandle;
  function onFrame() {
    if (!running) return;
    noteFrame();
    update();
    frameHandle = video.requestVideoFrameCallback(onFrame);
  }
  if (frameClock) frameHandle = video.requestVideoFrameCallback(onFrame);
  canvas.hidden = true;
  host.append(canvas);
  tour.classList.add('realtime');
  const observer = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    playback();
  });
  observer.observe(host);
  const size = new ResizeObserver(resize);
  size.observe(host);
  window.addEventListener('scroll', scroll, options);
  window.addEventListener('resize', resize, options);
  document.addEventListener('visibilitychange', playback, options);
  motion.addEventListener('change', playback, options);
  light.addEventListener('change', update, options);
  for (const texture of posters) texture.image.addEventListener('load', update, options);
  video.addEventListener('loadeddata', update, options);
  video.addEventListener('seeked', update, options);
  video.addEventListener('playing', update, options);
  video.addEventListener('timeupdate', noteFrame, options);
  for (const type of ['click', 'touchend', 'keydown'])
    document.addEventListener(type, retry, { ...options, capture: true });
  video.addEventListener('error', recover, options);
  if (video.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) video.load();
  resize();
  t = target;
  playback();
  return () => {
    running = false;
    cancelAnimationFrame(pending);
    if (frameClock) video.cancelVideoFrameCallback(frameHandle);
    observer.disconnect();
    size.disconnect();
    events.abort();
    tour.classList.remove('realtime');
    canvas.remove();
    motion.setAttribute('aria-label', label);
    motion.parentElement.title = originalTitle;
    for (const resource of [
      film,
      ...posters,
      strip,
      bounce,
      inset.material,
      studio.material,
      glow.material,
      geo,
      desktop,
      reference,
      quad,
      bulbs,
      renderer,
    ])
      resource.dispose();
  };
}
