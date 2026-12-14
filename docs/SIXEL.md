# SIXEL でスクリーンショットを表示する

[English](SIXEL-PANES.md) · [画像ペイン](PANES.ja.md) · [Inspect](INSPECT.ja.md)

SIXEL 対応の端末では、エージェントのログの横に画像をピクセル単位で表示できます。端末がカーソル位置から画像を描き、文字の上書きや消去で画像を消せることが前提です。比較表示には各画像のパレットを独立して扱える端末を使ってください。

## 文字を重ねても画像の細部を残す

![xterm で Inspect のキー一覧を表示した様子。文字の上下左右には等高線や細い道が残る](inspect-sixel.png)

Zig 0.14.1 を使い、リポジトリのルートで `zig build inspect -- --images=sixel` を実行します。**?** でキーの一覧を開閉します。手前は端末の文字です。地図は見えている部分だけを 4 枚に分け、共通の色表で送ります。分割位置が変わっても山や海の色が変わりません。

Linux と macOS では `TIOCGWINSZ` の画素数を列数・行数で割ってセルの寸法を求めます。値を取得できない場合や割り切れない場合はセル表示です。上の xterm は 96 列 × 24 行で、ウィンドウが 1,156 × 580 px、各辺 2 px の余白を除くと 1,152 × 576 px でした。実寸がわかれば `zig build inspect -- --images=sixel:12x24` のように指定できます。`contact-sheet`、`palette`、`easing`、`sheet`、`timings` でも同じ指定が使えます。フォントや倍率を変えたら値を更新してください。

[各言語の画像描画](PANES.ja.md)はそのまま使えます。全画面で標準入出力を使い、最下行はキーの案内などに残します。自動選択では SIXEL を使いません。明示指定は OS の計測値より優先されます。Windows では端末の対応を確認し、寸法を明示してください。

| 言語 | SIXEL の選択 | 1 セルが 12 × 24 px の場合の指定 |
| --- | --- | --- |
| Zig | `ui.panes.run` の `.protocol = .sixel` | `.sixel_cell = .{ .w = 12, .h = 24 }` |
| C | ゼロ初期化した `tidal_program` に `.images = TIDAL_IMAGES_SIXEL` | `.sixel_cell_width = 12, .sixel_cell_height = 24` |
| Rust | `App::image_protocol` で `ImageProtocol::Sixel` を返す | `App::sixel_cell` で `Some((12, 24))` を返す |
| Go | `ImageProtocol()` で `tidal.ImagesSixel` を返す | `SixelCell() (width, height int)` で `12, 24` を返す |
| Python | `App` または `run_async` に `images="sixel"` | `sixel_cell=(12, 24)` |
| Node.js・TypeScript | `runApp` に `images: "sixel"` | `sixelCell: { width: 12, height: 24 }` が必須 |

1 セルの幅と高さはそれぞれ 1～256 px、画面は各辺 65,535 px 以内です。1 枚の画像は各辺 4,096 px 以内かつ合計 1,048,576 画素以内。最下部のスクロールを避けるため、画像の下に 6 px 以上を残します。高精細表示は 1 画面に 8 枚までです。後から重ねた文字で見える範囲が 16 個以内の矩形に分かれる場合は高精細表示を保ち、それ以上に細かい場合や寸法の制限を超える場合はセル表示になります。

