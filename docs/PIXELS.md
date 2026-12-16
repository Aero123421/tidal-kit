# 外部アプリにピクセル描画を組み込む

`tidal-kit/pixels` は、文字セルとは別に RGB24 の画面を持つオプションです。アプリ側で使う部分だけを読み込み、同じ描画結果をブラウザ、画像対応端末、従来の TUI に出せます。ライブラリ自身による端末モードの変更や自動送信はありません。

| 表示先 | 呼び出し | 使いどころ |
| --- | --- | --- |
| 文字ベースの端末 | `pixels.drawTo(ui, placement)` | グラフ、表紙、背景を文字 UI に埋め込む |
| Kitty Graphics 対応端末の連続表示 | `await panel.present(pixels, box, write)` | スクリーンショットの変化した部分だけを送る |
| Kitty Graphics 対応端末 | `pixels.kitty(id, cols, rows)` | 文字セルより細かな装飾や書体を含む画面を送る |
| ブラウザの Canvas 2D | `pixels.blit(ctx)` | ピクセル等倍で表示する |
| PNG ファイル | `pixels.encodePNG()` | [文字の収まりを検査](LABELS.ja.md)して、描画面全体を保存する |
| ほかの表示エンジン | `pixels.rgb()` | RGB24 のコピーを渡す。WebGL などへの転送はホストが担当 |

[PNG の読み込みとエージェントの画像表示](ATTACHMENTS.md) では、同期処理とワーカーを使う方法を紹介しています。[ゲージと凡例の色をそろえる](PAINTS.ja.md) では円弧の描き方と各 SDK のグラデーション API を比較できます。

## JavaScript と TypeScript

コアの npm パッケージに `pixel.wasm` と型定義が入っています。通常の `import { Tidal } from "tidal-kit"` はピクセルモジュールを読み込みません。Node.js 20 以上なら、次の例を導入済みのアプリ内で `scene.mjs` として保存して使えます。

```js
import { PixelSurface } from "tidal-kit/pixels";

export function paint(s, t = 0) {
  s.gradient(0, 0, 640, 360, { top: 0x101222, bottom: 0x251940 })
   .glow(190 + 100 * Math.sin(t), 140, 190, { color: 0x704dff })
   .glow(450, 245, 185, { color: 0x2ce9ae, opacity: 0.85 })
   .shadow(94, 80, 452, 216, { radius: 32, blur: 28 })
   .glass(94, 72, 452, 216, { radius: 32, blur: 24, tint: 0x102028, opacity: 0.35 })
   .border(94, 72, 452, 216, { radius: 32, opacity: 0.24 });
  s.text(136, 119, "Tidal Kit", { size: 44, bold: true });
  s.text(138, 190, "Surface  /  01", { size: 18, tracking: 0.6, color: 0xb8fce6 });
}

export const pixels = await PixelSurface.create(640, 360);
```

ブラウザでは ESM の解決をバンドラーや import map で設定するか、配布ディレクトリ内の `pixels.js` を直接 import します。既定では同じ場所の `pixel.wasm` を読みます。バンドラーが別の場所へ出力する場合は `PixelSurface.create(width, height, wasm)` の第3引数に、アプリが用意した信頼できる Wasm バイト列または `WebAssembly.Module` を渡してください。

### ブラウザで表示する

```js
import { paint, pixels } from "./scene.mjs";

const canvas = document.createElement("canvas");
canvas.width = pixels.width;
canvas.height = pixels.height;
document.body.append(canvas);
const ctx = canvas.getContext("2d");
let request;
function frame(now) {
  paint(pixels, now / 1000);
  pixels.blit(ctx);
  request = requestAnimationFrame(frame);
}
frame(0);
window.addEventListener("pagehide", () => {
  cancelAnimationFrame(request);
  pixels.destroy();
}, { once: true });
```

