# エージェントの出力を受信中に表示する

`tidal-kit/markdown` は Markdown と unified diff を 1 行ずつ色分けする ESM モジュールです。記号やリンク先も文字列として残すため、コードの変更箇所と原文を同じ位置で確認できます。描画用 Wasm を読み込まずに使えます。Zig のアプリからは [richtext](RICHTEXT.md) も利用できます。

## ストリームを受け取る

```js
import { MarkdownStream } from "tidal-kit/markdown";

const reply = new MarkdownStream({ maxLines: 1024, maxBytes: 1 << 20 });
reply.push("# 変更点\n- **日本");
reply.push("語**の表示を修正\r");
reply.push("\n~~~diff\n@@ -8 +8 @@\n-old\n+new");
console.log(reply.pending.newLine); // 8
reply.end("\n~~~");
console.log(reply.at(-1).complete); // true
```

`push` は文字列または UTF-8 の `Uint8Array` を受け取ります。Node.js の `Buffer` も使えます。UTF-8 の途中、JavaScript のサロゲートペアの途中や CRLF の途中で分割されても、後続の断片とつなげます。LF、CRLF、単独の CR を改行として扱います。改行を含まない断片だけでは行を確定しません。

途中の行は `pending` または `at(-1)` で取得できます。未完の文字は続きが届くまで表示を待ちます。読み出してもコードブロックや差分の行番号は進みません。`end()` で最後の行を確定し、不完全な文字を置換します。改行直後に終わった場合は余分な空行を追加しません。`push` と `end` の返り値は今回確定した行数です。新しいメッセージでは `reset()` するか別のインスタンスを使います。

## 表示範囲だけ描く

次の関数は `runApp` の `draw(ui)` から呼び出せます。受信処理で `reply.push(chunk)` した後、アプリの `redraw()` を呼びます。表示中の文字列をアプリから直接端末に書き出すと、描画エンジンの差分と食い違うため、ここでは `ui.text` を通します。

```js
const ink = {
  heading: 0x8ec3fd, strong: 0xffffff, code: 0xf2ce89,
  added: 0x96dcad, removed: 0xffaca0, hunk: 0xa8b9dd,
};

function drawReply(ui, reply) {
  const bg = 0x171917;
  ui.clear(bg);
  const start = Math.max(0, reply.length - ui.height);
  for (let i = start; i < reply.length; i++) {
    let x = 0;
    for (const span of reply.at(i).spans) {
      if (x >= ui.width) break;
      const n = ui.text(x, i - start, span.text, {
        fg: ink[span.kind] ?? 0xe3e3dc, bg, maxWidth: ui.width - x,
      });
      x += n;
      if (n === 0 || x + 1 === ui.width && n < ui.measure(span.text)) break;
    }
  }
}
```

`length` には確定前の末尾も含まれます。`at(i)` は保持中の先頭を 0 として、負数なら末尾から数えます。`lines` は全件のスナップショットを配列にするので、スクロール中は `at` を使うと毎回の配列作成を省けます。履歴を固定する場合は、行の絶対位置 `row.index` から `reply.droppedLines` を引き、負のときは既に履歴外として扱います。

## 既存の履歴に色を付ける

自前で会話履歴を管理するアプリでは `formatLine(line, state, mode)` を直接使えます。メッセージの先頭では `undefined`、次の行では直前の戻り値の `state` を渡します。`state` と `spans` は読み取り専用です。編集途中の末尾を再描画するときは、その行の直前の状態からやり直します。

```js
import { formatLine } from "tidal-kit/markdown";

let state;
for (const line of ["@@ -19 +20 @@", "-before", "+after"]) {
  const result = formatLine(line, state, "diff");
  state = result.state;
  console.log(result.oldLine, result.newLine, result.spans);
}
```

| モード | 区間の種類 |
| --- | --- |
| `markdown`（既定） | `text`、`heading`、`list`、`quote`、`strong`、`emphasis`、`link`、`code`、`fence`、`meta` |
| `diff` または Markdown 内の `diff`・`patch` コードブロック | `file`、`hunk`、`context`、`added`、`removed`、`meta` |
| `text` | `text` |

`@@ -19 +20 @@` などの範囲指定を読み取れると、削除行に `oldLine`、追加行に `newLine`、共通行に両方の番号が入ります。先頭が `+++` や `---` でも、変更範囲の行数が残っているときはソース本体として扱えます。複数親の結合差分や、パッチの妥当性の検証・適用は扱いません。

## 制限とメモリ

| 設定 | 既定値 | 指定可能な範囲 |
| --- | ---: | --- |
| `maxLines` | 1,024 | 1〜100,000 行 |
| `maxBytes` | 4 MiB | 1 B〜64 MiB |
| `maxLineBytes` | 16 KiB と `maxBytes` の小さい方 | 1 B〜1 MiB、かつ `maxBytes` 以下 |

- 行数とバイト数のどちらかを超えると、古い行から除外します。確定行は毎回解析し直さず、先頭が消えてもコードブロックや差分の状態は継続します。`committed` は確定した総行数、`droppedLines` は除外した行数です。
- `maxLineBytes` を超えた部分は改行まで読み捨て、末尾に `…` を置きます。`row.truncated` はその行の状態、`truncatedLines` は切り詰めた確定行の総数です。長い行の後半に含まれる構文は反映されません。
- `retainedBytes` は改行を除いた保持中の入力バイト数です。行バッファ、解析結果、UTF-16 文字列、アプリが保持する過去のスナップショットや未確定の上位サロゲートなどは別のメモリを使います。
- 単独の `formatLine` の入力は最大 1,048,576 UTF-16 コード単位です。行内の装飾は 1 段、先読みは 2,048 コード単位以内、1 行最大 128 区間で、上限以降は通常の文字列として残します。CommonMark の全規則や表の組版は扱いません。
- 制御文字は置換し、タブは空白 1 個として表示します。HTML の実行や外部リンクの自動表示は行いません。原文をバイト単位で保存する場合は受信側で別途保存してください。

[TypeScript の定義](../bindings/js/markdown.d.ts) · [回帰テスト](../bindings/js/markdown.test.js)
