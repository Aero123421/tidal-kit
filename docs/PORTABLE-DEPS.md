## One Rust or Go dependency for four targets

In a full SDK built from the current source, run `./tidal vendor rust /path/to/project --portable` or `./tidal vendor go /path/to/project --portable`. For a new project, try `./tidal new rust inbox --portable`. A local [release build](RELEASE-INTEGRITY.md) also creates `tidal-kit-rust-<version>-portable.tar.gz` and `tidal-kit-go-<version>-portable.tar.gz`. These files are separate from the published v2.0.0 assets.

Extract the portable Rust or Go archive into `third_party/tidal` in your project. The directory should contain `Cargo.toml` or `go.mod` directly. Keep the whole directory in version control, including its hidden `.gitignore` and binary archives. Each build links the matching static Tidal runtime. Consumers need no Zig installation, registry access, Tidal environment variables or Tidal shared libraries.

| Platform | Rust target | Go target |
| --- | --- | --- |
| Linux x64 | `x86_64-unknown-linux-gnu` or `x86_64-unknown-linux-musl` | `linux/amd64` |
| Linux arm64 | `aarch64-unknown-linux-gnu` or `aarch64-unknown-linux-musl` | `linux/arm64` |
| macOS arm64 | `aarch64-apple-darwin` | `darwin/arm64` |
| Windows x64 | `x86_64-pc-windows-msvc` | `windows/amd64` |

Cross-compiling still requires a target toolchain, including the target linker and system libraries. A static Tidal runtime can still depend on operating system libraries.

### Rust

Use Rust 1.74+ and a native linker. On Windows use MSVC and the Windows SDK. Add this entry under `[dependencies]` in the app's `Cargo.toml`.

```toml
tidal-kit = { path = "third_party/tidal" }
```

Try this in `src/main.rs` and run `cargo run --offline`.

```rust
use tidal_kit::{Style, Tidal};

fn main() -> tidal_kit::Result<()> {
    let mut screen = Tidal::new(8, 1)?;
    screen.text(0, 0, "Hello", Style::default())?;
    println!("{}", screen.snapshot()?);
    Ok(())
}
```

For pixel drawing add `features = ["pixels"]` to the dependency. The `static` feature is optional. If your shell already sets `TIDAL_LIB_DIR`, unset it to use the bundled libraries. The explicit override takes precedence.

### Go

Use Go 1.20+ with cgo enabled and a C compiler. On Windows use MinGW-w64 x64. Add these lines to the app's `go.mod` for version 2.1.0. For other releases use the version in the dependency's README.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.1.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./third_party/tidal
```

Try this in `main.go` and run `go run .`.

```go
package main

import (
    "fmt"

    "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
    screen, err := tidal.New(8, 1)
    if err != nil {
        panic(err)
    }
    defer screen.Close()
    if _, err := screen.Text(0, 0, "Hello", tidal.Style{}); err != nil {
        panic(err)
    }
    snapshot, err := screen.Snapshot()
    if err != nil {
        panic(err)
    }
    fmt.Println(snapshot)
}
```

For pixel drawing use `go build -tags tidal_pixels ./...`. If your project vendors dependencies, run `go mod vendor` after importing the module and on each upgrade. The module keeps all four targets' archives at the package root so vendoring preserves them.

### Preparing dependencies from a local SDK

With the repository tools and four matching target directories under `dist`, run one command from the app root. Create the parent `third_party` first. Each command writes a new directory and refuses to overwrite an existing one.

```sh
python3 /path/to/tidal-kit/tools/portable_deps.py rust third_party/tidal
python3 /path/to/tidal-kit/tools/portable_deps.py go third_party/tidal
```

Use `--dist DIR` to select a different directory containing the four SDKs. For a smaller dependency on one platform use `tools/new.py rust third_party/tidal --library` or its Go equivalent. To verify a portable Rust package, run `cargo package --offline --features pixels` from the generated dependency outside another Cargo workspace.

For upgrades generate or extract into a fresh directory, then replace the entire dependency. Keep LICENSE and NOTICE with distributed applications, plus LICENSE-Inter.txt if you redistribute the embedded font.
