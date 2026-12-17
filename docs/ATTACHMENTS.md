# エージェントのログに画像を添える

Tidal Kit のフォルダで `node examples/review.mjs` を実行します。Node.js 20 以降の対話端末で、同梱した Tidal Proof のデスクトップ画面とモバイル画面を順に読み込みます。ログはローカルの再生例です。モデルやブラウザへの接続は不要です。表示を見比べるには **C**、選んだ画像を大きくするには **Z**、終了は **Q** です。

折りたたみ、日本語検索、差分やローカルメモも必要なら [Session](SESSION.md) を使用します。Review は複数画像の比較に向いています。どちらも [Kitty](KITTY-JS.md) のタイル選択と [明示指定の SIXEL](SIXEL.md) に対応します。端末のセルが 10 × 20 ピクセルなら `node examples/review.mjs --sixel 10x20 --compare` を使用できます。

## 画像が粗く見えるとき

上部に `Cell preview` と表示される場合、画像の見た目は端末の列数と行数に制限されます。1 文字を最大 4 区画に分け、平均色と輪郭から 2 色の図形を選びます。表示済みの縮小結果を最大 2 MiB まで再利用します。`Mono preview` では濃淡文字、`Kitty graphics` では画像プロトコルで表示します。CLI の `--kitty` は対応端末だけで使ってください。Z は周りの表示を隠して領域を広げる操作です。

細かい文字や線の比較には、次のいずれかを実行して生成された HTML を手元のブラウザで開きます。新しいファイルにのみ保存できます。プレビューと別に元の PNG の全データを埋め込むため、共有前に画像とメタデータの内容を確認してください。

```sh
node examples/review.mjs --html sample.html
node bindings/js/cli.js review --html comparison.html before.png after.png
```

画像は最大 12 枚、元の PNG の合計は 32 MiB までです。出力にログ本文や入力ディレクトリは書き込まず、各ファイルの名前と元の PNG を含めます。`--html` は起動時点の画像を書き出して終了します。ログの追従は端末で行います。表示中に C で比較と単独表示、0 で全体、W で表示幅に合わせる、1 で等倍、2 で 2 倍を選び、拡大時は画像をドラッグできます。数値は CSS ピクセル基準です。

## 縦長のスクリーンショットを読む

Review と Session の CLI は、ブラウザでページ全体を撮影した縦長 PNG を受け付けます。例えば 1,280 × 9,600 px の画像を 1 枚渡すと、端末用に 128 × 960 px に縮小します。本文を読むときは `review --html` で書き出し、ブラウザで **W**（幅に合わせる）を押して縦にスクロールしてください。元の解像度で確認するには **1** を押します。

| 制限 | 通常の PNG API | CLI と縦長入力を有効にした API |
| --- | ---: | ---: |
| 入力ファイル 1 枚 | 16 MiB | 16 MiB |
| 元の幅 | 8,192 px | 8,192 px |
| 元の高さ | 8,192 px | 32,768 px |
| 元の幅 × 高さ | 16,777,216 画素 | 16,777,216 画素 |
| 出力の幅・高さ | 各 8,192 px | 各 8,192 px |
| 出力枠の幅 × 高さ | 8,388,608 画素 | 8,388,608 画素 |

すべての条件を同時に満たす必要があります。例えば 1,280 × 14,000 px は圧縮後のファイルが小さくても画素数の上限を超えます。撮影時に範囲を分けるか、幅と高さを縮小してください。画像のヘッダーを検証できた場合は、寸法や未対応の形式をエラーに表示します。`review --snapshot` と `review --html` は指定画像の読み込みに失敗すると画像番号と理由を標準エラー出力に書き、終了コード 1 を返します。

復号では圧縮データを順に読み、直前と現在の 2 行、縮小用の集計 1 行、固定サイズの zlib 作業領域と出力用の RGB バッファを使います。HTML 書き出し時には各 PNG の末尾まで検証し、検証用の出力を 1 × 1 px に抑えます。HTML に埋め込む原本の Base64 データや、閲覧時のブラウザのメモリは別途必要です。

## 実際のエージェントにつなぐ

Node の CLI は、改行区切りの JSON ファイルと最大 12 個の PNG パスを受け取ります。以下は展開直後から使える例です。ログのファイルが存在しない場合は作成を待ちます。

