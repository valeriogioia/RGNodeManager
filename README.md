# RGNode Manager

RGNode Manager lets you read and change your radio node’s settings from a Mac. You can check the battery and radio signal, adjust LoRa transmit power, update Wi-Fi details or set battery thresholds. Once you authorize the app on the board, you can make these changes remotely without pressing the board’s setup button again.

**You need a radio node running the [RGNode firmware](https://github.com/lucamartinetti/RGNode).** Install the firmware on a compatible board before using this app.

## Download and install

**[Download the latest RGNode Manager for Apple Silicon](https://github.com/valeriogioia/RGNodeManager/releases/latest/download/RGNode-Manager-macOS-arm64.zip)** · [Release notes](https://github.com/valeriogioia/RGNodeManager/releases/latest) · [SHA-256 checksum](https://github.com/valeriogioia/RGNodeManager/releases/latest/download/SHA256SUMS.txt)

The app runs on macOS 14 Sonoma or later. It includes Reticulum and LXMF. No separate installation or build is needed.

This page describes the `main` branch. Features listed under **Unreleased** in the [changelog](CHANGELOG.md) arrive in the download with the next release.

1. Download the app ZIP above and extract it. Move **RGNode Manager.app** to **Applications**.
2. Open **RGNode Manager** from Applications. If macOS asks you to confirm that you want to open an app downloaded from the internet, choose **Open**.

Starting with version 1.0.0, official releases use a Developer ID signature and Apple notarization. If macOS cannot verify the developer or reports malware or a damaged app, stop and check the download.

### App updates

Manager checks public GitHub releases and downloads an update only after you confirm. No GitHub account is required.

Open **RGNode Manager → Settings… → General** to turn daily update checks on or off. You can also choose **Check now**. With daily checks enabled, Manager checks GitHub once every 24 hours while open or the next time it starts.

When the banner offers a new version, review **Release notes**, choose **Update…** and confirm **Download Update**. You can keep working during the download. Once Manager verifies the update, choose **Restart now** in the [banner](docs/screenshots/AppRestartBanner.png) or [Settings → General](docs/screenshots/AppRestart.png) to install it immediately. Otherwise it installs the next time you quit and reopen the app. **Cancel update** removes a pending update before then. This does not update your node’s firmware.

For older builds or a copy that Manager cannot replace, download the ZIP from [GitHub Releases](https://github.com/valeriogioia/RGNodeManager/releases), finish any node operation, quit and replace the app in Applications.

![LoRa radio settings with changes to spreading factor and transmit power ready for review](docs/screenshots/LoRa.png)

## What you need

- **A compatible node.** [RGNode 2.0.3](https://github.com/lucamartinetti/RGNode/blob/main/CHANGELOG.md) introduced remote settings on the Heltec V4 and V4 R8. Some settings require newer firmware. You’ll need access to the board’s setup page once to authorize the app.
- **A Mac with Apple Silicon** running macOS 14 Sonoma or later.
- **A way to reach the node over Reticulum.** Connect through one or more TCP servers, an existing local Reticulum instance or a USB RNode. The app sends requests and receives replies as LXMF messages.

## Screenshots

These screenshots use example addresses and settings. Select an image to see it at full size.

| Set up your identity and release key | Connect to Reticulum |
| --- | --- |
| [![First setup with storage options and actions to create an identity or restore a backup](docs/screenshots/Identity.png)](docs/screenshots/Identity.png) | [![Reticulum setup showing a successful TCP server test before adding the first node](docs/screenshots/Connection.png)](docs/screenshots/Connection.png) |
| **Add a node** | **Read its settings** |
| [![Add node with Telemetry Address (LXMF) and an optional friendly name](docs/screenshots/Add.png)](docs/screenshots/Add.png) | [![Node name, Ethernet and Wi-Fi settings with the section list in the sidebar](docs/screenshots/Network.png)](docs/screenshots/Network.png) |

## First connection

1. **Create or restore your identity.** One LXMF identity serves all your nodes. Choose **Mac Keychain** for automatic access or **Encrypted file** to pick a new `.rgbackup` file and unlock it with a passphrase each time you open Manager. You can restore an encrypted Manager backup or a raw 64-byte Reticulum private identity file. Check the displayed address, then choose **Back up identity…** to save an encrypted `.rgbackup` file.
2. **Set up a release key on the same screen.** Choose **Generate & back up release key…**, pick a new file and enter a unique passphrase of at least 12 characters. If your board already trusts a release key, keep it. You can skip this step or use **Load encrypted release key…** to recover the public key from an existing encrypted RGNode `.key` file.
3. **Authorize the app in RGNode Setup.** Enable **Firmware updates (LXMF)**. Copy the 32-character LXMF address into **Updater 1**. Choose **Copy public key** and paste the 64-character value into **Release key 1**. If a slot is already in use, preserve its contents and use a free slot. In **Telemetry (LXMF)**, copy **Telemetry Address (LXMF)**. Telemetry can stay off. Save and let the board return to normal operation. See the [firmware setup instructions](https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md#setting-it-up).
4. **Connect to Reticulum.** Choose **Continue to connection** and select a connection method. TCP tests check whether the servers accept connections. A signed reply from the node confirms that you can reach it.
5. **Add the node.** In **Add node**, paste **Telemetry Address (LXMF)** from the board. Optionally enter a **Friendly name** for this Mac. Select **Read via LXMF**.

## Settings on this Mac

Click the gear or press **⌘,** to open **Settings**. After first setup, the same identity and Reticulum connection serve all your nodes. The main window keeps your current node and section in view.

| Tab | What you can do |
| --- | --- |
| [General](design/kit/AppSettings.png) | Check for app updates, manage daily checks and read release notes. |
| [Local identity](design/kit/IdentityPane.png) (⌘I) | Copy the updater address, back up your identity, change storage and manage the firmware release key. |
| [Connection](design/kit/ConnectionPane.png) (⌥⌘,) | Test TCP servers, use a local Reticulum instance or connect a USB RNode. |

**Test** and **Test all** check TCP reachability even during a [settings read](docs/screenshots/ConnectionTesting.png), a telemetry request or a [neighbour refresh](docs/screenshots/ConnectionDuringRefresh.png). Finish the current operation before saving a connection or testing Local instance or LoRa USB.

Switching tabs keeps your connection draft. Choose **Save connection** to apply it. If you cancel or close Settings with unsaved edits, Manager asks before discarding them. You can return to your node without saving.

### Identity and backups

You can switch storage in **Add node** or **Settings → Local identity**. Your address stays the same and the previous copy remains in place. If you move an encrypted file, choose **Locate encrypted file…** and select the same identity. Keep a separate backup and store its passphrase safely. Manager cannot recover a lost passphrase.

Choose **Settings → Local identity** to generate or load a release key. Your LXMF address stays the same. You can copy both public values again from **Add node**. Changing the key shown in the app leaves the board’s trusted keys unchanged.

![Identity panel with separate copy controls for the updater address and release public key](docs/screenshots/ReleaseKey.png)

**Keep both backups.** The `.rgbackup` restores your LXMF identity. The encrypted `.key` file holds the private firmware signing key. Keep this file offline and store its passphrase separately. Anyone with both can sign firmware. The app saves the public key in your profile. You can also choose **Save signing key in Keychain on this Mac**. Keep the backup even if you enable this option. Only paste public values into the board.

## Saved nodes

Open **Nodes** in the main window to switch between saved boards. In **Add node**, you can also select a saved node in the sidebar.

Use **Nodes → Edit saved node…** to give the current node a friendly name on this Mac. Clear it to display the name received from the board. Changing the local name sends nothing to the node.

If TCP connects but the app keeps waiting for an announce, check **Telemetry Address (LXMF)** under **Telemetry (LXMF)** in RGNode Setup. The **Node Hash** at the top of the setup page has the same length and serves a different purpose. For a node with no settings received, select **Stop → Check address…** to correct the destination and try again.

## Reading and changing settings

The first connection can take several minutes. The app requests the visible section first and displays each response as it arrives. Cached fields stay read-only until checked. **Stop** pauses a read and **Retry missing** requests only the remaining fields. Unsupported fields are marked unavailable.

**Review changes** shows the old and new values before you send them. The node only reports whether a password is set. Leave the field blank to keep it or select **Clear saved value** to remove it. Each message can carry up to 268 bytes of changes.

![Review changes showing the spreading factor changing from SF8 to SF9 and transmit power from 12 to 14 dBm](docs/screenshots/Review.png)

**Send via LXMF** starts a trial. Keep the app open while the board restarts. **Waiting for node** shows whether TCP is reconnecting or the app is waiting for signed status. On a direct TCP route, the app checks as soon as the connection returns. It reads back the changes and confirms them if they match. If a change cuts the connection, the board normally restores the previous settings after 60 minutes. If confirmation times out, read again to check the result. Firmware update authorization and release keys can only be changed on the board.

## Check telemetry

Open **Telemetry (LXMF) → Setup**. To authorize this Mac, choose **Allow this Mac**. Manager prepares the settings for the first available requester slot. Check **Review changes** before sending. The node will restart if you apply these settings. If you prefer to set it up on the board, enable **Telemetry** and enter Manager’s LXMF address in a free **Requester** slot. Updater permission is separate. See [RGNode’s telemetry guide](https://github.com/lucamartinetti/RGNode/blob/b124399249d67c9715b2e389f22caac7bb2e7f6f/TELEMETRY.md#setting-it-up).

[Setup](docs/screenshots/NeighbourSetup.png) shows all four requester slots. **This Mac** marks the address used by Manager. Set **Announce interval (hours)** to 1–24 or use 0 for the firmware default. This controls how often the node announces its address. **Auto-read** controls how often this Mac requests a reading.

If you remove or replace this Mac’s last requester entry, [Review changes](docs/screenshots/TelemetryRemoval.png) shows the address and asks you to confirm before sending. You will lose access to telemetry and radio neighbour readings from that node. Choose **Keep editing** to go back without sending. Moving the address to another slot keeps access. After a [partial read](docs/screenshots/TelemetryPartialSetup.png), read the remaining settings to check all four slots.

Choose **Read via LXMF** for one reading. The node can take up to two minutes to reply once the request is sent. Each reading belongs to the selected node. The [RGNode 2.0.10 telemetry fields](https://github.com/lucamartinetti/RGNode/blob/b124399249d67c9715b2e389f22caac7bb2e7f6f/TELEMETRY.md#the-values) add detail to three tabs.

- **Overview** shows battery, connections, node status and the route the reply took. A direct neighbour appears as **Direct**. During a firmware transfer, the latest reply can also show the blocks stored and the pieces received for the current block.
- **Radio & traffic** shows LoRa signal quality and interface traffic. Scroll down to **Radio health** to compare hourly CRC errors and waits for a busy channel.
- **Network** shows announcements, packets and routing activity. Select a counter to graph it. Use **Since restart** for the latest cumulative count, or choose the last hour, six hours or day to see the increase. **View history** opens the selected counter.

Some firmware versions omit fields. A node may also alternate radio and network counters between replies. A dash means a value is unavailable. Period totals need comparable readings near both ends of the interval. A restart can leave a gap.

**Auto-read** starts off. Choose an interval for each authorized node to collect readings while Manager is open and idle. Manager pauses polling during settings reads, unsaved edits and firmware updates. **History** keeps the last 2,880 attempts per node on this Mac. A missing reply leaves a gap in the chart. **Export CSV** saves all available readings for the selected node. Removing a node also removes its local history.

| [Overview](docs/screenshots/Telemetry.png) · [Reply route and firmware](docs/screenshots/TelemetryRoute.png) | [Radio health](docs/screenshots/TelemetryRadio.png) · [Counter history](docs/screenshots/TelemetryHistory.png) |
| --- | --- |
| [![Telemetry overview with example readings and a gap in the battery graph](docs/screenshots/Telemetry.png)](docs/screenshots/Telemetry.png) | [![Hourly radio errors and waits for a busy channel](docs/screenshots/TelemetryRadio.png)](docs/screenshots/TelemetryRadio.png) |

[![Network activity and routing counters](docs/screenshots/TelemetryNetwork.png)](docs/screenshots/TelemetryNetwork.png)

## See which nodes your board hears

With [RGNode 2.0.11 or later](https://github.com/lucamartinetti/RGNode/blob/v2.0.11/RADIO_NEIGHBOURS.md), open **Telemetry (LXMF) → Setup** and switch on **Radio neighbours**. Telemetry must be enabled and this Mac must be a listed requester to read the tables. Updater permission is needed to change settings remotely. Choose **Review changes** and check the requester slots before sending. A restart clears the in-memory observations. It can take hours to hear new announces.

Under **Neighbours**, **Quick** reads one page of direct neighbours and one page of relayed observations. **Full** continues only if the node has more pages. If both lists fit on one page each, the two modes return the same results. Choose **Refresh neighbours**. All pages share the node’s one-reply-per-minute limit with ordinary telemetry. The app shows each page as it arrives. You can stop, browse the previous snapshot, or return to other sections. Neighbours are never polled automatically. A timeout alone cannot tell you whether the feature is enabled.

**Neighbours** opens in **Topology → Combined**. The top diagram shows the last successful telemetry exchange between your Mac and the node. The bottom diagram shows announcements the board heard over radio. Each has its own timestamp. A direct TCP request and a relayed radio announcement from the same identity can both be correct.

| [List and relay groups](docs/screenshots/Neighbours.png) | [Combined topology](docs/screenshots/NeighbourTopology.png) |
| --- | --- |
| [![Direct and relayed observations](docs/screenshots/Neighbours.png)](docs/screenshots/Neighbours.png) | [![A direct TCP request above a separate LoRa relay graph](docs/screenshots/NeighbourTopology.png)](docs/screenshots/NeighbourTopology.png) |

- **[Active route](docs/screenshots/TopologyActive.png)** shows the interface selected by your Mac and the primary reply path reported by the board. The two directions can use different interfaces and hop counts. **First hop TCP** describes only the first connection. Manager cannot list TCP clients on other nodes. Choose **Refresh route** for one telemetry reading, including when a [saved reply](docs/screenshots/TopologyReplyOnly.png) lacks the Mac’s path. This works even with radio neighbour collection off.
- **[Radio observations](docs/screenshots/NeighbourNamesTopology.png)** shows who announced directly, who arrived via a relay and the last radio signal. A one-hop announcement from an app is also **Direct**. The [Device line](docs/screenshots/TopologyDevice.png) identifies the device running the app. It adds no extra hop. A relay that only forwards other announcements does not count as a direct identity. When the board also hears the relay’s own announcement, [one card shows both roles](docs/screenshots/TopologyRelayMedia.png). Select the card to inspect the direct signal. If the board hears the same node over LoRa and Bluetooth, select the relevant medium on the card. Choose **Refresh neighbours** to update these tables.

Switching views uses saved readings. Both refresh buttons share the same one-minute limit. Select an observation to [inspect signal history and copy identities](docs/screenshots/NeighbourInspector.png). Search by hash or name, filter by medium, or sort the list. An identity can occupy several slots.

**[Where do the names come from?](docs/screenshots/NeighbourNames.png)** Manager uses your friendly name first, then the board name from an authenticated settings read. While the list or radio graph is visible and Manager is connected, Manager also checks received LXMF announces for each identity, relay and device. For missing names it automatically requests a path to the LXMF delivery address. These requests generate network traffic and may travel over radio. Switch tabs to stop new lookups. A node may publish no name, and several nodes may use the same name. Always check the full hash.

Read the radio graph from the top down to see hop distance. The receiver sits above the **1 hop** neighbours. On a [crowded network](docs/screenshots/TopologyHops.png), both staggered rows belong to the same hop distance. Follow each arrow up to the next hop. Dotted lines and dashed boxes mark inferred steps. Only the last radio link has a signal reading. The board cannot verify the earlier path or guarantee a return route.

Select a card to [highlight its path](docs/screenshots/TopologyPath.png) and open [Neighbour details](docs/screenshots/NeighbourSidebar.png) on the right. The selected neighbour stays red. Follow the cyan arrows through the highlighted relays to the receiver. Dashed cyan segments mark inferred hops. The final radio link is solid cyan for LoRa or [dashed violet for Bluetooth](docs/screenshots/TopologyPathBluetooth.png). Choose **Observation** to compare readings for the same identity when available. For relayed announcements the signal belongs to the last hop into your receiver. Select another card to switch neighbours. Press **Esc**, click **×** or click the selected card again to close the panel. **List** keeps details on the expanded row.

In [smaller windows](docs/screenshots/NeighbourSidebarCompact.png) the panel overlays the right side. Scroll the graph horizontally to reach other neighbours. Use **+** and **−** to zoom and **Fit** to return to the overview.

[Setup](docs/screenshots/NeighbourSetup.png) · [Partial refresh and countdown](docs/screenshots/NeighbourProgress.png)

## Update the firmware on your node

1. Open a Heltec V4 or V4 R8 node, finish or stop reading settings and resolve any pending edits. Choose **Firmware update…** in the sidebar. Manager reads signed firmware information and checks [official RGNode releases](https://github.com/lucamartinetti/RGNode/releases). Checking does not change the board.
2. Review the versions, release notes and route. You can install over any working Reticulum path, including a relay, a local instance or LoRa USB. The Mac needs internet access to download both official images. Manager checks the installed image and verifies the downloads.
3. Check the hop count. **First hop TCP · 2 hops** means the Mac reaches a TCP server first. The next hop could use radio. Leave **Slow down for LoRa** on if any hop may use radio. Manager pauses between packets so a relay can keep up. Radio transfers can take hours. Turn this off only when you know the entire path uses IP. Direct TCP and USB radio connections use automatic timing.
4. Choose **Install** and confirm **Install and Restart**. The first time, select your encrypted release key and enter its passphrase if Manager only has the public key. Select **Save signing key in Keychain on this Mac** to skip this step next time. The board must already trust that release key. Telemetry reporting can stay off.
5. Keep the Mac and board powered and Manager open. The app signs and sends the difference via LXMF. Before the restart you can stop and resume the same update by selecting it again. The board restarts into a 15-minute trial. Manager checks the self-test, confirms the new firmware and verifies the installed image. An unconfirmed trial rolls back. If the result is uncertain, check the installed version again.

**After an interruption**, check for firmware again and choose **Resume update…**. If the board holds an update started by an earlier app version or another updater, review the target first. Confirming can replace the pending transfer. RGNode can reuse matching complete blocks. The unfinished block may need to be sent again. If another operator is working on the board, cancel and coordinate with them first.

![Firmware check on a sample Heltec V4 node reached over two hops](docs/screenshots/Firmware.png)

The update option is for board firmware. Downloading a new version of RGNode Manager leaves your board unchanged.

## Privacy and status

Manager stores your private LXMF identity in the macOS login Keychain or in the encrypted file you choose. An optional private firmware signing key is stored separately on this Mac. The app never saves the backup passphrase. **Settings → Local identity → Manage key → Forget signing key on this Mac…** removes the selected signing key from Keychain and keeps your encrypted backup. Update checks contact GitHub without sending your node address, identity or settings. When using Keychain, macOS may ask you after an app update to allow access to the **RGNode Manager updater** item so the app can reuse your identity. Local connection details, addresses, cached settings, telemetry history, and Reticulum state live in Application Support. Cached settings can include network names and coordinates. Password drafts stay in memory and are excluded from the profile. A raw Reticulum identity is unencrypted. Treat it as a secret.

This is an independent, early release. Automated tests cover signed LXMF exchanges with a simulated node, including readback and confirmation. Physical RGNode hardware and USB radio operation still need field validation.

## Security

Report a vulnerability privately as described in the [security policy](SECURITY.md). Please keep it out of public issues until a fix is available.

## Build

With Xcode and Swift 6 installed, run `tools/build.sh`. Find the self-contained app and ZIP in `dist/`. Development builds are ad hoc signed. See [build, test and distribution details](TECHNICAL.md) for the Developer ID signing and notarization workflow.

## Contributing

Start with the [contributor guide](CONTRIBUTING.md) and [macOS design system](design/DesignSystem.md). In a local checkout, open [the interactive catalog](design/RGNodeManager-macOS.html) to compare native controls, browse screens and check a change before review.

## License

The [MIT License](LICENSE) covers RGNode Manager’s original code. The macOS app includes third-party components under their own licenses. [Reticulum](tools/licenses/Reticulum.txt) and [LXMF](tools/licenses/LXMF.txt) have additional use restrictions. RGNode firmware runs separately on your board.

Open **RGNode Manager → About RGNode Manager → Third-party licenses** to read the included notices offline. See [NOTICE](NOTICE) before redistributing the app.
