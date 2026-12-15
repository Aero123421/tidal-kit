# 大きな表でセルを範囲選択する

[English](DATA-GRID.md) · [Sheet を試す](SHEET.ja.md) · [Zig の実装](../src/data_grid.zig) · [C ヘッダー](../include/tidal.h)

`DataGrid` が管理するのは、カーソル、選択範囲、列幅、表示位置です。レコードはアプリ側に置きます。データベースの検索結果や数値表、機能の比較表などに使えます。列幅を柔軟に割り当てて行単位で選ぶ場合は [`ui.data.Table`](DATA.md) も参照してください。

![4セルを選択したときの合計、平均、最小値、最大値](sheet-cells.png)

## 見えているセルだけ取得する

次の例では、4行の画面に見出しと末尾の3行を表示します。100万行のデータがあっても本文の取得は6回です。行番号が `null` なら見出しを返します。ID 用のバッファは次の呼び出しで再利用できます。

リポジトリのルートに `grid.zig` として保存し、Zig 0.14.1 で `zig test --dep tidal -Mroot=grid.zig -Mtidal=src/root.zig` を実行してください。

```zig
const std = @import("std");
const ui = @import("tidal");

const Labels = struct {
    calls: usize = 0,
    buf: [24]u8 = undefined,

    fn get(self: *@This(), row: ?usize, column: usize) []const u8 {
        const i = row orelse return if (column == 0) "ID" else "Region";
        self.calls += 1;
        if (column == 1) return if (i % 2 == 0) "北" else "南";
        return std.fmt.bufPrint(&self.buf, "{d}", .{i + 1}) catch unreachable;
    }
};

test "scroll to the last record" {
    var grid = try ui.DataGrid.init(1_000_000, &.{ 8, 12 }, 1);
    var screen = try ui.Grid.init(std.testing.allocator, 24, 4);
    defer screen.deinit();
    var labels = Labels{};

    _ = grid.handle(.{ .key = .{ .code = .end } });
    const frame = grid.draw(screen.canvas(), .{}, &labels, Labels.get);
    try std.testing.expectEqual(999_997, frame.first);
    try std.testing.expectEqual(6, labels.calls);
    try std.testing.expect(frame.cell(999_999, 1) != null);
    try std.testing.expectEqual(999_999, grid.selected().?.row);
    try std.testing.expectEqual(frame.cell(999_999, 0), grid.cursorBounds());
    _ = grid.handle(.{ .key = .{ .code = .home } });
    try std.testing.expect(grid.cursorBounds() == null);
}
```

描画のたびに同じコントローラーを使います。データの読み込みに時間がかかるときは、表示範囲をもとに[ワーカー](WORKERS.md)で先読みします。取得中のセルには仮の値を表示し、受信後に再描画します。コントローラー自身はレコードの格納領域を確保せず、入出力も行いません。

## 各言語の入口

