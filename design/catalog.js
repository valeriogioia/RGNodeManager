"use strict";

// Only local, reviewed data is rendered. The URL fragment is a lookup key.
const kit = "../Sources/RGNodeManager/";
const groups = [
    ["Design system", [
        ["design-system", "Components", "components", "Actions TapStyle IconTap Entry Caption menu EditorField Band BlockView SideRow Heading navigation fields status AddressRow Line RailLine Note ReadHeader TestIndicator"],
        ["colors", "Color roles", "palette", "palette colors tokens telemetry chart"],
        ["layout", "Type & layout", "layout", "font spacing sizes window Heading text minimum roomy short"],
        ["states", "Interaction states", "activity", "read retry wait offline confirmation cache incomplete error pending secret password"],
    ]],
    ["Screen library", [
        ["identity", "Set up identity", "key", "Welcome restore onboarding storage Keychain"],
        ["key", "Identity & release key", "lock", "backup updater IdentityDetails"],
        ["connection", "Reticulum setup", "network", "connection TCP test ServerRow USB shared"],
        ["add", "Add node", "plus", "friendly name telemetry address NodeDetailsFields"],
        ["radio", "Node settings", "radio", "LoRa editor fields TX Power draft"],
        ["review", "Review changes", "review", "send trial PanelView"],
        ["telemetry", "Telemetry", "chart", "History chart CSV overview readings reply route network radio CRC firmware transfer topology combined neighbours active route TCP ManagerRouteDiagram NeighbourTopology RouteField"],
        ["firmware", "Firmware update", "download", "install firmware board"],
        ["settings", "App Settings", "settings", "General updater auto download Local identity Connection Reticulum TCP storage release key"],
    ]],
    ["Contributing", [
        ["checklist", "Review checklist", "check", "pull request VoiceOver accessibility new variant"],
    ]],
];
// Simple line icons for the document outline. The native examples use SF Symbols.
const paths = {
    components: "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z",
    palette: "M12 3C6 3 2 7 2 12s4 9 10 9c4 0 0-5 4-5h2c6 0 5-13-6-13Z M7 11h.5 M10 7.5h.5 M15 7.5h.5 M18 11h.5",
    layout: "M3 4h18v16H3z M9 4v16 M9 9h12",
    activity: "M2 12h5l3-8 4 16 3-8h5",
    key: "M14 13a5 5 0 1 0-3-3L3 18v3h4v-3h3v-2z M16 8h.1",
    lock: "M5 10h14v11H5z M8 10V7a4 4 0 0 1 8 0v3 M12 14v3",
    network: "M3 12a9 9 0 1 0 18 0 9 9 0 0 0-18 0 M3 12h18 M12 3c-6 5-6 13 0 18 6-5 6-13 0-18",
    plus: "M3 12a9 9 0 1 0 18 0 9 9 0 0 0-18 0 M7.5 12h9 M12 7.5v9",
    radio: "M12 21V10 M10.5 9.5a1.5 1.5 0 1 1 3 0 1.5 1.5 0 1 1-3 0 M8 5a6 6 0 0 0 0 9 M16 5a6 6 0 0 1 0 9 M5 2a10 10 0 0 0 0 15 M19 2a10 10 0 0 1 0 15",
    review: "M4 3h16v18H4z M8 8h8 M8 12h8 M8 16h4",
    chart: "M4 21V11h3v10H4z M10 21V3h3v18h-3z M16 21V7h3v14h-3z",
    download: "M3 12a9 9 0 1 0 18 0 9 9 0 0 0-18 0 M12 7v10 M8 13l4 4 4-4",
    settings: "M3 6h7 M15 6h6 M10 4h5v4h-5z M3 12h2 M10 12h11 M5 10h5v4H5z M3 18h10 M18 18h3 M13 16h5v4h-5z",
    check: "M3 12a9 9 0 1 0 18 0 9 9 0 0 0-18 0 M8 12l3 3 6-6",
};
const samples = {
    "design-system": {
        title: "Actions", image: "Actions", file: "Kit",
        alt: "Review changes enabled and disabled, Read via LXMF, Add node, a copy icon, Discard and Keep editing.",
        caption: "Action · TapStyle · IconTap",
        rules: "Use one primary action for the next decision. Choose an outline for a secondary command, a link for navigation and muted text for a less prominent action. Reserve the dark style for a light section band.",
        extra: "IconTap uses the same hint for help and VoiceOver. Keep the verb and object, for example “Copy address”.",
        code: 'Action("Review changes", "", .primary, 39) {\n    m.panel = .review\n}\n.disabled(!m.readyToSend || m.connecting)',
        related: ["review", "connection"],
    },
    fields: {
        title: "Fields", image: "Fields", file: "Editor",
        alt: "LoRa Radio fields showing a changed spreading factor, a cached coding rate, an invalid TX Power and an unavailable option.",
        caption: "Band · BlockView · EditorField · Caption · Entry",
        rules: "Define board settings in Settings.swift. BlockView arranges each row and EditorField derives availability, the draft and validation from the model. Use Entry directly for local inputs.",
        extra: "The invalid border wins over changed and focused states. Always pair it with the corrective message. Keep cached values read-only until verified.",
        code: 'Caption("Friendly name (optional)")\nEntry(title: "Friendly name",\n      text: $m.nodeDraft.friendlyName,\n      hint: "Use the name from the board")',
        related: ["radio", "add"],
    },
    navigation: {
        title: "Navigation", image: "Navigation", file: "Kit",
        alt: "Setup and node navigation. A check shows completion, an edge marks selection, a dot shows edits and a clock marks missing fields.",
        caption: "SideRow · Line · RailLine · AddressRow",
        rules: "Use SideRow for setup and node sections. Selection, edits and missing replies are independent. An open section may contain both a draft and pending fields.",
        extra: "Use SavedNodeMenuItems wherever the node switcher appears. AddressRow may abbreviate a destination on screen, but always copies and announces the full value.",
        code: 'AddressRow(address: m.node.id, compact: true)\n\nMenu("Nodes") {\n    SavedNodeMenuItems()\n}',
        related: ["connection", "radio"],
    },
    status: {
        title: "Status", image: "Status", file: "Editor",
        alt: "TCP test outcomes and an incomplete settings read with a checked field count, retry action and inline advice.",
        caption: "TestIndicator · ReadHeader · Note · Band",
        rules: "Use TestIndicator for the server test and ReadHeader for an LXMF settings read. A reachable TCP server does not establish a path to the node.",
        extra: "Keep progress tied to work the app can count. Preserve edits and identify missing fields when a read stops. A Note should give the next useful action.",
        code: 'TestIndicator(result: .timeout)\nNote("Check the server address and port.",\n     "exclamationmark.triangle", .amber)',
        related: ["states", "connection"],
    },
};

