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

**These releases are unsigned.** Without an independent digest, omit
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

## Build integration

Call `write_manifest(directory, version, revision)` in a fresh staging
directory containing the archives and their sidecars. Each sidecar contains
the lowercase digest, two spaces, the archive basename and a single LF.
Record the result of `sha256sum SHA256SUMS` from that directory in a trusted
location. Both the writer and `verify_manifest(directory, sha256=...)`
return the parsed index. Run `python3 tests/release_manifest.py` for the
offline regression tests.
