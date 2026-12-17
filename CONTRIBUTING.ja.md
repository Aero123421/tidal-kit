# Tidal Kit 開発ガイド

[English](CONTRIBUTING.md) · [ドキュメント一覧](docs/README.md)

## 最初の変更

[2.0.0 の対象と公開判断](docs/V2.md) と [Zig ガイド](docs/ZIG.md) に、フレームワークとアプリの責務をまとめています。バグ報告には SDK と Zig の版、OS、端末、画面の行列数、再現操作、期待値と実際の結果を添えてください。個人情報や実際の会話を含まないサンプルを使います。[セキュリティ報告](SECURITY.md) は非公開窓口へお願いします。

PR では利用者が達成したいことと確認方法を説明してください。UI の変更なら `ui.testing` での回帰テスト、実際の端末制御の変更なら擬似端末試験を加えます。API を変更する場合は移行例と対応条件を明記します。

## ローカル開発

Zig 0.14.1 を使用します。互換性を確認しているコンパイラはこの版です。ビルド時の外部 Zig パッケージはありません。Python の ziglang パッケージで用意した場合は `zig` を `python -m ziglang` に置き換えられます。

```sh
python3 tools/versions.py
zig fmt --check build.zig build.zig.zon starter src examples bench tools/new.zig tools/check_emoji.zig
zig build test test-apps --summary all
zig build test test-apps -Doptimize=ReleaseSafe --summary all
zig build native native-static apps wasm pixels studio-web demo-web -Doptimize=ReleaseSafe  # Linux / macOS
zig build docs
(cd starter && zig build test install)
```

`src/root.zig` が Zig モジュール、`src/ffi.zig` と `include/tidal.h` がホスト用の境界です。Zig 内部のセル構造は ABI に露出しません。描画処理を変えるときは、未変更時の出力、全角セルの片側を上書きする場合、リサイズと出力失敗後の再送を確認します。イベントループと描画は独立してテストできます。

### 必要なアプリだけをインストールする

```sh
zig build apps -Dapp=choose -Dapp=plot
```

`-Dapp` にステップ名を指定すると、選んだアプリだけを `zig-out/bin` にインストールできます。`--prefix DIR` を付けると出力先は `DIR/bin` です。`review` の実行ファイル名は `tidal-review` です。`-Dapp` を省くと全アプリが対象になります。指定は `apps` のみに適用され、インストール済みのファイルは残ります。対象外の名前や誤字が一つでもあると、インストール前に失敗します。Coast は `zig build coast` で実行できます。

`dist` と `zig-out` が両方ある場合、ランチャーは SDK を優先します。手元のビルドだけを使うには、`sh demo.sh --local choose` または `.\demo.ps1 -Local choose` を実行します。出力先を変更した場合は `DIR/bin` の実行ファイルを直接指定してください。

### テストを絞り込む

このソースツリーでは Zig のテスト名やモジュール名の一部を指定できます。アプリ名は `zig build --help` に表示されるステップ名です。たとえば実行ファイル `tidal-review` のステップ名は `review` です。

```sh
zig build test -Dtest-filter=view_input_test --summary all
zig build test -Dtest-filter=view_layout_test -Dtest-filter=view_focus_test --summary all
zig build test-apps -Dtest-app=files -Dtest-filter=reload --summary all
zig build test-apps -Dtest-app=files -Dtest-app=logs --summary all
```

`-Dtest-filter` を繰り返すと、いずれかに一致するテストが対象になります。2 番目の例では配置とフォーカスの両方を確認します。型付きビューの部品は `view_controls_test`、編集は `view_editing_test`、外観は `view_style_test` で検査できます。`-Dtest-app` が対象を絞るのは `test-apps` だけです。

Zig の実行件数には読み込み用の無名テストも含まれます。名前付きのテストが 1 件も一致しなければ失敗します。絞り込んだテストはコンパイル結果を再利用し、実行は毎回行います。変更を提出する前には上の全体テストも実行してください。

`python3 -I tests/zig_package.py --from-source` を使うと、`dist/zig` を上書きせずに一時アーカイブから 4 種類のアプリを生成し、移動後に検証できます。ReleaseSafe での全体テストに加え、一時プロジェクトで各 README の最初の編集例を試し、テストと変更後のプレビューも確認します。オプションを省略した場合は、手元の配布物と比較します。

## クライアントの検証

```sh
cp zig-out/lib/tidal.wasm zig-out/lib/pixel.wasm bindings/js/
python3 playground/studio.py
python3 playground/demo.py
sh tests/pixel_smoke.sh
python3 playground/build.py
python3 playground/session.py
zig build tour > docs/tour.svg
zig build coast -- --svg > docs/coast.svg
zig build coast -- --still-svg > docs/coast-still.svg
zig build coast -- --stats
zig build changes -- --sample --split --svg --height 13 > docs/changes.svg
zig build changes -- --sample --split --svg --width 48 --height 15 > docs/changes-narrow.svg
sh tests/check.sh
(cd bindings/react && npm ci --ignore-scripts && npm run check && npm test && python3 test-session.py)
python3 -I tests/cross_language.py --prefix zig-out
(cd bindings/solid && npm ci --ignore-scripts && npm run check && npm test)
sh tests/packages.sh
```

