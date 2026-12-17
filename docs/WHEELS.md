# Prepare Python wheels for an index

The SDK's offline wheels use generic Linux tags that pip can install
from a local directory. PyPI requires portable Linux tags. This optional
step creates a separate wheelhouse from trusted native SDK builds.
It leaves the SDK and its wheels unchanged and never uploads files.

## Prepare the build environment

Use an x86_64 Linux runner with glibc, Python 3.12, pip and venv. Provision
auditwheel and patchelf on PATH before the offline build. The publication
checks also use Twine and the Markdown extra for readme-renderer. For example,
given a trusted local directory with these packages and their dependencies,
run the following from the checkout.

```sh
python3 -m venv .venv-wheels
. .venv-wheels/bin/activate
python -m pip install --no-index --find-links=/path/to/tools auditwheel==6.8.2 patchelf==0.19.3.0 twine==6.2.0 'readme-renderer[md]==46.0'
```

## Stage and test

Use matching native and pixel libraries in the SDK prefixes under
`dist/`. Choose a new or empty output directory.

```sh
python3 tools/prepare_wheels.py --dist dist --out wheelhouse
python3 -I -m twine check --strict wheelhouse/*.whl
python3 -I tests/prepare_wheels.py --dist dist --render
```

The two Python scripts accept repeated `--target` options. For example,
add `--target linux-x64` to both scripts for a Linux x64 build alone.
Twine checks metadata. The separate `--render` check renders the actual
Markdown description that goes to PyPI.

| SDK prefix | Wheel platform |
| --- | --- |
| `linux-x64` | manylinux 2.17 x86_64 and its manylinux2014 alias |
| `linux-arm64` | manylinux 2.17 aarch64 and its manylinux2014 alias |
| `macos-arm64` | macOS 13+ arm64 for the current SDK |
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
for each platform at the Python 3.9 minimum, and installs the matching
host wheel in a clean venv for binding and example tests. The examples
include the [PyPI quick start](../bindings/python/WHEEL.md). Cross-platform selection checks can't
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


## Configure PyPI Trusted Publishing

The PyPI distribution is `tidal-kit`. The import name is `tidal`. For a
first release, the maintainer with a verified PyPI account and two-factor
authentication can add a [pending GitHub publisher](https://pypi.org/manage/account/publishing/).
For an existing project, its owner adds the publisher in the project's
Publishing settings. Confirm that the project name is available or already
belongs to the team before starting the workflow.

| PyPI setting | Value |
| --- | --- |
| Project | `tidal-kit` |
| Owner | `Aero123421` |
| Repository | `tidal-kit` |
| Workflow filename | `publish.yml` |
| Environment | `pypi` |

Create the matching GitHub environment with release approval and tag
protection. Only the publishing job needs `id-token: write` for the
PyPI exchange. Use the four verified wheels from the release artifact.
Keep generic SDK wheels out of the upload directory. The publisher
uses GitHub's OIDC identity and needs no stored PyPI token.

After publication, smoke-test the uploaded version from a new virtual
environment outside the checkout.

```sh
python -m pip install --only-binary=:all: --no-cache-dir tidal-kit==2.1.0
python -m pip check
python -m tidal.examples.counter --snapshot
python -m tidal.examples.snippets --snapshot --filter meeting
```

Expect a counter at zero and the selected **Meeting notes** snippet.
