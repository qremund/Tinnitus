import Foundation

/// Butterworth band-stop filters built from an analog prototype and the bilinear transform.
public enum NotchDesign {
    /// Order of the low-pass prototype. The band-stop is twice this (10th order), one biquad per prototype pole.
    public static let prototypeOrder = 5

    /// Biquads in one notch.
    public static let sectionsPerNotch = prototypeOrder

    /// Sample rate used to work out the bands the diagrams and summaries show. Playback uses the real rate,
    /// which moves the edges of notches near the top of the range by a few hertz at most.
    public static let displaySampleRate = 48_000.0

    /// The span around a pure tone that gets the notch's full edge cut: a quarter tone either side, so a
    /// pitch that drifts a little from the match stays deeply notched.
    public static let pureToneSpanOctaves = 1.0 / 12

    /// Notch centered on the tinnitus pitch, `widthOctaves` wide between the -3 dB edges.
    public static func forTinnitus(centerHz: Double, widthOctaves: Double, sampleRate: Double) -> [BiquadCoefficients] {
        let edges = PitchMatching.notchEdges(centerHz: centerHz, widthOctaves: widthOctaves)
        return bandStop(lowHz: edges.low, highHz: edges.high, sampleRate: sampleRate)
    }

    /// The most separate notches in one ear. Each is `sectionsPerNotch` biquads, so this bounds the work per sample.
    public static let maxNotchesPerEar = 4

    /// The most a notch is wider than its matched sound. Wide matches stop here so the notch doesn't
    /// take out far more than the tinnitus.
    public static let widthMarginOctaves = 0.5

    /// The narrowest notch at all, used by the "Follow my match" setting. It keeps a pure tone notched
    /// when its pitch drifts a little from the match.
    public static let followMatchMinimumOctaves = 1.0 / 6

    /// Notch width for a match: twice the matched width, so the band's own edges are cut about 30 dB
    /// and not just by the 3 dB at the filter's edges, but at most the matched width plus
    /// `widthMarginOctaves`. Never narrower than `minimumOctaves` (the width chosen on the Profile tab)
    /// or `followMatchMinimumOctaves`.
    public static func notchWidth(matchedOctaves: Double, minimumOctaves: Double) -> Double {
        let matched = max(matchedOctaves, 0)
        let width = min(2 * matched, matched + widthMarginOctaves)
        return max(minimumOctaves, followMatchMinimumOctaves, width)
    }

    /// What one notch must do: cut the band from `low` to `high` at least as deeply as a notch of the
    /// chosen width would with no frequency warping. `edgeRatio` is the prototype frequency at the band's
    /// edges, so the cut there is 10 log10(1 + edgeRatio^(2N)) dB.
    struct Target {
        var low: Double
        var high: Double
        var edgeRatio: Double
    }

    /// The target for one match: its matched band (a quarter tone either side of a pure tone), cut as deeply
    /// at its edges as a notch `notchWidth` wide, centered in octaves, would cut them at a low pitch.
    static func target(for notch: NotchSpec, minimumWidthOctaves: Double) -> Target {
        let width = notchWidth(matchedOctaves: notch.matchedWidthOctaves, minimumOctaves: minimumWidthOctaves)
        let span = notch.matchedWidthOctaves > 0 ? notch.matchedWidthOctaves : pureToneSpanOctaves
        let band = PitchMatching.notchEdges(centerHz: notch.centerHz, widthOctaves: span)
        let r = pow(2, width / 2)
        let q = pow(2, span / 2)
        return Target(low: band.low, high: band.high, edgeRatio: (r - 1 / r) * q / (q * q - 1))
    }