Linux x86-64 では、`python3 -I tests/native_starters.py --prefix zig-out` で手元のビルドから C、Rust、Go、Python のひな形を生成して検証できます。日本語と空白を含むパスに移動し、オフラインでビルドします。Python の CLI を変えたら、`python3 -I tests/python_widgets.py --prefix zig-out` と `python3 -I tests/python_cli.py --prefix zig-out` も実行してください。

[描画・入力の比較](tests/portable_outputs.py)では、C と Node.js 上の Wasm で全画面とインライン表示、編集、ポインター、SVG、RGB、PNG などの出力をバイト単位で比較します。

手元の静的ライブラリを確認するには、`python3 -I tests/link_clients.py --prefix zig-out --static --run` を実行します。文字と画像のクライアントを個別にリンクし、すべての C ABI を参照するプログラムも実行します。`--report PATH` を付けると、チェックサムと実行状況を新しい JSON ファイルに保存できます。

手元で実行できない環境でもリンクまでは確認できます。Apple silicon 向けに別の出力先を使う例です。どちらの検査も `--static` を外すと共有ライブラリが対象になります。実行、端末の挙動、出力の比較は対象の OS で確認してください。

```sh
zig build native native-static pixels -Dtarget=aarch64-macos -Doptimize=ReleaseSafe --prefix zig-out/mac
python3 -I tests/link_clients.py --prefix zig-out/mac --target macos-arm64 --static
python3 -I tests/portable_outputs.py --prefix zig-out/mac --link-only macos-arm64 --static
```

[言語間の比較](tests/cross_language.py)には Linux、Zig 0.14.1、C11、C++17、Rust、cgo、Python、Node.js 20 以降を使います。JavaScript の各クライアントを直接実行し、TypeScript 版も厳格な型検査を通してから実行します。上の React の開発用依存を使うか、`TSC` に `tsc` のパスを指定してください（5.9.3 で検証済み）。`python3 -I tests/cross_language.py --list` で対象を確認できます。編集とレイアウトを共有ライブラリで比較するには `python3 -I tests/cross_language.py --only editor --only arrange --link shared` を使います。Python は常に共有ライブラリ、JavaScript と TypeScript は Wasm を使います。

ほかの手順は POSIX、Python 3.9 以上、C11 コンパイラ、Node 20 以上、npm を使います。React と Solid の依存パッケージを取得するにはレジストリまたは既存の npm キャッシュが必要です。`npm_config_offline=true` でキャッシュに限定できます。ブラウザ試験は [playground](playground/README.md)、ネイティブの追加試験は [Rust](docs/RUST.md) と [Go](docs/GO.md) の手順に従ってください。

## 配布物を手元で作る

```sh
sh tools/build_dist.sh
python3 tests/integration.py -v
python3 tests/studio.py -v
python3 tests/idle.py
python3 tests/zig_package.py
python3 tests/embed_zig.py
python3 -I tests/doctor.py
python3 -I tests/native_library.py
python3 tests/native_apps.py -v  # Linux x64, Rust, Go, cgo
python3 tests/native_apps.py --static -v
python3 tests/install_native.py
python3 -I tests/native_starters.py
python3 -I tests/doc_links.py
python3 tests/documentation.py --prefix dist/linux-x64
python3 tests/widgets_parity.py --prefix dist/linux-x64
python3 tests/choose.py --prefix dist/linux-x64
python3 tests/compose.py --prefix dist/linux-x64
python3 tests/compose.py --prefix dist/linux-x64 --static
for suite in jobs workers review_parity; do
  python3 "tests/$suite.py" --prefix dist/linux-x64
  python3 "tests/$suite.py" --prefix dist/linux-x64 --static
done
python3 tests/static_clients.py
python3 tests/link_clients.py --all-targets
python3 tests/link_clients.py --run
python3 tools/package.py --out release
(cd release && sha256sum -c TidalKit-2.1.0.zip.sha256 tidal-kit-*-2.1.0-*.tar.gz.sha256)
python3 -I tests/native_library.py --archives release -v
```

Linux x86-64 で 4 環境のアプリと共有・静的ライブラリ、Wasm と HTML を作成します。`tools/package.py` は wheel、npm、Zig ソース、AI 向けスキルを同梱し、ZIP の隣に Rust と Go 向けの単体アーカイブを各 4 本作成します。Zig のテンプレートやビルドスクリプトだけを直したときは `python3 tools/zig_package.py` で小さいソースアーカイブを再生成できます。`dist/zig` の配布用ファイルを残して試すには `--output-dir zig-out/packages` を付けてください。

ZIP の展開先でホストと端末の試験を再実行します。`mktemp` が返した新しいディレクトリを使います。

