# Changelog

## Unreleased

## 1.6.0 - 2026-12-30

### Follow a selected neighbour through the radio graph

Open **Telemetry → Neighbours → Topology** and select a neighbour in **Combined** or **Radio observations**. The selected card stays red. Cyan outlines mark the relays and receiver, and other branches fade. Click the same card again to restore the full graph.

Dashed cyan arrows show inferred hops. In this example, Hill Station heard Oak’s announcement from Falcon over LoRa. Only that last radio link, shown in solid cyan, was measured.

![Oak’s three-hop announcement passes through an unknown relay and Falcon to Hill Station over LoRa](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.6.0/docs/screenshots/TopologyPath.png)

### Tell LoRa and Bluetooth apart

When the same relay uses both radios, only the link that carried the selected announcement stands out. A dashed violet arrow marks a Bluetooth last hop.

![Falcon’s Bluetooth link to Hill Station is highlighted in violet while its LoRa link is dimmed](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.6.0/docs/screenshots/TopologyPathBluetooth.png)

### Update or install

RGNode Manager 1.6.0 is signed with Developer ID and notarized by Apple.

In **Settings → General**, choose **Check now**, then **Update…** and **Download Update**. Once Manager verifies the download, choose **Restart now** or reopen the app later.

For a first installation, use a Mac with Apple silicon running macOS 14 Sonoma or later. Extract `RGNode-Manager-macOS-arm64.zip` and move **RGNode Manager** to **Applications**.