const screens = {
    identity: ["Set up your identity", "Identity", 940, "Shell", "Choose where the shared identity lives before creating or restoring it.", "Keep both actions accessible at minimum size. The mast is decorative. Recovering a known identity must keep saved nodes and its original address.", "Welcome · IdentityStoragePicker", "key"],
    key: ["Identity & release key", "ReleaseKey", 520, "IdentityDetails", "Keep the local LXMF address and the public firmware release key separately labelled.", "Use IdentityDetails during setup and in Settings → Local identity. Public values can be copied. Backups and private keys must stay out of previews.", "IdentityDetails · PublicKeyRow", "connection"],
    connection: ["Reticulum setup", "Connection", 940, "Connections", "Let users test each TCP server or the whole list before adding their first node.", "Keep the active connection mode visible. Tests leave the saved configuration intact. After setup, the same controls appear in Settings → Connection.", "Connections · ServerRow · TestIndicator", "add"],
    add: ["Add node", "Add", 1280, "NodeDetails", "Ask only for Telemetry Address (LXMF) and an optional friendly name.", "The name lives on the Mac. The board may supply a name after a read. Keep storage for the shared identity distinct from this node’s address.", "NodeDetailsFields · Entry · IconTap", "radio"],
    radio: ["Node settings", "LoRa", 1280, "Editor", "Show the selected node, the freshness of the values and the unsent draft together.", "Use the settings schema to build rows. Keep the byte count and Review changes reachable while the form scrolls. Allow a retry to fill in missing values without losing edits.", "SettingsView · BlockView · EditorField", "review"],
    review: ["Review changes", "Review", 520, "Editor", "Let the user verify the destination and each change before sending.", "Show the old and proposed values with a direction arrow. Describe secret changes with words such as “Updated”. Explain the restart and keep the return path to editing.", "PanelView · AddressRow · Action", "states"],
    telemetry: ["Telemetry", "Telemetry", 1280, "TelemetryPanel", "Keep the last successful sample visible while waiting for the next reply.", "Pair readings with units and time. Leave gaps for unavailable measurements. Keep Overview, Radio & traffic, Network, Neighbours, History and Setup scoped to the current node.", "TelemetryPanel · TelemetryPlot · TelemetryMeter", "firmware"],
    firmware: ["Firmware update", "Firmware", 520, "FirmwarePanel", "Confirm the target board and image before starting a firmware transfer.", "Show the first interface and hop count. Explain the radio delay and warn about indirect routes without blocking installation. Keep checking, transfer, restart and verification distinct. Preserve stop and quit protections. App updates have their own confirmation.", "FirmwarePanel · PanelView", "settings"],
};
const colors = [
    ["base", "19192F", "Main canvas"], ["sidebar", "15152A", "Header and sidebar"],
    ["navy", "11223D", "Inputs and outlined actions"], ["strip", "E2E3EA", "Light section bands"],
    ["white", "FFFFFF", "Primary text on dark surfaces"], ["pale", "C2C5E1", "Secondary text and help"],
    ["border", "275783", "Resting field edge"], ["fine", "444966", "Rules and separators"],
    ["coral", "F14161", "Primary action, selection, edits"], ["ice", "70D7FF", "Link, address, focus, progress"],
    ["ok", "81ED9C", "Verified outcome"], ["amber", "FFC362", "Warning or invalid input"],
];
const telemetryColors = [
    ["sea", "59D9C6", "Series accent"], ["violet", "B49AFF", "Series accent"],
    ["soft", "AFB6D7", "Supporting labels"], ["grid", "393F59", "Plot grid and inset edges"],
];
const sizes = {
    short: ["Short", "940 × 620", "262", "60", "31", "37", "34", "31", "8", "12"],
    layout: ["Default", "1120 × 710", "278", "60", "31", "43", "38", "36", "12", "22"],
    roomy: ["Roomy", "1280 × 860", "317", "70", "37", "50", "45", "44", "19", "30"],
};
const panes = {
    settings: ["General", "AppSettings", "AppSettings", "⌘,", "Keep the app version, update checks, last check time and release notes together. Ask before downloading. Show progress, allow cancellation and explain installation at next launch."],
    "settings-identity": ["Local identity", "IdentityPane", "IdentityDetails", "⌘I", "Reuse the shared identity controls for storage and encrypted backups. Label the updater address and public firmware key separately. Changing storage keeps the same address for all nodes."],
    "settings-connection": ["Connection", "ConnectionPane", "Connections", "⌥⌘,", "Reuse TCP servers, Local instance and LoRa USB from setup. Switching tabs preserves the draft. Confirm before discarding changes on cancel or close. Save only after a successful connection."],
};
const checklist = [
    "Link the screen and state. If there is no mockup, name the closest reference and the components you reused.",
    "Use the existing SwiftUI controls and color roles. Check the real model’s loading, failure, cancellation and recovery states where relevant.",
    "Verify the minimum, default and roomy window sizes. Check keyboard navigation, focus, VoiceOver and Reduce Motion.",
    "Attach screenshots of each changed screen with synthetic data. Include before and after views when a flow changes.",
    "For a new component or variant, show the gap with examples. Update the shared SwiftUI implementation and put the design reference changes in a separate docs (design) commit.",
    "Run swift build and swift test, report the results and add tests for behavior that changed.",
];
const visited = new Set();
const main = document.querySelector("main");
const search = document.querySelector("#search");
const browse = document.querySelector("#browse");
const zoom = document.querySelector("#zoom");
const entries = groups.flatMap(([, items]) => items);
/** Restrict fragment lookup to the known states in each group. */
const has = (map, key) => Object.hasOwn(map, key);
/** Point to a reviewed Swift file in the same checkout. */
const sources = file => '<a href="' + kit + file + '.swift">' + file + '.swift ↗</a>';
/** Preserve Swift syntax when inserting source examples as text. */
const escapeHTML = text => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");

