# Contributing

Use English for code, user-facing text, documentation and commit messages. Follow Swift API Design Guidelines, use four spaces and add documentation comments to new functions. Keep network parsing bounded and validate every value before editing or sending it.

Run `swift build` and `swift test` from the repository root. See [TECHNICAL.md](TECHNICAL.md) for engine tests, generated vectors, packaging and distribution. Use only synthetic identities and loopback addresses in tests. Never include real destinations, keys, private network details or account data in a change or issue.

## Design and interaction

Start with the [macOS design system](design/DesignSystem.md). Open [the interactive catalog](design/RGNodeManager-macOS.html) locally to compare components and states. Check the [original boards](design/README.md) for layout and the linked SwiftUI views for current behavior.

1. **Find the existing pattern.** Match the screen’s hierarchy, wording, keyboard behavior and failure states. For a screen without a mockup, use the closest existing flow and identify it in the pull request.
2. **Reuse before extending.** Compose the controls in [Kit.swift](Sources/RGNodeManager/Kit.swift) and the existing feature views. Use named colors, shared sizing rules and native macOS controls. Avoid redrawing, copying or locally restyling a shared control. A new combination of existing views can stay in the feature.
3. **Explain any new component or variant.** Show the case the current API cannot handle, the closest alternative you tried and the screens that need it. Provide concrete before and after examples. Extend the shared component when it can express the new state cleanly. Document its intended use, states, accessibility and sizing in the design guide and catalog. Include a [native example](TECHNICAL.md#design-reference).
4. **Keep the design handoff separate.** Put reference changes under `design/` in their own `docs (design): ...` commit. Keep production code and behavior tests in a separate commit. Preserve designer-owned files and unrelated work.

For example, use the existing `Entry(options:)` variant for a local list of choices. For a board setting, add a `Field` to the appropriate `Block` so [EditorField](Sources/RGNodeManager/Editor.swift) preserves validation, cache status and draft handling. A different label or icon alone does not justify a new style.

### Evidence for a UI pull request

- Link the screen and state. Attach screenshots for each changed screen using synthetic data, including the affected loading, empty, error or recovery states. Keep secrets and personal details out of the screenshots.
- Check **940 × 620**, **1120 × 710** and a roomy window such as **1280 × 860**. Confirm that actions remain reachable, including with a long name, a message banner or a partial read.
- Check keyboard navigation, focus, VoiceOver, Reduce Motion and text legibility. Explain any untested case. Keep warnings and progress understandable without color.
- Add tests for changed behavior. Keep the distinction between local preferences and changes sent to a board clear, including how to cancel or go back.

## Pull requests

Every change reaches `main` through a pull request. The branch is protected and rejects direct pushes, force pushes and deletion. Work on a branch in your fork, or in the repository if you have write access, and open the pull request against `main`. No approving review is required, and the maintainer merges.

Use short English commit messages such as `fix (settings read): Retry only missing fields`. Explain behavioral changes and tests in the pull request. The [pull request template](.github/pull_request_template.md) includes the design checks.

## Releases

Describe each user-visible change under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md) with a short `###` heading. The maintainer handles app version numbers, tags and GitHub Releases using the [release guide](docs/releasing.md). Leave the version fields in `tools/Info.plist` and the README download links unchanged in feature and fix pull requests.