```sh
node bindings/js/cli.js review --events run.jsonl examples/review/desktop.png examples/review/mobile.png
```

エージェント側は画像ファイルを完全に書き終えてから、次の形式で UTF-8 の行を追記します。同じパスを更新する場合は別名で書いてから置き換えると読み込み途中の表示を避けられます。ファイルの世代を手元に残すには、別々のパスを指定してください。

```jsonl
{"agent":"Browser","text":"デスクトップで表示","image":1}
{"agent":"Runner","text":"モバイル幅に変更"}
{"agent":"Browser","text":"操作部の位置を確認","image":2}
```

`agent` は文字列です。任意の `text` は表示用の文字列、`image` は起動時に渡したファイルの 1 始まりの番号です。画像番号を受け取るとそのファイルを再読込します。ログに書いた URL、パス、コマンドは実行しません。指定したパスは毎回開き直すので、書き込み先のディレクトリも自分で管理してください。Review は常に各番号の最新画像を表示します。更新中に以前の画像を表示している間は `Reloading · Previous preview` と明示し、失敗すると画像を消して理由を表示します。過去の記録に撮影時点の画像を結び付けたい場合は [Session](SESSION.md) を使用します。

| 操作 | 動作 |
| --- | --- |
| ← / → | 表示対象を固定して移動 |
| F | 自動追従を切り替え、復帰時に最新の画像へ移動 |
| C | 2 枚を並べて比較。72 列以上で有効。起動時は `--compare` |
| Z / R | 画像の表示領域を拡大・復帰 / 選択中のファイルを再読込 |
| ↑ / ↓ | ログ履歴を移動 |
| Q / Esc / Ctrl+C | 終了して端末設定を復元 |

プレビューは縦横比を保ち、4 枚までは最大 1280 × 960、5〜12 枚は最大 800 × 540 に縮小します。上部の PNG は元の寸法です。画面下は文字表示なら表示領域の列数と行数、Kitty なら転送画像の画素数です。拡大は表示領域だけを変更します。単独表示では 76 列、比較時は 128 列から履歴欄も表示します。端末全体で 38 列 × 12 行以上が必要です。

更新が多い画面では `tidal review --preview-max 480x360 --max-fps 30 shot.png` のようにプレビューの画素数と再描画の上限を個別に下げられます。`session` でも同じ設定が使えます。再描画の既定値は毎秒 120 回までです。入力も更新もないときは再描画しません。元の画像ファイルや HTML に埋め込む画像の解像度は変わりません。

ログは読み取り完了から約 150 ms 後に再確認します。1 回の読み取りは 64 KiB まで、1 行 8,192 B、表示履歴は直近 120 件です。途中の行は改行まで待ち、不正な JSON と長すぎる行はスキップします。1 回の読み取りで同じ画像への要求が重なった場合は 1 度だけ読み直します。記録の保存と全イベントの配信保証はエージェント側で扱います。

## Node.js に組み込む

既存のアプリに `npm install /path/to/tidal-kit-2.1.0.tgz` で導入できます。新規プロジェクトは `node bindings/js/cli.js init my-review --agent` で作ります。次の例は ESM のアプリで実行できます。`readFile` は手元の小さなファイル向けです。ファイルサイズを事前に制限する例は [CLI の実装](../bindings/js/agent-starter.js) を参照してください。

```js
import { readFile } from "node:fs/promises";
import { runApp } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";

const deck = await ImageDeck.create({ maxWidth: 800, maxHeight: 540, allowTall: true });
try {
  await deck.loadPNG("shot", await readFile("screen.png"));
  await runApp({
    overlay: deck,
    maxRedrawFps: 30,
    draw(ui) {
      ui.clear();
      ui.text(0, 0, "Browser    Q 終了");
      if (ui.height > 1) deck.draw(ui, "shot", { y: 1 });
    },
    onEvent(e, { stop }) {
      if (e.type === "key" && e.text.toLowerCase() === "q") stop();
    },
  });
} finally {
  await deck.destroy();
}
```