`blit` は RGB に不透明なアルファ値を加え、再利用する ImageData に書き込みます。CSS の表示サイズとキャンバスのピクセル数の対応はブラウザ側で設定してください。

### 通常の端末で文字と組み合わせる

```js
import { runApp } from "tidal-kit";
import { pixels } from "./scene.mjs";

try {
  await runApp({
    fps: 20,
    draw(ui, { time }) {
      pixels.clear(0x10182a)
        .glow(280 + 130 * Math.cos(time), 160, 210, { color: 0x55ccbb })
        .circle(340 + 140 * Math.sin(time), 160, 62, { color: 0xffbd98 });
      ui.clear();
      pixels.drawTo(ui, { height: Math.max(0, ui.height - 1), fit: "cover" });
      ui.text(1, ui.height - 1, "夕凪    q で終了");
    },
    onEvent(e, { stop }) {
      if (e.type === "key" && e.text === "q") stop();
    },
  });
} finally {
  pixels.destroy();
}
```

`drawTo` は 1 セルを上下 2 色に分け、同じ色の連続区間をまとめて既存の Tidal オブジェクトに描きます。出力と差分管理はコア側に残り、ほかの部品を重ねられます。表示位置の `x`、`y` と `width`、`height` の単位は文字セルです。拡縮は最近傍で、`fit` は `contain`（既定）、`cover`、`stretch` から選べます。小さな文字は縮小すると判別しづらいため、通常端末では `ui.text` で重ねると読みやすくなります。カラー情報が使えないときには文字中心の表示を用意してください。

### 画像対応端末へ送る

`paint(pixels)` の後に `pixels.kitty(17, 80, 22)` を呼ぶと、現在のカーソル位置に 80 列 × 22 行で表示する命令が Uint8Array で返ります。戻り値をホストの writer に渡してください。端末の対応状況を確認したうえで、専有できる 1 以上の画像 ID を割り当てます。削除時は `pixels.removeKitty(17)` の戻り値を送ります。どちらのバイト列も独立したコピーなので、出力待ちの間に次の描画ができます。

この `pixels.kitty()` は毎回画像全体をエンコードします。連続更新では次の `KittyPresenter` を使えます。[Zig の画像表示](PRESENTER.md) も参照してください。

### エージェントの画像を差分で更新する

ログが流れても画像が同じなら、画像の送信は 0 バイトです。設定を変えた前後のスクリーンショットなど、同じ位置に繰り返し出す画像には 1 個の `KittyPresenter` を使い回します。次の例は Kitty Graphics が使えると確認した端末に、ホストが確保した領域を使って描きます。`frames` は `PixelSurface` を順に返すイテレータ、`write` は下記の送信関数です。

```js
import { KittyPresenter } from "tidal-kit/pixels";

export async function preview(frames, write) {
  const panel = new KittyPresenter({ compression: true, maxPixels: 1920 * 1080 });
  const box = { x: 0, y: 2, cols: 80, rows: 24 };
  let total = 0;
  try {
    for await (const surface of frames) {
      const stats = await panel.present(surface, box, write);
      total += stats.bytes;
    }
  } finally {
    await panel.close(write);
  }
  return total;
}
```

**送信と復旧**　ホストが標準出力への書き込みを直列化します。送信中はログや別の画像の命令を間に挟まないでください。`write(bytes)` は 1 回分の独立した `Uint8Array` を受け取ります。同期的に全量を受け取るか、出力先の混雑が解消してから完了する Promise を返します。Node のストリームに接続する場合、ホストでストリームの error イベントも処理した上で、例えば次のように書き込み完了を待ちます。

```js
const write = bytes => new Promise((resolve, reject) => {
  process.stdout.write(bytes, err => err ? reject(err) : resolve());
});
```

