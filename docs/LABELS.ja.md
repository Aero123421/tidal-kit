# 翻訳したラベルは枠に収まるか

[English](LABELS.md) · [Python の実装](../bindings/python/proof.py) · [画像を組み込む](PANES.ja.md) · [文字の描画](TYPEFACE.md)

駅名表示に使える幅は 760 px。「新大阪 Shin-Osaka」をこの大きさで描くには 838 px 必要です。青い線が **k** の途中を通り、切れてしまう 78 px が赤く見えます。

![Kitty で駅名の幅を比較。5 件のうち 3 件が枠内に収まり、新大阪は 78 px 超過](labels.png)

## まず手元で確かめる

フル SDK と Python 3.9 以降を用意します。ソースから始める場合は 1 行目を Zig 0.14.1 で実行します。残りのコマンドはそれぞれ独立しています。PNG の出力には新しいファイル名を使ってください。シェルのリダイレクトでは、検査に失敗した場合もファイルが開きます。

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/proof.py
python3 bindings/python/proof.py --images=cells --width 250 'Lyon' 'Zürich Flughafen'
python3 bindings/python/proof.py --check --size 36 --width 256 'Lyon' 'Zürich HB'
python3 bindings/python/proof.py --png --size 36 --width 256 'Zürich HB' > zurich.png
```

- **↑ ↓**、ホイール、表の行のクリックで駅名を選びます。長い一覧では **Home**、**End**、**Page Up/Down** も使えます。
- **← →** で幅を 1 px ずつ、**Shift** を押しながらなら 10 px ずつ変えます。定規をドラッグするときは、指を離すまで目盛りの間隔を固定します。
- **f** で最も長い駅名に合わせます。上限は 2,048 px です。**b** は内蔵書体の太さを切り替えます。**e** で選択中の駅名を編集します。入力や貼り付けの後、**Enter** で採用、**Esc** で取り消します。元のファイルは変更しません。
- 編集を終えて **Enter** を押すと、端末を元に戻して全件の JSON を標準出力へ書きます。**q** または **Esc** で何も出力せず終了します。標準出力をリダイレクトした状態で操作するには制御端末が必要です。

プレビューは指定サイズで実際に描いた画像を拡大縮小します。表の値は原寸です。非常に長い文字列はプレビューの外まで続く場合があります。[5 件に幅を合わせた画面](labels-narrow.png)、[文字だけの定規](labels-cells.png)、[xterm の SIXEL 表示](labels-sixel.png)も比較できます。`--images=sixel:12x24` は [SIXEL に対応する端末](SIXEL-PANES.md)でセルの実寸が 12 × 24 px の場合に使います。`--snapshot 60 16` は端末を開かずにプレーンテキストを出力します。

## 使う文字だけを追加する

内蔵する Inter の形は各ウェイト 222 個です。撮影時と同じ表示を試すには、生成用の環境に FreeType 対応の Pillow と fontTools を用意します。`--font` には手元の Noto Sans CJK Regular のパスを指定します。フォント本体と生成済みアトラスは同梱していません。マスクを配布する前にフォントの利用条件を確認してください。

```sh
printf '%s\n' '新大阪 Shin-Osaka' '東京 Tokyo' '京都 Kyoto' '新横浜 Shin-Yokohama' '品川 Shinagawa' > stations.txt
python3 src/fonts/coverage.py --strict --font /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc \
    --size 96 --file stations.txt --out stations.tka
