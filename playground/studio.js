// The host owns display scheduling and input delivery. The same Zig model
// paints and hit-tests every button in the terminal and in this player.
const canvas = document.querySelector('#studio');
const msg = document.querySelector('#msg');
const state = document.querySelector('#state');
const help = document.querySelector('#help');
const guide = document.querySelector('#guide');
const save = document.querySelector('#save');
const saveError = document.querySelector('#saveError');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const titles = ['Orbit', 'Silk', 'Alpine'];
const keys = new Map(Object.entries({ArrowLeft:8,ArrowRight:10,ArrowUp:11,ArrowDown:12,Enter:13,Escape:27}));
const fail = error => {
  msg.hidden = false;
  msg.textContent = language('描画を開始できませんでした。保存したHTMLをWebAssembly対応ブラウザで開いてください。', 'Could not start Studio. Open the saved HTML file in a browser that supports WebAssembly.');
  console.error(error);
};
async function start() {
  const data = Uint8Array.from(atob('WASM_BYTES'), c => c.charCodeAt(0));
  const result = await loadWasm(() => WebAssembly.instantiate(data, {}));
  if (!result) return;
  const {instance:{exports:api}} = result;
  const ctx = canvas.getContext('2d', {alpha:false});
  if (!ctx) throw Error('Canvas 2D');
  let pixels, next = 0, last = -Infinity, resize = true, urgent = false;
  let pointerId = null, description = '', moving = false, stopped = false;
  const schedule = (force = true) => {
    if (stopped || document.hidden || help.open) return;
    urgent ||= force;
    if (!next) next = requestAnimationFrame(paint);
  };
  function announce(flag) {
    const name = titles[flag & 3];
    const status = reduced.matches ? language('コマ送り','Step mode') :
      flag & 4 ? language('一時停止','Paused') : language('再生中','Playing');
    const speed = language('速度 ', 'Speed ') + (flag >>> 8) / 100 + language('倍','×');
    const intensity = language('強さ ', 'Intensity ') + api.intensity() + '%';
    const brightness = language('明るさ ', 'Brightness ') + api.brightness() + '%';
    const play = reduced.matches ? language('次のコマ','Next frame') :
      flag & 4 ? language('再生','Play') : language('一時停止','Pause');
    const control = ['', ...titles, language('前のシーン','Previous scene'), play,
      language('次のシーン','Next scene'), speed, language('調整','Adjust'),
      language('操作を隠す','Hide controls'), intensity, brightness,
      language('設定をリセット','Reset settings')][api.focusedControl()];
    const text = [control && language('フォーカス ', 'Focus on ') + control,
      name, status, ...[speed, intensity, brightness].filter(value => value !== control),
      flag & 8 ? language('調整中','Adjusting') : '',
      flag & 16 ? language('作品のみ','Artwork only') : ''].filter(Boolean).join(language('、', ', '));
    if (text !== description) {
      description = text;
      state.textContent = text;
      document.title = 'Tidal Studio · ' + name;
    }
  }
  document.addEventListener('languagechange', () => announce(api.status()));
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
        save.disabled = false;
        msg.hidden = true;
        last = now;
        const flag = api.status();
        moving = Boolean(flag & 32);
        if (canvas.dataset.status !== String(flag)) {
          canvas.dataset.status = flag;
          guide.hidden = Boolean(flag & 16);
        }
        announce(flag);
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
  // Export only on an explicit gesture. The canvas is capped at 940k pixels.
  // Encode the visible frame during the gesture. An idle toBlob callback can
  // arrive seconds later, after the scene and user activation have changed.
  function saveFrame() {
    if (save.disabled) return;
    saveError.hidden = true;
    try {
      const link = document.createElement('a');
      link.download = 'Tidal-' + titles[Number(canvas.dataset.status) & 3] + '.png';
      const png = canvas.toDataURL('image/png');
      if (!png.startsWith('data:image/png;base64,')) throw Error('PNG encoding failed');
      link.href = png;
      link.click();
    } catch {
      saveError.hidden = false;
      if (!help.open) { cancel(); help.showModal(); }
    }
  }
  save.onclick = saveFrame;
  guide.onclick = () => { cancel(); help.showModal(); };
  help.querySelector('button').onclick = () => help.close();
  // The native dialog returns focus to its opener, including the Help
  // button. Keep the previously selected canvas control on a shortcut return.
  help.addEventListener('close', () => { api.sleep(); schedule(); });
  canvas.addEventListener('focus', event => {
    const from = event.relatedTarget;
    if (!from || help.contains(from) || api.focusedControl()) return;
    api.traverse(Number(from === guide));
    schedule();
  });
  window.addEventListener('keydown', event => {
    if (event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return;
    if (event.key === '?') {
      event.preventDefault();
      if (help.open) help.close();
      else { cancel(); help.showModal(); }
      return;
    }
    if (help.open || event.target === guide) return;
    if (event.key === 'Tab') {
      if (event.target !== canvas) return;
      if (api.traverse(Number(event.shiftKey))) event.preventDefault();
      schedule();
      return;
    }
    if (event.key.toLowerCase() === 's') {
      event.preventDefault();
      if (!event.repeat) saveFrame();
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
