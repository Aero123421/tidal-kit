# エージェントの進行を一画面で追う

Node.js 20 以降で ZIP の `tidal-kit` ディレクトリから実行します。例の会話とテスト結果はサンプルです。外部モデルへの接続や API キーは必要ありません。

提案ごとに許可または拒否を送信元に返すには、[ストリーミング中の提案を確認する例](APPROVALS.ja.md)を使います。

```sh
node examples/session.mjs
node examples/session.mjs --dark
```

[ブラウザ版](../TidalSession.html) は単独で開けます。端末版と同じ Transcript、SessionView、Zig/Wasm を用い、会話欄にはレンダラーの ANSI 差分を描きます。原稿欄はブラウザで埋め込み元画像を表示します。端末プロトコルの再現試験には使いません。「再生」で履歴が流れます。途中で項目を選ぶと追従を停止し、「末尾」で再開します。ブラウザ版は同梱のサンプル専用です。

## 自分のプログラムに組み込む

```sh
node bindings/js/cli.js init my-session --session
cd my-session
npm install --offline --ignore-scripts --no-audit --no-fund
npm start
```

現在のパッケージを新しいディレクトリにコピーするため、npm レジストリへの接続は不要です。文字だけの場合、画像モジュールや画像ワーカーを読み込みません。既存プロジェクトには `npm install /path/to/tidal-kit/dist/npm/tidal-kit-2.1.0.tgz` で導入できます。

```js
import { runApp } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";

const history = new Transcript({maxEntries: 1000, maxBytes: 2 * 1024 * 1024});
const view = new SessionView(history, {
  title: "Review",
  onSubmit(text) { history.push({agent: "Me", kind: "note", text}); },
});
history.push({id:"build", kind:"tool", title:"zig build test", state:"running"});
history.push({id:"build", delta:"All tests passed", state:"done"});
history.push({agent:"Editor", kind:"diff", text:"@@ -3 +3 @@\n-old\n+new"});
await runApp({
  mouse: true, focus: true, interruptPaste: true, maxRedrawFps: 30,
  draw(ui) { view.draw(ui); },
  onEvent(e, controls) {
    if (!view.handle(e) && e.type === "key" && (e.code === "escape" || e.text === "q"))
      controls.stop();
  },
});
```

コールバックは同期実行です。非同期の受信処理では `history.push(update)` のあとに直近の `draw(ui, frame)` で受け取った `frame.redraw()` を呼びます。[CLI の実装](../bindings/js/session-starter.js) はログ追従、描画予約、コピー出力の直列化、後片付けを含む実例です。

## 既存エージェントのログを読む

```sh
node bindings/js/cli.js session --events run.jsonl desktop.png mobile.png
```

UTF-8 の JSON を 1 行ずつ、行末に LF を付けて追記します。画像が不要なら PNG 指定を省略します。画像ファイルは書き終えてから対応する行を送ります。たとえば次の 6 行で、メッセージが 1 件、折りたたんだツール結果が 1 件、差分が 1 件、画像付きの確認記録が 1 件残ります。

```jsonl
{"agent":"Editor","id":"r1","state":"running","text":"モバイルの"}
{"id":"r1","delta":"配置を確認します。","state":"done"}
{"agent":"Browser","id":"b1","kind":"tool","title":"Desktop","state":"running","image":1}
{"id":"b1","text":"1280 × 820","state":"done"}
{"agent":"Editor","kind":"diff","title":"gallery.css","text":"@@ -14 +14 @@\n-width: 960px;\n+max-width: 960px;"}
{"agent":"Browser","title":"Mobile","image":2,"text":"390 × 790"}
```

| フィールド | 意味 |
| --- | --- |
| `id` | 省略時は追加。指定時は同じ ID の項目を元の位置で更新。最大 128 UTF-16 コード単位 |
| `kind` | `message`、`tool`、`diff`、`note`。新規の既定は `message` |
| `state` | `waiting`、`running`、`done`、`error`。新規の既定は `done`。ツールのエラーは初期状態で詳細を表示 |
| `agent` / `title` | 見出しの表示名と補足。UTF-8 で最大 128 B と 512 B |
| `text` / `delta` | 本文全体の置換または追記。`delta` には `id` が必要。両方の同時指定は不可 |
| `image` | 起動時に指定した PNG の順番。1 始まりで最大 12。`null` は個別の参照を解除 |
| `imageSHA256` | 撮影した PNG の SHA-256。任意。`image` と同じ行に 16 進数 64 桁で指定 |