| 言語 | API | 実行例 |
| --- | --- | --- |
| Zig | `ui.DataGrid.init`、`draw` または `begin` と `commit` | [Sheet の描画](../examples/sheet_paint.zig) |
| C11 | `tidal_grid_create`、`tidal_grid_begin`、`tidal_grid_paint` | [一括描画と入力](../tests/grid/main.c) |
| Rust | `DataGrid::new`、`draw` または `with_layout` | [セルの選択](RUST.md#表のセルを選択する) |
| Go | `NewDataGrid`、`Draw` または `WithLayout` | [ジョブを選ぶ](../bindings/go/README.md#select-cells-in-a-data-grid) |
| Python | `DataGrid`、`draw` または `with grid.layout(...)` | [表の閲覧](PYTHON.md#大きな表を描画してセルを範囲選択する) |
| JavaScript・TypeScript | `ui.dataGrid`、`draw` または `withLayout` | [注文数の並べ替え](../bindings/js/README.md#browse-and-sort-a-table) |

各言語のバインディングは見出しと本文をまとめて描画します。[言語間の比較テスト](../tests/grid_parity.py)では7言語で配色と配置をそろえ、ラベルの取得順、テキスト、ANSI 出力を比較しています。4,294,967,295行の表の最終行も対象です。

## 入力を渡す

キーはフォーカス中の表に渡します。マウスは表の中で受け取り、ドラッグ中は領域外に出てもボタンを離すまで追跡します。フォーカスを失ったときや貼り付けを始めたときに操作を取り消せるよう、それらのイベントも渡します。

| 操作 | 動作 |
| --- | --- |
| 矢印、Page Up / Down | 1セル、または1画面分移動 |
| Home / End | 現在の列の先頭行、末尾行へ |
| Ctrl + 左右 | 先頭列、末尾列へ |
| Ctrl + Home / End | 左上、右下へ |
| Shift と移動キー、Shift とクリック、ドラッグ | 起点から長方形に選択 |
| 縦または横ホイール | 3行または1列移動 |
| スクロールバーをドラッグ、つまみの外をクリック | スクロール、または1ページ移動 |
| **s** または見出しをクリック | 並べ替えを要求 |
| Alt + 左右または見出しの境界をドラッグ | 列幅を変更 |
| Esc | ドラッグを取り消す、または選択を1セルに戻す |
| Enter | データがあれば現在のセルを確定 |

`ignored` の入力はアプリ側で処理できます。`handled` は端に達していて移動できない場合なども含みます。変更、並べ替え要求、列幅変更の後は再描画します。境界をドラッグすると幅がプレビューされ、ボタンを離すと確定した幅が返ります。Enter で渡されるのは現在のセルです。長方形を書き出すには選択範囲を読み取ってください。

## 並べ替え後も同じレコードを選択する

行と列の番号は0から始まります。選択範囲は始点を含み、終点を含みません。並べ替えはアプリが実行します。現在のレコードの固定 ID を記録し、データを並べ替えてから `setRows` を呼びます。件数が変わらない場合も必要です。`setSort` で見出しの印を変え、保存した ID の新しい位置を選択します。

Sheet は[行番号の配列](../examples/sheet_order.zig)を使い、[遅れて届いた古い結果](../examples/sheet_view.zig)を破棄します。サーバーから取得する場合は、新しいページが届くまで現在の順序で表示できます。

## セルを自由に描く

1. 画面内に収めた絶対座標の矩形を使ってレイアウトを始めます。Zig では `grid.begin(ui.data.area(canvas))` です。表示行は `frame.first..frame.end` です。各列には絶対座標の `x`、幅、区切りの有無と位置があります。固定列の次に離れた番号の列が続くこともあります。
2. `frame.cell(row, column)` でセルの矩形を取得します。子キャンバスに描く場合は、キャンバスの原点を引いてローカル座標に直します。行番号が `null` なら見出しです。高さ1行ではデータを優先します。
3. 全セルを描き終えたら `grid.commit(frame.ticket)` を呼びます。グリッドの変更や次の `begin` でチケットは失効します。列の情報を借りられるのは次の `begin` までです。C の `tidal_grid_paint` は成功時に確定します。独自描画なら `tidal_grid_commit` を呼びます。

列幅の単位は区切りを除いた端末のセルです。1列から256列、各列の幅は1から8,192セル、行数の上限は4,294,967,295行です。表示幅が不足すると、現在のセルが見えるように固定列を一時的に減らします。空の表でも見出しを移動できます。他言語からの一括描画では、見出しと本文を合わせて1回あたり16 MiB まで渡せます。

## 操作中のセルにメニューを添える

v2.0.0 より後のこのソースでは、`grid.cursorBounds()` を使えます。直近の描画で確定した配置から、今カーソルがあるセルの絶対座標と大きさを返します。[メニューの配置](POPOVERS.ja.md)にそのまま渡せます。列が途中で切れていれば見えている幅だけを返し、空の表や画面外のセル、描画途中の表では矩形を返しません。

たとえば **End** に続けて **Enter** を押すと、最終行がまだ画面に出ていないことがあります。選んだレコードを別のプロセスに渡す場合は、確定イベントを受けた時点で矩形を調べます。矩形がなければ選択位置を描き直し、もう一度 Enter が押されるまで出力を待ちます。[Sheet](../examples/sheet_view.zig) のパイプ出力もこの手順です。

| 言語 | セルの矩形を取得する |
| --- | --- |
| Zig | `grid.cursorBounds()` |
| C | `tidal_grid_cursor_bounds(grid, &rect)` |
| Rust | `grid.cursor_bounds()` |
| Go | `rect, visible, err := grid.CursorBounds()` |
| Python | `grid.cursor_bounds` |
| JavaScript、TypeScript | `grid.cursorBounds()` |

ネイティブ版と Wasm 版では、画面のサイズ変更や破棄でドラッグを取り消し、以前の配置を無効にします。元のサイズに戻した場合も、新しい画面で描画を始めてください。描画途中のチケットは別の画面では使えません。`tidal_grid_begin` に NULL を渡した場合は、独自の配置を確定するか、描画時に初めて画面を指定できます。

Zig でキャンバスを破棄するときは `grid.invalidateView()` を呼び、次の確定操作の前に表を描き直します。この矩形で分かるのは描画側で確定した配置までです。端末への出力エラーやレコード ID の変化はアプリ側で確認します。

### Enter で確定できる条件

- 最初の描画前はキーボードだけでも操作できます。通常の画面でも、移動と確定を連続して受け取れます。
- 表示済みのレコードを差し替えた後は、行数が同じでも一度描き直すか、キー操作で別のセルに移動すると確定できます。プログラムから選択位置を指定しただけでは確定できません。
- 描画を開始すると確定を一時停止します。描画に失敗した場合、表示範囲が空の場合、古い表示をクリックした場合は、カーソルが見える状態で描画を完了するまで Enter を無効にします。描画途中のフレームは破棄するか消去します。
