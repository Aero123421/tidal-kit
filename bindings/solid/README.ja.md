# tidal-kit-solid

[English](README.md) · 日本語

npm から導入する場合は `npm install tidal-kit@2.1.0 tidal-kit-solid@2.1.0 solid-js@1.9.20` を実行します。

[GitHub の v2.1.0 リリース](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0)からフル SDK の ZIP を取得し、`dist/npm/` 内のファイルを使って導入してください。

Solid の signal と effect で Tidal Kit の端末画面を更新する小さなアダプターです。Node.js 20 以上の ESM 用です。画面は Tidal Kit の `box`、`row`、`button` などを組み合わせて返します。JSX コンパイラーや DOM は不要です。Solid JSX の独自レンダラーは含みません。

Node でも Solid の型定義は DOM 型を参照します。TypeScript の `lib` を明示する場合は `["ES2022", "DOM"]` を指定してください。実行時には DOM は不要です。

## 動かす

配布アーカイブ 2 個を同じディレクトリに置いた場合は、アプリ側で次のように導入できます。peer 依存は `tidal-kit@^2.0.0` と `solid-js@~1.9.0` です。Solid 1.9.20 で確認しました。

```sh
npm install --ignore-scripts ./tidal-kit-2.1.0.tgz ./tidal-kit-solid-2.1.0.tgz solid-js@1.9.20
node node_modules/tidal-kit-solid/demo.mjs
```

デモでは左右キーでレベルを変え、p で停止・再生します。Tab でボタンを選択し Enter で実行できます。マウスクリックにも対応します。q または Ctrl+C で終了します。最小サイズは 44 列 × 16 行です。`REDUCE_MOTION=1` で一時停止した状態から始まります。

## カウンター

`counter.mjs` に保存し、端末で `node counter.mjs` を実行します。

```js
import { render, createSignal, box, button, text } from "tidal-kit-solid";

await render(({ onInput, stop, size }) => {
  const [count, set] = createSignal(0);
  onInput(e => {
    if (e.type === "key" && e.text === "q") stop();
  });
  return () => box({ paddingX: 1 },
    text(`幅 ${size().width} / 回数 ${count()}`),
    button("増やす", { id: "add", onActivate: () => set(n => n + 1) }),
  );
}, { mouse: true });
```

`render(setup, options)` は Tidal Kit の `runApp` を使い、終了時に Solid のルートを破棄します。`setup` は初回に一度呼ばれます。購読やタイマーはここで作り、`onCleanup` で解除してください。返す関数は同期的にツリーを組み立てます。描画時に読み取った signal が変わると、次のフレームでツリーを再構築します。次の描画までに重なった更新は一度に処理します。

**Node の実行環境では signal、effect、memo はこのパッケージからインポートしてください。** 通常の `solid-js` エントリは Node で SSR 用に解決されます。このアダプターは `solid-js/dist/solid.js` のリアクティブな実装を共有し、`createSignal`、`createMemo`、`createEffect`、`onCleanup`、`onMount`、`batch`、`untrack` を再エクスポートします。

| setup の引数 | 用途 |
| --- | --- |
| `size()` | 端末の列数と行数を `width`、`height` で取得 |
| `frame()` | 経過秒数 `time`、前回との差 `delta`、フォーカス状態 `focused` を取得 |
| `onInput(fn)` | フォーカス中のコントロールが処理しなかった入力を同期処理。戻り値で購読を解除 |
| `ui` | 文字列の幅を測定し、入力欄などの部品を作成。画面の破棄はホストが担当 |
| `focus` | コントロールのフォーカス管理。ボタンとモーダルには一意の `id` を指定 |
| `redraw()` | `Viewport` など signal 以外の状態を変更したときに再描画を要求 |
| `stop()` | セッションを終了 |

既定の `fps` は 0 で、定期描画は行いません。時間で変化する画面には `{ fps: 24, focus: true }` を指定し、描画関数内で `frame().time` を読み取れます。デモは別の例として、effect で再生中だけ動くタイマーを作成し、停止時と終了時に解除します。

`frame()` を読むだけではタイマーは起動しません。短いアニメーションでは、進行中だけ次のフレームを予約します。次の例は起動後の 0.5 秒間だけ進捗バーを動かします。

```js
import { progress, render } from "tidal-kit-solid";

await render(({ frame }) => () => {
  const now = frame();
  const value = now.reducedMotion ? 1 : Math.min(1, now.time * 2);
  if (value < 1) now.requestFrame(30);
  return progress(value);
});
```

`requestFrame(fps)` は既定 60（1〜240）で、描画後やフォーカス喪失時、動きを抑える設定では `false` を返します。`reducedMotion: true` または Node の環境変数 `TIDAL_REDUCED_MOTION=1`、`REDUCE_MOTION=1` で動きを抑えます。データ更新用に指定した `fps` は有効です。非同期処理の完了時は signal を更新するか `redraw()` を呼びます。

