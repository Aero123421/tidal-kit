// Each demo owns its state. The browser supplies input and presents frames.
// Tidal draws the terrain, the fallback cells, the patch and the wave field.
const $ = (id) => document.getElementById(id);
const modes = ["map", "diff", "wasm"];
import { inspect } from "./inspect.js";
import { review } from "./review.js";
import { signal } from "./signal.js";

export function workbench(open, t, file) {
  const loaders = { map: inspect, diff: review, wasm: signal };
  const sources = { map: "examples/inspect_web.zig", diff: "site/review.js", wasm: "site/signal.js" };
  const demos = new Map();
  let active;
  const buttons = [...document.querySelectorAll("[data-demo]")];
  const source = document.createElement("a");
  source.className = "implementation";
  function refresh() {
    if (!active) return;
    source.textContent = t("Source", "実装");
    source.href = file(sources[active]);
    $(active).querySelector(".console")?.append(source);
    const entry = demos.get(active);
    if (entry?.describe) $("demoStatus").textContent = entry.describe();
  }
  async function select(key) {
    active = key;
    for (const option of modes) $(option).hidden = key !== option;
    for (const button of buttons)
      button.setAttribute("aria-pressed", String(button.dataset.demo === key));
    demos.get("wasm")?.sync?.();
    $("demoStatus").textContent = "";
    try {
      if (!demos.has(key)) demos.set(key, loaders[key](open, t));
      const entry = await demos.get(key);
      demos.set(key, entry);
      if (active !== key) return;
      entry.resize?.();
      refresh();
    } catch (error) {
      console.error(error);
      $(key).textContent = t("Unable to open this demo.", "この作例を開けません。");
    }
  }
  for (const button of buttons)
    button.onclick = () => {
      const key = button.dataset.demo;
      if (/^https?:$/.test(location.protocol)) {
        history.replaceState(
          null,
          "",
          key === "map" ? "#inspect" : key === "wasm" ? "#signal" : "#diff",
        );
      }
      select(key);
    };
  const links = { "#inspect": "map", "#diff": "diff", "#signal": "wasm" };
  function fromLink() {
    const target = links[location.hash];
    if (target) {
      select(target);
      $("workbench").scrollIntoView({ block: "start" });
    }
  }
  window.addEventListener("hashchange", fromLink);
  if (links[location.hash]) fromLink();
  else select("wasm");
  return refresh;
}
