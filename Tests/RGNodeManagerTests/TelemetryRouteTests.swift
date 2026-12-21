import Testing

@testable import RGNodeManager

/// Keep older replies and unsuccessful reads free from stale route or transfer information.
@Test func telemetryOptionalRouteGroups() {
    let old = TelemetrySample(values: ["44": 3, "48": 0x020107])
    #expect(!old.hasReplyRoute)
    #expect(!old.hasFirmwareTransfer)
    let failed = TelemetrySample(values: ["52": 1, "44": 3, "56": 2], failure: "Failed")
    #expect(!failed.hasReplyRoute)
    #expect(!failed.hasFirmwareTransfer)
    let counts = TelemetrySample(values: ["54": 0, "55": 3])
    #expect(counts.hasReplyRoute)
    #expect(TelemetryCounter.unacknowledged.value(in: counts) == 0)
    #expect(TelemetryCounter.doubts.value(in: counts) == 3)
}

/// A reply on a link can have just a side. Missing fields are distinct from a direct route.
@Test func telemetryReplyRouteSides() {
    let sides: [Int64: String] = [1: "LoRa", 2: "WAN", 3: "LAN", 4: "Bluetooth"]
    for (side, name) in sides {
        let link = TelemetrySample(values: ["52": side])
        #expect(link.hasReplyRoute)
        #expect(link.replyInterface?.name == name)
        #expect(link.replyNextHopText == "—")
        #expect(link.metricText("50") == "—")
        #expect(link.metricText("53", unit: " min") == "—")
    }
    let neighbour = TelemetrySample(values: ["50": 0, "51": 0, "53": 0])
    #expect(neighbour.replyInterface == nil)
    #expect(neighbour.replyNextHopText == "Direct")
    #expect(neighbour.metricText("50") == "0")
    #expect(neighbour.metricText("53", unit: " min") == "0 min")
}

/// Format the next hop in network order and keep the wire unit of whole minutes.
@Test func telemetryReplyRoutePrefix() {
    let route = TelemetrySample(values: ["50": 2, "51": 0xa1b2c3d4, "52": 1, "53": 12])
    #expect(route.replyNextHopText == "a1b2c3d4")
    #expect(route.metricText("53", unit: " min") == "12 min")
    #expect(TelemetrySample(values: ["51": 0xab]).replyNextHopText == "000000ab")
    #expect(TelemetrySample(values: ["51": 0xffffffff]).replyNextHopText == "ffffffff")
    #expect(TelemetrySample(values: ["51": -1]).replyNextHopText == "—")
}

/// Only display a transfer for a receiving node, with pieces counted independently of blocks.
@Test func telemetryFirmwareTransferProgress() {
    let sample = TelemetrySample(values: ["44": 3, "56": 128, "57": 200, "58": 6])
    #expect(sample.hasFirmwareTransfer)
    #expect(!sample.hasReplyRoute)
    #expect(sample.storedBlockProgress?.fraction == 0.64)
    #expect(sample.storedBlockProgress?.percent == "64%")
    #expect(sample.storedBlockText == "128 of 200 blocks stored")
    #expect(sample.currentBlockText == "6 pieces")
    #expect(!TelemetrySample(values: ["56": 128, "57": 200]).hasFirmwareTransfer)
    #expect(!TelemetrySample(values: ["44": 4, "56": 200, "57": 200]).hasFirmwareTransfer)
    #expect(TelemetrySample(values: ["44": 3, "58": 1]).currentBlockText == "1 piece")
}

/// Do not report a missing reading as zero, infer a denominator or round up to a completed image.
@Test func telemetryFirmwareTransferLimits() {
    let partial = TelemetrySample(values: ["44": 3, "58": 0])
    #expect(partial.hasFirmwareTransfer)
    #expect(partial.currentBlockText == "0 pieces")
    #expect(partial.storedBlockProgress == nil)
    let start = TelemetrySample(values: ["44": 3, "56": 0, "57": 512])
    #expect(start.currentBlockText == "—")
    #expect(start.storedBlockProgress?.percent == "0%")
    #expect(TelemetrySample(values: ["56": 511, "57": 512]).storedBlockProgress?.percent == "99%")
    #expect(TelemetrySample(values: ["56": 512, "57": 512]).storedBlockProgress?.percent == "100%")
    #expect(TelemetrySample(values: ["56": 1]).storedBlockProgress == nil)
    #expect(TelemetrySample(values: ["56": 0, "57": 0]).storedBlockProgress == nil)
    #expect(TelemetrySample(values: ["56": 2, "57": 1]).storedBlockProgress == nil)
}
