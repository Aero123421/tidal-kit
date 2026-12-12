# Tidal Kit for Rust

The optional `tidal-kit` crate uses the Rust standard library and the matching native libtidal from this release. No third-party Rust dependencies. The application owns terminal mode, restoration, input and output. The crate exposes a screen, borrowed ANSI frames, typed input events and reusable draw batches.

From the repository root on Linux, with Zig 0.14.1 and Rust installed, run the following commands. To use a bundled build, set `TIDAL_LIB_DIR` to the matching directory under dist instead.

```sh
zig build native -Doptimize=ReleaseSafe
export TIDAL_LIB_DIR="$PWD/zig-out/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cargo test --manifest-path bindings/rust/Cargo.toml --offline --locked
cargo run --manifest-path bindings/rust/Cargo.toml --offline --locked --example frame > frame.ansi
```

See [the guide](../../docs/RUST.md) for setup, limits and examples.
