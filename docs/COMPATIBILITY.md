# 配布前の互換性テスト

Tidal のネイティブ版、WebAssembly 版、Node の公開機能を確認する手順です。ここに記載した CI 設定だけでは各 OS での合格を意味しません。実行済みの範囲は [検証記録](VERIFICATION.md) を参照してください。

[配布版の一括検査](HOST-CHECK.md) では、環境ごとの実行結果を JSON 形式で記録できます。[Windows での手動確認](WINDOWS-QA.md) は IME、貼り付け、コピーを含みます。

## 配布ファイルを確認する

ZIP を展開し、tidal-kit ディレクトリで `python tools/verify.py` を実行します。Python 3.9 以降の標準ライブラリを使います。

- `python tools/verify.py --terminal` で、展開済みの実行ファイルを使い、独立した端末でのエディタ操作と設定復元を追加検査できます。Linux と macOS では制御端末、インライン表示、ストリームと差分のパイプ入力、画像送信（10 秒間）も検査します。Zig や Node は不要です。Windows では子プロセスがコンソールを作成できる環境で実行します。
- `--files-only` を付けると SHA-256 の照合だけを行います。同梱のチェックサムは署名の代わりにはなりません。
- 通常は検証後にホストに合う共有ライブラリを読み込み、文字描画、画素の取得、PNG の復号、Studio のフレーム出力、`logs`、`stream`、`changes` の非対話実行を確認します。
- `--expect-host linux-x64` のように対象を指定すると、検出した OS または CPU が異なる場合に失敗します。指定可能な対象は `linux-x64`、`linux-arm64`、`macos-arm64`、`windows-x64` です。

## ソースから確認する

Zig 0.14.1、Node 20 以降と Python を用意します。以下の手順は現在のホスト用のビルドを使います。別の OS 用に作ったバイナリの検証はその OS で実行してください。

```sh
zig build test test-apps native apps wasm pixels -Doptimize=ReleaseSafe --summary all
python tools/verify.py --build zig-out
python tests/compat.py
python tests/portable_outputs.py
python tests/link_clients.py --prefix zig-out --run
python tests/compat_wheel.py
python tests/platform_console.py
```

`--build` は指定したインストール先を直接検査します。ZIP 用の SHA-256 は照合しません。`link_clients.py` は既定で `dist/` 以下のホスト用配布版を使います。ほかのテストの `--prefix` は既定で `zig-out` です。配布版を使う場合は、例えば `python tests/compat.py --prefix dist/linux-x64 --wasm-dir bindings/js` を実行します。

### ABI と外部アプリ

[ABI 1 の基準](../tests/compat.c) では関数の型、引数の数、引数の符号や const、公開定数と列挙値を C11 で検査します。既存の定義を固定し、関数の追加は許容します。新しい関数の呼び出しを既存のアプリに要求しません。

[テスト](../tests/compat.py) は配布ヘッダーとソースを照合し、ネイティブの公開関数と ABI 番号を調べます。[C11 ランナー](C.ja.md)を含む 3 つのヘッダーで、インライン関数とコールバックの型も検査します。さらに同じ C コードを Wasm クライアントに変換し、二つの Wasm モジュールが公開する実際の関数を [直接リンク](../tests/compat.mjs) します。例えば float が整数に変わったときは Wasm のリンク段階で失敗します。ネイティブのバイナリ自体から全引数の型を復元する試験ではありません。ESM の公開メソッドも確認します。TypeScript の利用例は別途 `sh tests/packages.sh` で検査します。

[出力の比較](../tests/portable_outputs.py) では、各 OS で C 版と Node 上の Wasm 版を実行します。文章編集、マウス操作、SVG、RGB、PNG など 9 分野の結果をバイト単位で照合します。npm や端末は不要です。静的リンクの検査には `--prefix dist/linux-x64 --static` のように配布版のディレクトリを指定します。

[C クライアント](../tests/link_clients.py) は[基準ファイル](../tests/compat.c)にある全公開関数をリンクします。`--run` を付けると [TextArea](TEXTAREA.md) の実装を呼び、日本語の選択と置換、不正な UTF-8 や容量超過の拒否、貼り付け、繰り返し読み出し、描画を確認します。

