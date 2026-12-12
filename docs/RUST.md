# Rust バインディング

`bindings/rust` は、同梱の Zig 製共有ライブラリを Rust から利用するためのオプションです。Rust 標準ライブラリだけでビルドできます。端末の raw モード切り替え、サイズ取得、イベントループ、終了処理はホスト側で行います。

## ビルドとテスト

Linux x86-64 用の配布バイナリを使う場合はプロジェクト直下で実行します。

```sh
export TIDAL_LIB_DIR="$PWD/dist/linux-x64/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cargo test --manifest-path bindings/rust/Cargo.toml --offline --locked
cargo run --manifest-path bindings/rust/Cargo.toml --offline --locked --example frame > frame.ansi
```

ソースから試す場合は先に `zig build native -Doptimize=ReleaseSafe` を実行し、上記の TIDAL_LIB_DIR を `$PWD/zig-out/lib` に変更します。macOS では実行時に DYLD_LIBRARY_PATH を使用し、Windows MSVC ではリンク用の tidal.lib と実行時の tidal.dll を用意します。Rust 側の検証環境は Linux x86-64、Rust 1.85.1 です。

`TIDAL_LIB_DIR` はビルド時のリンク先です。省略すると、プロジェクト内の zig-out/lib の後に対応機種の dist を探します。実行時の共有ライブラリ解決は OS が担当します。配布物にはアプリに対応する共有ライブラリを同梱し、信頼できるパスから読み込んでください。この版では ABI 1 の追加関数 `tidal_batch`、`tidal_set_mode`、`tidal_snapshot` を利用します。1.2.0 の共有ライブラリか、これらの関数を含む互換版を使ってください。

アプリ側の Cargo.toml からは相対パスで参照できます。

```toml
[dependencies]
tidal-kit = { path = "../tidal-kit/bindings/rust" }
```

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
- Tidal は単一所有の型です。Drop が共有ライブラリのハンドルを解放します。別スレッドで画面を管理する場合はそのスレッド内で作成します。

## 表示内容を文字列で確認する

`Tidal::snapshot(&self) -> Result<String>` は現在のセルを UTF-8 で複製します。行末の空白を残し、行の間にだけ LF を入れます。全角文字は 1 回だけ書き出し、色、ANSI 制御列、画像オーバーレイを含みません。文字列はリサイズ後も、画面を破棄した後も保持できます。

描画中の内容をテストや記録に使うときに呼びます。`render()` の比較基準を変えないため、直後に通常どおり差分を出力できます。画面全体を読み取って文字列を確保する処理です。メモリの確保に失敗した場合は `Error::Allocation`、ネイティブ側の長さや UTF-8 が不正な場合は `Error::Render` を返します。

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
