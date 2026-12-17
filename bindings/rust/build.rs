use std::{env, fs, path::PathBuf};

fn main() {
    println!("cargo:rerun-if-env-changed=TIDAL_LIB_DIR");
    println!("cargo:rerun-if-changed=build.rs");

    let target = env::var("TARGET").unwrap();
    let native = env::var("HOST").unwrap() == target;
    let platform = match target.as_str() {
        "x86_64-unknown-linux-gnu" | "x86_64-unknown-linux-musl" => Some("linux-x64"),
        "aarch64-unknown-linux-gnu" | "aarch64-unknown-linux-musl" => Some("linux-arm64"),
        "aarch64-apple-darwin" => Some("macos-arm64"),
        "x86_64-pc-windows-msvc" => Some("windows-x64"),
        _ => None,
    };
    let manifest = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let marker = manifest.join("tidal-target.txt");
    // A generated dependency always includes static archives. Only
    // full SDK users need to select a link mode in their Cargo manifest.
    let is_bundled = marker.is_file();
    let use_static = is_bundled || env::var_os("CARGO_FEATURE_STATIC").is_some();
    let (kind, core, pixels) = if use_static && target.contains("windows") {
        assert!(
            target == "x86_64-pc-windows-msvc",
            "Windows static linking requires x86_64-pc-windows-msvc."
        );
        // One COFF archive, separate members. Avoid Rust 1.74's
        // /WHOLEARCHIVE for tests so unused pixel code stays out.
        (
            "static:-whole-archive",
            ("tidal_static", "tidal_static.lib"),
            None,
        )
    } else if use_static {
        (
            "static",
            ("tidal_static", "libtidal_static.a"),
            Some(("tidal_pixels_static", "libtidal_pixels_static.a")),
        )
    } else {
        let (core, pixels) = match env::var("CARGO_CFG_TARGET_OS").unwrap().as_str() {
            "macos" => ("libtidal.dylib", "libtidal_pixels.dylib"),
            "windows" => ("tidal.lib", "tidal_pixels.lib"),
            _ => ("libtidal.so", "libtidal_pixels.so"),
        };
        ("dylib", ("tidal", core), Some(("tidal_pixels", pixels)))
    };

    let mut libraries = vec![core];
    if env::var_os("CARGO_FEATURE_PIXELS").is_some() {
        libraries.extend(pixels);
    }
    // Keep both libraries in one matching SDK directory.
    let complete =
        |dir: &std::path::Path| libraries.iter().all(|(_, file)| dir.join(file).is_file());
    let path = match env::var_os("TIDAL_LIB_DIR") {
        Some(p) => PathBuf::from(p),
        None if is_bundled => {
            println!("cargo:rerun-if-changed=tidal-target.txt");
            let bundled = fs::read_to_string(marker).expect("Cannot read tidal-target.txt");
            let bundled = bundled.trim();
            let required = platform.unwrap_or_else(|| {
                panic!("No bundled Tidal archive for {target}. Set TIDAL_LIB_DIR to a matching library directory.")
            });
            if bundled == "portable" {
                manifest.join("native").join(required)
            } else {
                assert!(
                    required == bundled,
                    "Bundled Tidal archive is for {bundled}, but Cargo targets {target}. \
                     Regenerate with --library --target {required} or set TIDAL_LIB_DIR to a matching library directory."
                );
                manifest
            }
        }
        // Standalone archives with no target metadata can be used natively.
        None if native && use_static && complete(&manifest) => manifest,
        None => {
            let root = manifest.join("../..");
            let built = root.join("zig-out/lib");
            // zig-out isn't target-specific. A cross build must never silently
            // pick the host library ahead of a matching distribution.
            match platform {
                _ if native && complete(&built) => built,
                Some(dir) => root.join("dist").join(dir).join("lib"),
                None if native => built,
                None => panic!("No bundled Tidal library for {target}. Set TIDAL_LIB_DIR to the matching library directory."),
            }
        }
    };
    for (_, file) in &libraries {
        assert!(
            path.join(file).is_file(),
            "Missing {} for {target}. Set TIDAL_LIB_DIR to the matching SDK lib directory.",
            path.join(file).display()
        );
    }
    let lib = path
        .canonicalize()
        .expect("Cannot resolve the libtidal directory");
    let dir = lib.to_str().expect("Use a UTF-8 path for TIDAL_LIB_DIR");
    assert!(
        !dir.contains(['\n', '\r']),
        "Unsupported newline in native path"
    );
    println!("cargo:rustc-link-search=native={dir}");
    for (name, file) in libraries {
        println!("cargo:rerun-if-changed={dir}/{file}");
        println!("cargo:rustc-link-lib={kind}={name}");
    }
    if use_static && target == "x86_64-pc-windows-msvc" {
        // Zig uses Nt* and Rtl* functions in addition to the Win32 APIs.
        println!("cargo:rustc-link-lib=dylib=ntdll");
    }
}
