import Foundation
import Testing
@testable import Work42UI

// WOR-793 / WOR-985: twelve frequency bands of a voice, one for each of the orb's ribbons.
struct VoiceBandsTests {

    private let sampleRate = 24_000.0

    /// `seconds` of a sine of `frequency` Hz and `amplitude`, fed in 20 ms chunks starting at `start`; returns the time after it.
    @discardableResult
    private func feed(_ bands: VoiceBands, frequency: Double, amplitude: Float = 0.5, seconds: Double, from start: Double) -> Double {
        let chunk = Int(sampleRate * 0.02)
        var time = start
        var written = 0
        let total = Int(sampleRate * seconds)
        while written < total {
            let count = min(chunk, total - written)
            let samples = (0..<count).map { index -> Float in
                frequency == 0 ? 0 : amplitude * Float(sin(2 * Double.pi * frequency * Double(written + index) / sampleRate))
            }
            samples.withUnsafeBufferPointer { bands.ingest($0, at: time) }
            written += count
            time += Double(count) / sampleRate
        }
        return time
    }

    @Test func thereAreTwelveBandsEdgedFrom90HzTo7kHz() {
        let edges = VoiceBands.edges()
        #expect(edges.count == 13)
        #expect(abs(edges[0] - 90) < 0.001 && abs(edges[12] - 7000) < 0.001)
        #expect(zip(edges, edges.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func everyBandCoversAtLeastOneBinAtAnyRate() {
        for rate in [16_000.0, 24_000, 44_100, 48_000] {
            let size = rate > 24_000 ? 2048 : 1024
            let ranges = VoiceBands.binRanges(sampleRate: rate, size: size)
            #expect(ranges.count == 12)
            #expect(ranges.allSatisfy { !$0.isEmpty && $0.upperBound < size / 2 })
            #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.lowerBound <= $1.lowerBound })
        }
    }

    @Test func aLowSoundLiftsTheLowRibbonsOnly() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let end = feed(bands, frequency: 150, seconds: 0.6, from: 100)
        let levels = bands.levels(at: end)
        #expect(levels.count == 12)
        #expect(levels[1] > 0.8, "150 Hz is in band 2: \(levels)")
        #expect(levels[4...].allSatisfy { $0 < 0.15 }, "the highs stay at rest: \(levels)")
    }

    @Test func aHighSoundLiftsTheHighRibbonsOnly() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let end = feed(bands, frequency: 5000, seconds: 0.6, from: 100)
        let levels = bands.levels(at: end)
        #expect(levels[11] > 0.8, "5 kHz is in band 12: \(levels)")
        #expect(levels[..<8].allSatisfy { $0 < 0.15 }, "the lows stay at rest: \(levels)")
    }

    @Test func aBandFallsBackToRestWhenTheSoundStops() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let loud = feed(bands, frequency: 150, seconds: 0.4, from: 100)
        #expect(bands.levels(at: loud)[1] > 0.8)
        let silent = feed(bands, frequency: 0, seconds: 1.0, from: loud)
        #expect(bands.levels(at: silent).allSatisfy { $0 < 0.05 })
    }

    @Test func aBandRisesFasterThanItFalls() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let start = 100.0
        let loud = feed(bands, frequency: 150, seconds: 0.1, from: start)
        let risen = bands.levels(at: loud)[1]
        let quiet = feed(bands, frequency: 0, seconds: 0.1, from: loud)
        let fallen = bands.levels(at: quiet)[1]
        #expect(risen > 0.5, "up within 100 ms: \(risen)")
        #expect(fallen > 0.05, "still falling 100 ms after: \(fallen)")
        #expect(fallen < risen)
    }

    @Test func levelsAreAlwaysBetweenZeroAndOne() {
        let bands = VoiceBands(sampleRate: sampleRate)
        var time = 0.0
        for frequency in [100.0, 400, 1500, 3000, 6000, 0, 250] {
            time = feed(bands, frequency: frequency, amplitude: 1, seconds: 0.2, from: time)
            #expect(bands.levels(at: time).allSatisfy { $0 >= 0 && $0 <= 1 })
        }
    }

    @Test func levelsFollowTheTimeBeingHeardNotTheTimeFed() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let end = feed(bands, frequency: 150, seconds: 0.5, from: 100)
        #expect(bands.levels(at: 99).allSatisfy { $0 == 0 }, "nothing has played yet")
        #expect(bands.levels(at: 100.2).contains { $0 > 0 })
        #expect(bands.levels(at: end)[1] > 0.8)
    }

    @Test func resetForgetsEverything() {
        let bands = VoiceBands(sampleRate: sampleRate)
        let end = feed(bands, frequency: 150, seconds: 0.5, from: 100)
        bands.reset()
        #expect(bands.levels(at: end).allSatisfy { $0 == 0 })
    }
}
