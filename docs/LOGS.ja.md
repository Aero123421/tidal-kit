# ログから参照切れの原因をたどる

[English](LOGS.md) · [作例のコード](../examples/logs.zig) · [追記されるログを読む](STREAMING.md)

時刻表の検査で停留所 S19 が見つかりません。入力のどの行を確認すればよいでしょうか。`zig build logs` でサンプルを開き、**Ctrl+F**、**S19**、**Enter** の順に入力します。20 行目にエラーがあり、次の行に参照元の `stop_times.txt:1282` が出ています。**N** で 19 行目に戻ると、入力の 1282 行目で Ferry Road が S19 を使っていると分かります。**n** で次の一致に進めます。

**このガイドは現在のソースに対応しています。** Logs は v2.0.0 にも収録されています。新しい画面配置、クリックできるキー案内、ファイルを移っても続く検索を使うには、Zig 0.14.1 でこのリポジトリからビルドしてください。

<picture>
  <source media="(max-width: 700px)" srcset="logs-narrow.png">
  <img src="logs.png" alt="20 行目で停留所 S19 が見つからず、次の行に参照元の stop_times.txt の 1282 行目が示されている。">
</picture>

[広い画面](logs.png) と [狭い画面](logs-narrow.png) を比べてください。**Find 2/6** は検索に一致した 6 行のうち 2 番目、**Error 1 of 4** はこのファイルの 4 件のエラーのうち 1 番目を表します。**All files** は一覧の絞り込みにかかわらず入力全体の集計です。グラフの軸より上がエラー、下が警告です。

79 列以上では一覧と本文が左右に並び、初期配置では本文に 60 列以上を確保します。79 列未満で 18 行以上あれば上下に並び、それより低い画面では **Tab** で表示を切り替えます。56 列 × 16 行なら本文の 14〜26 行目を一度に読めます。36 列 × 8 行なら **→** を 3 回押すと 20 行目の末尾が見え、**0** で行頭の時刻に戻れます。

![選択した行では S19 の直後が見切れている。一覧の上にファイル名 stops.txt まで表示されている。](logs-compact.png)

36 列 × 8 行まで縮めてみてください。選んだ行の検索語の右側が見切れるときは、集計欄を使って続きを表示します。**L20** は元のログの 20 行目を示します。時刻の列は動きません。**n** で次の一致に進み、**Esc** で検索を解除すると集計に戻ります。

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

ローカルの通常ファイルを最大 64 件、各 4 MiB まで読みます。先頭がハイフンのパスは `--` の後に置きます。

| 場所 | キー | 動作 |
| --- | --- | --- |
| ファイル一覧 | 文字入力、↑ ↓、Ctrl+U | 名前の絞り込み、候補の移動、絞り込みの解除。現在のファイルが候補に残る間は選択を維持。q と ? も入力文字として扱う |
| 一覧と本文 | Ctrl+F、Enter | 選択中のファイルを検索。読み込み中でも検索語を確定できる |
| 本文 | /、n、N | 検索語の編集、次または前の一致へ移動。末尾と先頭の間は循環 |
| 一覧と本文 | Tab、Esc | Tab は検索を保って移動。一覧に戻った後も Esc で本文の検索を解除し、もう一度押すと終了 |
| 一覧と本文 | F2、F3、Shift+F3 | F2 でエラーと警告を切り替える。F3 で次の該当行へ、Shift+F3 で前の該当行へ移動 |
| 本文 | e、w、[、] | e でエラー、w で警告を選択。[ で前の該当行へ、] で次の該当行へ移動 |
| 本文 | ↑ ↓、Page Up、Page Down、← →、0 | 上下に 1 行または 1 ページ、左右に 8 セル移動。0 で行頭に戻る |
| 仕切り | F4、矢印キー、Shift、Enter、Esc | F4 で表示中の仕切りを選択。矢印で移動し、Shift を押しながらなら大きく移動。Enter で初期比率に戻し、Esc で操作を終了 |
| 一覧と本文 | F5 | 選択中のファイルを読み直し、同じ検索語で再検索 |
| 一覧と本文 | Enter | 端末の状態を元に戻し、選択中の集計を出力（`--pick` を除く） |
| 一覧と本文 | F1 | ヘルプを表示。↑ ↓ でスクロールし、Esc で閉じる |

