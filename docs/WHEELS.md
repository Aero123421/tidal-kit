# Prepare Python wheels for an index

The SDK's offline wheels use generic Linux tags that pip can install
from a local directory. PyPI requires portable Linux tags. This optional
step creates a separate wheelhouse from trusted native SDK builds.
It leaves the SDK and its wheels unchanged and never uploads files.

## Prepare the build environment

Use an x86_64 Linux runner with glibc, Python 3.12, pip and venv. Provision
auditwheel and patchelf on PATH before the offline build. For example,
given a trusted local directory with these packages and their dependencies,
run the following from the checkout.

```sh
python3 -m venv .venv-wheels
. .venv-wheels/bin/activate
python -m pip install --no-index --find-links=/path/to/tools auditwheel==6.8.2 patchelf==0.19.3.0
```

## Stage and test

Use matching native and pixel libraries in the SDK prefixes under
`dist/`. Choose a new or empty output directory.

```sh
python3 tools/prepare_wheels.py --dist dist --out wheelhouse
python3 tests/prepare_wheels.py --dist dist
```

Both commands accept repeated `--target` options. For example, add
`--target linux-x64` to both commands for a Linux x64 build alone.

| SDK prefix | Wheel platform |
| --- | --- |
| `linux-x64` | manylinux 2.17 x86_64 and its manylinux2014 alias |
| `linux-arm64` | manylinux 2.17 aarch64 and its manylinux2014 alias |
| `macos-arm64` | macOS arm64 with the SDK deployment target |
| `windows-x64` | win_amd64 |

The tool checks native headers and API symbols using the SDK packager.
For Linux, `auditwheel repair --only-plat` must accept the requested
policy. The tool verifies filename and WHEEL tags, RECORD hashes, and
the exact payload including both libraries, examples and licenses.
Any library rewrite or newly bundled dependency fails validation.
If a check fails, review the native build and dependencies before retrying.
A manylinux wheel requires glibc 2.17 or newer. Alpine Linux with musl
is outside this policy.

The test rebuilds into a temporary directory, checks offline pip selection
for each platform, and installs the matching host wheel in a clean venv
for binding and example tests. Cross-platform selection checks can't
prove runtime compatibility. Test the exact candidate on each native
runner before publication, including the oldest supported systems.

```sh
python3 tests/compat_wheel.py --wheel /path/to/matching.whl
```

## Install from the local wheelhouse

With a compatible 64-bit Python 3.9 or newer and a recent pip, try
the package in a fresh environment.

```sh
python -m pip install --no-index --find-links=wheelhouse tidal-kit
python -m tidal.examples.counter --snapshot
```

See the [Python guide](../bindings/python/README.md) for more examples.
