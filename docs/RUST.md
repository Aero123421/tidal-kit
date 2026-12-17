# Rust バインディング

[GitHub の v2.1.0 リリース](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0)の `tidal-kit` は Rust 1.74 以降、Cargo、対象環境のリンカー、同じ版の `libtidal` を使います。`run` で対話アプリを起動し、`pick` で候補を検索できます。独自のイベントループには `Tidal` と `Parser` を個別に組み込めます。

Rust 単体のアーカイブを使う場合は [既存の CLI に追加する](#既存の-cli-に追加する) に進んでください。以下の Projects は完全版 SDK のサンプルです。

このチェックアウトでは、[画面幅に合わせて詳細や操作名を表示する例](#画面が狭くても再試行と終了を残す)も試せます。これは v2.0.0 より後に追加した機能です。

## 静的リンクで最初の画面を作る

完全版 SDK の ZIP には Linux x86-64、Linux ARM64、macOS 13 以降の ARM64、Windows x64 MSVC 用の静的ライブラリが入っています。展開先のルートで次を実行します。ソースから試すときは先に Zig 0.14.1 で `zig build native-static -Doptimize=ReleaseSafe` を実行します。別の SDK 用に `TIDAL_LIB_DIR` を設定していたら解除します。Linux ARM64 版、macOS 版、Windows 版はプレビューです。

```sh
cargo run --manifest-path bindings/rust/Cargo.toml --locked --offline --features static --example projects
cargo test --manifest-path bindings/rust/Cargo.toml --locked --offline --features static
```

[Projects](../bindings/rust/examples/projects.rs) は `Picker` を左に、選択中の説明を `markdown` で右に描きます。小さい画面では `columns` を `rows` に切り替えます。`Theme::HIGH_CONTRAST_LIGHT` と `Theme::HIGH_CONTRAST_DARK` も選べます。`--example projects -- --snapshot` なら対話端末が不要です。

一覧で文字を入力して候補を絞り、↑↓ で移動します。Enter で確定すると、端末を復元してから選択した項目を標準出力に書き出します。**Review** が表示されているときは、クリックまたは Tab → Enter で確認画面を開けます。Tab で **Print** と **Cancel** を切り替え、Enter で実行します。Esc で閉じると、表示できる場合は **Review** にフォーカスが戻ります。画面を縮めて **Review** が隠れた場合は Enter を押しても確定しません。画面を広げるか、Tab で検索欄に移動してください。

複数の部品を扱う場合は `FocusRouter` をアプリに保持します。描画ごとに各部品の固定 ID と描画範囲を `FocusRegion` にまとめて `sync` に渡し、`current()` でフォーカスのある部品を確認します。入力は `route(event)` で振り分けます。`consumed` が真でも `target` の部品には元のイベントを渡し、アプリ全体のショートカットだけを抑止します。[モーダル画面やドラッグの実装例](RUST-COMPONENTS.md#route-input-to-multiple-controls) も参照してください。

確認画面の開閉や書類の入れ替えで操作対象が変わったら、`router.invalidate()` を呼んで再描画を要求します。次の `sync` まで `route` は宛先を返さず入力を消費します。戻る先の ID を保持し、押下や貼り付けは取り消します。ルーター外で扱うショートカットは別に制御してください。

Projects では、**Print** の上でマウスの左ボタンを押すとラベルに下線が付きます。押したままボタンの外に移動すると下線が消え、そのまま離すと出力を取り消せます。ボタンの上に戻ると再び下線が付き、そこで離すと確定します。

`FocusRegion::new(PRINT, area).capture()` で登録し、描画時に `focus.button_state(PRINT)` を `ui.button_state` に渡します。`route(event)` が `Some` を返した直後に、次のイベントや `sync`、`set` より先に `focus.confirmed() == Some(PRINT)` で確定を判定します。修飾キーなしの Enter と Space でも確定でき、この場合は `.capture()` が不要です。マウスを押した時点で実行したい場合は `result.activates(PRINT)` を使います。

[別のクレートから利用](INSTALL-NATIVE.md) · [画面部品の API](RUST-COMPONENTS.md) · [TestScreen で時刻・入力・表示を検査](TEST-SCREEN.md)

### Windows x64 のプレビュー

Rust の `x86_64-pc-windows-msvc` ツールチェーン、Visual Studio の C++ ビルドツール、Windows SDK を用意し、PowerShell で上記の Cargo コマンドを実行します。`static` を指定すると、完全版 SDK の `dist/windows-x64/lib/tidal_static.lib` をリンクします。`pixels` も指定すると同じアーカイブの画像用オブジェクトを利用できます。実行時に Tidal の DLL は不要です。Windows のシステムライブラリと C ランタイムは使用します。

両ライブラリをまとめて試すには `bindings/rust` で `cargo test --locked --offline --features static,pixels --all-targets` を実行します。Rust 1.74 でクロスビルドし、Wine 上で画面の描画とコンソール操作の一部を確認しました。[Windows Server 2025 の CI](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437/job/151761530516) で MSVC による静的・共有リンクとひな形の起動も確認しました。デスクトップ端末上の IME は未確認です。

## 新しいアプリを作る

静的リンク用のひな形を使います。Python 3.9 以降で [環境を確認](DOCTOR.ja.md) し、SDK のルートから未作成のディレクトリを指定します。ソースからビルドした場合は、配布版の `dist/` を参照しないように次の Python コマンド両方に `--prefix zig-out` を追加してください。

```sh
unset TIDAL_LIB_DIR
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust my-rust-app --template projects
cd my-rust-app
cargo test --offline
cargo run --offline -- --snapshot
```

ひな形の `Cargo.toml` では `static` が有効です。`src/main.rs` を編集し、`cargo run --offline` で対話画面を開きます。生成された `sdk/` には対象機種の静的ライブラリとライセンスが入っているので、アプリと一緒に管理します。[親のワークスペース内で試す](STARTERS.ja.md#親のワークスペース内で試す)場合は、親の `members` と、生成先の `[workspace]` の有無を確認してください。

| テンプレート | 試せる操作 |
| --- | --- |
| [counter](../bindings/rust/examples/counter.rs)（既定） | Enter またはクリックで加算し、Esc で終了。 |
| [projects](../bindings/rust/examples/projects.rs) | 候補の絞り込みと確認画面でのフォーカス移動。 |
| [jobs](../bindings/rust/examples/jobs.rs) | 10 万行の一覧から ID を選択。`--tsv` で [手元のデータ](JOBS.md) も使えます。 |
| [compose](../bindings/rust/examples/compose.rs) | Enter で改行、Ctrl+S で標準出力へ。`--wrap=word` または `--wrap=glyph` で[折り返し](TEXTAREA.md#grow-a-draft-as-you-type)を試せます。 |

4 種類とも `--snapshot` で端末を開かずに表示を確認できます。

## 既存の CLI に追加する

アプリの `Cargo.toml` があるディレクトリで、[どちらか一方の方法](INSTALL-NATIVE.md#choose-a-package) で `third_party/tidal` を新規作成します。

**Rust 単体のアーカイブを使う場合** は Python、Zig、完全版 SDK が不要です。Linux x86-64 ではアーカイブと信頼できるチェックサムファイルをアプリのルートに置き、次を実行します。

```sh
file=tidal-kit-rust-2.1.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

ARM64 では機種に合わせてファイル名の `linux-x64` を `linux-arm64` または `macos-arm64` に変更します。macOS では `sha256sum -c` の代わりに `shasum -a 256 -c` を使います。

**完全版 SDK から生成する場合** は Python 3.9 以降を用意します。SDK をアプリと同じ親ディレクトリの `tidal-kit` に置きます。

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py rust third_party/tidal --library
```

生成ツールは `dist` の対象機種を優先します。ローカルビルドを指定するには上のコマンドに `--prefix ../tidal-kit/zig-out` を追加します。

**どちらの場合も** アプリの `Cargo.toml` の `[dependencies]` に次の行を追加します。

```toml
tidal-kit = { path = "third_party/tidal" }
```

同梱の `tidal-target.txt` により自動で静的リンクされます。既存の `features = ["static"]` は残しても構いません。`third_party/tidal` はディレクトリごと保存してください。ほかの依存関係も手元にあれば、アプリのルートで次を実行できます。

```sh
unset TIDAL_LIB_DIR
cargo build --offline
cargo doc --offline
```

API の説明は `target/doc/tidal_kit/index.html` で読めます。Rust では `tidal_kit` として参照します。新しいアプリなら下の「候補を選ぶ」のコードを `src/main.rs` に保存し、`cargo run --offline` で試せます。

CLI を配布する場合は、対象機種ごとに静的リンクした実行ファイルを用意するか、`Cargo.lock` と生成した依存先を含めてソース一式を配布します。対応する機種なら、アプリのルートで `cargo install --path . --locked` を実行できます。ライセンスと NOTICE、ピクセル描画を使う場合は Inter のライセンスも同梱してください。

このローカル依存はパス指定でのビルド用です。バージョンのないパス依存は `cargo package` でエラーになります。バージョンを追記しても公開時にパス指定が取り除かれるため、レジストリに対応するクレートが必要です。

依存先だけを梱包するには、ほかの Cargo ワークスペースの外に `--library` で依存先を生成し、対象機種でそのディレクトリから `cargo package --offline` を実行します。静的ライブラリと `tidal-target.txt` も入ります。完全版 SDK の `bindings/rust` ディレクトリ単体にはこれらのファイルがありません。

完全版 SDK の `bindings/rust` を直接参照する場合は共有リンクが既定です。静的リンクにするには、上の依存関係の代わりに次の行を使います。

```toml
tidal-kit = { path = "../tidal-kit/bindings/rust", features = ["static"] }
```

## 共有ライブラリでのビルドとテスト

`undefined symbol: tidal_hint_guide` と表示された場合は、実行時に OS が選んだライブラリを確認し、リンク時と同じビルドを読み込むようにします。古いライブラリも ABI 1 と表示されますが、この関数を含まない場合があります。

Linux x86-64 用の配布バイナリを使う場合は SDK のルートで実行します。

```sh
export TIDAL_LIB_DIR="$PWD/dist/linux-x64/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cargo test --manifest-path bindings/rust/Cargo.toml --offline --locked
cargo run --manifest-path bindings/rust/Cargo.toml --offline --locked --example counter
cargo run --manifest-path bindings/rust/Cargo.toml --offline --locked --example pick
cargo run --manifest-path bindings/rust/Cargo.toml --offline --locked --example frame > frame.ansi
```

ソースから試す場合は先に `zig build native -Doptimize=ReleaseSafe` を実行し、上記の `TIDAL_LIB_DIR` を `$PWD/zig-out/lib` に変更します。macOS では実行時に `DYLD_LIBRARY_PATH` を使用し、Windows MSVC ではリンク時に `tidal.lib` を使い、実行ファイルと同じ場所に `tidal.dll` を置きます。`pixels` も指定した場合は `tidal_pixels.lib` と `tidal_pixels.dll` も必要です。Linux x86-64 では Rust 1.74.0 と 1.85.1 で検証しています。

`TIDAL_LIB_DIR` はビルド時のリンク先を指定します。実行時の共有ライブラリ解決は OS が担当します。配布物にはアプリに対応する共有ライブラリを同梱し、信頼できるパスから読み込んでください。`tidal_app_*`、`tidal_waker_*`、`tidal_palette_*`、`tidal_focus_*`、`tidal_split_*`、`tidal_measure_image`、`tidal_diff_*`、`tidal_pick_ex` を含む、この SDK と同じ版の ABI 1 ライブラリが必要です。

共有リンクでは、アプリ側の `Cargo.toml` から SDK を直接参照し、`static` を外します。

```toml
[dependencies]
tidal-kit = { path = "../tidal-kit/bindings/rust" }
```

## クロスコンパイル時のライブラリ選択

`TIDAL_LIB_DIR` を指定すると、常にそのディレクトリを使います。未指定の場合、SDK の `bindings/rust` は Cargo の `HOST` と `TARGET` が一致するときだけ `zig-out/lib` を優先します。クロスコンパイル時、またはローカルビルドがない場合は、ターゲットに対応する `dist/<機種>/lib` を探します。

例として、Linux x86-64 で Linux ARM64 向けの Rust 標準ライブラリとクロスリンカーを設定済みなら、配布 ZIP のルートで次を実行します。`dist/linux-arm64/lib` が選ばれます。独自にビルドした ARM64 ライブラリを使う場合は、その格納先の絶対パスを `TIDAL_LIB_DIR` に指定してください。

```sh
unset TIDAL_LIB_DIR
cargo build --manifest-path bindings/rust/Cargo.toml --locked --offline --features static --target aarch64-unknown-linux-gnu --example jobs
```

`tools/new.py rust` で生成したアプリや依存クレートには、指定した 1 機種分のライブラリが入ります。単体アーカイブや `--library` で生成したクレートでは、機種を記録した `tidal-target.txt` をアーカイブと一緒に管理してください。別の機種に切り替える場合は、たとえば `--target linux-arm64` を付けて新しいディレクトリに生成し、依存先を変更します。

## 候補を選ぶ

[この例](../bindings/rust/examples/pick.rs) をアプリの `src/main.rs` に置くと、入力で候補を絞り込み、上下キーで移動し、Enter で確定できます。

```rust
fn main() -> tidal_kit::Result<()> {
    let labels = ["開発", "検証", "本番"];
    if let Some(i) = tidal_kit::pick_standalone(&labels, tidal_kit::TerminalOptions::default())? {
        println!("{}", labels[i]);
    }
    Ok(())
}
```

`pick` は `Result<Option<usize>>` を返します。確定時の `Ok(Some(i))` の `i` は元の配列の 0 始まりの位置です。Esc、Ctrl+C、入力終了では `Ok(None)` です。1〜16,384 件、各項目の区切り 1 バイトを含めて合計 1 MiB までで、項目内の NUL は使えません。検索語は UTF-8 で 4,096 バイトまでです。画面に埋め込む `Picker` の検索語は 1,024 バイトまでです。

### 検索で隠れたチェックを見直す

このチェックアウトのクレートとネイティブライブラリを組み合わせてください。配布版 v2.0.0 では使えません。[choose](../bindings/rust/examples/choose.rs) の `--multi` では、Tab で 1 件選び、別の項目を検索してから F3 を押すと、検索で隠れた項目も入力順に並びます。F2 でチェックを外し、同じ行でもう一度押すと戻せます。全件を外すと Enter は確定しません。

画面に埋め込む場合は、初期化時に `MultiPicker` の `picker.set_review_enabled(true)?` を呼ぶと F3 が有効になります。`picker.reviewing()` が真の間は Esc をアプリの終了処理より先に `picker.handle(event)` へ渡します。Esc または F3 で変更を保ったまま元の検索に戻ります。`MultiPickResult::Changed` で再描画してください。画面を切り替えた直後は、再描画まで Enter とクリックが無効です。見直し中の `count()` は開いた時点の行数です。出力件数は `picker.checked()?.len()` で確認できます。

### 追加される項目を絞り込む

候補が増える一覧には、1 行入力の `Field`、検索用の `FilterIndex`、表示範囲を管理する `VirtualList` を組み合わせます。[ジョブ検索の例](../bindings/rust/README.md#filter-a-growing-list) で `café` と入力すると `CAFÉ` を含む項目が表示されます。下矢印で選択してから F5 を押すと、選択を保ったまま 1 万件を追加できます。

貼り付けは全体を `field.handle(event)?` に渡します。改行やタブを含むと入力全体が拒否され、直前の値を保ちます。`FieldResult::Rejected` では警告を表示し、`Submitted` のときだけ選択を確定します。`Edited` で検索をやり直します。`find` が返す範囲は元のラベルの UTF-8 バイト位置です。[検索と選択の維持](RUST-COMPONENTS.md#filter-incoming-records) も参照してください。

### 表のセルを選択する

複数列の表には [`DataGrid`](../bindings/rust/README.md#navigate-a-data-grid) を使います。データと表示順はアプリ側で管理します。`draw` が要求するのは画面に見えるセルだけです。固定列が収まらないときは選択中のセルを優先します。矢印キーで移動し、Shift を押しながら範囲を広げます。列幅は Alt と左右の矢印キー、または見出しの境界をドラッグして変更できます。

Enter に対応する `GridEffect::Activate` の行番号は表示順で 0 から始まります。`s` または見出しのクリックで `GridEffect::Sort(sort)` を受け取ったら、アプリ側で並べ替えます。件数が変わらなくても `grid.set_rows(order.len())?` を呼び、`grid.set_sort(Some(sort))?` で見出しの矢印を更新します。選択を保つには元のレコードの ID から新しい行番号を調べ、`select(row, column, false)` で選択して再描画します。

### 表示中のセルから確認画面を開く

**開発版限定。** `grid.handle(event)?` の結果を次の関数に渡します。`Some((row, anchor))` なら表示順の `row` からレコードの ID を取得し、`anchor` をポップアップの基準にできます。

```rust
use tidal_kit::{DataGrid, GridEffect, Rect};

fn review_target(grid: &DataGrid, effect: GridEffect) -> Option<(usize, Rect)> {
    let GridEffect::Activate { row, .. } = effect else { return None };
    Some((row, grid.cursor_bounds()?))
}
```

初回描画前でもキーで移動・確定できます。描画済みの行を `set_rows` で差し替えると、別のセルへキーで移動するか再描画に成功するまで Enter は確定しません。描画を始めた後は、失敗した場合や表が隠れた場合も、選択セルを表示できる描画が成功するまで確定を保留します。

`cursor_bounds()` は最後に確定したレイアウト内で現在のセルが占める絶対座標の矩形を返します。範囲外や無効なレイアウトでは `None` です。リサイズ後は再描画してください。端末への出力完了や他の部品との重なりは判定しません。

## 対話アプリを書く

[カウンター](../bindings/rust/examples/counter.rs) は `App` を実装し、`run_standalone` で起動します。既存のアプリに組み込む場合は `run(&mut model, Options::default())?` を使えます。

- `event` は `Event` を受けて `Action::Ignore`、`Redraw`、`Quit` のいずれかを返します。クリックも使うには `Options { mouse: true, ..Options::default() }` を渡します。
- ボタンを押さずにポインターを動かしたときも追跡するには、マウスを有効にして `App::mouse_options` から `MouseOptions { hover: true, pixels: MousePixelMode::Auto }` を返します。`App::mouse_event` 内の `event.mouse_position(pixels)` はセル単位の小数座標を返します。端末からピクセル位置を取得できないときはセルの中心です。[潮位グラフで試す](../bindings/rust/README.md#track-hover-and-subcell-motion)には `--hover` を指定します。
- `draw` は `&mut Tidal` の `width()` と `height()` に合わせて 1 画面を描きます。`resize`、`render`、`present` はランタイムが担当します。テストでは `Tidal::new(40, 8)?` を `draw` に渡し、`snapshot()?` で確認できます。
- `Options { tick_interval: std::time::Duration::from_millis(100), ..Options::default() }` と `fn tick(&mut self) -> Action` で定期更新できます。初回描画の直前と、フォーカス中の指定間隔ごとに呼ばれます。遅れた回はまとめて 1 回です。0 で無効、正の値はミリ秒単位で切り上げ、上限は `u32::MAX` ミリ秒です。

既定の `run` と `pick` は対話端末の標準入出力を占有します。非空の `NO_COLOR` で単色になります。既定では Ctrl+C で終了します。通常終了・エラー・Rust のアンワインドで端末の復元を試みます。プロセスのシグナルハンドラーは変更しません。強制終了や `panic=abort` では復元を保証できません。

Ctrl+C をアプリで処理するには、`impl App` に `fn quit_on_ctrl_c(&self) -> bool { false }` を追加します。`event` に Ctrl 修飾付きの `Key::Character('c')` が届きます。Esc など別の終了キーを用意してください。`run`、`run_with_waker`、`TestScreen` はこの設定を開始時に一度だけ読み取ります。貼り付け中の `0x03` は引き続き `Event::PasteByte(3)` です。`pick` の動作は変わりません。

### 単独起動する CLI で端末を復元する

フォアグラウンドで動き、プロセスのシグナル管理を引き受けられる場合は `run_standalone(&mut app, options)?`、`run_standalone_with_waker(&mut app, options, &waker)?`、`pick_standalone(&labels, terminal_options)?` を使います。プラグインやシグナルを管理するランタイム内では、既定の `run`、`run_with_waker`、`pick`、`pick_with_options` を使います。

- Linux と macOS では SIGINT、SIGTERM、SIGHUP で終了を要求し、端末の復元後に通常どおり呼び出し元へ戻ります。選択の中断は `Ok(None)` です。SIGWINCH で再描画し、SIGTSTP と SIGCONT が既定の動作なら一時停止とフォアグラウンド復帰にも対応します。終了時に元のシグナルハンドラーを復元します。プロセスの終了までネイティブライブラリを読み込んだ状態にしてください。
- Windows ではシグナルハンドラーを変更しません。
- どの環境でも、貼り付けの終了通知が届かず 500 ミリ秒以上入力が途絶えたとき、Ctrl+C を単独で押すと終了できます。`quit_on_ctrl_c` が偽でも有効です。通常の貼り付けに含まれる Ctrl+C はデータとして扱います。

標準入力から候補を読み、結果だけを標準出力に書く場合は、[choose](../bindings/rust/examples/choose.rs) のように `pick_standalone` と `TerminalOptions { controlling_tty: true, inline_rows: 0 }` を使います。Linux と macOS では `/dev/tty`、Windows では接続中のコンソールに全画面表示します。[PowerShell の実行例](../bindings/rust/README.md#windows-x64-preview) も参照してください。Linux と macOS では `inline_rows: 6` などで高さを制限できます。インライン表示ではマウスを無効にします。

### ペインの境界を動かす

アプリに `Split::default()` を保持し、描画ごとに `split.layout(ui.area(), options)?` で左右の領域と境界線を求めます。`Axis::Rows` なら上下に分割します。両方の最小サイズと境界線が収まらないときは、`SplitOptions` の `narrow` で残す側を選べます。画面を広げると以前の比率に戻ります。

入力は `split.handle(event, focused)` に渡します。境界線にフォーカスがあるときは矢印キーで 1 セル、Shift と同時に押すと 5 セル動きます。ドラッグ中の Esc は取り消し、Enter は初期値へのリセットです。[実行できる例](../bindings/rust/README.md#resize-two-panes) と [フォーカスとの組み合わせ](RUST-COMPONENTS.md#resize-a-pair-of-panes) を参照してください。

### ボタンのそばにメニューを表示する

描画のたびに現在のレイアウトからボタンの矩形を求め、`place_popup(ui.area(), anchor, PopupOptions::new(14, 1))?` に渡します。既定では下側を優先し、上側により広く表示できる場合は上に移ります。ボタンが範囲外にある場合や空きがない場合は `None` です。[リサイズとフォーカス復帰の例](../bindings/rust/README.md#anchor-a-popup-to-a-button) を参照してください。

配置の計算と開閉処理は別です。モーダル表示中はメニューの操作対象に `.modal()` を付け、`sync` の最後の引数を `true` にします。`focus.hit(x, y)` はフォーカスを変えずにセル上の対象を調べます。Esc やメニューの外側のクリックで閉じるときは、その入力を背後の画面に渡さず、次の描画でモーダルの登録を外して `false` で同期します。

### 入力と描画を組み合わせる

- [バックグラウンド処理](../bindings/rust/examples/worker.rs) では `run_standalone_with_waker` を使います。結果をチャネルに送ってから `Waker::notify` を呼びます。フォーカスが外れていても `App::wake` が呼ばれます。複数の通知がまとまるため、受信待ちの結果をまとめて処理します。[Rust の実装例](../bindings/rust/README.md#wake-an-idle-screen-from-a-worker) も参照してください。
- [既存のイベントループ](../bindings/rust/README.md#drive-the-terminal-from-your-own-loop) に組み込む場合、`session.stop_handle()` の戻り値をワーカーに渡すと、別スレッドから `stop.request_stop()` で終了を要求できます。端末を所有するスレッドは `SessionStep::Done` までループを続けるか、`session.close()?` を呼びます。終了後に同じハンドルを使っても新しいセッションには影響しません。
- [コマンド検索](COMMANDS.md) では `CommandPalette::handle` が `CommandResult::Chosen(i)` を返したときだけ実行します。`Disabled(i)` では理由を表示します。どちらの添字も絞り込み前の配列を 0 から数えます。
- [差分表示](DIFF.ja.md) の `DiffView::handle` は `Result<bool>` を返します。`Ok(true)` で再描画し、描画後に `info()?` で実際のレイアウトと選択位置を確認します。
- [TestScreen](TEST-SCREEN.md) の `step` は `Result<Option<usize>>` を返します。`Ok(None)` は待機中または終了、`Ok(Some(0))` は描画した結果の差分が 0 バイトだったことを示します。

### 選択した差分行にコメントを付ける

このチェックアウトのクレートとネイティブライブラリが必要です。配布版 v2.0.0 にはありません。左右分割でも `view.info()?.selected.and_then(|i| view.row(i))` で[選択行を取得](../bindings/rust/README.md#attach-a-comment-to-a-diff-row)できます。選択なし・範囲外なら `None` です。コメントと一緒に対象パッチと 0 始まりの `row.index` を記録すると、後で `view.select_row(index)` でその行に戻れます。

追加行・共通行には `row.new_line`、削除行には `row.old_line` を使います。行番号は 1 始まりで、見出しと注記は両方とも `None` です。`row.path` はパッチ上の表示名です。`row.text` とともに借用しているため、ビューの変更後も使う場合は `to_owned()` でコピーします。どちらも NUL や制御文字を含められるので、端末へ直接出力する前にエスケープしてください。

## 画像を表示領域に合わせる

`App::draw` 内で描画直前に `ui.measure_image(area)` を呼ぶと、画面に収まる部分の寸法が返ります。表示領域が空なら `None` です。計測には `pixels` 機能は不要です。

`width` と `height` は出力先のピクセル数です。画像の生成には `raster_width` と `raster_height` を使います。各辺 4,096 ピクセル、全体で 1,048,576 ピクセル以内に収まり、セル表示では 1 セルあたり最大 4 × 8 点です。[潮位グラフ](../bindings/rust/examples/pixels.rs) は画像サイズが変わったときだけ `PixelSurface` をリサイズし、`ImageFit::Stretch` で表示します。[表示方式と寸法](../bindings/rust/README.md#size-a-generated-chart) も参照してください。

`App::image_protocol` で `ImageProtocol::Auto` を返すと、対応端末で 8 枚まで高解像度の画像を表示できます。毎回 `App::draw` で画像を描き、表示はアプリのループに任せます。`ui.snapshot()` や [`ui.snapshot_svg(SvgOptions::default())?`](SNAPSHOTS.ja.md) では転送待ちの画像をセルで記録し、端末への画像転送は保たれます。`ui.render()` ではそのフレームのセル表示が確定します。

画像の後にメニューを描きます。転送画像の幅と高さがそれぞれ表示領域の列数と行数で割り切れ、見える部分を 16 個以内の矩形に分けられれば、[高解像度表示](PANES.md)を維持できます。条件を満たさない部分表示にはセルを使います。メニューだけが動くときは、キャッシュした RGB タイルを再送せずに配置を更新できます。

### ベクターパスを繰り返し描く

`pixels` 機能を有効にすると、[マーカーの例](../bindings/rust/README.md#reuse-a-vector-path) のように `VectorPath::new(&commands)?` で作った形を複数の位置や画像で使い回せます。各輪郭は `PathCommand::move_to` で始めます。塗りつぶしでは輪郭が自動的に閉じます。線を閉じるには `PathCommand::close()` を指定します。

`Transform::IDENTITY.scale(2., 2.).translate(8., 4.)` は拡大してから移動します。線幅は拡大後の画像のピクセル単位です。`contains` と `contains_stroke` には描画時と同じ変換と画像上の座標を渡します。クリップ範囲や透明度は判定に含まれません。

## 画面を描く

```rust
use tidal_kit::{Attrs, Rect, Style, Tidal};

fn main() -> Result<(), tidal_kit::Error> {
    let mut ui = Tidal::new(48, 6)?;
    let style = Style::new(0x74edbc, 0x0b0e18);
    ui.panel(Rect::new(0, 0, 48, 6), style);
    ui.text(2, 1, "同期中", style.with(Attrs::BOLD))?;
    ui.progress(2, 3, 44, 0.72, style);

    let grid = ui.snapshot()?;
    assert!(grid.contains("同期中"));
    let cell = ui.cell_at(2, 1).unwrap();
    assert_eq!((cell.text(), cell.width), ("同", 2));
    assert!(cell.style.attrs.contains(Attrs::BOLD));
    let frame = ui.render()?.to_owned();
    assert!(!frame.is_empty());
    assert!(ui.render()?.is_empty());
    Ok(())
}
```

- 座標は左上が (0, 0) でセル単位です。line のみ点字の横 2 × 縦 4 の点が単位です。
- 描画できる大きさは各辺 1～8,192、合計 1,048,576 セル以下です。text の上限は UTF-8 で 1 MiB。戻り値は表示列数です。
- `render()` は差分の比較基準を更新して借用したバイト列を返します。そのまま使えばコピーは不要です。次の描画、リサイズ、破棄をまたぐ場合は例のようにコピーしてください。送信を取りやめた場合は `invalidate()` を呼びます。
- `present(&mut output)` は std::io::Write へ直接書き込みます。書き込み失敗時には、次回の全画面再描画を予約します。外側の flush は呼び出し側で行い、失敗したら invalidate してください。
- `Tidal` は単一所有の型です。`Drop` がネイティブ側の描画コンテキストを解放します。別スレッドで画面を管理する場合はそのスレッド内で作成します。

ログなどに含まれる ANSI 装飾を表示するときは [`ansi_line` と `ansi_width`](../bindings/rust/README.md#inspect-styled-log-lines) を使います。端末操作やリンク先 URI は読み飛ばしますが、装飾で文字が見えなくなる場合があります。外部から受け取るログは `AnsiColors::Plain` を指定し、アプリ側で読みやすい配色を設定してください。

### 長いログで検索位置に横スクロールする

このチェックアウトのバインディングと同じ版のネイティブライブラリを使います。行の読み込み時に `IndexedAnsiLine` を作り、検索語が変わったときだけ `find` を呼びます。次の例は 1 行目に先頭、2 行目に検索位置を表示します。色の指定をまたぐ「東京」も見つかります。

```rust
use tidal_kit::{AnsiColors, IndexedAnsiLine, IndexedAnsiOptions, Tidal};

fn main() -> tidal_kit::Result<()> {
    let line = IndexedAnsiLine::new("ok\t東\x1b[31m京\x1b[0mOK", 4)?;
    let mut ui = Tidal::new(5, 2)?;
    let mut opts = IndexedAnsiOptions {
        colors: AnsiColors::Plain,
        highlight: line.find("東京")?,
        ellipsis: true,
        ..Default::default()
    };
    ui.indexed_ansi_line(0, 0, 5, &line, &opts)?;
    if let Some(hit) = &opts.highlight {
        opts.scroll = hit.start;
        ui.indexed_ansi_line(0, 1, 5, &line, &opts)?;
    }
    assert_eq!(ui.snapshot()?, "ok  …\n東京…");
    Ok(())
}
```

`line.find_with_options("ok", tidal_kit::AnsiFindOptions { backward: true, ..Default::default() })?` は末尾の `OK` に一致します。`case_sensitive: true` も指定すると、先頭の小文字の `ok` に一致します。

入力は改行以降を含めて 1 MiB までです。対象は最初の LF の直前までで、`width()` は横スクロール前の表示幅を返します。検索語は UTF-8 で 512 バイトまでです。空なら一致しません。`find` の範囲は 0 始まりで、末尾を含みません。この例では `4..8` です。`scroll` を変えても同じ範囲で強調できます。`highlight_style` を省略すると基本の前景色と背景色を入れ替えます。

### 数値に色を付けて詳細をスクロールする

[CPU 使用率の例](../bindings/rust/README.md#color-a-reading-and-scroll-its-details) では、描画ループの前に `color_scale(&[0x14233a, 0xfaca62], 101)?` で 0〜100% に対応する配色を作ります。`ink(bg, 0, 0xffffff, ui.mode())` は端末の色モードに合わせて黒と白のうち背景とのコントラストが高い方を選びます。モノクロでは `contrast_ratio` は `None` を返すので、数値も文字で表示します。

`wrapped_height(text, width, None, Wrap::Word)?` は折り返し後の行数を返します。コードの字下げを残す場合は `Wrap::Glyph` を使います。`ui.wrapped_text(area, text, first, wrap, style)?` の `first` は 0 始まりの表示開始行です。文字がない位置は描き替えないので、古い表示は先に消してください。

## 画面が狭くても再試行と終了を残す

**このチェックアウトで使える例です。** v2.0.0 の配布物には、この例のペイン分割とショートカットバーの API は含まれません。Zig 0.14.1 と Python 3.9 以上を使い、リポジトリのルートで実行します。

```sh
zig build native-static -Doptimize=ReleaseSafe
unset TIDAL_LIB_DIR
python3 tools/new.py rust queue-rust --prefix zig-out
cd queue-rust
```

`examples` ディレクトリを作り、次のコードを `examples/queue.rs` に保存して `cargo run --offline --example queue` を実行します。対話画面を開かずに、幅の違う 2 つの表示を比較できます。

```rust
use tidal_kit::{
    DesignState, DesignSystem, Hint, HintBarOptions, Rect, Result, Theme, ThemePreset, Tidal,
    WorkspaceHeading, WorkspaceOptions, WorkspaceRow,
};

fn main() -> Result<()> {
    let theme = Theme::preset(ThemePreset::Harbor)?;
    let sys = DesignSystem { theme: Some(theme), ..Default::default() };
    let mut keys = [Hint::new("R", "Retry"), Hint::new("F1", "Help"), Hint::new("Q", "Quit")];
    keys[0].priority = 2;
    keys[2].priority = 1;
    let options = HintBarOptions { theme, keep_gap: true, ..Default::default() };

    for width in [80, 23] {
        let mut ui = Tidal::new(width, 2)?;
        let panes = sys.split(Rect::new(0, 0, width, 1), WorkspaceOptions::default())?;
        let job = WorkspaceRow {
            label: "Build 42",
            meta: "Failed",
            state: DesignState::SELECTED,
            ..Default::default()
        };
        ui.workspace_row(panes.list, &job, &sys)?;
        if let Some(detail) = panes.detail {
            let reason = WorkspaceHeading { title: "Unit test timeout", ..Default::default() };
            ui.workspace_heading(detail, &reason, &sys)?;
        }

        let bar = ui.hint_bar(Rect::new(0, 1, width, 1), &keys, options)?;
        println!("{width} columns, {} shortcuts\n{}", bar.shown, ui.snapshot()?);
    }
    Ok(())
}
```

80 列では、ビルド 42 が失敗した理由が右側に表示されます。23 列では詳細が消え、一覧に `Failed` が残ります。3 つの操作名とキーで 20 セルを使います。`keep_gap: true` を指定すると操作の間に最低 2 セルずつ必要になるため、優先度の低い Help が消えます。23 を 24 に変えると、一覧のまま Help が戻ります。この例では表示だけを確認し、キー入力は処理しません。

## フッターに収まらない操作もヘルプに表示する

**開発版限定。** [直前の手順](#画面が狭くても再試行と終了を残す)で作成したプロジェクトに `examples/help.rs` として保存し、`cargo run --offline --example help` を実行します。同じ `Hint` の配列から、フッターには Help と Quit を、ヘルプには Retry failed jobs を含む全項目を表示します。

```rust
use tidal_kit::{DesignSystem, Hint, HintBarOptions, HintGuideOptions, Rect, Result, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(24, 3)?;
    let mut keys = [Hint::new("F1", "Help"), Hint::new("R", "Retry failed jobs"), Hint::new("Esc", "Quit")];
    keys[0].priority = 2;
    keys[2].priority = 1;
    let footer = ui.hint_bar(Rect::new(0, 2, 24, 1), &keys, HintBarOptions::default())?;
    assert_eq!(footer.shown, 2);

    let system = DesignSystem::default();
    let area = Rect::new(0, 0, 24, 2);
    let mut options = HintGuideOptions::default();
    let page = ui.hint_guide(area, &keys, options, &system)?;
    println!("{}", ui.snapshot()?);
    options.first = page.page_down;
    ui.hint_guide(area, &keys, options, &system)?;
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

キー入力はアプリ側で処理します。↑ と ↓ では `previous` と `next`、Page Up と Page Down では `page_up` と `page_down` を `options.first` に設定します。画面が一時的に隠れたときの表示位置は 0 になるため、リサイズ時は指定した位置をそのまま保持します。描画前に必要な行数を求めるには `measure_hint_guide(area.w, 0, &keys, options, &system)?.total_rows` を使います。

## 表示内容を文字列で確認する

`Tidal::snapshot(&self) -> Result<String>` は現在のセルを UTF-8 で複製します。行末の空白を残し、行の間にだけ LF を入れます。全角文字は 1 回だけ書き出し、色、ANSI 制御列、画像オーバーレイを含みません。文字列はリサイズ後も、画面を破棄した後も保持できます。

描画中の内容をテストや記録に使うときに呼びます。`render()` の比較基準を変えないため、直後に通常どおり差分を出力できます。画面全体を読み取って文字列を確保する処理です。メモリの確保に失敗した場合は `Error::Allocation`、ネイティブ側の長さや UTF-8 が不正な場合は `Error::Render` を返します。

[画面テスト](RUST-COMPONENTS.md#test-a-selection-in-your-own-app)で選択表示やカーソルの移動を確認するには、`TestScreen::step` の後に `cell_at(x, y)` と `text_cursor()` を呼びます。セルからは出力モードに変換する前の RGB と装飾を取得できます。単色表示での差分を調べるときは `screen.set_mode(Mode::Mono)?` を指定し、`step` の代わりに `step_bytes` を使います。

## 一括描画

`Batch::new()` でコマンドを蓄積し、`ui.submit(&batch)?` でまとめて描きます。fill、text、line、progress に対応し、文字列は追加時にコピーします。submit 後も再利用でき、clear は確保済みの領域を保持します。上限は 16,384 命令、文字列の合計 1 MiB です。共有ライブラリは実行前に全体の処理量も検査し、上限を超えた場合は何も描かず BatchRejected を返します。

[実行例](../bindings/rust/examples/frame.rs) と [テスト](../bindings/rust/tests/native.rs) に直接描画と一括描画の比較、入出力の失敗時の扱いを掲載しています。

## 入力のデコード

```rust
use tidal_kit::{Event, Key, Parser};

fn main() -> Result<(), tidal_kit::Error> {
    let mut parser = Parser::new()?;
    let mut on_event = |event| {
        if let Event::Key { key: Key::Escape, .. } = event {
            // アプリの状態を変更する
        }
    };
    parser.feed(b"\x1b", &mut on_event);
    // 最後のバイトから約 35 ms たっても続きが届かない場合
    parser.timeout(&mut on_event);
    Ok(())
}
```

入力は任意の長さに分割できます。キー、マウス、フォーカスと貼り付けのイベントを受け取れます。PasteByte は未検証の生バイトです。キー操作として扱わず、アプリで上限を設定して PasteEnd まで受け取り、UTF-8 の確認後に描画 API に渡してください。ストリームの切断時は reset で未完の入力を破棄します。
