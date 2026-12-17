# Tidal Kit React

[English](README.md) · 日本語

npm から導入する場合は `npm install tidal-kit@2.1.0 tidal-kit-react@2.1.0 react@19.2.3` を実行します。

[GitHub の v2.1.0 リリース](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0)からフル SDK の ZIP を取得し、`dist/npm/` 内のファイルを使って導入してください。

React 19.2 用のオプションパッケージです。React の state や effect を使って端末画面を組み立てます。React が更新したツリーを Tidal Kit に渡し、Zig 製 Wasm が ANSI 差分を生成します。React を使わないアプリにはこの依存関係は不要です。

## 体験する

対話可能な端末と Node.js 20 以上が必要です。v2.1.0 のデモは、SDK の `dist/npm/` から下記の 2 ファイルをアプリのフォルダにコピーし、そこで実行します。依存パッケージは npm キャッシュまたはレジストリから取得します。

```sh
npm install --ignore-scripts react@19.2.3 ./tidal-kit-2.1.0.tgz ./tidal-kit-react-2.1.0.tgz
node node_modules/tidal-kit-react/demo.mjs
```

ソースからデモを試す場合は、リポジトリのルートで次を実行します。

```sh
cd bindings/react
npm ci --ignore-scripts
npm run demo
```

デモは仮想的な 100 万件のレコードを開きます。画面に表示する行だけをその場で生成します。上下キーやホイールで移動、行をクリックして選択、Home / End で先頭・末尾、Space で動きの切り替え、q または Ctrl+C で終了します。48 列 × 14 行以上を推奨します。

```sh
npm run build:example
node .verify/counter.js
```

こちらは [counter.tsx](counter.tsx) の例です。音量を模したメーターを左右キーで調整します。システムの音量には触れません。

## 他のアプリに組み込む

本体の peer 範囲は `tidal-kit@^2.0.0` です。現在の API を使う場合は、`bindings/js` に `tidal.wasm` と `pixel.wasm` があることを確認し、リポジトリのルートから両パッケージを作ります。

```sh
cd bindings/react
npm pack ../js --ignore-scripts
npm pack --ignore-scripts
```

生成した 2 つの tgz は SDK 同梱版と同名です。両方とも新しく作ったファイルを ESM アプリのフォルダに置き、そこで次を実行します。

```sh
npm install --ignore-scripts react@19.2.3 ./tidal-kit-2.1.0.tgz ./tidal-kit-react-2.1.0.tgz
npm install --ignore-scripts --save-dev typescript@5.9.3 @types/react@19.2.8
```

package.json の type は module、TypeScript の jsx は react-jsx、module は NodeNext を指定します。以下を .tsx に保存し、TypeScript でコンパイルして Node.js から実行できます。

```tsx
import { useState } from "react";
import { App, Box, Button, Row, Text, Spinner, useApp } from "tidal-kit-react";

function Panel() {
  const [count, setCount] = useState(0);
  const { stop } = useApp();
  return (
    <Box padding={1} gap={1}>
      <Row gap={1} height={1}>
        <Spinner variant="wave" fg={0x69e1e5} />
        <Text gradient={[0x69e1e5, 0xbe94ff]}>TIDAL</Text>
        <Text>カウント {count}</Text>
      </Row>
      <Row height={1} gap={2}>
        <Button id="add" onActivate={() => setCount(n => n + 1)}>加算</Button>
        <Button id="exit" onActivate={stop}>閉じる</Button>
      </Row>
    </Box>
  );
}

await App.render(<Panel />, { mouse: true, focus: true });
```

## API

