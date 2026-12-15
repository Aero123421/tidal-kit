# パイプから受け取ったファイルを選ぶ

[English](CHOOSE.md) · [端末の入出力](TERMINAL.md) · [Zig の実装](../examples/choose.zig)

ファイル一覧を標準入力から渡し、端末で検索します。選択が終わると画面を元に戻し、結果だけを標準出力に書き出します。Linux と macOS ではシェルの続きに最大6行、Windows では接続中のコンソール全体を使います。

単一選択では、検索欄が空のときに幅に合わせて **↑↓**、**Enter**、**Esc** の案内を出します。入力を始めると検索語に行全体を使えます。6 行表示のときは候補 5 行を維持します。Zig でこの表示を使うには `picker.drawPrompt(canvas, theme)`、キー案内を自分で描くには `picker.draw(canvas, theme)` を呼びます。

## 選んだファイルの最終更新を調べる

Zig 0.14.1 を用意し、Linux か macOS の Bash でリポジトリのルートから実行します。

```bash
zig build apps
git ls-files -z | zig-out/bin/choose --read0 --print0 |
  while IFS= read -r -d '' path; do
    git --literal-pathspecs log -1 --format='%h %cs' -- "$path"
  done
```

ファイル名の一部を入力し、↑ と ↓ で候補を移動します。Enter で選んだファイルのコミットと日付が表示されます。Esc または Ctrl+C で中止すると、ループ本体は実行されません。候補が多い場合は `git ls-files -z -- src/` などで範囲を絞ってください。

`--read0` と `--print0` を組み合わせると、途中に空白、改行、バックスラッシュ、不正な UTF-8 を含むパスもそのまま渡せます。出力を NUL で区切って読み取り、引用符で囲んで1つの引数として渡します。`git --literal-pathspecs` はワイルドカードを文字どおりに扱います。シェルのコマンド置換では NUL や末尾の改行が失われます。

選択結果を 1 行のラベルで確認するには、`--print0` を省きます。例えば `find src -type f -print0 | zig-out/bin/choose --read0` なら、ビルドのキャッシュや依存ファイルを除いて、256 KiB の入力上限内でソースを探せます。

## 絞り込みを変えながら複数のファイルを選ぶ

```sh
git ls-files -z -- src/ tests/ | zig-out/bin/choose --multi --read0 --print0 |
  python3 -c 'import sys
for path in sys.stdin.buffer.read().split(b"\0"):
    if path:
        print(repr(path))'
```

1. `src/picker.zig` と入力し、**Tab** でそのファイルをチェックします。候補が複数あれば Tab で次の行へ移ります。**Shift+Tab** でチェックを切り替えて前の行へ移動します。**F2** はカーソルを動かさずに切り替えます。
2. **Ctrl+U** で検索語を消し、`choose.py` と入力します。絞り込みで隠れた項目もチェックが残ります。下部にはチェックの総数と隠れた件数が表示されます。
3. **Ctrl+T** で検索に一致する全件をチェックします。すべてチェック済みなら、一致した行だけを解除します。
4. **Enter** でチェック済みの全件を入力順に渡します。同名の行はそれぞれ独立しています。チェックがなければ現在の行を選びます。検索中に **Esc** を押すと全体を中止します。

### 出力するファイルを見直す

このソースからビルドした版では、手順 3 の後に **F3** を押すと、検索結果が空でも出力予定の全件を確認できます。現在の行にチェックがあればそこから、なければ先頭から表示します。見直しが不要なときは、検索画面からそのまま Enter で確定できます。

- **F2** でチェックを外します。行はその場に残るので、もう一度 F2 を押すと戻せます。上部は一覧を開いた時点の件数と現在位置です。下部の **Enter 2** は標準出力に 2 件を渡すことを示します。
- **↑↓**、**Home**、**End**、**PgUp/PgDn** で移動します。長いファイル名は **←→** で選択行だけ横に送れます。エスケープした表示名だけが動きます。
- **Enter** で残った項目を出力します。すべて外した状態では Enter を押しても確定しません。F2 で戻すか検索に戻ってください。
- **Esc** または **F3** で、チェックの変更を保って元の検索語、入力位置、一覧の位置に戻ります。もう一度 Esc を押すと全体を中止します。

同じソースからビルドしたネイティブライブラリを使うと、Go と Rust の作例や Python の `pick_many()` でも見直せます。公開版 v2.0.0 にはこの機能がありません。

**Shift+↑/↓** で範囲を広げ、逆向きに戻すと元のチェック状態を復元します。画面に組み込んだ部品ではクリックや Shift+クリックにも対応します。シェルの続きに出すプロンプトではマウス入力を使いません。空白文字は検索語に使えます。