ファイル名の絞り込みは UTF-8 で 256 バイト、本文の検索語は 512 バイトまでです。どちらも 1 行で入力します。各行の最初の一致に下線を引き、現在の一致は反転表示します。検索語の編集中に Esc を押すと、その編集だけを取り消します。もう一度 Esc を押すか、空の検索語を確定すると、直前の検索を解除します。

### 複数のログで同じ文言を探す

冒頭の例で **S19** を検索したまま **Tab**、**↓**、**Tab** と押すと、2 本目のログでは **No matches** と表示されます。**Tab**、**↑**、**Tab** で戻ると、1 本目の一致行をもう一度確認できます。**F5** でファイルを読み直すと、同じ語で検索します。開けなかったファイルも、読めるようになった時点で再試行できます。

検索するのは選択中の 1 本です。前回の行を復元できる場合はその行から探し、末尾で先頭に戻ります。一致がなければ開始行にとどまります。ファイル名の絞り込みで候補が 0 件になった場合も、一覧で **Ctrl+U** を押すと検索語を保ったままファイルが戻ります。[端末テスト](../tests/logs.py)では内容の差し替え、読み込みの失敗、狭い画面での動作を確認できます。

ファイルや行をクリックして選択します。グラフの列をクリックすると、その範囲の行へ移動します。ホイールはキーボードの入力先を変えずにポインターの下の選択位置を動かします。絞り込み欄の文字をドラッグすると置き換える範囲を選べます。仕切りはドラッグで動かし、途中で Esc を押すと取り消せます。左右と上下の分割比率は別々に記憶します。画面下にある単独の操作は、キーか説明の上でマウスボタンを押し、同じ項目の上で離すと実行できます。

## 選んだログ行をエディターで開く