/** Build a document link with a human-readable label for bookmarked states. */
function reference(id) {
    const item = entries.find(([key]) => key === id);
    return '<a href="#' + id + '">' + (item ? item[1] : samples[id].title) + ' →</a>';
}

/** Keep fragment links usable with browser history, keyboard focus and offline files. */
function choices(map, id, label) {
    return '<nav class="samples" aria-label="' + label + '">' +
        Object.entries(map).map(([key, data]) => '<a href="#' + key + '"' +
            (id === key ? ' aria-current="page"' : '') + '>' + (data.title || data[0]) + '</a>').join("") + '</nav>';
}

/** Describe the role before showing examples at scale. */
function header(category, title, lead, hero = false) {
    return '<header' + (hero ? ' class="hero"' : '') + '><div class="eyebrow">' + category +
        '</div><h1>' + title + '</h1><p>' + lead + '</p></header>';
}

/** The samples are native renders, with no live credentials or simulated forms in the browser. */
function picture(path, alt, label, width, style = "picture") {
    return '<button class="' + style + '" data-zoom="' + label + '" aria-label="Enlarge ' + label +
        '"><img style="--width:' + width + 'px" src="' + path + '.png" alt="' + alt + '"></button>';
}

/** Present the actual native component and the Swift call site together. */
function components(id) {
    const item = samples[id];
    return header("macOS · SwiftUI", "Design system",
        "Find the right control for RGNode Manager. Compare its states and open the SwiftUI source.", true) +
        '<section><div class="bar"><h2>Components</h2>' + sources("Kit") + '</div>' +
        choices(samples, id, "Component family") +
        '<figure class="specimen">' + picture("kit/" + item.image, item.alt, item.title, 680) +
        '<figcaption class="caption">' + item.caption + '</figcaption></figure>' +
        '<div class="split"><div><h3>When to use it</h3><p>' + item.rules + '</p><p>' + item.extra + '</p>' +
        '<div class="links">' + item.related.map(reference).join("") + '</div></div>' +
        '<div class="codebox"><div class="codebar">' + sources(item.file) +
        '<button data-copy>Copy example</button></div><pre>' + escapeHTML(item.code) + '</pre></div></div></section>';
}