ラベルの代わりに **↔** が出る行は、内容を判別できる文字が収まらないため、選択やチェックができません。端末を広げるか別の行へ移動してください。Esc で中止できます。範囲選択や Ctrl+T の対象にこのような行があると、チェック状態は変わりません。半角スペースだけのファイル名には NUL 区切りの入力と `--read0 --print0` を使います。先頭と末尾のスペースを `\x20` と表示し、元のバイト列を出力します。

## 端末を開かずに選別する

```sh
printf 'London\n東京\nLima\n' | zig-out/bin/choose --filter '京'
git ls-files -z | zig-out/bin/choose --read0 --filter '.zig'
```

`--filter QUERY` または `--filter=QUERY` で一致した全件を入力順に返します。空文字は全件に一致します。`--multi` と同時には使えません。検索は対話時も含め、表示ラベルに対する Unicode の単純ケースフォールディングによる部分一致です。正規化や正規表現の展開は行いません。

| 入力 | 既定の出力 | `--print0` |
| --- | --- | --- |
| UTF-8 の行 | 元の行と LF | 元の行と NUL |
| `--read0` | 表示用にエスケープした1行と LF | 元のバイト列と NUL |

行入力は LF と CRLF に対応し、C0、DEL、C1 制御文字と不正な UTF-8 を拒否します。NUL 入力では改行を `\n`、タブを `\t`、復帰を `\r`、バックスラッシュを `\\`、制御文字や不正なバイトなどを `\xff` の形式で表示します。どちらも最後の区切りは省略できます。空の項目は指定できません。

- 区切りを含む入力は1バイト以上 256 KiB 以下、最大4,096件、各項目はエスケープ前で最大4,096バイトです。全体を検証してから処理を始めます。
- 検索語は UTF-8 で最大4,096バイトです。`--print0` は標準出力が端末の場合に拒否されます。エラーは標準エラー出力に送ります。
- 対話時は選択と中止が終了コード 0、処理エラーが 1、引数エラーが 2 です。`--filter` は一致が 0、該当なしが 1、エラーが 2 です。

## Zig アプリに組み込む

[`ui.records`](../src/records.zig) は入力を借用します。`list.deinit()` まで元のバイト列を変更せずに保持してください。ラベルは表示用、`list.values[index]` は処理に渡す生の値です。

固定リストでは `ui.MultiPicker.Storage` を使います。`ui.Picker.initLinePrompt` の結果を `ui.MultiPicker.fromPicker` で包む場合は、項目あたり2ビットに相当する `ui.MultiPicker.bytesFor(count)` バイトを用意します。どちらの場合も使用中のバッファを移動しないでください。フォームの `UI.picker(.files)` は単一選択と複数選択の両方に対応します。Tab はフォーカス移動、F2 はチェックの切り替えです。

```zig
const std = @import("std");
const ui = @import("tidal");

test "select a filename with an embedded newline" {
    var list = try ui.records.parse(std.testing.allocator, "a\x00notes\n2026\x00", .nul);
    defer list.deinit();
    var indices: [2]usize = undefined;
    const hits = try list.matching("NOTES", &indices);
    try std.testing.expectEqual(1, hits.len);
    try std.testing.expectEqualStrings("notes\\n2026", list.labels[hits[0]]);
    try std.testing.expectEqualStrings("notes\n2026", list.values[hits[0]]);
}

test "pick two distinct files with the same label" {
    const labels = [_][]const u8{ "main.zig", "task.py", "main.zig" };
    var storage = ui.MultiPicker.Storage(labels.len, 64){};
    var files = try storage.init(&labels);
    _ = files.handle(.{ .key = .{ .code = .char, .cp = 'z' } });
    _ = files.handle(.{ .key = .{ .code = .char, .cp = 't', .mods = .{ .ctrl = true } } });
    try std.testing.expect(files.handle(.{ .key = .{ .code = .enter } }) == .confirmed);
    var indices: [labels.len]usize = undefined;
    try std.testing.expectEqualSlices(usize, &.{ 0, 2 }, try files.collect(&indices));
}
```

## 各言語でチェックを取得する

元の候補の位置を 0 始まりで返します。現在のカーソル位置とチェック済みの一覧は別々に取得できます。確定後に一覧を読み、再利用時はリセットすると検索語もチェックも消えます。

| 言語 | 初期化 | チェック済みの一覧 |
| --- | --- | --- |
| [Zig](../src/multi_picker.zig) | `try storage.init(&labels)` | `files.checked()` または `try files.collect(&out)` |
| [Rust](../bindings/rust/README.md) | `MultiPicker::new(&labels)?` | `picker.checked()?` |
| [Go](../bindings/go/README.md) | `tidal.NewMultiPicker(labels)` | `picker.Checked()` |
| [Python](../bindings/python/README.md) | `MultiPicker(labels)` | `picker.checked` |
| [JavaScript and TypeScript](../bindings/js/README.md) | `ui.picker(labels, {multiple: true})` | `picker.checked` |
| [C](../include/tidal.h) | `tidal_picker_create_multi(bytes, len)` | `tidal_picker_checked(p, out, capacity)` |