このチェックアウトでは、端末で `zig-out/bin/logs --pick build.log test.log > location.json` を実行できます。複数のパスを渡すと、見出しの `#2` などの番号で同名のファイルを区別できます。絞り込んだ後も、番号は引数で指定した順序のままです。本文の最初のエラー、なければ最初の警告、それもなければ先頭行から始まります。**F3** で次の該当行へ移動するか、**/** で検索して **n** で一致行をたどります。**Tab** で一覧に戻り、**Enter** で選んだファイルの本文を開けます。本文で **Enter** を押すか **Enter Pick** をクリックすると、**>** の行を確定します。

```json
{"file":2,"path":"test.log","line":20}
```

端末を復元してから、JSON 1 件と改行を標準出力に書き出します。引数順のファイル番号とログの行番号は 1 始まりです。パスは指定した UTF-8 文字列のままなので、同じ作業ディレクトリで使います。ログ本文は出力しません。次の例では、パスに空白や引用符が含まれても 1 個の引数として渡せます。

```sh
python3 -c '
import json, subprocess, sys

result = subprocess.run(["zig-out/bin/logs", "--pick", "--", *sys.argv[1:]],
                        stdout=subprocess.PIPE, check=True)
if result.stdout:
    row = json.loads(result.stdout)
    subprocess.run(["vim", "+" + str(row["line"]), "--", row["path"]], check=True)
' build.log test.log
```

パスを 1 件以上指定してください。制御端末がない場合や引数に誤りがある場合は終了コード 2 です。Ctrl+C で取り消すと標準出力は空で終了コード 0 です。Esc は検索や一時画面を閉じてから終了します。確定には 24 列 × 4 行以上必要です。移動や再読み込みの後は **Enter Pick** の表示を待ちます。一致がなければ Esc で検索を解除します。空ファイルや読み込み失敗時は **F5** で再試行するか、別のファイルに移動してください。行番号は表示中の内容に基づくため、ファイルが更新されたら再読み込みしてください。

## 画面を保存する

```sh
zig-out/bin/logs --snapshot --width 57 --height 16
zig-out/bin/logs --svg --width 96 --height 24 > logs.svg
```

保存する初期画面では一覧が選択されています。57 列 × 16 行の例は一覧だけ、96 列 × 24 行の例は本文も表示します。共有前に **ファイル名と表示中の本文** を確認してください。入力元の装飾は既定で無効です。信頼するログで `--ansi` を指定すると、通常行に限って SGR の前景色や強調を反映します。指定された色によっては本文が読みにくくなります。`--mono` でも選択と一致の印は残ります。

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
    const exact = try ui.ansi.Query.initWithOptions("ERROR", .{ .case_sensitive = true });
    try std.testing.expect(ui.ansi.find(text, &exact, 4) == null);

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

test "reuse an index to read the end of a long line" {
    const a = std.testing.allocator;
    const text = "\x1b[33m" ++ "東京\t" ** 4096 ++ "done";
    var line = try ui.ansi.IndexedLine.init(a, text, 4);
    defer line.deinit(a);
    const last = (try line.findWithOptions("東京", .{ .backward = true })).?;
    try std.testing.expectEqual(line.columns - 12, last.start);
    try std.testing.expectEqual(line.columns - 8, last.end);

    var grid = try ui.Grid.init(a, 4, 1);
    defer grid.deinit();
    const c = grid.canvas();
    _ = line.draw(c, .{ .scroll = line.columns -| c.w, .colors = .foreground });
    try std.testing.expectEqual('d', c.get(0, 0).cp);
    try std.testing.expectEqual('e', c.get(3, 0).cp);
}
```

同じ項目が繰り返し出てくるときは `.backward = true` で最後の一致を取得できます。`ababa ABA` から `aba` を探すと最後の一致は `[6, 9)` です。`.case_sensitive = true` も指定すると先頭の一致と重なる `[2, 5)` になります。最後の位置を探すには表示される行の全体を走査するため、横スクロール中は結果を再利用します。

同じ長い行を何度も横に移動するときは、最初に `IndexedLine` を作ります。`deinit` までは元のバイト列を変更せずに保持してください。4 KiB あたり最大1か所の位置と SGR の状態を記録します。基本スタイル、色の扱い、強調範囲は描画ごとに変更できます。タブ幅を変えると先頭から描画し、`columns` は作成時のタブ幅での列数を保ちます。Logs では8 KiB 以上の行だけをワーカーで準備します。`zig build bench-data -Doptimize=ReleaseSafe` で準備時間と横移動時の描画時間を別々に測定し、先頭から描いた結果と比較できます。

`ui.ansi.widthAtMost(line, 4, limit)` は指定した幅で計測を打ち切ります。`ui.ansi.Query` は最大512バイトのUTF-8を受け取り、照合に必要な情報を保持します。[Unicodeの単純なケースフォールディング](TEXT-SEARCH.md) を使います。不正な文字は描画と同じ規則で処理します。閉じられなかった制御文字列は行末まで、128バイトを超える SGR パラメーターはその指定全体を読み飛ばします。

ネイティブの各バインディングと Wasm は先頭の 1 行をコピーして保持します。内容が変わったら作り直してください。上限は 1 行が 1 MiB、検索語が UTF-8 で 512 バイトです。検索結果は **端末上の列** で、開始列を含み、終了列を含みません。強調表示にはこの範囲をそのまま使います。タブや色指定、全角文字がある行ではバイト位置とは異なります。

[C](C.ja.md#ansi-ログの検索結果を表示する)、[Rust](../bindings/rust/README.md#pan-to-a-match-in-a-long-log-line)、[Go](../bindings/go/README.md#pan-to-a-match-in-a-long-log-line)、[Python](PYTHON.md#長いログ行を横スクロールして検索する)、[JS と TS](../bindings/js/README.md#pan-and-search-a-long-log-line)、[Zig 0.17.1](../bindings/zig17/README.md#色付きログの検索と横スクロール) の実装例があります。[共通試験](../tests/ansi_parity.py) では検索語の途中で色が 2 回変わる場合と、行頭から 12 KiB 先の文字色を照合します。

| 処理 | 実装 |
| --- | --- |
| 読み込み | [ワーカー](../examples/log_source.zig) は新しい要求を優先します。検索対象は画面と同じ読み込み結果です。不要な結果は解放します。ファイルの読み出しが長く止まると終了も遅れます。 |
| 行の位置 | [LineIndex](../src/line_index.zig) は64行ごとにバイト位置を記録します。[Marks](../src/marks.zig) は256行単位のビット列で一致を記録し、指定行より前の件数や、何件目の一致が何行目かを求めます。 |
| 検索 | [検索処理](../examples/log_search.zig) は各行で要求の更新を確認します。512バイト以上の行では最初の一致位置を記録します。検索中も端末は入力を受け付けます。 |
| 描画 | [画面](../examples/log_paint.zig) は表示中の行だけを描画します。グラフは各列の先頭と末尾で件数を引き、差分で高さを求めます。[入力処理](../examples/log_view.zig) 側で選択、フォーカス、境界位置を保持します。 |

`zig build test-apps` で端末を使わない操作テストを実行できます。`zig build apps` 後の `python3 tests/logs.py --prefix zig-out -v` では画面出力とパイプを検査し、POSIX 環境では擬似端末の復帰も確認します。
