# RGNode Manager

RGNode Manager lets you read and change your radio node’s settings from a Mac. You can adjust LoRa transmit power, update Wi-Fi details or set battery thresholds. Once you authorize the app on the board, you can make these changes remotely without pressing the board’s setup button again.

**You need a radio node running the [RGNode firmware](https://github.com/lucamartinetti/RGNode).** Install the firmware on a compatible board before using this app.

## Download and install

**[Download RGNode Manager 0.2.2 for Apple Silicon](https://github.com/valeriogioia/RGNodeManager/releases/download/v0.2.2/RGNode-Manager-0.2.2-macOS-arm64.zip)** · [Release notes and SHA-256 checksum](https://github.com/valeriogioia/RGNodeManager/releases/tag/v0.2.2)

This preview runs on macOS 14 Sonoma or later. It includes Reticulum and LXMF. No separate installation or build is needed.

1. Download the app ZIP above and extract it. Move **RGNode Manager.app** to **Applications**.
2. Open the app. This preview uses an ad hoc signature and has not been notarized by Apple.
3. If macOS cannot verify the developer, dismiss the alert. If you trust the download, go to **System Settings → Privacy & Security**, find RGNode Manager under **Security** and choose **Open Anyway**. Confirm when prompted. [Apple’s instructions](https://support.apple.com/guide/mac-help/mh40616/mac) explain this one-time exception.

If macOS reports malware or a damaged app, stop and check the download.

![LoRa radio settings with changes to spreading factor and transmit power ready for review](docs/screenshots/LoRa.png)

## What you need

- **A compatible node.** [RGNode 2.0.3](https://github.com/lucamartinetti/RGNode/blob/main/CHANGELOG.md) introduced remote settings on the Heltec V4 and V4 R8. Some settings require newer firmware. You’ll need access to the board’s setup page once to authorize the app.
- **A Mac with Apple Silicon** running macOS 14 Sonoma or later.
- **A way to reach the node over Reticulum.** Connect through one or more TCP servers, an existing local Reticulum instance or a USB RNode. The app sends requests and receives replies as LXMF messages.

## Screenshots

These screenshots use example addresses and settings. Select an image to see it at full size.

| Set up your identity and release key | Connect to Reticulum |
| --- | --- |
| [![The identity step with options to generate a release key or load an encrypted key](docs/screenshots/Identity.png)](docs/screenshots/Identity.png) | [![Reticulum Connection with saved nodes in the sidebar and a Back to node button](docs/screenshots/Connection.png)](docs/screenshots/Connection.png) |
| **Add a node** | **Read its settings** |
| [![Add node with Telemetry Address (LXMF) and an optional friendly name](docs/screenshots/Add.png)](docs/screenshots/Add.png) | [![Node name, Ethernet and Wi-Fi settings with the section list in the sidebar](design/Settings.png)](design/Settings.png) |

## First connection

1. **Create or restore your identity.** RGNode Manager reuses your LXMF identity each time it opens. You can restore an encrypted Manager backup or a raw 64-byte Reticulum private identity file. Check the displayed address, then choose **Back up identity…** to save an encrypted `.rgbackup` file.
2. **Set up a release key on the same screen.** Choose **Generate & back up release key…**, pick a new file and enter a unique passphrase of at least 12 characters. If your board already trusts a release key, keep it. You can skip this step or use **Load encrypted release key…** to recover the public key from an existing encrypted RGNode `.key` file.
3. **Authorize the app in RGNode Setup.** Enable **Firmware updates (LXMF)**. Copy the 32-character LXMF address into **Updater 1**. Choose **Copy public key** and paste the 64-character value into **Release key 1**. If a slot is already in use, preserve its contents and use a free slot. In **Telemetry (LXMF)**, copy **Telemetry Address (LXMF)**. Telemetry can stay off. Save and let the board return to normal operation. See the [firmware setup instructions](https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md#setting-it-up).
4. **Connect to Reticulum.** Choose **Continue to connection** and select a connection method. TCP tests check whether the servers accept connections. A signed reply from the node confirms that you can reach it.
5. **Add the node.** In **Add node**, paste **Telemetry Address (LXMF)** from the board. Optionally enter a **Friendly name** for this Mac. Select **Read via LXMF**.

### If you already have an identity

Choose **Local identity → Identity & release key…** to generate or load a key at any time. Your LXMF address stays the same. You can copy both values again from **Add node**. Changing the key shown in the app leaves the board’s trusted keys unchanged.

![Identity panel with separate copy controls for the updater address and release public key](docs/screenshots/ReleaseKey.png)

**Keep both backups.** The `.rgbackup` restores your LXMF identity. The encrypted `.key` file holds the private firmware signing key. Keep this file offline and store its passphrase separately. Anyone with both can sign firmware. The app remembers only the release public key and cannot recover a lost private key. Only paste public values into the board.

## Saved nodes

Open **Nodes** to switch between saved boards. In **Connection** and **Add node**, you can also select a node in the sidebar. **Back to node** returns to the same section without saving or starting another read. If you have edited the connection, choose whether to discard the changes or keep editing.

Use **Nodes → Edit saved node…** to give the current node a friendly name on this Mac. Clear it to display the name received from the board. Changing the local name sends nothing to the node.

If TCP connects but the app keeps waiting for an announce, check **Telemetry Address (LXMF)** under **Telemetry (LXMF)** in RGNode Setup. The **Node Hash** at the top of the setup page has the same length and serves a different purpose. For a node with no settings received, select **Stop → Check address…** to correct the destination and try again.

## Reading and changing settings

The first connection can take several minutes. The app requests the visible section first and displays each response as it arrives. Cached fields stay read-only until checked. **Stop** pauses a read and **Retry missing** requests only the remaining fields. Unsupported fields are marked unavailable.

**Review changes** shows the old and new values before you send them. The node only reports whether a password is set. Leave the field blank to keep it or select **Clear saved value** to remove it. Each message can carry up to 268 bytes of changes.

![Review changes showing the spreading factor changing from SF8 to SF9 and transmit power from 12 to 14 dBm](docs/screenshots/Review.png)

**Send via LXMF** starts a trial. Keep the app open while the board restarts. **Waiting for node** shows whether TCP is reconnecting or the app is waiting for signed status. On a direct TCP route, the app checks as soon as the connection returns. It reads back the changes and confirms them if they match. If a change cuts the connection, the board normally restores the previous settings after 60 minutes. If confirmation times out, read again to check the result. Firmware update authorization and release keys can only be changed on the board.

## Privacy and status

The updater private identity lives in the macOS login Keychain. After an app update, macOS may ask you to allow access to the **RGNode Manager updater** item so the app can reuse your identity. Local connection details, addresses, cached settings, and Reticulum state live in Application Support. Cached settings can include network names and coordinates. Password drafts stay in memory and are excluded from the profile. A raw Reticulum identity is unencrypted. Treat it as a secret.

This is an independent, early release. Automated tests cover signed LXMF exchanges with a simulated node, including readback and confirmation. Physical RGNode hardware and USB radio operation still need field validation.

## Build

With Xcode and Swift 6 installed, run `tools/build.sh`. Find the self-contained app and ZIP in `dist/`. Development builds are ad hoc signed. See [build, test and distribution details](TECHNICAL.md) for the Developer ID signing and notarization workflow.

## License

The [MIT License](LICENSE) covers RGNode Manager’s original code. The macOS app includes third-party components under their own licenses. [Reticulum](tools/licenses/Reticulum.txt) and [LXMF](tools/licenses/LXMF.txt) have additional use restrictions. RGNode firmware runs separately on your board.

Open **RGNode Manager → About RGNode Manager → Third-party licenses** to read the included notices offline. See [NOTICE](NOTICE) before redistributing the app.