- 上の例は各パケットの完了を待ちます。ホストでまとめて送る場合も、出力先が詰まったら必ず消費を待ちます。`write` の例外、Promise の拒否、戻り値の `false` は送信失敗です。次回の `present` または `close` で途中の命令を終端し、使用した ID を削除します。表示を続ける場合は全タイルを再送します。
- 別途まとめた出力のフラッシュに失敗した場合や端末の再描画が必要な場合は `panel.invalidate()` を呼びます。`close` が失敗した場合は同じ出力先で再試行できます。成功後の再度の `close` は何も送信しません。
- 同じ presenter の操作は 1 件ずつ `await` します。送信中に別の `present` や `close` を呼ぶと拒否されます。入力頻度が送信速度を上回る場合は、ホストで最新の画像 1 枚だけを保留します。画像の内容は `present` の呼び出し中に同期的に取り込むので、元の surface は直後から再利用できます。surface の破棄は呼び出し側の責任です。

**配置と範囲**　`x` と `y` は左上から 0 始まりのセル座標で、既定値は 0 です。`cols` と `rows` は各 1 以上、配置は 8,192 × 8,192 の範囲内、面積は最大 1,048,576 セルです。実際の端末に収まるように指定してください。原稿の寸法、配置、表示寸法が変わると、旧配置を削除して全面を再送します。表示後はカーソルが画面左上に戻ります。ホスト側で同期描画を行う場合は `synchronized: false` とします。

- 画像とセルの両方で境界を合わせられる位置だけで、最大 16 × 16 タイルに分けます。画像とセルの寸法が互いに素の軸は分割しません。80 列 × 24 行なら 800 × 480 px など、各寸法がセル数の倍数になる画像が適しています。
- 同じモジュール内の presenter は初回表示時に重複しない連番 256 個を予約し、`close` 成功時に解放します。削除命令の対象は使用した ID のみです。複数プロセスやワーカー、別の画像描画機能と端末を共有する場合は、アプリで範囲を分けて `firstId` を 1〜0xffffff00 で指定します。
- 検出は RGB24 のバイト比較です。比較用に最大 `3 * maxPixels` バイトを保持し、寸法変更時には一時的に旧画面と新画面が共存します。`maxPixels` の既定値と上限は 8,388,608 です。超過した原稿は既存の表示を維持して拒否します。画像履歴は持ちません。
- `compression: true` で Node の `node:zlib` を必要時に読み込み、64 B 以上のタイルを最大 3 枚ずつ並列に非同期圧縮し、送信は 1 枚ずつ行います。送信量が減る場合だけ圧縮結果を使います。1 MiB を超えるタイルはストリームで処理します。再利用する作業バッファは既定の無圧縮で最大 3,072 B、圧縮時で最大 1 MiB です。圧縮器、入出力ブロック、送信パケットには別途メモリを使います。無圧縮ならブラウザでも使用できます。[転送方式と実測値](KITTY-JS.md)
- 戻り値の `tiles` は総タイル数、`sent` は送った枚数、`compressed` はそのうち圧縮した枚数、`deleted` は削除命令数、`bytes` は制御命令を含む出力バイト数です。

## 合成と文字

- 座標の原点は左上です。`rect`、`line`、`glow` などは小数のピクセル座標を受け取ります。`pixel` と `mask` は整数です。色は `0xRRGGBB`、JS の `opacity` は 0〜1 です。合成後の画面は不透明です。
- `clip(x, y, w, h, callback)` は同期コールバック中の書き込みを制限します。原点は移動しません。最大 32 段まで重ねられ、例外時にも元の範囲へ戻ります。コールバック内では `resize`、`writeRGB`、`destroy` は使えません。
- `glass` は既存画面をぼかし、上から色を重ねます。opacity が 0 のときはぼかしだけを適用します。blur は 0〜256 の整数です。背景を描き直してから毎フレーム適用すると、ぼかしの累積を避けられます。
- `composite(layer, x, y, w, h, { radius: 12, opacity: 0.8 })` は別の PixelSurface を角丸で重ねます。JS はコピー後に描くので同じ画面の一部に全体を縮小して貼ることもできます。
- `text` と `measure` はともに横方向の送り幅を返します。サイズは 1〜256 px、字間は −64〜64 px、1 回の UTF-8 文字列は最大 4,096 バイトです。内蔵書体はラテン文字と一部記号向けです。[内蔵書体](TYPEFACE.md) の対象外では代替グリフが出ます。