| 用途 | 使い方 |
| --- | --- |
| 端末を開く | `render(element, options)` または `App.render`。終了まで待てる Promise を返します。 |
| 配置 | `Box` は枠付きの縦配置、`Column` は縦、`Row` は横。固定寸法、flex、wrap、gap、padding などを指定します。`Spacer` は空きを埋めます。 |
| 分割と重ね合わせ | `Grid` に columns や minColumnWidth を指定します。`Stack` 内に `Modal` を置くと手前のダイアログにフォーカスを限定できます。 |
| 単行テキスト | `Text` に文字や数値を渡します。gradient は 2〜256 色の 0xRRGGBB 配列。文字色は fg、背景は bg、装飾は attrs に Attr.bold などを指定します。 |
| ボタン | `Button` に重複しない id と onActivate を指定します。Tab / Shift+Tab で移動、Enter / Space で確定します。クリックには mouse オプションが必要です。 |
| 進捗と動き | `Progress` の value は 0〜1 です。`Spinner` は dots、wave、ascii の 3 種、interval はミリ秒です。active が false なら停止します。 |
| 仮想リスト | `VirtualList` は itemCount、start、rows、renderItem(index) を受け取ります。1 項目は 1 行です。表示位置をアプリ側で管理します。 |
| 入力 | `useInput(callback, enabled?)` はキー・マウス・フォーカス・貼り付けを区別します。`useKey` はキーだけを受け取ります。選択中のボタンやダイアログが処理したイベントは届きません。 |
| 画面情報 | `useSize()` が width と height を返します。`useFrame(enabled?)` は time、delta を秒で、focused を真偽値で返します。 |
| 制御 | `useApp()` で `ui`、`focus`、`stop`、`redraw` を取得します。 |

自動描画は fps を省略すると 自動更新の useFrame または動作中の Spinner の購読中だけ最大 24 fps を目標にします。fps に 0 を設定するとイベント駆動になります。明示できる上限は 240 です。端末からのフォーカス通知を受け取る場合は focus を有効にします。

短いアニメーションでは `useFrame("manual")` を使うと、周期タイマーを起動せずに時刻を読めます。たとえば起動後の 0.5 秒間だけ進捗バーを動かすには、描画中に `useLayoutEffect` で次のフレームを予約します。

```tsx
import { useLayoutEffect } from "react";
import { Progress, useFrame } from "tidal-kit-react";

function Intro() {
  const frame = useFrame("manual");
  const value = frame.reducedMotion ? 1 : Math.min(1, frame.time * 2);
  useLayoutEffect(() => {
    if (value < 1) frame.requestFrame(30);
  }, [frame, value]);
  return <Progress value={value} />;
}
```

設定だけを読むには `useReducedMotion()` を使います。`reducedMotion: true` または Node の環境変数 `TIDAL_REDUCED_MOTION=1`、`REDUCE_MOTION=1` で動きを抑えると、`Spinner` は静止して自動更新を解除します。通常の `useFrame()` や明示した周期更新は継続します。`frame.requestFrame(fps)` は既定 60（1〜240）で、描画後やフォーカス喪失時、動きを抑える設定では `false` を返します。非同期処理の完了時は `useApp().redraw` で更新します。

独自ループでは `root.render(element, frame)` や `root.draw(frame)` に現在のフレームを渡します。単発の予約を受け取るには `requestFrame` を含めてください。描画後の `root.clockActive` が真の間だけ定期描画が必要です。停止中も再描画の通知を受け取ってください。

`useKey`、`useInput` とコントロールのコールバックは同期関数です。Promise を返すと `TypeError` になります。非同期処理を開始する場合は `() => { void save().then(showSaved, showError); }` のように成功時と失敗時を処理してください。

`render` に `{ mouse: true, hover: true }` を渡すと、ボタンを押さずに動かしたときもセル座標が届きます（`kind: "move"`、`button: "none"`）。左ドラッグ中にボタンの押下を伴わない移動が届くと、すぐにドラッグを中止して移動先にホバーを送ります。それ以外は次の描画直前に最後のホバーだけを処理します。サイズ変更や別の入力があると保留中のホバーを破棄します。通常、キーやクリックはすぐに処理します。起動時やサイズ変更時は新しい画面を描画してからキーを処理し、古い座標のマウス入力は無視します。独自ループの `root.dispatch` は毎回すぐに処理します。

`App.render` に `measureCells: true` を渡すと、端末から応答があったときに `useFrame().cellPixels` で 1 セルのピクセル寸法 `{ width, height }` を取得できます。応答前やサイズ変更直後は値がないことがあります。 アニメーションが不要な場合は `fps: 0` も指定します。

