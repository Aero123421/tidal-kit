# Zig で最初の端末アプリを作る

Zig 0.14.1 を用意します。Git の作業ツリー、配布 ZIP の `tidal-kit`、または Zig 専用アーカイブの展開先で、次を実行します。ネットワークや Node.js は使いません。

```sh
zig build new -- my-app
cd my-app
zig build test
zig build run
```

Enter または左クリックで増やし、Esc で終了します。対話端末のない CI では `zig build test` まで実行してください。生成先の親ディレクトリは先に用意します。既存のディレクトリは空でも拒否します。作成途中に書き込みが失敗した場合は、途中のファイルが残ることがあります。

- [main.zig](../starter/main.zig) にモデルとテストがあります。現行ソースで生成したカウンターでは、`ui.widgets.Theme{}` を `ui.design.preset(.paper)` に替えると、枠、数値、キー案内がまとめて明るい配色に変わります。`zig build test` で表示内容を、`zig build run` で配色を確認できます。テストでは、1 列の画面で 9 の次に省略記号を表示し、2 列に広げると 10 が見えることも確かめます。
- [build.zig](../starter/build.zig) でアプリとテストが同じ `tidal` モジュールを使います。SDK は `vendor/tidal` にコピーされます。このディレクトリを含めて移動・バージョン管理できます。更新は互換性を確認して SDK ごと差し替えます。
- 既存の Zig アプリには [依存関係を追加する手順](ADOPTION.md#zig-のみで導入する) が使えます。API リファレンスは SDK 直下で `zig build docs` を実行して生成します。

### 目的に合わせて始める

`zig build new -- my-app --template projects` を使うと絞り込み、詳細、確認ダイアログを含むアプリを生成できます。名前は未作成のディレクトリにします。ほかに、[複数行入力](TEXTAREA.md)には `compose`、[仮想リスト](JOBS.md)には `jobs` が使えます。`--template` を省くと `counter` になります。

[既存のビルドに組み込む方法](EMBED.md) と [Zig 0.17.1 用アダプター](../bindings/zig17/README.md) は別の導入経路です。後者は静的ライブラリ経由で API の一部を提供します。Zig 0.14.1 のソース版には[コマンド検索](COMMANDS.md)、[左右に並べる差分表示](DIFF.md)、[待機中の画面を更新するワーカー](WORKERS.md)、[端末入力を再生するテスト](TEST-SCREEN.md)の例があります。

## 画面部品を組み合わせる

最初から検索と確認画面を使うには `zig build new -- queue --template projects` を実行します。生成先で `zig build test` と `zig build run -- --snapshot 60 17` を試してください。`zig build run -- --svg 84 20 > preview.svg` なら [色付きの画面](projects.svg) を保存できます。結果はプログラムの文字セルから作られ、表示する側のフォントに依存します。

- [配置と入力](COMPONENTS.md) では `ui.view.UI` の enum を固定し、名前の一致するフィールドをモデルに置きます。ダイアログ内の Tab 移動と閉じた後のフォーカス復帰をライブラリが扱います。
- 複数行入力は [ui.TextArea](TEXTAREA.md) を使います。`zig build new -- notes --template compose` で作成できます。Enter で改行、Ctrl+S で確定、Esc で取り消しです。フォームに埋め込むときは `V.textArea(.body)` を配置します。
- 大量の行には [ui.data.Table、Tree、LogView](DATA.md) が使えます。入力済みのパッチを読むには [ui.diff](DIFF.md) を使います。
- [パイプ](TERMINAL.md) では入力用のファイル記述子と描画用の端末を分けます。逐次到着するデータは [ui.stream](STREAMING.md) に渡します。先に終了するときは送信待ちと I/O 待ちの両方を解いてください。
- [高コントラストの配色](ACCESSIBILITY.md) は `ui.widgets.Theme.highContrastDark` と `highContrastLight` です。単色でも操作できるように強調表示や明示した記号を残してください。

## どこで何を行うか

| 場所 | 役割 | 実装例 |
| --- | --- | --- |
| `event(ev)` | キーやマウスを処理し、`.ignore`、`.redraw`、`.quit` を返す | [Counter](../starter/main.zig) |
| `tickIntervalMs()` と `onTick(frame)` | 短い処理を一定間隔で行う | [Stream](../examples/stream.zig) |
| `onWake()` | バックグラウンド処理の完了通知を受けて結果を取り出す | [Logs](LOGS.ja.md) |
| `draw(canvas, frame)` | 現在の状態を描く。サイズ変更やフォーカス復帰でも呼ばれる | [Hello](../examples/hello.zig) |
| ワーカー | 重い仕事をして結果を渡す。端末やモデルには触れない | [Logs](../examples/logs.zig) |

状態をモデルに保持し、`ui.run` にそのポインターを渡します。描画中の Canvas を次のフレームまで保存しないでください。入力で値が変わったら `.redraw` を返します。再描画のたびに領域を消して描き直しても、送信する文字は差分です。端末を所有する単体 CLI だけで `.terminal.standalone = true` を選びます。

## アニメーションなしでデータを更新する

次は定期的にカウントを増やす例です。生成した Counter に以下のメソッドを追加できます。直後の初回更新もあるため、テストの初期値も変わります。

```zig
pub fn tickIntervalMs(_: *const Counter) ?u32 {
    return 1000;
}
pub fn onTick(self: *Counter, _: ui.app.Frame) ui.app.Action {
    self.count +|= 1;
    return .redraw;
}
```

- `tickIntervalMs` は副作用のない問い合わせです。何度も呼ばれます。ミリ秒で指定し、0 は 1 ms、null は停止です。両メソッドをセットで公開します。
- 最初の描画前に 1 回更新します。前回の更新開始時刻から指定した間隔が経過したら次の機会に 1 回更新します。遅れた回数分は繰り返しません。時計表示や進捗計算にはカウントの代わりに `frame.seconds` を使います。
- `fps` と `animating()` は動きの設定です。データの更新は `fps = 0` や `TIDAL_REDUCED_MOTION=1` でも続きます。フォーカス喪失通知を受けると定期更新を休止し、復帰時に再開します。端末によっては通知がありません。
- `onTick` は入力と同じスレッドで動きます。何も変わらないなら `.ignore` を返します。`max_redraw_fps` は描画回数を抑えます。更新間隔や入力配送を制限する機能ではありません。

## ワーカーから結果を受け取る

[Logs](LOGS.ja.md) では、画面からワーカーへの要求を `ui.stream.Latest` の1枠に入れます。未処理の要求は新しいもので置き換え、置き換えた側が古い要求の参照を解放します。ワーカーから戻る結果は `ui.stream.Worker(Message, 1)` が1件ずつ保持します。`ui.Waker` が到着を通知し、画面側の `onWake()` が取り出すため、待機中の定期更新は不要です。実装は [読み込み処理](../examples/log_source.zig) と [入力処理](../examples/log_view.zig) に分かれています。

どちらのスレッドでも解放し得るデータには、スレッドセーフなアロケータを使います。ワーカーが終了し、最後の結果を解放するまでアロケータを保持してください。Linux で Zig 0.14.1 に `-lc` を指定すると、ワーカー上ではメモリの解放時にも、標準のデバッグ用アロケータが呼び出し履歴の記録中に異常終了することがあります。[Logs のテスト](../examples/log_tests.zig)では、このデータに `std.heap.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 })` を使い、メモリ漏れと二重解放の検査を残しています。[アプリ本体](../examples/logs.zig)は `std.heap.page_allocator` を使います。

順番に複数のメッセージを渡す場合は `ui.Mailbox` を使えます。

| 呼び出し | 契約 |
| --- | --- |
| `send(value)` | 満杯なら空きを待つ。閉じていれば `error.Closed`。ワーカー用 |
| `trySend(value)` | 満杯なら `error.Full`、終了後は `error.Closed`。失敗時は送信元に所有権が残る |
| `tryReceive()` | 先入れ先出し。空なら null。閉じて残りを読み切ると `error.Closed` |
| `close()` | 待機中の送信者を起こして新規送信を停止。何度でも呼べる |

メッセージは値コピーです。スライスやポインターの参照先は複製しません。固定長のデータを使うか、解放担当を決めてください。キューを使用中に移動しないでください。終了時は **close → join → 未処理の所有データを解放** の順にします。Zig の defer は記述と逆順なので、独自のスレッドを使う場合、`defer thread.join();` の次に `defer inbox.close();` と書けば、先に受け付けを停止できます。ファイルや通信の待機を中断する機能はホスト側で用意します。

## 検索して選ぶ

```zig
const labels = [_][]const u8{ "Build", "Review", "テスト" };
var storage = ui.Picker.Storage(labels.len, 128){};
var picker = try storage.init(&labels);
```

`storage` と `labels` は固定したままモデルの寿命中保持します。`picker.handle(ev)` に入力を渡し、`picker.draw(canvas, theme)` で表示します。ヒープ確保はありません。検索は [Unicode の単純ケースフォールディング](TEXT-SEARCH.md) で大文字と小文字を区別せずに部分一致を調べます。結合文字の正規化は行いません。入力変更時は全ラベルを検索し、描画は可視行だけを扱います。変更が続く大量ログには [virtual.Log](RICHTEXT.md) を使ってください。

- 上下、Page Up/Down、ホイール、クリックで選択。左右、Home/End、Backspace/Delete で編集。Ctrl+U で消去。Esc で `.cancelled`、Enter で `.chosen` と元配列の添字が返ります。該当なしでは確定しません。
- `.changed` なら再描画し、`.rejected` ならエラー表示を出します。クエリと同じ容量の貼り付け領域を持ち、長すぎる貼り付けや改行を含む入力は全体を拒否します。`.ignored` は表示更新が不要という意味です。貼り付け断片をショートカットに渡さないでください。
- 表示対象を入れ替えるときは再初期化します。確定は選択結果の通知です。削除や送信などの影響がある操作はホストが対象と内容を改めて確認します。

複数の候補をまとめて選ぶ場合は、[`ui.MultiPicker`](CHOOSE.ja.md) を使います。絞り込みで隠れた行もチェックが残ります。フォームでは `UI.picker` に同じ方法で組み込めます。Tab はフォーカス移動、F2 はチェックの切り替えに使います。

## CI と手元で同じ操作を試す

生成アプリのテストは実際の `event` と `draw` を使います。`ui.testing.init` はセル画面、入力配送、時刻、再描画判断、差分出力の統計を扱います。既定は RGB、動きの抑制なしで、環境変数は読みません。

```zig
var model = Counter{};
var screen = try ui.testing.init(std.testing.allocator, &model, 50, 9, .{});
defer screen.deinit();
_ = screen.step(0);
_ = screen.press(.enter);
_ = screen.step(0);
try screen.expectContains("カウント   1");
try std.testing.expect(screen.step(1000) == null);
```

`step(ms)` は指定時間だけ時計を進めて 1 回処理します。null は描画なし、`bytes == 0` は描画したが差分なしです。`dispatch` は修飾キーやマウス、`paste` は貼り付け、`resize` は画面サイズを指定します。`text(allocator)` の結果は呼び出し側が解放します。`expectText` は末尾の空白も含む完全一致です。実際の端末の復元、VT バイト列、IME、画像転送は [別途確認します](COMPATIBILITY.md)。

## 実例を動かす

SDK 直下で `zig build logs` を実行すると架空の 3 ファイルを読みます。`テスト` を入力し Enter を押すと、終了後に以下の 1 行を出力します。

```text
file=3 lines=2 error_lines=1 warn_lines=0 first_error=2
```

`zig build logs -- build.log test.log` で自分のファイルを指定できます。Esc と Ctrl+C は選択せず終了します。`--once` または標準入出力のいずれかが非端末なら、全件を引数順に出力します。ファイル名と本文は標準出力の集計に含めません。

- 信頼できるローカルの通常ファイルを最大 64 件、各 4 MiB まで読みます。読み取り失敗は `file=2 failure=FileNotFound` のように個別に返します。プロセスの終了コードだけでは各ファイルの成否を判断できません。
- LF 区切りで表示上の ERROR と WARN を含む行をそれぞれ数えます。両方を含めば両方に加算します。`0 errors` も一致します。CI の成否判定にはジョブ本体の結果を使います。本文は横にスクロールできます。Ctrl+F で検索、F3 で次のエラーまたは警告、F5 で再読込です。
- この例は一度読み込んだ時点の内容を扱います。追記を表示する場合は [virtual.Log](RICHTEXT.md) を使えます。
