// VoiceBands.swift - twelve frequency bands of a voice, one for each of the orb's ribbons (WOR-793, WOR-985).
//
// The orb's ribbons used to follow one loudness number. Each ribbon now follows one band of the sound: ribbon 1 the lowest, ribbon 12
// the highest, so a high sound lifts only the high ribbons. Audio goes in (the microphone while the person talks, the agent's voice
// while it speaks) and twelve levels, 0 to 1, come out.
//
// A band is the energy of the FFT bins between two log-spaced edges (90 Hz to 7 kHz). Each band's level rises and falls smoothly. The
// bands are measured against ONE shared reference, the loudest band's recent peak, so the pitch of a voice shows: a deep voice lifts
// the low ribbons and leaves the high ones nearly still, and a high voice does the reverse. A voice is far weaker in the highs than in
// the lows, so the highs are lifted first by `tiltDB`, a boost that grows from the lowest band to the highest. (Measured against its
// own peak, every band reached full height whatever the pitch, and the orb looked the same for every voice.)
//
// Frames are kept with their audio time: the speaker feeds frames when it schedules them, ahead of when they play, and the orb reads
// the levels for the time being heard now (`levels(at:)`).

import Accelerate
import Foundation

public nonisolated final class VoiceBands: @unchecked Sendable {
    /// What shapes the levels: the values approved for the orb in WOR-985. (WOR-1073 tried a shared reference for every band with a tilt,
    /// a knee and a ceiling, so each ribbon heard only its own pitch; on a real voice that was quieter and less connected, WOR-1077.)
    public struct Tuning: Equatable, Sendable {
        /// Seconds for a band to rise most of the way to a louder sound.
        public var rise = 0.030
        /// Seconds for a band to fall most of the way back to rest.
        public var fall = 0.150
        /// Seconds for a band's remembered peak to fade by 63%. Long, so a pause does not make the next word read as full volume.
        public var peakDecay = 3.0
        /// The weakest peak (as a sound's amplitude, 1 = full scale) a band is measured against: below it a band reads near rest. Low
        /// enough for a quiet microphone: a band's amplitude is the root of its bins' power, a small share of the waveform's peak, and a
        /// USB microphone's speech peaks a few thousandths (WOR-1076: at 0.004 such a voice never lifted the orb).
        public var floor = 0.0005
        /// A band is never measured against less than this share of the loudest band's peak. Low: each band is judged mostly by its own
        /// peak, so every ribbon reaches full height whatever the pitch. 1 would be one shared reference for every band.
        public var relativeFloor = 0.2
        /// Boost of the highest band over the lowest, in dB, growing from band to band. 0: none.
        public var tiltDB = 0.0
        /// Shapes the level: above 1 keeps quiet bands lower and makes peaks crisper.
        public var curve = 1.3
        /// Rounds the top of the level (`tanh`), so ordinary speech does not reach the ceiling. 0 is linear.
        public var kneeGain = 0.0
        /// The most a band can reach, 0 to 1.
        public var ceiling = 1.0

        public init() {}
    }

    public static let bandCount = 12
    public static let lowestHz = 90.0
    public static let highestHz = 7000.0

    private struct Frame {
        var time: Double
        var levels: [Double]
    }

    public let sampleRate: Double
    private let size: Int
    private let hop: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let hann: [Float]
    private let ranges: [Range<Int>]

    private let lock = NSLock()
    private var tuningValue = Tuning()
    private var buffer: [Float] = []
    private var bufferEnd: Double?
    private var peaks = [Double](repeating: 0, count: VoiceBands.bandCount)
    private var smoothed = [Double](repeating: 0, count: VoiceBands.bandCount)
    private var queue: [Frame] = []
    private var current = [Double](repeating: 0, count: VoiceBands.bandCount)
    private var currentTime = -Double.infinity
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var magnitudes: [Float]

    /// - Parameter sampleRate: the audio's rate in Hz. The FFT window is 1024 samples, or 2048 above 24 kHz, so the lowest band
    ///   always covers at least one bin.
    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let size = sampleRate > 24_000 ? 2048 : 1024
        self.size = size
        self.hop = size / 2
        self.log2n = vDSP_Length(log2(Double(size)))
        self.setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(size))), FFTRadix(kFFTRadix2))!
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        // `vDSP_HANN_NORM` scales the window to unit power; the amplitude calibration below wants the plain (peak 1) Hann.
        let norm = window.max() ?? 1
        self.hann = window.map { $0 / norm }
        self.ranges = Self.binRanges(sampleRate: sampleRate, size: size)
        self.windowed = [Float](repeating: 0, count: size)
        self.real = [Float](repeating: 0, count: size / 2)
        self.imag = [Float](repeating: 0, count: size / 2)
        self.magnitudes = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// The thirteen band edges in Hz, log-spaced from `lowestHz` to `highestHz`.
    public static func edges() -> [Double] {
        let ratio = pow(highestHz / lowestHz, 1 / Double(bandCount))
        return (0...bandCount).map { lowestHz * pow(ratio, Double($0)) }
    }

    /// The FFT bins each band covers: from its lower edge to its upper, and at least one bin (the top is capped below Nyquist).
    static func binRanges(sampleRate: Double, size: Int) -> [Range<Int>] {
        let edges = edges()
        let binWidth = sampleRate / Double(size)
        let top = size / 2 - 1
        return (0..<bandCount).map { band in
            let lower = min(top - 1, max(1, Int((edges[band] / binWidth).rounded(.down))))
            let upper = min(top, max(lower + 1, Int((edges[band + 1] / binWidth).rounded(.up))))
            return lower..<upper
        }
    }

    public var tuning: Tuning {
        get { lock.withLock { tuningValue } }
        set { lock.withLock { tuningValue = newValue } }
    }

    /// Forgets the sound heard so far, the peaks and the levels.
    public func reset() {
        lock.withLock {
            buffer.removeAll(keepingCapacity: true)
            bufferEnd = nil
            peaks = [Double](repeating: 0, count: Self.bandCount)
            smoothed = [Double](repeating: 0, count: Self.bandCount)
            queue.removeAll(keepingCapacity: true)
            current = [Double](repeating: 0, count: Self.bandCount)
            currentTime = -Double.infinity
        }
    }

    /// Adds `samples` (mono, `sampleRate`), the first of which is heard at `time` (any steady clock, in seconds).
    public func ingest(_ samples: UnsafeBufferPointer<Float>, at time: TimeInterval) {
        guard !samples.isEmpty else { return }
        lock.withLock {
            // A gap or a jump in time starts the window afresh, so old sound is never joined to new.
            if let end = bufferEnd, abs(time - end) > 0.25 { buffer.removeAll(keepingCapacity: true) }
            buffer.append(contentsOf: samples)
            let end = time + Double(samples.count) / sampleRate
            bufferEnd = end
            while buffer.count >= size {
                let frameEnd = end - Double(buffer.count - size) / sampleRate
                let levels = advanceFrame(hopSeconds: Double(hop) / sampleRate)
                queue.append(Frame(time: frameEnd, levels: levels))
                buffer.removeFirst(hop)
            }
            // Nobody reading for a while (a microphone with the orb hidden) must not grow the queue.
            if queue.count > 600 { queue.removeFirst(queue.count - 300) }
        }
    }

    /// The twelve levels (0 to 1, lowest band first) of the sound heard at `time`: the latest frame at or before it.
    ///
    /// Once no sound has arrived for a third of a second (a voice that stopped, a muted or hidden source), the levels are 0.
    public func levels(at time: TimeInterval) -> [Double] {
        lock.withLock {
            var drop = 0
            while drop < queue.count, queue[drop].time <= time {
                current = queue[drop].levels
                currentTime = queue[drop].time
                drop += 1
            }
            if drop > 0 { queue.removeFirst(drop) }
            return time - currentTime > 0.3 ? [Double](repeating: 0, count: Self.bandCount) : current
        }
    }

    // MARK: One FFT frame

    /// Reads the first `size` samples of `buffer`, updates every band's peak and smoothed level, returns the shaped levels.
    ///
    /// Per band: lift the highs (`tiltDB`), remember the peak, measure against the shared reference, smooth (`rise` / `fall`), shape
    /// (`curve`), round the top (`kneeGain`) and cap it (`ceiling`). The same stages, in the same order, as `OrbSim` in `VoiceOrbLab`.
    private func advanceFrame(hopSeconds dt: Double) -> [Double] {
        let amplitudes = bandAmplitudes()
        let t = tuningValue
        let last = Double(Self.bandCount - 1)
        let heard = (0..<Self.bandCount).map { amplitudes[$0] * pow(10, t.tiltDB * Double($0) / last / 20) }
        for band in 0..<Self.bandCount {
            peaks[band] = max(heard[band], peaks[band] * exp(-dt / max(0.05, t.peakDecay)))
        }
        let loudest = peaks.max() ?? 0
        var out = [Double](repeating: 0, count: Self.bandCount)
        for band in 0..<Self.bandCount {
            let reference = max(peaks[band], t.relativeFloor * loudest, t.floor)
            let target = min(1, heard[band] / reference)
            let tau = target > smoothed[band] ? t.rise : t.fall
            smoothed[band] += (target - smoothed[band]) * (1 - exp(-dt / max(0.001, tau)))
            var level = pow(min(1, max(0, smoothed[band])), t.curve)
            if t.kneeGain > 0 { level = tanh(t.kneeGain * level) / tanh(t.kneeGain) }
            out[band] = level * min(1, max(0, t.ceiling))
        }
        return out
    }

    /// Each band's amplitude: the square root of the summed power of its bins, scaled so a sine of amplitude A reads about A.
    private func bandAmplitudes() -> [Double] {
        buffer.withUnsafeBufferPointer { source in
            vDSP_vmul(source.baseAddress!, 1, hann, 1, &windowed, 1, vDSP_Length(size))
        }
        let half = size / 2
        real.withUnsafeMutableBufferPointer { realPointer in
            imag.withUnsafeMutableBufferPointer { imagPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imagPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                magnitudes.withUnsafeMutableBufferPointer { out in
                    vDSP_zvmags(&split, 1, out.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
        // A real FFT packed this way is scaled by 2, and a sine's energy is shared with the Hann window's 0.5 gain: amplitude =
        // 2 * |X| / N, which reads a full-scale sine as about 1.
        let scale = 2 / Double(size)
        return ranges.map { range in
            var power = 0.0
            for bin in range { power += Double(magnitudes[bin]) }
            return scale * power.squareRoot()
        }
    }
}
