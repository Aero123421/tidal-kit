"use strict";
const $=id=>document.getElementById(id);
const book=JSON.parse($('book').textContent);
$('book').remove();
const article=$('article'), main=$('main'), sidebar=$('sidebar'), outline=$('outline');
const en="en",ja="ja";
const preferred=new URLSearchParams(location.search).get("lang");
let language=[en,ja].includes(preferred)?preferred:(navigator.language.startsWith("ja")?ja:en);
let current="", anchors=[], visible="", pageVersion=0, mode="", active=-1;
const t=(english,japanese)=>language===ja?japanese:english;
const edition=()=>book.checkout?t("Source ","開発版 ")+book.revision.slice(0,7):book.version;
const nf=s=>String(s).normalize("NFKC").toLowerCase();
const own=(obj,key)=>Object.prototype.hasOwnProperty.call(obj,key);
const known=p=>p==="gallery"||p==="index"||[book.docs,book.files,book.media,book.dirs].some(obj=>own(obj,p));
const fileName=p=>p.split('/').pop();
const url=(path,id="")=>"#/"+path.split('/').map(encodeURIComponent).join('/')+(id?'@'+encodeURIComponent(id):'');
const docFor=(path)=>{
  const doc=book.docs[path];
  return doc && doc.other && doc.lang!==language?doc.other:path;
};
const node=(tag,text,cls="")=>{
  const e=document.createElement(tag);
  if(text!=null)e.textContent=text;
  if(cls)e.className=cls;
  return e;
};
const link=(label,p,id="")=>{
  const a=node('a',label);
  a.href=url(p,id);
  return a;
};
function nameControl(el,label){
  el.setAttribute("aria-label",label);
  el.title=label;
}
function languages(){
  return [
    [t("Start here","はじめに"),[
      [t("Overview","概要"),"README.md"],
      [t("Terminal gallery","端末の表示を比較"),"gallery"],
      [t("Your first app","最初のアプリ"),"docs/STARTERS.md"],
      [t("Check your setup","環境を確認"),"docs/DOCTOR.md"],
      [t("API by language","言語別の API"),"docs/API.en.md"],
      [t("Add to an existing app","既存のアプリに組み込む"),t("docs/ARCHITECTURE.en.md","docs/ADOPTION.md")],
      [t("Find a recipe","用途別ガイド"),"docs/README.md"]]],
    [t("Languages","開発言語"),[
      ["Zig",t("docs/EMBED.md","docs/ZIG.md")],["Rust",t("bindings/rust/README.md","docs/RUST.md")],
      ["Go",t("bindings/go/README.md","docs/GO.md")],["C","docs/C.md"],
      ["Python",t("bindings/python/README.md","docs/PYTHON.md")],["JavaScript · TypeScript","bindings/js/README.md"],
      ["React","bindings/react/README.md"],["Solid","bindings/solid/README.md"]]],
    [t("Build an interface","画面を組み立てる"),[
      [t("Design system","デザインシステム"),"docs/DESIGN.md"],
      [t("File browser","ファイルブラウザー"),"docs/FILES.md"],
      [t("Responsive layout","幅に合わせた配置"),"docs/ARRANGE.md"],
      [t("Shortcut bars","キーガイド"),"docs/HINT_BARS.md"],
      [t("Forms","フォーム"),"docs/FORM-ROWS.md"],
      [t("Text editing","テキスト編集"),"docs/TEXTAREA.md"],
      [t("Data grids","表とセル選択"),"docs/DATA-GRID.md"],
      [t("Dragging and scrolling","ドラッグとスクロール"),"docs/GESTURES.md"],
      [t("Moving focus","フォーカスの移動"),"docs/NAVIGATION.md"],
      [t("Transitions","動きの調整"),"docs/MOTION.md"],
      [t("Vector paths","ベクター図形"),"docs/VECTOR.md"],
      [t("Lines and gradients","曲線とグラデーション"),"docs/PAINTS.md"],
      [t("Image panes","画像ペイン"),"docs/PANES.md"],
      [t("Data plots","グラフの操作"),"docs/PLOT.md"],
      [t("Progress and logs","進捗とログ"),"docs/LIVE.md"],
      [t("Pipes and terminal I/O","パイプと端末入出力"),"docs/TERMINAL.md"],
      [t("Session UI","セッション表示"),t("docs/AGENT-UI.md","docs/SESSION.md")]]],
    [t("Test and ship","検証と配布"),[
      [t("Screen tests","画面テスト"),"docs/TEST-SCREEN.md"],
      [t("Accessibility","アクセシビリティ"),"docs/ACCESSIBILITY.md"],
      [t("Terminal support","端末の対応範囲"),t("docs/GRAPHICS.md","docs/PLATFORMS.md")],
      [t("Validation","検証記録"),"docs/VALIDATION.md"],
      [t("Migrate from 1.x","1.x からの移行"),"docs/PORTING.md"],
      [t("Build with an agent","AI 実装ガイド"),"docs/AI.md"],
      [t("Contributing","開発に参加"),"CONTRIBUTING.md"],
      [t("All documents","全文書の一覧"),"index"]]]
  ];
}
function nav(){
  document.documentElement.lang=language;
  document.querySelector('.version').textContent=edition();
  $('brand').href=book.web?"../?lang="+language:url(docFor("README.md"));
  nameControl($("browse"),t("Menu","メニュー"));
  nameControl($("shade"),t("Close menu","メニューを閉じる"));
  nameControl($("theme"),t("Switch theme","配色の切り替え"));
  $('open').querySelector('span').textContent=t("Search the manual","マニュアルを検索");
  nameControl($("open"),t("Search (/)","検索 (/)"));
  $("language").textContent=t("日本語","English");
  $("language").lang=t("ja","en");
  nameControl($('language'),t("Switch to Japanese","英語に切り替え"));
  $('jump').textContent=t("Skip to article","本文へ移動");
  const download=t("Download","保存");
  $('save').querySelector('span').textContent=download;
  nameControl($('save'),download+' '+fileName(current));
  $('sections').textContent=t("Contents","目次");
  $('close').textContent=t("Close","閉じる");
  sidebar.replaceChildren();
  sidebar.setAttribute('aria-label',t("Manual","マニュアル"));
  for(const [group,items] of languages()){
    sidebar.append(node('div',group,'group'));
    for(const [label,src] of items){
      const file=docFor(src), a=link(label,file);
      if(book.docs[file]&&book.docs[file].lang!==language)a.append(node('span',book.docs[file].lang.toUpperCase(),"lang"));
      if(file===current)a.setAttribute('aria-current','page');
      sidebar.append(a);
    }
  }
  $('toIndex').textContent=t("All documents","全文書の一覧")+' · '+Object.keys(book.docs).length;
  $('revision').textContent='Tidal Kit '+edition()+(!book.checkout&&book.revision?' / '+book.revision.slice(0,7):'');
}
function toggleMenu(on){
  sidebar.classList.toggle('on',on);
  $("browse").setAttribute("aria-expanded",String(on));
  const drawer=on&&matchMedia("(max-width:920px)").matches;
  main.inert=drawer;
  document.body.style.overflow=drawer?"hidden":"";
  if(drawer)(sidebar.querySelector("[aria-current]")||sidebar.querySelector("a")).focus();
}
$("browse").onclick=()=>toggleMenu(!sidebar.classList.contains('on'));
$("shade").onclick=()=>toggleMenu(false);
$("jump").onclick=e=>{e.preventDefault();toggleMenu(false);main.focus();window.scrollTo(0,0)};
matchMedia("(max-width:920px)").addEventListener("change",()=>toggleMenu(false));
const root=document.documentElement;
root.dataset.mode=matchMedia("(prefers-color-scheme:dark)").matches?"dark":"light";
$("theme").onclick=()=>{root.dataset.mode=root.dataset.mode==="light"?"dark":"light"};
$("language").onclick=()=>{
  language=language===ja?en:ja;
  if(book.web){
    const next=new URL(location.href);
    next.searchParams.set("lang",language);
    history.replaceState(history.state,"",next);
  }
  if(current==="gallery"){
    const section=galleryInView();
    if(section)rememberGallery(section);
    else history.replaceState(history.state,"",url("gallery"));
  }
  const peer=docFor(current);
  if(peer!==current)go(url(peer));
  else render();
};

