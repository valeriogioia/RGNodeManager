# Contributing

Use English for code, user-facing text, documentation and commit messages. Follow Swift API Design Guidelines, use four spaces and add documentation comments to new functions. Keep network parsing bounded and validate every value before editing or sending it.

Run `swift build` and `swift test` from the repository root. See [TECHNICAL.md](TECHNICAL.md) for engine tests, generated vectors, packaging and distribution. Use only synthetic identities and loopback addresses in tests. Never include real destinations, keys, private network details or account data in a change or issue.

Follow [the design guide](design/README.md) for UI changes. Use short English commit messages such as `fix (settings read): Retry only missing fields`. Explain behavioral changes and tests in the pull request.

## Releases

Describe each user-visible change under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md) with a short `###` heading. The maintainer handles app version numbers, tags and GitHub Releases using the [release guide](docs/releasing.md). Leave the version fields in `tools/Info.plist` and the README download links unchanged in feature and fix pull requests.