    /// One target per match, lowest first. Matches that overlap keep notches of their own, which run in
    /// series, so each keeps its full cut. Only when more than `maxBands` remain (a mono song carries both
    /// ears' matches) are the two closest joined: the joined notch covers both matched bands and cuts their
    /// outer edges as deeply as the deeper of the two, so every match inside keeps at least its own cut.
    static func targets(notches: [NotchSpec], minimumWidthOctaves: Double, maxBands: Int) -> [Target] {
        var targets = notches.filter { $0.centerHz > 0 }
            .map { target(for: $0, minimumWidthOctaves: minimumWidthOctaves) }
            .sorted { $0.low < $1.low }
        while targets.count > max(maxBands, 1) {
            var closest = 0
            var smallestGap = Double.infinity
            for i in 0..<(targets.count - 1) {
                let gap = log2(targets[i + 1].low / targets[i].high)
                if gap < smallestGap {
                    smallestGap = gap
                    closest = i
                }
            }
            let a = targets[closest], b = targets[closest + 1]
            targets[closest] = Target(low: min(a.low, b.low), high: max(a.high, b.high), edgeRatio: max(a.edgeRatio, b.edgeRatio))
            targets.remove(at: closest + 1)
        }
        return targets
    }

    /// The analog design for a target, after prewarping: center w0^2 and bandwidth, in units of 2 fs tan(pi f / fs).
    ///
    /// The bilinear transform squeezes high frequencies, so a notch centered in hertz is lopsided once
    /// digitized: shallow on its low side. Centering it on the matched band's prewarped edges instead cuts
    /// both edges equally, at every pitch.
    static func analog(_ target: Target, sampleRate: Double) -> (w0Squared: Double, bandwidth: Double) {
        let maxHz = sampleRate * 0.45
        let low = min(max(target.low, 10), maxHz * 0.99)
        let high = min(max(target.high, low * 1.001), maxHz)
        let k = 2 * sampleRate
        let tLow = k * tan(Double.pi * low / sampleRate)
        let tHigh = k * tan(Double.pi * high / sampleRate)
        let w0Squared = tLow * tHigh
        // The prototype frequency at either edge is B t / |t^2 - w0^2| = B tHigh / (tHigh^2 - w0^2).
        let bandwidth = target.edgeRatio * (tHigh * tHigh - w0Squared) / tHigh
        return (w0Squared, bandwidth)
    }

    /// The -3 dB edges, in hertz, of the notch built for a target.
    static func edges(_ target: Target, sampleRate: Double) -> (low: Double, high: Double) {
        let (w0Squared, bandwidth) = analog(target, sampleRate: sampleRate)
        let k = 2 * sampleRate
        let omega1 = (-bandwidth + (bandwidth * bandwidth + 4 * w0Squared).squareRoot()) / 2
        let omega2 = omega1 + bandwidth
        return (sampleRate / Double.pi * atan(omega1 / k), sampleRate / Double.pi * atan(omega2 / k))
    }

    /// The bands removed for `notches`, each from its own match, lowest first: the -3 dB edges of the notches
    /// that play at `sampleRate`. Notches may overlap.
    public static func bands(notches: [NotchSpec], minimumWidthOctaves: Double, sampleRate: Double = displaySampleRate,
                             maxBands: Int = maxNotchesPerEar) -> [(low: Double, high: Double)] {
        targets(notches: notches, minimumWidthOctaves: minimumWidthOctaves, maxBands: maxBands)
            .map { edges($0, sampleRate: sampleRate) }
    }

    /// The band one match's notch removes on its own.
    public static func band(for notch: NotchSpec, minimumWidthOctaves: Double, sampleRate: Double = displaySampleRate) -> (low: Double, high: Double) {
        edges(target(for: notch, minimumWidthOctaves: minimumWidthOctaves), sampleRate: sampleRate)
    }

    /// Notches for every match in one ear, in series, each from its own match. Empty when there are none.
    public static func forTinnitus(notches: [NotchSpec], minimumWidthOctaves: Double, sampleRate: Double,
                                   maxBands: Int = maxNotchesPerEar) -> [BiquadCoefficients] {
        targets(notches: notches, minimumWidthOctaves: minimumWidthOctaves, maxBands: maxBands).flatMap {
            let (w0Squared, bandwidth) = analog($0, sampleRate: sampleRate)
            return bandStop(w0Squared: w0Squared, bandwidth: bandwidth, sampleRate: sampleRate)
        }
    }

