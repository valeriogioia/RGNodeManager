# Releasing RGNode Manager

The maintainer decides when to ship the macOS app and which tested commit to publish. The release tool operates locally. It never pushes a tag or uploads a ZIP. App releases use GitHub Releases. RGNode firmware, the board's updater identity and its release key belong to a separate process.

## Versions and notes

`tools/Info.plist` supplies both values that go into the application bundle. Use `CFBundleShortVersionString` for the three-part version. Increase the last number for fixes, the middle number for features, and the first for a major change. `CFBundleVersion` increases by one each time you prepare a candidate or replace it with a new build. The tag includes the version. The download filename stays fixed so the README and installed apps always use the same URL.

Record each noticeable change in [CHANGELOG.md](../CHANGELOG.md) under `## Unreleased`. Give it a `###` heading and explain what users can now do or what problem was fixed. Keep technical details in [TECHNICAL.md](../TECHNICAL.md). The release notes come directly from the dated changelog section.

### Screenshots for UI and UX changes

Every release that changes the interface or how people use the app must show those changes in the GitHub release notes. For each affected changelog entry, embed a screenshot directly below the explanation. For a changed workflow, show the key steps in order. Releases with no UI or UX changes need no screenshots.

- Use the candidate app with synthetic data. Reuse an image in `docs/screenshots/` if it still matches the candidate. Keep private details out of the images.
- Give each image descriptive alt text. Use an absolute URL pinned to the release tag so older notes keep showing the right version. Replace the tag, filename and description in this example with those for the candidate.

```markdown
![One card shows a neighbour acting as both Direct and Relay](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.2.1/docs/screenshots/TopologyDirectRelay.png)
```

## Configure the publishing Mac

Run this command once from a trusted checkout on the Mac that will sign app updates.

```sh
tools/release.py setup
```

The command installs a stable `UpdateSigner` executable in `~/Library/Application Support/RGNode Manager Publishing/`. It generates a dedicated Ed25519 key in the login Keychain under **RGNode Manager app update signing key** and saves only the base64 public key in `Ed25519.pub` beside the executable. The private key stays in the local Keychain and signer process. Keep that Keychain available for future releases. If macOS prompts for access, check the executable and item before approving.

Repeated setup reuses the same key and can restore its missing public file. It refuses to overwrite a different public key or generate a new private key when a public file already exists. Stop if the key is lost or the values disagree. Existing installations trust the original key, so replacing it requires an explicit migration plan.

`tools/build.sh` reads only the public file and inserts `RGNodeUpdatePublicKey` in the staged app's Info.plist before code signing. It leaves `tools/Info.plist` unchanged. Local builds without a public file omit the pin. Official packages require the pin and its matching Keychain item. Keep the signer, keys and cache out of Git and out of the app's resources.

## Prepare a candidate

