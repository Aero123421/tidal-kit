# Verify a Tidal Kit release offline

Use Python 3.9 or later and a trusted copy of [the verifier](../tools/release_manifest.py).
It needs only the standard library. Keep the complete download in a separate,
flat directory. Run this from a trusted checkout before unpacking anything.

```sh
python3 tools/release_manifest.py /path/to/release --sha256 "$TRUSTED_DIGEST"
```

Set `TRUSTED_DIGEST` to the 64 lowercase hexadecimal digits of the SHA-256
of **SHA256SUMS** obtained independently from a trusted source, such as an
approved build record. Keep that record outside the download directory.
The command exits zero on success. On failure, check the reported filename
and obtain a fresh copy from the trusted source.

Local builds are unsigned. A maintainer can request an attestation for `SHA256SUMS` in the manual CI workflow. Without an independent digest, omit
`--sha256` to check internal consistency only. Someone who replaces the
archives can also replace all checksums and metadata. Even a pinned digest
only ties the files to the approved bytes. It cannot prove who built them
or that they were built from the stated revision.

## What the check covers

The verifier streams each archive through SHA-256, checks its individual
`.sha256` file, and regenerates the three catalog files in memory for exact
byte comparison. It rejects missing or extra files, directories, symlinks,
case collisions and empty archives. Keep the directory unchanged during
verification and until use. The verifier never unpacks or runs the archives.
Package compatibility, archive structure and the expected target matrix
require separate build and installation checks.

| File | Contents |
| --- | --- |
| `release.json` | Schema 1, builder-supplied version and revision, and sorted artifacts with filename (`name`), byte count (`size`), SHA-256 (`sha256`), format and platform. A null platform means no single recognized target in the filename. |
| `sbom.cdx.json` | CycloneDX 1.5 inventory of distributed files with hashes, Tidal Kit version and license, revision, and project-level materials from [NOTICE](../NOTICE). |
| `SHA256SUMS` | SHA-256 of every other file including both JSON files and all individual sidecars, sorted by filename. |

The SBOM lists the Zig standard library, adapted Unicode ranges and optional
Inter and Noto Sans Mono font subsets at project scope. Their presence varies
by package. This is a release inventory with manually maintained notices.
It does not enumerate every nested file, transitive dependency, build tool
or host library. See [LICENSE](../LICENSE) and [NOTICE](../NOTICE) for terms.

For a single archive on GNU systems, run `sha256sum -c ARCHIVE.sha256` beside
it, replacing `ARCHIVE` with the full filename. Use a trusted sidecar. This
checks only that archive and skips the release catalog.

## Prepare a candidate

On a clean Linux x64 checkout, run [the distribution build](../CONTRIBUTING.md#rehearse-a-release) with Zig 0.14.1, Python 3.12 and Node.js 24 with npm. For audited manylinux wheels install the [wheel tooling](WHEELS.md) on the builder first.

```sh
sh tools/build_dist.sh
python3 -I tools/release.py --out release/candidate --manylinux
./tidal verify release/candidate
```

The destination must be new. The builder checks the packaged sources against the Git commit, prepares the artifacts in a temporary directory and verifies the complete catalog before moving it into place. From a trusted Git archive without a checkout, pass `--revision` with the full original Git commit hash. In that mode the caller is responsible for the source tree and revision. Use fresh native builds from that same commit in either case.

The output holds 28 artifacts. Select the smallest one that covers your task.

| Need | Artifact |
| --- | --- |
| All project commands, manual and examples | `TidalKit-<version>.zip` |
| Zig source for `zig fetch` | `tidal-<version>.tar.gz` |
| C or C++ | One of four [static SDKs](C-INSTALL.md) |
| Rust or Go | Eight [single-target archives](INSTALL-NATIVE.md) and two [portable archives](PORTABLE-DEPS.md) |
| Node.js, React or Solid | Core npm tarball, project creator and two optional adapters |
| Global CLI | `install-tidal.py` plus `tidal-kit-channels-<version>.tar.gz` with Homebrew and WinGet definitions |
| Static website and Wasm workbench | `tidal-kit-site-<version>.tar.gz` |
| Python | One of four [wheels](WHEELS.md) |
| Coding assistants | `tidal-kit.zip` containing the skill and notices |

Omit `--manylinux` to produce the same generic Linux wheels used inside the SDK for local installation. The command never publishes. The project version stays at the value in `build.zig.zon`. Keep development outputs separate from previously published assets with the same name.

## Optional GitHub provenance

The manual **Tidal checks** workflow has an `attest` input, off by default. On the default branch, enabling it records an attestation for the verified checksum list after the native, packaged and independent rebuild jobs succeed. This step requires GitHub artifact attestation support. It does not upload a release or publish to any package registry.

When a maintainer supplies an attested candidate, use a trusted GitHub CLI with network access first, then verify the actual files offline.

```sh
gh attestation verify ./candidate/SHA256SUMS --repo Aero123421/tidal-kit --signer-workflow Aero123421/tidal-kit/.github/workflows/ci.yml
./tidal verify ./candidate
```

Check the reported commit against the one you intended to install. If no attestation exists, use an independently obtained digest as described above.

## Build integration

Call `write_manifest(directory, version, revision)` in a fresh staging
directory containing the archives and their sidecars. Each sidecar contains
the lowercase digest, two spaces, the archive basename and a single LF.
Record the result of `sha256sum SHA256SUMS` from that directory in a trusted
location. Both the writer and `verify_manifest(directory, sha256=...)`
return the parsed index. Run `python3 tests/release_manifest.py` for the
offline regression tests.