function download(){
  let data=book.media[current], revoke=false;
  if(!data){
    const raw=book.docs[current]?.raw??book.files[current];
    if(raw==null)return;
    data=book.web?raw:URL.createObjectURL(new Blob([raw],{type:"text/plain;charset=utf-8"}));
    revoke=!book.web;
  }
  const save=node("a");
  save.href=data;
  save.download=fileName(current);
  save.click();
  if(revoke)setTimeout(()=>URL.revokeObjectURL(data),30000);
}
$("save").onclick=download;
function codeTools(pre){
  const box=node("div",null,"snippet");
  const copy=node("button",t("Copy","コピー"),"copy");
  copy.onclick=async()=>{
    const text=pre.textContent;
    let done=false;
    try{await navigator.clipboard.writeText(text);done=true}catch{
      const selection=getSelection(),range=document.createRange();
      range.selectNodeContents(pre);selection.removeAllRanges();selection.addRange(range);
      try{done=document.execCommand('copy')}catch{}
      if(done)selection.removeAllRanges();
    }
    copy.textContent=done?t("Copied","完了"):t("Selected","選択中");
    setTimeout(()=>copy.textContent=t("Copy","コピー"),1800);
  };
  pre.replaceWith(box);
  pre.tabIndex=0;
  box.append(copy,pre);
}
function containerTable(table){
  const box=node("div",null,"table");
  table.replaceWith(box);box.append(table);
  if(table.querySelector("img")){
    const rows=Array.from(table.rows);
    const columns=rows[0]?.cells.length;
    if((rows.length===2||rows.length===3)&&columns>1&&rows.every(row=>row.cells.length===columns)&&
       Array.from(rows[0].cells).every(cell=>cell.localName==="th")&&
       Array.from(rows[1].cells).every(cell=>cell.querySelector("img"))){
      box.classList.add("pictureTable");
      const stack=node('div',null,'stack');
      for(let i=0;i<columns;i++){
        const figure=node("figure");
        const caption=node("figcaption");
        caption.innerHTML=rows[0].cells[i].innerHTML;
        figure.append(caption,...Array.from(rows[1].cells[i].childNodes,n=>n.cloneNode(true)));
        if(rows[2]){
          const comment=node("p");comment.innerHTML=rows[2].cells[i].innerHTML;
          figure.append(comment);
        }
        stack.append(figure);
      }
      box.append(stack);
    }
  }
  if(box.scrollWidth>box.clientWidth)box.tabIndex=0;
}
function insertImage(pic){
  for(const element of pic.querySelectorAll("[data-image]")){
    const path=element.dataset.image;
    const attr=element.localName==="source"?"srcset":"src";
    if(attr==="src"&&book.web)element.loading="lazy";
    element.setAttribute(attr,book.media[path]);
    if(attr==="src"&&!element.closest("a")){
      element.setAttribute("role","link");
      element.tabIndex=0;
      element.title=t("Open image","画像を開く");
      element.onclick=()=>go(url(Object.keys(book.media).find(p=>(book.web?new URL(book.media[p],location.href).href:book.media[p])===element.currentSrc)||element.dataset.image));
      element.onkeydown=e=>{if(e.key==="Enter")element.click()};
    }
  }
}
const gallerySelections=new Map();

