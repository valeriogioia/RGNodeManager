import Foundation
import Testing

@testable import RGNodeManager

/// Combined is the initial view. Visiting the list does not discard the chosen topology.
@Test func topologyStartsCombinedAndRemembersTheMode() {
    var view = NeighbourPresentation()
    #expect(view.combined && view.showsRadio && view.showsRoute)
    view.mode = .radio
    #expect(!view.combined && view.showsRadio && !view.showsRoute)
    view.mode = .route
    #expect(!view.combined && !view.showsRadio && view.showsRoute)
    view.topology = false
    #expect(!view.combined && view.showsRadio && !view.showsRoute)
    view.topology = true
    #expect(view.mode == .route && view.showsRoute && !view.showsRadio)
}

/// A direct TCP request and a multi-hop radio reply can belong to the same exchange.
@Test func topologyKeepsDirectionsSeparate() throws {
    let sample = TelemetrySample(values: ["50": 4, "51": 0x003412ab, "52": 1],
                                 requestRoute: ReticulumRoute(hops: 1, connection: .tcp))
    let log = TelemetryLog(address: "station", samples: [sample])
    let route = try #require(TopologyExchange(log: log, node: "station"))
    #expect(route.request?.label == "TCP · 1 hop")
    #expect(route.request?.indirect == false)
    #expect(route.reply?.label == "LoRa · 4 hops")
    #expect(route.reply?.indirect == true)
    #expect(route.sample.replyNextHopText == "003412ab")
    #expect(!route.latestFailed)
    #expect(TopologyExchange(log: log, node: "another") == nil)
    #expect(TopologyExchange(log: TelemetryLog(samples: [sample]), node: "") == nil)
}

/// A timeout preserves the last exchange. A newer successful sample must stand on its own.
@Test func topologyUsesOneSuccessfulReading() throws {
    let good = TelemetrySample(values: ["50": 1, "51": 0, "52": 3],
                               requestRoute: ReticulumRoute(hops: 2, connection: .tcp))
    let failed = TelemetrySample(values: [:], failure: "Timed out")
    var log = TelemetryLog(address: "station", samples: [failed])
    #expect(TopologyExchange(log: log, node: "station") == nil)
    log.samples = [good, failed]
    let saved = try #require(TopologyExchange(log: log, node: "station"))
    #expect(saved.latestFailed)
    #expect(saved.request?.label == "First hop TCP · 2 hops")
    #expect(saved.replyInterface == "LAN (TCP)")
    #expect(saved.sample.replyNextHopText == "Direct")
    log.samples.append(TelemetrySample(values: ["4": 1], duration: 1, requestRoute: ReticulumRoute(hops: 0, connection: .unknown)))
    let latest = try #require(TopologyExchange(log: log, node: "station"))
    #expect(!latest.latestFailed)
    #expect(latest.request == nil && latest.reply == nil)
    #expect(latest.sample.replyNextHopText == "—")
}

/// Older archives and link deliveries can lack hop counts and the Mac's observation entirely.
@Test func topologySupportsIncompleteRouteMetrics() throws {
    let old = TelemetrySample(values: ["52": 3], duration: 1)
    let data = try JSONEncoder().encode(old)
    #expect(!String(decoding: data, as: UTF8.self).contains("requestRoute"))
    let decoded = try JSONDecoder().decode(TelemetrySample.self, from: data)
    var log = TelemetryLog(address: "station", samples: [decoded])
    #expect(decoded.valid)
    let legacy = try #require(TopologyExchange(log: log, node: "station"))
    #expect(legacy.request == nil)
    #expect(legacy.reply?.label == "LAN · Hops unknown")
    #expect(legacy.reply?.hops == nil)
    log.samples.append(TelemetrySample(values: ["50": 2, "52": 99],
                                       requestRoute: ReticulumRoute(hops: 1, connection: .lora)))
    let countOnly = try #require(TopologyExchange(log: log, node: "station"))
    #expect(countOnly.replyInterface == "—")
    #expect(countOnly.reply?.label == "2 hops")
    #expect(countOnly.request?.label == "LoRa USB · 1 hop")
    log.samples.append(TelemetrySample(values: ["50": -1, "51": -1],
                                       requestRoute: ReticulumRoute(hops: 2, connection: .local)))
    let invalid = try #require(TopologyExchange(log: log, node: "station"))
    #expect(invalid.reply == nil)
    #expect(invalid.request?.label == "Local instance · 2 hops")
}
