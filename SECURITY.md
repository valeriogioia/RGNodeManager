# Security Policy

RGNode Manager stores a private LXMF identity, can hold a firmware signing key and installs signed app updates. Reports about any of these are welcome.

## Supported versions

Fixes go into the `main` branch and the next release. Only the [latest release](https://github.com/valeriogioia/RGNodeManager/releases/latest) is supported. Older builds, including the 0.1 and 0.2 previews, receive no fixes.

## Report a vulnerability

Use [private vulnerability reporting](https://github.com/valeriogioia/RGNodeManager/security/advisories/new) on GitHub. Keep the details out of public issues, pull requests and discussions until a fix is available.

Include the following where you can.

- The app version and build from **About RGNode Manager**, or the commit you built.
- The macOS version and how the app reaches Reticulum: TCP servers, a local instance or a USB RNode.
- The steps to reproduce the problem and what an attacker gains.
- A proof of concept that uses synthetic identities and loopback addresses.

Never send real private identities, signing keys, passphrases, node addresses or network details. Replace them with test values.

This project has a single maintainer who answers as time allows. You will get a reply once the report has been read, and credit in the release notes if you want it.

## Scope

In scope:

- The macOS app in `Sources/` and the embedded engine in `Engine/`.
- Storage of the LXMF identity and firmware signing key in Keychain or encrypted files.
- Parsing of data received from the network, a node or GitHub.
- App update checks, download, signature verification and installation.
- Firmware update preparation, signing and transfer.
- The build and release tools in `tools/`.

Out of scope here:

- RGNode firmware. Report it to the [RGNode project](https://github.com/lucamartinetti/RGNode).
- Reticulum and LXMF. Report them to [their maintainer](https://github.com/markqvist/Reticulum).
- Python, cryptography and the other bundled components, unless the way Manager uses or packages them causes the problem. See [NOTICE](NOTICE).

## Verify a download

Each release publishes `SHA256SUMS.txt` next to the app ZIP. Download both into an empty directory and run `shasum -a 256 -c SHA256SUMS.txt`.

Builds are ad hoc signed and have not been notarized by Apple, so macOS cannot confirm the developer. The [README](README.md#download-and-install) explains the first launch. In-app updates are checked against the Ed25519 update key pinned in the installed app. See [TECHNICAL.md](TECHNICAL.md) for details.

## Firmware release public key

The maintainer signs RGNode firmware bundles with a dedicated Ed25519 release key. Its public half is in [docs/RGNode-release.pub](docs/RGNode-release.pub) as 64 lowercase hexadecimal digits, the same format as **Copy public key** in the app and **Release key 1** in RGNode Setup.

```text
a4258bc58d8e4ccb079c1400dc1c971edb055784ccc0ea9e4de33cfde61b7cbf
```

This key is separate from the LXMF identity and from the app update key. The private half stays offline in an encrypted backup and is never stored in this repository.
