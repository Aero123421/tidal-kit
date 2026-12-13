// Shared by the three offline pages. Keep the choice local to this document.
const language = (() => {
  const button = document.querySelector("#language");
  const translations = [];
  for (const attr of ["textContent", "aria-label", "title", "alt", "placeholder"]) {
    const data = attr === "textContent" ? "data-en" : "data-en-" + attr;
    for (const node of document.querySelectorAll("[" + data + "]")) {
      const ja = attr === "textContent" ? node.textContent : node.getAttribute(attr);
      const en = node.getAttribute(data);
      translations.push(() => {
        const value = pick(ja, en);
        if (attr === "textContent") node.textContent = value;
        else node.setAttribute(attr, value);
      });
    }
  }
  let japanese = /^ja(?:-|$)/i.test(navigator.language);
  function pick(ja, en) { return japanese ? ja : en; }
  function apply() {
    document.documentElement.lang = pick("ja", "en");
    button.lang = pick("en", "ja");
    button.textContent = pick("English", "日本語");
    button.title = pick("Switch to English", "日本語に切り替える");
    for (const translate of translations) translate();
  }
  apply();
  button.onclick = () => {
    japanese = !japanese;
    apply();
    document.dispatchEvent(new Event("languagechange"));
  };
  return pick;
})();

// Some managed browsers expose WebAssembly but reject compilation. Only
// handle startup failures here. Let unrelated rendering errors surface.
async function loadWasm(load) {
  const wasm = globalThis.WebAssembly;
  if (wasm?.Module && wasm.compile && wasm.instantiate) {
    try {
      return await load();
    } catch (error) {
      if (error.name !== "CompileError" && error.name !== "SecurityError") throw error;
    }
  }

  // Replace inactive controls, retaining the language switch and credits.
  const panel = document.createElement("div");
  panel.style.cssText = "max-width:38rem;margin:6vh auto;padding:1.5rem";
  const heading = document.createElement("h1");
  heading.style.cssText = "font-size:1.5rem;margin:1rem 0";
  const message = document.createElement("p");
  message.setAttribute("role", "alert");
  const credits = document.createElement("details");
  const summary = document.createElement("summary");
  credits.append(summary, ...document.querySelectorAll("details pre, dialog pre"));
  panel.append(document.querySelector("#language"), heading, message, credits);
  document.body.style.overflow = "auto";
  document.body.replaceChildren(panel);
  function explain() {
    heading.textContent = document.title;
    message.textContent = language(
      "このデモには WebAssembly が必要です。WebAssembly が使えるブラウザで、保存した HTML ファイルを開き直してください。",
      "This demo needs WebAssembly. Reopen the saved HTML file in a browser with WebAssembly enabled."
    );
    summary.textContent = language("ライセンスと帰属表示", "Licenses and credits");
  }
  document.addEventListener("languagechange", explain);
  explain();
  return null;
}
