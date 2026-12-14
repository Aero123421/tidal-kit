# 長文を読みながら位置を保つ

[English](DOCUMENT.md) · [ガイド一覧](README.md) · [実装](../src/document.zig)

ヘルプ画面では、長い文章の途中だけを描画したり、クリックした文字からリンク先を調べたりします。`Document` は読み取り専用の UTF-8 テキストをペインの幅で折り返し、行ごとに元のバイト位置を記録します。ウィンドウの幅が変わっても、リンクや選択範囲を元の文章に結び付けておけます。

`node tools/help.mjs` で[マニュアル](MANUAL.ja.md)を開き、リンク先で端末の幅を変えてから ← で戻ってみてください。[移動の処理](../tools/manual/reader.mjs)で読んでいた位置を保ち、最後に描画した画面と照合してクリックを受け付けます。

## 句読点や括弧の位置を整える

日本語や中国語、ハングルと英単語が混ざる文章では、Zig の `.prose`、JS・TypeScript・Python の `"prose"`、Rust の `Wrap::Prose`、Go の `tidal.WrapProse`、C の `TIDAL_WRAP_PROSE` を使えます。行数の計測・描画・再配置を同じモードにそろえてください。

| 入力 | 列数 | word または glyph | prose |
| --- | --- | --- | --- |
| `海辺。明日` | 4 | `海辺` / `。明` / `日` | `海` / `辺。` / `明日` |
| `海「空」へ` | 6 | `海「空` / `」へ` | `海` / `「空」` / `へ` |

