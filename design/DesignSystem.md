# RGNode Manager design system

[Interactive catalog](RGNodeManager-macOS.html) · [SwiftUI kit](../Sources/RGNodeManager/Kit.swift) · [Screen library](#screen-library) · [Contributor rules](../CONTRIBUTING.md#design-and-interaction)

Open **RGNodeManager-macOS.html** in a browser from a local checkout. It works offline. Press `/` to find a component or screen, Return to open a match and Escape to clear the filter or close an enlarged image. Copy examples and color values directly from the catalog. On GitHub, use this page to review the same rules and native examples.

The [original boards](README.md) establish the visual direction. This guide specifies the current interactions and links to the views that implement them. Use the current SwiftUI source for control APIs, labels and availability. Keep explorations separate until approved.

## Start with the task

| What the user needs | Reuse | Preserve |
| --- | --- | --- |
| Take the next step | `Action` with `TapStyle.Kind.primary` | One clear next decision. Show why it is unavailable. |
| Test a server or repeat a read | `Action` with `.outline`, `TestIndicator` or `ReadHeader` | A TCP test measures server reachability. Only a reply verifies the board route. |
| Copy an address | `AddressRow` and `IconTap` | Compact display is allowed. Copy and announce the full public value. |
| Edit a local value | `Caption`, `Entry`, `Note` | Keep a visible label, a useful accessibility label and a correction near the input. |
| Add a node setting | [`Field` and `Block`](../Sources/RGNodeManager/Settings.swift) with [`BlockView` and `EditorField`](../Sources/RGNodeManager/Editor.swift) | Use the schema for validation, grouping and encoded size. Keep the model’s availability and draft logic. |
| Navigate or choose a node | `SideRow`, [`SavedNodeMenuItems` and `SavedNodeList`](../Sources/RGNodeManager/SavedNodes.swift) | Honor unsaved changes and active operations. Preserve a route back without saving a connection. |
| Group or separate content | `Heading`, `Band`, `Line`, `RailLine` | Use a heading for the page and bands for sections. Keep reading order and accessible headings. |
| Show a measurement | [`TelemetryChart` and `TelemetryChoice`](../Sources/RGNodeManager/TelemetryChart.swift) | Keep the unit, sampling time, selected node and missing data explicit. |

### Actions

![Native controls for review, read, add, copy, discard and returning to the editor](kit/Actions.png)

Use primary coral for the decision that advances the current task. An outlined command acts on the current context. Use `.link` for lighter actions such as **Add node**, `.muted` for **Discard**, and `.dark` on a light band such as **Test all**. Use `IconTap` for a familiar action with a clear hint. For a menu or custom button label, reuse `TapStyle`. Keep hover, pressed, disabled and Reduce Motion behavior in the shared style.

```swift
Action("Review changes", "", .primary, 39) {
    m.panel = .review
}
.disabled(!m.readyToSend || m.connecting)
.keyboardShortcut("s")
```

The example assumes the editor’s `Manager` environment object. ⌘S opens review. Sending needs a separate **Send via LXMF** decision. macOS owns standard alerts, file panels, menus and Settings shortcuts.

### Fields

![Native LoRa block with a changed value, cached field, invalid TX Power and unsupported field](kit/Fields.png)

For a local text field use `Entry(title:text:)`. Supply `options` for the menu variant, `mono` for addresses or `secret` for protected input. For board fields, let `EditorField` supply these choices. It keeps remote data, drafts, saved secrets and the current read separate.

| State | Visible treatment | Interaction |
| --- | --- | --- |
| Waiting / missing | **Waiting for reply…** or **Not received** | Leave space for the reply. Never guess a default. |
| Cached | **Cached** and reduced opacity | Keep the last value read-only until verified. |
| Unsupported | **Unavailable on this node** | Exclude it from editing and sending. |
| Focused | Cyan edge | Retain keyboard focus through validation. |
| Changed | Coral edge and section dot | Preserve the draft during partial reads and retries. |
| Invalid | Amber edge and explanation | This takes priority over changed and focused borders. Block review until corrected. |
| Saved secret | Protected blank input and explicit clear option | Review says **Saved**, **Empty**, **Updated** or **Clear saved value**. Never display either password. |

### Navigation and feedback

![Setup selection and node sidebar states with an abbreviated sample address](kit/Navigation.png)

Selection has a leading bar. A check indicates a completed setup step, a clock indicates missing fields and a dot means edits. Keep these states independent. Preserve the active node when switching sections. Show the friendly name and the address where a mistaken destination matters.

Keep the first-node setup flow in the main window. After setup, use **Nodes** to switch boards and the gear to open [Settings](RGNodeManager-macOS.html#settings). Open **Local identity** and **Connection** in the same [Settings window](../Sources/RGNodeManager/SettingsWindow.swift) from every entry point. They apply to all saved nodes on this Mac. Opening Settings must preserve the main window’s selected node, section and draft.

![TCP test outcomes and an incomplete settings read with a retry action](kit/Status.png)

Use an indeterminate indicator for discovery. Use counts or measured progress only when a total exists. During a partial read, let the user retry just the missing fields. Keep drafts on verified fields. Use [`Manager.canNavigate`, `problem` and `readyToSend`](../Sources/RGNodeManager/Model.swift) to gate commands consistently in menus, buttons and shortcuts.

Keep **Sending changes → Waiting for node → Checking settings → Confirming settings** visible as distinct stages. A disconnect during restart may be expected. Show **Settings confirmed** only after confirmation. If the result is unknown, show **Changes unconfirmed** and a way to read again.

### Telemetry charts and counters

The [battery chart](../docs/screenshots/Telemetry.png) shows an instantaneous reading. A cumulative count needs a different treatment. For example, five CRC errors followed by five more readings of the same count represent no additional errors. Use [TelemetryPlot](../Sources/RGNodeManager/TelemetryChart.swift) for both forms. In [Radio health](../docs/screenshots/TelemetryRadio.png), draw an amber bar for each measured hourly error count and a point for zero. Leave an unmeasured hour empty. The adjacent line shows how often a queued frame found the channel busy.

- [Reply route and firmware](../docs/screenshots/TelemetryRoute.png) belong to the same reply as the overview. Show the next-hop prefix in eight monospaced digits or **Direct** when the reported value is zero. Use the same `TelemetryMeter` as channel activity when a block total is known.
- [Network activity](../docs/screenshots/TelemetryNetwork.png) uses the selected period for both lists. A chart showing hourly changes must state its range when the accompanying number is a total since restart.
- [Counter history](../docs/screenshots/TelemetryHistory.png) keeps each received value in its original time position. Split the line at a reset or a missing measurement. Keep the last successful sample visible after a [timeout](examples/TelemetryPartial.png).
- Keep menu choices, timestamps and counts legible at the minimum window width. Use text labels and accessible values for marks, units and missing states.

### Topology in Neighbours

A Mac can reach a board over TCP in one hop while that board hears the same identity through a radio relay. Use two diagrams so a forwarded announcement never looks like a detour in the current request.

- **[Combined](../docs/screenshots/NeighbourTopology.png)** is the initial view. Stack compact versions of both diagrams, each with its own time and refresh action. Keep the route usable when [radio collection is off](../docs/screenshots/TopologyRadioOff.png). Mark [partial radio data](../docs/screenshots/TopologyPartial.png) independently. Switching to List preserves the selected mode.
- **[Active route](../docs/screenshots/TopologyActive.png)** uses [ManagerRouteDiagram](../Sources/RGNodeManager/ManagerRouteDiagram.swift). Point the request toward the board and the reply toward this Mac. Label each direction and its hop count. Dash a path when it spans multiple hops or has an unknown length. [Omit a missing direction](../docs/screenshots/TopologyReplyOnly.png). After a [failed request](../docs/screenshots/TopologyIndirect.png), show the previous successful exchange and its timestamp with a warning. Reuse [RouteField](../Sources/RGNodeManager/TelemetryRoute.swift) for the interface, hop count, next hop and time.
- **[Radio observations](../docs/screenshots/NeighbourNamesTopology.png)** uses [NeighbourTopology](../Sources/RGNodeManager/NeighbourTopology.swift). Place the receiver above the distance bands. Give every observed last link its own arrow pointing up to the receiver. Route inferred hops to their next card with dotted lines. Keep unknown relays separate for each announcement. Count only direct identities as neighbours. Keep the filter, zoom and selection controls in both sizes. Use one button for the [whole neighbour card](../docs/screenshots/TopologyDeviceCompact.png), including the header. Match the selection border and fill to the outer rounded rectangle.
- **[Neighbour roles](../docs/screenshots/TopologyRoles.png)** use [NeighbourRoleLabel](../Sources/RGNodeManager/NeighbourRole.swift) in both topology sizes. Keep the 12 pt role and the adjacent `info.circle` in one hover target. Change both from pale to ice on hover. Show one sentence about the observed announcements 34 pt above the pointer to keep the name visible, within the graph edges. The standard help tag cannot anchor above the cursor. Keep this overlay at text size 13 pt at every zoom level, ignore pointer events and include the same explanation in the accessibility hint.
- **[Neighbour details](../docs/screenshots/NeighbourSidebar.png)** opens to the right of **Combined** and **Radio observations**. Details below a tall diagram fell outside the visible window. Use [NeighbourSidebar](../Sources/RGNodeManager/NeighbourSidebar.swift) with a fixed heading and close button above an independent scroller. Reserve 320–380 pt if at least 680 pt remain for telemetry. Otherwise [overlay the right edge](../docs/screenshots/NeighbourSidebarCompact.png) and keep the selected card in view. Let users pan to other neighbours. Leave List details inline.
- **[Relayed readings](../docs/screenshots/NeighbourSidebarRelay.png)** name the measured last hop. Keep the identity, device and relay copy actions distinct. Use the expanded [TelemetryChoice](../Sources/RGNodeManager/TelemetryChart.swift) for alternate observations. Use [SignalIndicator](../Sources/RGNodeManager/SignalIndicator.swift) with an inline value and accessible text rating. Stack the readings and show one row per statistic. Omit the SNR column for Bluetooth. Preserve missing readings, single-sample guidance and the current spreading factor caveat.
- **[Selected announcement](../docs/screenshots/TopologyPath.png)** uses the same graph in Combined and Radio observations. When several branches share a last relay, a thin line alone is hard to follow. Use `NeighbourDiagram.Item.emphasis(for:)` and `Arrow.isOnPath(_:)` to trace the exact observation. Keep the origin coral, outline the receiver and relay cards in `TelemetryPalette.path` and mute other branches without moving or disabling them. Draw the selected arrows last. Use dashed cyan for inferred segments, a solid final arrow for LoRa and [dashed violet for Bluetooth](../docs/screenshots/TopologyPathBluetooth.png). Give the receiver an accessible path description. Restore full contrast when the selection clears.
- **Selection** follows the highlighted card. Press Escape, click × or activate it again to close its details, including after choosing an alternate reading. On cards with two selectable radio rows, activating the other row switches readings. Keep the info icon inside the existing button and preserve keyboard activation.
- **[Crowded bands](../docs/screenshots/TopologyHops.png)** use [NeighbourDiagram](../Sources/RGNodeManager/NeighbourDiagram.swift) to stagger cards across two rows at the same distance. Keep one clear vertical lane per card, with separate arrowheads. Bend wires only between bands. Start at Fit. If an identity is also heard through a relay, keep its direct card and offer the other readings in **Observation** in the sidebar.
- **[Direct apps](../docs/screenshots/TopologyDevice.png)** keep **Direct** visible. If the board reports a host, put **Device ·** and its name or shortened identity below the app name. Keep the line in [Combined](../docs/screenshots/TopologyDeviceCompact.png). The host adds no hop. Include its full identity in the accessible label and tooltip.
- **[Direct · Relay](../docs/screenshots/TopologyRelayMedia.png)** uses one card when the same full identity appears as a direct neighbour and a last relay. Keep both roles visible in [Combined](../docs/screenshots/TopologyHops.png). Attach incoming paths to that card and draw one arrow to the receiver per medium. Select the card to inspect the direct announcement. Each origin keeps the signal from its own observation. For [two media](../docs/screenshots/TopologyRelayMedia.png), show the name once and label each medium with its own roles. Each direct reading must be independently selectable. Preserve the separate observations in List.

### Signal indicators

Use [SignalIndicator](../Sources/RGNodeManager/SignalIndicator.swift) for the latest neighbour reading in List and Topology. Pair the five colored segments with a text rating and the original value and unit. [The native example](../docs/screenshots/NeighbourSignal.png) shows an SF8 reception. [The unknown-factor example](../docs/screenshots/NeighbourSignalUnknown.png) retains the SNR value without a rating. Explain that the present spreading factor may differ from the setting used at reception. With one sample, avoid suggesting stability. For Bluetooth, omit the SNR rating.

## Visual roles

Use the [named SwiftUI colors](../Sources/RGNodeManager/Kit.swift) in app code. The values below support comparison with design files. The app uses one dark appearance.

| Role | SwiftUI | sRGB |
| --- | --- | --- |
| Canvas and sidebar | `.base`, `.sidebar` | `#19192F`, `#15152A` |
| Primary and secondary text | `.white`, `.pale` | `#FFFFFF`, `#C2C5E1` |
| Input background and edge | `.navy`, `.border` | `#11223D`, `#275783` |
| Section strip and separator | `.strip`, `.fine` | `#E2E3EA`, `#444966` |
| Primary action, selection, edits | `.coral` | `#F14161` |
| Links, addresses, focus, progress | `.ice` | `#70D7FF` |
| Success and warning | `.ok`, `.amber` | `#81ED9C`, `#FFC362` |

Use `TelemetryPalette` and `telemetryInset()` for charts and measurements. Keep chart accents local to telemetry. Use the [mast artwork](../Art/Mast.png) and radio symbols such as `antenna.radiowaves.left.and.right`. Avoid satellite imagery. Decorative artwork is hidden from VoiceOver and ignores pointer events.

### Type and dimensions

Use the macOS system font. `Heading` uses bold 31/37 pt, `Band` bold 19/22 pt, `Caption` medium 14/17 pt and `Entry` regular 15/17 pt in standard/roomy layouts. `Note` uses 14 pt. Use monospaced text for addresses and monospaced digits for changing counts. Preserve meaningful labels when space is tight.

| Content size in points | Header | Band | Entry | SideRow | Gap between rows / blocks | Native example |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Minimum 940 × 620 | 60 | 37 | 34 | 31 | 8 / 12 | [Short](kit/SizesShort.png) |
| Default 1120 × 710 | 60 | 43 | 38 | 36 | 12 / 22 | [Default](kit/SizesDefault.png) |
| Roomy example 1280 × 860 | 70 | 50 | 45 | 44 | 19 / 30 | [Roomy](kit/SizesRoomy.png) |

Read `@Environment(\.managerSize)` in the main content area. Short means height below 680 pt. Roomy needs width ≥ 1220 and height ≥ 790 pt. Use `size.railWidth` for the sidebar, 24.8% of content width bounded to 262–346 pt. Keep the node editor’s 28 pt horizontal inset, 16 pt column gap, 6 pt label gap and scrollable middle. Use the existing 520 pt node sheets and 740 pt app Settings layout for those contexts. Preserve the footer at minimum size, including while a banner is visible.

## Screen library

| Reference | Implementation | What to keep |
| --- | --- | --- |
| [First launch](../docs/screenshots/Identity.png) | [Welcome](../Sources/RGNodeManager/Shell.swift) | Offer creation or recovery and storage for the identity shared by every node. |
| [Identity and release key setup](../docs/screenshots/ReleaseKey.png) | [IdentityDetails](../Sources/RGNodeManager/IdentityDetails.swift) | **Updater 1** is the Mac’s LXMF address. **Release key 1** is the public firmware key. Keep backup and recovery actions available. |
| [Reticulum setup](../docs/screenshots/Connection.png) | [Connections](../Sources/RGNodeManager/Connections.swift) | Let users test TCP servers, Local instance or LoRa USB before continuing to the first node. |
| [Add node](../docs/screenshots/Add.png) | [NodeDetailsFields](../Sources/RGNodeManager/NodeDetails.swift) | Ask for **Telemetry Address (LXMF)** only. Never ask for Node Hash. **Friendly name** is local and optional. |
| [Node settings](../docs/screenshots/LoRa.png) | [SettingsView](../Sources/RGNodeManager/Editor.swift) | Separate the name on the board from its local label. Preserve the 268-byte limit, status, draft and destination. |
| [Review](../docs/screenshots/Review.png) | [PanelView](../Sources/RGNodeManager/Editor.swift) | Compare before and after, explain the restart, offer **Keep editing** and protect active operations. |
| [Topology](../docs/screenshots/NeighbourTopology.png) | [NeighbourPanel](../Sources/RGNodeManager/NeighbourPanel.swift) | Default to Combined. Show independent timestamps for the last telemetry exchange and the radio tables. |
| [Telemetry](../docs/screenshots/Telemetry.png) | [TelemetryPanel](../Sources/RGNodeManager/TelemetryPanel.swift) | Keep the previous successful reading while waiting. Missing measurements leave gaps. Export the selected node’s history. |
| [Board firmware](../docs/screenshots/Firmware.png) | [FirmwarePanel](../Sources/RGNodeManager/FirmwarePanel.swift) | Show the hop count and first interface. Warn about indirect routes and explain the packet interval for radio relays. Keep confirmation, stop and quit protections. See [radio progress](examples/FirmwareRadio.png) and [route recovery](examples/FirmwareRouteUnavailable.png). |
| [Settings → General](kit/AppSettings.png) | [AppSettings](../Sources/RGNodeManager/AppSettings.swift) | The gear and ⌘, open Settings. Keep the app version, update checks, last check time and release notes together. Ask before downloading. If a check fails, [explain the error](examples/UpdateUnavailable.png) and offer [Try again](examples/RetryUpdate.png) in the banner. |
| [Settings → Local identity](kit/IdentityPane.png) | [IdentityDetails](../Sources/RGNodeManager/IdentityDetails.swift) | ⌘I opens this tab. Reuse setup controls for storage, backups, copying public values and managing the firmware release key. |
| [Settings → Connection](kit/ConnectionPane.png) | [Connections](../Sources/RGNodeManager/Connections.swift) | ⌥⌘, opens this tab. Keep the connection draft across tabs. Ask before discarding it on cancel or close. Save the link only after a successful connection. |

## Reviewing changes

- Use plain English and specific verbs. Say whether a change affects this Mac, all saved nodes or the selected board. Use Reticulum for the network and LXMF for the exchange and delivery address.
- Keep keyboard access, visible focus, menu shortcuts and safe cancellation. Test Tab and Shift-Tab order, Return, Escape and the relevant ⌘ shortcuts. Avoid assigning the default action to a destructive choice.
- With VoiceOver, check headings, accessible control names, selected states, progress and errors. Pair color with text or a recognizable symbol. Check Reduce Motion, Increase Contrast and larger text. Keep errors readable without hover.
- Include synthetic screenshots of changed states. Exclude real addresses, network names, coordinates, keys, passphrases, profiles and account information.
- When a variant is needed, follow the [contribution workflow](../CONTRIBUTING.md#design-and-interaction). [Regenerate native examples](../TECHNICAL.md#design-reference) after changing a documented component.
