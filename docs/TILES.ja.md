# 端末で PNG を並べて選ぶ

[English](TILES.md) · [操作](../examples/contact_view.zig) · [描画](../examples/contact_paint.zig) · [PNG 読み込み](../examples/contact_load.zig) · [端末テスト](../tests/contact_sheet.py)

<picture>
  <source media="(max-width: 700px)" srcset="contact-sheet-narrow.png">
  <img src="contact-sheet.png" alt="端末に並ぶ6枚のPNG。Easingにプラス印が付き、カーソルはPaletteを指している">
</picture>

不具合の報告に添えるスクリーンショットを選んだり、書き出した画像を見比べたり、そのまま次のコマンドにパスを渡したりできます。上の画面はこのリポジトリにある PNG ファイルを表示したものです。チェックアウトしたディレクトリから試せます。

```sh
zig build contact-sheet -- docs/inspect.png docs/easing.png docs/palette.png \
  docs/timings.png docs/sheet.png docs/logs.png docs/inspect-help.png \
  docs/inspect-difference.png
```

**→** で `easing.png` に移ります。サムネイルが見えたら **Space** を押してプラス印を確認します。`palette.png` に移るには **→** を押します。2 列なら **←** の後に **↓** を押します。端末の幅を変えると画像が並び直されます。寸法表示は `palette.png` のまま、**Enter** の出力は `docs/easing.png` の 1 件です。

表示済みの画像なら矢印キーに続けてすぐ **Space** を押せます。ページを移った直後や読み込み中にキーを押すと **Mark skipped** と画像番号が表示されます。**Enter** を押すと、出力する前にその画像へ戻って確認できます。画像が表示されたら **Space** で印を付けます。

| 操作 | キー | マウス |
| --- | --- | --- |
| 移動する | 矢印、Home、End、Page Up、Page Down | 画像か見出しをクリック。ホイールで行移動 |
| 1 枚を大きく見る | Tab で切り替え。Esc で一覧へ | ダブルクリック、または下端の Tab をクリック |
| 印を付ける、外す | Space | 下端の Space をクリック |
| 印を付けた項目を出力。印がなければ現在の項目を出力 | Enter | 下端の Enter の上で押して離す |
| 出力せず終了 | q、または一覧で Esc | 下端の q をクリック |

番号は入力順です。ページを移動しても印は残ります。ファイルが見つからない、形式が未対応、読み込みに失敗したなどの場合は理由が表示され、その画像には印を付けられません。画像の表示を待って確定してください。20 列 × 6 行未満では選択操作を一時停止します。**q** は小さい画面でも使えます。

## パイプで使う

Linux や macOS で出力をリダイレクトする場合は `--tty` で制御端末を使います。対話時の `--read0` にはこの指定が含まれます。空白、改行、バックスラッシュ、UTF-8 として不正なバイトが含まれるパスをそのまま扱うには、入出力の両方を NUL 区切りにします。

```sh
zig build apps -Doptimize=ReleaseSafe
find docs -name '*.png' -print0 |
  zig-out/bin/contact-sheet --read0 --print0 > selected.paths
```

選んだパスは重複を保ったまま入力順に出力します。`--print0` を省略すると、画面表示用にエスケープした名前を 1 行ずつ出力します。`--print0` では標準出力のリダイレクトが必要です。出力は **Enter** で確定したときだけで、キャンセル時は 0 件です。出力ファイルはシェルが起動前に開きます。

`--start 3` で 3 件目から、`--preview` で 1 枚表示から開始します。`--snapshot 60 16` は端末を開かずにセル表示をプレーンテキストで出力します。オプションはパスの前に書き、先頭がハイフンのパスには `--` を前置してください。

[Kitty](PANES.ja.md) では RGB 画像を表示できます。[`--images=cells`](contact-sheet-cells.png) と [`--mono`](contact-sheet-mono.png) も試せます。制御端末ではセル表示を使います。名前、印、クリック領域はどの表示方法でも利用できます。

## 自分のアプリでカードを並べる

[Rust](../bindings/rust/README.md#lay-out-a-virtual-card-grid) · [Go](../bindings/go/README.md#show-a-virtual-grid-of-cards) · [Python](../bindings/python/README.md#page-through-a-grid-of-cards) · [JavaScript / TypeScript](../bindings/js/README.md#browse-a-virtual-grid-of-cards) · [C](../include/tidal.h) · [Zig](../src/tiles.zig)

データの件数と端末上の絶対座標で表した矩形を渡します。データ本体はコピーしません。列数と行数は 1 ページに入る枠の数です。最小の高さには見出しの行も含めます。余ったセルは分配するため、隣り合うカードの幅が 1 セル異なる場合があります。

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "keep the same card selected when three columns become one" {
    const Tiles = ui.layout.Tiles;
    const count = 1_000_000;
    var options = Tiles.Options{
        .min_width = 24, .min_height = 7, .gap_x = 2, .gap_y = 1,
        .reveal = 11,
    };
    const page = Tiles.init(.{ .w = 80, .h = 17 }, count, options);
    try t.expect(page.columns == 3 and page.rows == 2);
    try t.expect(page.first == 6 and page.end == 12);
    for (page.first..page.end) |i| {
        const r = page.rect(i).?;
        try t.expect(page.hit(r.x, r.y) == i);
    }

    options.first = page.first;
    options.reveal = page.step(11, .down);
    const small = Tiles.init(.{ .w = 33, .h = 17 }, count, options);
    try t.expect(small.first == 13 and small.end == 15);
    try t.expect(small.rect(14) != null);
}
```

- 描画するのは 0 始まりの `first..end` の範囲です。矩形と当たり判定の原点は渡した領域と共通です。子キャンバスで `view` を呼ぶときは、その原点を引きます。
- マウス操作には直近の描画に使った配置を残します。隙間や空き枠に対象はありません。データを入れ替えたら、件数が変わらなくても古い当たり判定を破棄します。
- `step` ではページをまたいで移動できます。左右キーは行の端で止まり、下の行が短ければ最後の項目に移ります。再描画時に `first` と移動先の `reveal` を渡します。表示領域が空の間は前回の開始位置を保持します。大きさの異なるボタン間の移動には[矢印キーによるフォーカス移動](NAVIGATION.ja.md)を使えます。
- C の関数は `tidal_tiles_layout`、`tidal_tiles_rect`、`tidal_tiles_hit`、`tidal_tiles_step` です。移動先の指定がない場合やヒットしなかった場合は `TIDAL_TILE_NONE` を使います。C と Wasm の上限は 4,294,967,295 件です。[言語間の比較テスト](../tests/tiles_parity.py)でもこの境界を確認しています。

## 読み込みとメモリの上限

この作例は 4,096 パスまで、1 件 4,096 バイト、入力全体で 256 KiB まで受け付けます。読み込むのは通常ファイルです。バックグラウンドで 1 枚ずつ、カーソルのある画像から先に復号します。キャッシュは最大 1,024 × 640 ピクセルの画像を 8 枚まで保持します。これにワーカーが処理中の 1 枚が加わります。終了時には進行中の読み込みと復号を待ちます。[スナップショット出力](../examples/contact.zig)は表示するページだけを同期的に読み込みます。

[PNG デコーダー](../src/png.zig)が扱うのは非インターレースの 8 ビット静止画です。この作例での上限は 16 MiB、16,777,216 画素、幅 8,192、高さ 32,768 です。透過部分は白に合成し、カラープロファイルと EXIF の向きは無視します。寸法は元画像の値です。原寸で比較する場合は [Inspect](INSPECT.ja.md) を使えます。