独自ループでは初回を `mount(ui, setup, controls, frame)`、以降を `root.draw(frame)` で描画できます。次回の予約を受け取る場合は `frame` に `requestFrame` を含めてください。

`onInput` とコントロールのコールバックは同期関数です。Promise を返すと `TypeError` になります。非同期処理を開始する場合は `() => { void save().then(showSaved, showError); }` のように成功時と失敗時を処理してください。

`render` に `{ mouse: true, hover: true }` を渡すと、ボタンを押さずに動かしたときもセル座標が届きます（`kind: "move"`、`button: "none"`）。左ドラッグ中にボタンの押下を伴わない移動が届くと、すぐにドラッグを中止して移動先にホバーを送ります。それ以外は次の描画直前に最後のホバーだけを処理します。サイズ変更や別の入力があると保留中のホバーを破棄します。通常、キーやクリックはすぐに処理します。起動時やサイズ変更時は新しい画面を描画してからキーを処理し、古い座標のマウス入力は無視します。独自ループの `root.dispatch` は毎回すぐに処理します。

`render` に `measureCells: true` を渡すと、端末から応答があったときに `frame().cellPixels` で 1 セルのピクセル寸法 `{ width, height }` を取得できます。応答前やサイズ変更直後は値がないことがあります。

`{ mouse: true, mousePixels: "auto", images: "auto" }` を渡すと、対応する端末でマウスのピクセル座標と高解像度の画像出力を個別に利用できます。`event.x` と `event.y` は常にセル座標です。ピクセルモードが確認できた場合だけ `event.pixel` に画面左上を原点とする 0 始まりの `x`、`y` と `cellWidth`、`cellHeight` が入ります。画像の描画先はペインター内の `ui.measureImage(bounds)` で確認できます。

端末を使う `render` には `signal: controller.signal` を渡せます。`AbortController` の abort で終了を要求し、終了処理が完了するまで render を await します。開始時にすでに中止されていればマウントしません。貼り付け終了通知が欠けたときに、500 ms 以上入力が途切れた後の単独の Ctrl+C で終了するには `interruptPaste: true` を指定します。既定は false です。

## ダイアログの背後で進捗を表示する

端末の再描画よりも頻繁に進捗が届くことがあります。件数が変わるたびにシグナルを更新すると、次の描画まで **Esc** が効かない場合があります。これは切り替え先のダイアログを誤って閉じないためです。表示する件数だけが変わるなら、高さを固定したビューで最新値を読み、`redraw()` で再描画を依頼します。更新の合間にもダイアログを操作できます。

ここでは Node の `EventEmitter` である `feed` が、完了件数を `"progress"` イベントで通知します。セットアップで一度だけ `const status = progressLine(feed, redraw)` を呼び、`stack` の中で `modal` の前に `status` を置きます。描画関数の中でシグナルを読むと、その変更も追跡されます。

```js
import { onCleanup, view } from "tidal-kit-solid";

function progressLine(feed, redraw) {
  let done = 0;
  function update(n) { done = n; redraw(); }
  feed.on("progress", update);
  onCleanup(() => feed.off("progress", update));
  return view((ui, { x, y, width }) => {
    ui.text(x, y, String(done), { maxWidth: width });
  }, { height: 1 });
}
```

操作対象のジョブ、ボタンの有効状態、重ねる画面、配置は シグナル で管理します。切り替え先で同じ ID を使っていても、以前の画面に対する操作を無効にする必要があります。

## 連続入力と確定

画面の縮小でラベルが隠れても、背景が見えているボタンはフォーカスを保ちます。空白以外の文字が 1 文字以上収まるまで Enter、Space、クリックでは実行できません。Tab で次の部品に移動できます。無効な入力欄はボタンと同様に減光し、高コントラスト配色では斜体で示します。

入力欄ごとに同じエディターと ID を使い続けます。`onEdit` で絞り込み条件を更新し、`onSubmit` で Enter を押した時点の値を読み取ります。

```js
import { render, createSignal, column, text, view } from "tidal-kit-solid";
import { LineEditor } from "tidal-kit/line-editor";

await render(() => {
  const line = new LineEditor();
  const [query, setQuery] = createSignal("");
  const [submitted, submit] = createSignal("");
  return () => column({},
    view(line, { id: "query", height: 1,
      onEdit: () => setQuery(line.value), onSubmit: () => submit(line.value) }),
    text("絞り込み " + query()),
    text("確定 " + submitted()));
});
```

次の描画を待つ間も、同じ入力欄が表示されフォーカスを保っていれば、連続したキー入力や貼り付けを処理できます。入力拒否後は有効な編集で復帰するまで確定できません。`TextArea` でも `onEdit` を使えます。Enter は改行になります。