同一 ID の更新では省いた値を保持します。ID が履歴から消えたあとに届いた差分は、新しい項目になります。画像の番号やハッシュが不正な場合、CLI は画像参照を外し、有効な本文と状態を取り込みます。

## 並行処理と長いログ

`Live` は最後に内容や状態が変わった項目を表示します。たとえば、会話の途中に 9 件のツールが追加され、最初の回答に最終結果が届くと、表示は `Live 1 / 10` に戻ります。番号は作成順です。`history.latest` は最終更新項目、`history.at(-1)` は最後に追加した項目です。空の追記など、内容が変わらない通知では移動しません。

`Read` では選択項目の `seq` を固定します。読み返し中に更新があると上部に `Updated` が出ます。End で追従を再開できます。履歴から選択項目が消えると、次の描画で残っている最古の項目に移ります。

既定の保持量は 4,096 件、UTF-8 の合計 4 MiB、本文は 1 件 64 KiB です。合計には表示名、見出し、ID、画像キーを含みます。画像と JavaScript の管理領域は別です。

- `delta` では上限に収まる最新の本文を残します。先頭から UTF-8 の文字単位で削り、同時に届いた終了状態を反映します。古い項目を除いても合計上限に収まらないときも同じ扱いです。省略量は `entry.omittedBytes` に累積し、見出しに `truncated` と表示します。たとえば 65,532 B の ASCII 本文に 9 B の失敗通知を足すと、先頭の 5 B を省略し、末尾の失敗通知と `error` が残ります。
- `text` で本文全体を置換すると省略量がリセットされます。上限を超える置換、メタデータだけでも収まらない更新、1 回 256 KiB を超える `delta` は例外になります。履歴は変更されません。
- 折り返し後に 4,096 行を超える項目でも、保持中の本文は末尾まで読み返せます。たとえば、1 件のツール出力の 5,001 行目にエラーがある場合は End で最新の出力の末尾に戻り、Page Up で前のページを確認できます。長い項目は行の開始位置を索引に記録し、表示するページの周辺だけに書式を付けます。書式付きの行のキャッシュは最大 64 件、1 件 4,096 行、合計 8,192 行です。

CLI は初回とログの切り替え時に、末尾 4 MiB 以内の完全な行から読みます。1 回に新しく読むのは最大 64 KiB です。UTF-8 の文字や CRLF が分かれて届いても、LF まで待ちます。不正な行や 128 KiB を超える行は読み飛ばし、件数を表示します。

**実行ごとに別のログを作ってください。** 同じパスを監視し続ける場合は、別ファイルに書いてから名前を変更して置き換えます。切り替えを検知すると、`tidal session` は履歴と画像への参照を消して読み直します。`tidal review` の活動欄には、切り替え前の項目も残ります。

v2.0.0 は inode の変化と読み取り位置より短くなったファイルを検知します。同じファイルを空にして次の確認までに書き直すと、古い結果が残ることがあります。このチェックアウトでは、長さが同じでも読み取り位置の直前の最大 1 KiB を照合し、違いがあれば読み直します。長い未完の行は、LF が届いた時点で保持していた前半も照合してから結合します。照合範囲が変わらない過去の編集は検知できないことがあります。

## 端末での操作

| 操作 | 動作 |
| --- | --- |
| ↑ ↓、J K、ホイール、クリック | 履歴の項目を選択。追従を一時停止 |
| Enter、スペース、見出しの三角 | 選択中の詳細を開閉 |
| Page Up / Page Down | 長い項目の前後のページへ。端まで来たら隣の項目へ |
| Home / End | 最古の保持項目へ移動 / 最後に更新された項目へ追従 |
| /、Enter、N、P | 検索、確定、次の一致、前の一致。日本語の折り返しに対応 |
| Shift + ↑↓、ドラッグ | 履歴を項目単位で範囲選択 |
| Y | `--clipboard` を付けた場合だけ OSC 52 のコピーを要求 |
| `:`、Enter | 一時メモ。CLI では外部送信もファイルへの保存もしない |
| I / Z / R | 画像欄の表示、拡大表示、選択中の PNG の再読み込みを試行 |
| T / Esc / Q | 配色切り替え、入力や選択の解除、終了。入力中の Q は文字として入力 |

