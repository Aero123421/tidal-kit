# PNG を比較して画面の崩れを探す

[English](INSPECT.md) · [画像と文字を組み合わせる](PANES.ja.md) · [アプリの入口](../examples/inspect.zig) · [操作と描画](../examples/inspect_view.zig) · [比較処理](../src/compare.zig)

罫線が 1 ピクセルずれるだけでも、縮小した画面では違いを見落としがちです。Inspect は元の解像度で比較します。まず **D** で変更箇所を見つけて拡大し、**Space** で同じ場所の変更前と変更後を交互に表示できます。

![変更箇所を黄色で示した遊歩道の地図](inspect-difference.png)

## 2 枚を開く

Zig 0.14.1 を使う場合はプロジェクトのルートで実行します。1 行目は[架空の遊歩道の地図](../examples/inspect_map.zig)をメモリ上で 2 枚描きます。2 行目は手元のファイルを読み込みます。

```sh
zig build inspect -Doptimize=ReleaseSafe
zig build inspect -Doptimize=ReleaseSafe -- before.png after.png
```

ビルド済み SDK にも `dist/<target>/bin/inspect` が入っています。Windows では `inspect.exe` を使います。ハイフンで始まるファイル名の前には `--` を置いてください。画像は起動時に一度だけ読みます。