`{ mouse: true, mousePixels: "auto", images: "auto" }` を渡すと、対応する端末でマウスのピクセル座標と高解像度の画像出力を個別に利用できます。`event.x` と `event.y` は常にセル座標です。ピクセルモードが確認できた場合だけ `event.pixel` に画面左上を原点とする 0 始まりの `x`、`y` と `cellWidth`、`cellHeight` が入ります。画像の描画先はペインター内の `ui.measureImage(bounds)` で確認できます。

端末を使う `render` には `signal: controller.signal` を渡せます。`AbortController` の abort で終了を要求し、終了処理が完了するまで render を await します。開始時にすでに中止されていればマウントしません。貼り付け終了通知が欠けたときに、500 ms 以上入力が途切れた後の単独の Ctrl+C で終了するには `interruptPaste: true` を指定します。既定は false です。

## ダイアログの背後で進捗を表示する

端末の再描画よりも頻繁に進捗が届くことがあります。件数が変わるたびに React の state を更新すると、次の描画まで **Esc** が効かない場合があります。これは切り替え先のダイアログを誤って閉じないためです。表示する件数だけが変わるなら、高さを固定したビューで最新値を読み、`redraw()` で再描画を依頼します。更新の合間にもダイアログを操作できます。

ここでは Node の `EventEmitter` である `feed` が、完了件数を `"progress"` イベントで通知します。`Stack` の中で `Modal` の前に `<ProgressLine feed={feed} />` を置きます。

```jsx
import { useLayoutEffect, useRef } from "react";
import { useApp, View } from "tidal-kit-react";

function ProgressLine({ feed }) {
  const done = useRef(0);
  const { redraw } = useApp();
  useLayoutEffect(() => {
    function update(n) { done.current = n; redraw(); }
    feed.on("progress", update);
    return () => { feed.off("progress", update); };
  }, [feed, redraw]);

  return <View height={1} painter={(ui, { x, y, width }) => {
    ui.text(x, y, String(done.current), { maxWidth: width });
  }} />;
}
```

操作対象のジョブ、ボタンの有効状態、重ねる画面、配置は React の state で管理します。切り替え先で同じ ID を使っていても、以前の画面に対する操作を無効にする必要があります。

## 連続入力と確定

画面の縮小でラベルが隠れても、背景が見えているボタンはフォーカスを保ちます。空白以外の文字が 1 文字以上収まるまで Enter、Space、クリックでは実行できません。Tab で次の部品に移動できます。無効な入力欄はボタンと同様に減光し、高コントラスト配色では斜体で示します。

入力欄ごとに同じエディターと ID を使い続けます。`onEdit` で絞り込み条件を更新し、`onSubmit` で Enter を押した時点の値を読み取ります。

```tsx
import { useState } from "react";
import { App, Column, Text, View } from "tidal-kit-react";
import { LineEditor } from "tidal-kit/line-editor";

function Search() {
  const [line] = useState(() => new LineEditor());
  const [query, setQuery] = useState("");
  const [submitted, submit] = useState("");
  return <Column>
    <View id="query" painter={line} height={1}
      onEdit={() => setQuery(line.value)} onSubmit={() => submit(line.value)} />
    <Text>絞り込み {query}</Text>
    <Text>確定 {submitted}</Text>
  </Column>;
}
await App.render(<Search />);
```

次の描画を待つ間も、同じ入力欄が表示されフォーカスを保っていれば、連続したキー入力や貼り付けを処理できます。入力拒否後は有効な編集で復帰するまで確定できません。`TextArea` でも `onEdit` を使えます。Enter は改行になります。

`onSubmit` を使うフォームで別のジョブに切り替えるときは、**名前が同じでも**新しいジョブの初期値を `line.value` に代入します。元に戻す操作の履歴が消え、新しい入力欄を描画するまで、以前の入力欄へのキー入力、貼り付け、Enter による確定を防げます。React の `useLayoutEffect` を使ってジョブの切り替え時に読み込みます。進捗の件数は依存配列に含めません。

