# JS・React・Solid で自作の部品を使う

`view(painter, options)` は、ツリー内の 1 区画をアプリの描画関数に渡します。行や列の中にグラフ、エディター、画像付きのセッションを配置できます。React では `<View painter={painter} />`、Solid では同じ `view` を使います。

## 最小の例

以下を ESM アプリの `main.mjs` に保存し、`node main.mjs` で起動します。上下キーとホイールで値を変更し、Tab で終了ボタンに移動できます。Ctrl+C でも終了できます。

```js
import { Focus, button, column, runApp, view } from "tidal-kit";

const focus = new Focus();
let level = 4;
const meter = {
  draw(ui, b) {
    const fg = b.focused ? b.theme.accent : b.style.fg;
    ui.text(b.x, b.y, `Level ${level} / 10`, { ...b.style, fg, maxWidth: b.width });
    if (b.height > 1)
      ui.progress(b.x, b.y + 1, b.width, level / 10, { fg, bg: b.style.bg });
  },
  handle(e) {
    const key = e.type === "key" && !e.ctrl && !e.alt ? e.code
      : e.type === "mouse" && e.kind === "press" ? e.button : "";
    if (key === "up" || key === "wheel_up") level = Math.min(10, level + 1);
    else if (key === "down" || key === "wheel_down") level = Math.max(0, level - 1);
    else return false;
    return true;
  },
};

await runApp({
  mouse: true,
  draw(ui, { stop }) {
    ui.draw(column({ padding: 1, gap: 1 },
      view(meter, { id: "meter", height: 2 }),
      button("Exit", { id: "exit", onActivate: stop }),
    ), { focus });
  },
  onEvent(e, { stop }) {
    if (!focus.dispatch(e) && e.type === "key" && e.text === "q") stop();
  },
});
```

## 描画の契約

- `painter` は同期関数 `(ui, bounds) => void` または `draw(ui, bounds)` を持つオブジェクトです。オブジェクトでは `this` を保持します。子要素は持ちません。幅・高さを指定しない場合は空き領域をほかの flex 要素と分け合います。
- `bounds.x` と `bounds.y` は画面左上を 0 とする絶対セル座標です。`width`、`height` は親と画面に収まる正の値です。`theme` は配色、`style` は継承と個別指定を反映した fg・bg・attrs、`focused` は部品のフォーカス、`disabled` は親を含めた無効状態です。型は `Painter`、`ViewController`、`ViewBounds` を各パッケージから取得できます。
- 描画直前に区画内を背景色で塗ります。サイズ 0 の部品や `ui.inspect()` では painter を呼びません。重ね合わせでは奥から順に描画します。
- `ui` はアプリの実画面です。信頼できる関数を渡し、区画内だけに描画してください。範囲外の書き込みを強制的に止める機能はありません。文字の `maxWidth`、画像の `cols` と `rows` を指定します。画面全体の clear・resize・render・destroy はホストに任せます。
- タイマーや非同期読み込みは描画の外で管理し、完了時に `redraw()` を呼びます。コントローラーと購読の寿命はアプリが管理します。React では effect の後始末、Solid では `onCleanup`、JS では `finally` などで解放します。

## 入力先と重ね合わせ

1. JS ではツリーごとに同じ `Focus` を保持し、`ui.draw(tree, { focus })` のあとに `focus.dispatch(event)` を使います。両アダプターでは自動です。`handle` を持つオブジェクトは既定でフォーカス対象になるため一意な `id` が必要です。表示専用にするには `focusable: false`、関数に入力を渡すには `focusable: true` と `id`、`onEvent` を指定します。
2. Tab / Shift+Tab とモーダルの Esc は先に処理します。続いて対象の `onEvent(e)`、`painter.handle(e)`、左クリック・Enter・Space の `onActivate()` の順です。前のハンドラーが `true` を返すとそこで終了します。マウス座標は絶対位置です。ドラッグ中も現在のポインター位置で判定します。
3. 同じツリーの上に重なる無効な部品は、子孫も含めて入力を遮ります。完全に覆われた部品は Tab、直接の `focus(id)`、キー操作の対象から外れます。一部が見える部品には露出した位置でクリックでき、キーでも操作できます。何も描かない配置用の行や列は透明です。パネル・ビュー・背景色を指定した領域は全面を覆います。
4. 背面を操作できないようにするには、`stack` の最後に `modal` を置きます。最前面のダイアログ内でフォーカスが循環し、閉じたあとで元の ID に戻ります。ダイアログの外側のクリックと未処理キーも消費します。
5. JS で操作対象を入れ替えたら `focus.invalidate()` を呼び、次の描画を予約します。コントロールのあるツリーでは、再描画までの入力を消費して新しい操作先への振り替えを防ぎます。React のコミットと Solid の追跡対象の変更では自動です。イベントは再送されません。権限や承認を扱うアプリは、実行時にも対象 ID と内容の版を照合してください。描画は端末側の表示完了を保証しません。

## セッションと画像

`SessionView` はそのまま渡せます。下の例は 100 列以上で画像を併記し、狭い端末では Z で画像を切り替えられます。表示領域には最低 34 列 × 9 行が必要です。

```js
import { Focus, column, runApp, text, view } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";
import { SessionView } from "tidal-kit/session";

const deck = await ImageDeck.create({ mode: "auto" });
try {
  deck.putRGB("1", 2, 1, Uint8Array.of(42, 142, 196, 249, 178, 105));
  const session = new SessionView(undefined, { deck });
  session.transcript.push({ text: "Preview ready", image: 1 });
  const focus = new Focus();
  await runApp({
    mouse: true,
    overlay: deck,
    draw(ui) {
      ui.draw(column({}, text("Preview"), view(session, { id: "log" })), { focus });
    },
    onEvent(e, { stop }) {
      if (!focus.dispatch(e) && e.type === "key" && e.text === "q") stop();
    },
  });
} finally {
  await deck.destroy();
}
```

画像だけなら `view((ui, b) => deck.draw(ui, "1", { x: b.x, y: b.y, cols: b.width, rows: b.height }))` を使えます。Kitty と SIXEL の画像領域には別の部品を重ねず、ダイアログと交差するフレームでは画像を配置しないか、セル表示を使います。

React と Solid でも `render` に `{ overlay: deck }` を渡すと、端末への出力順と終了処理を管理します。手動で出力する場合はフレームごとに `deck.begin()` → 初回のマウントまたは `root.draw()` → `deck.prepare(ui)` → `ui.render()` の出力 → `await deck.present(write)` の順に進めます。ビューがあるフレームは状態が変わらなくても painter を呼びます。終了時は `await deck.close(write)`、ルートの破棄、画面とデッキの解放を行ってください。

[React の例](../bindings/react/README.md) ・ [Solid の例](../bindings/solid/README.md) ・ [Session](SESSION.md) ・ [画像](ATTACHMENTS.md)
