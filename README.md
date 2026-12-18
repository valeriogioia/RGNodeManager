# RGNode Manager

RGNode Manager lets you read and change your radio node’s settings from a Mac. You can adjust LoRa transmit power, update Wi-Fi details or set battery thresholds. Once you authorize the app on the board, you can make these changes remotely without pressing the board’s setup button again.

**You need a radio node running the [RGNode firmware](https://github.com/lucamartinetti/RGNode).** Install the firmware on a compatible board before using this app.

## Download and install

**[Download RGNode Manager 0.1.0 for Apple Silicon](https://github.com/valeriogioia/RGNodeManager/releases/download/v0.1.0/RGNode-Manager-0.1.0-macOS-arm64.zip)** · [Release notes and SHA-256 checksum](https://github.com/valeriogioia/RGNodeManager/releases/tag/v0.1.0)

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

| Create or restore your identity | Connect to Reticulum |
| --- | --- |
| [![Identity setup with options to create an identity or restore a backup](design/Identity.png)](design/Identity.png) | [![Reticulum connection with individual TCP server tests and a Test all button](design/Connection.png)](design/Connection.png) |
| **Add a node** | **Read its settings** |
| [![Add node screen showing the updater address and the field for the node address](docs/screenshots/Add.png)](docs/screenshots/Add.png) | [![Node name, Ethernet and Wi-Fi settings with the section list in the sidebar](design/Settings.png)](design/Settings.png) |

## First connection

1. **Set up your identity.** Open RGNode Manager and create a local identity or restore one from an encrypted Manager backup or a raw 64-byte Reticulum private identity file. When restoring, check the displayed address. The app reuses this identity every time it opens.
2. **Connect to Reticulum.** In **Reticulum Connection**, choose a connection method. If you use TCP, test the servers individually or all at once. A successful test means the server accepts connections. A signed reply from your node confirms that you can reach it.
3. **Back up your identity.** Choose **Local identity → Back up identity** and save the encrypted backup. Keep its passphrase separately. Copy the app’s public **updater LXMF address**.
4. **Authorize the app on the board.** In RGNode Setup, enable **Firmware updates (LXMF)**. Paste the app’s address into an available updater slot and configure a trusted **release public key** as described in the [RGNode setup instructions](https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md). Keep existing trusted entries. Never enter a private key in the portal. Copy the node’s **Telemetry Address**, save the settings and let the board return to normal operation.
5. **Add the node on your Mac.** In **Add node**, paste the node’s **Telemetry Address** into **Node LXMF address**. Select **Read via LXMF**. You can save several nodes and switch between them from the sidebar.

## Reading and changing settings

The first connection can take several minutes. The app requests the visible section first and displays each response as it arrives. Cached fields stay read-only until checked. **Stop** pauses a read and **Retry missing** requests only the remaining fields. Unsupported fields are marked unavailable.

**Review changes** shows the old and new values before you send them. The node only reports whether a password is set. Leave the field blank to keep it or select **Clear saved value** to remove it. Each message can carry up to 268 bytes of changes.

![Review changes showing the spreading factor changing from SF8 to SF9 and transmit power from 12 to 14 dBm](docs/screenshots/Review.png)

**Send via LXMF** starts a trial. Keep the app open while the board restarts. The app reads back the changes and confirms them if they match. If a change cuts the connection, the board normally restores the previous settings after 60 minutes. If confirmation times out, read again to check the result. Firmware update authorization and release keys can only be changed on the board.

## Privacy and status

The updater private identity lives in the macOS login Keychain. Local connection details, addresses, cached settings, and Reticulum state live in Application Support. Cached settings can include network names and coordinates. Password drafts stay in memory and are excluded from the profile. A raw Reticulum identity is unencrypted. Treat it as a secret.

This is an independent, early release. Automated tests cover signed LXMF exchanges with a simulated node, including readback and confirmation. Physical RGNode hardware and USB radio operation still need field validation.

## Build

With Xcode and Swift 6 installed, run `tools/build.sh`. Find the self-contained app and ZIP in `dist/`. Development builds are ad hoc signed. See [build, test and distribution details](TECHNICAL.md) for the Developer ID signing and notarization workflow.

## License

RGNode Manager is distributed under the [MIT License](LICENSE). The app includes third-party components under their own terms, including the [Reticulum](tools/licenses/Reticulum.txt) and [LXMF](tools/licenses/LXMF.txt) licenses. See [NOTICE](NOTICE) before redistribution. RGNode firmware is a separate project.