検索は表示名、見出し、保持中の本文を対象にします。N と P は同じ項目内でも一致するたびに移動します。`L6 C3` は改行で区切った 6 行目の 3 番目からの一致です。位置は NFC 正規化と小文字化のあとの UTF-16 コード単位で、1 から数えます。画面外の一致にも移動でき、端末の幅が変わると一致位置に合わせて表示し直します。1 つの書記素が表示幅に収まらない場合は、その書記素を `…` で示し、検索時に `Match omitted` と位置を表示します。検索で一時的に開いた項目は、別の項目に移るか Esc で検索を解除すると元の開閉状態に戻ります。`Transcript.find()` は従来どおり項目のインデックスを返します。

Y は直近の描画時の選択を対象にします。次の描画前に別の項目が届いても、選択が有効なら表示していた項目をコピーします。選択項目の置換や削除、未描画の選択変更、範囲選択中の履歴更新があるとコピーを見送ります。コピーには折りたたみ部分を含む保持中の本文を使い、上限は区切り込みで 16 KiB です。`view.selection()` は呼び出した時点の選択を返します。`view.draw()` と実際の出力を別々に管理するホストでは、出力完了まで操作の受付を保留できます。`SessionView` 単体では端末側の表示完了を検知できません。

## 撮影時点の画像とライブ表示

最小 34 列 × 9 行です。100 列未満では画像欄を自動的に隠し、Z で表示できます。選択中の項目に画像がなく、追従中の場合には、直近の画像に `Recent` と付けて表示します。

- `--events` では明示的な `image` ごとに撮影 ID を割り当てます。別の撮影で同じ番号を使っても古い ID の画像は置き換えません。読み込み中は `Capture pending`、画像が失われたときは `Capture expired` と表示します。ハッシュが分かっていれば、R で同じ内容の PNG を再読み込みできます。パスの上書き前に読み込めなかった画像は復元できないため、記録用には生成側で原本を保存し、`imageSHA256` を付けてください。
- `--max-fps N` で再描画を毎秒 1〜240 回に制限します。既定値は 120 です。操作や更新がなければ再描画しません。低速回線では `--max-fps 30 --preview-max 480x360` のように更新回数と転送量を抑えられます。[測定条件と結果](SESSION-PERFORMANCE.md) を参照してください。
- `--live-images` を加えると、過去の項目でも同じ番号の最新画像を表示します。同じ番号を更新中は見出しを `Updating` に変え、読み込み済みの画像を残します。更新に失敗した場合は画像を消して理由を表示します。監視用のモードで、`imageSHA256` の照合は行いません。サンプルもこの方式です。

組み込み時は `SessionView` の `deck` と `runApp` の `overlay` に同じ `ImageDeck` を渡し、終了時に `await deck.destroy()` を呼びます。`image: 1` だけなら ID `"1"` のライブ表示です。[CaptureStore](CAPTURES.md) の `reserve()` が返す `image` と `imageKey` を一緒に履歴に渡すと、後者が描画用 ID になります。`imageKey` はホストが発行し、CLI は JSONL の同名の値を無視します。`imageStatus(slot, key)` が空でない文字列を返す間は画像の代わりにその文言を出します。`view.setImage(slot, key)` で代替画像を指定できます。再読み込みの前には `view.imageCurrent` で、選択した版と画像参照が直近の描画から変わっていないことを確認できます。

`--cells` は文字セルで近似します。`--kitty` は対応端末で使います。`--sixel 10x20` は SIXEL 対応端末でセルが 10 × 20 ピクセルの場合の例です。端末のセル寸法に合わせます。`--snapshot` は画像プロトコルやクリップボードを使わずに 140 × 36 の ANSI を 1 回出力します。

[画像表示の選択](ATTACHMENTS.md) · [Markdown と diff](MARKDOWN.md) · [日本語の入力とコピー](LINE-EDITOR.md) · [型定義](../bindings/js/session.d.ts)
