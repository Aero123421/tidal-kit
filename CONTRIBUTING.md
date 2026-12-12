# Tidal Kit 開発ガイド

## ローカル開発

Zig 0.14.1 を使用します。互換性を確認しているコンパイラはこの版です。ビルド時の外部 Zig パッケージはありません。Python の ziglang パッケージで用意した場合は `zig` を `python -m ziglang` に置き換えられます。

```sh
zig fmt --check build.zig build.zig.zon starter/*.zig src/*.zig examples/*.zig bench/*.zig
zig build test test-apps --summary all
zig build test test-apps -Doptimize=ReleaseSafe --summary all
zig build native apps wasm pixels studio-web -Doptimize=ReleaseSafe
zig build docs
(cd starter && zig build)
```

`src/root.zig` が Zig モジュール、`src/ffi.zig` と `include/tidal.h` がホスト用の境界です。Zig 内部のセル構造は ABI に露出しません。描画処理を変えるときは、未変更時の出力、全角セルの片側を上書きする場合、リサイズと出力失敗後の再送を確認します。イベントループと描画は独立してテストできます。

## クライアントの検証

```sh
cp zig-out/lib/tidal.wasm zig-out/lib/pixel.wasm bindings/js/
python3 playground/studio.py
sh tests/pixel_smoke.sh
python3 playground/build.py
sh tests/check.sh
python3 tests/local_agents_test.py
(cd bindings/react && npm ci --ignore-scripts && npm run check && npm test && python3 test-session.py)
(cd bindings/solid && npm ci --ignore-scripts && npm run check && npm test)
sh tests/packages.sh
```

上の手順は POSIX、Python 3.9 以上、C11 コンパイラ、Node 20 以上、npm を使います。React と Solid の依存パッケージを取得するにはレジストリまたは既存の npm キャッシュが必要です。`npm_config_offline=true` でキャッシュに限定できます。ブラウザ試験は [playground](playground/README.md)、ネイティブの追加試験は [Rust](docs/RUST.md) と [Go](docs/GO.md) の手順に従ってください。

## 配布物を手元で作る

```sh
sh tools/build_dist.sh
python3 tests/integration.py -v
python3 tests/studio.py -v
python3 tests/idle.py
python3 tools/package.py --out release
```

配布物の作成は Linux x86-64 で検証しています。1行目が4環境のアプリと共有ライブラリ、Wasm、HTMLを作ります。2行目から4行目は Linux の擬似端末を使用します。最後の行でプラットフォーム別 wheel、npm アーカイブ、ソースを含む ZIP を作ります。生成した ZIP 内では `sha256sum -c SHA256SUMS` で各ファイルを確認できます。過去の測定値を自動で更新する処理は含みません。配布時は [測定条件](docs/PERFORMANCE.md) をそろえて実測し直してください。

CI の定義は [.github/workflows/ci.yml](.github/workflows/ci.yml) です。ビルドと試験だけを行います。署名、GitHub への転送、レジストリへの公開は実行しません。
