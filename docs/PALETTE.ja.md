# RGB 端末と 256 色端末の両方で読める配色を作る

[English](PALETTE.md) · [エディター](../examples/palette.zig) · [プレビューの描画](../examples/palette_paint.zig) · [各言語の色変換](../tests/color_parity.py) · [コントラストの基準](ACCESSIBILITY.md)

![Kitty で動かした Palette。アクセントの #FF9364 は RGB で 6.21、256 色で 5.58 のコントラスト比になる](palette.png)

手元では読みやすかった文字が、SSH で接続すると薄く見えることがあります。この例では、Muted のコントラスト比が 256 色で 4.92 対 1 まで下がります。**h** を押すと最小値が 7 対 1 に切り替わります。上の 3 色は入力したまま、プレビューには実際にアプリが使う色が表示されます。

## 自分の配色を試す

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/palette
zig-out/bin/palette --bg f0f1ef --fg 18231f --accent 09634a --format rust --print
zig-out/bin/palette --bg 000 --accent 444 --high --format css --print
```

3 つ目のコマンドは Rust の値を式として出力します。手前に `let theme = `、末尾にセミコロンを付ければ変数に代入できます。最後のコマンドでは CSS の `:root` に 6 個のカスタムプロパティを定義します。色は 3 桁か 6 桁の 16 進数です。シェルで先頭に `#` を付ける場合は引用符で囲んでください。

| 操作 | キーボード | マウス |
| --- | --- | --- |
| 背景、文字、アクセントを選ぶ | `1`、`2`、`3` または Tab と Shift+Tab | 上の色見本をクリック |
| 色相と彩度を変える | 左右で 1 度、上下で半径の 1%。Shift を押しながらで 10 倍 | 円盤をクリックまたはドラッグ |
| 明度を変える | `-`、`+` で 1%、Page Down、Page Up で 10% | 縦のバーをドラッグ。円盤上やバーの上ではスクロールも可能 |
| 色を入力する | `x` または貼り付け。Enter で適用 | 上部の現在の色をクリック |
| 表示を確認する | `v` で利用可能な表示モードを順に切り替え | プレビューの上のモード名をクリック |
| 文字のコントラスト比を指定する | `h` で下限を 4.5 または 7 に切り替え | プレビューの上の比率をクリック |
| 条件を満たせないとき | `g` で元の明度に近い背景色を探して適用 | **Adjust base** をクリック |
| 元に戻す、やり直す、初期値に戻す | `u`、`U`、`r` | 下部に表示された操作をクリック |
| 出力形式を選ぶ | `f` で順に切り替え | 上部の形式名をクリック |
| 終了する | Enter で書き出し。`q` で出力せずに終了 | 目的の項目の上で押して離す |

**?** で操作一覧を開きます。Esc はドラッグ中なら変更を取り消し、ダイアログが開いていれば閉じ、それ以外は終了します。ドラッグ 1 回が履歴の 1 操作です。ドラッグ中にフォーカスを失ったり、操作対象の領域が動いたりすると開始時の色に戻ります。40 列 × 11 行を下回ると画面が広がるまで書き出しを止めます。

<p>
  <img src="palette-narrow.png" width="48%" alt="h で基準を上げて 57 列に縮めた画面。入力は #FF9364 のまま、出力は #FFBB9D に補正される">
  <img src="palette-indexed.png" width="48%" alt="明るいテーマを 57 列で表示。文字、補助文字、アクセントの xterm 色番号が読める">
</p>

## アプリで使う色を書き出す

標準入力か標準出力をリダイレクトすると、`palette` は対話画面を開かずに一度だけ結果を返します。`--print` で明示的に指定することもできます。操作しながら出力を取り込みたいときは `--tty` で制御端末を開きます。次の POSIX シェルの例ではキャンセル時や失敗時に既存のファイルを残します。

```sh
value=$(zig-out/bin/palette --tty --format css) &&
  [ -n "$value" ] && printf '%s\n' "$value" > theme.css
```

既定の `--format json` は `bg`、`fg`、`muted`、`edge`、`accent`、`selected` の値を `#rrggbb` 形式の文字列で返します。各言語の形式では式を 1 つ返します。Zig は `ui`、C は `tidal.h`、Rust は `tidal_kit` クレート、Go は `tidal`、Python は `Theme` を読み込んで使います。JavaScript と TypeScript の選択行の背景色は `surface` です。[7 言語で出力をそのまま使うコード](../tests/palette_clients.py)を参照してください。

背景色は手動で変えるか `g` を押すまで固定します。文字とアクセントには希望の色を指定します。表には通常行と選択行に載せたときの**低い方のコントラスト比**を表示します。横棒は RGB と 256 色の小さい方で、右端が 21 です。高コントラスト設定では背景と境界線、進捗バーの塗りと境界線の間にも 3 対 1 の差を確保します。条件を満たせないとき、対話画面では書き出しを無効にします。一括処理では標準エラーに理由を出して終了コード 1 を返します。オプションや色の指定が誤っていれば 2 を返します。

256 色での計算には[描画時と同じ xterm の配色](../src/renderer.zig)を使います。端末独自の配色やフォント、利用者の設定で見え方は変わります。モノクロでは形と強調で選択状態を区別し、数値は書き出す色の比率を示します。

<p>
  <img src="palette-cells.png" width="49%" alt="ブロック文字だけで円盤を描いた明るいテーマ。アクセントは緑">
  <img src="palette-mono.png" width="49%" alt="モノクロでは点字で円を描き、現在の色を反転した十字で示す">
</p>

`--images=cells` で文字セル版、`--mono` でモノクロ版、`--snapshot` でプレーンテキスト、`--svg --width 96 --height 24` でセル表示の SVG を試せます。[画面の再現方法](TERMINAL-CAPTURES.md)も参照してください。

## 同じ部品をアプリで使う

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "commit a hue adjustment and check both terminal palettes" {
    const Oklch = ui.color.Oklch;
    const original: ui.Color = 0xff9364;
    var color = Oklch.fromRgb(original);
    color.h += 30;
    const warm = color.toRgb();

    var history = ui.History(ui.Color, 16){};
    try t.expect(history.commit(original, warm));
    try t.expectEqual(original, history.undo(warm).?);
    const chosen = history.redo(original).?;
    const theme = try ui.widgets.Theme.fromColors(0x171a20, 0xf5f1e7, chosen, .high);
    for ([_]ui.renderer.Mode{ .rgb, .indexed }) |mode| {
        for ([_]ui.Color{ theme.bg, theme.selected }) |paper| {
            try t.expect(ui.color.contrastRatio(theme.accent, paper, mode).? >= 7);
        }
    }
}
```

この例の [History](../src/history.zig) はヒープを使わず、戻す操作とやり直す操作で合わせて 16 件の値を保持します。現在値はアプリ側で持ち、ドラッグが終わったら開始時と終了時の値を一度だけ渡します。解放が必要なリソースを持たない値型に向いています。スライスは参照と長さだけがコピーされるため、参照先は履歴を使い終えるまで変更も解放もしないでください。

[円盤](../examples/palette_wheel.zig)では `image.PaneMap` でマウス入力と画像の座標を相互変換します。明度が同じ間は[文字セルのレイヤー](LAYERS.ja.md)か RGB 画像を再利用します。[縦スライダー](SLIDER.ja.md)のつまみは描画と当たり判定で同じ位置を使います。貼り付けと文字選択には[入力欄](FORM-ROWS.ja.md)を使っています。

| 言語 | `0xRRGGBB` から変換 | RGB に戻す | xterm の色番号と RGB |
| --- | --- | --- | --- |
| Zig | `ui.color.Oklch.fromRgb(rgb)` | `value.toRgb()` | `ui.renderer.indexedColor(rgb)` |
| C | `tidal_oklch_from_rgb(rgb, lch)` | `tidal_oklch_to_rgb(l, c, h)` | `tidal_indexed_color(rgb, pair)` |
| Rust | `Oklch::from_rgb(rgb)?` | `value.to_rgb()` | `indexed_color(rgb)?` |
| Go | `tidal.OKLCHFromRGB(rgb)` | `value.RGB()` | `tidal.IndexedColor(rgb)` |
| Python | `Oklch.from_rgb(rgb)` | `value.to_rgb()` | `indexed_color(rgb)` |
| JS / TS | `ui.oklchFromRGB(rgb)` | `ui.oklchToRGB(value)` | `ui.indexedColor(rgb)` |

C では `double lch[3]` と `uint32_t pair[2]` を用意し、戻り値を確認してから配列を読みます。OKLCH の明度は 0 から 1、彩度は 0 以上、色相の単位は度です。`Oklch.maxChroma(l, h)` は無彩色から進んで最初に出会う色域の境界を返します。純青の近くには、一度 sRGB の外に出た後、再び色域内に入る狭い領域があります。任意の色の判定には `inGamut()`、色相を保って RGB に変換するには `toRgb()` を使います。[境界のテスト](../src/color.zig)でこのケースも確認しています。