/** Make every swatch a copy target and keep identifiers readable without color. */
function swatches(palette, prefix) {
    return '<div class="palette">' + palette.map(([key, hex, description]) =>
        '<button class="swatch" data-copy="#' + hex + '" aria-label="Copy #' + hex + ' for ' + key +
        '"><i style="background:#' + hex + '"></i><span><strong>' + prefix + key + '</strong>' + description +
        '</span><code>#' + hex + '</code></button>').join("") + '</div>';
}

/** Distinguish application roles from the telemetry-specific palette. */
function colorPage() {
    return header("Design system", "Color roles", "Use the SwiftUI role in code. Select any swatch to copy its hex value for a mockup.") +
        '<section><div class="bar"><h2>Interface</h2>' + sources("Kit") + '</div>' + swatches(colors, "Color.") +
        '</section><section><div class="bar"><h2>Telemetry</h2>' + sources("TelemetryChart") + '</div>' +
        swatches(telemetryColors, "TelemetryPalette.") + '</section>' +
        '<p class="space">Pair a warning with text or a symbol. A selected row has a leading marker, and a pending section has a clock. Keep charts readable with labels, values and units.</p>';
}

/** Compare the same native composition across the app’s actual window thresholds. */
function layout(id) {
    const [mode, size, ...metrics] = sizes[id];
    const names = ["Sidebar, rounded", "Header", "Heading font", "Band", "Entry", "SideRow", "Row gap", "Block gap"];
    return header("Design system", "Type & layout", "Compare the same SwiftUI controls at three window sizes. Measurements are in points. The sidebar width follows the window.") +
        choices(sizes, id, "Window size") + '<div class="view"><figure class="specimen">' +
        picture("kit/Sizes" + mode, mode + " heading, section band, frequency field and action", mode + " layout", 680) +
        '<figcaption class="caption">' + size + ' pt · ' + mode + ' window</figcaption></figure>' +
        '<div class="sizebox">' + metrics.map((v, i) => '<div class="measure">' + names[i] + '<code>' + v + ' pt</code></div>').join("") +
        '</div></div><section><h2>Use the environment</h2><p class="space">Read <code>managerSize</code> from the content area. A height below 680 pt selects short controls. Roomy needs at least 1220 × 790 pt. The sidebar uses 24.8% of the width, clamped to 262–346 pt.</p>' +
        '<div class="links">' + sources("Kit") + sources("Shell") + sources("Editor") + '</div></section>' +
        '<section>' + guidance([
            ["System type", "Heading uses 31 or 37 pt bold. Band uses 19 or 22 pt bold. Caption uses 14 or 17 pt medium. Body text starts at 15 pt, Note at 14 pt."],
            ["Numeric values", "Use monospaced digits for changing counts. Use monospaced text for addresses. Keep units in the label."],
            ["Window structure", "Scroll forms between stable context and actions. Use 28 pt horizontal insets in the node editor, 16 pt between field columns and 6 pt between a caption and its field."],
        ]) + '</section>';
}

