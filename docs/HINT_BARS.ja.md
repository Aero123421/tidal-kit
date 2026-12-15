# 画面下のキーガイドを設計する

[English](HINT_BARS.md) · [Inspect の実装](../examples/inspect_view.zig) · [一行の操作案内](HINTS.ja.md) · [キーボード操作](ACCESSIBILITY.md)

[Inspect](INSPECT.ja.md) では、地図の境界に描いた矢印と同じ向きの矢印を左下に置き、そこだけを強調色で示しています。ほかのキーは端末の文字で静かに並べます。案内に使うのは一行だけです。そのぶん地図を広く見渡せます。

右端には **? Help** と **q Quit** を残します。幅が足りなくなったら、優先度の低い案内から項目ごとに省きます。たとえばズームの案内がヘルプ内に移っても、キーは引き続き使えます。ヘルプを開いたら、最下段も **Esc Close** と **q Quit** に切り替えます。

まずはソースに含まれる [TidalKit.html](../TidalKit.html) をローカルで開き、「キーガイド」の形式を選びます。Tab でプレビューに移動して **Space**、**→**、**0** を押すか、キーの説明をクリックしてください。幅を変えて動きを試し、選んだ設定の Node 用コードをコピーできます。このページで使う API は v2.0.0 配布後のソースに含まれます。

## ラベルを押して実行する

ファイル選択画面の最下段を、幅を変えて二度描くテストです。40 列なら 3 項目すべてが表示され、12 列なら `Enter Open ?` がちょうど収まります。どちらも **Open** の文字上で押して離すと、同じコマンドが返ります。

```zig
const std = @import("std");
const ui = @import("tidal");

const Command = enum { open, help };
const Footer = ui.hints.Controller(Command);
const actions = [_]Footer.Action{
    .{ .key = "↑↓", .label = "Move" },
    .{ .id = .open, .key = "Enter", .label = "Open", .priority = 2 },
    .{ .id = .help, .key = "?", .label = "Help", .compact = "", .priority = 1 },
};
const options = ui.hints.BarOptions{
    .theme = ui.design.preset(.harbor),
    .primary = 1,
    .trailing = 2,
    .padding = 1,
};

test "an action moves with its label" {
    var grid = try ui.Grid.init(std.testing.allocator, 40, 6);
    defer grid.deinit();
    var footer: Footer = .{};
    for ([_]usize{ 40, 12 }) |width| {
        const row = grid.canvas().view(.{ .y = 5, .w = width, .h = 1 });
        const bar = try footer.draw(row, &actions, options);
        const open = bar.slots[1].label;
        const x = row.ox + open.x;
        const y = row.oy + open.y;
        const down = footer.handle(.{ .mouse = .{
            .kind = .press,
            .button = .left,
            .x = x,
            .y = y,
        } });
        try std.testing.expect(down.consumed and down.activated == null);
        const up = footer.handle(.{ .mouse = .{
            .kind = .release,
            .button = .none,
            .x = x,
            .y = y,
        } });
        try std.testing.expect(up.activated == .open);
    }
}
```

`footer` はアプリの状態として保持し、描画のたびに `draw` を呼びます。入力は背後のペインより先に `footer.handle` に渡してください。

- [画面テスト](TEST-SCREEN.md)では描画してから `try screen.clickId(&footer, .open);` で押せます。`footer.bounds(.open)` で、表示中かつ有効な最初の該当項目の範囲を画面座標で取得できます。フォーカスを失ったとき、無効化した後、表示できなかったときは `null` になります。
- `activated` に入った値をキー入力と同じ処理に渡します。`consumed` が真なら後ろの部品には渡しません。ドラッグで範囲を外れたときなど、`redraw` が真なら再描画します。
- このコントローラーの `key` は表示する文字です。Enter や **?** の割り当ても説明と一緒に定義するには、[画面ごとのショートカット](SHORTCUTS.ja.md)を使います。**↑↓ Move** のような操作説明には `id` を付けません。クリックにも反応しません。
- 非表示にするときや、コマンドの組を入れ替えるときは `invalidate()` を呼びます。リサイズとフォーカスの変化も渡します。ボタンを押しただけでは実行されません。
- [部品を組み合わせる画面](COMPONENTS.md)では `V = ui.view.UI(Command)` として `V.hintBar(&options, &actions)` を使えます。端末設定で `.mouse = true` と `.hover = true` を指定すると、操作可能な項目にポインターを合わせたときにキーに下線が付きます。クリックを確定するのはボタンを離したときで、編集中の欄にキーボードフォーカスが残ります。

## 省略した操作をヘルプで読めるようにする

下段の操作バーとヘルプに同じ `actions` を渡せます。バーで **? Help** が **?** に縮まっても、ヘルプには各操作の説明が定義順に残ります。バーに入りきらなかった操作も読めます。[Preferences](PREFERENCES.ja.md) で **F1** を押してみてください。名前に問題があれば **Ctrl+S** のキーだけが暗くなり、対処方法は通常の明るさで表示されます。

先ほどの例に次のテストを追加します。3 件の操作のうち、表示領域に入るのは 2 件です。Page Down を押すと **Help** の説明を読めます。

