# 端末でパッチを読み、変更行を選ぶ

[English](DIFF.md) · [アプリの実装](../examples/changes.zig) · [端末でのテスト](../tests/changes.py)

Changes は標準入力の終端まで統一差分を読み、その時点の変更を表示します。ファイルの書き換えやパッチの適用は行いません。Git の作業ツリーやステージ済みのファイルを一覧から選ぶときは [tidal-review](GIT-REVIEW.md) を使えます。

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/changes --sample --split
git diff --no-color | zig-out/bin/changes --split
git diff --cached --no-color | zig-out/bin/changes --once
```

対話には Linux と macOS のフォアグラウンド端末か、Windows の接続済みコンソールを使います。既定では標準出力をリダイレクトした場合や差分が空の場合に件数だけを出力します。端末のない CI では `--once` を指定できます。

## 選んだ行を別のツールに渡す

このソース版の `--pick` を使うと、パイプで行を受け渡せます。画面とキー入力には端末を使い、標準出力には確定した JSON だけが流れます。

```sh
zig-out/bin/changes --sample --split --pick | cat
```

幅を 72 列以上にして `j` を 2 回押すと、削除された行の **Old 4** に移ります。`t` を押して **New 4** に変わったのを確認し、Enter で確定します。端末が元の状態に戻った後に次の 1 行が出力されます。

```json
{"path":"b/src/prompt.zig","kind":"added","oldLine":null,"newLine":4,"text":"const prompt = \"Open a project\";"}
```

ステージ済みの変更で使う場合は `git diff --cached --no-color | zig-out/bin/changes --split --pick > line.json` とします。呼び出し側は終了ステータス、出力の有無の順に確認してください。

- 終了ステータスが 0 で 1 件あれば、`added` は追加、`removed` は削除、`context` は変更のない行です。変更前後の行番号は 1 始まりで、対応する行がない側は `null` です。`text` には先頭の差分記号と行末の改行を除いた全文が入ります。画面で省略した部分も返します。制御文字や非 ASCII 文字は JSON のエスケープ表記になります。
- 終了ステータスが 0 で出力が空なら選択はありません。`q`、Esc、Ctrl+C で取り消した場合、入力が空の場合、見出しや注記しかない場合が該当します。
- 入力が不正な場合や、選べる行があるのに端末を開けない場合は 0 以外で終了します。標準エラー出力に診断を出します。

確定できるのは、フォーカスがある 32 列 × 6 行以上の端末で、対象行を描画した後です。ハンク見出しや末尾改行の注記では確定できません。[確定処理と出力](../examples/changes_pick.zig)も参照してください。

`path` はパッチの `+++` にある表示用ラベルです。削除されたファイルでは `---` を使います。ハンクだけなら `(patch)` です。Git の引用符が残ることもあります。ファイルを開く場合はアプリ側で管理している一覧と照合してください。復号後のラベルや本文には NUL や端末の制御文字を含むことがあります。

## 表示と操作

![同じ高さに並んだ削除行と追加行、次のファイルの変更](changes.svg)

[48 列の画面](changes-narrow.svg)では 1 列で表示します。分割を指定しているときは 72 列に広げると左右の表示に戻ります。どちらの方向にサイズを変えても元の行を選択し続けます。`NO_COLOR=1` でも `>` と変更記号が残ります。

| キー | 操作 |
| --- | --- |
| `s` | 72 列以上で左右分割と統一表示を切り替える |
| `t` | 分割表示で対になる変更の反対側に移る。上下に移動しても選んだ側を優先する |
| ↓ または `j`、↑ または `k` | 1 行ずつ移動する |
| Page Down、Page Up | 1 画面ずつ移動する |
| ←、→、`0` | 最大 8 列ずつ横に移動する。`0` で先頭に戻る |
| `n`、`p` | 次または前のハンクに移る |
| Home または `g`、End または `G` | 最初または最後の行に移る |
| Enter | `--pick` で表示中の行を確定する |
| `q`、Esc、Ctrl+C | 終了する |

タブの幅は 4 列です。`…` は右側、変更記号の隣の `<` は左側に続きがあることを示します。隣のハンクに移ると横位置は先頭に戻ります。マウスでは対応する側の行を選択でき、概要の区画をクリックするとその区画の先頭ハンクへ移動します。

```sh
zig-out/bin/changes --sample --split --snapshot --width 48 --height 15
zig-out/bin/changes --sample --split --svg --height 13 > review.svg
```

`--snapshot` はテキスト、`--svg` は単体で表示可能な SVG を出力します。どちらにも画面に表示したソースが含まれます。共有前に内容を確認してください。`--once`、`--pick`、`--snapshot`、`--svg` はいずれか 1 つだけ指定できます。

## アプリに組み込む

```zig
const std = @import("std");
const ui = @import("tidal");

