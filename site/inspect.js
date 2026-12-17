const $ = (id) => document.getElementById(id);

const pixel = (context, width, height, rgb) => {
  const image = context.createImageData(width, height);
  for (let i = 0, j = 0; i < rgb.length; i += 3, j += 4) {
    image.data[j] = rgb[i];
    image.data[j + 1] = rgb[i + 1];
    image.data[j + 2] = rgb[i + 2];
    image.data[j + 3] = 255;
  }
  return image;
};

// Serialize only this closed function so a downloaded playground works offline.
// Never evaluate source, markup or filenames from demo inputs.
async function terrainWorker(event) {
  try {
    const { instance } = await WebAssembly.instantiate(event.data);
    const w = instance.exports;
    const changed = w.render();
    const width = w.width(),
      height = w.height();
    const frames = [0, 1, 2].map((i) => {
      const start = w.frame(i);
      return w.memory.buffer.slice(start, start + width * height * 3);
    });
    self.postMessage({ width, height, changed, frames }, frames);
  } catch (error) {
    self.postMessage({ error: String(error) });
  }
}

async function terrain() {
  const embedded = $("inspectCore");
  const bytes = embedded
    ? Uint8Array.from(atob(embedded.textContent), (c) => c.charCodeAt(0)).buffer
    : await (await fetch("./inspect.wasm")).arrayBuffer();
  const script = new Blob(["onmessage = ", terrainWorker.toString()], { type: "text/javascript" });
  const url = URL.createObjectURL(script);
  let worker;
  try {
    worker = new Worker(url);
    return await new Promise((resolve, reject) => {
      worker.onmessage = ({ data }) => (data.error ? reject(new Error(data.error)) : resolve(data));
      worker.onerror = reject;
      worker.postMessage(bytes, [bytes]);
    });
  } finally {
    worker?.terminate();
    URL.revokeObjectURL(url);
  }
}

export function inspect(open, t) {
  $("map").innerHTML = `
    <div class="viewport" id="terrain" aria-busy="true">
      <canvas id="newRoute"></canvas><canvas id="oldRoute"></canvas>
      <div id="divider" aria-hidden="true"><svg viewBox="0 0 32 32">
        <circle cx="16" cy="16" r="15"/><path d="M13 11l-5 5 5 5m6-10 5 5-5 5"/>
      </svg></div>
      <input id="wipe" type="range" min="0" max="100" value="50">
      <span class="loading"></span>
    </div>
    <div class="console">
      <button id="compare" aria-pressed="true"></button>
      <button id="mask" aria-pressed="false"></button>
      <button id="cells" aria-pressed="false"></button>
      <span class="hint"></span>
    </div>`;
  const box = $("terrain");
  const range = $("wipe");
  const buttons = ["compare", "mask", "cells"];
  let selected = "compare",
    data,
    fallback,
    failed = false;
  const layers = [$("oldRoute"), $("newRoute")];
  const split = () => {
    box.style.setProperty("--wipe", range.value + "%");
    range.setAttribute("aria-valuetext", "A " + range.value + "% · B " + (100 - range.value) + "%");
  };
  split();
  range.oninput = split;
  range.ondblclick = () => {
    range.value = 50;
    split();
  };
  function describe() {
    range.setAttribute(
      "aria-label",
      t("Drag to compare trail revisions", "スライダーで新旧の道を比較"),
    );
    box.querySelector(".loading").textContent = failed
      ? t(
          "Map unavailable. Try Diff or Signal.",
          "地図を読み込めません。ほかの作例をお試しください。",
        )
      : t("Drawing the terrain…", "地形を描画中…");
    $("compare").textContent = t("Wipe", "比較");
    $("mask").textContent = t("Changes", "変更箇所");
    $("cells").textContent = t("Text cells", "文字セル");
    $("map").querySelector(".hint").textContent =
      selected === "mask"
        ? t("Changed pixels in yellow", "変更されたピクセルを黄色で表示")
        : t("Drag the divider to compare routes", "境界線を動かしてルートを比較");
    if (!data) return "";
    return selected === "cells"
      ? "160 × 34  /  ▀"
      : t(
          data.changed.toLocaleString("en-US") + " pixels changed",
          data.changed.toLocaleString("ja-JP") + " ピクセルの変更",
        );
  }
  function paint() {
    for (const key of buttons) $(key).setAttribute("aria-pressed", String(selected === key));
    const changes = selected === "mask";
    $("divider").hidden = range.hidden = layers[0].hidden = changes;
    for (const [i, canvas] of layers.entries()) {
      if (canvas.hidden) continue;
      const image = selected === "cells" ? fallback[i] : data.images[changes ? 2 : i];
      canvas.width = image.width;
      canvas.height = image.height;
      canvas.getContext("2d").putImageData(image, 0, 0);
    }
    box.classList.toggle("cellMode", selected === "cells");
    if (!$("map").hidden) $("demoStatus").textContent = describe();
  }
  async function textCells() {
    const ui = await open(160, 34);
    try {
      return data.frames.slice(0, 2).map((frame) => {
        ui.clear(0);
        ui.drawRGB(data.width, data.height, new Uint8Array(frame), { fit: "stretch", mode: "half" });
        const pixels = new ImageData(ui.width, ui.height * 2);

        for (let y = 0; y < ui.height; y++) {
          for (let x = 0; x < ui.width; x++) {
            const cell = ui.cellAt(x, y);
            const top = 2 * y * ui.width + x;
            for (const [pos, rgb] of [
              [top, cell.fg],
              [top + ui.width, cell.bg],
            ]) {
              pixels.data.set([rgb >> 16, (rgb >> 8) & 255, rgb & 255, 255], 4 * pos);
            }
          }
        }
        return pixels;
      });
    } finally {
      ui.destroy();
    }
  }
  for (const key of buttons) {
    $(key).disabled = true;
    $(key).onclick = async () => {
      selected = key;
      if (selected === "cells" && !fallback) fallback = await textCells();
      paint();
    };
  }
  describe();
  terrain()
    .then((result) => {
      data = result;
      const context = layers[0].getContext("2d");
      data.images = data.frames.map((frame) =>
        pixel(context, data.width, data.height, new Uint8Array(frame)),
      );
      paint();
      box.setAttribute("aria-busy", "false");
      for (const key of buttons) $(key).disabled = false;
      box.querySelector(".loading").hidden = true;
    })
    .catch((error) => {
      console.error(error);
      box.setAttribute("aria-busy", "false");
      range.hidden = $("divider").hidden = true;
      failed = true;
      describe();
    });
  return { describe };
}
