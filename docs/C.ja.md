# C11 で端末アプリを作る

[English](C.md) · [一覧とプレビュー](#一覧とプレビューを画面幅に合わせる) · [デザインシステム](DESIGN.ja.md#画面幅に合わせる) · [ANSI ログ](#ansi-ログの検索結果を表示する)

C コンパイラと対象環境に合う Tidal Kit SDK で[印刷キュー](../examples/queue.c)を試します。使うライブラリは `libtidal` だけです。任意で使えるヘッダー [tidal_app.h](../include/tidal_app.h) がイベントループ、端末の復元、リサイズを処理します。共有ライブラリにシンボルは追加しません。[tidal.h](../include/tidal.h) とライブラリは同じリリースのものを使います。古い ABI 1 のビルドにはフォーカス、ポーリング、画像、ピクセル単位のマウス入力に関する関数がない場合があります。

## 印刷キューを独立したアプリとして生成する

Python 3.9 以降と C11 コンパイラを用意し、展開した [v2.0.0 のフル SDK](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) のルートから始めます。配布版では同梱のツールをそのまま使えます。[環境確認](DOCTOR.ja.md)でホスト用のコマンドが表示されます。Linux と macOS では新しいディレクトリを指定して、端末なしで操作と表示を検査します。

**開発版を使う場合**は、リポジトリのルートで Zig 0.14.1 を使い、先に `zig build native-static -Doptimize=ReleaseSafe` を実行します。以下の `doctor.py`、`new.py`（`--library` を含む）、`tests/c_starters.py` の各コマンドの末尾に `--prefix zig-out` を付けてください。`dist/` にある配布版のライブラリには開発版で追加された関数がありません。

```sh
python3 tools/doctor.py c --template queue
python3 tools/new.py c print-queue --template queue
cd print-queue
cc -std=c11 -Wall -Wextra -Isdk/include test_queue.c sdk/lib/libtidal_static.a -o test_queue
./test_queue
cc -std=c11 -Wall -Wextra -Isdk/include queue.c sdk/lib/libtidal_static.a -o queue
./queue --snapshot
```

端末で `./queue` を実行します。`queue.c` を編集したら再コンパイルします。移動するときは `sdk/` をソースと一緒に移します。実行ファイルには Tidal が静的にリンクされます。Windows x64 では Visual Studio の x64 開発者コマンドプロンプトで `python3` を `python` に読み替え、生成された README にある `cl` コマンドを使います。

最小のアプリを作るには SDK のルートで `python3 tools/new.py c my-counter` を実行します。既存のプロジェクトには `python3 tools/new.py c my-sdk --library` を使えます。`my-sdk/include` にヘッダー、`my-sdk/lib` に静的ライブラリが入り、ライセンスも付属します。

- **Linux と macOS** では、端末用の `libtidal_static.a` と描画用の `libtidal_pixels_static.a` のうち必要なものをリンクします。Apple Silicon 用の配布物は macOS 13 以降を対象にしています。
- **Windows x64** では `tidal_static.lib` が両方の API を提供します。オブジェクトは分かれているので、文字だけを使うアプリでは画像処理を省けます。MSVC なら `tidal_static.lib kernel32.lib ntdll.lib`、MinGW-w64 GCC なら `tidal_static.lib` の後に `-lntdll` を指定します。Queue のプレビューは Windows コンソールへは UTF-16、パイプへは UTF-8 で出力します。

両方のひな形で生成されたコマンドを実行するには SDK のルートで `python3 -I tests/c_starters.py` を使います。Windows の場合は x64 開発者コマンドプロンプトで `python` を使います。

## 端末を使わずに操作をテストする

[キューのテスト](../examples/test_queue.c)は `TIDAL_NO_MAIN` を定義して `queue.c` を読み込みます。2 つのファイルは別々にコンパイルします。成功時の出力はありません。「東」で絞り込み、幅を 32 列に狭めても東京のジョブが選択されることを確認します。最初の確認画面で取り消し、72 列に戻してから同じジョブだけを印刷可能にします。

このソース版の C のひな形はどちらも、実行用の `tidal_program` を [tidal_app.h](../include/tidal_app.h) の `tidal_test_screen` で動かします。v2.0.0 公開後の同じソースからビルドしたヘッダーとライブラリを使います。

1. `tidal_test_init` で画面を初期化し、`tidal_test_step(&s, 0)` で初めて描画します。操作が終わるまで同じ画面を使います。
2. 端末から 1 回で読み取ったバイト列を `tidal_test_feed` に渡します。UTF-8、マウス報告、貼り付けの途中で分割しても構いません。単独の Esc は `tidal_test_timeout` で確定します。[カウンターのテスト](../examples/test_counter.c)では、キーのバイト列と `tidal_test_send` による型付きクリックを組み合わせています。
3. `tidal_test_resize` で物理サイズを変え、次のステップでクリック領域を更新します。モデルの状態と、`s.ctx` に対する `tidal_cell_at` や `tidal_snapshot` の結果を確認し、最後に `tidal_test_deinit` で解放します。

貼り付け中以外の Ctrl+C キーとフォーカスの扱いは `tidal_run` と共通です。`TIDAL_FOCUSED_INPUT` を有効にすると、フォーカスを失った状態の Enter でジョブが承認されることはありません。下の [Enter を 2 回送るテスト](#カウンターをテストする)で確かめられます。

`TIDAL_STANDALONE` または `TIDAL_INTERRUPT_PASTE` を指定し、貼り付けが 500 ms 以上途切れたときに単独の Ctrl+C で終了できるかは[端末を使うテスト](../tests/c_app.py)で確認します。テスト画面では、貼り付け中に `tidal_test_step(&s, 500)` や `tidal_test_timeout(&s)` を呼んでも、その後に送る `0x03` は貼り付けデータのままです。

貼り付け中のウィンドウ切り替えも試せます。[開始記号を分割](TEST-SCREEN.md#split-a-paste-across-a-focus-change)し、その間に `tidal_test_send` でフォーカスの喪失と復帰を送ります。独自のデコーダーで端末の入力とは別にウィンドウの通知を受ける場合は、フォーカスが変わった時点で `tidal_parser_step` に `TIDAL_RETIRE_FOCUS` を渡します。貼り付け開始をすでに受け取った場合は編集を取り消し、対応する終了記号まで読み飛ばします。直後の Enter も抑えるには読み取りの開始と終了をデコーダーに伝えてください。

開発版では、貼り付け中にリストが隠れる場合や、端末からフォーカスが外れる場合もテストします。`tidal_resize` は次の描画の前にフォーカス ID を消すことがあるため、キューはピッカーが貼り付け開始を受け取ったかどうかを記録します。リストが隠れると `cancel_paste` がフォーカス喪失と貼り付け終了をピッカーに直接伝え、元の検索語を保ちます。検索語を編集するか選択を移動すると、再び Enter で確定できます。リストが見えている間のサイズ変更では、そのまま貼り付けを続けられます。

次の手順で直接ビルドする場合は SDK のルートに戻ります。

## キューを実行する

このチェックアウトのキューは v2.0.0 公開後に追加された `TIDAL_FOCUSED_INPUT` を使います。リポジトリのルートから Zig 0.14.1 と C11 コンパイラでビルドします。公開版の SDK では、その版に同梱されたキューと手順を使ってください。

```sh
zig build native native-static -Doptimize=ReleaseSafe
sdk=zig-out
cc -std=c11 -Wall -Wextra -I"$sdk/include" examples/queue.c "$sdk/lib/libtidal_static.a" -o queue
./queue --snapshot 72 14
./queue
```

`gallery` と入力して絞り込むか、矢印キーやマウスでジョブを選びます。Enter で確認画面を開くと **Cancel** にフォーカスがあります。Tab で **Release** に移動して Enter を押すと、保留中のジョブが実行可能になります。繰り返すと保留に戻ります。Esc で戻る、検索解除、終了の操作ができます。Ctrl+C はどこからでも終了します。変更はメモリ内だけで、プリンターには送信しません。

64 列では詳細が一覧の横に並びます。`./queue --snapshot 32 12` では一覧の下に移ります。スナップショットには対話時と同じ描画関数を使いますが、端末の初期化やエスケープシーケンスの出力はありません。行末の空白を保持し、最後の行に改行は付きません。

Linux で共有ライブラリを使うには静的ライブラリの指定を `-L"$sdk/lib" -ltidal` に変更し、`LD_LIBRARY_PATH="$sdk/lib" ./queue` で実行します。macOS では `DYLD_LIBRARY_PATH` を使います。ヘッダーは C11 と C++11 に対応し、サンプルは C11 です。

**Linux で libm を使う場合**は、手元のソースからビルドした共有ライブラリなら、`-lm` を `-ltidal` と `-ltidal_pixels` より前に置きます。これで `errno` の扱いも含め、システムの数学ライブラリが使われます。旧版にリンクした実行ファイルが参照するランタイムの弱いシンボルも残しています。公開 C API はインストールしたヘッダーの `tidal_*` 関数です。

**配布済みの v2.0.0 SDK** と libm を併用する場合は SDK の静的ライブラリを使ってください。x86-64 の glibc 2.41 では、v2.0.0 の共有ライブラリより先に libm を読み込むと、端末用・画像用ともに `main` の前に異常終了する事例を確認しました。現行のソース版では[両方のリンク順をテスト](../tests/compat_math.c)しています。

## 2 つのコールバックから始める

以下を `counter.c` として保存し、上のコンパイルコマンドで入力を `counter.c`、出力を `-o counter` に変更します。Enter で加算、Esc で終了します。

```c
#include <tidal_app.h>
#include <stdio.h>

static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    char line[64];
    int n = snprintf(line, sizeof line, "Count %u    Enter +1    Esc quit", *(unsigned *)model);
    tidal_clear(ctx, 0x0b0e18);
    return n >= 0 && (size_t)n < sizeof line &&
           tidal_label(ctx, &screen, line, (uint32_t)n, TIDAL_CENTER, NULL);
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    if (step != TIDAL_EVENT || e->kind != TIDAL_KEY) return TIDAL_IGNORE;
    if (e->key.code == TIDAL_KEY_ESCAPE) return TIDAL_QUIT;
    if (e->key.code != TIDAL_KEY_ENTER) return TIDAL_IGNORE;
    ++*(unsigned *)model;
    return TIDAL_REDRAW;
}

static const tidal_program app = {
    .draw = draw, .update = update,
    .flags = TIDAL_STANDALONE | TIDAL_FOCUSED_INPUT
};

#ifndef TIDAL_NO_MAIN
int main(void) {
    unsigned count = 0;
    const char *error = tidal_run(&app, &count);
    if (error) fprintf(stderr, "%s\n", error);
    return error != NULL;
}
#endif
```

`tidal_run` は呼び出し元のスレッドで両方の関数を順番に呼びます。モデルと部品のハンドルはアプリが管理し、端末セッションと描画面はランナーが管理します。

- **描画**　`draw` には借用中の描画面とセル単位の矩形が渡ります。古い文字を消すために最初にクリアし、画面全体を描いて成功時は 0 以外を返します。レンダラーが変更したセルだけを送ります。リサイズ、表示、破棄はランナーに任せます。
- **更新**　`update` は `TIDAL_IGNORE`、`TIDAL_REDRAW`、`TIDAL_QUIT`、`TIDAL_FAIL` のいずれかを返します。次の描画までに複数の更新が届くことがあります。キューでは次のキーを処理する前に、表示中のダイアログと内部状態の一致を確認します。
- **終了処理**　Ctrl+C、EOF、終了要求、エラー報告で復元します。コールバックからは通常の手順で戻ります。ランナーをまたぐ `exit`、`longjmp`、C++ 例外は避けます。診断メッセージは `tidal_run` が戻った後に出力します。戻り値は成功時に NULL、失敗時に静的メッセージです。既定ではプロセスのシグナルハンドラーを登録しません。

### カウンターをテストする

同じディレクトリに `test_counter.c` として保存します。Enter を 2 回送ります。1 回目はフォーカスが外れているので、カウントは 1 だけ増えます。画面を 1 行に縮めても同じ結果が見えることを確認します。

```c
#define TIDAL_NO_MAIN
#include "counter.c"
#undef NDEBUG
#include <assert.h>

int main(void) {
    unsigned count = 0;
    tidal_test_screen s;
    assert(tidal_test_init(&s, &app, &count, 48, 3));
    assert(tidal_test_step(&s, 0) && s.drawn);

    /* Enter while blurred, then Enter after focus returns. */
    const char input[] = "\033[O\r\033[I\r";
    assert(tidal_test_feed(&s, input, sizeof input - 1));
    assert(count == 1);
    assert(tidal_test_resize(&s, 36, 1));
    assert(tidal_test_step(&s, 16) && s.drawn);

    uint8_t text[37];
    assert(tidal_snapshot(s.ctx, text, 36) == 36);
    text[36] = 0;
    assert(strstr((const char *)text, "Count 1"));
    assert(tidal_test_feed(&s, "\003", 1) && s.finished && !s.error);
    tidal_test_deinit(&s);
    return 0;
}
```

ソース版のルートで、次のコマンドを実行します。テスト用のファイルが `counter.c` を読み込むため、コンパイルするのは `test_counter.c` だけです。

```sh
cc -std=c11 -Wall -Wextra -Izig-out/include test_counter.c \
  zig-out/lib/libtidal_static.a -o test_counter
./test_counter
```

`tidal_test_step` の引数は前回からの経過ミリ秒です。1 回の呼び出しでタイマー処理と描画はそれぞれ最大 1 回です。描画中は `tidal_frame_info` と `tidal_request_frame` を使えます。`s.drawn` が真でも、同じ画面なら差分は `s.bytes == 0` です。`s.reduced_motion = 1` で動きを抑えた場合も試せます。

画面は RGB で始まります。`tidal_set_mode` で変更できます。画像は文字セルで描きます。`tidal_test_signal` で `TIDAL_WAKE` と `TIDAL_IDLE` を明示的に送ります。実際の端末設定、シグナル、画像転送は [端末のテスト](../tests/c_app.py)で確認します。

## フォアグラウンドで動く CLI

プロセスのシグナルを自分で管理する実行ファイルでは、上のカウンターや [queue.c](../examples/queue.c) のように `.flags = TIDAL_STANDALONE` を指定できます。`tidal_app_open_ex`、`tidal_pick_ex`、`tidal_pick_with_waker` でも使えます。組み込み先がシグナルを扱う場合や、実行中にライブラリをアンロードする場合は指定しないでください。

Linux と macOS では SIGINT、SIGTERM、SIGHUP で終了を要求し、SIGWINCH で再描画します。ハンドラーはフラグだけを更新し、ループに制御が戻ると処理します。これらのシグナルをブロックせず、開いたセッションは必ず閉じてください。閉じると元のハンドラーに戻ります。初回の端末設定を書き込む間も終了要求を受け付けます。約 2 秒間書き込みが進まないと、セッションの開始に失敗します。出力が詰まったときは入力設定の復元を優先するため、画面の一部が残ることがあります。[ジョブ制御](JOB-CONTROL.md)も参照してください。

Windows ではコンソールのシグナル設定を変更しません。どの OS でも、このフラグを使うと貼り付けが途中で止まって 500 ms 以上入力がない場合、Ctrl+C 単独で終了できます。途中の貼り付けは破棄します。

### 別のスレッドから候補選択を中止する

タイムアウトや終了通知をアプリ側で管理する場合は `tidal_pick_with_waker(labels, length, mode, flags, inline_rows, cancel)` を使います。専用の `tidal_waker` を作り、別スレッドで `tidal_waker_notify(cancel)` を呼ぶと、画面が非アクティブのときも通知を受け取って端末を復元します。キャンセルが不要なら NULL を渡すか `tidal_pick_ex` を使います。

戻り値は元の一覧での 1 始まりの番号、中止なら 0、失敗なら `UINT32_MAX` です。通知と選択が重なると、選択が先に完了することがあります。通知側のスレッドと候補選択の両方が終了してから waker を破棄します。シグナルハンドラーから直接呼び出さないでください。

## 入力を部品に渡す

キューではプログラムのフラグに `TIDAL_STANDALONE | TIDAL_FOCUSED_INPUT` を指定しています。端末からフォーカス喪失の通知があると、別の画面を操作中に届いた Tab と Enter で印刷が始まるのを防げます。喪失と復帰のイベントはどちらもコールバックに届くので、押下中の操作を取り消せるように `tidal_focus_event` に渡します。現行の[キューのテスト](../examples/test_queue.c)では、コールバックにフォーカスイベントを直接渡します。別のウィンドウに移動したときは選択中のボタンを記憶し、強調表示を外して Enter を無視します。戻ると同じボタンが再び強調されます。C API を直接ポーリングする場合も[フォーカスの扱い](TERMINAL.md#ignore-input-while-the-terminal-is-unfocused)を参照してください。

データを変更するボタンでは、押したまま外に動かして中止できるようにします。[queue.c](../examples/queue.c) ではダイアログの両方のボタンに `TIDAL_FOCUS_CAPTURE | TIDAL_FOCUS_MODAL` を指定し、`tidal_focus_event` の成功後に `tidal_focus_confirmed(focus) == APPLY` を確認します。修飾キーなしの Enter と Space ではフォーカス中の操作を実行します。マウスではボタン上で押し、同じボタンの見えている部分で離したときに実行します。押したまま外に出てからボタン上に戻すこともできます。

イベントごとに 1 回、次の同期やフォーカス変更、入力の前に確定した ID を調べます。操作の意味が変わる場合は別の ID を使い、処理の直前に対象のレコードを確認します。描画時は `tidal_focus_pressed(focus)` でポインターが上にある押下中の部品を調べます。該当なしはどちらも 0 です。エディターのようにポインターを捕捉する部品もあるため、必ず対象ボタンの ID と比較します。

ボタンの領域が変わったり、押した位置がほかの部品で隠れたりすると、そのクリックは無効になります。端末が小さくダイアログ全体が隠れる場合も、空のモーダルを同期します。元のサイズに戻しても古い操作は復活しません。

`TIDAL_EVENT` のとき、まず `e->kind` を確認して対応するフィールドを読みます。型付きフィールドはホストのバイト順です。イベントポインターの有効期間はコールバック内だけなので、後で必要なら `*e` を値としてコピーします。

| 種類 | フィールド |
| --- | --- |
| `TIDAL_KEY` | `e->key.code`、`TIDAL_KEY_CHAR` の Unicode スカラー値 `e->key.cp`、`e->mods` |
| `TIDAL_MOUSE` | `e->mouse.kind`、`button`、0 始まりの絶対座標 `x` と `y`、`e->mods` |
| `TIDAL_FOCUS` | `e->focused` はフォーカス取得時に 1、喪失時に 0 |
| `TIDAL_PASTE_BEGIN`、`TIDAL_PASTE_END` | 1 回の貼り付けの開始と終了 |
| `TIDAL_PASTE_BYTE` | `e->byte` は 1 バイト。0 や UTF-8 文字の一部の場合もある |

貼り付けたバイト列をショートカットとして解釈したり、そのまま端末に送ったりしないでください。開始から終了までを 1 つのエディタに渡します。`e->words` は `tidal_focus_event`、`tidal_picker_event`、`tidal_textarea_event` に渡す **リトルエンディアン**の 6 ワードです。低レベルのパーサーを使う場合は `tidal_parser_step` が有効なイベントを返したときだけ `tidal_decode_event(words)` を呼びます。

複数の部品を扱うには印刷キューの例を参考にします。

1. `tidal_layout_split` で矩形を計算し、描画と入力領域の登録で同じ座標を使います。毎回の描画時に、変化しない 0 以外の ID を Tab 順に並べて `tidal_focus_sync` を呼び、`tidal_focus_current` で選択中の部品を強調します。重なりは最後に描いた部品が優先され、無効な部品の下にはクリックが届きません。
   ボタンを描くだけでは操作対象になりません。確定操作は名前を表示できる幅があることを確認してから有効にします。[領域を切り詰める手順](CANVAS.ja.md)も参照してください。印刷待ち一覧はダイアログの前に `tidal_restyle` を使い、背後のジョブ名を残したまま暗くします。
   配色は `tidal_theme theme = TIDAL_THEME_HIGH_CONTRAST_LIGHT;` のように初期化します。自分の配色を使うなら [`tidal_theme_from_colors(bg, fg, accent, 1, &theme)`](ACCESSIBILITY.md#start-with-your-own-colors) を呼びます。文字のコントラストを 7 対 1 にできない背景色などを指定すると 0 が返り、元の配色をそのまま使えます。画面を消すときは `theme.bg`、各部品の描画には `&theme` を渡します。
2. 各イベントを `tidal_focus_event` に渡します。`target` が 0 以外なら、`consumed` で他のショートカット処理が抑止されていても元のワード列をその部品に渡します。Tab と Shift+Tab でフォーカスを移動します。独自のドラッグ処理には範囲内に丸めた相対座標 `x,y` と `inside` が便利です。組み込み部品には元の絶対座標を渡します。
3. ダイアログ内の部品に `TIDAL_FOCUS_MODAL` を設定し、開いている間は modal 引数を 1 にします。閉じると元の部品が有効ならフォーカスが戻ります。フォーカス移動後は貼り付けの残りが破棄されます。既に開始を受けた部品が残る場合は、フォーカス喪失と貼り付け終了を直接送って編集を中断します。キューの例は貼り付け中のダイアログ表示を防ぎます。
4. 終了後にハンドルを一度だけ破棄します。選択リストは NUL 終端のラベル列をコピーします。選択値は元のジョブの添字に 1 を足した値で、該当なしなら 0 です。絞り込みで詳細が指すジョブは変わりません。

入力は一度に複数届くことがあります。キューの例はダイアログを開閉した時点で `tidal_focus_invalidate` を呼び、`TIDAL_REDRAW` を返します。次の描画で領域を登録するまで `tidal_focus_event` は宛先を返さず入力を消費します。復元用のフォーカス ID は保持し、押下と貼り付けは取り消します。同じ位置で操作対象だけを入れ替える場合も使えます。OS に残っている入力は次の描画後にも届きます。取り消せない操作は、確定時に対象の ID と版が変わっていないことを確認してください。

開発版で[ダイアログを重ねる場合](DIALOGS.ja.md)は、開いているダイアログの ID をすべて `tidal_focus_sync_path` に渡します。狭い画面で非表示になっても、閉じるまでは同じ ID を使います。[C のテスト](../tests/native_focus.c)で元の画面への復帰と、同じ深さの別画面への切り替えを確認しています。

### 保存ボタンと入力欄をつなぐ

保存ボタンから値を取り出す前に `tidal_field_can_submit(field)` を確認します。空文字は確定可能です。編集が拒否されたままの場合や貼り付けの途中では、Enter と同じく確定できません。リサイズで入力欄が隠れ、ルーターが残りの貼り付けを破棄した場合は、`tidal_field_cancel_paste(field)` で不完全な入力を拒否します。次の編集、`tidal_field_set`、または Escape による元の値の確認で再び確定できます。複数行エディタでは `tidal_textarea_cancel_paste(editor)` が未確定のバイトだけを破棄し、履歴を残します。入力内容そのものの検証はアプリが担当します。

`tidal_button_ex` に `TIDAL_BUTTON_NORMAL`、`TIDAL_BUTTON_FOCUSED`、`TIDAL_BUTTON_PRESSED`、`TIDAL_BUTTON_DISABLED` のいずれかを渡します。押している間は下線が付き、白黒表示や日本語のラベルでも区別できます。`tidal_checkbox` は同じ状態の前にチェックの有無を受け取ります。無効な操作はフォーカス側でも無効にします。`tidal_label_style` は色や文字装飾を指定して、揃えと省略処理を行います。通常のテキストでクリックできる幅を計算するときは `tidal_fitted_width` を使います。残り 2 列に `A海` を描くと、表示されるのは `A` の 1 列です。

ワーカーで値を検証するときは、UI スレッドで入力文字列をコピーし、`tidal_field_revision(field)` の値も控えます。返信を受け取ったら、同じ入力欄がまだ存在し、版が一致し、`tidal_field_can_submit(field)` が真のときだけ結果を反映します。文字列のバイト数が同じでも、代入や編集をすると版が進みます。失敗した編集では版は変わらず、確定できない状態になります。同じ版を何度も検証する場合は、別にリクエスト番号も持ってください。

配色をそろえるには `tidal_field_draw_styled` と `tidal_textarea_draw_styled` に同じ `tidal_system` を渡します。NULL なら Harbor です。状態には `TIDAL_STATE_FOCUSED`、`TIDAL_STATE_DISABLED`、両者の論理和または 0 を指定します。無効状態が優先され、途中の貼り付けを中断します。入力の振り分けはアプリ側で行います。単行の入力欄は領域の先頭行だけを使います。[入力欄の設定](DESIGN.ja.md#タイトルと本文に同じ設定を使う)と [C での比較テスト](../tests/editor_parity/main.c)も参照してください。

## 表示範囲の行を描く

表にはアプリのレコードを使う[データグリッド](DATA-GRID.ja.md)があります。描画のたびに `tidal_grid_begin` を呼び、表示中の見出しとデータを行優先順に 1 つのバイトバッファへ詰めます。返された列範囲から元の列番号を調べます。固定列の後には飛び越した列がある場合があります。末尾を含むオフセット列を `tidal_grid_paint` に渡します。[C テスト](../tests/smoke.c)は `UINT32_MAX` 行の仮想表の最終行まで移動し、4 個のラベルを渡します。

メニューをセルに添える場合や、見えているレコードだけを出力したい場合は、イベントを処理した時点で `tidal_grid_cursor_bounds(grid, &rect)` を呼びます。該当するセルがなければ 0 を返します。[C の例](../tests/grid/main.c)では描画失敗、幅ゼロ、再表示を検証できます。この関数にはこのソースと同じ版のヘッダーとライブラリが必要です。

長文は単語単位なら `TIDAL_WRAP_WORD`、空白を残すなら `TIDAL_WRAP_GLYPH` を使います。`tidal_wrapped_height` と `tidal_wrapped_text` に同じ表示幅と折り返し方法を指定します。後者の開始行は折り返し後の 0 始まりです。短い文で古い表示を置き換える場合は先に領域を消します。戻り値はどちらも行数または `TIDAL_RENDER_ERROR` です。

ヒートマップでは `tidal_color_scale` で RGB の配色を一度だけ作り、各背景色に対して `tidal_color_ink` でコントラストの高い前景色を選びます。`tidal_contrast_ratio` はインデックスカラーで標準の xterm パレットを使います。0 は判定不能です。[色がなくても](ACCESSIBILITY.md)分かるようにラベル、記号、下線を使います。

## ホバーと精密なポインター位置

キャンバスやドラッグできる区切り線には `.mouse = 1` と `.flags = TIDAL_MOUSE_HOVER | TIDAL_MOUSE_PIXELS_AUTO` を設定します。ホバーはボタンを押さない移動も報告します。2 つのフラグは別々にも使えます。以下は 12 列目にある細いハンドルを判定する例です。`TIDAL_EVENT` の場合だけ呼びます。

```c
static int over_handle(const tidal_event *e) {
    if (e->kind != TIDAL_MOUSE || e->mouse.kind != TIDAL_MOUSE_MOVE ||
        e->mouse.button != TIDAL_MOUSE_NONE) return 0;
    double x = tidal_mouse_center_x(e);
    double y = tidal_mouse_center_y(e);
    return x >= 12.25 && x < 12.75 && y >= 2 && y < 8;
}
```

ヘルパーは報告されたピクセルの中心をセル単位で返します。セルのみの端末ではセル (2, 1) は (2.5, 1.5) です。セルの大きさが 8 × 16 ピクセルで、同じセル内のピクセル (17, 24) なら (2.1875, 1.53125) です。どちらも部品の判定用に `e->mouse.x == 2` と `e->mouse.y == 1` を保持します。

- `pixel_x`、`pixel_y`、`cell_w`、`cell_h` を使う前に `e->mouse.cell_w != 0` を調べます。0 始まりの絶対ピクセル座標とセルの寸法です。ピクセル報告がなければ 4 つとも 0 です。画面外でボタンを離すと、セル座標が範囲外でピクセル情報がない場合があります。
- AUTO は正確なセル寸法が得られるローカルの Kitty で問い合わせます。座標の起点が分かっていれば `TIDAL_MOUSE_PIXELS_ZERO` または `TIDAL_MOUSE_PIXELS_ONE` を選択できます。ピクセル用のフラグは 1 つまでです。未対応の端末ではセル単位になり、Windows ではセル単位のホバーに対応します。これらのフラグは画像モードとは独立しています。
- ランナーがピクセル情報をイベントにコピーします。`tidal_decode_event(words)` だけではセル座標しか得られません。自分でループを管理する場合は、マウスイベント直後、次のステップを要求する前に `tidal_app_mouse_pixels` を呼びます。成功時は上記の順でリトルエンディアンの 4 ワードが返ります。

## 一覧とプレビューを画面幅に合わせる

**開発版限定。** [デザインシステム](DESIGN.ja.md#画面幅に合わせる)の既定の分割を、端末を開かずに試します。v2.0.0 のキューでは `tidal_layout_split` を使います。次の例はリポジトリのルートに UTF-8 で `preview.c` として保存してください。

`tidal_system` をゼロで初期化すると、一覧と詳細に Harbor の配色と標準の余白が適用されます。`match_start` と `match_end` には UTF-8 のバイト位置を指定し、終了位置は範囲に含めません。

```c
#include <tidal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int preview(uint32_t width) {
    const tidal_system design = {0};
    const tidal_rect area = {0, 0, width, 1};
    const char label[] = "archive/2026/weekly-print-report/東京/final.pdf";
    const char hit[] = "東京";
    const char *match = strstr(label, hit);
    if (!match) return 0;
    const uint32_t start = (uint32_t)(match - label);
    const tidal_row row = {
        .label = label, .label_len = sizeof label - 1,
        .state = TIDAL_STATE_SELECTED | TIDAL_STATE_FOCUSED,
        .match_start = start, .match_end = start + sizeof hit - 1
    };
    const tidal_heading title = {
        .title = "Ready to print", .title_len = sizeof "Ready to print" - 1,
        .inset = UINT32_MAX
    };
    tidal_workspace panes;
    tidal_row_layout layout;
    tidal_ctx *ui = tidal_create(area.w, area.h);
    if (!ui) return 0;
    int ok = tidal_workspace_split(&area, &design, NULL, &panes) &&
             tidal_workspace_row(ui, &panes.list, &design, &row, &layout) &&
             (!panes.has_detail || tidal_workspace_heading(ui, &panes.detail, &design, &title));
    uint32_t n = ok ? tidal_snapshot(ui, NULL, 0) : 0;
    uint8_t *text = n && n != TIDAL_RENDER_ERROR ? malloc(n) : NULL;
    ok = text && tidal_snapshot(ui, text, n) == n &&
         printf("%s | ", layout.clipped ? "clipped" : "full") >= 0 &&
         fwrite(text, 1, n, stdout) == n && putchar('\n') != EOF;
    free(text);
    tidal_destroy(ui);
    return ok;
}

int main(void) {
    return preview(79) && preview(80) ? 0 : 1;
}
```

Linux または macOS で Zig 0.14.1 と C11 コンパイラを使います。

```sh
zig build native-static -Doptimize=ReleaseSafe
cc -std=c11 -Wall -Wextra -Izig-out/include preview.c zig-out/lib/libtidal_static.a -o preview
./preview
```

79 列ではパス全体が表示されます。80 列では右に「Ready to print」が現れ、一覧の先頭が省略されても検索語の「東京」が残ります。実際のアプリでは描画のたびに画面の矩形を分割し、`has_detail` が真のときだけ `detail` を使います。

描画前に行の寸法を調べるには `tidal_workspace_row` の第 1 引数に `NULL` を渡します。[C の比較テスト](../tests/workspace_parity/main.c)では計測と描画の両方を試し、配色と一致部分を SVG で確認できます。

## フッターに収まらない操作を一覧で見せる

現行のチェックアウトでは、印刷キューの下段に **F1 Help** と **Esc Quit** を残し、24 列では収まらない **Retry failed jobs** を含む 3 件の操作を、同じ配列から[スクロールできる一覧](HINT_BARS.ja.md)に表示できます。`help.c` として保存し、上のビルド手順で `preview` を `help` に置き換えてください。

最初の `tidal_hint_guide` は 2 行の領域を計測するだけです。次の呼び出しで Page Down を 1 回押したときの画面を描きます。

```c
#include <tidal.h>
#include <stdio.h>

int main(void) {
    const tidal_hint keys[] = {
        {.key = "F1", .key_len = 2, .label = "Help", .label_len = 4, .priority = 2},
        {.key = "R", .key_len = 1, .label = "Retry failed jobs", .label_len = 17},
        {.key = "Esc", .key_len = 3, .label = "Quit", .label_len = 4, .priority = 1}
    };
    const tidal_rect bar = {0, 2, 24, 1}, pane = {0, 0, 24, 2};
    tidal_hint_guide_options options = {0};
    tidal_hint_guide_layout page;
    tidal_ctx *ui = tidal_create(24, 3);
    if (!ui) return 1;
    int ok = tidal_hint_bar(ui, &bar, keys, 3, NULL, NULL, NULL, NULL) == 2 &&
             tidal_hint_guide(NULL, &pane, NULL, keys, 3, &options, &page);
    if (ok) {
        options.first = page.page_down;
        ok = tidal_hint_guide(ui, &pane, NULL, keys, 3, &options, &page);
    }
    uint8_t screen[128];
    uint32_t n = ok ? tidal_snapshot(ui, screen, sizeof screen) : 0;
    tidal_destroy(ui);
    return n && n <= sizeof screen && fwrite(screen, 1, n, stdout) == n ? 0 : 1;
}
```

```text
R    Retry failed jobs
Esc  Quit
F1 Help  Esc Quit
```

実際のアプリでは `options` をモデルに保持します。描画の合間に複数のキーが届くため、移動キーを受け取るたびに現在の大きさで計測し、`previous`、`next`、`page_up`、`page_down` のいずれかを `options.first` に代入します。領域がなくなったら位置を保持します。キー名は表示用の文字列なので、F1 や Esc の処理はアプリ側で行います。

ここでは半角英数字と空白だけの 24 列 3 行が収まる固定長バッファーを使いました。任意の文字列では `preview.c` と同じように必要なバイト数を先に調べてください。`tidal_hint` の長さは UTF-8 のバイト数です。

## ANSI ログの検索結果を表示する

一度だけ描く場合は v2.0.0 でも使える `tidal_ansi_line` を呼びます。同じ行を何度も横スクロールする場合は、**現在のソースツリー**で索引を一度作ります。次のコードを UTF-8 で `log.c` に保存し、[プレビューの手順](#一覧とプレビューを画面幅に合わせる)の `preview` を `log` に置き換えて実行します。

色の切り替えをまたいで検索できます。タブで 8 列目（0 始まり）まで進み、`海` は 2 セル使うため、一致範囲は表示列で `[8, 15)` です。開始列をスクロール量に指定し、強調表示には元の範囲を渡します。9 セルのスナップショットは `ERROR海 …` になります。

```c
#include <tidal.h>
#include <stdio.h>

int main(void) {
    const char raw[] = "build\t\x1b[31mER\x1b[0mROR海 queue stalled";
    const char query[] = "error海";
    tidal_ansi_index *line = tidal_ansi_index_create(raw, sizeof raw - 1, 4);
    if (!line) return 1;
    uint32_t hit[2];
    if (tidal_ansi_index_find(line, query, sizeof query - 1, hit) != 1) {
        tidal_ansi_index_destroy(line);
        return 1;
    }
    const uint32_t mark[] = {hit[0], hit[1], 0x101820, 0xffd166, TIDAL_BOLD};
    tidal_ctx *ui = tidal_create(9, 1);
    int ok = ui && tidal_ansi_index_draw(ui, line, 0, 0, 9, 0xffffff, 0, 0,
                                         hit[0], TIDAL_ANSI_FOREGROUND, 1, mark) == 9;
    uint8_t screen[32];
    uint32_t n = ok ? tidal_snapshot(ui, screen, sizeof screen) : 0;
    if (ui) tidal_destroy(ui);
    tidal_ansi_index_destroy(line);
    return n && n <= sizeof screen && fwrite(screen, 1, n, stdout) == n ? 0 : 1;
}
```

大文字と小文字を区別するには `tidal_ansi_index_find_ex(line, query, sizeof query - 1, 0, hit)` を使います。上の例ではログが `ERROR` なので 0 が返ります。大小文字を区別せず最後の一致を探すには第 4 引数に `TIDAL_SEARCH_BACKWARD | TIDAL_SEARCH_IGNORE_CASE` を指定します。戻り値が 1 のときだけ `hit` を読みます。

索引は最初の LF の直前までをコピーします。入力全体の上限は 1 MiB です。画面に表示される文字を対象に、UTF-8 で 512 バイト以内の文字列を検索します。一致しない場合や検索語が空の場合は 0 を返し、`hit` を変更しません。検索・幅の取得・描画の引数が無効な場合は `TIDAL_RENDER_ERROR` を返します。

ビューアでは行が変わるまで索引を保持し、検索語が変わったら再検索します。横移動時はスクロール量だけを変更します。強調表示を外すときは `NULL` を渡します。[C の実行例](../tests/ansi_parity/main.c)ではセルの色を確かめ、長い行の末尾まで移動します。

## Ctrl+C をアプリで処理する

既定では Ctrl+C で終了します。`tidal_program` に `.flags = TIDAL_HANDLE_CTRL_C` を設定すると、キーがイベントコールバックに届くので、エディタのコピーや検索の取り消しに使えます。Esc など別の終了手段を用意します。貼り付け内のバイト列はデータのままです。フラグが変えるのは端末入力だけで、シグナル処理はホスト側が管理します。

## 入力待ち中に処理を実行する

ゼロ初期化したプログラムは入力を待ちます。処理のタイミング、入力、表示は以下で指定します。`TIDAL_EVENT` 以外のステップでは更新コールバックのイベントポインターは NULL です。

| オプション | 動作 |
| --- | --- |
| `.mouse = 1` | マウス入力を有効にします。インライン表示とは併用できません。 |
| `.tick_ms = 250` | 最初の描画前とフォーカス中の一定間隔で `TIDAL_TICK` を受け取ります。 |
| `.waker = signal` | 同期したキューに結果を入れ、ワーカーから `tidal_waker_notify(signal)` を呼びます。`TIDAL_WAKE` でキューから取り出します。複数の通知がまとまることがあります。ワーカー起動前に作成し、ランナーとワーカーが両方終了してから破棄します。 |
| `.poll_ms = 50` | 待機がタイムアウトすると `TIDAL_IDLE` を受け取ります。別のループの処理に使えます。0 なら入力まで待ちます。 |
| `.inline_rows = 4` または `.flags = TIDAL_CONTROLLING_TTY` | Linux と macOS ではプロンプトの下でインライン表示できます。制御端末を使うと、Windows の接続済みコンソールを含め、標準入出力をパイプ用に確保できます。 |
| `.images = TIDAL_IMAGES_AUTO` | 描画前に画像表示を準備します。毎回 `tidal_draw_rgb` を呼びます。既定はセル表示です。Kitty を強制する場合は全画面で標準の端末入出力が必要です。 |

別のループがスレッドを管理している場合は、`tidal_app_open_ex`、`tidal_app_poll`、`tidal_app_present`、`tidal_app_close` を直接使います。`tidal_app_poll` のタイムアウトに 0 を指定すると待機せずに確認できます。

### 別スレッドやシグナルから終了を通知する

自前で `tidal_app_poll` を回す場合は、ワーカーから `tidal_app_request_stop(app)`、次に `tidal_waker_notify(wake)` を呼びます。停止要求は取り消せません。UI スレッドで `TIDAL_DONE` を確認し、停止を要求する全スレッドが終了してから `tidal_app_close` を呼びます。Linux と macOS の専用端末記述子では出力待ちにも割り込めます。入力設定が戻っても画面の復元命令が送れなければ終了処理が失敗することがあります。

Linux と macOS でシグナルを自分で管理する場合、専用の非ブロッキングパイプの読み取り側を用意し、UI スレッドで `tidal_app_watch_signals(app, fd, (1u << SIGTERM) | (1u << SIGHUP))` を呼べます。`fd` は 3 以上で、失敗時の戻り値は 0 です。ホストがシグナル番号を 1 バイトずつ書き込むと、入力待ちと出力待ちでそれを消費し、マスクに合うと終了します。`tidal_app_watch_signals(app, -1, 0)` またはセッション終了までパイプを開いたままにします。両端はホストが閉じます。シグナルハンドラ内で Tidal の関数を呼ばないでください。

## ソースツリーでのテスト

```sh
zig build native native-static -Doptimize=ReleaseSafe
sdk=zig-out
python3 tests/c_app.py --prefix "$sdk"
python3 tests/c_app.py --prefix "$sdk" --static
```

[C クライアントテスト](../tests/c_app.py)は選択した SDK にリンクし、Linux または macOS の疑似端末でスナップショット、マウスとキー入力、リサイズ、Unicode の貼り付け、コールバックの失敗、端末の復元を確認します。
