## Change

<!-- Explain the user-visible result, the affected flow and any related issue. -->

## Verification

<!-- Include the commands and results. Name any checks you could not run. -->

- [ ] `swift build` and `swift test` pass from the repository root.
- [ ] Tests cover the behavior that changed. Protocol changes include reference vectors where relevant.
- [ ] User-visible changes are recorded under Unreleased. Version and release files remain with the maintainer.
- [ ] The change, screenshots and logs contain no private data, credentials or real node details.

## Design review

<!-- For UI or interaction changes. Otherwise remove this section. See CONTRIBUTING.md and design/DesignSystem.md. -->

**Reference and reuse**

<!-- Link the screen and state, or name the closest reference if a mockup is missing. List the shared controls reused. -->

**Screenshots**

<!-- Attach synthetic examples of each changed screen and relevant intermediate or error states. -->

- [ ] The change uses the existing controls, color roles and layout rules.
- [ ] Minimum (940 × 620), default (1120 × 710) and roomy (1280 × 860) windows keep the actions reachable.
- [ ] Keyboard focus, shortcuts, VoiceOver, Reduce Motion and non-color status cues have been checked.
- [ ] Loading, partial data, validation, cancellation and recovery preserve drafts and make the target clear where applicable.

**New component or variant, if any**

<!-- Show why existing components fall short. Include before and after examples, the shared implementation and the separate docs (design) commit for the guide, interactive catalog and native example. -->