ASCII の空白は単語単位の折り返しと同じ扱いです。漢字・仮名・ハングルの前後に改行候補を追加し、句読点や小書き仮名を行頭、開き括弧を行末に置くのを避けます。[隣の文字との組み合わせ](../src/prose.zig)で判断する簡易的な禁則処理で、辞書による分かち書きや Unicode の改行規則全体には対応していません。まとまりが収まらなければ 1 字以上を表示して先に進みます。[編集欄](TEXTAREA.md#grow-a-draft-as-you-type)は空白を保持し、カーソルの位置も確保します。

## 手元の C API を引く

[リファレンスブラウザ](../examples/reference.mjs) は、チェックアウトした `include/` の下にある二つの C ヘッダーを読みます。Node.js 20 以降と同梱の Wasm があれば、追加のインストールも通信も不要です。

```sh
node examples/reference.mjs
node examples/reference.mjs --print tidal_document_find
node examples/reference.mjs --snapshot 37 10 tidal_document_find
```

![96 列のターミナルで、左に関数一覧、右に tidal_document_find の宣言と説明を表示した画面](reference.png)

`/trace` と入力し、↓ で関数を選んで Enter で検索欄を離れます。Page Down で選択を変えずに先を読めます。下線が付いた関数名をクリックすると、その宣言に移動します。もう一度 Enter を押すと、選んだ宣言を標準出力に書き出して終了します。標準出力をパイプに渡すときは、標準入力と標準エラー出力で対話します。検索欄を離れて `q` を押せば何も出力しません。幅が狭いと一覧を隠し、選択中の名前を見出しに移します。

## 本文、表示位置、選択範囲を分けて管理する

1. **最初に行を索引化する。** 1 MiB までの正しい UTF-8 を渡します。単語単位では ASCII の空白を改行候補にします。グリフ単位では空白を残します。CR、LF、CRLF が行の区切りです。末尾の改行で空行は増えません。幅は最大 8,192 セルで、0 にすると全行を隠します。
2. **見えている範囲を描く。** 描画先を消去してから、0 始まりの行番号を指定して描きます。文字のない部分には何も書きません。描画先だけを狭めると右端で切れます。新しい幅で折り返すには `reflow` を使います。
3. **読みかけの位置を保つ。** スクロール操作のたびに `row(first).start` を保存します。幅が変わったら、そのバイト位置の行番号を調べて最終ページを超えないようにします。次のスクロールまで保存した位置を変えないのがコツです。リサイズのたびに行頭を保存し直すと、表示が少しずつ前にずれます。空の文書や全行を隠した状態では位置を取得できません。
4. **リンクを付ける。** スタイル範囲に整数のタグを指定します。クリック位置がペイン内なら `x - pane.x` と `first + y - pane.y` を `hit` に渡します。余白には反応せず、全角文字は左右どちらのセルでも同じ範囲を返します。絞り込みやページ移動で内容が変わったら、古い画面のクリック位置を無効にします。
5. **検索結果を強調する。** 描画時の一時的なハイライトは、リンクのタグを保ったまま文字の見た目を変えます。スタイルは最大 65,536 件で、空の範囲や重複を除いて先頭順に渡します。渡された範囲は内部でコピーします。複数の範囲が同じグリフにかかる場合は先の指定が優先されます。

### 全角文字の右半分をテストする

以下をチェックアウトの直下に `link.zig` として保存し、Zig 0.14.1 で `zig test --dep tidal -Mroot=link.zig -Mtidal=src/root.zig` を実行します。

```zig
const std = @import("std");
const ui = @import("tidal");

test "the same link after reflow" {
    const source = "Open\n海辺.md\nRead later";
    var doc = try ui.Document.initBorrowed(std.testing.allocator, source, 10, .word);
    defer doc.deinit();
    var matches = try doc.matches("海辺.MD", 0);
    const link = matches.next().?;
    try doc.setSpans(&.{.{
        .start = link.start,
        .end = link.end,
        .style = .{ .fg = 0xffc375, .attrs = .{ .underline = true } },
        .tag = 42,
    }});

    _ = try doc.reflow(4, .word);
    const first = (try doc.locate(link.start)).?.row;
    var grid = try ui.Grid.init(std.testing.allocator, 4, 2);
    defer grid.deinit();
    _ = try doc.draw(grid.canvas(), first, .{});

    const hit = doc.hit(1, first).?; // right half of 海
    try std.testing.expectEqual(@as(u32, 42), hit.tag);
    try std.testing.expectEqualStrings("海", source[hit.start..hit.end]);
    const sel = try doc.selection(link.end, link.start);
    try std.testing.expectEqualStrings("海辺.md", source[sel.start..sel.end]);
}
```

## 言語をまたいで同じ位置を扱う

| 実装例 | 作成 | 検索 | リンク | 解放 |
| --- | --- | --- | --- | --- |
| [Zig](../tests/document_parity/main.zig) | `Document.init` | `matches` | `setSpans` · `hit` | `deinit` |
| [C / C++](../tests/document_parity/main.c) | `tidal_document_create` | `tidal_document_find` | `tidal_document_set_spans` · `tidal_document_hit` | `tidal_document_destroy` |
| [Rust](../tests/document_parity/main.rs) | `Document::new` | `find` · `find_into` | `set_spans` · `hit` | `Drop` |
| [Go](../tests/document_parity/main.go) | `NewDocument` | `Find` · `FindInto` | `SetSpans` · `Hit` | `Close` |
| [Python](../tests/document_parity.py) | `Document` | `find` | `set_spans` · `hit` | `with` |
| [JS](../examples/reference.mjs) / [TS](../tests/document_parity/main.mts) | `ui.document` | `find` | `setSpans` · `hit` | `destroy` |

位置の単位は **UTF-8 のバイト数** です。範囲は始点を含み、終点を含みません。両端には Unicode スカラー値の境界を指定します。例えば「か」に結合濁点を続けた文字列から「か」を探すと、濁点を含まない範囲が見つかります。コピーする際は `selection` で空でない範囲をCRLF を含む[拡張書記素クラスタ](UNICODE.md)の境界まで広げます。Python の `selected_text`、JS の `selectedText` でそのまま文字列に変換できます。行の `end` は折り返しで省いた空白や改行の手前を指し、`next` はその後ろを指します。

検索は Unicode の単純ケースフォールディングを使ったリテラル検索で、正規化は行いません。検索語は最大 512 バイトです。空の検索語に一致する箇所はありません。Zig ではイテレーターを使います。他の言語では一度に最大 4,096 件、重ならない範囲を取得できます。最後の `end` から検索を再開し、取得件数が指定した件数を下回るまで繰り返します。既定の件数は Python で 256、Node で 4,096 です。

Zig の索引は折り返し後の 1 行あたり 8 バイトです。再配置の際は確保済みの領域を再利用します。`initBorrowed` に渡した本文は `deinit` まで変更や解放をしないでください。コピーを持たせる場合は `init` を使います。Zig 本体では描画、検索、範囲選択、クリック位置の判定に追加のメモリ確保はありません。他言語では結果の配列や文字列を作る際にメモリを確保することがあります。同じ文書への操作は一度に一つずつ行います。JS では先に文書を解放するか、画面の解放に任せられます。

本文を編集するときは [TextArea](TEXTAREA.md)、更新が続く出力には[ログ検索](LOGS.ja.md)、短い段落の表示には[文字幅](TEXT-WIDTH.md)も参照してください。