- `draw` と `onEvent` は同期関数です。非同期の読み込みは別の処理で行い、完了時に `draw` の第 2 引数から取得した `redraw()` を呼びます。画像領域は文字と重ねず、毎フレーム同じ順序で `deck.draw` を呼んでください。未登録の ID では `false` を返します。
- 既定の `auto` はローカルの Kitty と Ghostty を環境変数から推定し、SSH や tmux では文字セルにします。`NO_COLOR` では濃淡文字です。CLI の `--cells` と `--kitty` で表示方式を固定できます。`ImageDeck` は Node 専用です。
- 撮影時の SHA-256 が分かる場合は `await deck.loadPNG("shot", bytes, { sha256 })` に 64 桁の 16 進文字列を渡せます。ワーカーは復号や再利用の前に一致を確認し、不一致なら登録せずに例外を返します。以前の画像は残るので、失敗した要求の結果として表示しないでください。`deck.digest("shot")` は登録済み PNG のハッシュを返します。未登録、破棄済み、RGB 入力では `undefined` です。
- `sha256` を指定すると、同じデッキの別 ID に残っている縮小画像も再利用できます。ワーカーが受け取った入力から計算した SHA-256 が指定値と一致した場合に限ります。同じ画素を参照する場合も各 ID が `maxEntries` と `maxBytes` に個別に計上されます。`sha256` を省略した場合、再利用は同一 ID に限ります。
- 照合中に再利用できる画像がすべて消えた場合は、待機中の要求に進む前に、受け取った PNG を復号します。`stats.reused` は再利用して登録した回数、`stats.decoded` は復号して登録した回数です。元の PNG をキャッシュに追加保存しません。
- `loadPNG` は既定で入力をコピーし、1 ワーカーで処理します。処理中 1 件と待機中 1 件をデッキ全体で共有します。連続投入で置き換えた待機分は `false`、登録成功は `true`、デコード失敗は例外になります。**全画像が必要なら 1 件ずつ await** します。JPEG や WebP を独自にデコードした場合は `putRGB(id, width, height, bytes)` に RGB24 データを渡せます。
- 既定の縮小上限は 960 × 720、保存は 12 件かつ 8 MiB までで、古い登録から消します。削除は `remove(id)`、計測は `stats`、寸法は `info(id)` です。Kitty の同時表示は既定 3 面、最大 8 面。キャッシュ上限のほかに Wasm、入力と待機のバッファ、表示面ごとの前フレーム、送信領域などを使用します。
- 画像の読み込みや再配置がなければログ更新時の画像出力は 0 B です。Kitty では同じ配置の画像を更新したときに変更部分を比較し、転送量が減る場合に圧縮します。`compression: false` で CPU 負荷を優先できます。プログラム側で送信を管理する場合は `KittyPresenter` の `present` と `close` を順に await し、書き込み先が受け付けられるまで待つ関数を渡してください。

## 連続操作で古いプレビューを取り消す