```tsx
useLayoutEffect(() => {
  line.value = job.name;
}, [line, job.id, job.name]);
```

独自の `onEvent` を使う入力欄や仮想リスト内の行では、再描画前の連続入力を抑止します。Tab やクリックなどで入力先が変わる可能性がある場合も同様です。

## 自作のビューと画像付きセッション

RGB24 の配列がある場合は `<View painter={(ui, bounds) => ui.drawRGB(width, height, rgb, bounds)} />` で描画できます。元画像の寸法は画素単位、表示領域はセル単位です。モノクロ画面では文字の濃淡で表示します。

`View` の painter に同期関数 `(ui, bounds) => void` または `draw(ui, bounds)` を持つオブジェクトを渡します。次の例は `SessionView` の上下移動や検索をそのまま使えます。100 列以上でプレビューを併記します。Ctrl+C で終了します。

```tsx
import { ImageDeck } from "tidal-kit/attachments";
import { SessionView } from "tidal-kit/session";
import { App, Column, Text, View } from "tidal-kit-react";

const deck = await ImageDeck.create({ mode: "auto" });
try {
  deck.putRGB("1", 2, 1, Uint8Array.of(20, 100, 150, 30, 200, 180));
  const session = new SessionView(undefined, { deck });
  session.transcript.push({ text: "Preview ready", image: 1 });
  await App.render(
    <Column>
      <Text>Review</Text>
      <View id="log" painter={session} />
    </Column>,
    { mouse: true, overlay: deck },
  );
} finally {
  await deck.destroy();
}
```

- `handle(event)` を持つ painter は既定でフォーカス対象になり、一意の id が必要です。関数の場合は focusable と id を指定して onEvent で入力を受け取れます。onEvent が true を返すと handle や onActivate は呼びません。
- `bounds` に絶対セル座標の x・y、width・height、focused・disabled、theme・style が入ります。描画前にこの区画を消去します。ui は実画面のため、maxWidth などで自分の範囲に収めてください。コントローラーはレンダー間で保持し、外部データ更新後に `useApp().redraw` で描画を予約します。呼び出し側で購読や画像を解放します。
- `Stack` の末尾に `Modal` を置き、同じ階層のダイアログには一意で安定した ID を付けます。領域が縮むと位置指定したダイアログは内側に移動します。外側のクリックは背面に届きません。選択中のビューが Esc を処理しなければ `onDismiss` が呼ばれます。閉じると元の層の入力先に戻ります。
- `<Modal id="menu" anchor="file" width={18} height={4} dismissOnOutsidePress onDismiss={close}>` で、先に配置した ID が `file` のボタンにメニューを付けます。ボタンが消えると背面への入力を遮ったまま非表示になるため、閉じる処理を用意してください。外側の左クリックはボタンを離すまで背面に届きません。
- 完全に隠れた部品は Tab やクリックの対象から外れます。無効な部品は背面へのクリックも遮ります。コントロールがある画面で React が変更をコミットすると、次の描画までの入力を消費します。モーダルの開閉直後に続けて届いた Enter が別のボタンを実行することを防ぎます。

## ブラウザーで日本語を入力する

`useApp()` から画面 `ui` と `focus` を取得できます。Node の `render` でも、エディターを一度だけ作って終了処理で解放できます。終了処理は `onDispose(ui)` と画面の破棄より先に実行されます。

下書きごとに、入力欄、確定した本文を確認する読み取り専用欄、表示用のキャンバスを用意します。入力欄は変換中の文字だけを保持します。Tab で次の欄に移ると本文を読み上げたりコピーしたりできます。同じ内容のキャンバスは読み上げの対象から外します。

```html
<div role="group" aria-label="リリースノート">
  <label>入力欄 <textarea rows="1" autocomplete="off" spellcheck="false"></textarea></label>
  <label>現在の下書き <textarea rows="4" readonly dir="auto"></textarea></label>
  <canvas width="400" height="80" aria-hidden="true"></canvas>
</div>
```

