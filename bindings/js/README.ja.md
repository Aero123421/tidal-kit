# Tidal Kit · JavaScript / TypeScript

[English](README.md) · 日本語 · [目的別の作例](#目的別の作例) · [API の型定義](index.d.ts)

[GitHub の v2.0.0 リリース](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0)からフル SDK の ZIP を取得し、`dist/npm/` 内のファイルを使って導入してください。

Zig 製の描画エンジンを WebAssembly で呼び出す ESM パッケージです。実行時の npm 依存はありません。画面の配置をツリーで記述して、グラフや文字を座標で重ねられます。Node の画面管理と入力処理は `runApp` に任せることも、`Tidal` を直接組み込むこともできます。

## プロジェクトにインストールする

Node.js 20 以降を使います。完全版 SDK の `dist/npm/` から `tidal-kit-2.0.0.tgz` をアプリのフォルダにコピーし、そのフォルダで次のコマンドを実行します。

```sh
npm install --offline --ignore-scripts --no-audit --no-fund ./tidal-kit-2.0.0.tgz
npx --no-install tidal doctor
```

`doctor` は端末の状態や Wasm の動作を JSON で報告します。対話端末では `npx --no-install tidal demo` で波形のデモも試せます。終了は **q** です。

## 目的別の作例

- **アプリを作る**　[JavaScript のカウンター](#node-で対話アプリを作る)・[ファイルビューアー](#オフラインでアプリを作る)・[TypeScript のカラーピッカー](#typescript-でカラーピッカーを作る)
- **CLI に組み込む**　[入力欄](#既存の-typescript-cli-に入力欄を追加する)・[複数行のメモ](#複数行のメモを編集する)・[選択結果をパイプに渡す](#標準出力に選択結果だけを返す)
- **操作を設定する**　[キーとマウスのイベント](#node-で対話アプリを作る)・[独自のキー操作](#モーダルとフォーカス)・[ダイアログを重ねる](#ヘルプを閉じて元のボタンに戻る)
- **画面を検証する**　[端末なしで入力とリサイズを試す](#端末なしで入力とリサイズを試す)・[狭い画面に対応する](#画面が狭くても編集欄を残す)・[SVG に保存する](#画面を-svg-に保存する)
- **画面を描く**　[一覧と詳細](#一覧と詳細を画面幅に合わせる)・[配色](#配色を切り替える)・[グラフ](#不規則な間隔の測定値を描く)・[RGB 画像](#rgb-画像を文字画面に描く)

カウンターと自動生成したカラーピッカーは **v2.0.0** でも動きます。`focusedInput`、`hintBar`、`hintGuide` などを使う場合は、**現在のチェックアウト**から JavaScript、型定義、Wasm をまとめて導入します。パスを手元のソースの場所に置き換えて、アプリのフォルダで実行してください。

```sh
npm install --offline --ignore-scripts /path/to/tidal-kit/bindings/js
```

## TypeScript でカラーピッカーを作る

SDK をインストールしたプロジェクトで次のコマンドを実行します。初期化時に外部からのダウンロードは行いません。

```sh
npx --no-install tidal new ts palette
cd palette
npm test
npm start
```

**blue** と入力して色を絞り込み、**↓** と **Enter** で Ice blue を選ぶと、端末を復元してから `#96e4ff` を出力します。色見本をクリックしても行を選べます。検索欄のフォーカスは保たれます。**Esc** で取り消します。`node run.mjs > color.txt` で結果だけを保存できます。色や入力処理は `main.mts` を編集してください。`run.mjs` は対話実行と `TestScreen` による絞り込み、サイズ変更、選択、差分のテストを切り替えます。

新しいレイアウトを試すには、`tidal new` の**前に**[現在のチェックアウトを導入](#目的別の作例)してください。作成時にひな形がプロジェクトにコピーされます。24 列 × 4 行でも選択位置が分かります。**blue** と入力して **↓** を押すと `1/2` が `2/2` に変わります。**x** を追加すると操作案内が **Edit filter** に変わり、候補が見つかるまで Enter で確定できません。明るい背景を試すには `run.mjs` の `createPicker` に第 2 引数として `"paper"` を渡します。指定した色は見本だけに使うため、白や黒を追加しても名前と 16 進値を読めます。

Node 22.18 以降と 24 では標準の型除去機能を利用します。Node 20 または型除去を無効にした環境では、プロジェクトまたは `PATH` 上の TypeScript 5.5 以上の `tsc` でビルドして `dist/main.mjs` を実行します。オフラインで作業する前にコンパイラーを用意してください。npm キャッシュにあれば、`npm install --offline --save-dev --ignore-scripts typescript@5.9.3` で追加できます。

コンパイラーがあれば `npm run typecheck` で厳密な型検査、`npm run build` で JavaScript の出力ができます。SDK 同梱の型定義を使うため、別の型パッケージは不要です。

## 既存の TypeScript CLI に入力欄を追加する

`focusedInput` を使うため、Node.js 20 以降でアプリのフォルダから現在のチェックアウトを指定します。次の例は `query.mts` として保存します。TypeScript と Node の型定義は開発時だけ使います。

```sh
npm install --offline --ignore-scripts /path/to/tidal-kit/bindings/js
npm install --save-dev typescript@5.9 @types/node@22
```

```ts
import assert from "node:assert/strict";
import { runApp, type AppOptions } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { TestScreen } from "tidal-kit/testing";

const line = new LineEditor();
const useStderr = process.argv.includes("--stderr");
let result: string | undefined;
const app: AppOptions = {
  terminal: useStderr ? "stderr" : "stdio",
  focusedInput: true,
  draw(ui) {
    ui.clear();
    line.draw(ui, { placeholder: "検索語を入力" });
    if (!line.canSubmit) ui.text(0, 1, "入力できません。修正または Esc");
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "enter") {
      if (!line.canSubmit) return;
      result = line.value;
      stop();
    } else if (event.type === "key" && event.code === "escape") {
      stop();
    } else {
      line.handle(event);
    }
  },
};

if (process.argv.includes("--check")) {
  const screen = await TestScreen.create({ ...app, width: 24, height: 3 });
  try {
    await screen.render();
    screen.dispatch({ type: "focus", focused: false });
    screen.press("enter");
    assert.equal(screen.stopped, false);
    screen.dispatch({ type: "focus", focused: true });
    screen.paste("検索語");
    screen.paste("partial", true);
    screen.press("end");
    screen.press("enter");
    assert.equal(screen.stopped, false);
    assert.equal(result, undefined);
    screen.press("backspace");
    assert.equal((await screen.render()).rows[0]?.trimEnd(), "検索");
    assert.equal(screen.cellAt(0, 0)?.text, "検");
    assert.equal(screen.cellAt(1, 0)?.width, 0);
    assert.deepEqual(screen.textCursor, { x: 4, y: 0 });
    screen.press("enter");
    assert.equal(result, "検索");
    assert.ok(screen.stopped);
  } finally {
    await screen.close();
  }
} else if (process.stdin.isTTY && (useStderr ? process.stderr : process.stdout).isTTY && !process.stdin.readableEncoding) {
  await runApp(app);
  if (result !== undefined) console.log(result);
} else {
  console.error("対話端末が必要です。自動テストには --check を使えます。");
  process.exitCode = 2;
}
```

```sh
npx --no-install tsc query.mts --strict --module NodeNext --target ES2022 --lib ES2022 --types node
node query.mjs --check
node query.mjs
node query.mjs --stderr > result.txt
```

`--check` は端末を開かず、同じ描画と入力処理を CI で確認します。対話時は Enter で確定、Esc でキャンセルします。既存の CLI では `readline` などが標準入力を読み始める前に呼び出し、結果の出力は `await runApp(app)` の後に行います。パイプやリダイレクトを使う場合は最後の分岐を既存の非対話処理に置き換えます。

Enter で確定する前に `line.canSubmit` を確認します。編集が拒否された場合や貼り付けが途中で切れた場合は、カーソルを移動したり選択範囲を変更したりしても `false` のままです。編集、取り消し、やり直し、または `value` への代入に成功すると、再び確定できます。

### 端末なしで入力とリサイズを試す

[入力欄のテスト](#既存の-typescript-cli-に入力欄を追加する)で `screen.press("backspace")` の直後に `screen.resize(12, 2)` を追加し、再コンパイルして `node query.mjs --check` を実行します。次の `await screen.render()` で画面が狭くなっても `検索` が表示され、カーソルの位置は `x: 4` のままです。幅に応じて表示が変わる一覧のテストは、[カラーピッカー](#typescript-でカラーピッカーを作る)の `run.mjs` にあります。

現在のチェックアウトでは、デコード済みのイベントは `press`、`paste`、`dispatch` で渡せます。`runApp` と同じ VT デコーダを試すには、端末から 1 回で読み取るバイト列ごとに `screen.feed(bytes)` を呼びます。`Uint8Array` または Node の `Buffer` を受け取り、完成したイベントを同期的に渡します。

```js
await screen.render(); // フォーカスとクリック対象を決める
screen.feed(Buffer.from("\x1b["));
screen.feed(Buffer.from("D")); // 2 回に分かれた左矢印キー
screen.feed(Uint8Array.of(27));
screen.timeout(); // 描画時刻を進めずに単独の Esc を確定
```

タイマーは動きません。サイズ変更後は再描画してからクリックします。左ボタンの押下が破棄されると、再描画まで Enter を受け付けません。解放が後から届いた場合も、同じ読み取り内の Enter を無視します。インライン表示ではマウス入力を無視します。括弧付き貼り付けの上限は `maxPasteBytes`（既定 65,536、範囲 0〜1,048,576 バイト）です。`paste(text, truncated)` を直接呼ぶ場合は、途中で切れたかどうかを自分で指定します。

## 標準入力を読まずに進捗を表示する

次の例を `progress.mjs` に保存し、`node progress.mjs` で実行します。進捗は標準エラー出力に送り、標準出力はデータ用に空けておきます。`ui.renderLive()` は独立した `Uint8Array` を返します。ストリームへの書き込みや端末モードの変更は行いません。

```js
import { once } from "node:events";
import { setTimeout as pause } from "node:timers/promises";
import { Tidal } from "tidal-kit";

const out = process.stderr;
const plain = !out.isTTY || process.env.TERM === "dumb" ||
  !(out.columns >= 21 && out.rows >= 2);
const ui = await Tidal.create(20, 2);
async function send(action, text = "") {
  const bytes = ui.renderLive(action, { plain, text });
  if (bytes.length && !out.write(bytes)) await once(out, "drain");
}
try {
  for (let step = 1; step <= 3; step++) {
    ui.text(0, 0, `Build ${step}/3`);
    ui.progress(0, 1, ui.width, step / 3);
    await send(step === 3 ? "finish" : "update");
    if (step === 1) await send("log", "Checked inputs");
    if (step < 3) await pause(150);
  }
} finally {
  ui.destroy();
}
```

VT 対応端末では空行の先頭から始め、その下を描画用に空けておきます。高さは端末の行数以内に収め、自動折り返しを避けるために右端を 1 列以上空けます。出力は同じストリームへ順番に書き込んでください。途中までしか書き込めなかった場合は、新しい行の先頭に移り、`ui.invalidate()` を呼んでから再描画します。

- `"update"`（既定）は変化した部分だけを描きます。`"log"` は進捗表示の上に 1 行追加してから進捗を描き直します。空でない `text`（UTF-8 で最大 1 MiB）を渡せるのはログだけです。改行を含む制御文字は置き換えます。
- `"finish"` は最終画面を残して次の空行に進み、`"clear"` は進捗表示を消します。描画方法を切り替える前にどちらかを出力してください。
- パイプや VT 非対応の端末では `plain: true` を指定します。ログと最終画面だけを各行末に LF を付けて出力し、画面の各行の末尾の空白を取り除きます。端末用の差分には影響しません。独自ビルドの Wasm では先に `ui.supportsLive` を確認してください。

## 複数行のメモを編集する

`draft.submission()` を使うため、[現在のチェックアウトを導入](#目的別の作例)します。次の例を `note.mjs` に保存します。標準入力と標準エラー出力が端末につながった POSIX シェルで `node note.mjs > note.txt` を実行します。Enter で改行し、Shift+矢印で範囲を選び、Ctrl+Z で取り消し、Ctrl+Y でやり直します。Ctrl+D で端末を復元した後にメモを標準出力へ書き出します。Esc ではメモを出力せずに終了します。シェルは起動前に出力先を開くため、新しいファイル名を指定してください。

```js
import { runApp } from "tidal-kit";

let draft, result;
await runApp({
  terminal: "stderr", mouse: true, focusedInput: true,
  draw(ui, frame) {
    draft ??= ui.textArea({ maxBytes: 65536, wrap: "word" });
    ui.clear();
    const y = ui.height > 1 ? 1 : 0;
    if (y) ui.text(0, 0, !draft.canSubmit ? "Input rejected · edit or Esc" : "Ctrl+D save · Esc cancel");
    const height = draft.heightForWidth(ui.width, ui.height - y);
    draft.draw(ui, { y, height, focused: frame.focused });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") return stop();
    if (event.type === "key" && event.ctrl && event.text === "d") {
      const text = draft.submission();
      if (text !== null) {
        result = text;
        stop();
      }
      return;
    }
    draft.handle(event);
  },
});
if (result !== undefined) process.stdout.write(result);
```

エディターは画面ごとに一度だけ作ります。画面を破棄すると自動で解放されます。先に取り除く場合は `draft.destroy()` を呼びます。レイアウトに組み込むには `view(draft, { id: "body" })` を配置し、入力を `focus.dispatch(event)` に渡します。この場合 Tab でフォーカスが移動します。直接入力を渡す場合は Tab でタブ文字を挿入します。領域内に描画してもマウスの座標は画面左上を基準とするセル単位です。

このメモ欄は入力に合わせて画面の下端まで広がります。`draft.heightForWidth(width, maxRows)` は表示位置を動かさず、指定した幅（0～8,192 セル）で編集に必要な表示行数を返します。上限を省くと全行を数え、幅か上限が 0 なら 0 を返します。幅がある場合、空のメモにも 1 行、末尾が行幅ぴったりならカーソル用にさらに 1 行が必要です。

`draft.wrap` に `"word"` を指定すると半角空白やタブの直後を優先し、`"glyph"` では書記素クラスタの境界で折り返します。日本語と英語が混じる文章には `"prose"` が使えます。どのモードでも空白、タブ、元の改行を保持します。タブ位置は表示行の先頭から 4 セルごとです。幅に収まらないクラスタは `…` と表示します。既定の `null` では横スクロールします。`value` を代入しても折り返し設定は変わりません。設定を切り替えると選択範囲、履歴、リビジョンを保ったままドラッグを終了します。マウス操作の前に再描画してください。上下矢印と Page Up・Page Down は表示行、Home・End と `state`、`moveTo` は元の論理行を基準にします。

- 矢印、Shift での選択、Backspace、Delete は Unicode 17 の拡張書記素クラスタ単位です。たとえば `क्षि` や結合記号が 5 個付いた文字は Backspace 1 回で削除できます。CRLF も一度に移動、削除します。
- `draft.state` の `row` と `column` は 0 起点の行と端末のセル列、`lineCount` は総行数です。選択範囲の `selectionStart` と `selectionEnd` は UTF-8 のバイト位置で、終端を含みません。選択した文字列は `draft.selectedText` で取得できます。
- `draft.find("海")` は選択範囲の後ろから文字列を検索し、末尾で一度だけ先頭に戻ります。`{ backward: true, ignoreCase: true, wrap: false }` を渡すと、Unicode の単純ケースフォールドで大文字と小文字を区別せず、先頭まで逆方向に検索できます。一致すると拡張書記素クラスタや CRLF を分割せずに選択し、進行中のドラッグや端末からの貼り付けを取り消して `true` を返します。空文字列や一致なしの場合は選択を維持し、`false` を返します。不正な Unicode や UTF-8 で 512 バイトを超える検索語では例外を投げます。
- `draft.selectBytes(start, end)` は UTF-8 のバイト位置で範囲を指定し、書記素クラスタ全体に広げます。`draft.moveTo(row, column)` は行とセル列で移動し、タブや複数セルにまたがるクラスタの途中なら左端に合わせます。
- `draft.value` に代入すると履歴を消し、カーソルを末尾に移します。`draft.insert(text)` は選択範囲を置き換えるか、カーソル位置に挿入します。どちらも不正な入力では例外を投げます。タブ、LF、CRLF を含むプレーンテキストを使えます。UTF-8 の上限は既定で 65,536 バイト、1～1,048,576 バイトで指定できます。
- `handle` の戻り値は `"ignored"`、`"moved"`、`"edited"`、`"rejected"` のいずれかです。貼り付けは 1 イベントとして渡します。単独の CR は改行になります。途中で切れた貼り付け、上限超過、不正な入力では内容と選択範囲を維持します。

保存ボタンでは `draft.submission()` を呼びます。`view(draft, …)` 経由でも、入力が拒否されると再描画を待たずに `null` を返します。空文字列は保存できます。下書きの自動保存にはいつでも `draft.value` を使えます。

JavaScript では貼り付けをまとめて受け取るため、`draft.submissionState` は `"ready"` または `"rejected"` です。入力拒否後はカーソル移動や Tab でフォーカスを移しても `draft.canSubmit` は `false` のままです。編集、取り消し、やり直し、または `value` への代入に成功すると再び保存できます。利用者が現在の内容を確認してそのまま使うと決めた場合は、`draft.acknowledgeRejection()` で拒否状態を解除できます。解除したときだけ `true` を返し、編集や保存は行いません。

未保存の変更は `draft.modified` で確認できます。取り消しとやり直しで、元の `bigint` 型のリビジョンに戻ります。リビジョンはそのエディター内でのみ有効です。`value` に代入すると保存済みの新しい文書になり、以前のリビジョンは無効になります。

端末からの貼り付け中に同じ入力欄を別の作業に使う場合は、切り替える前に `draft.cancelPaste()` を呼びます。受信中の貼り付けだけを破棄し、本文、選択範囲、取り消し履歴を維持します。次の貼り付けは通常どおり使えます。

非同期保存は一件ずつ実行します。`draft.canSubmit` を確認してから `const { revision, value } = draft` で両方を同時に取得します。書き込みに成功したら、同じエディターが開いている間に `draft.markSaved(revision)` を呼びます。無効なリビジョンでは `false` を返します。書き込み中に加えた変更は未保存のまま残ります。引数なしの `draft.markSaved()` は現在の内容を同期的に保存した場合に使います。

## 直前の出力を残してファイルを選ぶ

次のコードを `choose.mjs` に保存し、ファイルのあるディレクトリで `node choose.mjs *.csv` を実行します。文字入力で絞り込み、↑↓ と Enter で 1 件を選びます。標準出力にはファイル名を JSON 文字列で返します。Esc で取り消すと出力はありません。画面の描画と復元には標準エラー出力を使います。

```js
import { runApp } from "tidal-kit";

const files = process.argv.slice(2);
let picker, choice;
if (files.length) await runApp({
  terminal: "stderr",
  focusedInput: true,
  inlineRows: process.platform === "win32" ? 0 : 4,
  draw(ui) {
    picker ??= ui.picker(files);
    picker.draw(ui);
  },
  onEvent(event, { stop }) {
    const result = picker.handle(event);
    if (result.type === "cancelled") stop();
    if (result.type === "chosen") {
      choice = files[result.index];
      stop();
    }
  },
});
if (choice !== undefined) console.log(JSON.stringify(choice));
```

Linux と macOS では、空行の先頭から下を描画用に空けておきます。`inlineRows` は端末の高さを上限として 1〜8192 行を指定できます。終了時に先頭行から画面下端までを消去します。マウスや画像の重ね描きは使えません。`images: "auto"` はセル描画になります。Windows では `0`（既定値）で全画面にします。

アプリ側で端末を管理する場合は、自動折り返しを無効にしてプロンプトの先頭行で `ui.renderInline()` を呼びます。各フレームを最後まで出力すると、カーソルは先頭行に戻ります。ログは別の出力先に送り、終了時には端末の設定を復元してください。書き込みが途中で止まった場合は、カーソルを先頭行に戻し、`ui.invalidate()` を呼んでから再試行します。

## 標準出力に選択結果だけを返す

`terminal: "stderr"` を指定すると、キーボード入力には標準入力、描画と画面復元には標準エラー出力を使います。両方とも端末に接続してください。次の例を `pick.mjs` として保存します。UTF-8 ファイルの空行以外を一覧にし、文字を入力して絞り込みます。↑↓ で移動、Enter で確定、Esc で取り消します。

```js
import { readFileSync } from "node:fs";
import { column, FilterIndex, Focus, runApp, text, view, virtualList, Viewport } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const source = process.argv[2] === "--pipe" ? 3 : process.argv[2];
if (!source) throw new Error("Pass a file path or --pipe");
const lines = readFileSync(source, "utf8").split(/\r?\n/).filter(Boolean);
const list = new Viewport(), query = new LineEditor({ maxBytes: 512 });
const index = await FilterIndex.create(lines);
const hits = new Uint32Array(index.length);
const focus = new Focus();
let count, result;
function refresh() {
  count = index.filterInto(query.value, hits);
  list.fit(count, list.rows);
  list.select(0);
}

try {
  refresh();
  if (lines.length) await runApp({
    terminal: "stderr", mouse: true, focusedInput: true,
    draw(ui) {
      const rows = query.canSubmit ? count : 0;
      ui.draw(column({},
        view(query, { id: "query", height: 1, onEdit: refresh }),
        virtualList({ id: "results", pointer: true, count: rows, viewport: list }, (i, active) =>
          text((active ? "› " : "  ") + lines[hits[i]], { fg: active ? 0x51e3c2 : 0xbbc7da })),
      ), { focus });
      if (!rows && ui.height > 1) ui.text(0, 1, query.canSubmit ? "No matches" : "Input rejected");
    },
    onEvent(event, { stop }) {
      if (event.type === "key" && event.code === "escape") return stop();
      if (focus.dispatch(event) || event.type !== "key") return;
      if (event.code === "enter") {
        const i = list.activationIndex;
        if (query.canSubmit && i !== null) {
          result = lines[hits[i]];
          stop();
        }
      } else list.handle(event);
    },
  });
} finally { index.destroy(); }
if (result !== undefined) console.log(result);
```

```sh
printf 'Lagoon\nIce blue\nCoral\n' > colors.txt
node pick.mjs colors.txt > choice.txt
cat colors.txt | node pick.mjs --pipe 3<&0 </dev/tty | wc -c
```

最後のコマンドは制御端末のある POSIX シェルのフォアグラウンドで実行します。`3<&0` でパイプをファイル記述子 3 に保存してから、`</dev/tty` で標準入力をキーボードに切り替えます。リダイレクトの順序が重要です。Windows では標準入力と標準エラー出力が Node の TTY になっているコンソールでファイル名を渡してください。Node 版は制御端末を自動では開きません。

画面表示中のログ出力は避け、標準エラー出力を標準出力に混ぜないでください。標準エラー出力では `images: "auto"` はセル描画になります。`images: "kitty"` は実際の出力先が対応する場合だけ指定してください。

Node は入力処理が約 8 ms または 1,024 イベントに達すると、タイマー、再描画、終了要求を処理する機会を設けます。リサイズ中の先行入力も対象です。コールバックと 1 バイト分のデコード処理は途中で切りません。1 回の同期処理が長い場合は、重い計算をワーカースレッドに移してください。

### Linux の単独 CLI を一時停止する

端末を専有する全画面のフォアグラウンドコマンドに限り、`runApp` に `jobControl: true` を渡せます。既定ではホストがジョブ制御を管理します。外部から `SIGTSTP` を受けると、通知済みの左ドラッグを取り消し、画面と入力設定を戻してから自プロセスだけを停止します。Ctrl+Z は引き続きアプリのキー入力です。シェルで `fg` を実行すると復帰します。バックグラウンドで `SIGCONT` を受けても画面は休止したまま、100 ms ごとに前面に戻ったかを調べます。この間もアプリ自身のタイマーは動き、`SIGTERM`、`AbortSignal`、保持した `stop()` で終了できます。OS による停止中は、再開までコールバックは動きません。

復帰時には貼り付け途中のデータや先行入力を破棄し、現在のモデルを再描画します。画面が戻ってから入力してください。最初のフレームの `delta` は 0 です。出力やコールバックが詰まると停止も遅れます。`SIGSTOP` や強制終了では事前に端末を復元できないため、一時停止には `SIGTSTP` を使ってください。

Linux のメインスレッド、読み取り可能な `/proc/self/stat`、再オープン可能な `/proc/self/fd`、Node の端末サイズ更新機能が必要です。標準入力は通常モードで、出力先の標準出力または標準エラーと同じ制御端末につないでください。`terminalOutput`、`inlineRows`、`images`、`measureCells`、`mousePixels` は既定値のままにします。ストリームのラップ、readline との入力共有、ジョブ制御シグナルのリスナー、プロセスグループの独自切り替え、オーバーレイは併用できません。非対応の構成は raw モードに入る前に拒否します。Tidal は端末の前面プロセスグループを変更しません。

### 更新される一覧を検索する

`FilterIndex` はラベルを 1 回だけ専用の Wasm メモリにコピーします。レコード本体は JavaScript 側で管理します。上の例では編集のたびに `onEdit` で検索結果を更新するので、続けて文字を入力し、すぐ Enter を押しても最新の検索語で選択できます。絞り込み欄にフォーカスを残したまま行をクリックして選択できます。Enter で確定するには検索欄の下に 1 行以上必要です。更新前の行をクリックした場合は次の描画まで Enter を無視します。行にボタンがある場合は、データを入れ替えたときに `focus.invalidate()` を呼び、再描画前に古いコールバックが実行されるのを防ぎます。

- `index.filter(query)` は一致した行番号を入力順に格納した独立の `Uint32Array` を返します。`filterInto(query, hits)` は一致した総数を返し、収まる分だけ先頭から書き込みます。残りの要素は変更しません。検索語が空なら全行が一致します。
- 末尾に行が増える一覧では、追加前に `const first = index.length` を記録します。検索語が同じなら `index.filter(query, first)` で追加分だけを検索でき、行番号は一覧全体の番号のままです。`hits` に全行分の空きがあれば `count += index.filterInto(query, hits.subarray(count), first)` で結果に追記できます。検索語や以前の行が変わったら先頭から検索し直します。
- レコードを順次追加するには `await FilterIndex.create()` で開始し、`hits` は `let` で宣言します。`index.append(record.name)` は 0 から始まる行番号を返します。まとめて追加したら、必要に応じて `hits` を大きくし、`refresh()` を呼んでから再描画を要求します。入れ替えや並べ替えの際は `index.clear()` の後に新しい順序で追加します。クリアすると確保済みの領域を再利用し、`destroy()` でインスタンスと記憶領域を手放します。
- `ui.find("海Kſ", "ks")` は `{ start: 3, end: 8 }` を返します。`index.find(row, query)` なら登録済みのラベルを検索できます。一致しない場合は `null` です。位置は UTF-8 のバイト単位で、末尾は範囲に含みません。強調表示にはバイト配列を切り出します。JavaScript の文字列添字は UTF-16 単位です。
- Unicode 17.0.0 の単純な大文字・小文字変換で比較し、正規化や複数文字への展開は行いません。`σ` と `ς` は一致し、`ß` と `ss` は一致しません。文字列または UTF-8 の `Uint8Array` を渡します。ラベル内の不正なバイトは一致しません。検索語は 512 バイト以内の正しい UTF-8、ラベルは最大 1,048,576 行、合計 64 MiB までです。追加時にメモリの拡張とオフセット表の移動が発生する場合があります。登録済みのラベルはそのまま保持します。検索は同期処理なので、行の移動中は結果を再利用します。

## 1 件または複数の項目を選ぶ

画面ごとにピッカーを一度だけ作ります。ラベルをコピーし、元の配列の 0 始まりの添字を返すので、同名の項目も区別できます。次の例では 2 件目にチェックを付け、絞り込んだ 2 件を追加します。

この例は v2.0.0 でも動きます。後述の F3 による見直しや確定状態の取得には[現在のチェックアウト](#目的別の作例)が必要です。

```js
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(40, 6);
const ports = ui.picker(["北港", "South", "北港"], { multiple: true });
ports.setChecked(1);
ports.handle({ type: "paste", text: "北", truncated: false });
ports.handle({ type: "key", code: "char", text: "t", ctrl: true, alt: false, shift: false });
ports.draw(ui);
const result = ports.handle({ type: "key", code: "enter", text: "", ctrl: false, alt: false, shift: false });
if (result.type === "confirmed") console.log(result.indices); // [0, 1, 2]
ui.destroy();
```

- `multiple` を省略すると、Enter で `{ type: "chosen", index }` が返ります。複数選択では F2 またはクリックで 1 件、Ctrl+T で検索結果全体のチェックを切り替えます。Shift+上下で範囲を広げ、Space で空白を入力します。Enter で非表示の項目も含めて元の順序で確定します。チェックが 0 件なら現在の項目を選びます。
- 検索で隠れた項目も確定前に見直すには、複数選択のピッカーを作った直後に `ports.setReviewEnabled(true)` を呼びます。チェックが 1 件以上あれば **F3** でチェック済みの項目を元の順序で表示できます。**F2** でその行を残したままチェックを外したり戻したりできます。見直し中は 0 件で Enter を押しても確定しません。**Esc** または **F3** で変更を保って検索に戻り、検索語、カーソル、スクロール位置が復元されます。切り替え後は再描画してから Enter やクリックを受け付けます。見直し中かどうかは `ports.reviewing` で確認できます。旧 Wasm では `false` になり、有効化すると例外が発生します。
- `ports.confirmation` で、選択を変えずに Enter の結果を確認できます。`"current"`（現在の行）と `"checked"`（検索結果が 0 件でも既存のチェックを確定）では `ports.canConfirm` が真になります。フォーカス、無効状態、アプリ側の検証は別途考慮してください。
- リサイズや古い表示へのクリックで `"stale"` になったら再描画します。`"tooSmall"` ならピッカーの表示領域、`"unreadable"` なら選択行のラベルの表示幅を広げます。`"noMatches"` や `"rejected"` なら検索語を編集してください。`"pendingPaste"` は貼り付け中です。
- `ui.draw(view(ports, { id: "ports" }), { focus, recorder })` では、ピッカーの描画時点の状態を `ViewRecord.confirmation` に記録します。ラベルや検索語は記録しません。旧 Wasm で `ports.supportsConfirmation` が偽の場合、この項目は省略され、両 getter は例外を投げます。`handle` は引き続き使えます。
- フォームでは `Focus` と `view(ports, { id: "ports", onActivate() { save(ports.checked); } })` を組み合わせます。単一選択では `ports.selected` を読みます。Tab はフォーカスを移します。Esc は見直し中なら検索に戻り、検索中ならダイアログに渡ります。複数選択の検索中に `handle` に Tab または Shift+Tab を直接渡すと、チェックを切り替えて次または前の項目に移ります。
- 入力後に再描画し、`chosen`、`confirmed` または `onActivate` でのみ確定します。編集の拒否や貼り付けの切り詰めがあると、復旧するまで Enter で確定できません。`reset()` は検索語とチェックを消します。ピッカーを交換するときは `destroy()` を呼びます。残りは画面が解放します。
- ラベルは最大 131,072 件、各項目の区切り 1 バイトを含めて UTF-8 で 16 MiB までです。ラベルに NUL は使えません。検索語は UTF-8 で 1,024 バイトまでです。

## 一覧と詳細を画面幅に合わせる

**現在のチェックアウト用です。** v2.0.0 にはワークスペース API がありません。[手元のソースからインストール](#目的別の作例)し、次の例を `jobs.mjs` に保存して `node jobs.mjs` で実行すると、端末を対話モードにせずに 3 つの画面を出力できます。TypeScript の厳密な型検査には同じコードを `jobs.mts` に保存します。

```js
import { Tidal } from "tidal-kit";

const current = { label: "Deploy", meta: "42 s", status: "Waiting for approval" };
const jobs = [{ label: "Build", meta: "18 s" }, current];
const ui = await Tidal.create(79, 4);
try {
  const system = ui.designSystem({ theme: ui.themePreset("paper") });
  function draw(width = ui.width, listFocused = true) {
    ui.resize(width, 4);
    ui.clear(system.theme.bg);
    const { list, detail } = system.split({ x: 0, y: 0, width, height: ui.height });
    const rows = ui.region(ui.workspacePanel(list, "Jobs", system));
    jobs.forEach((job, y) => {
      const selected = job === current;
      const focused = selected && listFocused;
      rows.workspaceRow({ y, height: 1 }, { ...job, selected, focused }, system);
    });
    if (detail) {
      const body = ui.workspacePanel(detail, current.label, system);
      ui.workspaceHeading(body, { title: current.status, meta: current.meta }, system);
    }
    console.log(ui.snapshot());
  }
  draw();
  draw(80, false);
  draw(16);
} finally {
  ui.destroy();
}
```

79 列ではジョブの一覧が画面いっぱいに広がります。80 列の `draw(80, false)` は、右側の詳細にフォーカスを移した状態を表します。Deploy の選択は残ります。16 列では `workspaceRow` が所要時間を省いてジョブ名を残します。テキスト出力ではフォーカスの装飾は見えません。

画面サイズが変わるたびに同じ `DesignSystem` で `split` を呼びます。`workspacePanel` は枠の内側の領域を画面上の絶対座標で返します。これをルート画面の `ui.region` に渡すと、領域内の 0 行目が枠のすぐ下になります。

## 差分の行にコメントを付ける

このチェックアウトの JS と Wasm を組み合わせて使います。次の例を `review.mjs` に保存し、`node review.mjs` を実行してください。左右の行は画面上では同じ高さに並びます。選択中の追加行は `b/config.zig` の 12 行目に対応します。削除行にコメントを付ける場合は `oldLine` の 10 を使います。

```js
import { Tidal } from "tidal-kit";

const patch = "--- a/config.zig\n+++ b/config.zig\n@@ -10 +12 @@\n-limit = 3;\n+limit = 5;\n";
const ui = await Tidal.create(84, 6);
try {
  const diff = ui.diffView(patch);
  diff.setSplit(true);
  if (!diff.find("limit = 5")) throw new Error("Missing change");
  diff.draw(ui, { theme: "dusk" });
  console.log(ui.snapshot());

  const row = diff.selectedRow;
  if (row?.kind === "added") {
    console.log(JSON.stringify({ path: row.path, line: row.newLine }));
  }
} finally {
  ui.destroy();
}
```

`selectedRow` は変更できないコピーを返し、空のパッチなら `null` です。選択位置を動かさずに読むには `diff.row(index)` を使います。統一差分の行とハンクのインデックスは 0 始まりです。元の行番号は 1 始まりで、対応する行がない側は `null` です。見出しと注記には行番号がありません。分割表示で対になる行がある場合は `diff.pairedIndex` で反対側の行を調べられます。**t** で左右を切り替えると、上下に移動しても選んだ側を保ちます。

キー操作は `diff.handle(event)` に渡します。ポインターを自分で処理する場合は、描画後に画面の絶対座標で `diff.selectAt(x, y)` を呼びます。`view(diff, { id, onActivate })` で組み込むとクリック位置の選択まで処理されます。移動や検索の直後から選択行を取得できます。Enter と Space で確定できるのは、選択中として描画した行と、表示中の画面でクリックした行です。検索後は一致がなくても再描画します。左右分割を指定しても 72 列未満では統一表示に戻ります。

`path` はパッチ由来の未検証のラベルです。`text` は制御文字を含み得る元の文字列です。パッチを差し替えるときは `diff.destroy()` を呼びます。残ったビューは画面と一緒に破棄されます。ソースツリーの `tests/diff_parity.py` で、7 言語の選択結果を比較できます。

## 表を表示して並べ替える

この例は `table.cursorBounds()` でセルが表示されているか確認してから確定します。先に[現在のチェックアウトを導入](#目的別の作例)してください。

次の例を `orders.mjs` に保存して `node orders.mjs` で起動します。最初は **West** が選択されています。**→** で Orders 列に移り、**s** で注文数順に並べ替え、**↓** と **Enter** で East の行を出力します。見出しのクリックでも並べ替えを要求できます。見出しの境界をドラッグするか **Alt+←/→** で列幅を変更し、**Shift+矢印** またはドラッグで範囲を選択します。**Esc** でドラッグの取り消し、範囲選択の解除、終了ができます。

```js
import { runApp, themes } from "tidal-kit";

const records = [
  ["North", "1024", "Ready"],
  ["West", "8", "Queued"],
  ["East", "55", "Ready"],
];
let table, picked = [];

await runApp({
  mouse: true, focusedInput: true,
  draw(ui) {
    if (!table) {
      table = ui.dataGrid({ rows: records.length, widths: [12, 8, 10], frozen: 1 });
      table.select(1, 0);
    }
    table.draw(ui, {
      headers: ["Region", "Orders", "Status"],
      alignments: ["left", "right", "left"],
      theme: themes.dusk,
      cell: (row, column) => records[row][column],
    });
  },
  onEvent(event, { stop }) {
    if (!table) return;
    const action = table.handle(event);
    if (action.type === "sort") {
      const selected = records[table.state.row];
      const { column, order } = action;
      const sign = order === "ascending" ? 1 : -1;
      records.sort((a, b) => sign * a[column].localeCompare(b[column], "en", { numeric: true }));
      table.setRows(records.length);
      table.setSort(column, order);
      table.select(records.indexOf(selected), column);
    } else if (action.type === "activate" && table.cursorBounds()) {
      picked = records[action.row];
      stop();
    } else if (action.type === "ignored" && event.type === "key" && event.code === "escape") {
      stop();
    }
  },
});
if (picked.length) console.log(picked.join("\t"));
```

`ui.dataGrid` でこの画面専用のコントローラーを作り、各フレームで再利用します。終了時に画面が自動で解放します。途中で表を削除する場合は `table.destroy()` で解放できます。TypeScript では `import type { DataGrid } from "tidal-kit"` を使い、`let table: DataGrid | undefined` と宣言します。

- データと並べ替えはアプリ側で管理します。行数が同じでも、入れ替えや並べ替えの後は `setRows` を呼びます。並べ替えの適用後に `setSort` で見出しに矢印を表示し、`setSort(0, "none")` で消します。選択は位置で管理するので、例では並べ替え後に同じレコードを選び直しています。
- 末尾に追記するだけなら、配列に行を追加して `table.appendRows(batch.length)` を呼びます。既存の添字が変わらない場合に使います。選択、進行中のドラッグ、表示済みの行のクリック位置を保ちます。追加した行は再描画して表示します。ドラッグが別の部品に移ったら `table.cancelDrag()` を呼び、`true` が返ったときは再描画してください。
- `table.state` で現在の `row` と `column` を取得できます。選択範囲は `[rowStart, rowEnd)` × `[columnStart, columnEnd)` です。座標と添字は 0 から始まります。データが 0 行でも見出しを操作できます。
- `draw` は表示中のセルだけに文字列を要求し、見出しを含めて UTF-8 で最大 16 MiB を一括送信します。列数は 1～256、列幅は区切りを除く 1～8192 セル、行数は最大 4,294,967,295 です。狭い画面では現在のセルが見えるように列の固定を一時的に解除します。
- `table.draw(ui.region(bounds), options)` で領域内に描画します。戻り値のフレームは画面の**絶対座標**を使います。`spans` は表示中の列、`first` 以上 `end` 未満が表示中の行です。独自の描画には `table.withLayout(pane, frame => { … })` を使い、同期的に描き終えます。例外が発生した場合、そのフレームのポインター操作は無効になります。独自の描画で書き込んだ内容は残ります。
- 操作中の表にはドラッグ中のボタン解放やフォーカス喪失も渡してください。`handle` はオブジェクトを返します。`action.type` が `"ignored"` のときだけショートカットを処理します。
- 初回描画前からキーで移動し、Enter で確定できます。描画済みの行を `setRows` で入れ替えた後は、キーで別のセルに移動するか再描画してから確定します。新しいレイアウトの計算が始まると、現在のセルを含む描画が成功するまで Enter は無効です。画面サイズの変更後や更新前の行をクリックした後も同様です。

上の例では End と Enter を続けて押しても画面外の行を開かないように、確定時に `table.cursorBounds()` を確認します。最後に確定したレイアウトに現在のセルがあれば、画面上の絶対座標とサイズ `{ x, y, width, height }` を返します。描画中や位置を取得できない場合は `null` です。端末への出力完了は保証しません。

## 画像にメモを付ける画面を組み込む

展開した npm パッケージのディレクトリから起動します。既にインストールしている場合は `node cli.js` を `npx --no-install tidal` に置き換えます。

```sh
node cli.js init notebook --embed
cd notebook
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start -- /path/to/image.png
```

`review.js` は `view(session, { id: "session" })` で独自 UI に履歴を合成します。`:` でメモを書き Enter で確定します。Q で終了し、直近 512 件のメモを JSON Lines で端末に出力します。`main.js` は PNG の読み込みと `onNote` を担当します。

編集中は見出しに元の記録番号と画像のハッシュ値の先頭 8 文字が表示されます。記録や画像がなくなった場合は下書きを保持し、保存を停止します。Esc で取り消せます。領域が 34 列 × 9 行より小さくなると編集を一時停止します。広げてからもう一度 Enter を押すと保存できます。

`SessionView` の組み込み時は、編集中や `onSubmit` の中で `session.draftTarget` を参照できます。編集開始時の `{ seq, image, imageKey }` が保持され、記録がなければ `undefined` です。`review.js` のように保存前に元の記録と画像を確認してください。コールバックは同期関数にします。非同期処理はホスト側で予約し、失敗時の処理もそこで行います。

`review.test.js` の `TestScreen` は公開エントリー `tidal-kit/testing` から使えます。端末を開かずに `screen.press("enter")`、`screen.paste("確認")`、`screen.resize(80, 24)` の後、`await screen.render(1 / 60)` で時刻を進めて画面を取得します。`rows` は文字列の配列、`ansi` は文字差分、`imageBytes` はそのフレームで送った画像命令のバイト数です。各フレームを待って次に進み、終了時に `await screen.close()` を呼びます。`Tidal.snapshot()` は差分状態を進めず、装飾を除いた UTF-8 の画面を返します。

`session --max-fps N` で再描画の上限を毎秒 1〜240 回の整数で指定できます。既定値は 120 です。低速回線では `--max-fps 30 --preview-max 480x360` のように上限と転送量を抑えられます。停止中の定期描画は行いません。

`session --events` は撮影ごとに画像を分けます。記録時に元 PNG の SHA-256 を `imageSHA256` に入れると内容を確認できます。最新画像の監視には `--live-images` を使います。転送量を抑える場合は `--preview-max 480x360` を指定します。Z で拡大しても同じ縮小画像を使います。直接組み込む場合は `tidal-kit/captures` の `CaptureStore` にデッキを渡し、`reserve(1)` の戻り値を履歴に展開してください。数字だけの `image: 1` はライブ参照です。原本の保管はホストの担当です。

`runApp` は `AbortSignal` による中断に対応します。Linux の実端末では独立したノンブロッキング出力を試します。端末が受信を停止すると、終了時の画面復帰命令まで届かないことがあります。

Node の `Writable` をラップする場合は `terminalOutput: "stream"` を指定し、`write(chunk, callback)` のコールバックも渡してください。`runApp` は端末の復元命令の書き込みを待ちます。書き込みに失敗した場合や、復元命令のコールバックが 350 ミリ秒以内に呼ばれなかった場合は Promise が拒否されます。正常終了後も同じストリームを CLI で使えます。環境によっては同期書き込みがブロックすることがあります。

## セッションを作る

```sh
node cli.js init my-session --session
cd my-session
npm install --offline --ignore-scripts --no-audit --no-fund
npm start
```

インストール済みの CLI では `tidal session --events run.jsonl one.png two.png` で UTF-8 の追記ログを表示します。`{"id":"a","agent":"Browser","text":"確認中","image":1}` で 1 枚目の PNG を表示し、`{"id":"a","delta":"です"}` で同じ項目に追記します。`kind` は `message`、`tool`、`diff`、`note`。画像パスの指定は起動時だけです。`--clipboard` と Y で選択した項目をコピーできます。入力の既定はローカルメモです。

```js
import { SessionView, Transcript } from "tidal-kit/session";
import { MarkdownStream } from "tidal-kit/markdown";
import { LineEditor } from "tidal-kit/line-editor";
import { runApp } from "tidal-kit";

const log = new Transcript({maxEntries: 1000});
const view = new SessionView(log, {theme: "dark"});
log.push({agent: "Editor", kind: "diff", text: "@@ -1 +1 @@\n-old\n+new"});
await runApp({
  mouse: true, maxRedrawFps: 30,
  draw(ui) { view.draw(ui); },
  onEvent(e, controls) {
    if (!view.handle(e) && e.type === "key" && e.text === "q") controls.stop();
  },
});
```

`SessionView` は I/O を所有しません。ホストが受信したレコードを `log.push` で追加して `frame.redraw()` を予約します。`MarkdownStream` と `LineEditor` は独立して使えます。端末が画像に対応する場合は Kitty または `--sixel 10x20` を選択できます。SIXEL 指定では実際のセル寸法を半角幅 × 行高のピクセル数で渡します。

## まず動かす

Node.js 20 以降の対話端末で、展開したパッケージのディレクトリから実行します。配布版には `index.js` の隣に `tidal.wasm` が入っています。

```sh
node demo.js
```

`1` / `2` / `3`、左右キー、ホイールで波の切り替え、スペースか左クリックで一時停止、`q` または Ctrl+C で終了です。50 列 × 16 行以上の True Color 端末を推奨します。

別の Node.js アプリから使う場合は、そのアプリのフォルダで `npm install /path/to/tidal-kit/bindings/js` を実行します。ローカルで使うためのパッケージなのでレジストリへの公開は不要です。

## オフラインでアプリを作る

SDK またはソースの `bindings/js` で次のコマンドを実行します。既存フォルダは上書きしません。新しいプロジェクトには JS、型定義、Wasm を vendor/tidal-kit にコピーするので、元のフォルダを移動しても実行できます。

```sh
node cli.js doctor
node cli.js new js my-app
cd my-app
npm test
npm start
```

現在のソースから作った npm パッケージでは `npx --no-install tidal new js my-app` でも同じアプリを作れます。`new` は親のワークスペースを使わず、オフラインで依存パッケージを導入します。JS は既定の `dashboard` のほか、`--template` で `pixels`、`agent`、`session`、`embed` を選べます。TypeScript は `tidal new ts palette` です。自分で導入する場合は `init` を使います。

npm 版の `inspect 80 24` はサンプルの配置を表示し、`dev main.js` はファイルを監視します。プロジェクト単位の操作には完全版 SDK かソースのルートで `./tidal`（Windows は `py -3 tidal`）に続けて `test`、`run`、`build`、`package`、`dev`、`inspect` のいずれかとアプリのディレクトリを指定します。

初期プロジェクトは自分のソースを 16 進数と ASCII で表示します。`node main.js FILE` で 4 GiB までのローカルの通常ファイルを開けます。見えている行だけを読み、幅が狭くなると選択した位置を保ちながら 1 行あたり 8 バイト、4 バイトと切り替えます。矢印、Page Up、Page Down、Home、End、ホイール、クリックで移動します。? でヘルプを開き、Esc または Enter で閉じます。q で終了します。`npm test` ではデータをその場で生成し、100 万行のうち実際に読んだ行数と、モノクロでの選択表示も検査します。続いてヘルプの開閉と画面のサイズ変更を経て、**End** で末尾の 4 バイトに到達できるかを確かめます。後者だけなら生成したプロジェクトで `node --test viewer.test.js` を実行します。対話端末は必要ありません。配布用のローカルパッケージを参照するときは `node cli.js init my-app --local ./tidal-kit-2.0.0.tgz` のようにファイルまたはディレクトリを指定できます。

CLI とパッケージには同じビルドのものを使ってください。現在のチェックアウトの `init` はプロジェクト作成前に、選んだ作例が使う関数を Wasm が公開しているか調べます。`--local file.tgz` の検査には OS の `tar` コマンドを使います。`tar` がない環境では警告を出して作成を続けるので、導入後に `npm test` で確認してください。作成前に検査するには展開済みのパッケージディレクトリを指定します。

| コマンド | 動作 |
| --- | --- |
| `tidal doctor` | Node、端末、Wasm、日本語の表示幅、無変更時のバイト数を JSON で確認 |
| `tidal inspect 80 24` | サンプルの可視ノードと配置を JSON で確認 |
| `tidal bench` | 120 × 40 の Node + Wasm の処理時間を端末出力なしで測定 |
| `tidal init my-app` | ファイルを 16 進数と ASCII で表示するビューアーを作成 |
| `tidal init palette --typescript` | TypeScript 製のカラーピッカーを作成 |
| `tidal init art --pixels` | 動く画像を表示し、先頭フレームを保存できる作例を作成 |
| `tidal init review --agent` | PNG と操作履歴を並べるビューアーを作成 |
| `tidal init history --session` | 会話やツール実行の履歴を読み込むアプリを作成 |
| `tidal init notebook --embed` | 画像にメモを付け、画像の SHA-256 とともに出力するアプリを作成 |
| `tidal demo` | 波形のデモを実行 |
| `tidal dev main.js` | 信頼するローカルアプリを Node の watch モードで再起動 |

上の表の `tidal` はインストールされたパッケージのコマンド名です。`tidal help` で一覧、`tidal session --help` で個別の使い方を確認できます。`session` と `review` では `--snapshot` を指定すると端末を開かずに 1 フレーム分の ANSI を出力します。画像ファイル名がハイフンで始まる場合は、画像の一覧の前に `--` を置きます。

標準の JavaScript テンプレートでは `npm run dev` で変更を監視できます。再起動するとアプリ内の状態は初期化されます。アプリ終了後、監視のみが続いている場合は Ctrl+C で停止します。

## 画像とログを一緒に表示する

```sh
tidal review --events run.jsonl --compare before.png after.png
tidal init my-review --agent
tidal review --html comparison.html before.png after.png
```

`Cell preview` は文字を最大 4 区画に分けた近似表示です。小さい文字を読むときは `--html` で書き出した比較画面を開きます。1 で等倍、2 で拡大、0 で全体を表示します。指定した PNG の元のデータ、メタデータとファイル名がそのまま入ります。最大 12 枚、合計 32 MiB です。既存ファイルの上書きやログの埋め込みは行いません。

`run.jsonl` に `{"agent":"Browser","text":"修正後","image":2}` を改行付きで追記すると、2 番目の PNG を読み直します。ファイルの指定はコマンドラインから最大 12 個です。C で並べて比較、Z で拡大、左右で固定、F で追従を切り替えます。Q で終了します。`--cells` で文字表示を指定できます。

```js
import { readFile } from "node:fs/promises";
import { runApp } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";

const deck = await ImageDeck.create({ maxWidth: 800, maxHeight: 540 });
try {
  await deck.loadPNG("a", await readFile("before.png"));
  await runApp({
    overlay: deck, maxRedrawFps: 30,
    draw(ui) {
      ui.clear();
      ui.text(0, 0, "Before");
      if (ui.height > 1) deck.draw(ui, "a", { y: 1 });
    },
    onEvent(e, { stop }) { if (e.type === "key" && e.text === "q") stop(); },
  });
} finally { await deck.destroy(); }
```

`runApp` と `TestScreen` で `overlay: deck` を指定した場合、Kitty モードの画像は `ui.drawRGB` と同じ描画枠を使います。`images` は既定のままにしてください。画像の後にラベルやダイアログを描くと、重なる部分が隠れます。画像更新後はエディターのカーソル位置を復元します。旧版 Wasm やモノクロ画面では文字表示になります。

`deck.begin()` と `deck.present(write)` を自分で呼び出す場合、Kitty や SIXEL の画像は別の領域に配置してください。手動の表示処理では後から重ねた文字やダイアログを検出できないため、画像が隠れるフレームではその画像の描画を省きます。

`ImageDeck` は Node 専用です。画像の保存上限は既定で 12 枚、縮小後の RGB 合計 8 MiB です。プロセスには別途 Wasm、ワーカー、入出力領域と表示面ごとのコピーが必要です。ワーカーには処理中 1 件のほかに待機枠が 1 つあります。全件を処理するなら 1 件ずつ await してください。待機中に新しい要求で置換された分は `false`、登録成功は `true` を返し、復号失敗は例外になります。

**画像を選びながら入力する場合**は、キー処理の中で完了を待たず、ファイル名と読み込み状態を先に表示します。前のファイルを読んでいる途中で選択が変わったら、同じ `AbortSignal` をファイル読み込みと `deck.loadPNG` に渡して両方を取り消せます。[実装例](README.md#keep-typing-during-a-png-change)も参照してください。

- `deck.loadPNG(id, bytes, { latest: true, signal })` は同じデッキ内で処理中の `latest: true` の画像を、ID が違っても置き換えます。取り消された要求は `false` を返します。履歴に残す画像は別のデッキで順番に処理してください。
- 通常は送信時に入力をコピーします。専用の `ArrayBuffer` 全体を使う場合は `transfer: true` で所有権を渡せます。送信と同時に全ビューが切り離され、復号に失敗しても元に戻りません。切り出した領域や共有バッファには既定のコピーを使ってください。
- `runApp` の文字表示では、大きな画像を簡易表示した後、ワーカーで面積平均を計算して描き直します。最初から精細な表示が必要なら `ImageDeck.create({ progressive: false })` を指定します。`TestScreen` と引数なしの `deck.begin()` は最初から精細に描画します。独自のオーバーレイでは描画前に `deck.begin({ redraw })`、出力前に `deck.prepare(ui)` を呼ぶと段階的に表示できます。

Kitty への出力が遅いとき、`runApp` はキー入力や貼り付けが途切れるまで大きなタイルの送信開始を待ちます。入力中は画像の一部が空白になることがあります。送信中のタイルは途中で止められません。

入力は 16 MiB 以内、既定で各辺 8,192 以下、合計 16,777,216 画素以内の非インターレース 8 bit PNG です。`allowTall: true` では元画像の高さのみ 32,768 まで許容します。Review と Session の CLI はこの設定を有効にします。Node とブラウザでは `PixelSurface.loadPNG(bytes, options)` で同期処理もできます。別形式は RGB24 に変換して `deck.putRGB` または `surface.writeRGB` に渡します。

## Node で対話アプリを作る

```js
import { runApp, box, text } from "tidal-kit";

let count = 0;
await runApp({
  mouse: true,
  draw(ui) {
    ui.draw(box({ paddingX: 2 },
      text("カウント   " + count),
      text("Enter かクリックで加算    q で終了", { fg: 0x69e1e5 })));
  },
  onEvent(e, { stop }) {
    if (e.type === "key" && e.text === "q") stop();
    if (e.type === "key" && e.code === "enter") count++;
    if (e.type === "mouse" && e.kind === "press" && e.button === "left") count++;
  },
});
```

- `runApp` は Node の標準入出力を専有し、代替画面、raw モード、画面サイズ、差分出力を管理します。Ctrl+C、`stop()`、入力終了、SIGTERM、SIGHUP、コールバック例外で復帰処理を試みます。強制終了や端末の切断時には復帰できない場合があります。
- 初回、入力時、リサイズ時と `redraw()` 時に描画します。`fps` の既定値は 0 です。アニメーションには `fps: 30` など 1〜240 を指定し、`draw(ui, { time, delta })` の経過秒数と前フレームからの秒数を使います。
- アニメーションの進行中だけ `draw` 内で `frame.requestFrame(30)` を呼ぶと、毎秒 30 回のペースで次の 1 フレームを予約します。複数の要求では最大値を使います（整数 1〜240、既定 60）。先に再描画が入ると予約は置き換わります。`maxRedrawFps` と出力待ちも反映します。描画終了後に同じ関数を呼ぶと `false` が返ります。
- フォーカス喪失時（`focus: true` で通知を有効化）や `frame.reducedMotion` が真のときは、予約せず `false` を返します。`reducedMotion` を明示しない場合は、環境変数 `TIDAL_REDUCED_MOTION` と `REDUCE_MOTION` の一方でも `1`、`true`、`on`、`yes`（大文字小文字を区別しない）なら真になります。別途指定した `fps` による周期更新は従来どおり `animating` に従います。
- 組み込んだルートの解除やエディターの最終値の取得には同期関数 `onDispose(ui)` を使えます。`runApp` と `await screen.close()` は、端末や画像の後処理を終えてから画面を破棄する前に一度だけ呼びます。最初の描画に失敗しても呼ばれるため、部品を作成済みか確認してください。実行中や終了処理で先に発生したエラーが優先されます。
- `TestScreen` では環境変数にかかわらず既定で `reducedMotion: false` です。予約すると `screen.pending` が真になり、`await screen.render()` の結果に `requestedFps`（予約なしは 0）が入ります。正の値なら `await screen.render(1 / requestedFps)` で手動時計を進められます。
- `draw` と `onEvent` は同期関数です。外部処理の完了時に状態を更新し、コールバックの第 2 引数の `redraw()` で再描画を要求できます。`render()`、`resize()`、`destroy()` はホストが呼びます。
- 起動時とサイズ変更時は、新しい画面を出力してからキー、ペースト、フォーカスのイベントを順に渡します。既定では Ctrl+C ですぐに終了できます。待機中にイベントが 4,096 件、またはペーストの合計が UTF-16 で 1,048,576 コード単位を超えるとセッションはエラーで終了します。
- `focus.dispatch(event)` には受け取ったイベントをそのまま渡します。まとめて届いたキーの処理中に再描画でフォーカス先が入れ替わると、見た目が同じでも `Focus` は元の部品宛てのペーストや左ボタンの押下を無視します。通常の Tab に続くペーストは使えます。生の `onEvent` には判定前のペーストも届きます。入力先や選択範囲の変更で `Focus` またはエディターがペーストを破棄した場合、`runApp` は終了記号と同じ読み取りに含まれる、直後の連続した修飾キーなしの Enter（CR/LF を含む）だけを無視します。別のイベントや次の読み取りからは通常どおり処理します。
- 画面サイズが変わらなくても、同じ位置の部品が入れ替わることがあります。セルの更新を出力中に左ボタンを押すと、`runApp` はその押下、ドラッグ、ボタン解放と、出力完了までに続く Enter を無視します。無視したクリックのボタン解放が遅れて届いた場合は、同時に読み込んだ直後の Enter も無視します。開始済みのドラッグ、文字入力、Esc は使えます。画像だけの転送中はクリックも有効です。端末が実際に表示した時刻は検出できません。
- 左ボタンを押したままサイズが変わると、最後の有効なセルで `kind: "release", cancelled: true` が届きます。イベントを直接処理するときは確定前に `event.cancelled` を確認してください。`Focus` は通常のボタン解放処理を呼ばず、キャプチャ中の部品に取り消しを通知します。`Split` と `DataGrid` はプレビュー前の状態に戻ります。新しい画面を出力するまではマウス入力と、無視した左クリックに続く Enter を破棄します。ドラッグを再開するにはもう一度押してください。`TestScreen` で押下を `feed` から送った場合は、`resize` で自動的に取り消されます。押下を直接 `dispatch` した場合は、`resize` の前に `cancelled: true` の解放イベントを `dispatch` に渡します。
- コントロールのコールバックも同期関数です。TypeScript で戻り値が `void` の箇所に `async` を指定できても、`onActivate`、`onDismiss`、`handle` や描画関数が Promise を返すと実行時に `TypeError` になります。非同期処理は `onActivate() { void save().then(showSaved, showError); }` のように成功時と失敗時を処理し、どちらでも状態を更新して再描画を要求します。終了時に残った処理はキャンセルしてください。
- `onEvent` には Zig のパーサーがデコードしたイベントが届きます。`key` は `code` と `text`、`mouse` は 0 起点の `x`、`y`、`button`、`kind` を持ちます。マウスとフォーカスの報告要求は `mouse: true`、`focus: true` で有効になります。Esc 単体は 35 ミリ秒の待機後に確定します。
- `onEvent` で保存や確定を直接行う場合は、`runApp` または `TestScreen.create` に `focusedInput: true` を指定できます（既定は無効）。端末には自動でフォーカス通知を要求します。フォーカスを失ってから戻るまでキー、マウス、貼り付けを破棄し、復帰後のドラッグと解放には同じボタンの新しい押下を必要とします。フォーカスの喪失・復帰の通知と再描画要求は通ります。既定の Ctrl+C 終了も有効です。`quitOnCtrlC: false` の場合は Ctrl+C も他のキーと同じ扱いです。端末がフォーカスの変化を通知しない場合は検出できません。
- `mouse: true, hover: true` を指定すると、対応端末ではボタンを押していないときの移動も `type: "mouse"`、`kind: "move"`、`button: "none"` で届きます。ドラッグでは押しているボタンの種類が入ります。移動中の描画負荷が高い場合は `maxRedrawFps: 30` などで再描画の頻度を抑えられます。
- 移動の通知と合わせて `new Focus({ buttonHover: true })` を使うと、有効でフォーカスのないボタンの文字だけに下線が付きます。余白やキーボードフォーカスは変わりません。同じボタン内では `focus.hoverRevision` も変わりません。独自のホストでは `focus.dispatch(event)` の直前にこの値を控え、戻り値が true のとき、または値が変わったときに再描画してください。戻り値はイベントを消費したかだけを示します。ポインターが領域外に出たら `focus.clearHover()` を呼び、true なら再描画します。ドラッグは維持されます。
- 括弧付きペーストのデータは `paste` イベントにまとめて渡します。`maxPasteBytes` は既定 65,536、最大 1,048,576 バイトで、超過部分を捨てて `truncated: true` を返します。UTF-8 が不正な場合も Node は `truncated: true` と空文字列を返します。このフラグが立っているときは全体を拒否してください。区切りは端末依存です。貼り付け内容には制御文字が含まれ得るため、表示は `text` を通してください。

## クリックとドラッグを区別する

操作対象ごとに `const g = ui.gesture({ repeatMs: 400, slopPx: 3 })` を一度作ります。描画時に毎回 `g.sync(region)`、入力時に `g.handle(event, Math.floor(performance.now()))` を呼びます。描画が長時間止まるアプリでも正しく判定するため、時刻は入力を受け取ったときに読みます。

`"pressed"` で開始位置を保存し、`"dragged"` でプレビューを更新します。移動通知を省略する端末もあるので、`"released"` の座標を使って確定します。`"clicked"` のときは `g.clicks` で 1〜3 回のクリックを区別でき、1 回目は待たずに処理できます。`"cancelled"` なら開始時の値を復元してください。`sync` もキャンセルを返すことがあります。同じ位置に別の操作対象を置く前には `g.cancel()` を呼びます。完全版 SDK の `bindings/js/interaction.test.js` に操作例があります。

## 連続描画を必要な時間だけ動かす

- `fps` と `animating: () => !paused` を組み合わせると、休止時に周期タイマーを止められます。キー操作や `redraw()` をきっかけに再開します。フォーカス通知を要求した場合は端末からフォーカス喪失を受けたときにも休止します。アニメーションには休止直後のフレームで 0 に戻る `delta` を使います。
- `quitOnCtrlC: false` を明示すると Ctrl+C をアプリに届けます。未保存データの確認に使う場合は、終了操作もアプリ側で用意してください。
- `mode` は `"rgb"`、`"indexed"`、`"mono"` のいずれかです。省略時は空でない NO_COLOR を優先し、COLORTERM と TERM を確認します。描画コアを直接使う場合は `ui.setMode("mono")` で変更します。

## 描画コアを直接使う

```js
import { Tidal, box, row, text, spacer, progress, Attr } from "tidal-kit";

const ui = await Tidal.create(48, 5);
try {
  const card = box({ paddingX: 2, gap: 1, border: 0x69e1e5 },
    row({ height: 1 },
      text("ビルド", { attrs: Attr.bold }), spacer(), text("72%")),
    progress(0.72, { fg: 0x69e1e5 }));
  ui.draw(card);
  const bytes = ui.render();
  // 端末の左上を基準にして描画するため、実際のアプリでは
  // demo.js のように代替画面を開いて終了時に戻す。
  process.stdout.write(bytes);
} finally {
  ui.destroy();
}
```

### 画面を SVG に保存する

`ui.snapshotSvg()` は Node とブラウザーのどちらでも、単独で開ける SVG の文字列を返します。1 セルを 10 × 20 単位とし、現在の色モード（RGB、インデックスカラー、モノクロ）を反映します。文字には閲覧環境のフォントを使います。グラフで `vectorDots: true` を指定すると、点字の各点を円で描けます。

```js
import { writeFile } from "node:fs/promises";
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(24, 5);
try {
  ui.clear();
  ui.text(1, 0, "応答時間 (ms)");
  ui.line(2, 17, 25, 5);
  ui.line(25, 5, 45, 12);
  await writeFile("latency.svg", ui.snapshotSvg({ vectorDots: true }));
} finally {
  ui.destroy();
}
```

`draw` の最後で `ui.snapshotSvg()` または `ui.snapshot()` を呼ぶと、転送待ちの画像をセルで表し、その上に描いたラベルも残せます。画像の送信と次の ANSI 差分には影響しません。`TestScreen` では `await screen.render()` の後に `screen.snapshotSvg()` を呼ぶと、時刻を進めず再描画もせずに現在のセルを確認できます。別途送信済みの画像は含まれません。

SVG は UTF-8 で最大 64 MiB です。上限を超える場合や Wasm が SVG 出力に非対応の場合は例外になります。以前のバイナリを使う場合は `ui.supportsSnapshotSvg` で確認できます。旧版の `ui.snapshot()` は転送待ちの画像をセルに変換し、画像の送信を取り消すことがあります。

## 配置と描画

- `row({}, ...children)` は横、`column({}, ...children)` は縦に配置します。`box` は角丸の枠を持つ縦配置です。文字色 `fg`、背景色 `bg`、属性 `attrs` は子に引き継がれます。`border` は枠の色です。
- `width` と `height` はセル単位の整数です。`gap` は子要素間の間隔、`paddingX` と `paddingY` は内側の左右・上下の余白です。両方同じなら `padding` を使えます。
- 固定寸法を先に割り当て、残りを `flex` の比率で配分します。指定がないコンテナは `flex: 1` です。横配置の文字は表示幅、縦配置の文字と進捗バーは 1 行が既定です。`text` の `align` には `left`、`center`、`right` を指定できます。
- `ui.draw(tree, { x, y, width, height })` は対象領域を塗り直し、はみ出す部分を切り取ります。領域の指定を省くと画面全体です。ツリーはアプリ側で構築し、外部入力は `text(value)` の値として渡してください。
- `ui.text(x, y, str, { fg, bg, maxWidth })` は実際に描いたセル数、`ui.measure(str)` は 1 行の表示幅を返します。制御文字の置き換えと幅の計算を Zig 側で行います。複雑な絵文字などは端末の表示幅とずれることがあります。
- `ui.line(x0, y0, x1, y1, fg)` は 1 セルを横 2、縦 4 の点に分けて描きます。他の描画の座標は 0 起点のセル単位です。色は `0xRRGGBB`、属性は `Attr.bold | Attr.underline` のように合成できます。
- 画面は各辺 1～8192、合計 1,048,576 セルまでです。文字列は 1 回につき UTF-8 で 1 MiB までです。全 API の型は `index.d.ts` にあります。

### 画面が狭くても編集欄を残す

描画のたびに `ui.arrange` で領域を 1～64 列または行に分けます。編集欄には最低 24 列を確保し、サイドバーよりも操作欄を優先します。

```js
const plan = ui.arrange(ui.region(), "columns", 2, [
  { min: 12, max: 16, priority: 1 },
  { min: 24 },
  { min: 10, max: 10, priority: 2 },
]);
ui.clear();
if (plan.fits) {
  const [sidebar, editor, actions] = plan.rects;
  if (sidebar.width) ui.region(sidebar).text(0, 0, "ファイル");
  ui.region(editor).text(0, 0, "下書き");
  if (actions.width) ui.region(actions).text(0, 0, "保存");
} else {
  ui.text(0, 0, "> 幅を広げてください");
}
```

幅が 35 列になるとサイドバーが消え、`plan.gap` は 1 セルになります。非表示の領域も配列内の位置を保ち、座標と寸法はすべて 0 です。24 列未満では `fits` が false になり、すべての領域が空になります。マウス操作にも同じ絶対座標を使えます。縦に並べる場合は `"rows"` を指定します。余ったセルは各領域の上限まで `weight` の比率で配分されます。

## 可変幅のレイアウトとテーマ

```js
import { Tidal, grid, row, box, text } from "tidal-kit";

const status = name => box({ paddingX: 1 }, text(name));
const board = grid({ columns: 3, minColumnWidth: 18, rowHeight: 3, gap: 1 },
  status("待機"), status("処理中"), status("完了"));
const chips = row({ wrap: true, gap: 2, lineGap: 0 },
  ...["Zig", "日本語", "Node", "TypeScript"].map(s => text(s)));

const ui = await Tidal.create(60, 4);
try {
  ui.draw(board, { theme: { fg: 0xe4edff, bg: 0x101421, accent: 0x94fbd8 } });
  console.log(ui.snapshot());
  console.log(ui.inspect(chips, { width: 16 }));
} finally {
  ui.destroy();
}
```

- grid は列数の上限を columns で指定し、minColumnWidth で収まる列数に減らします。rowHeight の省略時は行の高さを均等に分けます。領域に収まらない行は描画しません。
- row と column の wrap は子ごとに折り返します。flex の前に basis のセル数を予約できます。折り返し時は各行で余りを再配分します。lineSize は折り返した行の高さまたは列幅、lineGap は行間または列間です。justify は主軸、alignItems は交差軸に作用します。start、center、end を指定できます。
- theme には fg、bg、attrs、accent、surface、muted、edge を指定できます。子の theme は一部だけ変更できます。個別の fg、bg、attrs が最優先です。
- ui.inspect はレイアウトを計算して、表示される各ノードの kind、id、depth、x、y、width、height を返します。描画内容やフォーカス位置を変えません。ただし仮想リストの行コールバックは呼び出すため、副作用を持たせないでください。

### ラベル付き入力欄を揃える

`name.mjs` として保存し、`node name.mjs` で実行します。入力欄をクリックするとカーソルが移動します。空白以外を入力して Enter で確定、Esc で中止します。幅を狭めるとラベルが入力欄の上に移ります。

```js
import { Focus, runApp, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const focus = new Focus(), name = new LineEditor();
await runApp({
  mouse: true, focus: true,
  draw(ui, { stop }) {
    ui.clear();
    const pane = ui.region({ x: 2, y: 1, height: 3 });
    const row = pane.formRow("名前", {
      labelWidth: 8, minInput: 10, reserveMessage: true,
      status: !name.canSubmit ? "invalid" : name.value.trim() ? "valid" : "normal",
      message: name.canSubmit ? "Enter で確定 · Esc で中止" : "入力を修正してください",
    });
    pane.region(row.input).draw(view(name, {
      id: "name", onSubmit() { if (name.value.trim()) stop(); },
    }), { focus });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") stop();
    else focus.dispatch(event);
  },
});
```

複数行で `labelWidth` の最小幅を揃えると入力開始位置が揃います。`minInput` の既定は 12 セルです。`reserveMessage` を指定すると `normal`、`pending` (~)、`valid` (+)、`invalid` (!) の状態が変わっても入力欄が動きません。同じ配色にするには両方の描画に `theme` を渡します。

`pane.measureFormRow(pane.width, 0, "名前", options).height` で描画せずに必要な高さを取得できます。実際の配置を求めるには使用可能な高さを渡します。狭い画面では `stacked`、`labelClipped`、`messageClipped` を確認します。4 個の矩形（`label`、`input`、`message`、`marker`）は、`x` と `y` を指定した場合も行の左上を原点とします。描くのは入力欄の周囲だけです。ポインターの絶対座標はそのまま `Focus` に渡します。ラベルとメッセージは各 1 行、合計で UTF-8 の 1 MiB までです。

**複数の入力欄**で同じ `Focus` を使う場合は、すべての部品をまとめて 1 回の `draw(tree, { focus })` で描きます。呼び出すたびにクリックの対象と Tab 順がすべて置き換わるためです。次の例では各行でラベルを先に描き、入力欄を重ねます。クリックまたは Tab で移動し、両方に空白以外の値を入れて Enter で確定します。Esc で中止します。

```js
import { Focus, runApp, stack, text, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const focus = new Focus();
const fields = ["From", "To"].map(id => ({ id, editor: new LineEditor() }));
await runApp({
  mouse: true, focus: true,
  draw(ui, { stop }) {
    if (ui.height < 2) return ui.draw(text("Need two rows"), { focus });
    const height = Math.min(3, Math.floor(ui.height / fields.length));
    const rows = fields.map(({ id, editor }, i) => {
      const opts = { labelWidth: 6, minInput: 10, reserveMessage: true,
        message: editor.canSubmit ? "Tab · Enter · Esc" : "Edit rejected input" };
      const { input } = ui.measureFormRow(ui.width, height, id, opts);
      return stack({ y: i * height, height },
        view((screen, bounds) => screen.region(bounds).formRow(id, opts)),
        view(editor, { id, ...input, onSubmit() {
          if (fields.every(f => f.editor.canSubmit && f.editor.value.trim())) stop();
        } }));
    });
    ui.draw(stack({}, ...rows), { focus });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") stop();
    else focus.dispatch(event);
  },
});
```

### ショートカットを 1 行に収める

`draw` 内で領域の先頭行を置き換えます。`ui.hints` に領域内の座標と寸法を渡すこともできます。優先度の高い項目から場所を確保し、同じ優先度なら先の項目を優先します。表示順は元の配列と同じです。

```js
const items = [
  { key: "↑↓", label: "上下に移動", compact: "移動" },
  { key: "Enter", label: "開く", priority: 2 },
  { key: "Esc", label: "キャンセル", compact: "", priority: 1 },
];
const footer = ui.region({ y: ui.height - 1 });
const layout = footer.hints(items, { align: "center", key: { fg: 0x69e1e5 } });
```

`compact` の省略時はラベル全体が必要です。`""` ならキーだけでも表示します。`gap` は希望する間隔（既定 2、最小 1）、`key` と `label` はそれぞれの書式です。上限は 64 項目、UTF-8 で合計 1 MiB、優先度は 0～255 です。

`ui.measureHints(width, items, options)` で描画せずに同じ配置を取得できます。`layout.shown` は表示数、`layout.width` は使用幅です。`layout.spans` で幅 0 の項目は非表示です。フッター行では `layout.hit(event.x - footer.x)` が元の添字または `null` を返します。キーとクリックの処理はアプリ側で行います。`pressed` に添字を渡すと強調できます。押している間に対象が移動・変更されたらクリックを取り消してください。

### ショートカットを複数行に折り返す

同じ項目を `ui.hintBar` や領域の `hintBar` に渡せます。`minimal`、`keycaps`、`segmented`、`floating`、`toolbar` は同じ方法でクリック位置を判定します。`floating` は 3 行、`toolbar` は 2 行必要で、足りない場合は `keycaps` に切り替わります。

```js
const pane = ui.region({ y: Math.max(0, ui.height - 4) });
const theme = ui.themePreset("harbor");
const options = { theme, variant: "floating", wrap: true, primary: 1, trailing: 2 };
const plan = pane.measureHintBar(pane.width, pane.height, items, options);
const barLayout = pane.hintBar(items, options);
```

実際に選ばれた形式は `plan.variant` で確認できます。描画で置き換わるのは先頭から `plan.frame.height` 行だけです。`barLayout.slots` は入力順のローカル座標を保持します。`barLayout.hit(event.x - pane.x, event.y - pane.y)` は 0 始まりの添字を返し、隙間、枠、無効な項目では `null` を返します。`hovered`、`selected`、`focused`、`pressed` に添字を指定しても配置は変わりません。

`primary: 1` は 2 番目のキーとラベルを選択状態にせず強調します。`trailing: 2` は 3 番目以降の項目を右寄せにし、それより前の項目を左寄せにします。全体を中央寄せにするには `trailing` を省き、`align: "center"` を指定してください。実際の背景色は `barLayout.background` で確認できます。

先頭の項目が `Space Play` と `Space Pause` に切り替わるときは、`reserve: [11]` で次の項目の位置を保てます。入力順に、各項目の余白を除いた幅をセル数（0〜8192）で指定します。0 または省略した項目は内容に合わせます。短い項目の後に残る空きはクリックに反応しません。幅が足りない場合は指定をまとめて解除し、項目と説明の表示を優先します。

`padding` は項目の左右に余白を設けます。`keycaps` ではキーと説明の間にも同じ余白を加えます。`padding: 0` で余白を、`separator: ""` で区切り文字をなくせます。区切り文字も 1 MiB の上限に含まれます。`key`、`label`、`surface`、`divider` で書式を上書きできます。独自に描画するときは `ui.designStyle("keycap", { theme, focused: true })` で前景色、背景色、文字属性を取得できます。古い Wasm では `ui.supportsHintBar` と `ui.supportsDesign` で対応状況を確認してください。

計測と再描画で同じ項目を無効にするため、`disabled` には配列または `Set` を渡してください。

端末で使う場合は `runApp({ images: "auto", draw })` で画像を有効にします。専用の `PixelSurface` を一度だけ作り、フレームごとに再利用します。`presentHintBar` はまずセルに描画し、対応する端末では高解像度の画像を重ねます。戻り値はクリック判定に使えるセル単位の配置です。画像を重ねる際にサーフェスのサイズと内容が変わることがあります。ヘッドレス環境、未対応の文字、ピクセルのクリップ内での描画ではセル表示が残ります。

```js
import { PixelSurface } from "tidal-kit/pixels";

const layer = await PixelSurface.create(1, 1);
function drawFooter(pane) {
  return layer.presentHintBar(pane, items, options);
}
```

アプリ終了時に `layer.destroy()` を呼び出します。

同じ行数と列数に合わせた `PixelSurface` では、まずピクセル描画を試し、必要に応じてセル描画に切り替えます。

```js
const cellWidth = 10, cellHeight = 24;
const pixels = surface.supportsHintBar
  ? surface.hintBar(items, { ...options, cellWidth, cellHeight,
      width: pane.width * cellWidth, height: pane.height * cellHeight })
  : null;
if (pixels === null) pane.hintBar(items, options);
```

字形が見つからない場合や文字が小さすぎる場合は、画像を変更せずに `null` を返します。`pixels.cells.shown === 0` は処理が成功しても表示できる項目がなかったことを示します。`pixels.rect(pixels.cells.frame)` はローカルのセル座標をピクセル単位の絶対座標に変換します。`pixels.hit(x, y)` は描画時のクリップ範囲内で判定します。

### ヘルプ欄にすべてのショートカットを表示する

上のバーと同じ `items` と `theme` を使います。ガイドは領域を消去し、バーに収まらなかった項目も含め、宣言順に説明の全文を折り返して描きます。`first` は描画をまたいで保持します。移動キーを押すたびに `event.code` を `scrollHelp` に渡して再描画を依頼します。入力ごとに計測するため、次の描画までに何度キーを押してもその分だけ移動できます。

```js
let first = { item: 0, line: 0 };
function drawHelp(pane) {
  return pane.hintGuide(items, { first, system: { theme } });
}
function scrollHelp(pane, code) {
  const page = pane.measureHintGuide(pane.width, pane.height, items, { first });
  if (!page.rows) return;
  first = { up: page.previous, down: page.next, page_up: page.pageUp,
    page_down: page.pageDown, home: { item: 0, line: 0 }, end: page.last }[code] ?? first;
}
```

位置は 0 始まりです。1 項目が領域の高さを超えるときは `line` でその中を移動します。高さを 0 にして計測すると、必要な行数が `totalRows` で分かります。`disabled` にはバーと同じ配列や Set を渡せます。キーにはシステムの `title`、説明には `body` のスタイルを使います。古い Wasm を読み込む場合は `ui.supportsHintGuide` で対応を確認します。

### ANSI 付きログを 1 行表示する

`ui.ansiLine` は 1 MiB までの文字列または UTF-8 の `Uint8Array` を受け取り、最初の LF まで描いて、描画したセル数を返します。`ansiWidth` は表示範囲で切る前の行幅を測ります。どちらも `tabStop` の倍数の位置までタブを展開します。既定値は 4、範囲は 0～255 で、0 は 1 として扱います。

```js
const line = "\x1b[1;38;2;255;180;90mWARN\x1b[0m\t海";
const pane = ui.region({ y: 1, height: 1 });
const scroll = Math.max(0, pane.ansiWidth(line) - pane.width);
pane.ansiLine(0, 0, line, { scroll, colors: "foreground", bg: 0x121624 });
```

`scroll` と `maxWidth` はセル単位です。全角文字が端で半分だけ見えるときは、同じ書式の空白を描きます。書式を変更できるのは SGR だけです。リンク先の URI やクリップボード操作など、他の端末命令は読み飛ばします。色や装飾で文字を隠すことはできるため、信頼できないログには `colors: "plain"` を指定し、アプリ側で `fg`、`bg`、`attrs` を決めてください。`"foreground"` は背景色と反転属性を保ち、既定の `"all"` は色と属性の変更を許可します。通常の `ui.text` は SGR を解釈しません。

#### 長いログ行を横スクロールして検索する

v2.0.0 でも `ui.ansiLine` で 1 行を描けます。索引を使って検索するには、[現在のチェックアウトを導入](#目的別の作例)してください。

同じ行を繰り返し横スクロールする場合は、`ui.indexAnsiLine` で一度だけ索引を作り、フレームをまたいで使います。最初の LF までの内容がコピーされ、タブ幅が決まります。次の例では、行の先頭を表示し、次の段に検索結果の周辺を表示します。

```js
const entry = ui.indexAnsiLine("deploy\tregion=東\x1b[1m京\x1b[0m done", { tabStop: 8 });
try {
  const preview = ui.region({ width: 14, height: 2 });
  const hit = entry.find("東京");
  entry.draw(preview, { ellipsis: true, colors: "plain" });
  if (hit) entry.draw(preview, {
    y: 1, scroll: Math.max(0, hit.start - 2), highlight: hit, colors: "plain",
  });
} finally {
  entry.destroy();
}
```

`entry.find("東京", { backward: true })` は最後の一致を返します。`caseSensitive: true` で `deploy` と `DEPLOY` を区別できます。両方とも既定値は `false` です。通常の検索だけに対応した古い Wasm でどちらかを有効にすると例外になります。

`entry.width` と `find` が返す範囲は、スクロール前の表示列で数えます。終端の列は含みません。検索では装飾や非表示の制御命令を読み飛ばし、展開したタブを空白として扱います。大文字と小文字の照合には Unicode の単純ケースフォールディングを使います。検索語は UTF-8 で 512 バイトまでです。空の検索語や一致しない場合は `null` が返ります。

一致範囲をそのまま `highlight` に渡すと、基本の文字色と背景色を入れ替えて属性を解除します。範囲に `fg`、`bg`、`attrs` を追加して変更できます。`ellipsis: true` では右に続きがあるときに末尾のセルに … を描きます。描画先は作成元の画面とその領域です。画面を破棄すると索引も解放されます。旧版の Wasm を使う場合は `ui.supportsIndexedAnsiLine` で対応を確認してください。単発の描画には `ansiLine` を使えます。

### セルと入力位置を確認する

`ui.graphemes("क्षि👩‍💻\r\n")` は Unicode 17 の拡張書記素クラスタ（UAX #29）に分割し、`["क्षि", "👩‍💻", "\r\n"]` を返します。画面でも領域でも先頭の U+FEFF を含め、元の文字列を保持します。単独の UTF-16 サロゲートや UTF-8 で 1 MiB を超える入力では `RangeError` になります。1 クラスタが複数の表示文字になることもあります。セル数の計算には `ui.measure` を使います。

`ui.fittedWidth(text, limit)` は先頭から文字を分割せずに収まる分のセル数を返します。上限の既定値は画面または領域の幅です。たとえば `ui.fittedWidth("A海", 2)` は 1 です。

`ui.cellAt(x, y)` は `{ text, width, fg, bg, attrs }` のコピーを返します。モノクロでも色は元の RGB 値です。全角文字の後半セルは空文字列で幅 0、範囲外や描画待ちの高解像度画像のセルは `null` です。差分や画像の描画待ち状態は変わりません。`TestScreen` では上の入力例のように `await screen.render()` の後に `screen.cellAt` と `screen.textCursor` を確認できます。

フォーカス中の `LineEditor` は表示した入力位置に端末の非表示カーソルを移動します。別のレイヤーが入力位置を覆うと、自動指定を解除します。フォーカスが外れるとカーソル用のセルも文字の表示に使います。対応する端末では IME の候補ウィンドウがこの位置に追従します。変換処理は端末側が担当します。独自の入力欄では描画時に `ui.setTextCursor(x, y)` を呼び、フォーカスが外れたら `ui.clearTextCursor()` で解除します。`ui.textCursor` は指定位置または `null` を返します。領域内の座標は左上が原点で、解除も領域内だけに作用します。画面のクリアやサイズ変更で指定は解除されます。再描画や入力位置の変更時には位置指定の命令が 1 つ加わり、変化のないフレームでは何も送信しません。

### 配色を切り替える

`themes.dusk` は夕暮れの配色、`themes.highContrastDark` と `themes.highContrastLight` は高コントラストの配色です。`themes.default` は従来の `defaultTheme` と同じです。次の例では Enter で明暗を切り替え、Tab で「Quit」に移動して Enter で終了します。

```js
import { box, button, Focus, progress, runApp, text, themes } from "tidal-kit";

const focus = new Focus();
let dark = true;
await runApp({
  mouse: true,
  draw(ui, { stop }) {
    const theme = dark ? themes.highContrastDark : themes.highContrastLight;
    ui.draw(box({ paddingX: 1 },
      text("Archive · 65%"),
      progress(0.65),
      button(dark ? "Use light" : "Use dark", {
        id: "contrast", onActivate() { dark = !dark; },
      }),
      button("Quit", { id: "quit", onActivate: stop }),
    ), { theme, focus });
  },
  onEvent(event) { focus.dispatch(event); },
});
```

画面全体には `ui.draw(tree, { theme })`、一部だけには `column({ theme: themes.dusk }, ...)` を使います。React では `<Column theme={themes.dusk}>`、Solid では `column({ theme: themes.dusk }, ...)` と書けます。どちらも各アダプターから `themes` を読み込めます。プリセットは変更できません。色を調整するには `{ ...themes.dusk, accent: 0xffdfaa }` のようにコピーします。

高コントラストの 2 配色は、RGB と標準の xterm 256 色で文字を 7:1 以上、枠と進捗バーを 3:1 以上にしています。無効なボタン、入力欄、ピッカー、スライダーはコントラストを保つため斜体で示します。他の配色では減光します。モノクロで `theme` だけを使う場合も減光します。独自ビューでは `bounds.disabled` を使って表示を切り替えます。独自配色ではコントラストを再確認してください。`edge` を指定すると枠と進捗バーの背景に使われ、進捗部分は `accent` になります。`surface` はボタンと選択範囲の背景です。`view(editor, { id: "query" })` 内の `LineEditor` にも配色が引き継がれます。モノクロでもフォーカス中のボタンとカーソルは反転、選択部分は下線で区別できます。`SessionView` は独自の `"light"`、`"dark"` を使います。

独自の色を使う場合は、配色を変更するたびに画面または領域で一度だけテーマを作成します。

```js
const theme = ui.themeFromColors({ bg: 0xfffaf5, fg: 0x393334, accent: 0xdd6143, highContrast: true });
ui.draw(tree, { theme, focus });
```

戻り値は変更できないテーマです。`bg` を維持し、必要に応じて `fg` と `accent` を調整します。RGB と xterm のインデックス色で、文字色は `bg` と `surface` の両方に対して 4.5:1 以上、進捗バーの塗りと背景は 3:1 以上になります。`highContrast: true` では文字色が 7:1 以上、枠と `bg` が 3:1 以上になります。指定の背景色で条件を満たせない場合は `RangeError` になります。より明るい背景か暗い背景を指定してください。

### 入力欄でデザインシステムを共有する

現在のチェックアウトでは `LineEditor`、`TextArea`、`Picker` に同じ `system` を渡せます。次の例では検索欄を使える状態に保ち、メモの編集欄を無効にします。`ui.designSystem` の `theme` を省略すると Harbor になります。

```js
import { Attr, Tidal, themes } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const ui = await Tidal.create(24, 6);
try {
  const system = ui.designSystem({
    theme: themes.highContrastDark,
    styles: { field: { add: Attr.bold } },
  });
  const query = new LineEditor();
  const note = ui.textArea({ value: "東京" });
  query.draw(ui, { system, placeholder: "Search notes" });
  note.draw(ui, { system, y: 1, disabled: true });
  console.log(ui.snapshot());
} finally {
  ui.destroy();
}
```

`field` の指定は、選択範囲、カーソル、無効状態の装飾の後に適用します。単行の入力欄は先頭の 1 行だけが対象です。`system` で高コントラストの配色を使うと、モノクロでも無効な入力欄を斜体で示します。文字だけのスナップショットには装飾が残らないので、`ui.cellAt(0, 1).attrs` で確認できます。

直接描画では `disabled` でカーソルが消えます。入力イベントは有効な部品だけに渡してください。`view(editor, { id, disabled })` では `Focus` が振り分けます。描画時には `theme` と `system` のどちらかを指定します。`note.supportsStyled` でネイティブの描画機能の有無を確認できます。ワークスペース対応の旧 Wasm では `restyle` があれば装飾に使います。

### 使用率を色で示し、詳細をスクロールする

配色が決まったら色の配列を一度だけ作ります。ここでは描画中の画面 `ui`、0～100 の整数の使用率、0 以上のスクロール行数を使います。

```js
const heat = ui.colorScale([0x102542, 0xffc447], 101);
const details = "The CPU limit was exceeded for three consecutive checks.";

function drawLoad(percent, scroll) {
  const bg = heat[percent];
  ui.text(0, 0, `CPU ${String(percent).padStart(3)}%`, { bg, fg: ui.ink(bg) });
  const pane = ui.region({ y: 1, width: 20, height: 2 });
  const last = Math.max(0, pane.wrappedHeight(details) - pane.height);
  pane.clear();
  pane.wrappedText(details, { offset: Math.min(scroll, last) });
}
drawLoad(83, 1);
```

- `colorScale(stops, size)` は 1～256 色を OKLab で等間隔に補間し、1～65,536 個の RGB 値を `Uint32Array` で返します。`ink(bg, dark, light)` は背景とコントラストが高い方の文字色を選びます。既定の候補は黒と白です。`contrastRatio(fg, bg)` で 1～21 の比を確認できます。どちらも現在の色モードを使い、末尾に `"rgb"`、`"indexed"`、`"mono"` を指定することもできます。インデックス色では標準の xterm 配色で計算します。モノクロでは暗い候補を選び、比は不明のため `null` です。
- 色相を変えるには `const tone = ui.oklchFromRGB(0x69e1e5)` で変換し、`ui.oklchToRGB({ ...tone, h: tone.h + 30 })` で 30 度回転させます。色相は 360 度で一周し、sRGB に収まらない場合は彩度を下げます。スライダーには `ui.oklchMaxChroma(tone.l, tone.h)` で無彩色から連続する彩度の上限を求めます。青の付近ではさらに彩度を上げると再び色域内に入る場合があるため、任意の色の判定には `ui.oklchInGamut(tone)` を使います。`const { index, color } = ui.indexedColor(0x69e1e5)` で表示モードに関係なく xterm の固定パレット番号と対応する RGB 値を確認できます。
- `wrappedHeight(text, width, { maxRows, wrap })` は折り返し後の行数を数えます。幅の既定値は領域の幅です。`wrappedText(text, { x, y, width, height, offset, wrap, fg, bg, attrs })` は空行を含む描画行数を返し、余ったセルは変更しません。既定の `"word"` は折り返し位置の空白を省きます。字下げを維持するには両方に `"glyph"` を指定します。CR・LF・CRLF で改行し、末尾の改行による余分な行は加えません。領域より幅の広い文字は `…` になります。
- 両方に `{ wrap: "prose" }` を渡すと、句読点や閉じ括弧、小書きの仮名ができるだけ行頭に来ないように折り返します。折り返し位置の空白は省きます。例えば `ui.document("海辺。明日", 4, { wrap: "prose" })` では `海`、`辺。`、`明日` の 3 行になります。`doc.reflow(width)` で幅を変えても設定は維持されます。`doc.reflow(width, { wrap: "word" })` で既定の設定に戻せます。

### 不規則な間隔の測定値を描く

`draw(ui)` で実際の測定時刻（秒）を横軸に取ります。縦軸は描画範囲を降順にして大きな信号ほど上に置き、欠測時は線を切ります。点字の座標は 1 セルあたり横 2 点、縦 4 点です。

```js
ui.clear();
const plot = ui.region({ x: 4 });
if (plot.width && plot.height >= 3) {
  const time = plot.scale(0, 60, 0, 2 * plot.width - 1);
  const signal = plot.scale(1, 100, 4 * plot.height - 1, 0, "log");
  const seconds = [0, 4, 8, 19, 23, 41, 60];
  const readings = [2, 70, 22, NaN, 4, 32, 9];
  let lastX = 0, lastY = 0;
  for (const p of time.points(signal, seconds, readings)) {
    const x = Math.round(p.x), y = Math.round(p.y);
    plot.line(p.move ? x : lastX, p.move ? y : lastY, x, y);
    lastX = x;
    lastY = y;
  }
  for (const tick of signal.ticks(3)) {
    const dot = signal.project(tick);
    if (dot !== null) ui.text(0, Math.floor(dot / 4), String(tick));
  }
}
```

クリック時に `time.nearest(seconds, 2 * (event.x - 4) + 0.5)` を呼ぶと、表示範囲内で画面上の距離が最も近い元データの添字を取得できます。該当なしは `null`、同距離なら先頭の添字です。欠測値も選択できます。時刻は有限値を昇順（重複可）で渡します。どちらのメソッドも呼び出しごとにデータをコピーして検証するので、大量のデータでは型付き配列を推奨します。

`time.points(signal, seconds, readings)` には同じ画面の軸を使います。x 座標を丸めた各列から先頭、最小、最大、末尾の最大 4 点を元の順で残します。各点には変換後の `x`、`y`、元の添字 `index` と、新しい線の始まりを示す `move` が入ります。同じ列に複数の線がある場合、短い線が省かれることがあります。添字を横軸にする `ui.trace` の場合は、`Brush` を同期してから `brush.setDirectional(first, end, true)` で選択範囲の先頭にカーソルを置けます。末尾に置くには `false` を指定します。`end` 自体は範囲に含みません。

直近の描画で作った `time` を保持すると、`time.invert(2 * (event.x - 4) + 0.5)` でクリックした列の中心を秒に戻せます。表示サイズが変わったら軸を作り直します。入力と出力の各区間には異なる有限の端点が必要です。既定は線形で、対数軸では入力区間の両端を正にします。

`project` と `invert` は範囲外や非有限の値に対して `null` を返します。`projectMany` と `invertMany` は配列、`Float32Array`、`Float64Array` のいずれかで最大 1,048,576 個の数値を受け取り、該当する位置を `NaN` にした新しい `Float64Array` を返します。`ticks(capacity)` は入力区間の向きに沿って目盛りの値を返します。既定は 6 個まで、最大 256 個です。

## モーダルとフォーカス

```js
import { runApp, stack, modal, button, text, Focus } from "tidal-kit";

const focus = new Focus();
let open = false;
const close = () => { open = false; focus.invalidate(); };
await runApp({
  mouse: true,
  draw(ui) {
    const base = button("Help", { id: "show", width: 12, height: 1,
      onActivate: () => { open = true; focus.invalidate(); } });
    const popup = modal({ id: "help", anchor: "show", width: 40, height: 5,
      placement: { side: "below", policy: "around" },
      dismissOnOutsidePress: true, onDismiss: close },
      text("Tab / Shift+Tab    Move"),
      text("Enter              Activate"),
      button("Close", { id: "close", onActivate: close }));
    ui.draw(stack({}, base, ...(open ? [popup] : [])), { focus });
  },
  onEvent(e, { stop }) {
    if (focus.dispatch(e)) return;
    if (e.type === "key" && e.text === "q") stop();
  },
});
```

### ヘルプを閉じて元のボタンに戻る

Tab、Enter で Review を開き、もう一度 Tab、Enter で Help を開きます。Esc で Help ボタンに戻り、もう一度 Esc を押すと最初の画面の Review ボタンに戻ります。Help を表示している間も外側のダイアログはツリーに残します。

```js
import { Focus, button, column, modal, runApp, stack, text } from "tidal-kit";

const focus = new Focus();
let depth = 0;
function show(next) {
  focus.invalidate();
  depth = next;
}

await runApp({
  mouse: true, focusedInput: true,
  draw(ui, { stop }) {
    const home = column({},
      button("Quit", { id: "quit", onActivate: stop }),
      button("Review", { id: "review", onActivate: () => show(1) }));
    const actions = column({},
      button("Cancel", { id: "cancel", onActivate: () => show(0) }),
      button("Help", { id: "help", onActivate: () => show(2) }));
    const help = modal({ id: "tips", width: 26, height: 5, onDismiss: () => show(1) },
      text("Esc returns to Review"),
      button("Close", { id: "close", onActivate: () => show(1) }));
    const review = modal({ id: "review-dialog", width: 34, height: 9, onDismiss: () => show(0) },
      stack({}, actions, ...(depth === 2 ? [help] : [])));
    ui.draw(stack({}, home, ...(depth ? [review] : [])), { focus });
  },
  onEvent(event) { focus.dispatch(event); },
});
```

親に属するダイアログは例のように入れ子にします。同じ階層のダイアログは別々に履歴を持ちます。特定のレビューに属する Help を同じ階層に置く場合は、`JSON.stringify([reviewInstance, helpInstance])` のように親を含む安定した ID を使い、レビューを入れ替えるときに親の ID を変えます。React の key を使う場合もダイアログの `id` を指定します。

操作や文書を切り替えるときは `focus.invalidate()` を呼びます。フォーカス先は記憶しますが、描画結果が同じでも受信途中の貼り付けや左ボタン押下の通知は破棄します。`focus.dispatch` には元のイベントを渡します。進捗の更新だけなら再描画だけで十分です。`runApp` は入力後に再描画を要求します。非同期の変更後は保存しておいた `frame.redraw()` を呼んでください。

### 領域と座標

自作の描画関数では `const pane = ui.region(bounds)` として、`pane.text(0, 0, "処理中")` のように領域内の左上を原点に描けます。`pane.region({ x: 2 })` でさらに 2 列内側から始まる領域を作れます。`pane.x` と `pane.y` は画面上の絶対座標です。`pane.draw(tree)` の子ビューにも元の画面と絶対座標の bounds が渡るため、子の描画関数でも `ui.region(bounds)` を使ってください。`pane.inspect(tree)` と `Focus` も絶対座標を返します。全角文字が端に収まらない場合はその直前で描画を終えます。描画済みの全角文字の片側を上書きすると、領域の境界をまたぐ場合ももう片側を空白にします。

`focus.bounds()` でフォーカス中の部品、`focus.bounds("save")` で指定した部品の配置を、再描画せずに取得できます。戻り値は直前の描画で表示領域内に収めた矩形のコピーで、座標は画面の左上を基準にします。非表示、無効、モーダルの対象外なら `undefined` です。部分的に隠れた部品では見えているセルだけがクリックに反応します。画面のサイズ変更や破棄の後は、フォーカス先の ID を記憶したまま、次の描画まで古い配置への操作を無視します。

`handle` を持つコントローラーを `view` に渡す場合は一意な `id` を指定します。表示だけなら `focusable: false` にします。`pointerOnly: true` では必ず `id` が必要です。

### 文字を残したまま行を強調する

一覧を描いた後、選択行に色を重ねます。下線も付けるとモノクロでも区別できます。`Attr` は `tidal-kit` から読み込みます。

```js
pane.restyle({ y: selectedRow, height: 1, bg: 0x247fac, opacity: 96,
  add: Attr.underline, remove: Attr.dim });
```

`ui.restyle(options)` と `pane.restyle(options)` では領域内の `x`、`y`、`width`、`height` を指定できます。省略すると領域全体が対象です。`fg` や `bg` を省略すると元の色を維持します。`opacity` は 0〜255 の整数（既定値 255）で、色にだけ作用します。属性は `remove` で外してから `add` で追加します。半透明の色が重なって濃くならないよう、毎回元の行を描いてから強調してください。

片側しか収まらない全角文字、画像用に予約したセル、入力カーソルの位置は変わりません。領域は呼び出すたびに現在の画面内に収めます。空の領域には何も描きません。古い Wasm を使う場合は `ui.supportsRestyle` を確認してください。

### 変化しない背景を保存する

描画のたびに `drawHeader(ui, count)` を呼びます。件数を書き込む前に、書式付きのセルをサイズごとに保存します。空白も復元するため、件数の桁が減っても古い数字が残りません。

```js
let header;
function drawHeader(ui, count) {
  const pane = ui.region({ height: 3 });
  if (header && header.width === pane.width && header.height === pane.height) {
    pane.drawLayer(header);
  } else {
    header?.destroy();
    pane.panel(0, 0, pane.width, pane.height);
    pane.text(2, 1, "Queue", { maxWidth: Math.max(0, pane.width - 3) });
    header = pane.captureLayer();
  }
  pane.text(8, 1, String(count), { maxWidth: Math.max(0, pane.width - 9) });
}
```

`ui.captureLayer(bounds)` と `pane.captureLayer(bounds)` は領域内の指定範囲をコピーします。省略時は領域全体が対象です。画面のサイズが変わっても、保存したレイヤーの `width`、`height`、絶対座標の `bounds` は変わりません。空の範囲も保存できます。表示待ちの高解像度画像を含む範囲では例外が発生します。

`pane.drawLayer(layer, { sourceX: 2, sourceY: 1, x: 0, y: 0, width: 10, height: 2 })` で一部を等倍で描画できます。途中で切れる文字は飛ばします。描画先の入力カーソルは動きません。`skipSpaces: true` なら背景色付きでも単独の半角スペースを透過できます。

レイヤーは保存した画面とその領域でのみ使えます。内容や配色が変わったら作り直し、不要になったら `layer.destroy()` で解放します。残ったレイヤーは画面の破棄時に解放されます。古い Wasm では `ui.supportsLayers` を確認してください。

### 再描画を待たずに連続入力する

外部から受け取った値は代入前に `LineEditor.isValid(text, maxBytes)` で確認できます。既定は UTF-8 で 8,192 バイトまでです。不正な文字列を代入すると例外になり、選択範囲と履歴を残して確定を止めます。入力や貼り付けに不正な制御文字、双方向制御の上書き文字、非文字、単独の U+200C が含まれると編集全体を拒否します。ペルシア語などで使う U+200C は対応するアラビア文字の直後、または結合記号を 2 個まで挟んだ位置で使えます。貼り付けた改行とタブは空白に変換します。ZWJ を含む絵文字も入力できます。`LineEditor` は画面なしで使え、移動は実行環境の `Intl.Segmenter` に従います。Unicode のバージョンによっては `TextArea` や `ui.graphemes` と境界が異なります。描画時に長い文字列のまとまりは分割され、単独の結合記号や接合子は置換される場合があります。双方向の並べ替えは行いません。

非同期の候補取得では、送信前に `const revision = query.revision` を保存し、同じ `LineEditor` で `query.revision === revision` のときだけ結果を反映します。この bigint は同じ内容でも、編集の確定、代入、取り消し、やり直しのたびに変わります。カーソル移動、範囲選択、編集の拒否では変わりません。候補の確定前には `query.canSubmit` も確認します。

端末から複数のキーが一度に届くことがあります。入力欄のインスタンスと ID は使い続けてください。`LineEditor` は値が変わると `onEdit` を、修飾キーなしの Enter で `onSubmit` を呼びます。編集を拒否したり貼り付けが途中で切れたりすると、復旧するまで確定を止めます。`TextArea` は編集を受け付けると `onEdit` を呼び、Enter で改行します。いずれも同期コールバック内で入力欄から直接値を読みます。

```js
import { Focus, Tidal, column, text, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const ui = await Tidal.create(40, 3);
const focus = new Focus();
const query = new LineEditor({ maxBytes: 512 });
let submitted = "";
const tree = () => column({},
  view(query, {
    id: "find", height: 1,
    onEdit() { focus.invalidate({ ui, tree }); },
    onSubmit() { submitted = query.value; },
  }),
  text(query.value ? "Press Enter to search" : "Type a query"),
);
try {
  ui.draw(tree(), { focus });
  for (const ch of "海辺") {
    focus.dispatch({ type: "key", code: "char", text: ch, shift: false, ctrl: false, alt: false });
  }
  focus.dispatch({ type: "key", code: "enter", text: "", shift: false, ctrl: false, alt: false });
  console.log(submitted); // 海辺, before the next frame
} finally {
  ui.destroy();
}
```

React と Solid ではアダプターが自動で処理します。自分で描画ループを組む場合、`focus.invalidate({ ui, tree })` で古い操作を止めつつ、同じダイアログ内に見えている同じ入力欄で編集を続けられます。直前に描いた領域内で最新の配置を確認します。待機中のキーごとにツリーと表示行の生成関数を呼ぶことがあるため、副作用を含めないでください。描画関数の実行、スクロール位置の変更、画面の更新予約は行いません。次の描画は通常どおり要求します。

文書や操作の切り替え時は引数なしの `focus.invalidate()` ですべての入力を止めます。`value` に代入すると `inputKey` が変わります。コールバックを使う前に描き直してください。独自のラッパーでは `get inputKey() { return editor.inputKey; }` で連続入力に対応できます。`onEvent` で入力を捕捉する欄やポインター操作に対応した仮想行内の欄は再描画を待ちます。

### 部品の外までドラッグする

`focus.dispatch(event)` には受け取ったイベントをそのまま渡します。括弧付きペーストの受信中にフォーカス先やモーダルが変わると、元に戻っても `Focus` は文字を挿入せずイベントを消費します。`onEvent` には通常どおりペースト全体が届きます。手作りしたイベントやコピーしたイベントは現在のフォーカス先に届きます。

領域内に直接 `LineEditor` や `SessionView` を描画する場合、描画位置は領域内の相対座標、マウス入力は画面の絶対座標で指定します。非アクティブな領域には `focused: false` を渡すと、操作中の入力欄にカーソルが残ります。

ドラッグには同じ `Focus` とコントローラーを使い続け、`mouse: true` と `focus: true` を指定します。`view(editor, { id: "search", height: 1 })` のように配置した `LineEditor` や `SessionView` は、左ボタンの押下を処理すると、領域外でもドラッグとボタンを離す操作を受け取ります。ホイールはポインターの下の部品に届きます。`button: "none"` の移動は解放の取りこぼしとみなし、捕捉を解除してからポインターの下の部品にホバーを送ります。遅れて届いた解放でドラッグが確定することはありません。一方、ドラッグ中の `button: "none"` の解放は通常どおり処理します。独自のホストで捕捉を失った場合は `focus.cancelPointer()` を呼びます。キーボードのフォーカスは変わりません。

ボタンは既定で左ボタンを押した時点で実行します。`button("公開", { id: "publish", activateOn: "release", onActivate: publish })` とすると、同じボタンの上で離したときに実行します。`mouse: true` と `focus: true` を設定し、毎回同じ `Focus` にイベントを渡します。修飾キーなしの Enter と Space ではすぐに実行します。

リサイズでフォーカス中の部品が完全に画面外になると、ID を記憶し、`focus.id` は `undefined` になります。Enter や Space で別の部品を実行することはありません。画面を広げると復帰します。Tab、クリック、`focus.focus(id)` で別の部品も選べます。削除や無効化の場合は通常どおり別の部品に移ります。

画面の縮小や重なりで背景しか見えなくなっても、隣のボタンを誤って実行しないようフォーカスはそのままです。空白以外の文字が少なくとも 1 文字完全に見えるまで、クリック、実行、ボタンの `onEvent` を抑止し、`focus.hit` の対象からも外します。Tab での移動は可能です。互換性のため、ラベルが空文字列の場合は矩形全体が操作対象です。独自のボタンにはラベルを表示する `view` を推奨します。

ラベル全体が読める場合だけ実行するには、`onActivate` 内で `if (focus.buttonCaption("delete") === "full") removeItem();` と判定します。ラベルが途中で切れたり隠れたりしても、空白以外の文字が 1 文字以上完全に見えていれば `"partial"` です。読める文字がない場合、空ラベル、無効なボタン、存在しない ID、独自のビュー、古い配置では `"hidden"` を返します。直近のツリー内の重なりを使うため、その後の個別の描画は反映されません。

フッターには `button("F2 ヘルプ", { id: "help", pointerOnly: true, activateOn: "release", onActivate: help })` を置き、アプリ側で F2 キーにも `help()` を割り当てます。`pointerOnly` を指定したボタンや ID 付きの `view` は再描画しても入力欄からフォーカスを奪いません。Tab と `focus.focus(id)` では選べません。独自のビューで `onActivate` を使う場合は押下と解放を消費しないでください。フォーカスが移ると操作は取り消されます。

押すと自動でポインターを捕捉します。外にドラッグすると下線が消えて `focus.pressedId` が `undefined` になり、戻すと再び有効になります。外や別の部品に覆われた位置で離すと実行しません。キー入力、貼り付け、フォーカス喪失、リサイズ、ラベルや位置の変更、モーダルの切り替え、`focus.invalidate()` でも取り消します。処理が変わる場合は ID も変えてください。`onEvent` で押下か解放に true を返すと実行を抑止できます。無効なボタンは単色でも薄く表示します。

独自の部品では `capturePointer: true` で `onEvent` に絶対座標が届きます。ビューの `handle` が左ボタンの押下に true を返すと自動で有効になり、`capturePointer: false` で無効にできます。`focus.capturedId` で対象を確認できます。フォーカスの移動、部品の削除・無効化・完全な遮蔽、モーダルの切り替えで解除されます。`onPointerCancel()` またはコントローラーの `cancelPointer()` で一時状態を解除してください。エディターや区切り線、表を包む場合は `cancelPointer() { table.cancelPointer(); }` のようにこのメソッドも転送します。

ツリー全体を取り外すときは、コントローラーを解放する前に `focus.reset()` を呼びます。ドラッグを取り消し、クリックの対象と記憶していたフォーカスを消去します。画面の内容は変わりません。次の描画には同じ `Focus` を使えます。

- `stack` は子を順に重ね、各子の `x`、`y` は領域内の位置を示します。`modal` は最後に置き、同じ階層のダイアログには一意で安定した `id` を付けます。既定では中央に置きます。領域が縮むと位置指定したモーダルは内側に移動し、ほかの層は端で切れます。
- 手前のダイアログ内で Tab / Shift+Tab が循環し、外側のクリックは背面に届きません。閉じると元の層の入力先に戻ります。入力先が一時的にすべて隠れた層でも、最後の ID は記憶されます。
- 選択中のビューが Esc を処理すれば編集中の検索などを取り消せます。処理しない場合はダイアログの `onDismiss` を呼びます。ドラッグ中は先にキャプチャを解除します。閉じる操作の後は再描画まで入力を抑えます。自分で層を開いたり交換したりするときは `focus.invalidate()` で古い部品への入力を防ぎます。
- `button` のほか、`focusable: true` のノードも入力先になります。同じ領域内で一意の `id` が必要です。`disabled` は選択対象から外れます。`onEvent` が true を返すと既定の処理を省きます。`Focus` は 1 回の draw に渡すツリーごとに管理します。

- `stack` 直下の `modal` に `anchor` を渡すと、`x` と `y` の代わりに毎回その位置を基準にします。先に配置した表示中の部品の ID、画面上の点 `{ x, y }`、または矩形 `{ x, y, width, height }` を使えます。部品が消えた、無効になった、完全に隠れた、または 1 セルも確保できない場合は背面への入力を遮ったまま非表示になります。`onDismiss` を設定するか、部品と一緒に閉じてください。`dismissOnOutsidePress: true` なら枠の外で左ボタンを押すと閉じ、離す操作も背面に届きません。
- 自作のレイヤーには `ui.placePopup(bounds, anchor, { width, height, side, align, gap, policy })` を使えます。領域または矩形と、画面上の点または矩形を渡します。描画せず、絶対座標の `{ area, side }` または `null` を返します。`ui.region(area)` に描画できます。`side` は `"below"`（既定）、`"above"`、`"right"`、`"left"`。既定の `"flip"` は反対側も、`"around"` は四方向、`"fixed"` は指定方向だけを試し、`gap`（既定 0）を保って最も広く表示できる面を選びます。`align` は `"start"`（既定）、`"center"`、`"end"` です。
- `focus.hit(x, y)` はキャプチャ中もフォーカスを変えずに絶対座標のセルにある部品の ID を返します。隠れた部品、無効な部品、対象範囲外、または入力先の再計算待ちでは `undefined` です。
- 描画の記録には[現在のチェックアウト](#目的別の作例)が必要です。`tidal-kit` から `ViewRecorder` を読み込み、`const recorder = new ViewRecorder()` を一度作って `ui.draw(tree, { focus, recorder })` に渡すと、直前の描画を調べられます。`recorder.hit(x, y)` は絶対座標の入力先の添字、`recorder.pick(x, y)` は入力先がなければ装飾も含めた添字を返します。該当なしは `undefined` です。`recorder.records.find(r => r.focusSuspended)` で、画面から隠れてフォーカスが保留された部品を探せます。たとえば確認画面で「キャンセル」が収まらないとき、Enter で隣の「削除」を実行しないようにしています。本文や入力値は記録しません。ID は記録されるため、機密情報を含まない固定の名前を使ってください。

## ドラッグでペインの幅を変える

区切り線ごとに `Split` を一つ保持し、描画のたびに `layout` を呼びます。戻り値はそれぞれ独立した描画領域です。幅が足りない場合はプレビューだけを表示し、広げると元の比率に戻ります。

```js
import { runApp, Split, text } from "tidal-kit";

const split = new Split();
await runApp({
  mouse: true, focus: true,
  draw(ui) {
    const { first, divider, second } = split.layout(ui, {
      minFirst: 10, minSecond: 16, initialPercent: 35, narrow: "second",
    });
    first.draw(text("Files"));
    divider.clear(split.dragging ? 0x51e3c2 : 0x345574);
    second.draw(text("Preview · Q quit"));
  },
  onEvent(event, { stop }) {
    if (split.handle(event, true)) return;
    if (event.type === "key" && event.text === "q") stop();
  },
});
```

区切り線をドラッグするか、← → で 1 セル、Shift と併用すると 5 セルずつ移動します。Esc でドラッグを取り消し、Enter または中央クリックで初期値に戻します。`axis: "rows"` なら上下に分割し ↑ ↓ を使います。キーボード操作を受け付ける区切り線だけに `handle(event, true)` を使い、ほかには `handle(event)` で領域外のボタン解放やフォーカス変更も渡します。ダイアログを開くときは `split.cancelPointer()` でドラッグを取り消せます。

入れ子にする場合は別の `Split` に `second` や `ui.region(bounds)` を渡します。`split.position` は 1〜9999 の整数で、3500 は 35%、0 は初期値を表します。保存値を代入したら、次の入力を渡す前に再描画してください。

## 100 万行の仮想リスト

```js
import { Viewport, virtualList, text, runApp } from "tidal-kit";

const viewport = new Viewport();
await runApp({
  mouse: true,
  draw(ui) {
    ui.draw(virtualList({ count: 1_000_000, viewport }, (i, selected, width) =>
      text(String(i + 1), { fg: selected ? 0x69e1e5 : 0x999999 })));
  },
  onEvent(e) { viewport.handle(e); },
});
```

行は 1 セル高です。選択行を変更するのは描画前かイベント処理中にしてください。行の生成や描画を行う関数内でそのリストの `Viewport` を変更すると例外になります。表示される行だけをその場で作り、画面外のデータはライブラリに保持しません。各フレームで自動的に件数と高さを反映します。初回描画前に行位置を指定する場合は、先に `viewport.fit(count, rows)` を呼んでから `viewport.select(index)` を使います。選択が不要なら viewport の代わりに先頭行の first を渡せます。

絞り込み欄にフォーカスを残す場合は、`Focus` と `mouse: true` を使い、`virtualList({ id: "results", count, viewport, pointer: true }, renderRow)` と指定します。`focus.dispatch(e)` はクリックした行を選んでから `onActivate` を呼び、リスト上のホイール操作も処理します。リスト自体にフォーカスを移すには `focusable: true, onEvent: e => viewport.handle(e)` を使います。この場合はマウス操作も有効になります。マウス操作を `onEvent` で独自に処理する場合は `pointer: false` を指定してください。クリックしても自動で選択行は変わらず、リストの `onActivate` も呼ばれません。選択行が見えていれば Enter または Space で確定できます。

移動には `viewport.selected` を使います。Enter で確定する前に `viewport.activationIndex` が `null` でないことと、絞り込み欄の `canSubmit` を確認します。行がない場合や表示領域がゼロの場合、サイズ変更直後、描画が完了していない場合は確定できません。非表示にするにはリストの高さを 0 にします。

行を差し替えたら、同じ件数でも `viewport.fit(count, viewport.rows)` を呼んでください。古い表示へのクリックとそれに続く Enter を再描画まで無効にします。ダイアログは行の生成関数の外に配置すると、スクロール後も開いたままになります。表示領域がゼロになっても、ツリー内にあるダイアログは同じ `Focus` に属する背後の操作をブロックします。

## 描画命令の一括送信

```js
ui.batch([
  { op: "fill", x: 1, y: 1, width: 32, height: 4, bg: 0x181d29 },
  { op: "text", x: 2, y: 2, value: "計算中", bg: 0x181d29 },
  { op: "progress", x: 2, y: 3, width: 28, value: 0.75 },
]);
```

利用できる命令は text、fill、line、progress です。1 回 16,384 命令かつ UTF-8 の文字列は合計 1 MiB までです。コア側で処理量の上限を超えた場合も描画前に拒否されます。バッチには JS 側で命令を詰めるコストがあるため、少数の更新では直接呼び出しも比較してください。

## 描画ループ

`ui.render()` は前回との差分を ANSI / UTF-8 の `Uint8Array` で返し、次回の比較基準を更新します。無変更なら長さは 0 です。出力は独立したコピーなので、その後のリサイズや破棄で無効になりません。バイト列は生成順に送ってください。出力を捨てた場合は次回の描画前に `ui.invalidate()` を呼びます。

`ui.resize(cols, rows)` で寸法が変わると描画面が初期化されます。出力の混雑時は `stdout.writableNeedDrain` を確認してフレーム生成を休止できます。`runApp` はこの制御を行います。

## ブラウザとテスト

ブラウザでは `await Tidal.create(80, 24, wasmBytes)` のように検証済みの自前の Wasm バイト列またはコンパイル済み `WebAssembly.Module` を渡せます。省略すると同じディレクトリの `tidal.wasm` を読み込みます。`runApp` は Node 専用です。

ブラウザで直接読み込むには、`node_modules/tidal-kit` の次のファイルを同じディレクトリで配信します。`Tidal` は `./index.js` から、`PixelSurface` は `./pixels.js` から読み込みます。`PixelSurface` を使わない場合は末尾の 2 ファイルを省略できます。

```text
index.js abi.js input.js batch.js data-grid.js diff-view.js text-area.js picker.js tidal.wasm canvas.js pixels.js pixel.wasm
```

Vite など `?url` でアセットの URL を取得できるバンドラーでは、同梱の Wasm を明示的に渡せます。セルだけを描く場合はピクセル用の import と最後の行を省けます。

```js
import { Tidal } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import coreURL from "tidal-kit/tidal.wasm?url";
import pixelURL from "tidal-kit/pixel.wasm?url";

async function bytes(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`Wasm HTTP ${response.status}`);
  return response.arrayBuffer();
}
const ui = await Tidal.create(80, 24, await bytes(coreURL));
const image = await PixelSurface.create(320, 160, await bytes(pixelURL));
```

`?url` に対応していない場合は、同じバージョンのパッケージから Wasm ファイルを公開ディレクトリへコピーし、URL の import を `const coreURL = "/assets/tidal.wasm"` のようなパスに置き換えます。

esbuild でブラウザー向けの ESM を作る場合は、`?url` を使わず、生成した JavaScript と同じ場所に Wasm を置けます。`Tidal.create` と `PixelSurface.create` が自動で読み込みます。セルだけを描く場合は `pixel.wasm` は不要です。

```sh
esbuild main.ts --bundle --platform=browser --format=esm --target=es2022 --outfile=public/app.js
cp node_modules/tidal-kit/tidal.wasm node_modules/tidal-kit/pixel.wasm public/
```

ブラウザーでは `CanvasRenderer` を使います。端末用の `runApp`、`ImageDeck`、Kitty の圧縮には Node.js が必要です。Node.js 向けのバンドルは `--platform=node --format=esm --packages=external` で作成すると、インストール済みパッケージから Wasm を読み込めます。

バンドラーでは `tidal-kit/canvas` から `CanvasRenderer` を読み込みます。次は固定の往復時間データを調べる例です。棒をクリックするか、スライダーにフォーカスを移して矢印キーを押します。HTML の後に続く JavaScript は上のファイルと同じディレクトリでモジュールとして読み込みます。

```html
<canvas width="640" height="160" style="width:320px;max-width:100%;display:block"
        aria-label="大阪から東京への往復時間"></canvas>
<label>測定点 <input type="range" min="0" step="1"></label>
```

```js
import { Tidal, Attr } from "./index.js";
import { CanvasRenderer } from "./canvas.js";

const canvas = document.querySelector("canvas");
const slider = document.querySelector("input");
const ms = [8, 7, 6, 9, 10, 12, 23, 27, 19, 14, 11, 10, 12, 13,
            12, 14, 17, 22, 28, 32, 25, 13, 9, 8, 10, 11, 12, 9];
const ui = await Tidal.create(ms.length + 4, 4);
const screen = new CanvasRenderer(canvas.getContext("2d"));
const bg = 0x131a29;
function select(index) {
  slider.valueAsNumber = index;
  const reading = `#${index + 1}   ${ms[index]} ms`;
  slider.setAttribute("aria-valuetext", reading);
  ui.clear(bg);
  ui.text(2, 1, "大阪 → 東京", { fg: 0xf6f9fd, bg });
  ui.text(17, 1, reading, { fg: 0x61ead1, bg, attrs: Attr.bold });
  ms.forEach((value, i) => {
    const bar = "▁▂▃▄▅▆▇█"[Math.ceil(value / 4) - 1];
    ui.text(i + 2, 2, bar, { fg: i === index ? 0xffffff : 0x61ead1, bg });
  });
  ui.text(index + 2, 3, "▔", { fg: 0xffffff, bg });
  screen.present(ui);
}
slider.max = String(ms.length - 1);
slider.oninput = () => select(slider.valueAsNumber);
canvas.onclick = event => {
  const rect = canvas.getBoundingClientRect();
  const cell = screen.point((event.clientX - rect.left) * canvas.width / rect.width,
                            (event.clientY - rect.top) * canvas.height / rect.height);
  if (cell?.y === 2 && cell.x >= 2 && cell.x < ms.length + 2) select(cell.x - 2);
};
select(0);
```

描画後に `screen.present(ui)` を呼ぶと差分を反映し、バイト数を返します。初回と出力先を切り替えた直後は全体を描きます。複数の出力先を自分で管理する場合は `ui.render(symbol)` に出力先ごとに同じシンボルを渡し続けます。端末専用の案内行を末尾に残す場合は `screen.present(ui, { rows: visibleRows })` で表示行数を指定します。

ビットマップのサイズはホストが決めます。描画先はクリップしていない専用の 2D コンテキストにし、罫線や余白は親要素に指定してください。各セルの画素数が整数なら `cell.pixel` からセル内の位置も取れます。フォントの変更や同じサイズでのビットマップの初期化後は、`screen.invalidate()` を呼んで描き直します。終了時はイベントリスナーを解除し、`screen.invalidate()` と `ui.destroy()` を呼びます。文字の境界には端末と同じセル情報を使い、ブロックと点字はピクセルで描きます。書体はブラウザに依存します。ラベルとキーボード操作はページにも用意してください。

### ブラウザの IME で入力する

バンドラーでは `tidal-kit/browser-input` から `bindTextInput` を読み込みます。直接配信する場合は上記のファイルに `browser-input.js` を追加します。文字入力と変換には空の専用テキストエリアを用意し、確定した文章は読み上げやコピーができるようラベル付きの別の欄に表示します。

```html
<label for="entry">メモへの入力</label>
<p id="hint">確定すると入力欄は空になります。Tab キーで下の欄に移動して文章を確認、コピーできます。</p>
<textarea id="entry" rows="1" autocomplete="off" spellcheck="false" aria-describedby="hint"></textarea>
<label for="committed">現在のメモ</label>
<textarea id="committed" rows="4" readonly dir="auto"></textarea>
<canvas id="preview" width="400" height="80" aria-hidden="true"></canvas>
```

```js
import { Tidal, Focus, view } from "./index.js";
import { CanvasRenderer } from "./canvas.js";
import { bindCanvasPointer, bindTextInput } from "./browser-input.js";

const canvas = document.querySelector("#preview");
const entry = document.querySelector("#entry");
const mirror = document.querySelector("#committed");
if (!(canvas instanceof HTMLCanvasElement) || !(entry instanceof HTMLTextAreaElement) ||
    !(mirror instanceof HTMLTextAreaElement)) throw new Error("Check the note controls");
const screen = new CanvasRenderer(canvas.getContext("2d"));
const ui = await Tidal.create(40, 4);
const note = ui.textArea({ wrap: "word" }), focus = new Focus();
const redraw = () => {
  ui.draw(view(note, { id: "note" }), { focus });
  screen.present(ui);
  mirror.value = note.value;
};
const focusNote = event => {
  if (event.isPrimary && event.button === 0 && focus.capturedId === "note" &&
      canvas.hasPointerCapture(event.pointerId)) entry.focus({ preventScroll: true });
};
let detach, detachPointer;
function dispose() {
  canvas.removeEventListener("pointerdown", focusNote);
  detach?.();
  try { detachPointer?.(); }
  finally { screen.invalidate(); ui.destroy(); }
}
try {
  redraw();
  detach = bindTextInput(entry, focus, redraw, { clipboard: [note] });
  detachPointer = bindCanvasPointer(canvas, screen, focus, redraw);
  canvas.addEventListener("pointerdown", focusNote);
} catch (error) {
  dispose();
  throw error;
}
```

同じページに複数のエディターがある場合は、キャンバスごとに専用の入力欄を使います。`focusNote` をポインターのバインド後に登録すると、選択を開始したエディターに対応する入力欄へフォーカスが戻ります。

`bindCanvasPointer` は主ボタンの押下、ドラッグ、ホイール操作を同じ `Focus` に渡します。押していないときの移動も受け取るには第 5 引数に `{ hover: true }` を指定します。ドラッグで範囲を選択しても入力欄の DOM フォーカスは維持されます。指で描く操作を優先する場合は対象のキャンバスにだけ `touch-action: none` を指定します。`new Focus({ buttonHover: true })` と組み合わせると、下線の変化に合わせて再描画し、ポインターが外に出たときもキャプチャーを維持したまま下線を消します。

ホイール操作を処理する部品がなければ、キャンバス上でもページをスクロールできます。`TextArea` は本文が収まるときはページに縦スクロールを渡し、折り返した本文が欄より高いときは先頭や末尾でも欄内で受け取ります。部品の `onEvent` でホイール操作を処理したときは `true` を返します。Ctrl/Cmd とホイールの組み合わせはブラウザに任せます。

キャンバスには既定の `object-fit` を使います。CSS のサイズ変更、縦横の拡大縮小、余白、枠線、高 DPI に対応します。外側へドラッグすると端までプレビューし、外で離すと操作を中止します。キャプチャの喪失、ウィンドウからのフォーカス移動、サイズ変更でも中止します。配置が変わったら見た目が同じでも入力を受け付ける前に `present` を呼んでください。

終了時に `dispose()` を呼びます。DOM のフォーカスと Tab の移動順はページ側で管理します。複数のエディターを切り替えるときは `focus.focus(id)` を呼び、再描画します。変換候補はブラウザのキャレットの近くに表示されるため、入力欄を隠さず編集箇所の近くに置きます。キャンバスのカーソルに合わせるには描画後の `ui.textCursor` のセル座標を CSS ピクセルに変換します。キャンバスは論理順に字形を個別に描き、アラビア文字の連結や双方向テキストの並べ替えは行いません。こうした表示や左右混在の移動、支援技術による選択が必要なら DOM の標準エディターを使ってください。

IME の確定文字列は貼り付けとして 1 回だけ届き、変換中の Enter は IME で処理します。変換中や `beforeinput` から `input` までにフォーカス、文書、選択範囲が変わると入力を破棄します。`compositionend` の前に確定候補が届かなかった場合は、新しいキー押下なしで直後に届く同じ内容の `insertText` を 1 回だけ重複とみなします。変換とプレーンテキストの貼り付けは既定で UTF-8 の 65,536 バイトまでです。第 4 引数に `{ maxPasteBytes: 1048576 }` を渡すと上限を変更できます。超過時は全体を拒否します。矢印キー、Shift での選択、Ctrl/Cmd+A と Z は Tidal のエディターに届きます。入力欄に文字や Enter の処理を重ねて登録しないでください。

コピーと切り取りは既定でブラウザに任せます。`clipboard: [note]` を渡すと、指定した `TextArea` や `LineEditor` に限り、入力欄からコピーと切り取りができます。パスワード欄は指定しないでください。フォーカス中のエディターの選択範囲だけをプレーンテキストとして渡します。未選択時や IME 変換中は処理しません。切り取りではブラウザが文字列を受け取った後で選択範囲を削除します。OS が最終的な書き込みを拒否した場合も、削除は取り消せます。

ソース配布でのテストは、同梱の Wasm ファイルを使って `node --test` を実行します。自分でコアを再ビルドした場合は、生成された `zig-out/lib/tidal.wasm` を `index.js` と同じフォルダに配置してから実行します。

## RGB 画像を文字画面に描く

`view((ui, bounds) => ui.drawRGB(幅, 高さ, rgb, bounds))` で表示領域に合わせて画像を描けます。`rgb` は上の行から RGB 順に 1 画素 3 バイトを並べた `Uint8Array`、`Uint8ClampedArray` または Node の `Buffer` です。各辺の上限は 8,192 画素、合計は 16,777,216 画素です。描画が戻ったら配列を再利用できます。

表示領域を画面内に切り詰めてから、既定の `fit: "contain"` で縦横比を保って全体を収めます。余白の色は `background`（既定は黒）で指定します。中央を切り抜く場合は `"cover"`、領域いっぱいに引き伸ばす場合は `"stretch"` を使います。既定の `mode: "quadrants"` は 1 セルを 4 分割し、2 色で近似します。動画には `"half"`、文字の濃淡で表示するには `"mono"` が使えます。画像の上に文字を重ねる場合は後から `ui.text` を呼んでください。

### 描画結果を PNG に保存する

`encodePNG()` はクリップの外側を含めたサーフェス全体を、独立した `Uint8Array` として返します。次の Node の例は `chart.png` を新規作成します。同名のファイルがある場合は上書きせずにエラーを返します。

```js
import { writeFile } from "node:fs/promises";
import { PixelSurface } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(240, 64);
try {
  pixels.clear(0x102542).rect(12, 40, 160, 10, { color: 0x51e3c2 });
  pixels.text(12, 10, "Build 74%", { bold: true });
  await writeFile("chart.png", pixels.encodePNG(), { flag: "wx" });
} finally {
  pixels.destroy();
}
```

ブラウザでは返ったバイト列から `image/png` の Blob を作れます。出力は RGB 各色 8 ビットの可逆圧縮 PNG です。ファイルが 16 MiB 以内なら `pixels.loadPNGExact(bytes)` で元のサイズのまま読み込めます。大きくて細部の多い画像では、この入力上限を超えることがあります。

### 日本語のラベルを計測して中央に描く

使う文字が決まっていれば、内蔵書体にない文字のマスクをまとめたアトラスを事前に作れます。対象の文字を収録し、マスクの再配布が許可されたフォントを選びます。Pillow と FreeType を用意し、SDK のソースルートで実行してください。使うピクセルサイズごとに `--size` を指定できます。

```sh
python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --size 24 --chars '海月' --out labels.tka
```

Node で次のモジュールを `labels.tka` と同じディレクトリに置いて実行します。欧文は内蔵の Inter で描き、「海」「月」の 2 文字には 16 ピクセル用のマスクを使います。

```js
import { readFile } from "node:fs/promises";
import { PixelSurface } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(160, 32);
try {
  pixels.setAtlas(await readFile(new URL("./labels.tka", import.meta.url)));
  const label = "Sea 海月", style = { size: 16 };
  const m = pixels.metrics(label, style);
  const x = Math.round((pixels.width - m.left - m.right) / 2);
  pixels.text(x, 6, label, style);
  console.log(m.advance, m.fallback, m.missing);
} finally {
  pixels.destroy();
}
```

`metrics` は描画の原点（em ボックスの上端）を基準に、字形全体が収まるように少し広めに取った矩形とベースラインの位置を返します。文字列の送り幅だけなら `measure` を使います。`fallback` はマスクで描く文字数、`missing` は代替文字に置き換える文字数です。`metrics`、`measure`、`text` はいずれも UTF-8 で 4,096 バイトまで扱えます。

`setAtlas` は `Uint8Array`（最大 16 MiB）をそのサーフェス専用にコピーします。マスクはサイズが一致する場合に標準と太字の両方に使い、サーフェスのリサイズ後も残ります。差し替えに失敗した場合は以前のアトラスを維持します。設定時も `clearAtlas()` で解除したときも、描画済みの画素は変わりません。文字の並びに応じた字形の処理が必要なら、ホスト側で整形した結果を `pixels.mask` で描いてください。

### パスを繰り返し描き、当たり判定に使う

`pixels.path` で輪郭を一度作れば、フレームの更新やサイズ変更の後も使えます。描画と当たり判定には同じ変換を渡します。このピンの中央には四角い穴があります。穴の中では `contains` が `false`、先端では `containsStroke` が `true` を返します。

```js
import { PixelSurface, Transform } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(64, 48);
try {
  const pin = pixels.path([
    ["move", 12, 28], ["cubic", 7, 22, 1, 16, 1, 11],
    ["quadratic", 1, 1, 12, 1], ["quadratic", 23, 1, 23, 11],
    ["cubic", 23, 16, 17, 22, 12, 28], ["close"],
    ["move", 9, 8], ["line", 15, 8], ["line", 15, 14], ["line", 9, 14], ["close"],
  ], { tolerance: 0.125 });
  const transform = new Transform().scale(1.5).translate(14, 2);
  const stroke = { transform, thickness: 1.75 };
  pixels.clear(0x172330)
    .fillPath(pin, { transform, color: 0x64ced3 })
    .strokePath(pin, { ...stroke, color: 0xffdf97 });
  console.log(pin.contains(32, 18, { transform }));
  console.log(pin.containsStroke(32, 44, stroke));
} finally {
  pixels.destroy();
}
```

パスの先頭と `"close"` の直後には `"move"` または `"arc"` を使います。`"quadratic"` は制御点を 1 つ、`"cubic"` は 2 つ指定し、最後に終点を指定します。塗りつぶしでは開いた輪郭も閉じます。既定の偶奇規則 `rule: "evenodd"` のほか、巻き数を使う `"nonzero"` を選べます。線の端と接合部は丸く、拡大縮小しても線幅は出力画素単位で一定です。

`["arc", cx, cy, rx, ry, start, sweep]` は中心と縦横の半径で楕円の弧を描きます。半径はどちらも正の値です。開始角と回転角はラジアンで指定し、右向きを 0、時計回りを正とします。回転角は最大 1 周です。例えば `pixels.path([["arc", 24, 24, 18, 18, Math.PI, Math.PI]])` は円の上半分を描きます。開いた輪郭に弧を追加すると、現在の点から弧の始点まで直線でつながります。回転角が 0 なら始点への移動か接続だけを行います。

変換は呼び出した順に適用し、元の変換は変更しません。`.rotate(ラジアン)` は画面上で時計回りに回転します。`new Transform(a, b, c, d, tx, ty)` でアフィン行列を直接指定できます。当たり判定は描画面の画素座標を使い、クリッピングと不透明度の影響を受けません。

`pin.bounds(stroke)` で候補を絞り、`pin.nearest(x, y, { transform })` で線上の最も近い点と距離を求めます。線分がなければどちらも `null` を返します。`transform.inverse()` の `point(x, y)` で元の座標に戻し、`vector(dx, dy)` で移動量だけを変換します。逆行列が作れない場合は `RangeError` です。

命令数と曲線の分割後の頂点数は、それぞれ 1,024 までです。`tolerance`（パスの座標単位で既定 0.2、範囲 0.001～4,096）を小さくすると拡大時の細部を保てます。パスは作成元の描画面の Wasm インスタンス専用です。図形を差し替えるときは `pin.destroy()` で解放してください。描画面を破棄すると残りのパスも解放されます。

### 複数の図形に同じグラデーションを使う

上下 2 色をつなぐには `pixels.gradient` を使います。色数や方向を指定するには `Gradient` を作ります。作成後は内容が固定され、複数の描画面で共有できます。`fillPath` と `strokePath` には `gradient` か `color` のどちらかを指定します。

```js
import { Gradient, PixelSurface } from "tidal-kit/pixels";

const gradient = new Gradient({
  from: [0, 0], to: [96, 0],
  stops: [
    { offset: 0, color: 0x82ebc5 },
    { offset: 0.5, color: 0x81adff },
    { offset: 1, color: 0xbf91fa, opacity: 0.6 },
  ],
});
const pixels = await PixelSurface.create(96, 32);
try {
  const line = pixels.path([["move", 4, 26], ["line", 92, 26]]);
  pixels.clear(0x0d1526)
    .paintRect(0, 0, 96, 16, { gradient, radius: 8 })
    .strokePath(line, { gradient, thickness: 5 });
  console.log(pixels.sampleGradient(gradient, 48, 8));
} finally {
  pixels.destroy();
}
```

色は 2～16 個指定し、位置を示す `offset`（0～1）の小さい順に並べます。同じ位置を繰り返すと色がくっきり切り替わり、その位置では最後の色が使われます。色の補間には、不透明度を乗じた OKLab を使います。各色と図形全体の不透明度はそれぞれ 0～1 で指定します。

既定では `from` から `to` へ直線状に色が変わります。`kind: "radial"` ではこの 2 点が中心と円周上の点を表し、`"sweep"` では時計回りに一周する際の開始方向を表します。既定の `spread: "pad"` では範囲外に両端の色を延ばします。`"repeat"` で繰り返し、`"reflect"` で交互に折り返せます。

グラデーションは描画面の座標に固定され、クリッピングやパスの変換に影響されません。`sampleGradient` は図形の被覆率や全体の不透明度を適用する前の色と不透明度を返します。画素 (x, y) の中心を調べるには (x + 0.5, y + 0.5) を渡します。

### セルの実測とセル内のマウス位置

既定の `runApp` はセルの寸法やマウスの画素座標を問い合わせません。`measureCells: true` を指定すると、起動時とサイズ変更時にセルの寸法を問い合わせます。高解像度表示では最大 16 ミリ秒だけ応答を待ち、届かなければ推定値で描画します。SIGWINCH で通知されるフォント変更も対象です。応答があれば、文字表示でも `frame.cellPixels` の `width` と `height` で 1 セルの画素数を取得できます。サイズ変更時に実測値を破棄するため、毎フレーム確認してください。

`mouse: true, mousePixels: "auto"` で、ローカルの Kitty に標準出力が直接つながっている場合にセル内の位置を取得します。色や画像の設定にかかわらず、セルの寸法も問い合わせます。端末の仕様が分かっている場合は、端末が送る座標の起点を `"zero-based"`（Kitty）または `"one-based"`（xterm）で指定できます。明示指定には対応する Wasm が必要です。自動判定では旧版 Wasm、SSH、端末マルチプレクサーを除外します。

マウスの `x`、`y` は引き続き 0 起点のセル座標です。画素単位が確認できた場合のみ、`event.pixel` に画面左上から 0 起点の画素座標とセルの寸法が入ります。左端が `left` 列の領域では `event.pixel.x - left * event.pixel.cellWidth` が領域内の横位置（画面上の画素数）です。単位を確認中の移動は届かないことがあります。イベントごとに `event.pixel` の有無を確認し、キャンセルされた操作は当たり判定の前に処理してください。

### 画像上の位置を求め、値を調整する

画像を領域いっぱいに引き伸ばすときは、描画時に `const map = pane.paneMap(pixels.width, pixels.height)` を保存します。空の領域では `null` です。端末が画像を拡大・縮小しても、描画に使ったラスターの寸法を渡します。マウスイベントに対する `map?.pointer(event)` は画像内の座標を返し、領域外なら `null` になります。`path.contains` や `camera.pixelAt` に使えます。ドラッグを領域内に収めるには第 2 引数に `"clamp"` を渡します。`map.project(x, y)` で画面全体の小数セル座標に戻せます。

スライダーで同じ画像や独自の部品を操作できます。再描画のたびに作り直さず、イベントを `focus` に送ります。

```js
import { Focus, Tidal, view } from "tidal-kit";

const ui = await Tidal.create(28, 6);
const focus = new Focus();
const gain = ui.slider(100, 35); // 最大値、初期値、ページ幅（省略可）
const track = view(gain, { id: "gain", height: 1 });
ui.draw(track, { focus });
focus.dispatch({ type: "key", code: "right", text: "", ctrl: false, alt: false, shift: true });
ui.draw(track, { focus });
console.log(gain.value); // 45
ui.destroy();
```

矢印で 1 段階、Shift+矢印で 1 ページ移動します。Esc でドラッグ前の値に戻ります。縦向きに描くには `gain.draw(pane, { axis: "rows" })`、独自に描画するには `gain.sync(pane)` の後に `gain.fraction` を使います。どちらもフォーカス中のキー、フォーカス喪失、ドラッグ中の全イベントを `gain.handle(event)` に渡します。`"preview"`、`"changed"`、`"cancelled"` で再描画し、`"changed"` で確定します。

### 描画領域に合わせて画像を生成する

グラフなどを描く直前に `ui.measureImage(bounds)` を呼びます。領域内の座標には `pane.measureImage(localBounds)` を使います。引数を省略すると領域全体が対象です。表示できる範囲が空なら `null` が返ります。次の例では `pixels` を `await PixelSurface.create(1, 1)` で一度だけ作り、終了時に `pixels.destroy()` を呼びます。

```js
const plot = view((ui, bounds) => {
  const pane = ui.region(bounds);
  const size = pane.measureImage();
  if (!size) return;
  const { rasterWidth: w, rasterHeight: h } = size;
  pixels.resize(w, h);
  pixels.clear(0x121728)
    .circle(w / 2, h / 2, Math.min(w, h) * 0.35, { color: 0x51e3c2 })
    .drawTo(pane, { fit: "stretch", mode: "quadrants" });
});
```

`width` と `height` は表示先の画素数です。画像の確保には `rasterWidth` と `rasterHeight` を使います。各辺は最大 4,096 画素、全体は最大 1,048,576 画素です。サイズが同じなら `resize` は何もしません。

`kind` は描画時点の目標です。`"cells"` では 1 セルを 8 × 16 画素とみなし、画像には 4 × 8 画素を推奨します。高解像度表示ではセルの寸法を取得すると `"measured"` になり、それまでは `"estimated"` で 1 セルを 8 × 16 画素と推定します。後からメニューなどを重ねるとセル表示になることがあります。

### Node の高解像度画像

`runApp({ images: "auto", draw })` では、ローカルの Kitty と Ghostty で `ui.drawRGB` と `pixels.drawTo` の画像を高解像度で表示します。毎フレーム、通常の描画順で呼び出してください。変更したタイルだけを転送し、描画しなくなった画像を自動で削除します。

既定の `"cells"` は常に文字で表示します。`"auto"` でも SSH、端末マルチプレクサー、`NO_COLOR`、既存の `overlay`、旧版 Wasm では文字表示になります。`"kitty"` は対応を確認済みの端末用で、対応する Wasm が必要です。独自の `overlay` とは併用できません。

Kitty Graphics で高解像度表示できるのは最大 8 枚で、1 枚につき 1,048,576 画素までです。対応端末では `measureCells: true` を指定するとタイルの境界を実測値に合わせられます。メニューやラベルは画像の後に描きます。転送した画像の縦横がセル数で割り切れ、見える部分が 16 個以内の矩形に収まる場合、ラベルを動かしても端末が保持する画素を再利用します。不透明な枠の中で文字だけを変更するときに画像の命令は出ません。切り抜きが複雑な画像、モノクロ画像、上限を超える枚数の画像はセル表示になります。

SIXEL 対応端末でセルの実寸が 10 × 20 画素なら `runApp({ images: "sixel", sixelCell: { width: 10, height: 20 }, draw })` とします。各辺 1～256 の整数で実寸を指定してください。指定値は `frame.cellPixels` で参照できます。SIXEL の自動判定は行いません。文字の上書きで画像が消える端末が必要です。寸法が違うと画像の重なりやスクロールが起こるため、フォントや倍率を変えたら設定を更新して再起動します。対応する Wasm が必要です。全画面で使用し、`overlay`、`measureCells`、`mousePixels`、`jobControl` は指定しません。

SIXEL は最大 8 枚、1 枚あたり最大 256 色です。画像の下端と端末の下端の間に 6 画素以上の余白を残してください。余白不足、各辺 4,096 画素または合計 1,048,576 画素の上限超過、モノクロ表示の場合、その画像はセル表示になります。1 枚の画像で見える部分が 16 個以内の矩形に分かれる場合は共通のパレットで切り抜いて表示します。さらに複雑な重なりはセル表示です。メニューを動かすと画面全体を再描画し、切り抜いた画像を再送する場合があります。端末の幅か高さが 65,535 画素を超える場合はすべてセル表示です。画像外のラベルだけを更新すると通常は画像を再送しません。画像の移動や削除では画面全体を描き直します。

## ピクセルで描く

ピクセル用の雛形は `node cli.js init art --pixels` で作れます。生成したディレクトリで `npm install --offline --ignore-scripts --no-audit --no-fund` を実行します。`npm start` で端末に描き、POSIX シェルなら `node main.js --frame > halo.ppm` で 640 × 360 の画像を保存できます。

ソース版では幅 42 列で **3** を押して色を変えます。輪が動いていたら **Space** で一時停止します。高さを 2 行に縮めてから元に戻すと、色と再生状態が保たれます。`main.js` の `createPlayer` は画像が隠れている間、`paint` を呼ばず、`animating()` が `false` を返してタイマーを止めます。リサイズで再描画し、**Q** で終了すると描画面を解放します。

既存の ESM アプリでは次のように画像を作れます。

```js
import { PixelSurface } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(480, 256);
try {
  pixels.clear(0x081428)
    .glow(300, 110, 240, { color: 0x30b4db })
    .glass(52, 55, 285, 136, { radius: 22, blur: 16, tint: 0x182d4a, opacity: 0.45 });
  pixels.text(80, 93, "Ocean", { size: 48, bold: true });
  const rgb = pixels.rgb();
  console.log(rgb.length);
} finally {
  pixels.destroy();
}
```

ブラウザで表示するなら `pixels.blit(ctx)` に Canvas 2D のコンテキストを渡せます。文字画面に合成する場合は `pixels.drawTo(ui, { mode: "quadrants" })` の後に ui.render を呼びます。`drawTo` では互換性のため半ブロックが既定です。モノクロ画面では自動的に文字の濃淡で表示します。Kitty Graphics を直接扱う場合は kitty と removeKitty が送信用バイト列を返します。送信、位置、入力、終了処理は呼び出し側が管理します。

文字経路は tidal.wasm、ピクセル経路は pixel.wasm を使います。型定義は pixels.d.ts にあります。内蔵書体は Inter の欧文サブセットです。日本語などはホストで文字を整形し、1画素1バイトの濃淡データを mask で描けます。内蔵書体を再配布するときは同梱の LICENSE-Inter.txt を保持してください。

## 値が飛ばないようにアニメーションを反転する

動かす値ごとにトランジションを一度作ります。単調増加する時計を使い、時刻と所要時間を秒で指定します。毎回同じ目標値、所要時間、曲線を渡しても開始時刻は変わりません。

```js
import { Bezier, Tidal } from "tidal-kit";

const ui = await Tidal.create(32, 1);
const fill = ui.transition(0);
fill.retarget(0, 1, 0.4, Bezier.linear);
console.log(fill.sample(0.2)); // { value: 0.5, active: true }
fill.retarget(0.2, 0, 0.2, Bezier.easeOut);
console.log(fill.sample(0.2).value); // 0.5
ui.destroy();
```

`runApp` では `fill.sample(frame.time, frame.reducedMotion)` で現在値を求め、`active` が真の間だけ `frame.requestFrame()` を呼びます。動きを抑える設定ではすぐに目標値に到達します。曲線だけを評価するには `ui.ease(progress, curve)` に `Bezier.linear`、`Bezier.ease`（既定）、`Bezier.easeIn`、`Bezier.easeOut`、`Bezier.easeInOut` または `new Bezier(x1, y1, x2, y2)` を渡します。入力は 0～1 に制限されますが、出力はこの範囲を超えることがあります。
