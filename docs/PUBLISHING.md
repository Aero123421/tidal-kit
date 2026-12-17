# Publish Tidal Kit

[Install the SDK](INSTALL.md) · [Build and verify the release](RELEASE-INTEGRITY.md) · [Native registry packages](REGISTRY-NATIVE.md) · [CLI installers](CLI-INSTALL.md)

A release starts with one reviewed source commit on the default branch. The [publishing workflow](../.github/workflows/publish.yml) checks the tag against that commit, uses the SDK from a successful manual [CI](../.github/workflows/ci.yml) run on that exact revision, and compares the four host reports to the packaged manifest. If no complete rehearsal is available it runs the native jobs, independent rebuild, downloaded SDK checks, browser tests and JavaScript consumers before publication. A normal branch push has read-only checks. Pushing a matching version tag starts a **public release**.

## Before tagging

1. Protect `main`, release tags, and the `release` deployment environment. Require a reviewer and restrict deployments to release tags. Protect each enabled destination's environment too. Review workflow changes before accepting a deployment. The workflow checks the source ancestry but cannot configure these rules.
2. Verify [the package versions](../tools/versions.py), changelog, target support, site badge and install examples. Run **Tidal checks** manually on the candidate branch with `attest` off. Download the resulting `sdk` artifact. Compare the four host reports with the [host checklist](HOST-CHECK.md). Keep the checksum and run ID with your release records.
3. Start with only the channels that have owners and working credentials. The repository variable `TIDAL_CHANNELS` is a space-separated list, for example `pypi pages`. With it unset a tag publishes GitHub assets and the Go module. The other channels are opt-in. Configure GitHub Pages to use GitHub Actions before enabling `pages`.
4. If any check fails, fix the source and repeat the rehearsal. Use a new version if a release tag or an immutable package already exists.

