# ラベルを省略する、検索の一致箇所を残す

[English](READABLE-LABELS.md) · [ボタンの折り返し](FLOW.ja.md) · [Sheet の検索結果](../examples/sheet_find_paint.zig) · [ピクセル単位で測る](LABELS.ja.md)

端末の幅が5セルなら、`aa東京bb` の先頭を見せるラベルは **aa東…** と表示できます。一方、`東京` の検索結果なら **…東京** と表示すれば一致箇所が全部見えます。前者には **fit**、後者には **excerpt** を使います。画面を広げたときに全文を表示できるように、モデルには元の文字列を残しておきます。

## 幅を変えて試す

[Python バインディング](../bindings/python/README.md)と同じ版のネイティブライブラリを使います。ビルド済みのリポジトリのルートに `labels.py` として保存し、`PYTHONPATH=bindings/python python3 labels.py` を実行します。

```python
from tidal import Tidal, excerpt, find

with Tidal(6, 1) as ui:
    label = ui.fit_text("A海B", 3, ellipsis=True)
    assert (label.prefix, label.cells, label.clipped) == ("A", 1, True)
    text = "aa東京bb"
    hit = find(text, "東京")
    assert hit == (2, 8)
    for width in (6, 5, 4, 3, 2, 1, 0):
        part = excerpt(text, hit, width)
        print(width, repr(part.text), part.highlight_start, part.highlight_end)
    row = ui.draw_excerpt(0, 0, text, hit)
    assert ui.snapshot() == "…東京…"
    assert (row.highlight_start, row.highlight_end) == (1, 5)
```

元の文字列で一致した範囲は UTF-8 のバイト位置 `[2, 8)` です。強調範囲は描画する行の先頭からセル単位で数えます。いずれも開始位置を含み、終了位置を含みません。

| 幅（セル） | 表示 | 強調するセル | `full_hit` |
| ---: | --- | --- | --- |
| 6 | `…東京…` | `[1, 5)` | `true` |
| 5 | `…東京` | `[1, 5)` | `true` |
| 4 | `東京` | `[0, 4)` | `true` |
| 3 | `東…` | `[0, 2)` | `false` |
| 2 | `東` | `[0, 2)` | `false` |
| 1 | `…` | `[0, 1)` | `false` |
| 0 | `""` | `[0, 0)` | `false` |

## ラベルの先頭を収める

1行分の文字列と、0以上のセル数を渡します。**編集時の書記素クラスタの境界と描画時のグリフの境界が重なる位置**のうち、幅に収まる最も後ろの位置で切ります。これにより、基底文字と結合文字、国旗を構成する2文字、連結された絵文字を途中で分けずに済みます。1つの書記素クラスタを複数のグリフで描く場合も同様です。

- 省略記号のオプションを有効にすると、**全文が収まらない場合だけ**1セルを確保します。ぴったり収まる場合は全文を返します。返された文字列にも `cells` にも省略記号は含まれません。オプションが有効で、実際に省略があり、幅が正のときだけ、先頭から `cells` 列進んだ位置に `…` を描きます。次の文字が幅広だと、幅3の `A海B` の例のように空きが残ることがあります。
- 幅0ではバイト数とセル数がともに0です。空文字列は幅0でも収まります。Zig と C は `bytes` と `cells` を返します。`bytes` と元のバイト数を比べると省略の有無が分かります。Rust、Python、JS/TS は `prefix`、`cells`、`clipped` を、Go は `Prefix`、`Cells`、`Clipped` を返します。Python では入力の型が `str` なら `str`、`bytes` なら `bytes` が返ります。
- Zig は幅を `usize`、入力をバイト列のスライスで受け取ります。C とそのバインディングでは入力は最大1 MiB、幅は0〜2³²−1です。生のバイト列では不正なバイトを1バイトずつ扱います。JS/TS は単独のサロゲートを含まない文字列を受け取ります。複数行のテキストから1行だけ抜粋する場合は `excerpt` を使います。

## 一致箇所を優先して表示する

**元の文字列**と、`find` などが返した**空でない UTF-8 バイト範囲**を渡します。両端は Unicode スカラー値の境界に合わせます。Python の文字列の添字や JS の UTF-16 の添字は、バイト位置と異なる場合があります。入力は最大1 MiB の正しい UTF-8、抜粋の幅は0〜8192セルです。一致しなかったときは呼び出しません。

1. 一致範囲を書記素クラスタとグリフの両方の境界まで広げます。その先頭から収まるだけ表示します。最初のまとまりも入らず、幅が正なら、強調した省略記号だけを表示します。幅0では空になります。
2. 一致箇所がすべて収まる場合、残りの幅を前後の文脈に分けます。奇数なら左側に1セル多く割り当てます。片側で余った幅は反対側で使えます。省略記号を付けるのは `leading` または `trailing` が指定する側だけです。省略があっても記号が付かないことがあります。`cells` は記号を含む幅です。`full_hit` は広げた一致範囲がすべて収まったかを示します。
3. `start..end` は表示する原文、`hit_start..hit_end` は広げた一致範囲のうち表示する部分です。どちらも原文の先頭からのバイト位置です。`highlight_start..highlight_end` は行内の強調範囲で、先頭の省略記号の分も数えます。画面上の列を求めるには描画開始列を足します。Rust の範囲名は `source`、`hit`、`highlight` です。Go は `HitStart`、`FullHit`、JS/TS は `hitStart`、`fullHit` のように表記します。