`onSubmit` を使うフォームで別のジョブに切り替えるときは、**名前が同じでも**新しいジョブの初期値を `line.value` に代入します。元に戻す操作の履歴が消え、新しい入力欄を描画するまで、以前の入力欄へのキー入力、貼り付け、Enter による確定を防げます。ツリーを組み立てるときに `jobId()` を読み、ジョブを選択したときに次の関数を呼びます。

```js
function selectJob(job) {
  line.value = job.name;
  setJobId(job.id);
}
```

独自の `onEvent` を使う入力欄や仮想リスト内の行では、再描画前の連続入力を抑止します。Tab やクリックなどで入力先が変わる可能性がある場合も同様です。 描画前に入力先を確認するためツリーを再評価することがあるので、ツリーを返す関数に副作用を持たせないでください。

## 自作のビューと画像付きセッション

`view(painter, options)` は、同期関数 `(ui, bounds) => void` または `draw(ui, bounds)` を持つオブジェクトをツリーに配置します。次の例は 100 列以上でプレビューを併記し、Ctrl+C で終了します。

```js
import { ImageDeck } from "tidal-kit/attachments";
import { SessionView } from "tidal-kit/session";
import { column, render, text, view } from "tidal-kit-solid";

const deck = await ImageDeck.create({ mode: "auto" });
try {
  deck.putRGB("1", 2, 1, Uint8Array.of(20, 100, 150, 30, 200, 180));
  await render(() => {
    const session = new SessionView(undefined, { deck });
    session.transcript.push({ text: "Preview ready", image: 1 });
    return () => column({}, text("Review"), view(session, { id: "log" }));
  }, { mouse: true, overlay: deck });
} finally {
  await deck.destroy();
}
```

- `handle(event)` を持つ painter は既定でフォーカス対象になり、一意の id が必要です。関数の場合は focusable と id を指定して onEvent で入力を受け取れます。onEvent が true を返すと handle や onActivate は呼びません。
- `bounds` の x・y は絶対セル座標です。width・height、focused・disabled、theme・style も取得できます。描画前に区画を消去します。ui は実画面のため、maxWidth などで自分の範囲に収めてください。描画内で読む signal も追跡します。外部データを直接書き換えた場合は setup で受け取った redraw で描画を予約します。
- `stack` の末尾に `modal` を置き、同じ階層のダイアログには一意で安定した ID を付けます。領域が縮むと位置指定したダイアログは内側に移動します。外側のクリックは背面に届きません。選択中のビューが Esc を処理しなければ `onDismiss` が呼ばれます。閉じると元の層の入力先に戻ります。
- `modal({ id: "menu", anchor: "file", width: 18, height: 4, dismissOnOutsidePress: true, onDismiss: close }, ...items)` で、先に配置した ID が `file` のボタンにメニューを付けます。ボタンが消えると背面への入力を遮ったまま非表示になるため、閉じる処理を用意してください。外側の左クリックはボタンを離すまで背面に届きません。
- 完全に隠れた部品は Tab やクリックの対象から外れます。無効な部品は背面へのクリックも遮ります。コントロールがある画面で追跡対象が変わると、次の描画までの入力を消費します。モーダルの開閉直後に続けて届いた Enter が別のボタンを実行することを防ぎます。

RGB24 の配列を signal で扱う場合は `view((ui, bounds) => ui.drawRGB(width, height, rgb(), bounds))` を返します。元画像の寸法は画素単位、表示領域はセル単位です。新しい配列を signal に渡すと再描画を予約します。

## ブラウザーで日本語を入力する

`setup` から画面 `ui` と `focus` を取得できます。Node の `render` でも、エディターを一度だけ作って終了処理で解放できます。終了処理は `onDispose(ui)` と画面の破棄より先に実行されます。

下書きごとに、入力欄、確定した本文を確認する読み取り専用欄、表示用のキャンバスを用意します。入力欄は変換中の文字だけを保持します。Tab で次の欄に移ると本文を読み上げたりコピーしたりできます。同じ内容のキャンバスは読み上げの対象から外します。

```html
<div role="group" aria-label="リリースノート">
  <label>入力欄 <textarea rows="1" autocomplete="off" spellcheck="false"></textarea></label>
  <label>現在の下書き <textarea rows="4" readonly dir="auto"></textarea></label>
  <canvas width="400" height="80" aria-hidden="true"></canvas>
</div>
```

作成済みの画面と上の要素を `attachDraft(ui, canvas, input, review)` に渡します。本文の確認欄を別に用意している場合は第 4 引数を省略できます。取り付け時に他のフォームからフォーカスを奪いません。Tab で入力欄に移るか、キャンバス上の下書きをクリックして入力します。