/** Pair each interaction with its expected outcome in the app. */
function guidance(rows) {
    return rows.map(([term, rule]) => '<div class="guidance"><h3>' + term + '</h3><p>' + rule + '</p></div>').join("");
}

/** Map user-visible states to the model transitions that justify them. */
function states() {
    return header("Design system", "Interaction states", "Make the scope of each operation clear. A successful step only confirms that step.") +
        guidance([
            ["Server reachable", "Show TCP latency per server. Keep the saved link until the Reticulum engine starts successfully. An LXMF read verifies the path to the node."],
            ["Reading", "Show the stage and number of fields checked. Allow Stop. Keep already verified fields available while replies arrive."],
            ["Partial or paused", "Retry missing fields and keep drafts. A cached field remains labelled and read-only. Distinguish an unanswered request from an unsupported setting."],
            ["Draft", "Show the proposed value and validation message together. Preserve the byte count. Follow <code>readyToSend</code> for review and sending. Never include a password in a comparison."],
            ["Sending", "Show Sending changes, Waiting for node, Checking settings and Confirming settings in order. A restart can interrupt TCP. Prevent premature dismissal."],
            ["Confirmed", "Show Settings confirmed when the board confirms the trial. For Changes unconfirmed, explain how to check the result with a fresh read."],
            ["Telemetry", "Keep last good readings, timestamp and units visible. Allow stopping an active request. A missing sample is a gap and a failed request has its own message."],
            ["Software updates", "Separate board firmware from app updates. Require consent before installation. Manager downloads a confirmed update and applies it on next launch."],
        ]) + '<div class="links">' + sources("Model") + sources("Editor") + reference("status") + '</div>';
}