    /// Band-stop with -3 dB points at `lowHz` and `highHz`, unity gain well outside the band.
    public static func bandStop(lowHz: Double, highHz: Double, sampleRate: Double) -> [BiquadCoefficients] {
        let maxHz = sampleRate * 0.45
        let f1 = min(max(lowHz, 10), maxHz * 0.99)
        let f2 = min(max(highHz, f1 * 1.01), maxHz)

        // Prewarp the edges so the digital filter lands exactly on them.
        let k = 2 * sampleRate
        let omega1 = k * tan(Double.pi * f1 / sampleRate)
        let omega2 = k * tan(Double.pi * f2 / sampleRate)
        return bandStop(w0Squared: omega1 * omega2, bandwidth: omega2 - omega1, sampleRate: sampleRate)
    }

    /// Band-stop from its prewarped analog center (w0^2) and bandwidth, `prototypeOrder` biquads.
    static func bandStop(w0Squared: Double, bandwidth: Double, sampleRate: Double) -> [BiquadCoefficients] {
        let k = 2 * sampleRate
        // Each prototype pole p maps to the roots of s^2 - (B/p) s + w0^2. Taking the upper-half
        // poles and pairing every root with its conjugate gives real second-order sections. An odd
        // order adds the real pole p = -1, whose quadratic s^2 + B s + w0^2 is a section by itself.
        var sections: [BiquadCoefficients] = []
        for i in stride(from: 1, through: prototypeOrder / 2, by: 1) {
            let angle = Double.pi * Double(2 * i + prototypeOrder - 1) / Double(2 * prototypeOrder)
            let pole = Complex(re: cos(angle), im: sin(angle))
            let c = Complex(re: bandwidth, im: 0) / pole
            let disc = Complex.sqrt(c * c - Complex(re: 4 * w0Squared, im: 0))
            for root in [(c + disc) * 0.5, (c - disc) * 0.5] {
                sections.append(bilinearSection(a1: -2 * root.re, a0: root.magnitudeSquared, w0Squared: w0Squared, k: k))
            }
        }
        if prototypeOrder % 2 == 1 {
            sections.append(bilinearSection(a1: bandwidth, a0: w0Squared, w0Squared: w0Squared, k: k))
        }
        return sections
    }

    /// Digitizes H(s) = g (s^2 + w0^2) / (s^2 + a1 s + a0), with g chosen for unity gain at DC.
    private static func bilinearSection(a1: Double, a0: Double, w0Squared: Double, k: Double) -> BiquadCoefficients {
        let g = a0 / w0Squared
        let b2 = g
        let b0 = g * w0Squared
        let kk = k * k
        let norm = kk + a1 * k + a0
        return BiquadCoefficients(
            b0: (b2 * kk + b0) / norm,
            b1: 2 * (b0 - b2 * kk) / norm,
            b2: (b2 * kk + b0) / norm,
            a1: 2 * (a0 - kk) / norm,
            a2: (kk - a1 * k + a0) / norm
        )
    }
}

/// One notch to cut: the matched pitch and the width of the matched sound (0 for a pure tone).
public struct NotchSpec: Hashable, Sendable {
    public var centerHz: Double
    public var matchedWidthOctaves: Double

    public init(centerHz: Double, matchedWidthOctaves: Double = 0) {
        self.centerHz = centerHz
        self.matchedWidthOctaves = matchedWidthOctaves
    }
}

/// Just enough complex arithmetic for filter design.
struct Complex {
    var re: Double
    var im: Double

    var magnitudeSquared: Double { re * re + im * im }

    static func + (a: Complex, b: Complex) -> Complex { Complex(re: a.re + b.re, im: a.im + b.im) }
    static func - (a: Complex, b: Complex) -> Complex { Complex(re: a.re - b.re, im: a.im - b.im) }
    static func * (a: Complex, b: Complex) -> Complex {
        Complex(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re)
    }
    static func * (a: Complex, s: Double) -> Complex { Complex(re: a.re * s, im: a.im * s) }
    static func / (a: Complex, b: Complex) -> Complex {
        let d = b.magnitudeSquared
        return Complex(re: (a.re * b.re + a.im * b.im) / d, im: (a.im * b.re - a.re * b.im) / d)
    }

    static func sqrt(_ z: Complex) -> Complex {
        let r = z.magnitudeSquared.squareRoot()
        let re = ((r + z.re) / 2).squareRoot()
        let im = ((r - z.re) / 2).squareRoot()
        return Complex(re: re, im: z.im < 0 ? -im : im)
    }
}