| Channel | Environment | First publication |
| --- | --- | --- |
| GitHub Releases | `release` | GitHub Actions needs contents write, attestations write and an OIDC token. No separate registry credentials. |
| Go | `go` | Allow Actions to add `bindings/go/v2.1.0`. It points to a [distribution commit](REGISTRY-NATIVE.md#stage-the-release) with four native targets, leaving the source branch unchanged. |
| PyPI | `pypi` | Configure [a pending trusted publisher](WHEELS.md#configure-pypi-trusted-publishing) for `tidal-kit`. |
| npm | `npm` | Establish ownership of all four names. Configure each package to trust the workflow after the initial upload. |
| crates.io | `crates` | Have a verified owner publish the staged crate once. Configure trusted publishing for subsequent versions. |
| Website | `github-pages` | For a main-only environment, use [Publish documentation](WEBSITE.md#publish-with-a-searchable-manual) and omit `pages` from `TIDAL_CHANNELS`. The separate tag channel requires allowed release tags and deploys the release archive without the hosted manual. |
| Homebrew | `homebrew` | Create the maintainer tap and add its write credential as `HOMEBREW_TAP_TOKEN` in the environment. |
| WinGet | `winget` | Prepare a fork and `WINGET_TOKEN` as described in [CLI installation](CLI-INSTALL.md). Submission opens a public PR for Microsoft review. |

For trusted publishing use repository **Aero123421/tidal-kit**, workflow filename **publish.yml** and the exact environment name in the table. Keep secrets in the corresponding environment only. Use a GitHub-hosted runner. Never paste a token into a command transcript, issue or project file.

## Release from a clean checkout

The examples assume Bash, a current GitHub CLI with `gh attestation`, and an authenticated maintainer. Check the commit against the green rehearsal before tagging. Do not push all local tags.

```sh
git fetch origin main
git switch --detach origin/main
git status --short
git log -1 --oneline
python3 -I tools/versions.py
```

Once the commit is approved, tag precisely that revision. Do not move a published tag.

```sh
git tag -a v2.1.0 -m "Tidal Kit 2.1.0" HEAD
git push origin refs/tags/v2.1.0
```

The release job signs the provenance of `SHA256SUMS`, publishes the artifacts and downloads them again before the next jobs may run. Individual applications are not platform code-signed. Check the GitHub Actions summary and the digest in the release notes.

## Bootstrap a registry that requires an existing owner

Use a checkout of the exact release tag and a fresh destination. Run the following in one shell with a current GitHub CLI. For 2.1.0, compare the checksum with the [verified build](https://github.com/Aero123421/tidal-kit/actions/runs/50013220857) and [publication record](https://github.com/Aero123421/tidal-kit/actions/runs/50020935555).

```sh
test "$(git rev-parse HEAD)" = 6f88344f8d5478e44c3180826996717a231c3d51 || exit 1
TRUSTED_DIGEST=dc55336b5b6d6795c9a95ef0c13031282d3c1098e52786aa0dac25f11b3078f1
stage=$(mktemp -d)
gh release download v2.1.0 --repo Aero123421/tidal-kit --dir "$stage/assets"
gh attestation verify "$stage/assets/SHA256SUMS" --repo Aero123421/tidal-kit \
  --signer-workflow Aero123421/tidal-kit/.github/workflows/publish.yml --source-digest "$(git rev-parse HEAD)"
python3 -I tools/publish_plan.py verify "$stage/assets" --revision "$(git rev-parse HEAD)" --sha256 "$TRUSTED_DIGEST"
```

**npm.** Use a two-factor protected maintainer account. Verify each name and package on npm before uploading anything. The following produces a plan and a dry run. It rejects a version whose published SHA-512 differs and places the core before its dependents.

```sh
npm whoami
python3 -I tools/publish_plan.py npm "$stage/assets" --revision "$(git rev-parse HEAD)" --sha256 "$TRUSTED_DIGEST" > "$stage/npm-plan"
while IFS= read -r file; do
  npm publish --dry-run --ignore-scripts --access public "$stage/assets/$file"
done < "$stage/npm-plan"
```

After reviewing the tarball contents and names, run the loop again without `--dry-run` to make each package public. Complete npm's owner prompts. Configure trusted publishing for `tidal-kit`, `create-tidal-kit`, `tidal-kit-react` and `tidal-kit-solid`. The workflow requires npm 11.5.1 or newer and uses no permanent npm token.

**crates.io.** Use a verified account. Prepare the crate from the tagged checkout and the reviewed SDK, then inspect its package list. The checkout's regular Cargo manifest blocks publishing a binding without the libraries.

```sh
unzip -q "$stage/assets/TidalKit-2.1.0.zip" 'tidal-kit/dist/*' -d "$stage"
python3 -I tools/registry_native.py rust "$stage/crate" --dist "$stage/tidal-kit/dist"
(cd "$stage/crate" && cargo package --list && cargo publish --dry-run)
```

Once reviewed, run `cargo publish` inside that staged crate using your own login. Configure trusted publishing before enabling the automated `crates` channel. Retain the builder's Cargo version. A changed archive checksum blocks retries, even if the version string matches.

## Resume and check

For a single destination, select the **tag** as the workflow ref. For example, after setting up PyPI run the following.

```sh
gh workflow run publish.yml --ref v2.1.0 -f channel=pypi
```

`check` performs a full rehearsal without uploading packages. `github` publishes just the GitHub Release. `enabled` includes GitHub, Go and the channels configured in the repository variable. Individual jobs run again only after checking the exact GitHub release against the new build. If an upload left a draft, review the draft and compare its files manually before continuing. No workflow replaces existing release assets. The Go job checks both tree and parent for an existing tag.

Run a post-publication check from a fresh Linux host with the corresponding tools. These tests use public registries and execute downloaded code. Confirm the package owners and reviewed version first.

```sh
python3 -I tests/live_registry.py npm --attempts 6 --delay 45
python3 -I tests/live_registry.py pypi --attempts 6 --delay 45
python3 -I tests/live_registry.py crates --attempts 6 --delay 45
python3 -I tests/live_registry.py go --attempts 6 --delay 45
```

Check the Pages URL from the deployment job and both language modes. Confirm the tap installation and wait for the WinGet PR to merge before listing them as available. If a published file is wrong, pause downstream jobs, communicate the affected version and publish a corrected patch release. Do not retag a cached Go module or overwrite a public asset.