python3 bindings/python/proof.py --atlas stations.tka --file stations.txt --size 96 --width 760
```

生成ツールは最大 4 MiB の UTF-8 を読み、U+00A0 未満の文字を除きます。`--strict` は対象の文字が指定した書体の文字マップに収録されているか調べます。字形の良し悪しは画面でも確認してください。fontTools が必要なのはこのオプションだけです。フォントコレクションの書体は `--index` で選びます。`--size` を複数回指定するとサイズ違いのマスクをまとめられます。既存ファイルは上書きしません。

`.tka` は文字ごとの濃淡マスクを格納します。内蔵の輪郭がある文字はそちらが優先です。両ウェイトで同じマスクを使い、整数サイズが一致したときだけ読み出します。生成後の読み込みにフォントエンジンや外部 Python パッケージは不要です。この例のマスクは 10 文字で 84,960 バイトです。同じファイルでサイズを 48 にすると不足数を確認できます。文脈に応じた字形の選択や双方向処理が必要な場合は、ホスト側で整形して位置を指定したマスクを渡します。通常の文字セルは端末側のフォントで表示されます。

## ビルド時に検査する

`--check` は全件を 1 個の JSON オブジェクトにまとめます。`--file` で渡せるのは最大 128 行、各行は UTF-8 で 256 バイト以内です。空白や重複は保持します。空白だけの行や制御文字は受け付けません。

| 結果 | 意味 |
| --- | --- |
| 終了コード 0 | すべての文字が揃い、全件が枠に収まります。 |
| 終了コード 1 と JSON | 幅の超過か代替文字があります。`labels[].overflow` と `labels[].missing` はそれぞれ確認できます。 |
| JSON がなく、標準エラーに診断がある | 指定か入力に問題があります。出力を読む前に終了コードを確認します。 |

`--png` は枠に収まる 1 件を不透明な RGB 画像として出力します。幅は指定値、高さは計測値です。検査に失敗すると画像は出力しません。たとえばサイズ 36 の「Lyon」は **y** の下端が 36 px の枠を越えるため、必要な寸法は 80 × 39 px です。

## Zig で計測して PNG に書き出す

`advance` は末尾の空白を含むペンの移動量です。描画の外接矩形は輪郭の制御点とマスクの領域を含みます。両方を収める範囲を求め、外側に丸めます。先頭が左へ張り出す場合は開始位置を右へずらします。ベースラインの基準は em ボックスの上端です。マスクを描く原点に端数があるときは、余白をさらに 1 px 取ります。

リポジトリ直下に `labels.zig` として保存します。描く前に外形を確認し、生成した PNG を読み戻して元の RGB と一致するところまでテストします。

```zig
const std = @import("std");
const ui = @import("tidal");

test "a label fits, including the descender and the trailing space" {
    const w = 192;
    const h = 48;
    var rgb: [w * h * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(w, h, &rgb);
    const canvas = surface.canvas();
    canvas.clear(0xfaf8f1);

    const style = ui.typeface.Style{ .size = 36, .color = 0x152741 };
    const text = "Nagoya ";
    const m = ui.typeface.metrics(text, style);
    const x = -@floor(@min(0, m.left));
    const y = -@floor(@min(0, m.top));
    try std.testing.expect(m.missing == 0);
    try std.testing.expect(x + @ceil(@max(m.right, m.advance)) <= w);
    try std.testing.expect(y + @ceil(@max(m.bottom, style.size)) <= h);
    _ = ui.typeface.text(canvas, x, y, text, style);

    var storage: [try ui.png.encodedSize(w, h)]u8 = undefined;
    const bytes = try ui.png.encodeBuffer(&storage, surface.image());
    var decoded = try ui.png.decodeExact(std.testing.allocator, bytes, 0xffffff);
    defer decoded.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, &rgb, decoded.rgb);
}
```

```sh
zig test -j1 --dep tidal -Mroot=labels.zig -Mtidal=src/root.zig
```

`encodedSize` は圧縮結果を収めるための上限です。入力と出力は別のバッファに用意し、返ってきた範囲だけを書き出します。メモリ使用量を抑えながら行ごとに書く場合は [ストリーミング用のエンコーダー](../src/png_encode.zig)が使えます。大きな出力はサムネイル読み込みの上限 16 MiB を超える場合があります。

## ホスト言語から同じマスクと画像を使う

| ホスト | アトラスの設定 | 描画面で計測 | 描画面全体を保存 |
| --- | --- | --- | --- |
| [Zig](../src/packed_atlas.zig) | `ui.typeface.PackedAtlas.init` と `atlas.fallback()` | `ui.typeface.metrics` | `ui.png.encodeBuffer` |
| [C](../include/tidal_pixels.h) | `tidal_pixels_set_atlas` | `tidal_pixels_metrics` | `tidal_pixels_encode_png` と `tidal_pixels_output` |
| [Rust](../bindings/rust/README.md) | `set_atlas` | `metrics` | `encode_png` |
| [Go](../bindings/go/README.md) | `SetAtlas` | `Metrics` | `EncodePNG` |
| [Python](../bindings/python/README.md) | `set_atlas` | `metrics` | `encode_png` |
| [JS と TS](../bindings/js/README.ja.md) | `setAtlas` | `metrics` | `encodePNG` |

Zig ではアトラスと参照元のバイト列を最後の描画まで保持します。他の言語は描画面にコピーします。リサイズ後も使え、差し替えに失敗しても以前のアトラスが残ります。C と Rust の PNG 出力は借用なので、描画面を再利用する前に必要な分をコピーします。Go、Python、JS、TS は独立したバイト列を返します。書き出し範囲には描画時のクリップ外も含みます。

[言語間の比較テスト](../tests/image_parity.py)は文字の寸法、マスク、画素、PNG のバイト列を検証します。[CLI テスト](../tests/label_proof.py)では貼り付けの中断、リサイズ、JSON のリダイレクト、終了後の端末状態も確認します。
