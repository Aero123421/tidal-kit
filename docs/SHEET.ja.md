# CSV を開いて、選択範囲をパイプに渡す

[English](SHEET.md) · [グリッドの API](DATA-GRID.ja.md) · [アプリ本体](../examples/sheet.zig) · [端末テスト](../tests/sheet.py)

Zig 0.14.1 で `zig build sheet` を実行するか、SDK の `bin` にある `sheet` を起動します。ファイルを指定しないと、世界各地の昼の長さを比較する表が開きます。矢印キーで都市や月を移動すると、それに合わせて上のグラフも変わります。Shift を押しながら範囲を広げると、選択した値の統計を確認できます。

<picture>
  <source media="(max-width: 700px)" srcset="sheet-narrow.png">
  <img src="sheet.png" alt="4 月 15 日のレイキャビク。モデル上の日の出は 04:36、日の入りは 19:23。下の色分けした表で 15 地点の緯度と 12 か月を比較できます。">
</picture>

作例では平年の各月 15 日を使います。[計算モデル](../examples/sheet_sun.zig) は、地軸の傾き 23.44° と正弦波で太陽の赤緯を近似します。曲線上の 2 点は太陽の中心が水平な地平線を通過する時刻です。南中を正午とする**地方太陽時**を使い、タイムゾーン、地形、大気差は考慮しません。表は時間を小数第 1 位まで示します。選択範囲の統計には表の数値を使い、グラフには丸める前の値を使います。

対応するローカルの Kitty ではピクセル単位で描画します。それ以外の端末では [点字パターンで曲線を描きます](sheet-cells.png)。[モノクロ表示](sheet-mono.png) でもカーソル、選択範囲、並べ替えた列が分かります。`--images=cells` で文字による描画に固定し、`--mono` で色を無効にできます。`--images=kitty` は対応端末で標準入力と標準出力を使って全画面表示するときだけ指定してください。

## 自分のデータを開く

`zig build apps -Doptimize=ReleaseSafe` でビルドし、POSIX シェルで次の例を試せます。

```sh
printf 'route,minutes,change\n"Bay, north",26,-2\nHill,18,1\nPort,33,0\n' > routes.csv
zig-out/bin/sheet routes.csv
```

| 操作 | キーとマウス |
| --- | --- |
| 移動 | 矢印キー、ホイール、Home、End、Page Up / Down |
| 範囲選択 | Shift を押しながら移動、セルをドラッグ、または **g** → `B1:C3` → Enter |
| 値の全文を読む | Space で開き、Tab で元の引用符を含む表記に切り替えます。矢印キー、Page Up / Down、ホイールでスクロールし、Esc で戻ります。 |
| 並べ替え | 見出しをクリックするか **s** を押します。並べ替えの印が出た後にもう一度操作すると逆順になります。**r** でファイル順に戻します。 |
| 列幅を変える | 見出しの境界線をドラッグします。**+** と **-** で選択中の列幅を 1 文字分ずつ変えられます。 |
| 先頭列を固定 | **f** で切り替えます。幅が足りないときは選択中のセルを優先します。 |
| 操作一覧 | **?** または F1 |
| 取り消し | Esc で直前の操作から戻ります。表で **q** を押すと何も出力せず終了します。 |

ファイルは読み取り専用で開き、先頭行を見出しとして扱います。先頭行もデータに含める場合は `--no-header` を指定します。`A1` は常に**表示順で最初のデータセル**です。第 256 列の記号は `IV` です。範囲は両端を含み、始点と終点は逆でも構いません。概要欄には、見出しを含めて 1 から数えた元のレコード番号が表示されます。引用符内に改行が入っていても 1 レコードです。

## スクリプトから使う

```sh
zig-out/bin/sheet --print --sort B --range A1:B2 routes.csv
```

```text
Hill,18
"Bay, north",26
```