// Changing a view should not add a new Back step for each button press.
// Keep the original #/gallery@files form valid for links to a heading.
function rememberGallery(section){
  const {example,view}=section.dataset;
  gallerySelections.set(example,view);
  const href=url("gallery",example)+"/"+view+"/"+language;
  if(location.hash!==href)history.replaceState(history.state,"",href);
}
function galleryInView(){
  const top=document.querySelector("header").getBoundingClientRect().bottom;
  if(article.querySelector("h1").getBoundingClientRect().bottom>top)return null;
  const active=route()[1].split("/")[0];
  let chosen=null, amount=0;
  for(const section of article.querySelectorAll("section")){
    if(section.dataset.example===active){
      const button=section.querySelector('[aria-pressed=true]').getBoundingClientRect();
      if(button.top>=top&&button.bottom<=innerHeight)return section;
    }
    const box=section.getBoundingClientRect();
    const shown=Math.min(innerHeight,box.bottom)-Math.max(top,box.top);
    if(shown>amount){chosen=section;amount=shown}
  }
  return chosen;
}
function galleryRoute(fragment){
  const [key,view,lang]=fragment.split("/");
  if(lang!==en&&lang!==ja)return null;
  const group=galleryExamples().find(g=>g.key===key);
  if(!group?.options.some(v=>v.id===view))return null;
  language=lang;
  gallerySelections.set(key,view);
  return key;
}
function gallerySection({key,name,options,compact}){
  const section=node("section"), heading=node("h2",name);
  section.dataset.example=heading.id=key;
  const modes=node("div",null,"demoModes"), frame=node("div",null,"demoImage");
  const caption=node("div",null,"demoCaption"), note=node("p");
  const guide=node("a",t("Guide","手順")), source=node("a",t("Source","実装"));
  modes.setAttribute("role","group");
  modes.setAttribute("aria-label",name);
  note.setAttribute("aria-live","polite");
  caption.append(note,guide,source);
  section.append(heading,modes,frame,caption);

  function show(option){
    const path="docs/"+option.image+".png";
    if(!book.media[path])throw Error("Missing gallery image "+path);
    if(!own(book.files,option.source))throw Error("Missing gallery source "+option.source);
    section.dataset.view=option.id;
    for(const button of modes.children)button.setAttribute("aria-pressed",String(button.value===option.id));
    const image=node("img");
    [image.width,image.height]=book.dimensions[path];
    image.dataset.image=path;
    image.alt=name+" · "+option.label;
    frame.replaceChildren(image);
    insertImage(frame);
    // Keep each flag and its value together. All other text stays literal.
    note.replaceChildren(...option.note.split("`").map((part,i)=>i%2?node("code",part):part));
    guide.href=url(docFor("docs/"+option.guide+".md"),option.section);
    source.href=url(option.source);
    nameControl(guide,name+" · "+guide.textContent);
    nameControl(source,name+" · "+source.textContent+" · "+option.source);
  }
  for(const option of options){
    const button=node("button",option.label);
    button.value=option.id;
    button.onclick=()=>{show(option);rememberGallery(section)};
    modes.append(button);
  }
  section.addEventListener("click",e=>{
    if(e.target.closest("img,a"))rememberGallery(section);
  },true);
  const initial=gallerySelections.get(key)??(matchMedia("(max-width:680px)").matches?compact:null);
  show(options.find(v=>v.id===initial)||options[0]);
  return section;
}
function gallery(){
  const title=t("Terminal gallery","端末の表示を比較");
  article.className="terminalGallery";
  const intro=book.checkout?t(
    "Open a capture to zoom in. Files, Preferences and search in Sheet were added after v2.0.0.",
    "実際の端末画面です。画像を開くと拡大できます。Files、Preferences、Sheet の検索は v2.0.0 公開後の追加です。"):t(
    "Compare a task at different widths and with different renderers. Open a terminal capture to zoom in.",
    "実際の端末で撮影した画面です。同じ作業を異なる幅や描画方式で比べられます。画像を開くと拡大できます。");
  article.append(node("h1",title),node("p",intro));
  const demos=node("details");
  demos.append(node("summary",t("Try four demos in a browser","ブラウザーで動くデモを試す")));
  demos.append(node("p",t("Choose a demo, download its HTML file and open it offline.",
    "デモを選び、HTML ファイルを保存してブラウザーで開きます。オフラインで動作します。")));
  const list=node("ul");
  for(const [label,path] of [[t("Wave simulation","波のシミュレーション"),"TidalDemo.html"],
    [t("Widget gallery","部品ギャラリー"),"TidalKit.html"],["Studio","TidalStudio.html"],
    [t("Session viewer","セッションビューアー"),"TidalSession.html"]]){
    const item=node("li");
    item.append(link(label,path));list.append(item);
  }
  demos.append(list);article.append(demos);
  for(const group of galleryExamples())article.append(gallerySection(group));
  return title;
}
function indexPage(){
  const title=t("All documents","全文書の一覧");
  article.append(node("h1",title));
  for(const lang of [language,language===ja?en:ja]){
    const head=node('h2',lang===ja?"日本語":"English");
    head.id=lang;
    const list=node('ul');
    for(const [file,data] of Object.entries(book.docs).filter(([,doc])=>doc.lang===lang).sort(([,a],[,b])=>a.title.localeCompare(b.title,lang))){
      const li=node('li');li.append(link(data.title,file),' ',node('code',file));list.append(li);
    }
    article.append(head,list);
  }
  return title;
}
async function loadSource(pre,src){
  try{
    const response=await fetch(src);
    if(!response.ok)throw Error(response.status);
    pre.textContent=await response.text();
    if(pre.isConnected)codeTools(pre);
  }catch{
    const retry=node("button",t("Retry loading source","ソースを再読み込み"));
    retry.onclick=()=>{retry.disabled=true;loadSource(pre,src)};
    pre.replaceChildren(retry);
  }
}
function attachment(path){
  const heading=fileName(path),title=node('h1',heading);
  article.append(title);
  if(book.dirs[path]){
    const list=node("ul");
    for(const file of book.dirs[path]){
      const item=node("li");item.append(link(file,file));list.append(item);
    }
    article.append(list);
  }else if(book.media[path]?.startsWith("data:image/")||(book.web&&book.media[path]&&!book.media[path].endsWith(".bin"))){
    const fig=node("div",null,"figure");
    const img=node("img");
    img.src=book.media[path];img.alt=heading;
    fig.append(img);article.append(fig);
    img.setAttribute("aria-pressed","false");
    img.onclick=()=>img.setAttribute("aria-pressed",String(fig.classList.toggle("actual")));
    img.tabIndex=0;
    img.setAttribute("role","button");
    nameControl(img,t("Toggle original size","原寸と縮小表示を切り替える"));
    img.onkeydown=e=>{if(e.key==="Enter"||e.key===" "){e.preventDefault();img.click()}};
  }else if(book.media[path]){
    const isDemo=path.endsWith(".html");
    const info=isDemo?t("Save this self-contained demo and open the HTML file in a browser.","この単体デモを保存し、ブラウザで HTML ファイルを開いてください。"):
      t("This binary file is available for download.","バイナリファイルを保存できます。");
    article.append(node("p",info));
    const box=node("div",null,"demoModes"),b=node("button",t("Download","保存")+" "+heading);
    b.onclick=download;box.append(b);article.append(box);
  }else{
    const pre=node("pre",book.web?t("Loading…","読み込み中…"):book.files[path]);
    article.className="fileText";
    article.append(pre);
    if(book.web)loadSource(pre,book.files[path]);
    else codeTools(pre);
  }
  return heading;
}
function route(){
  let ref=location.hash.slice(1).replace(/^\//,'');
  const [source,fragment]=ref.split("@");
  try {
    const p=decodeURIComponent(source);
    if(source&&known(p))return [p,decodeURIComponent(fragment||"")];
  }catch{}
  return [docFor("README.md"),""];
}
function go(href){
  toggleMenu(false);
  if(finder.open)finder.close();
  if(href===location.hash)render();
  else location.hash=href;
}
function markOutline(){
  let selected=anchors[0];
  for(const x of anchors){
    if(x.el.getBoundingClientRect().top<126)selected=x;
    else break;
  }
  const id=selected?.id||'';
  if(id===visible)return;
  visible=id;
  for(const a of outline.querySelectorAll('a')){
    if(a.dataset.id===id)a.setAttribute('aria-current','location');
    else a.removeAttribute('aria-current');
  }
}
function render(){
  const [p,fragment]=route();
  const selected=p==="gallery"?galleryRoute(fragment):null;
  const id=selected||fragment;
  const data=book.docs[p];
  const version=++pageVersion;
  const beforeLang=book.docs[current]?.lang;
  if(data?.lang&&book.docs[current]?.other===p&&data.lang!==beforeLang)language=data.lang;
  current=p;visible="";
  nav();
  toggleMenu(false);
  if(finder.open)finder.close();
  const computed=p==="gallery"||p==="index";
  const heading=book.checkout?edition():t("Tidal Kit  /  Manual","Tidal Kit  /  マニュアル");
  $("location").textContent=computed?heading:p;
  $("save").hidden=computed||own(book.dirs,p);
  article.className="";article.replaceChildren();
  article.lang=data?.lang||language;
  let title;
  if(data){
    title=data.title;
    article.innerHTML=data.body;
    for(const table of article.querySelectorAll("table"))containerTable(table);
    for(const pre of article.querySelectorAll('pre'))codeTools(pre);
    insertImage(article);
  }else if(p==="gallery")title=gallery();
  else if(p==="index")title=indexPage();
  else title=attachment(p);
  document.title=title==="Tidal Kit"?"Tidal Kit "+edition():title+" · Tidal Kit";
  const all=Array.from(article.querySelectorAll("h1[id],h2[id],h3[id],h4[id],h5[id],h6[id]"),el=>{
    const id=el.id;
    el.id="section-"+id;
    return {el,id,title:el.textContent,level:Number(el.tagName[1])};
  });
  const useSubheads=all.filter(a=>a.level===2).length<14;
  anchors=all.filter(x=>x.level===2||(useSubheads&&x.level===3));
  const label=t("On this page","ページ内の目次");
  outline.replaceChildren();
  outline.setAttribute("aria-label",label);
  if(anchors.length){
    outline.append(node('strong',label));
    for(const item of anchors){
      const a=link(item.title,p,item.id);
      a.dataset.level=item.level;
      a.dataset.id=item.id;
      outline.append(a);
    }
  }
  $('sections').hidden=!anchors.length;
  main.focus({preventScroll:true});
  window.scrollTo(0,0);
  const target=all.find(x=>x.id===id)?.el;
  if(target){
    for(let up=target.parentElement;up&&up!==article;up=up.parentElement){
      if(up.localName==="details")up.open=true;
    }
    target.tabIndex=-1;
    const focus=selected?target.closest("section").querySelector('[aria-pressed=true]'):target;
    focus.focus({preventScroll:true});
    requestAnimationFrame(()=>{
      if(pageVersion===version){
        target.scrollIntoView({block:"start"});
        markOutline();
      }
    });
  }
  markOutline();
}
document.addEventListener("click",e=>{
  const a=e.target.closest("a");
  if(!a||e.defaultPrevented||e.altKey||e.ctrlKey||e.metaKey||e.shiftKey||e.button!==0)return;
  const attr=a.getAttribute('href')||"";
  if(attr.startsWith("#/")){
    e.preventDefault();go(attr);
  }
});
window.addEventListener("hashchange",render);
let queued=false;
window.addEventListener("scroll",()=>{
  if(!queued){queued=true;requestAnimationFrame(()=>{queued=false;markOutline()})}
},{passive:true});

const finder=$("finder"),input=$("query"),results=$("results");
const normalized=book.index.map(([p,id,h,s])=>[nf(p),nf(h),nf(s)]);
const fileList=Object.keys(book.files).sort();
function search(query){
  const words=nf(query).trim().split(/\s+/).filter(Boolean);
  if(mode==="sections"){
    return anchors.filter(el=>words.every(w=>nf(el.title).includes(w))).map(el=>[current,el.id,el.title,""]);
  }
  if(!words.length){
    const first=new Set([docFor("README.md"),docFor("docs/STARTERS.md"),docFor("docs/API.en.md"),"docs/README.md"]);
    const list=Object.keys(book.docs).sort((a,b)=>Number(first.has(b))-Number(first.has(a))||
      Number(book.docs[b].lang===language)-Number(book.docs[a].lang===language)||a.localeCompare(b,language));
    return list.map(p=>[p,"",book.docs[p].title,""]);
  }
  const hits=[];
  for(let i=0;i<normalized.length;i++){
    const [p,h,s]=normalized[i];
    if(!words.every(w=>p.includes(w)||h.includes(w)||s.includes(w)))continue;
    const [file]=book.index[i];
    let score=book.docs[file].lang===language?6:0;
    if(current===file)score+=1;
    for(const w of words){
      score+=h===w?36:h.startsWith(w)?25:h.includes(w)?18:0;
      if(p.split('/').some(x=>x===w||x.split('.')[0]===w))score+=17;
      else if(p.includes(w))score+=8;
      if(s.includes(w))score+=3;
    }
    hits.push({score,record:book.index[i]});
  }
  for(const p of fileList){
    if(words.every(w=>nf(p).includes(w)))hits.push({score:5,record:[p,"",fileName(p),""]});
  }
  hits.sort((a,b)=>b.score-a.score);
  return hits.map(item=>item.record);
}
function excerpt(parent,line,query){
  const folded=nf(line);
  const term=nf(query).split(/\s+/).filter(q=>q&&folded.includes(q)).sort((a,b)=>b.length-a.length)[0]||"";
  const i=folded.indexOf(term);
  const start=Math.max(0,i-40),end=Math.min(line.length,start+126);
  const p=node("p",start?"…":"");
  p.append(line.slice(start,i));
  if(term)p.append(node("mark",line.slice(i,i+term.length)));
  p.append(line.slice(i+term.length,end),end<line.length?"…":"");
  parent.append(p);
}
function select(i){
  if(!results.children.length){
    active=-1;
    input.removeAttribute('aria-activedescendant');
    return;
  }
  const prev=results.children[active];
  if(prev)prev.setAttribute("aria-selected","false");
  active=Math.min(results.children.length-1,Math.max(i,0));
  const item=results.children[active];
  input.setAttribute("aria-activedescendant",item.id);
  item.setAttribute("aria-selected","true");
  if(finder.open)item.scrollIntoView({block:"nearest"});
}
function update(){
  const query=input.value.trim(),items=search(query);
  const shown=items.slice(0,query?70:items.length);
  let desc=query?t(items.length+" results",items.length+" 件の検索結果"):
    mode==="sections"?t("On this page","ページ内の目次"):t(items.length+" documents",items.length+" 文書");
  if(items.length>shown.length)desc+=t(" · first "+shown.length," · 上位 "+shown.length+" 件");
  $('count').textContent=desc;
  results.replaceChildren();
  results.scrollTop=0;
  shown.forEach(([file,id,title,body],i)=>{
    const a=link("",file,id);
    a.tabIndex=-1;
    a.id="result-"+i;
    a.setAttribute("role","option");
    a.setAttribute("aria-selected","false");
    const lang=book.docs[file]?.lang;
    a.append(node("small",(lang?lang.toUpperCase()+"   ":"")+file),node('strong',title));
    if(body&&query)excerpt(a,body,query);
    results.append(a);
  });
  if(!shown.length){
    const p=node("p",t("Try a file name, a class or a shorter phrase.","ファイル名、クラス名、または短い語で検索してみてください。"));
    p.style.padding="14px 18px";
    results.append(p);
    active=-1;input.removeAttribute("aria-activedescendant");
  }else select(0);
}
function find(scope){
  mode=scope;
  toggleMenu(false);
  input.value="";
  const title=mode==="sections"?t("Find a section","ページ内の目次"):t("Search text, API names and files","本文、API 名、ファイル名を検索");
  nameControl(results,mode==="sections"?title:t("Search results","検索結果"));
  input.placeholder=title;
  nameControl(input,title);nameControl(finder,title);
  finder.showModal();input.focus();update();
}
$("open").onclick=()=>find("all");
$("sections").onclick=()=>find("sections");
$("close").onclick=()=>finder.close();
finder.addEventListener("click",e=>{
  const b=finder.getBoundingClientRect();
  if(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom)finder.close();
});
input.oninput=update;
input.onkeydown=e=>{
  if(e.isComposing||e.keyCode===229||!results.querySelector("a"))return;
  if(e.key==="Enter"){e.preventDefault();results.children[active]?.click()}
  if(e.key==="ArrowUp"||e.key==="ArrowDown"){e.preventDefault();select(active+(e.key==="ArrowUp"?-1:1))}
};
document.addEventListener("keydown",e=>{
  if(e.isComposing||e.keyCode===229||finder.open)return;
  if(e.key==="Escape"&&sidebar.classList.contains("on")){
    toggleMenu(false);$("browse").focus();return;
  }
  if(e.key==="/"&&!e.ctrlKey&&!e.altKey&&!e.metaKey || (e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==="k"){
    e.preventDefault();find("all");
  }
});
render();
