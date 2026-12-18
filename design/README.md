# RGNode Manager design

Use [Identity](Identity.png), [Reticulum Connection](Connection.png) and [Node settings](Settings.png) as visual references. These images show synthetic data. Shared components live in `Sources/RGNodeManager/Kit.swift`.

Keep the radio mast artwork, dark indigo canvas, coral primary actions and cyan links. Use SF Symbols for radio, identity and connection actions. Pair status colors with text or icons. The window supports a minimum content size of 940 × 620 points. All controls must remain reachable there.

Show the updater and node addresses separately. Preserve the editable draft during partial reads. Mark unverified cache entries and unsupported fields. Passwords must never appear in a review sheet or screenshot.
