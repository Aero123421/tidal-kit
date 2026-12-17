# Install the Tidal Kit CLI

The CLI uses the full SDK. You can install it today from an extracted SDK with [install-cli](PROJECT-CLI.md). The v2.1.0 commands below describe release assets and indexes. Check availability before using them. Building a release creates the installer, formula and manifests locally. It does not publish them.

## Linux without root

Download `install-tidal.py` and `SHA256SUMS` from the same release. Verify the digest of `SHA256SUMS` against a trusted release record before running the installer. Use Python 3.9+.

```sh
base=https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0
curl -fLO "$base/install-tidal.py"
curl -fLO "$base/SHA256SUMS"
sha256sum SHA256SUMS
grep '  install-tidal.py$' SHA256SUMS | sha256sum -c - &&
  python3 -I install-tidal.py
export PATH="$HOME/.local/bin:$PATH"
tidal --version
```

The installer checks the SDK ZIP against the SHA-256 embedded in the script. It preserves executable permissions and creates a link from `~/.local/bin/tidal` to `~/.local/lib/tidal-kit/2.1.0/tidal`. Add the export to your shell profile for future sessions. The installer leaves existing commands and versions alone.

For an offline install or an upgrade in a separate prefix, use the same release's ZIP.

```sh
python3 -I install-tidal.py --sdk TidalKit-2.1.0.zip --prefix "$HOME/apps/tidal-2.1"
"$HOME/apps/tidal-2.1/bin/tidal" --version
```

To uninstall, inspect `ls -l "$HOME/.local/bin/tidal"`, unlink the launcher if it points to this SDK, then delete the corresponding version directory. Adjust both paths if you used a custom prefix. Projects outside the SDK stay in place.

## Homebrew

After the maintainer publishes the formula to the tap, install on macOS or Linux.

```sh
brew install Aero123421/tidal-kit/tidal-kit
brew test Aero123421/tidal-kit/tidal-kit
tidal --version
```

Use `brew upgrade Aero123421/tidal-kit/tidal-kit` or `brew uninstall Aero123421/tidal-kit/tidal-kit`. The formula supplies Python 3.13 and installs the SDK in the formula's private directory. Install your chosen language toolchain separately.

## WinGet

Once the manifests reach the community index, use PowerShell on Windows x64.

```powershell
winget install --exact --id Aero123421.TidalKit --source winget
```

Open a new terminal and run `python --version` and `tidal --version`. WinGet installs a portable command with a dependency on `Python.Python.3.13`. The native launcher looks for `python.exe` on PATH. If Windows opens the Store, select the installed interpreter in Manage app execution aliases or put its directory earlier on PATH. Keep `dist\windows-x64\bin\tidal.exe` inside the SDK. Use `winget upgrade -e --id Aero123421.TidalKit` or `winget uninstall -e --id Aero123421.TidalKit`.

## Prepare and validate the release

Use the same checkout that built the final ZIP. Run from the repository root. The output directory must be new.

```sh
sdk=release/TidalKit-2.1.0.zip
python3 -I tools/cli_channels.py --sdk "$sdk" --out channels
python3 -I tests/cli_channels.py --sdk "$sdk"
```

The generator checks the ZIP member checksums, launcher sources, version and Windows executable. It embeds the ZIP digest in all three channels. Rebuild these files whenever the ZIP changes. The offline tests check a damaged ZIP, conflicting installs, release file comparison and available host launchers. Ruby syntax is checked when Ruby is installed. For schema checks, install PyYAML and jsonschema in a test environment, download Microsoft's v1.9.0 schemas, and point the tests at the local copies.

```sh
mkdir schemas
for kind in version installer defaultLocale; do
  curl -fsSL "https://raw.githubusercontent.com/microsoft/winget-cli/master/schemas/JSON/manifests/v1.9.0/manifest.$kind.1.9.0.json" -o "schemas/$kind.json"
done
python3 -I tests/cli_channels.py --sdk "$sdk" --schema-dir schemas
```

The complete release built by `tools/release.py` includes `install-tidal.py` and `tidal-kit-channels-2.1.0.tar.gz`. The tarball contains the same installer, `Formula/tidal-kit.rb` and the three manifests under `tidal-kit-channels-2.1.0/`. Add `--compare-release` to the generator command with a fresh output directory to check these files against the ZIP.

### Test before indexing

You can install directly from [the v2.1.0 channel files](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-kit-channels-2.1.0.tar.gz) before the public indexes list Tidal Kit. [Verify the archive](RELEASE-INTEGRITY.md), then extract it and rename the resulting `tidal-kit-channels-2.1.0` folder to `channels`. Run the commands from its parent directory.

The [release installation check](https://github.com/Aero123421/tidal-kit/actions/runs/50022213919) used the unmodified formula on Apple silicon and local manifests on Windows x64 with Python 3.13 already installed. Both fetched the public SDK ZIP.

On a Homebrew machine, create a local tap.

```sh
brew tap-new local/tidal-kit
tap="$(brew --repository local/tidal-kit)"
mkdir -p "$tap/Formula"
cp channels/Formula/tidal-kit.rb "$tap/Formula/"
brew install --build-from-source local/tidal-kit/tidal-kit
brew test local/tidal-kit/tidal-kit
tidal --version
```

To remove the installation and its local tap, run `brew uninstall local/tidal-kit/tidal-kit` and `brew untap local/tidal-kit`.

On Windows x64 with WinGet 1.9+, validate the local manifest directory. Installing from it requires the local manifest setting enabled by an administrator and downloads the pinned GitHub Release.

```powershell
$manifest = 'channels\manifests\a\Aero123421\TidalKit\2.1.0'
winget validate --manifest $manifest
winget install --manifest $manifest
```

Open a fresh terminal, run `tidal --version`, and check `tidal new --help` from a directory outside the SDK.

### Submit from a release tag

The reusable `.github/workflows/cli-index.yml` workflow accepts a single channel, the version without the leading `v` and the trusted SHA-256 of the release's `SHA256SUMS`. The caller must run on the matching release tag in `Aero123421/tidal-kit`. Configure required reviewers and restrict both GitHub deployment environments to release tags. Keep credentials in the corresponding environment.

* For `homebrew`, create and initialize `Aero123421/homebrew-tidal-kit`. Set `HOMEBREW_TAP_TOKEN` with contents write access to that tap and permission to update its default branch. After validation and approval, the workflow commits only `Formula/tidal-kit.rb` to the tap.
* For `winget`, first fork `microsoft/winget-pkgs` to `Aero123421/winget-pkgs`. Set `WINGET_TOKEN` for an account that can push a branch to this fork and open a pull request against the upstream repository. After validation and approval, the workflow pushes a new version branch and opens a pull request. Follow the upstream checks and review. Submission alone does not make the package available.

Both jobs verify the complete release against the supplied checksum and regenerate the exact channel files before submission. Alternatively, manually copy the tested formula to the tap's `Formula/` directory, or submit the generated `manifests/a/Aero123421/TidalKit/2.1.0/` tree through a pull request following the [WinGet contribution guide](https://github.com/microsoft/winget-pkgs/blob/master/CONTRIBUTING.md).
