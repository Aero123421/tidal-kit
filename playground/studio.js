// The host owns display scheduling and input delivery. The same Zig model
// paints and hit-tests every button in the terminal and in this player.
const canvas = document.querySelector('#studio');
const msg = document.querySelector('#msg');
const state = document.querySelector('#state');
const help = document.querySelector('#help');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const titles = ['Orbit', 'Silk', 'Alpine'];
const keys = new Map(Object.entries({ArrowLeft:8,Tab:9,ArrowRight:10,ArrowUp:11,ArrowDown:12,Enter:13,Escape:27}));
const fail = error => {
  msg.hidden = false;
  msg.textContent = '描画を開始できませんでした。保存したHTMLをWebAssembly対応ブラウザで開いてください。';
  console.error(error);
};
async function start() {
  const data = Uint8Array.from(atob('WASM_BYTES'), c => c.charCodeAt(0));
  const {instance:{exports:api}} = await WebAssembly.instantiate(data, {});
  const ctx = canvas.getContext('2d', {alpha:false});
  if (!ctx) throw Error('Canvas 2D');
  let pixels, next = 0, last = -Infinity, resize = true, urgent = false;
  let pointerId = null, description = '', moving = false, stopped = false;
  const schedule = (force = true) => {
    if (stopped || document.hidden || help.open) return;
    urgent ||= force;
    if (!next) next = requestAnimationFrame(paint);
  };
  function paint(now) {
    next = 0;
    if (stopped || document.hidden || help.open) return;
    if (!urgent && now - last < 32) return schedule(false);
    urgent = false;
    try {
      if (resize) {
        const cw = Math.max(1, canvas.clientWidth), ch = Math.max(1, canvas.clientHeight);
        const scale = Math.min(devicePixelRatio || 1, 1600 / Math.max(cw, ch), Math.sqrt(940000 / (cw * ch)));
        const w = Math.max(1, Math.round(cw * scale)), h = Math.max(1, Math.round(ch * scale));
        if (!api.resize(w,h)) throw Error('resize');
        if (!pixels || w !== canvas.width || h !== canvas.height) {
          canvas.width = w;
          canvas.height = h;
          pixels = ctx.createImageData(w,h);
          pixels.data.fill(255);
        }
        resize = false;
      }
      const ptr = api.update(now / 1000, Number(reduced.matches));
      if (!ptr) throw Error('frame');
      if (ptr > 1) {
        const src = new Uint8Array(api.memory.buffer,ptr,pixels.width*pixels.height*3);
        const dst = pixels.data;
        for (let i=0,j=0; i<src.length; i+=3,j+=4) {
          dst[j] = src[i]; dst[j+1] = src[i+1]; dst[j+2] = src[i+2];
        }
        ctx.putImageData(pixels, 0, 0);
        msg.hidden = true;
        last = now;
        const flag = api.status();
        const name = titles[flag & 3];
        moving = Boolean(flag & 32);
        const status = reduced.matches ? 'コマ送り' : flag & 4 ? '一時停止' : '再生中';
        const text = [name, status, (flag >>> 8) / 100 + '倍', flag & 8 ? '調整中' : '', flag & 16 ? '作品のみ' : ''].join(' ');
        if (canvas.dataset.status !== String(flag)) canvas.dataset.status = flag;
        if (text !== description) {
          description = text;
          state.textContent = text;
          document.title = 'Tidal Studio · ' + name;
        }
      }
      if (moving) schedule(false);
    } catch (error) {
      stopped = true;
      fail(error);
    }
  }
  function cancel() {
    if (pointerId !== null && canvas.hasPointerCapture(pointerId)) canvas.releasePointerCapture(pointerId);
    pointerId = null;
    api.pointer(3,0,0);
    api.sleep();
    schedule();
  }
  function dispatch(event, phase) {
    const rect = canvas.getBoundingClientRect();
    const x = (event.clientX - rect.left) * canvas.width / rect.width;
    const y = (event.clientY - rect.top) * canvas.height / rect.height;
    const active = api.pointer(phase,x,y);
    canvas.style.cursor = active ? 'pointer' : 'default';
    schedule(phase !== 0 || !moving);
  }
  canvas.addEventListener('pointerdown', event => {
    if (!event.isPrimary || event.button !== 0 || pointerId !== null) return;
    canvas.focus({preventScroll:true});
    pointerId = event.pointerId;
    canvas.setPointerCapture(pointerId);
    dispatch(event,1);
  });
  canvas.addEventListener('pointermove', event => {
    if (event.isPrimary && (pointerId === null || event.pointerId === pointerId)) dispatch(event,0);
  });
  canvas.addEventListener('pointerup', event => {
    if (event.pointerId !== pointerId) return;
    pointerId = null;
    dispatch(event,2);
    if (event.pointerType === 'touch') api.pointer(3,0,0);
  });
  for (const name of ['pointercancel','lostpointercapture']) {
    canvas.addEventListener(name, event => { if (event.pointerId === pointerId) cancel(); });
  }
  canvas.addEventListener('pointerleave', () => {
    if (pointerId === null) { api.pointer(3,0,0); schedule(); }
  });
  help.querySelector('button').onclick = () => help.close();
  help.addEventListener('close', () => { api.sleep(); canvas.focus(); schedule(); });
  window.addEventListener('keydown', event => {
    if (event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return;
    if (event.key === '?') {
      event.preventDefault();
      if (help.open) help.close();
      else { cancel(); help.showModal(); }
      return;
    }
    if (help.open) return;
    if (event.key.toLowerCase() === 's') {
      event.preventDefault();
      if (event.repeat) return;
      canvas.toBlob(blob => {
        if (!blob) return;
        const link = document.createElement('a');
        link.href = URL.createObjectURL(blob);
        link.download = 'Tidal-' + titles[api.status() & 3] + '.png';
        link.click();
        setTimeout(() => URL.revokeObjectURL(link.href), 15000);
      });
      return;
    }
    const code = keys.get(event.key) ?? (/^[123 aibhknr]$/i.test(event.key) && event.key.charCodeAt(0));
    if (!code) return;
    event.preventDefault();
    if (event.repeat && /^[ ahr]$/i.test(event.key)) return;
    api.key(code,Number(event.shiftKey));
    schedule();
  });
  document.addEventListener('visibilitychange', cancel);
  window.addEventListener('blur', cancel);
  window.addEventListener('resize', () => { resize = true; cancel(); });
  reduced.addEventListener('change', () => { api.sleep(); schedule(); });
  canvas.focus();
  schedule();
}
start().catch(fail);