Radio observations require [RGNode firmware](https://github.com/lucamartinetti/RGNode) 2.0.11 or later with **Radio neighbours** enabled. Updating Manager leaves your board’s firmware unchanged.

## 1.5.0 - 2026-12-30

### See neighbour details beside the graph

Open **Telemetry → Neighbours → Topology** and select a neighbour in **Combined** or **Radio observations**. A sidebar opens on the right with the neighbour’s identity, signal ratings, history and reception times. Scroll through the details without moving the graph. If the same neighbour was heard in more than one way, use **Observation** to compare readings.

![Falcon selected in Combined with its signal ratings and history in the sidebar](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.5.0/docs/screenshots/NeighbourSidebar.png)

Select another neighbour to switch instantly. For relayed announcements, the sidebar names the link your board measured. Here, Oak’s announcement arrived through Falcon. The signal readings describe only the last hop from **Falcon to Hill Station**.

![Oak selected two hops away, with Falcon identified as the last relay](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.5.0/docs/screenshots/NeighbourSidebarRelay.png)

In smaller windows, the sidebar overlays the right side of the graph and keeps the selected card in view. **List** still opens details in the row.

![Radio observations in a smaller window with Falcon visible beside the panel](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.5.0/docs/screenshots/NeighbourSidebarCompact.png)

### Understand Direct, Relay and Direct · Relay

Hover over a role or its **ⓘ** icon to see what your board heard. For example, **Direct · Relay** means your board heard the neighbour’s own announcements and those it forwarded for others.

![A tooltip above Falcon explains Direct · Relay alongside Direct and Relay cards](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.5.0/docs/screenshots/TopologyRoleHint.png)

### Click again to clear the selection

Click the selected card again, press **Esc** or click **×** to close the sidebar and clear the highlight. On a card with both LoRa and Bluetooth, click the other row to switch radio links.

![The graph fills the available width again after deselecting Oak](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.5.0/docs/screenshots/TopologyDeselected.png)

### Update or install

In **Settings → General**, choose **Check now**, then **Update…** and **Download Update**. Once the download is verified, choose **Restart now** or reopen Manager later.

For a first installation, use a Mac with Apple silicon running macOS 14 Sonoma or later. Extract `RGNode-Manager-macOS-arm64.zip` and move **RGNode Manager** to **Applications**.

Radio observations require [RGNode firmware](https://github.com/lucamartinetti/RGNode) 2.0.11 or later with **Radio neighbours** enabled. Updating Manager leaves your board’s firmware unchanged.

## 1.4.0 - 2026-12-30

### See how many hops away each neighbour is

Open **Telemetry → Neighbours** and choose **Combined** or **Radio observations**. Your board is at the top. Each arrow points to the next hop toward it. When a level gets crowded, cards split into two staggered rows. Both rows are the same distance from your board.

Dotted lines mark inferred hops. The graph shows how announcements arrived. Messages can take a different path.

![Sixteen one-hop neighbours in two staggered rows, each with its own arrow to the receiver](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.4.0/docs/screenshots/TopologyHops.png)

### See direct and relayed announcements on one card

If your board hears the same identity directly and through a relay, it appears once at **1 hop**. Select the card and open **Observations** to compare the readings. For apps, **Device** identifies the host. It adds no extra hop.

![Field App is direct and was also heard through Falcon at two hops. The Observations menu offers both readings.](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.4.0/docs/screenshots/TopologyDeviceCompact.png)

### Select the whole card

Click anywhere on a neighbour card, including its header, to open the details. The highlight now covers the entire card. If a neighbour uses both LoRa and Bluetooth, select either row to inspect that radio link.

![The selected Falcon card shows separate LoRa and Bluetooth readings](https://raw.githubusercontent.com/valeriogioia/RGNodeManager/v1.4.0/docs/screenshots/TopologyRelayMedia.png)

## 1.3.0 - 2026-12-28

### Radio signal indicators

Neighbour details show an indicative rating for the latest RSSI and, when the node's spreading factor is known, SNR. The ratings do not measure packet loss or prove link stability.

## 1.2.1 - 2026-12-28

### Direct neighbours that also relay announcements

**Combined** and **Radio observations** now show one card when a direct neighbour also forwards announcements. Select it to inspect the neighbour’s own signal. LoRa and Bluetooth readings stay separate. **List** keeps the original observations.

## 1.2.0 - 2026-12-28

### Three topology views

**Telemetry → Neighbours** opens in **Combined**. Compare the Mac’s last telemetry exchange with the radio announcements the board heard. **Active route** separates the request from the reply, including the first interface and hop count when available. **Radio observations** keeps signal readings, relay groups and filters. Use **Refresh route** for a fresh telemetry reading or **Refresh neighbours** for the radio tables. Both share the node’s one-minute limit.

### Restart to install an app update

Choose **Restart now** in the banner or **Settings → General** after an update has been verified. You can also keep working and install it on the next launch.

### TCP connection tests

Use **Test** or **Test all** while Manager is busy, including during a neighbour refresh. Testing TCP servers leaves the current Reticulum connection and any work in progress intact.

## 1.1.0 - 2026-12-28

### Telemetry setup

Open **Telemetry (LXMF) → Setup** to edit the announce interval and all four requester addresses. **This Mac** identifies the LXMF address Manager uses on this Mac.

### Confirm telemetry access removal

When an edit removes this Mac’s last requester entry, review the full LXMF address and confirm the loss of telemetry and radio neighbour access before sending. Moving the address to another slot needs no extra confirmation.

### Radio paths in Topology

Each incoming announce shows its reported hop count and the last relay before the receiver. Dotted lines distinguish earlier hops. Long paths group unknown relays into a single label. Signal readings describe only the last radio hop.

## 1.0.1 - 2026-12-27

### Automatic radio neighbour names

Search the list and topology by the names that identities, relays and devices publish through LXMF. Manager keeps your saved names first and looks up missing names automatically over Reticulum while you view Neighbours. The hash stays available even if a node publishes no name. During a refresh, see how many distinct neighbours the node heard and when the next check starts.

## 1.0.0 - 2026-12-27

### Signed and notarized Mac app

RGNode Manager 1.0.0 uses a Developer ID signature and Apple notarization. Extract the ZIP, move the app to Applications and open it normally. If you already use Manager, you can update from **Settings → General → Check now**. Your saved nodes and identity stay in place. macOS may ask you to allow access to existing Keychain items when you first open the signed app.

## 0.6.0 - 2026-12-27

### Radio neighbours

With RGNode 2.0.11 or later, enable Radio neighbours from Telemetry → Setup and review the change before sending. See direct and relayed LoRa and Bluetooth observations in a searchable list or a zoomable topology. Quick and Full share the one-minute telemetry interval. A previous local snapshot stays available while new pages arrive.

### Resume firmware updates and recover TCP speed

Resume an interrupted update using the same verified signature. A separate confirmation lets you replace a paused transfer from an older build. The board can reuse matching complete blocks.

TCP transfers now recover speed after packet loss. In a simulated 107-block transfer with five single-piece retries, total scheduled packet delays fell from 1,604.1 seconds to 86.1 seconds. These figures exclude network latency and board processing. Radio airtime limits still apply.

### Firmware updates over Reticulum

Install board firmware over a relay, a shared Reticulum instance or LoRa USB as well as direct TCP. The firmware window shows the hop count and first connection, warns about indirect routes and explains the delay between radio packets. Long transfers can continue while making progress. Firmware signing, user confirmation and trial rollback remain in place.

## 0.5.0 - 2026-12-21

### Telemetry

See the reply route and firmware transfer progress in **Overview**. The new **Network** tab tracks announcements, routing and relayed packets. **Radio & traffic** charts CRC errors and waits for a busy channel. **History** compares counters over the last hour, the last day and since restart. CSV export includes all 22 additional metrics when the node reports them. Existing readings stay available.

## 0.4.2 - 2026-12-21

### Public app updates

Update checks and downloads now use public GitHub releases without signing in. The private release option has been removed from **Settings → General**. Your daily check preference and last check time stay the same.

## 0.4.1 - 2026-12-21

### New app identifier

The app now uses the bundle identifier `org.gioia.rgnodemanager`. Your identity, signing key, saved nodes and history stay in place. macOS treats this build as a new app, so it may ask again for local network access and for permission to read the saved Keychain items. Version 0.4.0 cannot install this change in the app. Download the ZIP and replace the app manually.

## 0.4.0 - 2026-12-21

### Settings for all nodes

Open the gear or press **⌘,** for **General**, **Local identity** (⌘I) and **Connection** (⌥⌘,). The main toolbar keeps **Nodes** and the gear. After first setup, you can test connection changes in Settings without leaving the selected node. Switching tabs preserves your draft, and Manager asks before discarding unsaved changes.

### App updates on next launch

Use **Settings → General** to control daily checks, check immediately or enable access to private releases through GitHub CLI. Confirm a download to see progress and keep working. Manager verifies the signed update and installs it the next time you open the app. You can cancel before then.

### Telemetry and local history

Open **Telemetry (LXMF)** for battery, radio, interface and node readings. Setup can prepare permission for this Mac using a free requester slot. Choose manual or scheduled reads and export the selected node’s local history as CSV.

### Identity storage

Choose **Mac Keychain** or a passphrase-protected **Encrypted file** when creating or restoring an LXMF identity, adding a node or managing the shared identity. Switching storage keeps the same address for every node and preserves the previous copy.

## 0.3.0 - 2026-12-21

### Firmware updates for Heltec V4 and V4 R8

Choose **Firmware update…** on a saved node to compare the installed image with the latest stable RGNode release. On a direct TCP connection, Manager can sign and send a firmware difference over LXMF, resume an interrupted transfer and verify the restarted node. The board rolls back an unconfirmed trial after 15 minutes. This feature has been tested with a simulated board.

### Optional signing key in Keychain

Choose **Save signing key in Keychain on this Mac** when generating or unlocking an encrypted release key. Future updates can use the matching key without requesting the backup and passphrase again. You can remove the saved key from **Local identity**.

### App updates and releases

Check for newer versions of Manager from the app menu. Automatic checks run daily and can be turned off. The download link now follows the latest GitHub release. The new release tool prepares version numbers, notes, tags, checked Apple Silicon archives and SHA-256 checksums.

### Offline licenses

Open **About RGNode Manager** to read the included third-party notices and licenses.

## 0.2.2

- **Faster checks after a settings restart.** On a one-hop TCP route, Manager asks for signed status when the connection returns. It checks every two seconds for the first minute, then every five seconds for the second minute and every ten seconds thereafter. Radio and relayed routes retain the previous retry schedule. Settings still require a matching trial, readback and confirmation.
- **Clearer progress.** The app shows elapsed time and distinguishes TCP reconnection from waiting for a signed response.

### Restart benchmark

Two isolated Reticulum processes exchanged signed settings messages over loopback TCP. The simulated node closed its client socket one second after acknowledging the change. The listener stayed available for the automatic reconnect. Both versions ran with the same dependencies and included the initial five-second restart delay.

| Elapsed from receipt of the restart acknowledgement | 0.2.1 | 0.2.2 |
| --- | ---: | ---: |
| Start of settings readback | 20.07 s | 6.03 s |
| Confirmation received | 20.08 s | 6.04 s |

These are single-run measurements of the loopback scenario in `Engine/test_engine.py`. Hardware boot time, network recovery and radio airtime vary.