The `main` branch is protected. It accepts changes only through a pull request and rejects direct pushes, so prepare the candidate on a `release/*` branch. Start from a clean, current `main` with the local tags up to date. Run commands from the repository root with Git, Python 3, Xcode and Swift 6 available. The examples below use 0.3.0. After creating the release branch and before running `prepare`, review the pending entries for [UI and UX changes](#screenshots-for-ui-and-ux-changes). Commit any required images and their Markdown in `## Unreleased` so the working tree is clean.

```sh
git switch main
git pull --ff-only
git fetch origin --tags
git switch -c release/0.3.0
tools/release.py status
tools/release.py prepare 0.3.0 --dry-run
swift build
swift test
tools/release.py prepare 0.3.0
```

Check the proposed edits before preparing the candidate. `prepare` increases the build number, moves pending entries under a heading such as `## 0.3.0 - 2027-01-19`, and commits the two files. It leaves `## Unreleased` ready for the next change. Use `--date YYYY-MM-DD` to specify the date. `--allow-empty` permits a version without pending entries.

If you need to change the candidate, commit the fix and its changelog entry, test it, and run the following commands. `build` folds pending fixes into the same release, preserves its date, increments the build number, and commits the result. It does not compile the app.

```sh
tools/release.py build --dry-run
tools/release.py build
```

Both commands accept `--no-commit` to leave the changes for manual review and commit. The tool also accepts a local `main`, but commits made there cannot be pushed. `--any-branch` bypasses the branch check. Neither command can replace a tagged version. To patch an older release, branch from its tag with a name such as `release/0.3`, prepare the next patch version, then bring the fix back to `main` through a pull request.

## Verify the download

```sh
tools/release.py notes
tools/release.py package
```

`package` runs `tools/build.sh` and `tools/verify.sh`, then checks the app identity, version, build and public key. The updater accepts ZIPs up to 128 MiB. The command stages three files together under `dist/releases/v0.3.0/` in a directory named for the build number and first 12 characters of the Git commit. Existing packages stay intact.

- `RGNode-Manager-macOS-arm64.zip` contains the verified app.
- `SHA256SUMS.txt` records the SHA-256 digest of that exact ZIP.
- `RGNode-Manager-macOS-arm64.zip.sig` holds the detached Ed25519 update signature.

The signature covers the UTF-8 bytes of `RGNode Manager update v1\n<tag>\nRGNode-Manager-macOS-arm64.zip\n<digest>\n`. Replace `<tag>` with the exact tag such as `v0.3.0` and `<digest>` with the 64 lowercase hexadecimal digits in the checksum file. Each `\n` represents a single LF, including the last one. The signature file contains the 64 raw signature bytes encoded as one base64 line ending in LF.

The default macOS code signature is ad hoc. Describe the macOS signature and first-open procedure accurately in the release notes. The Ed25519 update signature is required for both ad hoc and Developer ID packages.

For [Developer ID and notarization](../TECHNICAL.md), use the following sequence in place of `package` after configuring the certificate and notary profile. Only run the submission command when authorized to send the app to Apple.

```sh
SIGN_IDENTITY="Developer ID Application: Example Organization (TEAMID)" tools/build.sh
tools/verify.sh
tools/notarize.sh --submit "RGNodeManager-Notary"
tools/release.py sign
```

`sign` verifies the final `dist/RGNode-Manager.zip` again, computes a fresh checksum and signs the stapled bytes without rebuilding. Use the same command after any authorized change to the final ZIP. Move an existing package for the same commit aside first. Never reuse an earlier signature or checksum after changing the ZIP.

In the directory printed by `package` or `sign`, run `shasum -a 256 -c SHA256SUMS.txt`. Extract the ZIP and open the app on Apple Silicon running macOS 14 or later. Check the changes, first launch, identity recovery with test data, and reconnection to a test node. Resolve any blocking problems before tagging. For a revised build, repeat the package and verification steps.

## Tag and publish

From the exact tested checkout, run the following command.

```sh
tools/release.py tag
```

If the branch has advanced, use `tools/release.py tag --commit <tested-commit>`. The tag is annotated with the app version and build at that commit. Pending entries stop tagging by default. Use `--allow-unreleased` only if you have reviewed what would be omitted. Never move or reuse a release tag.

The tool prints the commands for the next steps. Review the selected branch, tag, repository and file paths before running them.

1. Push the release branch and tag through the configured `origin` remote. If the branch has already been published, you can push just the tag.
2. Open a pull request from the release branch against `main` and merge it with a merge commit. Squash and rebase merges create new commits and leave the tagged commit outside `main`.
3. Save the notes from the tagged commit using `tools/release.py notes --commit v0.3.0`. Review the text and include installation details for this build. For UI or UX changes, preview the notes on GitHub and confirm the screenshots render inline beside the relevant changes before publishing.
4. For the newest stable release, use the printed command with `--verify-tag --latest`. Attach all three files and keep their names unchanged. Wait for all uploads before publishing. If publishing an older maintenance build use `--latest=false`. For a preview use `--prerelease` in place of `--latest`. Preserve the repository visibility.
5. Open [Latest](https://github.com/valeriogioia/RGNodeManager/releases/latest) and check the selected version. Download the [ZIP](https://github.com/valeriogioia/RGNodeManager/releases/latest/download/RGNode-Manager-macOS-arm64.zip), [checksum](https://github.com/valeriogioia/RGNodeManager/releases/latest/download/SHA256SUMS.txt) and [signature](https://github.com/valeriogioia/RGNodeManager/releases/latest/download/RGNode-Manager-macOS-arm64.zip.sig) into an empty directory. Use an authorized account for a private repository. Run `shasum -a 256 -c SHA256SUMS.txt` again and compare all three files with the original package.
6. The [README](../README.md) and app use [GitHub’s permanent release links](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases). No per-release edits are needed. Check for the banner from an older app once the release is public.

Keep generated packages, certificates, credentials, private identities, keys and test profiles outside Git.