### 日本語をピクセルで描く

ホストのフォントやアイコンから作った 8 ビットのカバレッジマスクを `mask` で着色できます。ブラウザで日本語の書体が利用できる場合の例です。マスクは表示内容が変わったときに作り直します。

```js
const mask = new OffscreenCanvas(220, 48);
const ctx = mask.getContext("2d");
ctx.font = "bold 28px sans-serif";
ctx.fillText("夕凪のアトリエ", 0, 35);
const rgba = ctx.getImageData(0, 0, 220, 48).data;
const coverage = Uint8Array.from({ length: 220 * 48 }, (_, i) => rgba[4 * i + 3]);
pixels.mask(coverage, 220, 48, 136, 124, { color: 0xffffff });
```

## C / C++

`zig build pixels -Doptimize=ReleaseSafe` で専用の共有ライブラリと Wasm を生成できます。C からは [tidal_pixels.h](../include/tidal_pixels.h) を読み込み、`tidal_pixels` をリンクします。色は 0xRRGGBB、アルファ値は 0〜255 の整数です。

```c
#include "tidal_pixels.h"
#include <stdio.h>

int main(void) {
    tidal_pixels_ctx *p = tidal_pixels_create(320, 180);
    if (!p) return 1;
    int ok = tidal_pixels_clear(p, 0x102138)
        && tidal_pixels_glow(p, 120, 60, 95, 0x68ddbc, 240)
        && tidal_pixels_glass(p, 32, 22, 256, 136, 18, 12, 0x111622, 130)
        && tidal_pixels_text(p, 60, 60, "Tidal", 5, 36, 1, 0, 0xffffff, 255) > 0;
    if (ok) {
        const uint8_t *rgb = tidal_pixels_data(p);
        printf("First pixel = %u, %u, %u\n", (unsigned)rgb[0], (unsigned)rgb[1], (unsigned)rgb[2]);
    }
    tidal_pixels_destroy(p);
    return !ok;
}
```

### 所有権と上限

縦横は各 1〜8,192、合計 8,388,608 ピクセル以下です。RGB24 の本体には幅 × 高さ × 3 バイトが必要です。たとえば 640 × 360 では 691,200 バイトです。ぼかしの作業領域、入力用の転送領域、Kitty エンコード結果、JS 側の ImageData は利用時に追加されます。サイズ変更は新しい領域を確保してから旧画面を破棄するため、両方の領域が一時的に必要です。

C の `tidal_pixels_data` は resize または destroy まで借用できる可変 RGB24 配列です。先頭から R、G、B の順に、左から右、上から下へ余白なく並びます。直接書くとクリップを通りません。元画像やマスクには有効な独立したメモリを渡してください。ハンドルは排他的に使用し、解放は一度だけ行ってください。JS の `rgb()` は独立したコピーで、`destroy()` は複数回呼べます。

## すぐに編集できるサンプル

![Halo のフレーム](halo.jpg)

展開したプロジェクトで次のコマンドを実行し、[paint 関数のある雛形](../bindings/js/pixel-starter.js) をアプリにコピーします。レジストリへの接続は不要です。

```sh
node bindings/js/cli.js init halo --pixels
cd halo
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start
```

1〜3 で色、Space で停止・再生、Q で終了します。通常端末は半ブロックの描画です。モノクロ用の `drawTo(ui, { monochrome: true })` は各文字セルに対応する上下2点の輝度から文字を選びます。POSIX シェルから `node main.js --frame > halo.ppm` で元解像度の画像を保存できます。
