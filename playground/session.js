const ui = await loadWasm(() => Tidal.create(72, 32, Uint8Array.from(atob("WASM_BYTES"), c=>c.charCodeAt(0))));
if (ui) {
const $ = s => document.querySelector(s);
const canvas=$("canvas"), ctx=canvas.getContext("2d"), labels=$("input");
// Keep the sample's original PNGs, code diff and entry identities across
// language changes so selection, folds and replay stay in place.
const log = new Transcript();
const sample = sampleEntries(2).map((entry, i) => ({...entry, id: String(i)}));
const english = [
  {title:"Two-color print", text:"Can I pick inks and see the print on my phone?"},
  {text:"The panel on the right lists artwork, inks and plate settings, in that order."},
  {text:"On phones, I’ll put the tools below the print.\nThe thumbnails will stay in one row."},
  // Translate the heading too. An identical push would leave log.latest on
  // the preceding entry if the language changes during this replay step.
  {title:"src/Gallery.css · Layout"},
  {text:"The print and ink buttons now fit on one screen. The settings continue below the thumbnails."},
  {text:"✓ Switch artwork\n✓ Choose ink\n✓ Compare with the original\n✓ Save PNG"},
  {title:"Twin Koi", text:"Indigo and vermilion ink buttons\nDesktop: on the right\nPhone: below the print"},
];
function record(i) {
  return language(sample[i], {...sample[i], ...english[i]});
}
const newView=()=>new SessionView(log,{title:"Gallery.css",theme:document.body.classList.contains("dark")?"dark":"light"});
let view=newView(), running=false, timer, index=0, photo=1;
const images=[...document.querySelectorAll("#stage img")];
const screenView = new CanvasRenderer(ctx, {
  fontFamily: '"SFMono-Regular", Consolas, "Liberation Mono", "Noto Sans CJK JP", monospace',
  fontScale: .65,
});
let cw=8, ch=20, cols, rows;
const keyEvent=key=>({type:"key",code:key.length===1?"char":key,text:key,ctrl:false,alt:false,shift:false});

function show(slot) {
  photo=slot;
  const image=images[slot-1];
  images.forEach(img=>img.hidden=img!==image);
  $("#desktop").setAttribute("aria-pressed",String(slot===1));
  $("#mobile").setAttribute("aria-pressed",String(slot===2));
  $("#file").textContent=slot===1?"desktop.png":"mobile.png";
  $("#size").textContent=image.naturalWidth+" × "+image.naturalHeight+" px";
  $("#stage").scrollTo(0,0);
}
function draw(changeImage=true) {
  if (!rows) return;
  view.draw(ui,{subtitle:cols>=60?"Sample replay":""});
  // Browser controls replace the last three shortcut rows.
  screenView.present(ui, { rows });
  const entry=view.selected;
  if (changeImage && entry?.image) show(entry.image);
  $("#position").textContent=cols+" × "+(rows+3)+"   /   Zig + Wasm";
  const valid=LineEditor.isValid(labels.value,1024);
  labels.setAttribute("aria-invalid",String(!valid));
  const failure=!valid ? language("検索できない文字があります","Invalid search text") :
    labels.value && log.find(labels.value)<0 ? language("該当なし","No matches") : "";
  $("#readerStatus").textContent=failure ||
    (view.following?language("末尾を追従中","Following"):language("選択中","Selected"))+"   "+(view.index+1)+" / "+log.length;
  $("#fold").textContent=entry && view.collapsed(entry)?language("開く","Expand"):language("折りたたむ","Collapse");
  // Failed searches keep the previous selection. While typing, announce
  // the outcome once instead of reading that selection for every character.
  const live=$("#accessible");
  const message=failure && document.activeElement===labels ? failure :
    entry?[entry.agent,entry.title,entry.text].join(" "):"";
  if(live.textContent!==message)live.textContent=message;
}
function size() {
  const box=$("#session").getBoundingClientRect();
  if(!box.width || !box.height)return;
  cw=box.width<480?7:8;
  ch=box.width<480?18:20;
  const d=Math.max(1,Math.min(3,devicePixelRatio || 1));
  cols=Math.max(34,Math.min(220,Math.floor(box.width/cw)));
  rows=Math.max(9,Math.min(100,Math.floor(box.height/ch)));
  canvas.width=Math.round(cols*cw*d);
  canvas.height=Math.round(rows*ch*d);
  canvas.style.width=cols*cw+"px";
  screenView.invalidate();
  ui.resize(cols,rows+3);
  ui.invalidate();
  draw(false);
}
function dispatch(key) {
  view.handle(keyEvent(key));
  if(key==="t"){
    document.body.classList.toggle("dark",view.theme==="dark");
    controls();
  }
  draw(key!=="t");
}
function controls() {
  $("#theme").textContent=view.theme==="dark"?language("ライト","Light"):language("ダーク","Dark");
  $("#zoom").textContent=document.body.classList.contains("zoom")?
    language("全体に戻る","Fit to window"):language("原寸で見る","Actual size");
  $("#play").textContent=running?language("停止","Pause"):
    index<sample.length?language("続き","Resume"):language("再生","Replay");
}
document.addEventListener("languagechange", () => {
  for(let i=0;i<index;i++) log.push(record(i));
  controls();
  draw(false);
});
function stop() {
  clearTimeout(timer);
  running=false;
  controls();
}
function reset(full) {
  if (document.body.classList.contains("zoom")) zoom();
  log.clear();view=newView();labels.value="";
  index=full?sample.length:1;
  for(let i=0;i<index;i++) log.push(record(i));
  show(1);draw();stop();
}
function advance() {
  if (!running) return;
  const item=record(index++);
  log.push(item);
  draw(view.following);
  if (index===sample.length) stop();
  else timer=setTimeout(advance,item.kind==="diff"?2350:1400);
}
let zoomSource;
function zoom(){
  const stage=$("#stage"), source=document.activeElement;
  const on=document.body.classList.toggle("zoom");
  controls();
  stage.scrollTo(0,0);
  if(on){
    // The log is hidden in this view. Keep native arrow-key panning available.
    zoomSource=source;
    stage.focus();
  }else{
    size();
    if(source===stage)zoomSource.focus();
  }
}
$("#stage").onclick=$("#zoom").onclick=zoom;
$("#desktop").onclick=()=>show(1); $("#mobile").onclick=()=>show(2);
$("#reset").onclick=()=>reset(true);
$("#theme").onclick=()=>dispatch("t");
$("#play").onclick=()=>{
  if (running) return stop();
  if (index===sample.length) reset(false);
  running=true; controls();timer=setTimeout(advance,1000);
};
for(const [id,key] of Object.entries({prev:"up",next:"down",fold:"enter",end:"end"})) {
  $("#"+id).onclick=()=>dispatch(key);
}
function search(repeat=false) {
  const safe=labels.value.toWellFormed().replace(/[\x00-\x1f\x7f-\x9f\u2028\u2029]/g," ");
  if (safe!==labels.value) labels.value=safe;
  if (!LineEditor.isValid(safe,1024)) { draw(false); return; }
  if (safe) view.find(safe,1,repeat);
  else {view.find("");view.follow();}
  draw();
}
labels.oninput=e=>{if(!e.isComposing)search();};
labels.oncompositionend=()=>search();
let searchSource;
labels.onblur=()=>{searchSource=null;};
labels.onkeydown=e=>{
  // The first or last IME key can carry 229 outside isComposing.
  if(e.isComposing||e.keyCode===229)return;
  if(e.key==="Enter"){e.preventDefault();search(true);}
  if(e.key==="Escape"){
    e.preventDefault();
    labels.value="";search();
    (searchSource||canvas).focus();
  }
};
$("#license").onclick=()=>$("dialog").showModal();
$("#close").onclick=()=>$("dialog").close();
document.addEventListener("keydown",e=>{
  if(e.ctrlKey||e.altKey||e.metaKey||e.target===labels||e.isComposing||$("dialog").open)return;
  if(e.key==="z" || (e.key==="Escape" && document.body.classList.contains("zoom"))){zoom();return;}
  if(document.body.classList.contains("zoom"))return;
  if(e.key==="/"){
    e.preventDefault();
    searchSource=document.activeElement===document.body?canvas:document.activeElement;
    labels.focus();labels.select();return;
  }
  if(e.key==="1"||e.key==="2"){show(+e.key);return;}
  if(e.target.closest("button") && ["Enter"," "].includes(e.key))return;
  const key=({ArrowDown:"down",ArrowUp:"up",Home:"home",End:"end",Enter:"enter",PageDown:"page_down",
    PageUp:"page_up",j:"j",k:"k",t:"t",n:"n",p:"p"})[e.key];
  if(key){e.preventDefault();dispatch(key);}
});
canvas.onclick=e=>{
  const b=canvas.getBoundingClientRect();
  const point=screenView.point((e.clientX-b.left)*canvas.width/b.width, (e.clientY-b.top)*canvas.height/b.height);
  if (!point) return;
  const pos={type:"mouse",...point,
    kind:"press",button:"left",shift:e.shiftKey,alt:false,ctrl:false};
  view.handle(pos);view.handle({...pos,kind:"release"});draw();
};
await Promise.all(images.map(img=>img.decode()));
new ResizeObserver(size).observe($("#session"));
window.addEventListener("resize",size);
reset(true);size();
document.body.dataset.ready="true";
}
