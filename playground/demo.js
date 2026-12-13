// This host translates keys, touches and elapsed time. The Zig demo draws
// the grid, interprets terminal events and exports the currently visible frame.
(async () => {
  const $ = (id) => document.getElementById(id);
  const canvas = $('term');
  const g = canvas.getContext('2d', { alpha: false });
  const encoder = new TextEncoder();
  const data = Uint8Array.from(atob('WASM_BYTES'), (c) => c.charCodeAt(0));
  const result = await loadWasm(() => WebAssembly.instantiate(data, {}));
  if (!result) return;
  const w = result.instance.exports;
  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  const titles = ['Horizon', 'Orbit', 'Type'];
  const palettes = [
    ['#68e0df', '#b192ff', '#ff886f'],
    ['#94f8ce', '#4b98fd', '#a5eeff'],
    ['#ffb9cf', '#9776ff', '#ff569b'],
  ];
  const paletteNames = ['Sundown', 'Glacier', 'Orchid'];
  const colors = new Map();
  const dots = [1, 2, 4, 64, 8, 16, 32, 128];
  const textFont = '16px "SFMono-Regular",Consolas,"DejaVu Sans Mono",Menlo,monospace';
  let state = -1,
    cols = 0,
    rows = 0,
    scheduled = 0,
    last = 0,
    grabbed = null,
    live = true;
  const tr = language;
  const color = (n) => {
    if (colors.size > 16000) colors.clear();
    if (!colors.has(n)) colors.set(n, '#' + (n & 0xffffff).toString(16).padStart(6, '0'));
    return colors.get(n);
  };
  const paint = (ptr) => {
    const cells = new Uint32Array(w.memory.buffer, ptr, cols * rows * 7);
    // Each entry is a terminal cell. Draw backgrounds before two-column text.
    for (let y = 0; y < rows; y++) {
      let x = 0;
      while (x < cols) {
        const start = x,
          i = (y * cols + x) * 7,
          bg = cells[i + (cells[i + 6] & 16 ? 4 : 5)];
        x++;
        while (x < cols) {
          const j = (y * cols + x) * 7;
          if (cells[j + (cells[j + 6] & 16 ? 4 : 5)] !== bg) break;
          x++;
        }
        g.fillStyle = color(bg);
        g.fillRect(start * 10, 20 * y, 10 * (x - start), 20);
      }
    }
    for (let y = 0, i = 0; y < rows; y++)
      for (let x = 0; x < cols; x++, i += 7) {
        const cp = cells[i];
        if (cp === 0 || cp === 32) continue;
        const flags = cells[i + 6],
          u = x * 10,
          v = y * 20;
        g.fillStyle = color(cells[i + (flags & 16 ? 5 : 4)]);
        if (cp >= 0x2800 && cp <= 0x28ff && !cells[i + 1]) {
          for (let j = 0; j < 8; j++)
            if (cp & dots[j]) g.fillRect(u + 1.5 + (j >> 2) * 5, v + 1.5 + (j & 3) * 5, 2, 2);
        } else if (cp >= 0x2581 && cp <= 0x2588 && !cells[i + 1]) {
          const h = (cp - 0x2580) * 2.5;
          g.fillRect(u, v + 20 - h, 10, h);
        } else if (cp === 0x2580 && !cells[i + 1]) g.fillRect(u, v, 10, 10);
        else if (cp === 0x2502 && !cells[i + 1]) g.fillRect(u + 4.5, v, 1, 20);
        else if (cp === 0x2161 && !cells[i + 1]) {
          g.fillRect(u + 2, v + 4, 2, 12);
          g.fillRect(u + 6, v + 4, 2, 12);
        } else if (cp === 0x25cf && !cells[i + 1]) {
          g.beginPath();
          g.arc(u + 5, v + 10, 4, 0, Math.PI * 2);
          g.fill();
        } else {
          let glyph = String.fromCodePoint(cp);
          for (let j = 1; j < 4 && cells[i + j]; j++) glyph += String.fromCodePoint(cells[i + j]);
          g.font = (flags & 1 ? 'bold ' : '') + textFont;
          const width = flags & 256 ? 20 : 10;
          g.fillText(glyph, u + width / 2, v + 15, width);
          if (flags & 8) g.fillRect(u, v + 18, width, 1);
        }
      }
  };
  function label(id, value) {
    const el = $(id);
    el.title = value;
    el.setAttribute('aria-label', value);
  }
  function describe() {
    const page = state & 3,
      running = state & 4,
      closed = !!(state & 8),
      palette = state >> 4;
    const names = [
      tr('水面をドラッグして、波の高さを測る。', 'Drag across the water to measure a wave.'),
      tr('ドラッグで結び目を回転。R で向きを戻す。', 'Drag to rotate the knot. R resets its orientation.'),
      tr(
        '文字を選んで表示幅と UTF-8 のビットを確認。',
        'Select a character to see its width and UTF-8 bits.'
      ),
    ];
    const style = document.documentElement.style;
    ['--a', '--b', '--c'].forEach((name, i) => style.setProperty(name, palettes[palette][i]));
    label('copy', tr('起動コマンドをコピー', 'Copy launch command'));
    label('sizes', tr('端末の大きさ', 'Terminal size'));
    label('term', 'Tidal Kit · ' + titles[page] + ' · ' + cols + ' × ' + rows);
    label('colors', tr('配色を変更', 'Change palette') + ' · ' + paletteNames[palette]);
    label('save', tr('この画面をSVGで保存', 'Save this frame as SVG'));
    canvas.style.touchAction = page === 1 ? 'none' : 'pan-y';
    $('sizes').options[0].textContent =
      tr('自動', 'Auto') + ($('sizes').value === 'auto' ? ' ' + cols + '×' + rows : '');
    $('how').querySelector('b').textContent = titles[page];
    $('how').querySelector('span').textContent = closed
      ? tr('デモを終了しました。', 'The demo has ended.')
      : names[page];
    $('closed').hidden = !closed;
    $('scenes').hidden = closed;
    $('scenes').setAttribute('aria-label', tr('画面の切り替え', 'Scenes'));
    sceneTabs.forEach((tab, i) => tab.setAttribute('aria-pressed', String(i === page)));
    $('restart').textContent = tr('もう一度起動', 'Run again');
    $('play').hidden = page === 2 || closed;
    $('colors').hidden = closed;
    $('save').disabled = closed;
    $('sizes').disabled = closed;
    $('compose').hidden = page !== 2 || closed;
    $('play').querySelector('span').textContent = motion.matches
      ? tr('0.25秒進む', 'Step 0.25 s')
      : running
        ? tr('一時停止', 'Pause')
        : tr('再生', 'Play');
    $('play')
      .querySelector('path')
      .setAttribute(
        'd',
        running ? 'M8 5v14M16 5v14' : motion.matches ? 'M5 5l11 7L5 19ZM19 5v14' : 'M6 4l13 8-13 8Z'
      );
    $('typed').placeholder = tr('日本語や絵文字を入力', 'Try a character or an emoji');
    label('typed', tr('調べる文字列', 'Text to inspect'));
    $('erase').textContent = tr('行を消去', 'Clear line');
    $('add').textContent = tr('挿入', 'Insert');
    $('scalar').textContent = tr('次のコードポイント', 'Next code point');
    $('help').textContent = closed
      ? tr('このファイルはオフラインで動作します。', 'This file works offline.')
      : tr(
          'タブで画面を選択。Shift + Tab で端末の外へ。',
          'Select a tab to use the keyboard. Shift + Tab leaves the terminal.'
        );
  }
  function frame(now) {
    scheduled = 0;
    if (!live || document.hidden) return;
    const ms = last ? Math.min(100, Math.max(0, Math.round(now - last))) : 0;
    last = now;
    const ptr = w.tick(ms);
    if (ptr) paint(ptr);
    const next = w.state();
    if (next !== state) {
      state = next;
      describe();
      if (state & 8) $('restart').focus({ preventScroll: true });
    }
    if (state & 4 && !(state & 8)) schedule();
    else last = 0;
  }
  function schedule() {
    if (!scheduled && live && !document.hidden) scheduled = requestAnimationFrame(frame);
  }
  function queue(text, paste = false) {
    if (!text || (state !== -1 && state & 8)) return;
    const data = encoder.encode(text);
    if (data.length > 4096) {
      notify(tr('入力が長すぎます。', 'Input is too long.'));
      return;
    }
    new Uint8Array(w.memory.buffer, w.input(), data.length).set(data);
    const accepted = w.send(data.length, +paste);
    schedule();
    return accepted;
  }
  // Use a denser grid only when each cell can occupy about nine CSS pixels.
  const layouts = [
    [860, 100, 30],
    [692, 80, 24],
    [510, 60, 24],
    [407, 48, 20],
    [0, 36, 18],
  ];
  function resize(reset = false) {
    if (state & 8 && !reset) return;
    const width = $('view').clientWidth;
    const fit = layouts.find(([min]) => width >= min).slice(1);
    const [x, y] = $('sizes').value === 'auto' ? fit : $('sizes').value.split(' × ').map(Number);
    if (!reset && cols === x && rows === y) {
      describe();
      return;
    }
    cols = x;
    rows = y;
    canvas.width = cols * 20;
    canvas.height = rows * 40;
    // The three real tabs occupy a centered strip of 12 columns each.
    // Expand the touch targets into the blank margins where space permits.
    const sceneStyle = $('scenes').style;
    sceneStyle.top = (rows > 12 ? 50 / rows : 0) + '%';
    sceneStyle.height = (rows > 12 ? 200 / rows : 100 / rows) + '%';
    sceneStyle.width = 3600 / cols + '%';
    g.scale(2, 2);
    g.textAlign = 'center';
    if (reset) {
      w.start(cols, rows, +motion.matches);
      $('typed').value = '';
      grabbed = null;
      last = 0;
    } else w.size(cols, rows);
    state = w.state();
    describe();
    if (scheduled) cancelAnimationFrame(scheduled);
    if (!live || document.hidden) {
      schedule();
      return;
    }
    frame(performance.now());
  }
  let msg;
  function notify(text) {
    $('notice').textContent = text;
    clearTimeout(msg);
    msg = setTimeout(() => ($('notice').textContent = ''), 2400);
  }
  $('copy').onclick = async () => {
    try {
      await navigator.clipboard.writeText('zig build demo');
      notify(tr('起動コマンドをコピーしました。', 'Launch command copied.'));
    } catch {
      const range = document.createRange();
      range.selectNodeContents($('copy').querySelector('span'));
      const s = getSelection();
      s.removeAllRanges();
      s.addRange(range);
      notify(tr('選択したコマンドをコピーしてください。', 'Copy the selected command.'));
    }
  };
  $('sizes').onchange = () => resize();
  document.addEventListener('languagechange', describe);
  $('restart').onclick = () => {
    resize(true);
    canvas.focus({ preventScroll: true });
  };
  // After a drag, some touch browsers suppress the next synthetic click.
  // Handle stationary taps at touchend, keeping the native click for mouse,
  // keyboard and assistive activation. A swipe must never trigger a download.
  function tool(id, action) {
    const button = $(id);
    let tap = false;
    button.onclick = action;
    button.addEventListener(
      'touchstart',
      (e) => {
        tap = e.touches.length === 1;
      },
      { passive: true }
    );
    for (const name of ['touchmove', 'touchcancel']) {
      button.addEventListener(
        name,
        () => {
          tap = false;
        },
        { passive: true }
      );
    }
    button.addEventListener(
      'touchend',
      (e) => {
        if (tap && e.cancelable && e.touches.length === 0 && !button.disabled) {
          e.preventDefault();
          action();
        }
        tap = false;
      },
      { passive: false }
    );
  }
  tool('colors', () => queue('\x14'));
  tool('play', () => queue(' '));
  tool('save', () => {
    const n = w.svg();
    if (!n) {
      notify(tr('保存できませんでした。', 'Could not export frame.'));
      return;
    }
    const picture = new Blob([new Uint8Array(w.memory.buffer, w.svgptr(), n)], {
      type: 'image/svg+xml;charset=utf-8',
    });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(picture);
    a.download = 'Tidal-' + titles[state & 3] + '-' + cols + 'x' + rows + '.svg';
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 30000);
  });
  $('add').onclick = () => {
    const t = $('typed');
    if (!t.value) {
      t.focus();
      return;
    }
    if (encoder.encode(t.value).length > 512) {
      notify(tr('入力は512バイト以内です。', 'Use at most 512 bytes.'));
      return;
    }
    if (queue(t.value, true)) t.value = '';
    else
      notify(
        tr(
          '入力できません。文字列全体を512バイト以内にしてください。',
          'Could not insert. Keep the whole line within 512 bytes.'
        )
      );
  };
  $('typed').onkeydown = (e) => {
    if (e.key === 'Enter' && !e.isComposing) {
      e.preventDefault();
      $('add').click();
    }
  };
  $('erase').onclick = () => queue('\x15');
  $('scalar').onclick = () => queue('\x0e');
  const sceneTabs = Array.from($('scenes').children);
  sceneTabs.forEach((tab, index) => {
    tab.onclick = () => {
      canvas.focus({ preventScroll: true });
      const xy = ';' + ((cols - 36) / 2 + index * 12 + 7) + ';' + (rows > 12 ? 2 : 1);
      queue('\x1b[<0' + xy + 'M\x1b[<0' + xy + 'm');
    };
  });
  function mouse(e, button, release = false) {
    const r = canvas.getBoundingClientRect();
    const x = Math.min(cols, Math.max(1, Math.floor(((e.clientX - r.left) / r.width) * cols) + 1));
    const y = Math.min(rows, Math.max(1, Math.floor(((e.clientY - r.top) / r.height) * rows) + 1));
    queue('\x1b[<' + button + ';' + x + ';' + y + (release ? 'm' : 'M'));
  }
  canvas.onpointerdown = (e) => {
    if (e.button !== 0 || grabbed !== null) return;
    e.preventDefault();
    canvas.focus({ preventScroll: true });
    grabbed = e.pointerId;
    canvas.setPointerCapture(grabbed);
    mouse(e, 0);
  };
  canvas.onpointermove = (e) => {
    if (grabbed === e.pointerId) mouse(e, 32);
  };
  function release(e) {
    if (grabbed === e.pointerId) {
      grabbed = null;
      mouse(e, 0, true);
    }
  }
  canvas.onpointercancel = canvas.onpointerup = canvas.onlostpointercapture = release;
  const keys = {
    ArrowLeft: '\x1b[D',
    ArrowUp: '\x1b[A',
    ArrowRight: '\x1b[C',
    ArrowDown: '\x1b[B',
    Backspace: '\x7f',
    Delete: '\x1b[3~',
    Escape: '\x1b',
    Home: '\x1b[H',
    End: '\x1b[F',
    Enter: '\r',
    Tab: '\t',
  };
  canvas.onkeydown = (e) => {
    if (e.isComposing || e.metaKey || e.altKey || (e.key === 'Tab' && e.shiftKey)) return;
    let key = keys[e.key] || (Array.from(e.key).length === 1 ? e.key : '');
    if (e.ctrlKey)
      key = /^[cutn]$/i.test(e.key) ? String.fromCharCode(e.key.toUpperCase().charCodeAt(0) - 64) : '';
    if (key) {
      e.preventDefault();
      queue(key);
    }
  };
  canvas.onpaste = (e) => {
    if ((state & 3) === 2) {
      e.preventDefault();
      queue(e.clipboardData.getData('text/plain'), true);
    }
  };
  motion.addEventListener('change', () => {
    w.motion(+motion.matches);
    describe();
    schedule();
  });
  const focus = (active) => {
    if (live === active) return;
    live = active;
    if (scheduled) cancelAnimationFrame(scheduled);
    last = scheduled = 0;
    queue(active ? '\x1b[I' : '\x1b[O');
    if (!active) {
      const p = w.tick(0);
      if (p) paint(p);
    } else schedule();
  };
  document.addEventListener('visibilitychange', () => focus(!document.hidden));
  window.addEventListener('blur', () => focus(false));
  window.addEventListener('focus', () => focus(true));
  resize(true);
  new ResizeObserver(() => resize()).observe($('view'));
})().catch((err) => {
  document.querySelector('output').textContent = language(
    'WebAssembly 対応のブラウザで開いてください。',
    'Open this file in a browser with WebAssembly.'
  );
  console.error(err);
});
