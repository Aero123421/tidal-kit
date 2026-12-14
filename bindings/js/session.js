// A terminal-independent controller. The host owns I/O and image lifetime.
import { Transcript } from "./transcript.js";
import { wrap } from "./session-wrap.js";
import { LineEditor } from "./line-editor.js";
import { Region } from "./index.js";
import { syncResult } from "./input.js";
export { Transcript };

const themes = {
  light: { paper:0xf8f7f2, ink:0x232824, muted:0x636962, rule:0xc5c8bf, selected:0xebece5,
    accent:0x9b421c, code:0x285470, added:0x15613b, removed:0x992f1e, addBg:0xe0efe1, delBg:0xf6e5dd, mark:0xffdd88 },
  dark: { paper:0x161917, ink:0xe3e4de, muted:0xa4aaa1, rule:0x464a44, selected:0x242923,
    accent:0xff9a6e, code:0x9fc9df, added:0x92dca7, removed:0xffac94, addBg:0x203828, delBg:0x412826, mark:0xe8bd76 },
};
const encoder = new TextEncoder();
const normal = text => text.normalize("NFC").toLowerCase();
const bodySource = entry => normal(entry.text.replace(/\t/g," "));
const bounded = (n, lo, hi) => Math.max(lo, Math.min(n,hi));
const foldByDefault = entry => entry.kind === "tool" && entry.state !== "error";

// Search the retained source even before the first draw. Keep the location
// in normalized text, independent of width, fold state and viewport height.
function search(log, index, term, direction, previous) {
  if (!term || !log.length) return;
  // Revisit the starting entry once after wrapping to the other end.
  for (let n=0; n<log.length+Number(!!previous); n++) {
    const entry=log.at(index);
    const header=normal(entry.agent+"\n"+entry.title+"\n");
    const source=header+bodySource(entry);
    const resume=n===0 && previous;
    const pos=direction===1 ? source.indexOf(term,resume ? previous.pos+1 : 0) :
      resume && !previous.pos ? -1 : source.lastIndexOf(term,resume ? previous.pos-1 : source.length);
    if (pos>=0) {
      const offset=pos-header.length;
      const first=source.lastIndexOf("\n",pos-1)+1;
      let line=1;
      for (let p=header.length; p<first; p=source.indexOf("\n",p)+1) line++;
      const field=offset>=0 ? "L"+line : first ? "Title" : "Agent";
      return {entry,index,pos,offset,label:field+" C"+(pos-first+1)};
    }
    index=(index+direction+log.length)%log.length;
  }
}

const rowBudget = 4096;
const rowCount = body => body.total ?? body.rows.length;
const cacheCost = body => body.window ? rowBudget : body.rows.length;

// For an indexed window include matches that cross either edge. All offsets
// use the same normalized source as find(), regardless of the current page.
function matches(body,term) {
  if (body.search===term) return body.hits;
  const {rows}=body, hits=new Set(), starts=[];
  const base=body.index?.normalized(body.start) ?? 0;
  let source="";
  for (let i=0; i<rows.length; i++) {
    const row=rows[i];
    if (i && row.first!==false) source+="\n";
    starts.push(base+source.length);
    if (!row.omitted) source+=normal(row.spans.map(span=>span.text).join(""));
    else if (row.omittedText) source+=normal(row.omittedText);
  }
  // Once a row is marked we only need to find matches that can reach
  // the next row, even for a dense run of overlapping occurrences.
  const limit=base+source.length;
  if (body.index) source=bodySource(body.index.entry);
  let row=0;
  for (let p=source.indexOf(term,Math.max(0,base-term.length+1)); p>=0 && p<limit;) {
    while (starts[row+1]<=p) row++;
    while (row<rows.length && starts[row]<p+term.length) {
      if (!rows[row].omitted) hits.add(rows[row]);
      row++;
    }
    if (row===rows.length) break;
    p=source.indexOf(term,Math.max(p+1,starts[row]-term.length+1));
  }
  body.search=term;
  body.starts=starts;
  body.hits=hits;
  return hits;
}

