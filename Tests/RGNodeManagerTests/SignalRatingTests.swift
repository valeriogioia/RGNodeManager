import Testing
@testable import RGNodeManager

/// Ratings follow the measured value, and SNR requires a valid node spreading factor.
@Test func radioSignalRatings() {
    #expect(SignalRating.strength(-80) == .good)
    #expect(SignalRating.strength(-65) == .excellent)
    #expect(SignalRating.strength(-100) == .fair)
    #expect(SignalRating.strength(nil) == nil)
    #expect(SignalRating.strength(.nan) == nil)
    #expect(SignalRating.snr(-5.75, factor: "SF8") == .fair)
    #expect(SignalRating.snr(-5.75, factor: "SF5") == .poor)
    #expect(SignalRating.snr(-5.75, factor: "SF12") == .excellent)
    #expect(SignalRating.snr(-5.75, factor: nil) == nil)
    #expect(SignalRating.snr(nil, factor: "SF8") == nil)
    #expect(SignalRating.factor("SF05") == nil)
    #expect(SignalRating.factor("SF13") == nil)
}