作成済みの画面と上の要素を `attachDraft(ui, canvas, input, review)` に渡します。本文の確認欄を別に用意している場合は第 4 引数を省略できます。取り付け時に他のフォームからフォーカスを奪いません。Tab で入力欄に移るか、キャンバス上の下書きをクリックして入力します。

```tsx
import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";
import { useLayoutEffect, useState } from "react";
import type { TextArea, Tidal } from "tidal-kit";
import { View, createRoot, useApp } from "tidal-kit-react";

function Draft({ review }: { review: HTMLTextAreaElement | undefined }) {
  const { ui } = useApp();
  const [field, setField] = useState<TextArea | null>(null);
  useLayoutEffect(() => {
    const editor = ui.textArea({ wrap: "word" });
    setField(editor);
    return () => editor.destroy();
  }, [ui]);
  return field && <View id="draft" painter={field}
    onEdit={() => { if (review) review.value = field.value; }} />;
}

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
  const root = createRoot(ui, { redraw });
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
    finally { root.unmount(); }
    if (pointer) input.blur(); // End an active composition before this element is reused.
  }
  try {
    root.render(<Draft review={review} />);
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

要素を再利用する前や `ui.destroy()` で画面を破棄する前に、`attachDraft` が返した関数を呼びます。変換中の入力は破棄され、最後に確定した本文は確認欄に残ります。ブラウザー用のバインディングはコントロールだけに入力を送ります。未処理のイベントを `useInput` にも渡す場合は、独自に変換したイベントを `root.dispatch(event)` で送ります。同じイベントの二重送信は避けてください。

## ヘッドレスで確かめる

```tsx
import { Tidal } from "tidal-kit";
import { Text, createRoot } from "tidal-kit-react";

const ui = await Tidal.create(60, 12);
const root = createRoot(ui);
try {
  root.render(<Text>こんにちは</Text>);
  const first = ui.render();
  root.draw({ time: 1, delta: 0.1 });
  console.assert(first.length > 0 && ui.render().length === 0);
} finally {
  root.unmount();
  ui.destroy();
}
```

独自ループからは `root.dispatch(event)`、`root.draw(frame)`、`ui.render()` の順で呼びます。別の画面サイズを使う場合は ui.resize の後に root.draw を実行します。非同期の state 更新は createRoot の第 2 引数の redraw コールバックで次の描画を予約できます。画面は呼び出し側が所有し、root.unmount 後に ui.destroy が必要です。

描画を記録するには、[本体とアダプターを同じチェックアウトから導入](#他のアプリに組み込む)してください。v2.0.0 の本体には `ViewRecorder` がなく、本体だけを更新しても v2.0.0 のアダプターは `recorder` を無視します。

`tidal-kit` の `ViewRecorder` を使うと実際の描画を調べられます。`const recorder = new ViewRecorder()` を一度作り、`createRoot(ui, { recorder })` または `render(element, { recorder })` に渡します。再描画を省略した場合は直前の記録が残ります。`recorder.hit(x, y)` で入力先の添字、`recorder.records.find(r => r.focusSuspended)` で領域不足によりフォーカスが保留された部品を確認できます。ID は記録されるため、機密情報を含まない固定の名前を使ってください。

`root.unmount()` はコンポーネントの後処理の前にドラッグを取り消します。スライダーは確定前の値に戻り、別のルートで再利用できます。呼び出し側の画面は消去しません。

## 対応範囲と確認方法

- Node.js 24、React 19.2.3、react-reconciler 0.33.0、TypeScript 5.9.3 で確認しました。React の peer 範囲は 19.2.x に限定しています。
- React DOM、HTML タグ、入れ子の Text、ブラウザ上での端末セッションには対応していません。グラデーションは Intl.Segmenter で分割するため、複雑な結合文字はフォントや端末により列幅がずれることがあります。
- マウント時にエラーが起きた場合は例外を親に返します。端末を使っている間は console.log で同じ画面に直接書き込まないでください。
- ソースディレクトリで `npm test`、`npm run check` を実行します。POSIX では任意で `python3 test-session.py` を使い、実際の疑似端末でキー入力・リサイズ・復帰を確認できます。