// Keep dimensions and diagnostic words intact where possible. Long words
// and Japanese without spaces still use the renderer's grapheme wrapping.
function statusRows(ui,status,width) {
  const lines=[];
  for (const line of String(status).slice(0,512).split("\n")) {
    let current="";
    for (const word of line.split(" ")) {
      const next=current ? current+" "+word : word;
      if (current && ui.measure(next)>width) {
        lines.push(current);
        current=word;
      } else current=next;
    }
    lines.push(current);
  }
  return wrap(ui,{kind:"tool",text:lines.join("\n")},width).rows;
}

export class SessionView {
  #log;
  #focus;
  #anchor;
  #end = true;
  #folded = new Map();
  #cache = new Map();
  #rowCount = 0;
  #page = 0;
  #bodyRows = 8;
  #lastPage = 0;
  #boxes = [];
  #drawn;
  #drawnImage;
  #readVersion = 0;
  #match;
  #mode = "";
  #draftTarget;
  #compact = false;
  #handling = false;
  #term = "";
  #input = new LineEditor({maxBytes:1024});
  #notice = "";
  #theme;
  #copy;
  #submit;
  #drag = false;
  #images = true;
  #fullImage = false;
  #name;
  #image;
  #imageKey;
  #imageStatus;
  #label;
  #deck;
  constructor(transcript = new Transcript(), {theme="light", title="Session", deck, imageLabel, imageStatus,
    onCopy, onSubmit} = {}) {
    if (!(transcript instanceof Transcript)) throw new TypeError("Expected Transcript");
    if (!Object.hasOwn(themes,theme)) throw new RangeError("theme");
    for (const cb of [imageLabel,imageStatus,onCopy,onSubmit]) if (cb !== undefined && typeof cb !== "function")
      throw new TypeError("Expected synchronous callback");
    this.#log = transcript;
    this.#name = String(title).slice(0,128);
    this.#theme = theme;
    this.#deck = deck;
    this.#label = imageLabel;
    this.#imageStatus = imageStatus;
    this.#copy = onCopy;
    this.#submit = onSubmit;
  }
  get transcript() { return this.#log; }
  get following() { return this.#end; }
  get theme() { return this.#theme; }
  get editing() { return this.#mode; }
  get draftTarget() { return this.#draftTarget; }
  get index() {
    if (!this.#log.length) return -1;
    return Math.max(0,this.#log.indexOf(this.#end ? this.#log.latest.seq : this.#focus));
  }
  get selected() { return this.#log.at(this.index); }
  get query() { return this.#term; }
  get image() { return this.selected?.image ?? this.#image; }
  get imageKey() {
    const entry=this.selected;
    return entry?.image===undefined ? this.#imageKey : entry.imageKey;
  }
  get imageCurrent() {
    const frame=this.#drawnImage;
    return !!frame && frame.entry===this.selected && frame.slot===this.image && frame.key===this.imageKey;
  }
  set image(value) { this.setImage(value); }
  setImage(value,key) {
    if (value !== undefined && (!Number.isSafeInteger(value) || value < 1)) throw new RangeError("image");
    if (key!==undefined && (value===undefined || typeof key!=="string" || !key || key.length>128 ||
      /[\x00-\x1f\x7f-\x9f]/.test(key) || !key.isWellFormed())) throw new TypeError("imageKey");
    this.#image=value;
    this.#imageKey=key;
  }
  notify(text) { this.#notice=String(text).slice(0,256); }
  select(index, extend=false) {
    const e=this.#log.at(index);
    if (!e || index<0) return false;
    this.#anchor = extend ? this.#anchor ?? this.selected?.seq : undefined;
    this.#focus=e.seq;
    this.#end=false;
    this.#readVersion=this.#log.version;
    this.#page=0;
    this.#match=undefined;
    return true;
  }
  follow() {
    this.#end=true;
    this.#anchor=this.#focus=undefined;
    this.#page=0;
    this.#match=undefined;
  }
  selection() {
    if (!this.#log.length) return "";
    const anchor=this.#anchor == null ? this.index : this.#log.indexOf(this.#anchor);
    if (anchor < 0 || (!this.#end && this.#log.indexOf(this.#focus) < 0)) throw new RangeError("Selection expired");
    return this.#log.selection(anchor,this.index);
  }
  collapsed(e) {
    if (this.#match?.entry.seq===e.seq) return false;
    return this.#folded.get(e.seq) ?? foldByDefault(e);
  }
  toggle() {
    if (!this.selected) return;
    const e=this.selected;
    this.#folded.set(e.seq,!this.collapsed(e));
    this.#match=undefined;
    this.#page=0;
  }
  #matchFor(entry) {
    const hit=this.#match;
    if (!hit || hit.entry.seq!==entry?.seq) return;
    const old=hit.entry;
    if (entry!==old) {
      // An append can preserve the occurrence, even across a state change.
      // Recheck it because a combining mark can alter the last character.
      if (old.agent!==entry.agent || old.title!==entry.title || old.omittedBytes!==entry.omittedBytes ||
          !entry.text.startsWith(old.text) ||
          (hit.offset>=0 && !bodySource(entry).startsWith(normal(this.#term),hit.offset))) return;
      hit.entry=entry;
    }
    return hit;
  }
  find(query, direction=1, repeat=false) {
    if (typeof query !== "string") throw new TypeError("query");
    if (query.length>1024 || /[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(query) || !query.isWellFormed())
      throw new RangeError("Expected a single line");
    if (encoder.encode(query).length>1024) throw new RangeError("query");
    if (direction!==1 && direction!==-1) throw new RangeError("search range");
    const previous=repeat && query===this.#term ? this.#matchFor(this.selected) : undefined;
    const hit=search(this.#log,this.index,normal(query),direction,previous);
    this.#term=query;
    this.#match=undefined;
    if (!hit) { this.notify(query ? "No matches" : ""); return false; }
    this.select(hit.index);
    this.#fullImage=false;
    this.#match=hit;
    this.notify("");
    return true;
  }
  // A sequence identifies an entry, but only object identity identifies its
  // painted revision. Never redirect an action to an unpainted replacement.
  #paintedIndex() {
    const frame=this.#drawn;
    if (!frame || frame.focus!==this.#focus || frame.anchor!==this.#anchor || frame.live!==this.#end)
      return -1;
    const i=this.#log.indexOf(frame.entry.seq);
    return i>=0 && this.#log.at(i)===frame.entry ? i : -1;
  }
  #copyPainted() {
    const i=this.#paintedIndex();
    if (i<0 || (this.#anchor!==undefined && this.#drawn.version!==this.#log.version))
      throw new RangeError("Selection changed · redraw");
    return this.#anchor===undefined ? this.#log.selection(i) : this.selection();
  }
  #pinLive() {
    if (!this.#end || !this.selected) return;
    const i=this.#paintedIndex();
    this.select(i>=0 ? i : this.index);
  }
  #move(n,extend) {
    this.#pinLive();
    const next=bounded(this.index+n,0,this.#log.length-1);
    this.select(next,extend);
  }
  cancelPointer() {
    this.#drag = false;
    this.#input.cancelPointer();
  }
  #startEdit(mode) {
    this.cancelPointer();
    // Bind a note to the entry the reader saw. A stream can replace it
    // before the next draw, or evict it while the reader is typing.
    const frame = this.#drawn ?? this.#drawnImage;
    const entry = frame && frame.focus === this.#focus && frame.live === this.#end
      ? frame.entry : this.selected;
    if (mode === "compose" && entry)
      this.#draftTarget = Object.freeze({ seq: entry.seq, image: entry.image, imageKey: entry.imageKey });
    this.#pinLive();
    this.#input.value=mode==="find" ? this.#term : "";
    this.#input.selectAll();
    this.#mode=mode;
    this.#fullImage=false;
  }
  #send() {
    const text=this.#input.value;
    if (this.#mode==="find") {
      // Keep Enter's cancel behavior for a rejected search. Replaying
      // the previous term could move the selection to another entry.
      if (this.#input.canSubmit) this.find(text);
    } else {
      if (!this.#input.canSubmit) return;
      if (text.trim()) {
        syncResult(this.#submit(text), "onSubmit");
        this.follow();
      }
    }
    this.#endEdit();
  }
  #endEdit() {
    this.#draftTarget=undefined;
    this.#mode="";
    this.#input.value="";
  }
  // Host handles application exit. This consumes q and other shortcut keys
  // as input while searching or composing a line.
  handle(e) {
    if (this.#handling) throw new Error("SessionView.handle cannot dispatch recursively");
    this.#handling = true;
    try { return this.#handle(e); }
    finally { this.#handling = false; }
  }
  #handle(e) {
    if (e.type === "focus" || (e.type === "mouse" && e.cancelled)) {
      this.cancelPointer();
      return false;
    }
    this.#notice="";
    const key=e.type === "key" ? e.code==="char" ? e.text.toLowerCase() : e.code : "";
    if (this.#compact) {
      // Keep the draft, but never type or confirm on an invisible form.
      if (!this.#mode) return false;
      if (key==="escape") this.#endEdit();
      return true;
    }
    if (this.#mode) {
      if (key==="escape") this.#endEdit();
      else if (key==="enter") this.#send();
      else this.#input.handle(e);
      return true;
    }
    if (e.type==="mouse") {
      if (e.kind==="release") {
        if (e.button==="left" || e.button==="none") this.#drag=false;
        return false;
      }
      if (e.kind==="press" && e.button==="left") this.#drag=false;
      const box=this.#boxes.find(b=>e.y>=b.y && e.y<b.end && e.x>=b.x && e.x<b.right);
      if (!box) return false;
      const index=this.#log.indexOf(box.entry.seq);
      if (index<0 || this.#log.at(index)!==box.entry) { this.#drag=false; return false; }
      if (e.button==="wheel_up" || e.button==="wheel_down") {
        this.#move(e.button==="wheel_up"?-1:1,false);
        return true;
      }
      if (e.kind==="press" && e.button==="left") {
        if (e.shift) this.#pinLive();
        if (!this.select(index,e.shift)) return false;
        if (box.icon===e.x && box.y===e.y) this.#folded.set(box.entry.seq,!box.folded);
        this.#drag=true; return true;
      }
      if (e.kind==="move" && e.button==="left" && this.#drag) return this.select(index,true);
      return false;
    }
    if (e.type!=="key" || e.ctrl || e.alt) return false;
    switch(key) {
      case "/": this.#startEdit("find"); break;
      case ":": if (!this.#submit) return false; this.#startEdit("compose"); break;
      case "n": case "p": if (this.#term) this.find(this.#term,key==="n"?1:-1,true); break;
      case "home": case "end":
        if (e.shift) this.#pinLive();
        if (key==="end" && !e.shift) this.follow();
        else this.select(key==="home" ? 0 : this.#log.length-1,e.shift);
        break;
      case "up": case "k": this.#move(-1,e.shift); break;
      case "down": case "j": this.#move(1,e.shift); break;
      case "page_up": case "page_down": {
        const step=key==="page_up"?-1:1;
        if (this.#end && this.selected) {
          const p=this.#lastPage;
          this.#pinLive(); this.#page=p;
        }
        const n=bounded(this.#page+step*this.#bodyRows,0,this.#lastPage);
        if (this.#page===n) this.#move(step,e.shift); else this.#page=n;
        break;
      }
      case "enter": case " ": {
        const i=this.#paintedIndex();
        if (this.#drawn===undefined && !this.#end && this.#readVersion===this.#log.version) this.toggle();
        else if (i<0) this.notify("Selection changed · redraw");
        else {
          if (this.index!==i) this.select(i);
          this.toggle();
        }
        break;
      }
      case "t":
        this.#theme=this.#theme==="dark"?"light":"dark";
        // A new paper color repaints the entire terminal, including the image.
        if (this.#deck?.mode==="sixel") syncResult(this.#deck.invalidate?.(), "Image invalidation");
        break;
      case "i": if (this.#deck) this.#images=!this.#images; this.#fullImage=false; break;
      case "z":
        if (this.#fullImage) this.#fullImage=false;
        else if (this.#deck && this.image!=null) {
          if (this.imageCurrent) this.#images=this.#fullImage=true;
          else this.notify("Image changed · redraw");
        }
        break;
      case "y": {
        if (!this.#copy) { this.notify("Clipboard off   ·   start with --clipboard"); break; }
        try {
          const text=this.#copyPainted();
          if (text) { syncResult(this.#copy(text), "onCopy"); this.notify("Copy requested"); }
        } catch (err) { this.notify(err.message); }
        break;
      }
      case "escape":
        if (this.#fullImage) this.#fullImage=false;
        else if (this.#anchor!=null) this.#anchor=undefined;
        else if (this.#term) { this.#term=""; this.#match=undefined; }
        else if (!this.#end) this.follow();
        else return false;
        break;
      default: return false;
    }
    return true;
  }
  #layout(ui,e,w) {
    if (this.collapsed(e) || !e.text) return {rows:[],gutter:0};
    const old=this.#cache.get(e.seq);
    if (old && old.entry===e && old.w===w) return old;
    const value=wrap(ui,e,w,old);
    if (old) { this.#cache.delete(e.seq); this.#rowCount-=cacheCost(old); }
    this.#cache.set(e.seq,value); this.#rowCount+=cacheCost(value);
    while(this.#cache.size>64 || this.#rowCount>8192) {
      const id=this.#cache.keys().next().value;
      this.#rowCount-=cacheCost(this.#cache.get(id));
      this.#cache.delete(id);
    }
    return value;
  }
  draw(ui, {x=0,y=0,width=ui.width-x,height=ui.height-y,subtitle="",focused=true} = {}) {
    if (![x,y,width,height].every(v=>Number.isInteger(v)&&v>=0) ||
        x+width>ui.width || y+height>ui.height) throw new RangeError("Session bounds");
    const w=width,h=height,t=themes[this.#theme],log=this.#log, selected=this.index;
    const leftCell=x+(ui instanceof Region ? ui.x : 0), topCell=y+(ui instanceof Region ? ui.y : 0);
    const print=(cx,cy,str,color=t.ink,bg=t.paper,max=w-cx,attrs=0)=>{
      if (cx<0 || cy<0 || cx>=w || cy>=h || max<=0) return 0;
      return ui.text(x+cx,y+cy,str,{fg:color,bg,maxWidth:Math.min(w-cx,max),attrs});
    };
    const fill=(cx,cy,size,ch=" ",fg=t.ink,bg=t.paper)=>ui.fill(x+cx,y+cy,size,1,ch,{fg,bg});
    this.#boxes=[];
    this.#drawn=null;
    this.#drawnImage=undefined;
    const boxes=[];
    let painted;
    for (const [seq,cached] of this.#cache) {
      const i=log.indexOf(seq);
      if (i<0) {
        this.#cache.delete(seq);
        this.#rowCount-=cacheCost(cached);
      }
    }
    this.#compact=w<34 || h<9;
    if (this.#compact || !focused) this.cancelPointer();
    if (this.#compact) {
      // A hidden editor must not respond at its old coordinates.
      this.#input.draw(ui, { width: 0 });
    }
    if (!w || !h) return;
    ui.fill(x,y,w,h," ",{fg:t.ink,bg:t.paper});
    if (this.#compact) {
      print(0,0,this.#mode ? "Resize to 34 × 9   Esc cancel" : "Session   34 × 9   Q quit");
      return;
    }
    if (this.#folded.size) for (const seq of this.#folded.keys()) {
      if (log.indexOf(seq)<0) this.#folded.delete(seq);
    }
    if (!this.#end && log.indexOf(this.#focus)<0) {
      this.#anchor=undefined;
      this.#focus=log.at(0)?.seq;
      this.#match=undefined;
      this.#page=0;
      if (!log.length) this.follow();
      else this.notify("Oldest retained entry");
    }
    const updated=!this.#end && log.version!==this.#readVersion;
    const label=(updated?"Updated   ":"")+(this.#end?"Live":"Read")+"   "+(selected+1)+" / "+log.length;
    const lw=ui.measure(label);
    print(2,0,this.#name,t.ink,t.paper,w-lw-5,1);
    if (subtitle) {
      const nx=ui.measure(this.#name)+5;
      print(nx,0,String(subtitle).slice(0,160),t.muted,t.paper,w-lw-nx-4);
    }
    print(w-lw-2,0,label,this.#end?t.added:t.accent);
    fill(0,1,w,"─",t.rule);
    const top=2, bottom=h-3, room=bottom-top;
    const slot=this.image,key=this.imageKey;
    const image=this.#deck && slot!=null ? {slot,key,entry:this.selected,focus:this.#focus,live:this.#end} : undefined;
    const showing=this.#images && image && (this.#fullImage || w>=100);
    const divider=showing ? (this.#fullImage ? 0 : Math.floor(w*.56)) : w;
    if (showing) {
      const left=divider+2, cols=w-left-2;
      if (divider) ui.fill(x+divider,y+top,1,room,"│",{fg:t.rule,bg:t.paper});
      const id=key ?? String(slot);
      const version=log.version;
      const imageName=syncResult(this.#label?.(slot,key), "imageLabel") ?? ("Image "+slot);
      const status=syncResult(this.#imageStatus?.(slot,key), "imageStatus");
      const imageMode=this.#deck.mode==="kitty" ? "Kitty" : this.#deck.mode==="sixel" ? "SIXEL" : "Preview";
      print(left,top,imageName,t.ink,t.paper,cols-10,1);
      print(w-10,top,imageMode,t.muted);
      if (status) {
        const rows=statusRows(ui,status,cols);
        for (let i=0; i<Math.min(room-2,rows.length); i++)
          print(left,top+2+i,rows[i].spans.map(s=>s.text).join(""),t.accent,t.paper,cols);
      } else if (!syncResult(this.#deck.draw(ui,id,{x:x+left,y:y+top+2,cols,rows:room-2}), "Image drawing"))
        print(left,top+2,"No preview",t.muted);
      if (version!==log.version || selected!==this.index)
        throw new Error("Session changed during image drawing");
    }
    let position="";
    if (divider>0 && log.length) {
      const bodyWidth=divider-6;
      const current=log.at(selected);
      painted={entry:current,anchor:this.#anchor,focus:this.#focus,live:this.#end,version:log.version};
      const first=this.#layout(ui,current,bodyWidth);
      this.#bodyRows=Math.min(room-1,rowBudget);
      this.#lastPage=Math.max(0,rowCount(first)-this.#bodyRows);
      const needle=normal(this.#term);
      const hit=this.#matchFor(current);
      if (hit) {
        if (hit.width!==bodyWidth || hit.height!==room || hit.gutter!==first.gutter) {
          let row=0;
          hit.omitted=false;
          if (hit.offset>=0 && rowCount(first)) {
            if (first.window) {
              row=first.locate(hit.offset);
              const page=first.window(ui,row,1);
              hit.omitted=page.rows[row-page.start]?.omitted;
            } else {
              matches(first,needle);
              row=Math.max(0,first.starts.findLastIndex(p=>p<=hit.offset));
              hit.omitted=first.rows[row]?.omitted;
            }
          }
          this.#page=Math.max(0,row-1);
          hit.width=bodyWidth;
          hit.height=room;
          hit.gutter=first.gutter;
        }
        position=(hit.omitted ? "Match omitted   " : "")+hit.label+"   ";
      } else if (this.#match) position="Match changed   ";
      this.#page=this.#end ? this.#lastPage : bounded(this.#page,0,this.#lastPage);
      const count=Math.min(rowCount(first),this.#bodyRows);
      const visible=[{i:selected,body:first,skip:this.#page,count}];
      let free=room-count-1;
      // A stable, page-sized neighborhood around the selection. No traversal
      // through rows preceding the first visible event.
      const before=(i,cap) => {
        const body=this.#layout(ui,log.at(i),bodyWidth);
        const take=Math.min(rowCount(body),rowBudget,cap-2);
        visible.unshift({i,body,skip:Math.max(0,rowCount(body)-take),count:take});
        free-=take+2;
      };
      let i=selected-1;
      const reserve=this.#end ? 0 : Math.floor(free/2);
      while (i>=0 && free-reserve>=2) before(i--,free-reserve);
      for (let j=selected+1;j<log.length && free>=2;j++) {
        const body=this.#layout(ui,log.at(j),bodyWidth);
        const take=Math.min(rowCount(body),rowBudget,free-2);
        visible.push({i:j,body,skip:0,count:take}); free-=take+2;
      }
      while (i>=0 && free>=2) before(i--,free);
      const anchor=log.indexOf(this.#anchor);
      const chosen=i=>anchor>=0 ? i>=Math.min(selected,anchor) && i<=Math.max(selected,anchor) : i===selected;
      let row=top;
      for(const v of visible) {
        const e=log.at(v.i), active=chosen(v.i), base=active?t.selected:t.paper;
        boxes.push({entry:e,folded:this.collapsed(e),x:leftCell,y:topCell+row,
          end:topCell+row+1+v.count,right:leftCell+divider,icon:leftCell+2});
        if(active) ui.fill(x,y+row,divider,1+v.count," ",{bg:base});
        const tint=e.state==="error"?t.removed:e.state==="running"?t.accent:e.kind==="tool"?t.added:t.code;
        const tag=e.state==="done" ? (e.kind==="diff" ? "diff" : e.kind==="tool"?"done":"") : e.state;
        const page=v.count && rowCount(v.body)>v.count ? (v.skip+1)+"–"+(v.skip+v.count)+" / "+rowCount(v.body) : "";
        const omitted=e.omittedBytes ? "truncated "+e.omittedBytes+" B" : "";
        let suffix=[tag,omitted,page].filter(Boolean).join("   ");
        if (suffix.length>divider-12 && (tag || omitted)) suffix=[tag,omitted].filter(Boolean).join("  ");
        if (suffix.length>divider-8) suffix=[tag,"truncated"].filter(Boolean).join("  ");
        const stop=divider-2-suffix.length;
        print(2,row,this.collapsed(e)?"▸":"▾",active?t.accent:t.muted,base);
        const end=4+print(4,row,e.agent,tint,base,stop-5,1);
        if (e.title) print(end+2,row,e.title,t.ink,base,stop-end-3,1);
        if (suffix) print(stop,row,suffix,tint,base);
        row++;
        const body=v.body.window ? v.body.window(ui,v.skip,v.count) : v.body;
        const from=v.skip-(body.start ?? 0);
        for (const line of body.rows.slice(from,from+v.count)) {
          const highlight=needle && matches(body,needle).has(line);
          const bg=highlight?t.mark:line.kind==="added"?t.addBg:line.kind==="removed"?t.delBg:base;
          if(bg!==base) fill(3,row,divider-4," ",t.ink,bg);
          let col=4;
          if(v.body.gutter) {
            print(col,row,line.gutter,highlight?0x252923:t.muted,bg,v.body.gutter-1);
            col+=v.body.gutter;
          }
          for(const span of line.spans) {
            const kind=span.kind;
            const color=highlight?0x252923:kind==="removed"?t.removed:kind==="added"?t.added:
              ["meta","fence","quote"].includes(kind)?t.muted:["link","code","hunk","file"].includes(kind)?t.code:
              kind==="list"?t.accent:t.ink;
            const attr=kind==="heading" || kind==="strong"?1:kind==="emphasis"?4:kind==="link"?8:0;
            col+=print(col,row,span.text,color,bg,divider-col-2,attr);
          }
          row++;
        }
        row++;
      }
    } else if (divider>0) print(2,top+1,"Waiting for events…",t.muted,t.paper,divider-4);
    fill(0,h-3,w,"─",t.rule);
    if (this.#mode) {
      const title=this.#mode==="find"?"Find":"Write";
      print(2,h-2,title,t.accent,t.paper,6,1);
      this.#input.draw(ui,{x:x+9,y:y+h-2,width:w-11,focused,bg:t.paper,fg:t.ink,selectionBg:t.mark,selectionFg:0x252923});
    } else {
      const status=this.#notice || (this.#term ? position+"Find   "+this.#term+"    N next   P previous" :
        (this.#end ? "Following" : "Reading") + (log.evicted?"   ·   "+log.evicted+" expired":"") +
        (this.#deck && this.image!=null ? "    I image   Z zoom":"") + (this.#submit?"    : write":"") +
        (this.#copy?"    Y copy":""));
      print(2,h-2,status,this.#notice?t.accent:t.muted,t.paper,w-4);
    }
    const keys=this.#mode ? (!this.#input.canSubmit?"Input rejected   "+(this.#input.lastError ?? "Edit or Esc"):"Enter confirm    Esc cancel    Ctrl+A select all") :
      w<70 ? "↑↓ move   / find   End live   Q quit" : "↑↓ move   Enter fold   / find   End live   T theme   Q quit";
    print(2,h-1,keys,t.ink,t.paper,w-3);
    this.#boxes=boxes;
    this.#drawn=painted ?? null;
    this.#drawnImage=image;
  }
}