```zig
test "a two-row guide restores the full help caption" {
    var grid = try ui.Grid.init(std.testing.allocator, 24, 4);
    defer grid.deinit();
    const pane = grid.canvas().view(.{ .x = 2, .y = 1, .w = 20, .h = 2 });
    var help = ui.hints.GuideOptions{};
    const first = try ui.hints.guide(pane, &actions, help);
    try std.testing.expectEqual(2, first.end);
    try std.testing.expectEqual(3, first.total_rows);

    const event = ui.input.Event{ .key = .{ .code = .page_down } };
    if (try ui.hints.scrollGuide(&help, ui.data.area(pane), &actions, event)) {
        const last = try ui.hints.guide(pane, &actions, help);
        try std.testing.expectEqual(actions.len, last.end);
        try std.testing.expectEqual('?', pane.get(0, 1).cp);
        try std.testing.expectEqual('H', pane.get(last.label_x, 1).cp);
    } else return error.UnhandledPageDown;
}
```

`help` はモデルに保持します。一覧全体の高さは `measureGuide(width, 0, &actions, help)` で測れます。描画結果の `first.item..end` は表示中の操作の範囲、`rows` は使用した行数です。長いキー名だけを説明の上に置き、短いキーの説明は同じ列に揃えられます。`label_x` は揃えた説明の領域内での開始列で、0 ならすべて上下に並びます。

ヘルプを開いている間は、入力を先にヘルプへ渡します。`scrollGuide` が受け取るのは、修飾キーなしの ↑、↓、Home、End、Page Up、Page Down と、絶対座標で渡した矩形内での縦ホイール操作です。次の描画までに入力が複数回あっても、毎回 `help.first` を更新します。閉じる処理はアプリ側で行います。一覧の項目自体は実行されません。

他の言語では、計測結果の `next`、`previous` やページの開始位置を、現在の画面サイズとともに次の計測に渡します。1 件の説明が画面より長い場合に備え、項目番号と行番号を組で保存します。幅や高さが一時的に 0 になったら、保存済みの位置をそのまま保ちます。

