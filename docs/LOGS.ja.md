# ログから参照切れの原因をたどる

[English](LOGS.md) · [作例のコード](../examples/logs.zig) · [追記されるログを読む](STREAMING.md)

時刻表の検査で、停留所 S19 が見つからず公開が止まりました。影響を受ける便を調べてみましょう。`zig build logs` でサンプルを開き、**Ctrl+F**、**S19**、**Enter** の順に入力します。選択中のエラーは、一致した6行のうち2番目です。**N** を押すと参照元の行に戻り、**n** で関係する行を順に追えます。

<picture>
  <source media="(max-width: 700px)" srcset="logs-narrow.png">
  <img src="logs.png" alt="20行目の停留所 S19 を選択したログ。上のグラフには軸の上に4件のエラー、下に6件の警告が表示される。">
</picture>

[96列×24行](logs.png) と [57列×16行](logs-narrow.png) の画像は、検索中に kitty の幅を変えて撮ったものです。狭くなるとファイル一覧が本文の上に移り、さらに狭いときは操作中のペインだけが残ります。どちらの配置でも **Tab** で切り替えられます。

## 手元のファイルで試す

```sh
zig build apps
zig-out/bin/logs build.log test.log
zig-out/bin/logs --once build.log test.log
zig-out/bin/logs --tty build.log test.log > selected.txt
```

標準入力と標準出力のどちらかが端末以外なら、既定では全ファイルの集計を引数順に出力します。`--tty` を指定すると制御端末で選択し、選んだファイルの集計だけをパイプに流せます。番号は1から始まり、集計にパスと本文は含みません。Esc または Ctrl+C で選択せずに終了できます。検索中やヘルプ表示中の Esc は、まずその操作を取り消します。

```text
file=1 lines=43 error_lines=4 warn_lines=6 first_error=20
file=2 failure=FileNotFound
```

一部のファイルを読めない場合も処理を継続するので、各行の `failure` を確認してください。引数やアプリのエラーでは終了コード2を返します。`first_error=0` は一致なしです。画面に出る文字を対象に大文字と小文字を区別せず、ERROR と WARN を含む行をそれぞれ数えます。両方があれば両方に加算し、`0 errors` も一致します。ビルドの成否はビルドツールの終了コードで判断してください。

- ローカルの通常ファイルを最大64件、各4 MiB まで読みます。先頭がハイフンのパスは `--` の後に置きます。**F5** で再読込できます。別のファイルから戻ったときも読み直し、以前の行番号に移動します。
- **Enter** で選択中の集計を端末復帰後に出力します。**F1** でキー一覧を開きます。高さが足りなければ上下キーでスクロールできます。
- ファイル欄で入力すると名前を絞り込みます。入力欄をドラッグすると置き換える文字を選択できます。**Ctrl+U** で絞り込みを解除します。
- どちらのペインからでも **Ctrl+F** で選択中のファイルを検索できます。本文では **/** で検索語を編集します。各行の最初の一致を強調し、末尾から先頭へ循環します。**Tab** でファイル欄に戻った後も、**Esc** で検索を解除し、もう一度押すと終了します。
- **F2** でエラーと警告を切り替え、**F3** と **Shift+F3** で移動します。グラフをクリックすると、その列に対応する行に移動します。本文では **e** と **w** でも種類を切り替えられます。**[** と **]** で該当行に移動し、**←** と **→** で横にスクロールします。**0** で行頭に戻ります。
- 境界線のドラッグ、または **F4** と矢印キーで幅や高さを変更します。Shift を押すと大きく動きます。境界線を選択中の Enter で初期の比率に戻せます。

## 画面を保存する

```sh
zig-out/bin/logs --snapshot --width 57 --height 16
zig-out/bin/logs --svg --width 96 --height 24 > logs.svg
```

保存した初期画面には **ファイル名と表示中の本文** が含まれます。共有する前に内容を確認してください。入力元の装飾は既定で無効です。信頼するログで `--ansi` を指定すると、通常行に限って SGR の前景色や強調を反映します。指定された色によっては本文が読みにくくなります。`--mono` でも選択と一致の印は残ります。

## 検索プレビューを実装する

幅の計測、検索、描画は同じ処理で表示文字を読みます。クリップボードやリンクを操作するエスケープシーケンスは実行しません。タブは空白に展開します。一致範囲は **表示セル単位** で、全角文字なら2セルとも含みます。タブ幅は各処理で統一してください。既定値は4です。

```zig
const std = @import("std");
const ui = @import("tidal");

test "find a word across a style change and highlight it in a narrow pane" {
    const text = "海\tEr\x1b[31mror\x1b[m in row 3";
    const pattern = try ui.ansi.Query.init("ERROR");
    const hit = ui.ansi.find(text, &pattern, 4).?;
    try std.testing.expectEqual(4, hit.start);
    try std.testing.expectEqual(9, hit.end);

    var grid = try ui.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const mark = ui.Style{ .fg = 0x111920, .bg = 0x8de2d1 };
    _ = ui.ansi.drawLine(c, text, .{
        .scroll = hit.start,
        .colors = .plain,
        .highlight = .{ .start = hit.start, .end = hit.end, .style = mark },
        .ellipsis = true,
    });
    try std.testing.expectEqual('E', c.get(0, 0).cp);
    try std.testing.expectEqual(mark.bg, c.get(4, 0).style.bg);
    try std.testing.expectEqual('…', c.get(7, 0).cp);
}
```

`ui.ansi.widthAtMost(line, 4, limit)` は指定した幅で計測を打ち切ります。`ui.ansi.Query` は最大512バイトのUTF-8を受け取り、照合に必要な情報を保持します。[Unicodeの単純なケースフォールディング](TEXT-SEARCH.md) を使います。不正な文字は描画と同じ規則で処理します。閉じられなかった制御文字列は行末まで、128バイトを超える SGR パラメーターはその指定全体を読み飛ばします。

| 処理 | 実装 |
| --- | --- |
| 読み込み | [ワーカー](../examples/log_source.zig) は新しい要求を優先します。検索対象は画面と同じ読み込み結果です。不要な結果は解放します。ファイルの読み出しが長く止まると終了も遅れます。 |
| 行の位置 | [LineIndex](../src/line_index.zig) は64行ごとにバイト位置を記録します。[Marks](../src/marks.zig) は256行単位のビット列で一致を記録し、指定行より前の件数や、何件目の一致が何行目かを求めます。 |
| 検索 | [検索処理](../examples/log_search.zig) は各行で要求の更新を確認します。512バイト以上の行では最初の一致位置を記録します。検索中も端末は入力を受け付けます。 |
| 描画 | [画面](../examples/log_paint.zig) は表示中の行だけを描画します。グラフは各列の先頭と末尾で件数を引き、差分で高さを求めます。[入力処理](../examples/log_view.zig) 側で選択、フォーカス、境界位置を保持します。 |

`zig build test-apps` で端末を使わない操作テストを実行できます。`zig build apps` 後の `python3 tests/logs.py --prefix zig-out -v` では画面出力とパイプを検査し、POSIX 環境では擬似端末の復帰も確認します。
