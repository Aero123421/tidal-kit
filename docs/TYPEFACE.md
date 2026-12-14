# ピクセル面に文字を描く

[駅名の幅と高さを確かめる](LABELS.ja.md) · [English guide](LABELS.md)

`ui.typeface` は `ui.raster.Canvas` に、アンチエイリアスをかけたプロポーショナル文字を描きます。内蔵する Inter のアウトラインは2ウェイト合計で 54,592 B です。描画時はスタック上の小さな帯に輪郭の面積を積算します。ヒープ確保、OS のフォント探索、外部ライブラリへの依存はありません。

端末の列に揃える場合は `const mono = ui.typeface.Mono{ .pitch = 10, .oblique = true };` のように 1 列のピクセル幅と傾きを指定します。`mono.metrics` で測り、`mono.text` で描きます。[キーガイド](HINT_BARS.ja.md)の画像表示もこの等幅フォントを使います。組み込みの字形には Noto Sans Mono の通常と太字を使い、外部マスクには傾きを付けません。

## 中央に見出しを置く

```zig
const ui = @import("tidal");
const font = ui.typeface;

fn heading(canvas: ui.raster.Canvas, center_x: f32, center_y: f32) void {
    const style = font.Style{
        .size = 40,
        .bold = true,
        .tracking = -0.8,
        .color = 0x93ebdf,
        .alpha = 240,
    };
    const label = "Tidal Studio";
    const x = center_x - font.width(label, style) / 2;
    _ = font.text(canvas, x, center_y - style.size / 2, label, style);
}
```

- `size` は 1 em のピクセル数で、1〜256 の範囲です。標準は 16 です。通常が Inter 400、`bold = true` が 600 です。文字間に追加する `tracking` は −64〜64 px で、標準は 0 です。範囲外や非有限の指定では描画と計測は 0 を返します。
- `x` は書き出し位置、`y` は em ボックス上端です。ベースラインは `y + 0.864 × size` です。アクセントやディセンダーがボックスからはみ出す場合があります。必要に応じて `canvas.clip` を利用してください。
- `width` と `text` はカーニングと文字間隔を含むペンの移動量を返します。実際に塗られた矩形の幅とは異なります。領域外のグリフも移動量に含まれます。
- 内蔵の各ウェイトには、印字可能な ASCII、Latin-1 の大半、矢印、ダッシュ・引用符など合計 222 個の形があります。未収録文字、制御文字、不正な UTF-8 は四角い代替記号になります。単行描画用です。改行、折り返し、双方向処理、合字や結合文字のシェーピングは行いません。通常の文字セル描画では引き続き端末のフォントを使えます。

## 日本語などを追加する

Zig、C、Rust、Go、Python、JS、TS で同じフォントを使う場合は、[複数サイズをまとめた .tka の作り方](LABELS.ja.md)を参照してください。`--strict` を付けると、生成前に fontTools で指定した文字の収録状況を確認します。`.tka` は合計 16 MiB、文字とサイズの組は最大 8,192 件です。以下は Zig ソースとして固定サイズを組み込む手順です。

アプリに必要な文字とサイズだけを手元のフォントから生成できます。Python と Pillow を使うのは生成時だけです。配布時は使用するフォントの利用条件を確認し、必要な許諾表示を同梱してください。日本語フォントのデータはキットに含めていません。

```sh
python3 src/fonts/coverage.py --font /path/to/font.otf --size 24 --out labels.zig --chars '月明かり、海辺の夜。'
```

`--chars` の代わりに `--file labels.txt` を指定すると UTF-8 ファイルから読み取ります。TTC のフォント番号は `--index` で指定できます。生成される `labels.zig` と `labels.bin` をアプリの Zig ソースと同じディレクトリに置きます。既存ファイルは上書きしません。

```zig
const labels = @import("labels.zig");
const style = ui.typeface.Style{
    .size = 24,
    .fallback = labels.atlas.fallback(),
};
_ = ui.typeface.text(canvas, 12, 18, "Tidal Kit   /   月明かり、海辺の夜。", style);
```

このアトラスは指定したサイズにだけ一致し、両ウェイトで同一の画像を使います。内蔵グリフを優先します。選んだフォントに必要な文字があるか生成後の画面で確認してください。最大 8,192 文字、マスクの総量は 32 MiB までです。

独自のフォントエンジンを使う場合は `Fallback.lookup` から 1 画素 1 バイトの `Mask` を返すか、整形済みのグリフを `typeface.mask` で順に描きます。マスクは最大 512 × 512 画素で、行間に詰め物はありません。`left` と `top` はペン位置と em ボックス上端からのピクセル単位の整数オフセットです。参照元を計測・描画中に破棄しないでください。コールバックは計測時にも呼ばれます。

## 内蔵フォントの再生成

等幅フォントは Debian の fonts-noto-mono 20201225-2 に含まれる Noto Sans Mono と fontTools 4.61.1 を使い、`python3 src/fonts/generate_mono.py /usr/share/fonts/truetype/noto` で再生成します。スクリプトは通常と太字の SHA-256 を確認します。配布時は両書体の著作権表示とライセンスを含む [NOTICE](../NOTICE) を同梱してください。

通常のビルドでは再生成不要です。データは [SIL Open Font License 1.1](../src/fonts/LICENSE-Inter.txt) に従います。配布用のバイナリにはこの著作権表示とライセンスを同梱してください。生成に使用したのは @fontsource-variable/inter 5.3.1 の Latin 用ファイル、fontTools 4.61.1、Brotli 1.2.1 です。生成スクリプトは元ファイルの SHA-256 を照合し、光学サイズ 16、ウェイト 400 と 600 の輪郭とカーニングを出力します。矢印と代替記号はスクリプトで作成しています。

```sh
npm pack --ignore-scripts @fontsource-variable/inter@5.3.1
tar -xzf fontsource-variable-inter-5.3.1.tgz package/files/inter-latin-standard-normal.woff2
python3 src/fonts/generate.py package/files/inter-latin-standard-normal.woff2
zig test src/typeface.zig
```