/** Compare a point reading with the native counter views and the partial reply state. */
function telemetryExamples() {
    const examples = [
        ["TelemetryRoute", "Reply route and firmware", "Use the latest reply. Show stored blocks only when a transfer is reported."],
        ["TelemetryNetwork", "Network activity", "Compare the selected counter with both lists over the same period."],
        ["TelemetryRadio", "Radio health", "Bars show hourly CRC errors. A point at zero distinguishes a quiet hour from a gap."],
        ["TelemetryHistory", "Counter history", "Keep each cumulative reading and break the line when a counter resets."],
        ["NeighbourTopology", "Combined", "Open here. Keep separate times and refresh actions for the route and radio observations."],
        ["NeighbourNamesTopology", "Radio observations", "Follow arrows up through the hop bands. Only the final radio link has a measured signal."],
        ["TopologyPath", "Selected path", "Trace the selected neighbour through the highlighted relays. Dashed cyan segments mark inferred hops. Other cards remain selectable."],
        ["TopologyPathBluetooth", "Selected Bluetooth path", "Highlight the last relay and keep the Bluetooth arrow violet. Dim its other radio link."],
        ["NeighbourSidebar", "Neighbour details", "Keep the heading and close button visible while details scroll beside the graph. Use Observation to compare readings."],
        ["NeighbourSidebarCompact", "Compact neighbour details", "Overlay the right edge and keep the selected card visible. Escape closes the panel."],
        ["NeighbourSidebarRelay", "Relayed neighbour details", "Identify which link the signal describes. Keep copy actions for the identity and relay separate."],
        ["TopologyRoles", "Neighbour roles", "Hover over the role or its info icon for an explanation above the pointer. Select a highlighted card again to close its details."],
        ["TopologyDevice", "Direct apps", "Keep Direct visible. Identify the host on a separate Device line, using its name or shortened identity."],
        ["TopologyHops", "Crowded hop bands", "Stagger two rows at the same distance. Give every card a clear path to its next hop. Use Observation in the sidebar to inspect alternate readings."],
        ["TopologyRelayMedia", "One relay on two media", "Keep each medium selectable and give it a separate arrow to the receiver."],
        ["NeighbourSignal", "Signal ratings", "Keep the latest RSSI and SNR values, text ratings and the spreading factor caveat together."],
        ["NeighbourSignalUnknown", "Spreading factor unavailable", "Keep the SNR value visible and explain how to obtain a rating."],
        ["TopologyActive", "Active route", "Show the Mac’s request and the board’s reply from one exchange."],
        ["TopologyIndirect", "Last successful exchange", "Keep the last pair after a failed request and explain the warning."],
        ["TopologyReplyOnly", "Reply only", "Leave the request arrow out when an older reading lacks the outgoing path."],
        ["TopologyPartial", "Partial radio data", "Keep the complete route visible while the radio snapshot is partial."],
        ["TopologyRadioOff", "Radio collection off", "Keep route refresh available when telemetry access permits it."],
    ];
    return '<section><div class="bar"><h2>Telemetry examples</h2>' + sources("TelemetryActivity") +
        sources("TelemetryChart") + sources("ManagerRouteDiagram") + sources("NeighbourTopology") + sources("NeighbourDiagram") + sources("NeighbourRole") + sources("NeighbourSidebar") +
        sources("TelemetryRoute") + '</div>' + examples.map(([file, label, note]) =>
            '<figure class="specimen">' + picture("../docs/screenshots/" + file, note, label, 1280, "preview") +
            '<figcaption class="caption">' + label + ' · ' + note + '</figcaption></figure>').join("") +
        picture("examples/TelemetryPartial", "Timeout after a partial reply", "Partial telemetry", 940, "preview") + '</section>';
}

/** Use existing product screenshots as workflow references. Original design boards remain untouched. */
function screen(id) {
    const [title, file, width, source, lead, notes, names, next] = screens[id];
    const original = {identity: "Identity", connection: "Connection", radio: "Settings"}[id];
    return header("Screen library", title, lead) + '<div class="view"><figure>' +
        picture("../docs/screenshots/" + file, title + ". " + lead, title, width, "preview") +
        '<figcaption class="note">Select the image to enlarge it. All data is synthetic.</figcaption></figure>' +
        '<div><div class="meta">Interaction</div><p>' + notes + '</p><h3>SwiftUI</h3><p>' + names + '</p>' +
        '<div class="links">' + sources(source) + (original ? '<a href="' + original + '.png">Original board ↗</a>' : "") +
        reference(next) + '</div></div></div>' +
        (id === "telemetry" ? telemetryExamples() : "") +
        '<p class="space">Use the screen for the flow and the <a href="#design-system">native component examples</a> for control states. The gear opens <a href="#settings">App Settings</a>.</p>';
}