| 作例 | 計測と描画 |
| --- | --- |
| [C](C.ja.md#フッターに収まらない操作を一覧で見せる) | `tidal_hint_guide` のコンテキストに NULL または描画先を渡す |
| [Rust](RUST.md#フッターに収まらない操作もヘルプに表示する) | `measure_hint_guide`、`ui.hint_guide` |
| [Go](GO.md#操作欄に収まらないキーもヘルプで確認する) | `MeasureHintGuide`、`s.HintGuide` |
| [Python](PYTHON.md#ショートカットの説明をページごとに表示する) | `measure_hint_guide`、`ui.hint_guide` |
| [JS・TS](../bindings/js/README.ja.md#ヘルプ欄にすべてのショートカットを表示する) | `ui.measureHintGuide`、`ui.hintGuide` |

## 形式を選ぶ

切り替えるたびに隣のキーが動くと、同じ場所を続けて押せません。先頭が `P Play` と `P Pause` に切り替わるときは `.reserve = &.{7}` を指定します。短い Play の後に余る 1 セルはクリックに反応しません。余白を除いた希望幅を元の配列順にセル数で指定します。0 や省略した項目は実際の幅を使います。全体が収まらない場合は幅の予約をまとめて解除し、文字を優先します。

狭い幅でもキーと説明のまとまりを保つには、`.keep_gap = true` と `.gap = 2` を指定します。隣の操作との間に 2 セルを確保し、収まらないときは優先度の低い項目から次の行に回すか省略します。上のテストの例では、12 列にすると **Enter Open** だけが残ります。ヘルプを残すなら、そちらの優先度を上げます。JS と TypeScript では `keepGap: true`、Go では `KeepGap: true`、Rust と Python では `keep_gap`、C では `options.overrides |= TIDAL_HINT_KEEP_GAP` を使います。`gap` に 0 を指定した場合も既定の 2 セルです。

| `variant` | 用途 | 確保する領域 |
| --- | --- | --- |
| `.minimal`（既定） | 地図や文書の下に文字を一行で置く | 1 行 |
| `.keycaps` | キーと翻訳された説明を見分けやすくする | 1 行 |
| `.segmented` | 同じ背景の上で操作を区切る | 1 行。余裕があるときは項目間に `│` |
| `.floating` | ペインの中で関連する操作を枠で囲む | 枠を含めて 3 列 3 行以上 |
| `.toolbar` | キーの下に短い説明を置く | 1 段に 2 行 |

`.wrap = true` を指定すると、渡した高さまで折り返します。ツールバーが 2 行未満のときや、外枠を置けないときは `.keycaps` に変わります。実際の形式と使用行数は `bar.variant` と `bar.frame.h` で確認できます。その行数だけ横幅いっぱいに描くので、行が減ったり消えたりしたら古い領域も消去します。

- **配置**　`primary` の項目を強調し、`trailing` 以降を右寄せします。どちらも元の配列の 0 始まりの添字です。`trailing` を省くと `alignment` が全体に効きます。
- **幅**　`priority` が大きい順、同じなら元の順に場所を確保します。`compact` を省くと説明は必須です。短い別名を指定するか、キーだけで意味が通るなら `""` にできます。収まらない項目は丸ごと隠れるため、ヘルプなどからも操作を探せるようにします。
- **余白**　項目内の `padding` はクリックできます。項目間の `gap` と `separator` は反応しません。説明を縮める前に余白を詰めます。区切りを消すには空文字列を指定します。全角文字を含むラベルは端末のセル数で測ります。
- **見た目**　`ui.design.preset(.harbor)`、`.paper`、[高コントラスト配色](ACCESSIBILITY.md#choose-a-palette)などから選びます。`key`、`label`、`surface`、`divider` はスタイルを個別に指定できます。モードの選択は `selected`、キーボードの位置は `focused`、押している間は `pressed` です。使えない操作には `.disabled = true` を付けます。`NO_COLOR=1` でも確認してください。

## 操作を保ったまま配色を変える

同じ Zig ファイルに次の例を追加できます。コントローラーと操作 ID はそのままです。キーと説明に文字色を指定すると、`primary` の項目もその色を保ったまま太字になります。説明をクリックしても同じ操作になります。背景を一色に揃えて強調を一か所に絞る例は [Inspect](../examples/inspect_view.zig) にあります。

```zig
test "give keys their own background" {
    var grid = try ui.Grid.init(std.testing.allocator, 48, 1);
    defer grid.deinit();
    var footer: Footer = .{};
    var look = options;
    const paper = ui.design.preset(.paper);
    look.theme = paper;
    look.variant = .keycaps;
    look.key = .{ .fg = paper.bg, .bg = paper.accent, .attrs = .{ .bold = true } };
    look.label = .{ .fg = paper.fg, .bg = paper.bg };
    look.gap = 3;

    const row = grid.canvas();
    const bar = try footer.draw(row, &actions, look);
    const enter = bar.slots[1];
    try std.testing.expect(row.get(enter.key.x, 0).style.bg == paper.accent);
    try std.testing.expect(bar.hit(enter.label.x, 0) == 1);
}
```

## 描画や入力を自分で扱う

`ui.hints.Item` の配列を渡し、測るだけなら `ui.hints.measureBar(width, height, items, options)`、描くなら `ui.hints.bar(canvas, items, options)` を使います。どちらも配置を保存した `BarLayout` を返します。元の項目 `i` に対し、`slots[i]` から全体、キー、説明、キーの背景、区切りの領域が得られます。非表示の項目は空の領域になります。`bar.hit(x, y)` には**バー内のセル座標**を渡します。無効な項目はヒットしません。この API は ID を扱わないので、説明だけの項目はアプリ側で除外します。

画像対応端末で文字の輪郭を滑らかに描くには、`ui.hint_pixels.Painter` をアプリに保持します。描画時に `footer.draw` の代わりに `painter.presentActions(allocator, frame, row, &footer, &actions, options)` を呼びます。通常の項目なら `painter.present` を使います。終了時は `painter.deinit(allocator)` で解放します。先に端末の文字を描き、同じ配置で画像を重ねます。字形が足りない、文字が小さすぎる、端末が非対応、画像のメモリを確保できないといった場合は、そのまま文字で操作できます。RGB 画像に直接描く `ui.hint_pixels.bar` は、ピクセル座標でヒット判定できる配置を返します。[日本語の字形を追加する方法](TYPEFACE.md)も参照してください。

上の画面だけが動くときも毎フレーム呼び出してください。案内の見た目が同じなら前回の画像を再利用し、端末の文字とクリック範囲はその都度更新します。字形を返すコールバックを指定した場合は、同じバッファ内での書き換えも反映するため、毎回マスクを読み直します。

## 他の言語で同じ配置を使う

| 言語 | 計測と描画 |
| --- | --- |
| [C](../tests/bar_terminal/main.c) | [`tidal_hint_bar`](../include/tidal.h)、[`tidal_pixels_hint_bar`](../include/tidal_pixels.h) |
| [Rust](../bindings/rust/README.md#wrap-shortcuts-across-rows) | `measure_hint_bar`、`Tidal::hint_bar` |
| [Go](../bindings/go/README.md#wrap-shortcuts-across-rows) | `MeasureHintBar`、`Canvas.HintBar` |
| [Python](../bindings/python/README.md#style-and-wrap-shortcuts) | `measure_hint_bar`、`ui.hint_bar` |
| [JavaScript と TypeScript](../bindings/js/README.ja.md#ショートカットを複数行に折り返す) | `measureHintBar`、`ui.hintBar` |

最大 64 項目、縦横それぞれ 8,192 セルまでです。C では `tidal_hint_bar_options` をゼロ初期化し、任意の添字と明示的な余白を**値に 1 を足して**指定します。計測だけならコンテキストを NULL にします。返る座標は指定領域の左上を原点とします。C の入力文字列は区切りを含めて UTF-8 で合計 1 MiB までです。無効な入力には `UINT32_MAX` が返ります。ライブラリとバインディングは同じソースから用意します。[言語間の比較テスト](../tests/interaction_parity.py)で共通の配置を確認できます。