```ts
import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";
import type { Tidal } from "tidal-kit";
import { mount, onCleanup, view } from "tidal-kit-solid";

export function attachDraft(ui: Tidal, canvas: HTMLCanvasElement,
    input: HTMLTextAreaElement, review?: HTMLTextAreaElement) {
  if (review && (review === input || !review.readOnly)) throw new TypeError("Use a separate read-only draft");
  const screen = new CanvasRenderer(canvas.getContext("2d")!);
  let pending: number | undefined;
  function redraw() {
    pending ??= requestAnimationFrame(() => {
      pending = undefined;
      root.draw();
      screen.present(ui);
    });
  }
  const root = mount(ui, () => {
    const field = ui.textArea({ wrap: "word" });
    onCleanup(() => field.destroy());
    return () => view(field, { id: "draft",
      onEdit() { if (review) review.value = field.value; } });
  }, { redraw });
  let keyboard: (() => void) | undefined, pointer: (() => void) | undefined;
  function focusDraft(event: PointerEvent) {
    if (event.isPrimary && event.button === 0 && root.focus.capturedId === "draft" &&
        canvas.hasPointerCapture(event.pointerId)) input.focus({ preventScroll: true });
  }
  let disposed = false;
  function dispose() {
    if (disposed) return;
    disposed = true;
    canvas.removeEventListener("pointerdown", focusDraft);
    if (pending !== undefined) cancelAnimationFrame(pending);
    pending = undefined;
    keyboard?.();
    try { pointer?.(); }
    finally { root.dispose(); }
    if (pointer) input.blur(); // End an active composition before this element is reused.
  }
  try {
    screen.present(ui);
    keyboard = bindTextInput(input, root.focus, redraw);
    pointer = bindCanvasPointer(canvas, screen, root.focus, redraw);
    canvas.addEventListener("pointerdown", focusDraft);
    if (review) review.value = "";
    return dispose;
  } catch (error) {
    dispose();
    throw error;
  }
}
```

要素を再利用する前や `ui.destroy()` で画面を破棄する前に、`attachDraft` が返した関数を呼びます。変換中の入力は破棄され、最後に確定した本文は確認欄に残ります。ブラウザー用のバインディングはコントロールだけに入力を送ります。未処理のイベントを `onInput` にも渡す場合は、独自に変換したイベントを `root.dispatch(event)` で送ります。同じイベントの二重送信は避けてください。

## 端末を使わずに描画する

```js
import { Tidal } from "tidal-kit";
import { mount, createSignal, text } from "tidal-kit-solid";

const ui = await Tidal.create(40, 6);
const [value, set] = createSignal("A");
let root;
try {
  root = mount(ui, () => () => text(value()));
  const first = ui.render();
  set("B");
  root.draw();
  const diff = ui.render();
  console.log(first.length, diff.length);
} finally {
  root?.dispose();
  ui.destroy();
}
```

`mount(ui, setup, controls?)` は初回の描画まで行います。以降の描画は `root.draw(frame?)`、入力は `root.dispatch(event)` で駆動します。`controls.redraw` は次の描画を予約するコールバックです。`root.dispose()` は Solid の購読を解除します。Wasm の解放は呼び出し側で行ってください。

描画を記録するには、[本体とアダプターを同じチェックアウトから導入](#リポジトリから検証する)してください。v2.0.0 の本体には `ViewRecorder` がなく、本体だけを更新しても v2.0.0 のアダプターは `recorder` を無視します。

`tidal-kit` の `ViewRecorder` を使うと実際の描画を調べられます。`const recorder = new ViewRecorder()` を一度作り、`mount(ui, setup, { recorder })` または `render(setup, { recorder })` に渡します。再描画を省略した場合は直前の記録が残ります。`recorder.hit(x, y)` で入力先の添字、`recorder.records.find(r => r.focusSuspended)` で領域不足によりフォーカスが保留された部品を確認できます。ID は記録されるため、機密情報を含まない固定の名前を使ってください。

`root.dispose()` は Solid の後処理の前にドラッグを取り消します。スライダーは確定前の値に戻り、別のルートで再利用できます。呼び出し側の画面は消去しません。

## リポジトリから検証する

現在の API をアプリで使うには、`bindings/js` に `tidal.wasm` と `pixel.wasm` があることを確認し、リポジトリのルートから両パッケージを作ります。

```sh
cd bindings/solid
npm pack ../js --ignore-scripts
npm pack --ignore-scripts
```

生成した 2 つの tgz は SDK 同梱版と同名です。両方とも新しく作ったファイルをアプリのフォルダに置き、そこで[冒頭のインストール手順](#動かす)を実行します。

アダプター自体の検証は `bindings/solid` で実行します。

```sh
npm ci --ignore-scripts
npm test
npm run check
npm run demo
```