/** Show the complete native window for each pane, with separate gallery navigation. */
function settingsGallery(id) {
    const [label, file, source, , note] = panes[id];
    const links = Object.entries(panes).map(([key, [title, , , shortcut]]) =>
        '<a href="#' + key + '"' + (id === key ? ' aria-current="page"' : '') +
        '>' + title + ' <kbd>' + shortcut + '</kbd></a>').join("");
    return header("Screen library", "App Settings",
        "The gear opens Settings for all nodes on this Mac. Keep first setup in the main window and preserve the selected node when Settings opens.") +
        '<div class="view"><figure>' + picture("kit/" + file, label + ". " + note, "Settings · " + label, 740, "preview") +
        '<figcaption class="note">Select the image to enlarge it. All data is synthetic.</figcaption></figure>' +
        '<div><div class="meta">View screenshot</div><nav class="gallery" aria-label="Settings screenshots">' + links +
        '</nav><h3>' + label + '</h3><p>' + note + '</p><div class="links">' + sources(source) +
        reference("identity") + reference("connection") + '</div></div></div>';
}

/** Keep review progress in this document only, without cookies or local storage. */
function review() {
    return header("Contributing", "Review checklist", "Use the shared components first. For a new variant, show a specific case the current API cannot express and explain why it belongs in the kit.") +
        '<div class="bar"><h2 id="count">' + visited.size + ' of ' + checklist.length + ' checked</h2><button id="reset">Reset checklist</button></div>' +
        checklist.map((line, i) => '<label class="check"><input type="checkbox" value="' + i + '"' +
            (visited.has(String(i)) ? " checked" : "") + '><span>' + line + '</span></label>').join("") +
        '<p class="space">Progress lasts until you close or reload this page. Include the relevant evidence in the pull request.</p>' +
        '<div class="links"><a href="../CONTRIBUTING.md">Contributing guide ↗</a><a href="DesignSystem.md">Design guide ↗</a>' +
        '<a href="../.github/pull_request_template.md">Pull request template ↗</a></div>';
}

/** Filter names, roles and source identifiers. A component name opens the corresponding example. */
function filter() {
    const query = search.value.toLowerCase().trim();
    const match = text => query.split(/\s+/).every(word => text.toLowerCase().includes(word));
    let found = 0;
    for (const section of document.querySelectorAll(".navgroup")) {
        let count = 0;
        for (const link of section.querySelectorAll("a")) {
            const key = link.dataset.id;
            const item = entries.find(([id]) => id === key);
            link.hidden = !match(item.join(" "));
            if (!link.hidden) count++;
            if (key === "design-system") {
                const sample = query && Object.keys(samples).find(name => match(samples[name].title + " " + samples[name].caption));
                link.setAttribute("href", "#" + (sample || key));
            } else if (key === "settings") {
                const pane = query && Object.keys(panes).find(name => match("App Settings " + panes[name].join(" ")));
                link.setAttribute("href", "#" + (pane || key));
            }
        }
        section.hidden = !count;
        found += count;
    }
    document.querySelector("#empty").hidden = found > 0;
}

/** Make the mobile directory keyboard-accessible and dismissible. */
function setExpanded(open) {
    browse.setAttribute("aria-expanded", String(open));
    browse.textContent = open ? "Close" : "Browse";
}

/** Render only a known route. Preserve the reading position when switching samples. */
function render(initial = false) {
    // Keep bookmarks from the earlier Settings exploration working.
    const id = location.hash.slice(1).replace(/^proposal(?=-|$)/, "settings") || "design-system";
    let parent = id;
    let page;
    if (has(samples, id)) { page = components(id); parent = "design-system"; }
    else if (has(sizes, id)) { page = layout(id); parent = "layout"; }
    else if (has(panes, id)) { page = settingsGallery(id); parent = "settings"; }
    else if (has(screens, id)) page = screen(id);
    else if (id === "colors") page = colorPage();
    else if (id === "states") page = states();
    else if (id === "checklist") page = review();
    else { parent = "design-system"; page = components(parent); }
    const same = main.dataset.page === parent;
    const restoreFocus = same && main.contains(document.activeElement);
    main.dataset.page = parent;
    main.innerHTML = page;
    document.title = main.querySelector("h1").textContent + " · RGNode Manager";
    for (const link of document.querySelectorAll(".navrow")) {
        if (link.dataset.id === parent) link.setAttribute("aria-current", "page");
        else link.removeAttribute("aria-current");
    }
    if (!same) window.scrollTo(0, 0);
    if (!initial) {
        const target = restoreFocus && main.querySelector("nav [aria-current]");
        (target || main).focus({preventScroll: true});
    }
}

