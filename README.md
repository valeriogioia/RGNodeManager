# RGNode Manager

A native macOS app for controlling an [RGNode](https://github.com/lucamartinetti/RGNode) radio node over Reticulum and LXMF. Read settings, review changes and confirm a trial remotely after a one-time authorization on the board.

![Node settings with synthetic example values](design/Settings.png)

## Requirements

- A Mac with Apple Silicon running macOS 14 Sonoma or later. The packaged app includes SwiftUI views and a private Reticulum and LXMF runtime. No separate Python or Reticulum installation is required.
- A compatible RGNode with the LXMF updater and settings commands. The [upstream changelog](https://github.com/lucamartinetti/RGNode/blob/main/CHANGELOG.md) introduces these commands in 2.0.3 for Heltec V4 and V4 R8. Some fields require newer firmware.
- A route to the node. Choose TCP servers, an existing local Reticulum instance or a USB RNode configured for the radio network.

## First connection

1. Open **RGNode Manager**. Create a local identity or restore an encrypted Manager backup or a raw 64-byte Reticulum private identity. Verify the updater LXMF address when restoring. The app reuses the saved identity at launch.
2. In **Reticulum Connection**, choose a connection. With TCP you can add multiple servers and test them individually or all at once. A successful TCP handshake tells you that the server accepts connections. A signed settings reply verifies the path to your node.
3. Choose **Local identity → Back up identity** and save an encrypted backup. Keep its passphrase separately. Copy your public **updater LXMF address**.
4. In the board's setup portal, enable **Firmware updates (LXMF)**. Put the updater address in an available updater slot and configure a trusted **release public key** as described in the [RGNode setup instructions](https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md). Keep existing trusted entries. Never enter a private key in the portal. Save and let the board return to normal operation.
5. In **Add node**, paste the node's **Telemetry Address**, a 32-digit hexadecimal LXMF destination. Select **Read via LXMF**. You can save several nodes and switch between them from the sidebar.

## Reading and changing settings

The first announce can take several minutes. The app requests the visible section first and displays each response as it arrives. Cached fields stay read-only until checked. **Stop** pauses a read and **Retry missing** requests only the remaining fields. Unsupported fields are marked unavailable.

**Review changes** shows the exact draft and its encoded size. A settings transaction holds up to 268 bytes of changes. Protected values are reported only as present or absent. Leave the field blank to keep a saved value or select **Clear saved value** explicitly.

**Send via LXMF** starts a trial. Keep the app open while the board restarts. The app reads back the changes and confirms a matching trial. Changes that interrupt connectivity can prevent confirmation. The board normally restores unconfirmed settings after 60 minutes. If confirmation times out, read again to check the result. Firmware update authorization and release keys can only be changed on the board.

## Privacy and status

The updater private identity lives in the macOS login Keychain. Local connection details, addresses, cached settings, and Reticulum state live in Application Support. Cached settings can include network names and coordinates. Password drafts stay in memory and are excluded from the profile. A raw Reticulum identity is unencrypted. Treat it as a secret.

This is an independent, early release. Automated tests cover signed LXMF exchanges with a simulated node, including readback and confirmation. Physical RGNode hardware and USB radio operation still need field validation.

## Build

With Xcode and Swift 6 installed, run `tools/build.sh`. Find the self-contained app and ZIP in `dist/`. Development builds are ad hoc signed. See [build, test and distribution details](TECHNICAL.md) for the Developer ID signing and notarization workflow.

## License

RGNode Manager is distributed under the [MIT License](LICENSE). The app includes third-party components under their own terms, including the [Reticulum](tools/licenses/Reticulum.txt) and [LXMF](tools/licenses/LXMF.txt) licenses. See [NOTICE](NOTICE) before redistribution. RGNode firmware is a separate project.