```sh
tmp=$(mktemp -d)
unzip -q release/TidalKit-2.1.0.zip -d "$tmp"
(cd "$tmp/tidal-kit" && python3 tools/verify.py --terminal --expect-host linux-x64)
(cd "$tmp/tidal-kit" && python3 -I tools/host_check.py --require-all)
(cd "$tmp/tidal-kit" && python3 tests/bundles.py)
(cd "$tmp/tidal-kit" && python3 tests/compat_wheel.py --wheel dist/wheels/*linux_x86_64.whl)
(cd "$tmp/tidal-kit" && sh tests/packages.sh --archives)
```

配布 ZIP の `python3 tests/bundles.py --reports` はアーカイブの中身を SDK と照合し、C リンク、JS 比較、Zig の入力応答測定のハッシュが記録と同じかを調べます。独自に再ビルドした場合は `--reports` を外してください。

複数の OS で確認するときは [各環境の結果を照合する手順](docs/HOST-CHECK.md#複数の環境を照合する) に従います。`--compare` で同じマニフェストを検査したか、どの対象の結果がまだ届いていないかを確認できます。

### 連続試験の入力を記録する

Linux x86-64 で SDK をビルドし、同じソースツリーのまま試験します。実行前に入力のハッシュを保存しておくと、終了後に実行ファイルやソースが途中の更新で変わっていないか確認できます。

```sh
out=$(mktemp -d)
python3 -I tests/bundles.py --endurance-inputs > "$out/inputs.sha256"
zig build soak -j1 -Doptimize=ReleaseSafe -- 3600 > "$out/grid.txt"
python3 -I tests/platform_images.py --prefix dist/linux-x64 --seconds 3600 > "$out/images.txt"
node bench/session.mjs --seconds 3600 > "$out/session.json"
sha256sum -c --quiet "$out/inputs.sha256"
```

この例は 3 本を順番に実行します。並行して測る場合は、同じ `out` のパスを指定した別々のシェルで実行し、すべて終了してから照合します。試験時間、ホストの負荷、リビジョンも記録します。動作確認だけなら各 `3600` を `30` に変えてください。

### ソースからの再ビルドを配布版と照合する

手動で起動する [CI の配布試験](.github/workflows/ci.yml) は 2 回ビルドします。2 回目は生成済みの Wasm と HTML を除いた Git アーカイブを使い、空のキャッシュから始めます。手元では同じコミットを新しいディレクトリにチェックアウトし、Zig 0.14.1 を使います。ソースのルートから次の手順を実行します。`sdk` に配布 ZIP の展開先を指定してください。

```sh
sdk=/absolute/path/to/extracted/tidal-kit
fresh=$(mktemp -d)
ZIG_GLOBAL_CACHE_DIR="$fresh/cache" ZIG_LOCAL_CACHE_DIR="$fresh/local" sh tools/build_dist.sh
python3 -I "$sdk/tools/verify.py" --compare-build "$PWD" --report "$fresh/rebuild.json"
```

配布版のマニフェストを照合してから、4 環境のアプリ、ライブラリ、ヘッダーと Wasm 2 本、オフライン HTML 4 本のハッシュを比較します。再ビルドしたコードは実行せず、差があればファイル名を列挙します。ツールチェーンが違うと結果も変わり得ます。言語ごとのパッケージは別途 [アーカイブ検査](tests/bundles.py) で確認します。

`--report` を付けると、すべて一致したときだけ JSON を新規作成します。出力先は未使用のファイル名にしてください。再ビルドした各ファイルについて、配布物側のパスと共通の SHA-256 を記録します。`manifest_sha256` を配布物の `SHA256SUMS` 自体の SHA-256 と照合すれば、対象の SDK を特定できます。

梱包工程も照合する場合は、最初の配布物を作ったときと同じバージョンの Python、Node.js、npm を使います。`original` には SDK の ZIP とネイティブ依存パッケージ 8 本を置いたディレクトリを指定します。

```sh
original=/absolute/path/to/release
python3 -I tools/package.py --out "$fresh/repacked"
for file in "$original"/*.zip "$original"/*.tar.gz; do
    cmp "$file" "$fresh/repacked/${file##*/}" || exit 1
done
```

CI と同じ権限の試験を行うには、一時ソースツリー内の `bindings/js/*.wasm` に実行権限を付け、2 回目の梱包だけ `umask 077` で実行します。npm が選んだファイルのうち、配布用アーカイブではコマンドだけを 0755、Wasm を含むほかのファイルを 0644 にそろえます。

差が出たときはまず展開後のファイルを比べます。内容が同じでも、タイムスタンプ、実行権限、圧縮方法によって ZIP のバイト列は変わります。

[xterm](docs/XTERM.md)、[日本語 IME](docs/IME.md)、[libvterm](docs/VTERM.md)、[tmux](docs/TMUX.md)、[SSH](docs/SSH.md)、[ARM64](docs/ARM64.md) には任意の追加試験があります。公開する検証記録は [測定条件](docs/PERFORMANCE.md) を明記し、対象ビルドで取り直してください。配布スクリプトは過去の記録を自動更新しません。

CI の定義は [.github/workflows/ci.yml](.github/workflows/ci.yml) です。ビルドと試験だけを行います。署名、GitHub への転送、レジストリへの公開は実行しません。

[v2.1.0 の公開手順と初回のアカウント設定](docs/PUBLISHING.md)はリリース担当者向けです。