/** Copy only explicit public examples. Show selectable text when a browser blocks local clipboard access. */
async function copyExample(button) {
    const text = button.dataset.copy || button.closest(".codebox").querySelector("pre").textContent;
    try {
        await navigator.clipboard.writeText(text);
        const live = document.querySelector("#announcement");
        live.textContent = button.dataset.copy ? "Copied " + text : "Copied Swift example";
        clearTimeout(copyExample.timer);
        copyExample.timer = setTimeout(() => { live.textContent = ""; }, 1800);
    } catch {
        window.prompt("Copy the selected text", text);
    }
}

/** Assemble the local catalog once and keep all routes reachable by plain fragment links. */
function start() {
    document.querySelector("#links").innerHTML = groups.map(([name, rows]) =>
        '<section class="navgroup"><h2>' + name + '</h2>' + rows.map(([id, title, icon]) =>
            '<a class="navrow" data-id="' + id + '" href="#' + id + '">' +
            '<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="' +
            paths[icon] + '"/></svg>' + title + '</a>').join("") + '</section>').join("");
    window.addEventListener("hashchange", () => render());
    search.addEventListener("input", filter);
    browse.addEventListener("click", () => setExpanded(browse.getAttribute("aria-expanded") !== "true"));
    document.addEventListener("keydown", event => {
        if (zoom.open || event.metaKey || event.ctrlKey || event.altKey) return;
        if (event.key === "/" && event.target !== search) {
            event.preventDefault();
            if (browse.offsetWidth) setExpanded(true);
            search.focus();
            search.select();
        } else if (event.key === "Escape") {
            if (search.value) { search.value = ""; filter(); }
            else if (browse.offsetWidth) { setExpanded(false); browse.focus(); }
            else main.focus();
        } else if (event.key === "Enter" && event.target === search) {
            event.preventDefault();
            document.querySelector(".navrow:not([hidden])")?.click();
        }
    });
    document.querySelector("aside").addEventListener("click", event => {
        const link = event.target.closest('a[href^="#"]');
        if (!link || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        event.preventDefault();
        const hash = link.hash;
        setExpanded(false);
        search.value = "";
        filter();
        if (hash === location.hash) { main.focus(); window.scrollTo(0, 0); }
        else location.hash = hash;
    });
    document.querySelector(".skip").addEventListener("click", event => { event.preventDefault(); main.focus(); });
    main.addEventListener("click", event => {
        const button = event.target.closest("button");
        if (!button) return;
        if (button.hasAttribute("data-copy")) copyExample(button);
        else if (button.dataset.zoom) {
            const source = button.querySelector("img");
            const picture = document.querySelector("#picture");
            picture.src = source.src;
            picture.alt = source.alt;
            document.querySelector("#picture-title").textContent = button.dataset.zoom;
            zoom.showModal();
            zoom.scrollTo(0, 0);
        } else if (button.id === "reset") { visited.clear(); render(); document.querySelector("#reset").focus(); }
    });
    main.addEventListener("change", event => {
        const input = event.target;
        if (input.type !== "checkbox") return;
        if (input.checked) visited.add(input.value);
        else visited.delete(input.value);
        document.querySelector("#count").textContent = visited.size + " of " + checklist.length + " checked";
    });
    document.querySelector("#close").addEventListener("click", () => zoom.close());
    zoom.addEventListener("click", event => { if (event.target === zoom) zoom.close(); });
    render(true);
}
start();
