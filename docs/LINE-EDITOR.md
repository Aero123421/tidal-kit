# 日本語を入力できる 1 行エディタ

`LineEditor` は Node.js 20 以降で使える入力欄です。検索、絞り込み、エージェントへの短い指示などに使えます。複数行の文書やファイルには [Zig のエディタ](EDITOR.md) があります。

## 入力欄を組み込む

次の例は入力を Enter で確定し、Esc で終了します。貼り付けが上限を超えたときは、前の文字列と選択範囲が残ります。

```js
import { runApp } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const field = new LineEditor({ maxBytes: 4096 });
let query = "";
await runApp({
  mouse: true,
  focus: true,
  draw(ui, frame) {
    ui.clear();
    field.draw(ui, {
      x: 0, y: 0, width: ui.width,
      focused: frame.focused, placeholder: "ログを検索",
    });
    if (ui.height > 1) {
      const message = field.lastError ? "入力できませんでした" : "検索語　" + query;
      ui.text(0, 1, message);
    }
  },
  onEvent(e, { stop }) {
    if (field.handle(e)) return;
    if (e.type === "key" && e.code === "enter") query = field.value;
    if (e.type === "key" && e.code === "escape") stop();
  },
});
```

複数の入力欄がある場合は、ホストがフォーカスを管理し、操作対象の欄にイベントを渡します。`draw` の `focused: false` はカーソルを隠します。ポインター操作には最後に描画した行と列の範囲を使います。

| 操作 | 動作 |
| --- | --- |
| ← / → | 1 書記素ずつ移動。範囲選択中はその左右端へ移動 |
| Ctrl または Alt ＋ ← / → | 単語単位の移動 |
| Home / End | 行頭・行末へ移動 |
| Shift ＋ 移動 | 選択を延長・短縮 |
| Ctrl+A | 行全体を選択 |
| Backspace / Delete | 選択範囲または前後の 1 書記素を削除。Ctrl や Alt を併用すると単語単位で削除 |
| Ctrl+W | 選択範囲または前の単語を削除 |
| Ctrl+Z / Ctrl+Y | 取り消し・やり直し。Ctrl+Shift+Z もやり直し |
| 左クリック・ドラッグ | カーソル移動と範囲選択。Shift ＋ 左クリックで選択の起点を維持 |

端末が通知する修飾キーには違いがあります。Ctrl+C は `runApp` の既定で終了します。Enter、Tab、Esc などの処理はアプリで決められます。

ポインターを押したあとに文字列が横にスクロールしても、同じ位置で離せば選択範囲は変わりません。入力欄の位置や幅が変わった場合やフォーカスを失った場合はドラッグが終わります。領域に直接 `field.draw(region)` する場合は、その領域を原点とする座標を渡してください。`region.draw(view(field, { id: "search" }), { focus })` として `focus.dispatch(event)` に渡すと、画面座標からの変換を任せられます。

## 値、文字位置と制限

- `value` に代入するとカーソルが末尾に移り、選択範囲と履歴がリセットされます。不正な値の代入は例外になります。`insert(text)` は選択範囲を置き換え、成否を返します。空文字列で選択範囲を削除できます。
- `anchor` は選択の起点、`cursor` は現在位置、`selectedText` は選択中の元の文字列です。`select(anchor, cursor)` には JavaScript の UTF-16 オフセットを渡します。`select(i)` で 1 点に移動します。書記素の途中や範囲外の位置では例外になります。
- `Intl.Segmenter` を使い、結合濁点、半角カナの濁点、絵文字の連結をまとめて移動・削除します。列数には `ui.measure` の値を使います。元の文字列の正規化は行いません。端末への表示には [Zig 側の文字描画の上限](UNICODE.md) があります。日本語 IME から確定した文字を受け取る設計です。変換途中の候補表示や、OS 側の変換ウィンドウの位置は管理しません。
- `maxBytes` は UTF-8 で 1〜65,536 B、既定 8,192 B です。履歴は既定 64 件、最大で `historyLimit`（0〜256）と `floor(1 MiB / maxBytes)` の小さい方です。履歴には文字列と選択状態を保持します。これは履歴の論理容量で、JS の使用メモリには実行環境の管理領域などが加わります。0 で無効化できます。`clearHistory()` は現在の文字列を残して履歴への参照を解除します。
- `handle(e)` の戻り値はイベントを消費したかどうかです。編集エラーは `lastError` で確認します。値は正常時の `null`、上限超過の `too_long`、端末入力側で切り詰めた貼り付けの `truncated`、制御文字の `control`、不正なサロゲートの `unicode` です。貼り付けは改行とタブを空白に置き換えます。途中までしか届かなかった貼り付けは全体を拒否します。
- 表示色は `fg`、`bg`、`selectionFg`、`selectionBg`、`cursorFg`、`cursorBg`、`placeholderFg` で指定します。カーソルは既定で反転表示です。フィールドの幅や位置を変えるときは、ホストで古い領域を消してから描き直します。

## コピー先を明示する

`copyText` は呼び出し元が指定した関数に平文を渡します。手動のコピー操作にだけ結び付けてください。アプリがクリップボード書き込み機能を用意できる場合に使えます。

```js
import { copyText, osc52 } from "tidal-kit/line-editor";

export async function copySelection(field, hostWriteText) {
  const text = field.selectedText;
  if (text) await copyText(text, hostWriteText);
}

export function encodeSelection(field) {
  const text = field.selectedText;
  return text ? osc52(text) : undefined;
}
```

`osc52(text)` は OSC 52 に対応した端末向けのバイト列を返します。送信は行いません。アプリが専有する出力処理で、ほかの端末命令の途中に割り込まないよう送信します。SSH 接続先で利用すると、手元の端末のクリップボードが更新される場合があります。端末設定によって拒否されることもあります。

どちらの API も 1〜16,384 B の UTF-8 テキストのみを受け付け、タブと改行（CR、LF）以外の C0、DEL、C1 制御文字と不正なサロゲートを拒否します。クリップボードの読み取りや外部コマンドの起動は行いません。

[TypeScript 定義](../bindings/js/line-editor.d.ts) と [回帰テスト](../bindings/js/line-editor.test.js) も参照してください。
