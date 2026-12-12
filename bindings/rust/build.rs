use std::{env, path::PathBuf};

fn main() {
    println!("cargo:rerun-if-env-changed=TIDAL_LIB_DIR");
    println!("cargo:rerun-if-changed=build.rs");
    let root = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("../..");
    let path = match env::var_os("TIDAL_LIB_DIR") {
        Some(p) => PathBuf::from(p),
        None => {
            let built = root.join("zig-out/lib");
            let (target, name) = match env::var("TARGET").unwrap().as_str() {
                "x86_64-unknown-linux-gnu" | "x86_64-unknown-linux-musl" => {
                    ("linux-x64", "libtidal.so")
                }
                "aarch64-unknown-linux-gnu" | "aarch64-unknown-linux-musl" => {
                    ("linux-arm64", "libtidal.so")
                }
                "aarch64-apple-darwin" => ("macos-arm64", "libtidal.dylib"),
                "x86_64-pc-windows-msvc" => ("windows-x64", "tidal.lib"),
                _ => ("", ""),
            };
            if target.is_empty() || built.join(name).is_file() {
                built
            } else {
                root.join("dist").join(target).join("lib")
            }
        }
    };
    let lib = path.canonicalize().unwrap_or_else(|_| {
        panic!(
            "Could not open {}. Build libtidal first or set TIDAL_LIB_DIR.",
            path.display()
        )
    });
    assert!(lib.is_dir(), "TIDAL_LIB_DIR must point to a directory");
    let dir = lib.to_str().expect("Use a UTF-8 path for TIDAL_LIB_DIR");
    assert!(
        !dir.contains(['\n', '\r']),
        "Unsupported newline in native path"
    );
    println!("cargo:rustc-link-search=native={dir}");
    println!("cargo:rustc-link-lib=dylib=tidal");
}