| 操作 | キーボード | マウス |
| --- | --- | --- |
| 境界を動かして左右を見比べる | **W** の後に **← →**。**Shift** 併用で大きく移動 | 境界をドラッグ、または画像内をクリック |
| 差分を強調する | **D** | 上部の Changes を選択 |
| 片方を表示する | **A** で変更前、**B** で変更後。**Space** で切り替え | Before または After を選択 |
| 座標と色を調べる | Wipe 以外で矢印キー。**Shift** 併用で 10 ピクセルずつ移動 | 画像内をクリック。ドラッグで表示範囲を移動 |
| 閾値を変える（ソース版） | `,` と `.` で 1 ずつ、`<` と `>` で 10 ずつ下げる・上げる | |
| 次または前の変更箇所へ移る | **]** または **[** | |
| 拡大・縮小して全体に戻る | **+**、**-**。**0** または **Home** で全体表示 | ホイールで拡大・縮小。ダブルクリックで 2 倍に拡大し、もう一度ダブルクリックすると全体表示に戻る |
| キー操作を見る | **?** で開き **Esc** で閉じる | **? Help** で開き **Esc Close** で閉じる |
| 終了する | **q**、ヘルプを閉じているときは **Esc** も可 | **q Quit** をクリック |

ソース版の[最下段](HINT_BARS.ja.md)でクリックできるのは、表示中の **d Changes** または **w Wipe**、**Space A/B**、Help、Quit です。同じ項目の上で押して離すと実行し、外にずらして離すと取り消せます。矢印、角括弧、拡大縮小、閾値のキーの組は操作の案内です。

Kitty で[幅を 57 列に縮めて](inspect-narrow.png)、**Pine Hill** にポインターを合わせ、ホイールを上に 1 目盛り回してみてください。標高の 386 m が拡大されます。**0** で全体表示に戻ります。下段にズームの案内が収まらなくても操作は有効です。**?** でキーの一覧を開けます。

`--hover` を付けると、クリックせずにポインターの位置の色を読めます。ローカルの Kitty で文字 1 個分の幅をゆっくり動かすと、同じセルの中でも調べる点が変わります。セル単位の端末ではセルの中心を使います。どちらの端末でも、Before・After・Changes では矢印キーで元画像の 1 ピクセルずつ移動できます。ドラッグとホイール拡大にも同じ[座標の判定](TERMINAL.md#pointer-precision)を使います。

座標は左上が (0, 0) です。その点での 2 枚の RGB と、各成分の差の絶対値のうち最大のものを表示します。**1x** は画像全体が収まる倍率です。拡大するたびに 2 倍、縮小するたびに半分になります。文字セルでの表示は記号と配色による近似です。

ジャンプキーは 32 × 32 ピクセルごとに代表の変更点を 1 つ選び、左上から行順に巡回します。1 本の線が複数の区画をまたぐ場合は **D** で全体を確認できます。色が変わった点は黄色、変更前だけに存在する点は赤みのあるオレンジ、変更後だけに存在する点は青緑で示します。

**H** または **?** で[操作一覧](inspect-help.png)を開きます。英字のショートカットは大文字でも小文字でも使えます。小さな端末では **↑** と **↓**、Page Up / Page Down、ホイールで一覧をスクロールし、**Esc** で元の表示に戻ります。操作一覧は文字セルで描き、対応端末では[画像の見えている部分](PANES.ja.md#画像に文字を重ねる)を元の解像度で残します。

### 同じ地点を見ながら閾値を決める

ソース版で、判定が切り替わる直前の状態から地図を開いてみます。

```sh
zig build inspect -Doptimize=ReleaseSafe -- --threshold 121
```

座標 **640, 161** の色差は **122** です。`.` を一度押すと、変更件数が **5,362** から **4,989** に減ります。カーソル位置の 2 色は変わりません。色差が閾値を**超える**とき、または片方にしか画素がないときに変更として数えるためです。`,` で元の基準に戻せます。閾値を変えても座標、倍率、境界、表示モードはそのままです。次の変更点を探すときに `[` または `]` を押します。

現在の閾値は最上段に表示され、幅が狭いときは **T** に省略されます。**?** で CI 用の `--check --threshold N` を現在値入りで確認できます。`before/home.png` と `after/home.png` のようにファイル名が同じ場合は、一番近い、名前の異なる親フォルダーを使って A と B を区別します。見出しに両方の名前が収まらないときは、ヘルプで省略前の名前を確認できます。

## CI で判定する

一度 `zig build apps -Doptimize=ReleaseSafe` でビルドします。終了コードが必要なときは実行ファイルを直接呼び出します。

```sh
zig-out/bin/inspect --check --threshold 2 before.png after.png
```

`--check` は標準出力に JSON を 1 件書き、差分なしで **0**、差分ありで **1**、入力や出力のエラーで **2** を返します。リダイレクト時は `--check` を省略しても標準の出力形式が JSON になります。その場合は差分があっても比較に成功すれば **0** です。

ファイルの読み込みや PNG のデコードに失敗すると、標準エラー出力に **A (before)** または **B (after)** と表示します。両方に問題があれば A を先に報告します。この場合、標準出力には JSON も PNG も書き込みません。

たとえば 1 × 1 の黒い画像で青成分だけを 0 から 3 に変更し、許容値を 2 にすると、次の結果になります。

```json
{"before":{"width":1,"height":1},"after":{"width":1,"height":1},"threshold":2,"pixels":1,"changed":1,"unpaired":0,"max_delta":3,"bounds":{"x":0,"y":0,"w":1,"h":1}}
```

- 画像の左上を合わせ、どちらかの画像に存在する座標を 1 回ずつ数えます。どちらにもない場所は対象外です。
- RGB の 1 成分でも差が許容値を**超える**と、その座標を 1 回数えます。許容値は 0 から 255 までで、既定は 0 です。
- 片方だけにある画素は常に差分となり、`unpaired` にも含まれます。`max_delta` は両方にある画素を対象に、許容値以内の差も含めて集計します。
- `bounds` は差分をすべて含む最小の矩形です。右端と下端は範囲に含めません。差分がなければ `null` です。

差分画像を保存するほか、文字セルの画面を SVG やテキストにも書き出せます。PNG にはバイナリを保持できる Bash や PowerShell 7.4 以降のリダイレクトを使います。

```sh
zig-out/bin/inspect --diff-png --threshold 2 before.png after.png > difference.png
zig-out/bin/inspect --mode difference --svg --width 80 --height 22 before.png after.png > review.svg
zig-out/bin/inspect --snapshot --mono --width 60 --height 14 before.png after.png
```

## アプリに組み込む

```zig
const std = @import("std");
const ui = @import("tidal");

test "tolerate a two-level blue difference" {
    const pair = ui.compare.Pair{
        .before = try ui.image.Image.init(1, 1, &.{ 0, 0, 0 }),
        .after = try ui.image.Image.init(1, 1, &.{ 0, 0, 3 }),
    };
    const stats = pair.measure(2);
    try std.testing.expectEqual(1, stats.changed);
    try std.testing.expectEqual(3, stats.max_delta);
    // A slider or keyboard shortcut can reuse the same scan.
    var thresholds = try ui.compare.Thresholds.init(std.testing.allocator, pair);
    defer thresholds.deinit();
    const first = thresholds.index(2);
    const second = thresholds.index(3);
    try std.testing.expectEqualDeep(stats, first.stats);
    try std.testing.expect(second.stats.bounds == null);
    try std.testing.expect(second.next(null, false) == null);
}
```

`ui.compare.Pair.measure` は 2 枚の RGB データを参照し、追加メモリを確保しません。閾値を固定して使う場合は `ui.compare.Index.init(pair, threshold)` が 8 KiB のフラグで変更箇所を記録します。

閾値を対話的に変える場合は `ui.compare.Thresholds` で元画像を一度だけ読み取ります。確保するメモリは 3 KiB と、2 枚を囲む領域の 32 × 32 ブロックあたり 2 バイトで、最大 131 KiB です。`index` はこのブロックを調べるだけで、追加のメモリ確保や元の画素の読み直しはありません。返されたインデックスはキャッシュを解放した後も使えます。両方を使い終わるまで元の RGB データを変更・解放しないでください。

描画には `ui.image.Viewport` と出力先の RGB バッファを用意して `ui.compare.paint` に渡します。

差分モードでは縮小時に 1 ピクセルだけの変更も表示範囲に投影します。減色やフォントによっては見えにくいので、判定には JSON か元の解像度の差分画像を使います。

## 扱える画像

インターレースなしの 8 ビット静止 PNG が対象です。グレー、グレーとアルファ、パレット、RGB、RGBA を読み込めます。入力は 1 枚あたり 16 MiB まで、各辺 8,192 ピクセルまで、総画素数 8,388,608 までです。アルファは白地に合成します。埋め込みのカラープロファイル、ガンマ、EXIF による回転は適用しません。透明部分の RGB の違いは合成すると消えることがあります。

差分 PNG は両方の画像が収まる大きさで、無圧縮の DEFLATE ブロックを行ごとに出力します。入力の上限を超える大きさになる場合があります。[試験コード](../tests/inspect_cli.py)では PNG の CRC、画素の復元、比較条件、端末操作を確認しています。