fn preview(allocator: std.mem.Allocator, bytes: []const u8, canvas: ui.Canvas) !void {
    var patch = try ui.diff.Patch.parse(allocator, bytes, .{ .max_rows = 20_000 });
    defer patch.deinit();
    var view = try patch.splitView();
    view.draw(canvas, ui.diff.Theme.dusk);
}
```

`patch` は行の索引を所有し、UTF-8 の入力を参照します。`patch.deinit()` まで入力を変更せずに保持します。対話する場合は `patch` のアドレスを固定し、`view` をフレーム間で保持します。`view.handle(event)` が真を返したときやリサイズ時に再描画します。

`view.layout` に `.split` または `.unified` を指定し、描画後の `view.split_active` で実際の表示を確認できます。`ui.diff.Theme.dusk` は行内の変更、ファイル名に応じたコードの色分け、ハンクの概要を表示します。明るい背景には `ui.diff.Theme.fromBase(ui.widgets.Theme.highContrastLight)` を使えます。

### コメントを行に紐付ける

分割画面では削除行と追加行が同じ高さに並びます。統一差分の行番号から対象のレコードを取得し、その変更前後の行番号を使うと左右を区別できます。次の表はこのソース版に対応しています。公開済みの v2.0.0 より後に追加した API があるため、ヘッダー、バインディング、ネイティブライブラリや Wasm は同じ版でそろえてください。

| 言語 | 選択行 | レコード | 反対側の行 |
| --- | --- | --- | --- |
| [Zig](../tests/diff_parity/main.zig) | `view.selectedRow()` | `patch.rows[i]` | `view.pairedRow()` |
| [C](../tests/diff_parity/main.c) | `tidal_diff_get_info` | `tidal_diff_get_row` | `tidal_diff_paired_row` |
| [Rust](RUST.md#選択した差分行にコメントを付ける) | `view.info()?.selected` | `view.row(i)` | `view.paired_index()` |
| [Go](GO.md#選択した差分行にコメントを付ける) | `view.Info()` の `HasSelection` と `Selected` | `view.Row(i)` | `view.PairedIndex()` |
| [Python](PYTHON.md#差分の選択行にコメントを付ける) | `view.info.selected` | `view.row(i)` | `view.paired_index` |
| [JS と TS](../bindings/js/README.ja.md) | `view.info.selected` | `view.selectedRow` または `view.row(i)` | `view.pairedIndex` |

行やハンクの添字は C が 1 始まり、ほかは 0 始まりです。選択や対になる行があるか確認してから参照します。元ファイルの行番号は全言語で 1 始まりです。対応する行がない側は Zig、C、Go では 0、ほかの言語では値なしになります。

C の文字列は `tidal_diff_destroy` まで有効で、バイト長と一緒に扱います。Rust ではビューから借用し、Go、Python、JS はコピーを返します。[各言語で同じ側を選ぶテスト](../tests/diff_parity.py)には実際の呼び出し方があります。

### 検索と入力の上限

```zig
fn nextReturn(view: *ui.diff.View, canvas: ui.Canvas) ?usize {
    const found = view.find("return", false);
    view.draw(canvas, .{});
    return if (found) view.selectedRow() else null;
}
```

`view.find` は選択行の次から 1 周し、行内で最初に見つかった箇所を反転表示します。第 2 引数が真なら逆方向に探します。検索対象は追加行、削除行、共通行です。Unicode の単純な大文字・小文字変換に対応し、正規化は行いません。見つからない場合は選択を移動せず強調を解除します。結果にかかわらず再描画してください。検索語が 512 バイト以内なら繰り返しの多い入力でも検索時間は入力長に比例します。

入力は色を付けていない UTF-8 の統一差分で、LF と CRLF に対応します。既定の上限は 8 MiB、見出しと注記を含めて 100,000 行、10,000 ハンクです。空の入力なら件数はすべて 0 になります。バイナリの変更だけなど、空でないのにテキストのハンクがない入力は `NoTextHunks` になります。複合差分、行数が合わないハンク、32 ビットの行番号を超える範囲も受け付けません。