Linux で共有ライブラリを更新する際は、同じ CPU 用の旧 SDK を別の場所に展開してください。`zig build native pixels wasm` の後に `python3 -I tests/compat.py --prefix zig-out --previous-linux /path/to/previous/dist/linux-x64` を実行します。arm64 では末尾を `linux-arm64` に替えます。`nm` で旧版のエクスポートを照合し、旧版にリンクした C プログラムに新版の共有ライブラリを読み込ませます。再ビルドすると別のライブラリが補うことのあるランタイム関数の欠落も検出できます。

[Rust と Go のテスト](../tests/native_apps.py) は Linux x64 用 ZIP の中身から、ヘッダー、対象の共有ライブラリとバインディングを一時ディレクトリに移します。別の Cargo プロジェクトと Go モジュールからオフラインでビルドし、擬似端末で入力、リサイズ、検索、周期更新、エラーと復帰を検査します。`--static` を付けて静的リンクでも同じ試験を実行できます。[400 サイズの表示比較](../tests/widgets_parity.py) と [別アプリから導入後に SDK を外す試験](../tests/install_native.py) も行います。端末とウィジェットのネイティブ専用 API は Wasm に公開しません。

[wheel のテスト](../tests/compat_wheel.py) は指定した共有ライブラリを一時ディレクトリにコピーし、その場で wheel を作ります。新しい仮想環境にオフラインで導入して、作業ツリー外から Python のテストを走らせます。実行には venv と ensurepip が必要です。

### ネイティブ端末

[コンソール試験](../tests/platform_console.py) は一時ファイルをエディタで開き、日本語と絵文字を追加して保存し、Ctrl+Q と Ctrl+C の両方で終了と設定復元を確認します。

- Linux と macOS では専用の擬似端末で縮小・拡大、貼り付けと保存を確認します。出力側だけが切断されたケースでも、残った入力側の termios を検査します。
- Windows では親プロセスから切り離した補助プロセスが専用コンソールを割り当てます。新規コンソールを確保できなければ試験に失敗します。Win32 の UTF-16 キーイベントとサロゲートペアの反復を送り、出力コードページ、入力・出力モード、カーソルと文字属性を照合します。

[日本語の変換](IME.md) は Linux の XIM と Anthy で確認しました。ほかの IME、OS のクリップボード、端末のフォント描画と GPU 表示は実機で別途確認します。[端末の確認手順](PLATFORMS.md) も参照してください。

## 画像転送と連続運転

Linux と macOS では次の二つの試験を組み合わせます。

```sh
python tests/studio.py zig-out/bin/studio -v
python tests/platform_images.py --seconds 60
```

[画像ストリーム試験](../tests/platform_images.py) は 1 プロセスの Studio を擬似端末で動かし、原則 2 fps で複数のシーンを切り替え、画面サイズを変えます。Kitty の送信データを読み、各転送の Base64、zlib、RGB の長さを確認し、処理済みのフレームを破棄します。最後に Q で終了し、termios を確認します。画面全体の画素一致は Studio の初回フレーム試験で扱います。ネットワークの遅延や実際の端末エミュレータの応答時間は含みません。

[通常 CI](../.github/workflows/ci.yml) の短い試験とは別に、[手動の連続試験](../.github/workflows/endurance.yml) では OS、試験の種類、15・60・240 分のいずれかを選びます。文字描画とセッション再生は全対象で選択できます。画像転送は POSIX、[入力・編集・非同期保存](../bench/interactive.py) は `/proc` を使うため Linux が対象です。Linux ARM64 には対応ランナーが必要です。ワークフローは配布や公開を行いません。

さらに長い連続運転には持続時間を確保できるホストを利用します。以下は 72 時間を指定する例です。それぞれ独立した試験で、複数回の短い試験は連結しません。

```sh
zig build soak -Doptimize=ReleaseSafe -- 259200
python tests/platform_images.py --seconds 259200
```

文字描画の soak は固定アロケータの使用位置と無変更時の再送量を検証します。出力先は null writer です。どちらの試験もプロセス全体の長期的なメモリ使用量は別途監視してください。