ファイル選択中は、先に選択位置とファイル名を描きます。画像の準備ができたら、同じ要求がまだ選択中か確かめてから再描画します。[Node の実装例](../bindings/js/README.md#keep-typing-during-a-png-change)では、ファイルの読み込みから PNG の復号まで同じ `AbortSignal` を使います。

- `latest: true` を指定した要求同士では、別の ID に移っても先の処理を途中で打ち切ります。通常の読み込みが進行中なら、その処理を終えてから次に移ります。待機枠は全 ID 共通です。履歴の取り込みとプレビューを独立させる場合はデッキを分けてください。
- `signal` が中断されると呼び出し側には `false` が返ります。復号処理は走査線のまとまりごとに中断を確認し、検証途中の画像を表示しません。ハッシュ計算や PNG チャンクの検証中は、その処理が終わるまで次の復号を待ちます。
- `transfer: true` は専用の `ArrayBuffer` 全体を覆う `Uint8Array` 向けです。送信時にすべてのビューが切り離されます。部分配列、プールされた Buffer、共有メモリには既定のコピーを使います。
- `runApp` の文字表示では、大きな画像を先に少数のサンプルで表示し、面積平均を計算し終えてから更新します。表示中の同じ ID を同じ領域で更新するときは、ワーカーが精細な表示を準備し、二重の転送を抑えます。厳密な比較では `progressive: false` を指定できます。通常の `deck.begin()` と `TestScreen` は最初の描画から面積平均を使います。
- Kitty では入力が届くと、送信前かタイルの切れ目で文字の描画に戻れます。低速時は[打鍵の切れ目を待って送信](KITTY-JS.md#転送中の入力)します。すでに送信中のタイルには待ち時間が残ります。[測定方法](SESSION-PERFORMANCE.md)ではキーの反映と画像全体の転送完了を別に調べます。

[Linux での比較結果](SESSION-PERFORMANCE.md#png-interaction-on-linux)では、4K の PNG を更新中に Kitty の疑似端末で入力した文字が返るまでの時間は、再描画上限を毎秒 120 回にそろえると、95 パーセンタイルで 31.17 ms から 12.07 ms に短縮しました。読み取りを毎秒 512 KiB に絞ると、入力を優先する分、打鍵と画像転送の両方が終わるまでの中央値は 2.11 秒から 4.06 秒に延びました。縦長の PNG を文字セルで表示した試験では最長 2.48 秒の入力遅延も観測しました。

[転送が始まった直後にキーを押す試験](SESSION-PERFORMANCE.md#when-a-key-arrives-inside-a-kitty-transfer)では、送信中のタイルが完了するまで待つ時間が効きます。毎秒 512 KiB、120 列 × 32 行の端末で 4K 画像を表示したとき、変更後の応答時間の中央値は既定のプレビューで 817 ms、`--preview-max 480x360` で 48 ms でした。タイルの分割数は端末の列数と行数でも変わります。

## Zig と C、ブラウザからの利用

```zig
var bitmap = try ui.png.decode(allocator, png_bytes, .{
    .max_width = 800, .max_height = 540, .background = 0xffffff,
    .allow_tall = true,
});
defer bitmap.deinit(allocator);
bitmap.image().draw(canvas, .contain, 0xffffff);
```

入力は非インターレースの 8 bit PNG です。グレー、RGB、パレット、グレー＋α、RGBA に対応し、透明な部分は背景色に合成します。縮小には面積平均を使います。APNG、16 bit、インターレースは受け付けません。ICC、ガンマ補正、EXIF による回転は適用しません。

Zig のワーカーで処理を中断する場合は、次のように走査線ごとに区切れます。`cancelled` は `*const std.atomic.Value(bool)` です。`decoder` は内部に自身への参照を持つので、初期化後にコピーや移動をせず、PNG の入力バイトも `deinit` まで保持します。

```zig
var decoder: ui.png.Decoder = undefined;
try decoder.init(allocator, png_bytes, .{ .max_width = 800, .max_height = 540 }, false);
defer decoder.deinit();

while (true) {
    if (cancelled.load(.acquire)) return error.Cancelled;
    if (try decoder.step(8)) break;
}
var verified = decoder.finish().?;
defer verified.deinit(allocator);
```

`init` は先にチャンクと CRC を確認します。`step` が `true` を返すまで、または出力を一度取り出した後は、`finish()` の結果は `null` です。途中で止める場合も `decoder.deinit()` が作業領域を解放します。

- Zig の `ui.png.decode` は未対応の形式に対して `error.UnsupportedPng` を返します。APNG を `error.AnimatedPng` として区別するには `ui.png.decodeDetailed` を使います。[Presenter](PRESENTER.md) の原点を指定してログ横に配置できます。
- C の [tidal_pixels_load_png](../include/tidal_pixels.h) は従来どおり成功時に 1、失敗時に 0 を返します。縦長の画像には `tidal_pixels_load_png_status(ctx, bytes, len, 800, 540, 0xffffff, TIDAL_PNG_ALLOW_TALL)` を使います。こちらの成功値は **TIDAL_PNG_OK（0）** です。失敗時は `TIDAL_PNG_TOO_LARGE` などの理由を返し、元のサーフェスを保持します。
- Node とブラウザの [PixelSurface](../bindings/js/pixels.d.ts) では `surface.loadPNG(bytes, { allowTall: true, maxWidth: 800, maxHeight: 540 })` と指定します。同期処理なので、連続更新する場合はワーカーでの実行を推奨します。

[性能と使用メモリ](PERFORMANCE.md) · [型定義](../bindings/js/attachments.d.ts) · [端末での回帰テスト](../tests/review.py)
