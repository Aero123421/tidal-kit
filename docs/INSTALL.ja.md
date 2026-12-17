# Tidal Kit 2.1 を導入する

[English](INSTALL.md) · [CLI の配布方法](CLI-INSTALL.md) · [言語別 API](API.md) · [作ったアプリを渡す](DISTRIBUTION.ja.md)

**コンパイラを入れずに試す**には、[リリース一覧](https://github.com/Aero123421/tidal-kit/releases) から `TidalKit-2.1.0.zip` とチェックサムを選びます。フル SDK には CLI、オフラインで使える依存ファイル、ビルド済みの作例 26 本が入っています。GitHub が自動生成するソース ZIP にはビルド済みライブラリが含まれません。公開前は検証済みの候補版か[ソースから作った SDK](../CONTRIBUTING.md#rehearse-a-release)を使ってください。旧版の 2.0 ZIP にはこの CLI がありません。

## 最初のアプリを渡す

[チェックサムを照合](RELEASE-INTEGRITY.md)して、今後も置いておく場所に SDK を展開します。今回は Python 3.9 以降、Node.js 20 以降と npm を使います。展開した `tidal-kit` の中で次のコマンドを実行します。Windows では `python3` を `python` に読み替えます。

```sh
python3 tidal install-cli
```

PATH を設定するコマンドが表示されたら、そのシェルで実行します。SDK の場所は変えずに、書き込み可能な作業フォルダへ移動します。

```sh
tidal --version
tidal doctor js
tidal new js viewer
cd viewer
tidal test
tidal inspect --size 36 8
tidal package
tidal verify dist/viewer-node.zip
```

`tidal dev --fit` を実行して `main.js` を編集し、保存するとプレビューが更新されます。終了は Ctrl+C です。`dist/` にできる ZIP とチェックサムを渡します。受け取った人は Node.js 20 以降があれば、展開先で `node main.js` を実行できます。

対話形式で言語とひな形を選ぶには、作業フォルダで `tidal new my-app` を使います。PATH を変更せずに使いたい場合は、インストールを省き、`tidal` の部分を `python3 /path/to/tidal-kit/tidal` に置き換えます。

## 既存のプロジェクトに追加する

**各レジストリで 2.1.0 の公開と参照先のリポジトリが Aero123421/tidal-kit であることを確認してから**中央の列を使ってください。未公開の間やオフライン環境では、プロジェクトのルートで右端のコマンドを実行します。[vendor](DISTRIBUTION.ja.md#既存のアプリに導入する) は必要なファイルを配置して次の操作を案内します。既存の設定は変更しません。

| 言語 | 公開後の導入 | SDK から直接追加 |
| --- | --- | --- |
| [Zig 0.14.1](EMBED.md) | `zig fetch --save https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-2.1.0.tar.gz` | `tidal vendor zig .` |
| [Rust 1.74 以降](https://crates.io/crates/tidal-kit/2.1.0) | `cargo add tidal-kit@=2.1.0` | `tidal vendor rust .` |
| [Go 1.20 以降と cgo](https://pkg.go.dev/github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0) | `go get github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0` | `tidal vendor go .` |
| [Python 3.9 以降](https://pypi.org/project/tidal-kit/2.1.0/) | 仮想環境で `python -m pip install --only-binary=:all: tidal-kit==2.1.0` | `tidal vendor python .` |
| [JS / TS](https://www.npmjs.com/package/tidal-kit/v/2.1.0) | `npm install --save-exact tidal-kit@2.1.0` | `tidal vendor js .` または `tidal vendor ts .` |
| [C11 / C++](C-INSTALL.md) | CMake の `TidalKit::tidal` または pkg-config | `tidal vendor c .` |

npm に[プロジェクト作成用パッケージ](https://www.npmjs.com/package/create-tidal-kit/v/2.1.0)とコアの両方が公開された後は、`npm create tidal-kit@2.1.0` で Python を使わずに JS / TS のプロジェクトを作成できます。7 言語に共通の `package` や `vendor` には SDK 版 CLI を使います。`tidal --version` の表示は SDK 版なら `Tidal Kit SDK 2.1.0` です。

ネイティブパッケージの対象は glibc の Linux x64 と ARM64、Apple シリコンの macOS 13 以降、Windows x64 です。[Rust と Go のパッケージ](REGISTRY-NATIVE.md)は Tidal のライブラリを同梱します。Rust ではリンカー、Go では C コンパイラが必要です。[環境ごとの検証状況](VALIDATION.md)も確認してください。