メニュー内の文字だけが変わっても通常は画像を再送しません。メニューや画像を移動すると、画面を描き直して表示範囲を送り直す場合があります。転送量が問題になる場合は画像を小さくするか `--images=cells` を試してください。[xterm での再現手順](TERMINAL-CAPTURES.md#xterm-with-sixel) · [送信内容の検証](../tests/native_sixel.py)

## Node.js のレビュー用 CLI で画像を並べる

端末設定やホスト側で **半角 1 文字分の幅と行の高さ** をピクセル単位で確認します。例えば、文字領域が 1,900 × 760 px、190 列 × 38 行なら `10x20` です。ウィンドウ枠や余白は除きます。下の例の数値を手元の端末に合わせてください。

```sh
node examples/review.mjs --sixel 10x20 --compare
node bindings/js/cli.js review --sixel 10x20 before.png after.png
```

`review` で **C** は比較の切り替え、**Z** は表示領域の拡大、**Q** は終了です。フォントや倍率を変えたら、寸法を更新して再起動します。大きすぎる指定では、画像が隣の欄にはみ出したり、端末がスクロールしたりすることがあります。

`auto` は SIXEL を選びません。端末への問い合わせも行いません。OS 名からは判定できず、端末のビルドやマルチプレクサの設定で対応状況が変わります。画像が出ない、位置がずれる、切り替え時に残像が出る場合は `--cells` に戻せます。細部を元の PNG で確認するには [HTML への書き出し](ATTACHMENTS.md) を使ってください。

## Node.js から使う

```js
import { readFile } from "node:fs/promises";
import { runApp } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";

const deck = await ImageDeck.create({
  mode: "sixel", cellWidth: 10, cellHeight: 20,
  maxWidth: 1280, maxHeight: 960,
});
try {
  await deck.loadPNG("shot", await readFile("capture.png"));
  await runApp({
    overlay: deck, focus: true,
    draw(ui) {
      ui.clear();
      ui.text(0, 0, "Capture   Ctrl+C to exit");
      if (ui.height > 2) deck.draw(ui, "shot", { y: 1, rows: ui.height - 2 });
    },
  });
} finally {
  await deck.destroy();
}
```

`cellWidth` と `cellHeight` は各 1〜256 の整数で、API の既定値は 8 と 16 です。端末の実測値を優先してください。画像同士が重なる配置はエラーになります。画像の下には変化するテキストを置かず、毎フレーム同じ順に `draw` を呼びます。

- 表示領域と画像が同じなら、ログを更新しても画像の送信量は 0 B です。同じ位置と寸法で内容が変わると該当画像を 1 枚送り直します。領域の移動や削除では、文字層を再描画してから残った画像を描き直します。
- `runApp` はリサイズ時とフォーカス復帰時（`focus: true`）に両方の層を更新します。アプリから明示的に `ui.invalidate()` を呼ぶときは `deck.invalidate()` も呼びます。
- 独自の描画ループでは、`deck.begin()`、文字と画像の描画、`deck.prepare(ui)`、`ui.render()` の出力、`await deck.present(write)` の順に実行します。終了時は `await deck.close(write)` の後で `destroy()` します。`prepare` を省くと旧領域を空白で消去するため、新たに描いた文字が欠ける場合があります。
- 書き込み関数は最大 16 KiB のチャンクを受け取ります。出力先が詰まったら `drain` まで待ってから完了させます。画像転送中に同じ端末へログを直接書き込まないでください。

## 画質と転送コスト

元画像を拡大せず、縦横比を保ってセル単位で中央に置きます。縮小時は画素の重なる面積で加重平均します。画像 1 枚の出力は各辺最大 2,048 px、合計最大 1,572,864 画素です。画面の最下端では 6 画素分の余裕を考慮します。画像をロードする時点の `maxWidth`、`maxHeight` にも制約されます。

色は画像ごとに最大 256 色、各 RGB 成分は 0〜100 の整数です。色数が多いときは出現頻度と色の広がりをもとに減色します。連続する同じパターンはランレングス圧縮します。`ImageFrame.sent` は送信した画像数、`deleted` は消去対象の旧配置数、`bytes` は画像層の制御列を含むバイト数です。`compressed` は Kitty の圧縮に使う項目で SIXEL では 0 です。写真や高頻度の変更では送信量が大きくなるため、表示寸法や更新頻度を調整してください。

## 検証

`node --test bindings/js/sixel.test.js` で出力を独立に復号し、画素の被覆、色差、配置、末尾の 6 行未満の処理、再送と消去、書き込み失敗後の復帰を確認できます。

同梱の `examples/review` の 2 枚を原寸で符号化し、別実装の `libsixel 1.10.5` の `sixel2png` でも復号しました。下表は画像本体の DCS 部分だけの転送量と、復号後の全 RGB 成分を原画像と比較した PSNR です。端末の表示品質や転送速度の保証にはなりません。

| 画像 | 復号寸法 | DCS のバイト数 | PSNR |
| --- | --- | ---: | ---: |
| desktop.png | 1280 × 820 | 820,120 | 46.88 dB |
| mobile.png | 390 × 790 | 236,113 | 46.66 dB |

Linux の疑似端末では 190 列 × 38 行で比較、単独表示、再比較、終了を順に実行し、出力画像数と端末属性の復元を確認しました。実端末ごとの描画位置、配色、残像の有無は別途目視確認が必要です。

### xterm 398 での表示例

Linux の Xvfb 上で、SIXEL 対応の xterm 398 を次の設定で起動しました。リポジトリのルートから実行してください。

```sh
xterm -u8 -ti vt340 -xrm '*maxGraphicSize: 2000x1280' \
  -fa 'DejaVu Sans Mono' -fs 14 -geometry 110x32 \
  -e node examples/review.mjs --sixel 12x24 --compare
```

検証環境では左右上下の余白を除くと 1,320 × 768 px で、110 列 × 32 行の 1 セルは 12 × 24 px でした。既定の端末設定では画像欄が空白になり、`-ti vt340` だけを指定すると 132 列 × 40 行で拡大した画像の右端が欠けました。上の `maxGraphicSize` は xterm が描ける画像の上限を広げます。

この設定では同梱の 2 枚を並べ、**Z** で拡大して **←** で画像を切り替え、48 × 20、24 × 10、132 × 40 の順にウィンドウを変更しました。最小サイズでは案内だけが残り、再び広げると画像が欠けずに戻りました。**C** で比較を切り替えても残像はなく、**Q** で終了すると元の画面とカーソルが戻り、`stty -g` の値も起動前と一致しました。
