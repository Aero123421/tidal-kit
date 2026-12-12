# テキスト表示と仮想スクロール

Zig の `@import("tidal")` を `ui` として使います。表示するテキストは Canvas の文字幅判定と制御文字の置換を通ります。これらの部品だけでアプリの外部へ送信したり、リンクを開いたりすることはありません。

## Markdown でメッセージを描く

```zig
const message =
    \\# Build
    \\- [x] **完了**  test
    \\- [ ] release
    \\> ログは [履歴](history) にあります。
    \\~~~zig
    \\const count = 42;
    \\~~~
;
const total = ui.richtext.markdownHeight(c.w, message);
const first = total -| c.h;
_ = ui.richtext.markdownAt(c, message, first, .{ .accent = 0x74edce });
```

冒頭から描くときは `ui.richtext.markdown(c, message, .{})` が使えます。どちらの関数も指定された領域をクリアし、実際に使った表示行数を返します。`first` は折り返し後の先頭行番号で、0 から始まります。`markdownHeight` の幅にはパネルや余白を除いた描画領域の列数を渡します。内容と列数が同じなら高さを再利用できます。

- 行先頭の見出し、引用、箇条書き、チェックリスト、番号付きリスト、水平線、バッククォートまたはチルダ 3 個で囲むコードブロックを扱います。
- 行内は太字、斜体、取り消し線、コード、リンクのラベルに対応します。リンクはラベルに下線と色が付きます。URL を出力したり、クリック処理を登録したりしません。
- 改行を維持し、本文の連続スペースをまとめます。空白で折り返せない箇所はグリフ単位で分割します。全角文字が入らない 1 列幅では省略記号を表示します。コードのタブは 4 列ごとに展開します。
- 行内の区切りを探す範囲は開始位置から最大 2,048 バイト、入れ子は 4 段までです。複雑な入れ子、HTML、表、画像、CommonMark のすべての規則は対象外です。
- `markdownAt` は見出しやコードブロックなどの状態を復元するため、先頭から表示範囲までを走査します。大量の固定行ログには後述の Viewport を使います。

## ソースコードと装飾付きテキスト

```zig
const lang = ui.richtext.language("src/main.zig");
_ = ui.richtext.codeLine(row, "const name = \"Tidal\";", lang, .{});
```

`codeLine` は先頭の 1 行だけを描き、描いた列数を返します。残りの領域は保持されます。以前の長い表示を消すには先に行の背景を塗ってください。キーワードやコメントの色を変えるには、最後の引数に `.{ .keyword = 0xffb77c, .comment = 0x8f96ae }` などを渡します。

Zig、JavaScript、TypeScript、Python、JSON、Rust、C、C++、Go、シェルの簡易字句解析を提供します。未知の拡張子は単色表示です。言語ごとの文法全体は検証しません。複数行コメントなどの状態は行をまたいで保持できます。

```zig
var state: ui.richtext.LexState = .normal;
for (lines) |line| {
    var lexer = ui.richtext.Lexer.initState(line, lang, state);
    while (lexer.next()) |token| {
        const segment = line[token.start..token.end];
        const style = token.style(.{});
        // コールバックで編集用の選択色などと合成できます。
        consume(segment, style);
    }
    state = lexer.state;
}
```

字句の start と end はバイト位置です。列数には `ui.width` を使います。字句をまたぐ結合文字がある場合は、元の行を `ui.unicode.next` で読み、グリフの先頭バイトのスタイルを適用します。複数行の状態を持たない用途では `Lexer.init(line, lang)` が使えます。

あらかじめ各部分の色が決まっていれば Span を並べるだけでも描画できます。同じ spans 呼び出し内の UTF-8 断片や結合文字をつないで表示します。複数回に分かれる受信では未確定の末尾を呼び出し側で次回に持ち越します。

```zig
_ = ui.richtext.spans(row, &.{
    .{ .text = "OK  ", .style = .{ .fg = 0x80edbc, .attrs = .{ .bold = true } } },
    .{ .text = "同期しました", .style = .{ .fg = 0xc5d4e9 } },
});
```

## 100 万行から可視範囲だけを取り出す

```zig
const Rows = struct {
    fn paint(_: void, row: ui.Canvas, index: usize) void {
        _ = row.print(0, 0, "line {d}", .{index + 1}, .{});
    }
};

var view = ui.virtual.Viewport{ .follow = true };
_ = view.draw(c, 1_000_000, {}, Rows.paint);
```

`view` はアプリのモデルに保持します。8 行の画面では paint を 8 回だけ呼びます。第 3 引数にデータソースへのポインタを渡す場合、paint の第 1 引数も同じ型にします。行ごとに渡す Canvas は高さ 1、原点 (0, 0) の借用ビューです。コールバック内でインデックスから直接データにアクセスできる構造にしておくと効率的です。

| 操作 | メソッド |
| --- | --- |
| 入力処理 | `view.handle(event, count, c.h)` |
| 指定行が見えるところまで移動 | `view.reveal(index, count, c.h)` |
| 先頭へ移動して追従停止 | `view.home()` |
| 末尾に移動して追従開始 | `view.end(count, c.h)` |
| 表示範囲のみ計算 | `view.visible(count, c.h)` の `start..end` |
| データ側で先頭 n 行を削除 | `view.pruned(n)` |

上下キー、PageUp / PageDown、Home / End、ホイールに対応します。上へスクロールすると追従を解除し、下へスクロールして末尾に戻ると再開します。複数のビューがあるときは呼び出し側でフォーカスやマウス位置を判定してからイベントを渡します。`drawStyled(c, count, style, ctx, paint)` なら背景のスタイルも指定できます。

## メモリ上限付きのログ

```zig
var log = try ui.virtual.Log.init(allocator, 2048, 512);
defer log.deinit();
log.append("Build started");
log.append("同期しました");
_ = log.draw(c, .{ .fg = 0xbdd9ec, .bg = 0x0b0e18 });
```

これは最大 2,048 行、1 行あたり 512 バイトのリングバッファです。初期化時にデータ領域と行ごとのメタデータを確保し、以降の追加と描画にはヒープを使いません。1 回の append は 1 行として扱います。改行区切りのテキストは追加前に分割してください。

- 容量を超えると古い順に破棄し、読んでいる履歴が残っている限り位置を維持します。手動でまとめて破棄するには `log.prune(n)` を呼びます。
- バイト上限を超える行はグリフの途中で分割せず、保持した範囲までを描き、末尾に省略記号を付けます。`log.truncated(i)` で判定できます。
- `log.get(i)` は次の変更まで有効な生バイト列を返します。0 が最古、`log.len - 1` が最新です。生の端末出力へは直接渡さないでください。`log.clear()` は論理的なリセットで、格納済みのバイトの消去は保証しません。
- 操作は `log.handle(event, c.h)`、先頭行と追従状態は `log.view.first` と `log.view.follow` で確認できます。