`--sort` に 1 ～ 2 文字の列記号を指定します。降順にするには `--desc` を加えます。並べ替えた後に `--range` が適用されます。空欄を除いたすべての値が有限の十進数なら 64 ビット浮動小数点数として、それ以外は引用符を解釈した後の UTF-8 バイト順で並べます。同じ値の行はファイル順を保ちます。空欄、欠落したフィールド、ASCII の空白文字だけの値は、昇順でも降順でも末尾に来ます。対話中に並べ替えると選択範囲は 1 セルに戻り、元のレコードにカーソルが追従します。大きな表の並べ替えは [キャンセル可能なワーカー](../examples/sheet_worker.zig) で行います。

パイプの途中で範囲を対話的に指定するには、表示と操作に端末を使い、標準入出力をデータ用に空けます。

```sh
cat routes.csv | zig-out/bin/sheet --tty - > chosen.csv
```

**g** を押して `A1:B2` と入力し、Enter で選択します。画面が更新されたらもう一度 Enter を押します。端末を元に戻してからデータが書き出されます。標準出力が端末なら Enter はセルの詳細を開きます。`--tty` を付けて標準出力をリダイレクトした場合は、表示順のデータを出力します。キャンセルすると何も出力しません。Linux と macOS では制御端末のフォアグラウンドで、Windows ではコンソールに接続した状態で実行します。

- `-` で標準入力を読み取ります。タブ区切りには `--tsv` または拡張子 `.tsv` を使います。`--csv` は拡張子より優先されます。
- `--print` では標準出力をリダイレクトしてください。範囲の指定がなければ全データ行が対象です。フィールドの元のバイト列、引用符、内部の改行を保ちます。レコードの区切りは LF に統一し、欠落したフィールドは空欄で補います。ファイル先頭の BOM と見出しは出力しません。
- 出力には制御バイトや表計算ソフトの数式が含まれることがあります。受け取り側でデータとして適切に扱ってください。見た目を確認するには `--snapshot` を使います。
- `--once` はデータ行数、列数、見出しの有無を返します。入力または出力をリダイレクトした場合の既定の動作です。入力やオプションの誤りは標準エラー出力に理由を書いて終了コード 2 を返します。正常終了とキャンセルは 0 です。
- UTF-8 の LF と CRLF に対応します。上限はファイル全体で 16 MiB、見出しを含む 100 万レコード、256 列、存在するフィールド 800 万個、デコード後の各フィールド 64 KiB です。選択範囲の統計は最大 4,096 セル、デコード前のデータで 128 KiB までを対象にします。これを超えてもセル数は表示され、範囲を書き出せます。

## 不具合報告用に表示を保存する

```sh
zig-out/bin/sheet --snapshot --width 57 --height 16 --range F3
zig-out/bin/sheet --svg --mono --range E3:F4 > daylight.svg
```

どちらも文字セルで描画し、ファイル名や表示中のデータが入ることがあります。SVG では 1 セルを 10 × 20 とし、文字にはローカルフォント、太陽の軌跡にはベクターの点を使います。このページの PNG は Kitty のウィンドウをそのまま撮影したものです。[撮影手順](TERMINAL-CAPTURES.md)

## Zig でフィールドを読む

`ui.records.Delimited` は入力を参照し、行ごとに 4 バイト、存在するフィールドごとに 4 バイトの索引を作ります。参照は定数時間です。二重引用符を重ねてエスケープした値だけがデコード用の作業領域を使います。`deinit` まで入力を保持してください。

```zig
const std = @import("std");
const ui = @import("tidal");

test "keep exact CSV spelling alongside a decoded label" {
    const bytes = "city,comment\r\n東京,\"a \"\"quoted\"\" word\"\r\n";
    var data = try ui.records.Delimited.init(std.testing.allocator, bytes, .{});
    defer data.deinit();

    const field = data.cell(1, 1).?;
    var scratch: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a \"quoted\" word", try field.value(&scratch));
    try std.testing.expectEqualStrings("\"a \"\"quoted\"\" word\"", field.raw());
    try std.testing.expect(data.cell(1, 2) == null);
}
```

TSV には `.delimiter = '\t'` を、列数を揃える必要がある場合は `.ragged = .reject` を指定します。フィールドがない場合は null を返し、存在していて空の場合は長さ 0 のスライスを返します。[パーサー](../src/delimited.zig) · [並べ替え](../examples/sheet_order.zig) · [表示と選択](../examples/sheet_table.zig)
