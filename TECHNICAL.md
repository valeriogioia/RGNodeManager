# Engineering guide

## Build and verify

Use an Apple Silicon Mac, Xcode with Swift 6, the macOS SDK and command-line developer tools. Network access is required for the initial build. The target is arm64 on macOS 14 or later.

```sh
tools/build.sh
tools/verify.sh
```

The build script verifies a pinned [standalone CPython](https://github.com/astral-sh/python-build-standalone) archive, creates a virtual environment in `.build/venv`, installs `tools/requirements.txt`, and freezes the Reticulum process with PyInstaller. Reticulum enumerates its interface modules at runtime, so their files must be present in the bundle. SwiftPM builds the native executable. The build removes linker debug maps before signing. Verification rejects files containing the local home or checkout path. The app includes licenses, artwork, the helper, Python and native libraries. The build outputs are `dist/RGNode Manager.app` and `dist/RGNode-Manager.zip`.

`tools/verify.sh` extracts the ZIP in a fresh directory, checks code signatures, deployment targets and linked libraries, builds the Swift package, runs the test suites, and launches the extracted helper with a fresh identity and TCP loopback listener. A plain `swift build` creates the UI executable alone. Use the packaged app for real connections.

Run individual checks after building with these commands.

```sh
swift build
swift test
.build/venv/bin/python -m unittest discover -s Engine -v
.build/venv/bin/python tools/gen_vectors.py
.build/venv/bin/python -m unittest discover -s tools -v
```

`tools/gen_vectors.py` prints the deterministic `SAMPLE`, `FIRMWARE`, `TELEMETRY` and `NEIGHBOURS` fixtures for the protocol, firmware and telemetry tests. It uses synthetic counters and independent byte layouts. For a protocol change, compare the generated frames with the [RGNode wire specification](https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md) and update the fixture. The Python integration suite starts isolated Reticulum processes on loopback with fresh keys. Only the test peers reduce the work factor of their announces. Physical radio behavior, propagation delays, Keychain prompts and firmware rollback on an actual device require separate checks.

## Design reference

Open [the macOS catalog](design/RGNodeManager-macOS.html) from a checkout to view the committed examples offline. [The design system](design/DesignSystem.md) describes the expected behavior and maps each screen to its source.

To refresh the native examples, run the following command at the repository root in a logged-in macOS desktop session with Xcode, Swift 6 and Apple Silicon.

```sh
design/kit/render.sh
```

The script compiles the app views with [Render.swift](design/kit/Render.swift) as the temporary entry point, excluding `App.swift`. The renderer uses synthetic data, isolated preferences and offline update services. It overwrites ten 2× PNG files in `design/kit/` and removes the temporary binary on exit. It leaves the installed app, saved profile, original mockups and product screenshots alone.

After changing a shared component, inspect the native images at all three window sizes and check the matching state in the HTML. Review `git diff --stat -- design/` and include only intended changes. System fonts and rendering can vary by OS. Update [the catalog data](design/catalog.js) and [styles](design/catalog.css) when a documented role, measurement or screen changes. Keep references relative and test the catalog without a network connection.

## Manager releases

Use [the release guide](docs/releasing.md) for the maintainer workflow. `tools/Info.plist` is the single source for the version and build in the app. No command in the release tool pushes changes or uploads files.

```sh
tools/release.py setup                 # provision the publisher key once on the publishing Mac
tools/release.py status
tools/release.py prepare 0.3.0 --dry-run
tools/release.py prepare 0.3.0
tools/release.py build                 # another candidate for the same version
tools/release.py package               # build, verify and sign the ZIP
tools/release.py sign                  # alternative for an existing final ZIP after notarization
tools/release.py tag                   # optionally select a tested commit with --commit
tools/release.py notes --commit v0.3.0
```

The app checks the [latest stable GitHub release](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) once per 24 hours when enabled. Manual checks bypass that schedule. UserDefaults stores the daily check preference and the last check time. All app update checks and downloads use anonymous HTTPS requests through an ephemeral URLSession with cookies and credential storage disabled. The firmware catalog uses its own anonymous requests.

Only a newer three-part version can be offered. Older releases with just the Apple Silicon ZIP and SHA-256 file remain browser-only. In-app downloads require confirmation, a public verification key in the running bundle and three exact assets selected by ID. The app checks the ZIP size, SHA-256 and detached Ed25519 signature before extraction. See [the release guide](docs/releasing.md) for the signed bytes, asset names and publisher setup. The publisher key is separate from the LXMF identity and board firmware keys.

A private directory in Application Support holds the verified archive and metadata for this installation path. The user can discard them before quitting. At launch, before opening the profile, Manager claims the staged update once, verifies it again offline and extracts it beside the app. It checks the bundle identity, version, minimum OS, update key, Apple Silicon executables and nested code signatures. For an installed Developer ID build it also requires the same team and designated requirement. The destination must be user-owned and its parent writable.

**Restart now** uses the normal quit checks. Once approved, Manager starts its own installed executable with the internal arguments `--wait-for-manager <parent-pid>`. The new process waits up to 30 seconds for its own parent to exit before entering the normal startup path. A cancelled quit starts no process. If the restart cannot be started, the current app stays open.

Manager swaps the two bundles atomically and runs the new executable in the same process. An immediate launch failure reverses the swap. The new app removes the previous copy after its first window appears. If it crashes before then, the backup remains in the adjacent hidden update directory for manual recovery. The updater never requests administrator privileges.

## Third-party licenses

`tools/build.sh` runs `tools/notices.py` against the frozen helper before signing. It checks the Python and dependency versions, the frozen import list, native libraries and the Rust and OpenSSL inventories supplied by the cryptography wheel. The About window reads each document in `Contents/Resources/Licenses`. The combined copy is `Contents/Resources/THIRD_PARTY_NOTICES.txt`. Verification compares the extracted copies against the reviewed texts, including the app's own LICENSE and NOTICE.

After changing dependencies, review their licenses and any newly bundled source, data or native code before updating `tools/notices.sha256`. The fingerprints detect changes to reviewed inputs. They cannot establish the license of new code automatically.

- For Reticulum, compare the headers of the frozen modules under `RNS/vendor`, `RNS/Cryptography` and `RNS/Interfaces` with `tools/licenses/Reticulum-components.txt`. Include the complete ConfigObj BSD conditions and i2plib's MIT terms.
- For Python, match the packaged extensions to `build_info.extensions` in the matching standalone distribution’s full archive. Review the referenced files under `python/licenses`, the CPython acknowledgements in `Doc/license.rst` and the licenses for embedded sources. Check the actual Expat version in the standalone build.
- For cryptography, review both CycloneDX files in the wheel’s `.dist-info/sboms`. Check the SHA-256 hashes of the corresponding crate and OpenSSL archives before collecting their licenses. Preserve required notices and exceptions. For dual-licensed crates the selected license is recorded in `Rust-components.txt`.

Use the fresh runtime left by the build in `.build/runtime` to print the proposed record. Review the differences and update the tracked record only after checking the texts. Run the full build and verification again.

```sh
.build/venv/bin/python tools/notices.py --print-hashes .build/runtime > .build/notices.sha256
diff -u tools/notices.sha256 .build/notices.sha256
.build/venv/bin/python tools/notices.py --verify "dist/RGNode Manager.app/Contents/Resources"
```

## Signing for distribution

Local builds use ad hoc signing. For distribution outside the Mac App Store, use a [Developer ID Application certificate](https://developer.apple.com/developer-id/) and its private key in the signing Mac's Keychain. In Xcode, use **Settings → Accounts → Manage Certificates** for the appropriate Apple Developer Program team. Run `security find-identity -v -p codesigning` to find the certificate. Set `SIGN_IDENTITY` to the exact certificate name or its SHA-1 fingerprint for the build.

```sh
SIGN_IDENTITY="Developer ID Application: Example Organization (TEAMID)" tools/build.sh
tools/verify.sh
```

With that environment variable, the build signs the native libraries, the helper and finally the app, using Hardened Runtime and a secure timestamp. Check the app on a clean Mac before distributing it.

Follow [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/). Create a Keychain profile interactively. Keep authentication material out of the source tree, command history and build logs.

```sh
xcrun notarytool store-credentials "RGNodeManager-Notary"
tools/notarize.sh --submit "RGNodeManager-Notary"
```

The second command submits the signed app to Apple, waits for a decision, attaches and validates the ticket, runs Gatekeeper assessment and rebuilds the ZIP with the ticket included. Neither a normal build nor verification submits the app.

## Architecture

- `Sources/RGNodeManager` contains the SwiftUI screens, Keychain access, profile, draft and connection lifecycles. The TCP test uses Network.framework. It measures the connection handshake only.
- `Engine/launcher.py` is the frozen entry point. With no arguments it starts the network engine. With `--release-key` it runs `Engine/release_key.py` once without starting Reticulum or LXMF.
- `Engine/engine.py` owns one Reticulum instance per process. Communication with the app uses bounded JSON lines over private stdin and stdout. Startup passes the identity through this pipe. The helper accepts `start`, `read`, `set`, `telemetry`, `firmwareInfo`, `firmwarePrepare`, `firmwareInstall`, `cancel` and `shutdown`. Requests and events share a UUID. The app ignores late events for stale operations or processes.
- `Engine/protocol.py` encodes and decodes RGNode settings, enforces ranges and transaction size, and tracks command tickets. Replies must be signed for this local destination by the selected LXMF source. The transport checks the custom type, payload type and bounds before forwarding a frame.
- For a read, request an ordered list of field IDs, consume each returned prefix and request the remaining suffix. A missing reply leaves the completed pages intact. An unsupported field counts as checked. Cached data is unavailable for editing until refreshed.
- A write starts with a status query. The engine submits the changed fields under a fresh ticket, waits for the matching trial, reads the changed fields back and confirms the same change ID. For credentials, the node exposes presence only. Cancellation during a trial requests rollback when possible. A lost final reply can leave the outcome unknown. Check the node before retrying.

## Checking a restart

Following a settings restart acknowledgement, the protocol allows five seconds for the board to begin its restart. The transport then waits up to 300 seconds for a fresh signed status. It checks the selected destination’s hop count and next-hop interface before each fast poll. Only a one-hop TCP client route qualifies. When a socket becomes available, the app announces its return address on that interface and requests status. Further polls use two-, five- and ten-second intervals as the wait grows. Other routes use the original 15, 30, 60, 90 and 105 second windows.

The fast schedule is limited to the status query. Write and confirmation commands retain their ticket rules. See the [loopback measurements](CHANGELOG.md#restart-benchmark) and the [firmware settings protocol](https://github.com/lucamartinetti/RGNode/blob/v2.0.7/FIRMWARE_UPDATE.md#L549-L578).

## Local data

The shared updater identity defaults to the login Keychain. File storage records only the path and public address in the profile. Manager skips the updater Keychain lookup, requires the file passphrase on launch and checks the address before connecting. Changing storage preserves the earlier copy. New encrypted files are created exclusively with mode 0600. A `.rgbackup` contains a version header, a 16-byte salt, a random nonce, the AES-GCM ciphertext and tag. PBKDF2-HMAC-SHA256 with 600,000 iterations derives a 256-bit key. A raw Reticulum identity has 64 bytes with no integrity metadata. Check its displayed address before completing restoration.

The profile is in `~/Library/Application Support/RGNode Manager/profile.json`. The adjacent `Network` directory holds generated Reticulum configuration and runtime state. The identity backup covers only the updater identity. Protect both the profile and runtime state. Never include these paths' contents in bug reports.

## Telemetry over LXMF

The `telemetry` command takes a saved node's LXMF destination. After discovery, the engine sends a single signed Sideband telemetry request over an opportunistic packet. It reports step 1 on transmission, waits up to 120 seconds and never retries a request automatically. Both endpoints must have a return route. Manager enforces a one-minute cooldown independently for each node. A later scheduled poll starts a separate request.

The bridge accepts a signed reply for the current requester and node inside the active time window. It checks the packed object length, sensor and metric types. The result includes `duration` in seconds, optional `batteryPercent` and `telemetry`, a dictionary of decimal metric IDs and integer values. See the [firmware metric table](https://github.com/lucamartinetti/RGNode/blob/b124399249d67c9715b2e389f22caac7bb2e7f6f/TELEMETRY.md#the-values) for units. Connection status uses the flags in metric 4. Missing sensors stay absent.

Immediately before sending a regular telemetry request, the helper samples Reticulum’s selected interface and hop count. A successful response may include a local `route` alongside `telemetry`. The app stores it as the optional `TelemetrySample.requestRoute` in the same archive entry. The observation contains no endpoint, peer address or routing table. The lookup is best effort, adds no packet and leaves the signed LXMF fields unchanged. Neighbour page requests never set this field.

**Active route** pairs this local observation with metrics 50–52 from the same node’s last successful reading. The report describes the primary reply path. Only an explicit zero for metric 51 means **Direct**. A nonzero prefix cannot identify a relay reliably. An older sample may have just the reply. A failed poll keeps the last successful pair visible with a warning. A newer successful exchange replaces both directions even when information is missing. **Combined** displays this pair and the independently dated radio snapshot. It never uses an observed announcement to infer the route of a telemetry request.

The decoder accepts IDs 1–71 in the existing 284-byte payload. It skips unrecognized or invalid fields. The Swift archive checks the numeric ranges again. The synthetic `TELEMETRY["extended"]` vector exercises all 22 new fields. Earlier archives require no migration. CSV files preserve the raw value of each reported field, including the numeric next-hop prefix and announce age in minutes.

| IDs | Meaning in a signed reply |
| --- | --- |
| 50–55 | Return hops, next-hop prefix (zero means direct), outgoing interface, announce age, unacknowledged replies and route doubts. A link can report just its interface. |
| 56–58 | Stored blocks, total blocks and pieces in the current block. Display only while metric 44 is 3. Only completed blocks contribute to the percentage. A block can contain fewer than 16 pieces. |
| 59–69 | Announcement, path request, routing and packet counters. |
| 70–71 | LoRa CRC errors on supported radios and waits for a busy channel. |

`CounterHistory` ends each period at the latest successful reply. It looks for the nearest measurement at each hour boundary, allowing two minutes or half a polling interval, whichever is longer, up to ten minutes. A time reversal, lower counter or uptime indicating a restart splits the series. Only comparable endpoints contribute to a difference. For example, two readings six hours apart can establish a six-hour change while leaving every hourly point empty. The hourly plot under **Since restart** covers the most recent day. History plots the original cumulative readings and preserves gaps.

Each saved node has an optional interval and timestamps in the profile. The scheduler checks for the oldest due node every 15 seconds on the settings screen and shares the same single-request gate as manual reads. It skips busy sessions and nodes without known requester access. The adjacent `Telemetry` directory holds at most 2,880 results per updater and node in separate JSON files. Failed attempts have no measurements. CSV exports use UTC timestamps and include both scaled chart columns and raw metrics.

## Radio neighbours

The [2.0.11 firmware guide](https://github.com/lucamartinetti/RGNode/blob/v2.0.11/RADIO_NEIGHBOURS.md) defines two RAM tables, with 16 direct and 32 relayed slots. The optional switch `telemetry_neighbours` (`0x66`) uses the same Boolean transaction as other settings. A per-field unsupported marker skips editing on older boards without invalidating the other fields. A requester can read tables on a configured board even without permission to read or edit settings. Only a signed settings read maps a saved destination to its Reticulum identity for local name lookup.

The separate `neighbourNames` IPC command runs on an idle, connected session. While the list or radio diagram is visible, the active Neighbours view checks up to 96 distinct observed identity hashes every four seconds. The helper derives the exact `lxmf.delivery` and `lxmf.propagation` destinations, matches the cached public identity and decodes each service’s own announce format. It accepts a single line of up to 96 UTF-8 bytes. A friendly name or a saved board name takes precedence. For unresolved identities the helper requests at most one delivery path every 15 seconds and retries an identity at most once per 30 minutes per session. This uses Reticulum path discovery without sending an LXMF message, consuming the board’s telemetry allowance or changing its settings. The existing Reticulum cache retains announce data. The labels stay out of the signed observations and configuration profile.

The bridge command `neighbours` takes the saved `node`, `table` (`direct` or `relayed`) and zero-based `offset`. The engine signs a single opportunistic LXMF packet with custom type `rgnb` in field `0xFB` and two bytes in field `0xFC` (kind 1 or 2, then offset). Replies use kinds `0x11` and `0x12`. The session validates both endpoints, signature, request time window, table and offset. A signed malformed page produces a distinct error. The parser bounds payloads at 275 bytes, validates relay indices, device flags and counts, and decodes big-endian fields. It maps missing RSSI and SNR to null, negates RSSI magnitude and divides signed SNR by four. Each returned entry has last, smoothed, lowest and highest values. Timestamps subtract ages from the echoed request clock and can be early by the outbound transit time. A saturated age is a lower bound.

`TelemetrySchedule` and the session enforce a shared per-destination cooldown of 60 seconds for manual readings, scheduled readings and every neighbours page. Timeouts use the same 120-second window as telemetry. Quick requests one page per table. Full interleaves subsequent pages by the number of wire rows received. It deduplicates by identity, medium and optional relay. A change in collection epoch, eviction or shrinking table interrupts pagination. The epoch check uses observed transit time and integer-age rounding with a five-second tolerance cap. A slow route can therefore require a fresh read. Reordering can leave a partial result. The app never fills missing entries with older observations.

`NeighbourStore` keeps a bounded JSON pair in the profile’s adjacent `Neighbours` directory, scoped to the local delivery identity and remote LXMF destination. A stopped or failed request leaves the previous pair intact. Quick pages can represent only part of each table. Snapshots older than 24 hours are marked in the UI. Removing or correcting a node deletes its saved pair. Treat these hashes, times and link observations as private.

For a hardware check, use a test board and a second announcer. Review the telemetry and requester settings before enabling collection. Confirm that Quick requests two pages a minute apart, that an ordinary read observes the same cooldown, and that stopping Full preserves the saved pair. Compare direct and relayed entries to the official collector in separate time slots. Verify that restarting the board creates a new collection period.

## Firmware updates over LXMF

- `firmwareInfo` requests signed status and info from the selected peer. `FirmwareCatalog` matches the board, exact app size and eight-byte SHA-256 prefix against the latest 25 [official RGNode releases](https://github.com/lucamartinetti/RGNode/releases). Only stable version tags and board-specific app images for Heltec V4 and V4 R8 qualify. Unknown, custom and ambiguous bases cannot be updated. The sequence is a separate monotonic counter.
- The helper reports a local `route` with `hops` and `connection` alongside the signed information. The connection describes how Manager joins Reticulum (`tcp`, `local`, `lora` or `reticulum`). The Mac cannot see the medium of subsequent hops. A shared instance can report zero hops. An unavailable path or offline interface yields `unknown` and blocks transmission. The helper samples the route again during preparation and transfer, and reports changes through progress events.
- The user must confirm installation. The app checks exact URLs, lengths and SHA-256 digests from GitHub using ephemeral HTTPS requests. This relies on the official repository and GitHub for image authenticity. It stages the two public images in a private request directory under Network and removes them after preparation. `firmwarePrepare` rechecks the running image, route, sequence, ESP headers and image trailers. `Engine/firmware_bundle.py` encodes a deterministic detools sequential patch with matching spans and literal bytes, compressed with XZ, CRC32 and a 64 KiB dictionary. It reports lengths and per-block hashes. The Python helper keeps just one candidate for the selected node.
- Swift assembles a canonical format-1 MessagePack manifest from the reviewed image digests, board, version, next sequence and patch measurements. It signs the domain-separated hash with CryptoKit. `firmwareInstall` carries the signature and public key alongside the reviewed route and the local `radioPacing` preference. These two delivery options stay off the wire and outside the signed manifest. The helper independently rebuilds the body and verifies the signature before offering it. The board decides which release keys and updater identities it trusts.
- `Engine/firmware_pacing.py` uses the [RGNode updater’s 483-byte frame calculation](https://github.com/lucamartinetti/RGNode/blob/v2.0.10/tools/rgnode_update.py#L340-L353) for manifest and data pieces. USB uses the configured modem. For an unseen radio hop, Manager estimates timing from the selected board’s settings read in this session, falling back to SF8, 125 kHz and 4/5. It targets 5% airtime, lowered by any smaller positive short, long or transit limit reported by that board. With SF8, 250 kHz and 4/5 the interval at 5% is 14.08 s. This estimates a single transmitter’s airtime. Other hops and actual gateway limits can differ.
- A one-hop TCP route starts at 50 ms per piece. The user can choose that speed on uncertain paths by disabling **Slow down for LoRa** for this installation. A change in hop count or connection type clears this override. USB always uses radio timing. Lost pieces double the network delay up to one second. Each new block halves that delay down to 50 ms while preserving the radio minimum. A missing block report triggers a status check after three packet intervals, bounded to 15–300 seconds. A single block has eight attempts, with five manifest attempts and 300 preparation polls per transfer. Only the installation watchdog renews its 90-minute timeout on progress.
- `Engine/firmware.py` sends authenticated LXMF packets in 256-byte pieces and follows the node’s block progress and bitmap. Repeating an interrupted installation with identical inputs resumes the same manifest. Manager saves the public signature in the local node profile before sending and checks it against the release key and canonical signing bytes before reuse. This preserves the manifest identifier even when repeated signing produces different bytes. Completion clears the cached signature. For a reviewed paused offer or transfer, explicit approval supplies `replaceUpdateID`. Only a matching live ticketed state and exact reviewed ID may receive a new offer at offset zero. The transfer then requires the newly selected manifest ID. No cancellation command is sent. RGNode can reuse matching stored blocks. A changed ID, build or trial cannot be replaced this way. The node checks the complete image hash before activation. A trial lasts 15 minutes. Manager checks the trial ID, sequence, board, slot, size and self-test before confirmation. RGNode 2.0.7 defers background hashing during trial. A final signed check requires the installed hash prefix after confirmation. A lost final reply requires a fresh check.
- For interoperability testing, use disposable signing keys and the [reference firmware tests](https://github.com/lucamartinetti/RGNode/blob/v2.0.7/FIRMWARE_UPDATE.md#tests). Verify with `tools/rgnode_bundle.py verify` and the native receiver in the firmware repository. Keep reference firmware, keys and test output outside this repository.

## Firmware signing keys

The bundled `Radio --release-key` helper accepts one JSON object over a private stdin pipe and reads through EOF. The request contains `operation` (`generate` or `restore`) and `password`. A restore also supplies `backup` as base64 of the encrypted PEM. Successful replies contain `publicKey` as 64 lowercase hexadecimal digits. Only generation returns `backup`. An explicit `forSigning: true` also returns a base64 Ed25519 seed on the offline pipe. The app checks the corresponding public key before use. Failure returns a nonzero exit status without echoing input. The Swift client limits input to 16 KiB, output to 8 KiB and runtime to 30 seconds. Keep passphrases out of command arguments, environment variables, logs and fixtures.

The helper generates an independent Ed25519 key using `cryptography`, encrypts it with `BestAvailableEncryption` in PKCS#8 PEM format and confirms that reopening the PEM yields the same public key. The Swift app creates a new file with mode `0600` and refuses to overwrite an existing backup. It stores only the public key in the profile. Restoring a key accepts a single encrypted Ed25519 PEM of at most 4 KiB. With explicit opt-in, a separate local, non-synchronizing Keychain item holds the signing key for the selected public key. The app looks it up on an install request or during key management. No release private key or backup passphrase is sent to the network engine.

For an interoperability check, use a temporary key. In the [RGNode firmware repository](https://github.com/lucamartinetti/RGNode), run `python3 tools/rgnode_bundle.py pubkey /path/to/test.key`, enter the passphrase at the prompt and compare the public key with **Copy public key**. For the reverse check, use the firmware tool’s `keygen` command with a passphrase and load the resulting file in Manager.