描画関数は表示領域に収まる最初の1行を使い、配置結果を返します。空の領域では幅0として扱います。余白は埋めないため、再描画の前に古い表示を消してください。CRLF、CR、LF はそれぞれ1セルの `↵` に、タブは1セルの `⇥` に置き換えます。Python と JS/TS では原文を切り出した `before`、`match`、`after` と、プレビュー用の `text` も取得できます。正確な位置に描くには描画関数を使います。記号を別々に描き、単独の結合文字が省略記号や矢印に付くのを防ぎます。

## 言語別 API

`n` は幅（セル）、`a` と `b` は原文のバイト位置です。`hit` は `start` と `end` を持ちます。`base` は通常のスタイル、`mark` は強調スタイルです。

| 言語 | 省略記号の幅を確保して先頭を測る | 抜粋を測る | 描画して配置結果を受け取る |
| --- | --- | --- | --- |
| Zig | `ui.grapheme.fit(text, n, true)` | `try ui.search.excerpt(text, hit, n)` | `try ui.widgets.excerpt(canvas, text, hit, base, mark)` |
| C / C++ | `tidal_fit_text(s, len, n, 1, &fit)` | `tidal_excerpt(data, len, a, b, n, &out)` | `tidal_draw_excerpt(ctx, &area, data, len, a, b, &base, &mark, &out)` |
| Rust | `fit_text(text, n, true)?` | `excerpt(text, a..b, n)?` | `ui.draw_excerpt(area, text, a..b, base, mark)?` |
| Go | `ui.FitText(text, n, true)` | `ui.Excerpt(text, a, b, n)` | `screen.DrawExcerpt(area, text, a, b, base, mark)` |
| Python | `ui.fit_text(text, n, ellipsis=True)` | `excerpt(text, (a, b), n)` | `ui.draw_excerpt(x, y, text, (a, b), max_width=n, highlight_style=mark)` |
| JS / TS | `ui.fitText(text, n, {ellipsis: true})` | `ui.excerpt(text, hit, n)` | `ui.drawExcerpt(text, hit, {x, y, width: n, highlight: mark})` |

[C](../include/tidal.h) では `s` は `const char *`、`data` は `const uint8_t *`、`len` はバイト数です。出力には `tidal_text_fit` と `tidal_excerpt_result` を使います。成功時は1、不正な引数では出力も画面も変更せずに0を返します。Go は結果とエラーを返します。JS/TS で測定幅を省略すると現在の領域の幅になります。Python と JS/TS では指定しない限り省略記号の幅を確保しません。

## Zig で2行を描く

`labels.zig` として保存し、リポジトリのルートで `zig test --dep tidal -Mroot=labels.zig -Mtidal=src/root.zig` を実行します。

```zig
const std = @import("std");
const ui = @import("tidal");

test "a whole label prefix and a visible hit" {
    const text = "aa東京bb";
    const budget = 5;
    const fit = ui.grapheme.fit(text, budget, true);
    try std.testing.expectEqualStrings("aa東", text[0..fit.bytes]);
    try std.testing.expectEqual(4, fit.cells);
    var grid = try ui.Grid.init(std.testing.allocator, budget, 2);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(0, 0, text[0..fit.bytes], .{});
    if (fit.bytes < text.len and budget > 0) c.put(fit.cells, 0, '…', .{});

    const query = try ui.search.Pattern.init("東京");
    const hit = query.find(text) orelse return error.MissingHit;
    const part = try ui.widgets.excerpt(c.view(.{ .y = 1, .w = budget, .h = 1 }),
        text, hit, .{}, .{ .fg = 0xffffff, .bg = 0x275691 });
    try std.testing.expect(part.full_hit and part.leading and !part.trailing);
    try std.testing.expectEqual(1, part.highlight_start);
    try std.testing.expectEqual(5, part.highlight_end);
}
```

## JavaScript と TypeScript

同じ版の[パッケージと Wasm](../bindings/js/README.md)を使います。このモジュールは `aa東…` と `…東京… 1 5` を順に出力します。

```js
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(6, 1);
try {
  const text = "aa東京bb";
  const fit = ui.fitText(text, 5, { ellipsis: true });
  console.log(fit.prefix + (fit.clipped ? "…" : ""));
  const hit = ui.find(text, "東京");
  if (hit) {
    const row = ui.drawExcerpt(text, hit, { highlight: { bg: 0x275691, fg: 0xffffff } });
    console.log(ui.snapshot(), row.highlightStart, row.highlightEnd);
  }
} finally {
  ui.destroy();
}
```

結合文字、インド系文字の結合、CRLF、狭い領域などの例は、[先頭を測る共通テスト](../tests/fit_parity.py)と[抜粋と描画セルの共通テスト](../tests/excerpt_parity.py)を参照してください。
