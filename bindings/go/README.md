# Tidal Kit 2.1.0

Build interactive terminal applications with a bundled static runtime.

Use Go 1.20+ with cgo and a C compiler (MinGW-w64 on Windows).

```sh
go get github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0
```

Import `"github.com/Aero123421/tidal-kit/bindings/go/v2"` as `tidal`. Use
`go build -tags tidal_pixels ./...` for pixel drawing. If you vendor
dependencies, run `go mod vendor` after adding the import or upgrading.

The package includes Linux x64 and arm64, macOS 13+ arm64 and Windows x64
libraries. Builds select the target automatically. Consumers need no Zig,
SDK paths or Tidal shared libraries.

[Examples and API guide](https://github.com/Aero123421/tidal-kit/blob/v2.1.0/bindings/go/README.md)

Keep LICENSE and NOTICE with distributed applications. Include
LICENSE-Inter.txt when redistributing the embedded font.