### 組み込みの選択部品で F3 を使う

既定ではアプリ側で F3 を使えます。選択部品に F3 を割り当てる場合は、次の設定で見直しを有効にします。見直し中の Esc は、親のダイアログを閉じる前に選択部品に渡してください。検索と見直しを切り替えた後は、描き直すまでクリックと Enter は無効です。

| 言語 | 有効化 | 見直し中か調べる |
| --- | --- | --- |
| Zig | `picker.setReviewEnabled(true)` | `picker.reviewing()` |
| Rust | `picker.set_review_enabled(true)?` | `picker.reviewing()` |
| Go | `err := picker.SetReviewEnabled(true)` | `open, err := picker.Reviewing()` |
| Python | `picker.set_review_enabled(True)` | `picker.reviewing` |
| JavaScript と TypeScript | `picker.setReviewEnabled(true)` | `picker.reviewing` |
| C | `tidal_picker_set_review_enabled(p, 1)` | `tidal_picker_reviewing(p)` |

見直し中の行数には、チェックを外した行も入ります。選択位置は元の入力に対するインデックスです。アプリのコードからチェックを変更するか見直しを無効にすると検索に戻ります。Zig 側では検索結果の格納領域を再利用し、戻るときに保存した検索語で同じ候補を再検索します。

### Enter で確定できない理由を調べる

開発版では、キー案内を描くときや別のボタンを押したときに、素の Enter で何が起きるかを照会できます。検索語、選択位置、チェックは変わりません。Enter を実際に受けたら選択部品に渡してください。フォーカスや操作の有効・無効はアプリで管理します。

| 言語 | 確定対象と理由 | 確定できるか |
| --- | --- | --- |
| Zig | `picker.confirmation()` | `state.canConfirm()` |
| Rust | `picker.confirmation()` | `picker.can_confirm()` |
| Go | `state, err := picker.Confirmation()` | `err == nil && state.CanConfirm()` |
| Python | `picker.confirmation` | `picker.can_confirm` |
| JavaScript・TypeScript | `picker.confirmation` | `picker.canConfirm` |
| C | `uint32_t state = tidal_picker_confirmation(p);` | `state == TIDAL_CONFIRM_CURRENT \|\| state == TIDAL_CONFIRM_CHECKED` |

たとえば「東京」が 2 件並ぶ一覧を 1 行で表示すると、↓ を押した直後は画面の文字が同じでも、元の候補の番号が変わります。新しい選択を描画するまでは Enter で確定できません。描画結果の差分が 0 バイトでも、描画すれば確定できます。

| Zig の値 | 状況と次の操作 |
| --- | --- |
| `current` | 現在の項目を確定します。複数選択でチェックが 0 件なら、Enter でこの項目にチェックが付きます。 |
| `checked` | 表示されていない項目も含め、チェック済みの全件を確定します。検索結果が 0 件でも有効です。 |
| `pending_paste` | 貼り付けの終了を待ちます。 |
| `rejected` | 入力が拒否されました。編集、クリア、候補の移動で選び直せます。 |
| `too_small` | 選択部品の表示領域を広げます。 |
| `stale` | 以前の行をクリックした場合やプレビューの切り替え直後に、候補を再描画します。 |
| `no_matches` | 検索語を変えるか、候補を追加します。 |
| `unreadable` | 名前が読める幅を確保するか、表示できる名前を付けます。 |

ネイティブ版と Wasm 版では、最後に描画した画面のサイズを変えたり画面を閉じたりすると、元のサイズに戻しても以前の行は無効です。クリック、範囲選択、Enter を受け付けるには描き直します。検索語とチェックは残ります。貼り付け中や入力拒否の状態があればそちらを優先します。キーボードだけで使う場合は初回の描画前でも確定できます。

Zig でキャンバスを自分で管理する場合は、表示領域が消えた時点で `picker.invalidateView()` を呼びます。`Picker` と `MultiPicker` の両方で使えます。

v2.0.0 にはこの関数がありません。開発版と同じソースからビルドしたライブラリや Wasm を使います。旧版を使う場合は [Zig 0.17.1 アダプター](../bindings/zig17/README.md#search-projects-and-pipe-a-choice)も参照してください。[各言語での比較テスト](../tests/picker_parity.py)で、同名の候補の挙動を確認できます。
