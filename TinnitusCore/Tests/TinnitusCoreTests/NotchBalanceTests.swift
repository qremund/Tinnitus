import XCTest
@testable import TinnitusCore

/// The notch evaluation of 2026-12-08: overlapping matches keep their cut, and notches cut both edges of a
/// matched band equally at every pitch.
final class NotchBalanceTests: XCTestCase {
    private func cut(_ sections: [BiquadCoefficients], _ hz: Double, _ sampleRate: Double) -> Double {
        -BiquadCascade(sections).magnitudeDB(atHz: hz, sampleRate: sampleRate)
    }

    /// The matched band's edges: the hiss's own edges, or a quarter tone either side of a pure tone.
    private func matchEdges(_ notch: NotchSpec) -> (low: Double, high: Double) {
        let span = notch.matchedWidthOctaves > 0 ? notch.matchedWidthOctaves : NotchDesign.pureToneSpanOctaves
        return PitchMatching.notchEdges(centerHz: notch.centerHz, widthOctaves: span)
    }

    /// The edge cut the width rule gives with no frequency warping, from the prototype's own formula.
    private func expectedEdgeCut(_ notch: NotchSpec, minimum: Double) -> Double {
        let target = NotchDesign.target(for: notch, minimumWidthOctaves: minimum)
        return 10 * log10(1 + pow(target.edgeRatio, Double(2 * NotchDesign.prototypeOrder)))
    }

    func testEdgeCutsMatchTheWidthRule() {
        let follow = NotchDesign.followMatchMinimumOctaves
        XCTAssertEqual(expectedEdgeCut(NotchSpec(centerHz: 1000), minimum: follow), 30.1, accuracy: 0.1)
        XCTAssertEqual(expectedEdgeCut(NotchSpec(centerHz: 1000, matchedWidthOctaves: 0.25), minimum: follow), 30.3, accuracy: 0.1)
        XCTAssertEqual(expectedEdgeCut(NotchSpec(centerHz: 1000, matchedWidthOctaves: 1), minimum: follow), 18.8, accuracy: 0.1)
    }

    func testBothMatchedEdgesAreCutEquallyAtEveryPitch() {
        for sampleRate in [44_100.0, 48_000.0] {
            for center in [250.0, 500, 1000, 2000, 4000, 8000, 12_000, 16_000] {
                for width in [0.0, 1.0 / 12, 0.25, 0.5, 1] {
                    let notch = NotchSpec(centerHz: center, matchedWidthOctaves: width)
                    let edges = matchEdges(notch)
                    guard edges.high < sampleRate * 0.45 else { continue } // Above the clamp, nothing to balance.
                    let sections = NotchDesign.forTinnitus(notches: [notch], minimumWidthOctaves: NotchDesign.followMatchMinimumOctaves, sampleRate: sampleRate)
                    let low = cut(sections, edges.low, sampleRate)
                    let high = cut(sections, edges.high, sampleRate)
                    let expected = expectedEdgeCut(notch, minimum: NotchDesign.followMatchMinimumOctaves)
                    let label = "\(center) Hz, \(width) oct, \(sampleRate)"
                    XCTAssertEqual(low, high, accuracy: 1, label)
                    XCTAssertEqual(low, expected, accuracy: 0.3, label)
                    XCTAssertGreaterThan(cut(sections, center, sampleRate), 60, label)
                    for section in sections {
                        XCTAssertLessThan(abs(section.a2), 1, label)
                        XCTAssertLessThan(abs(section.a1), 1 + section.a2, label)
                    }
                }
            }
        }
    }

    func testOverlappingMatchesEachKeepTheirCut() {
        let sampleRate = 48_000.0
        let tone = NotchSpec(centerHz: 3000)
        let hiss = NotchSpec(centerHz: 3400, matchedWidthOctaves: 0.25)
        let sections = NotchDesign.forTinnitus(notches: [tone, hiss], minimumWidthOctaves: NotchDesign.followMatchMinimumOctaves, sampleRate: sampleRate)
        XCTAssertEqual(sections.count, 2 * NotchDesign.sectionsPerNotch)
        for notch in [tone, hiss] {
            let edges = matchEdges(notch)
            XCTAssertGreaterThan(cut(sections, edges.low, sampleRate), 29, "\(notch.centerHz) low edge")
            XCTAssertGreaterThan(cut(sections, edges.high, sampleRate), 29, "\(notch.centerHz) high edge")
            XCTAssertGreaterThan(cut(sections, notch.centerHz, sampleRate), 100, "\(notch.centerHz) pitch")
        }
    }

    func testJoinedNotchesForAMonoSongKeepEveryMatchsCut() {
        // Both ears' matches together: six notches, so the closest pairs join to fit four.
        let sampleRate = 44_100.0
        let notches = [NotchSpec(centerHz: 1000), NotchSpec(centerHz: 1100, matchedWidthOctaves: 0.25),
                       NotchSpec(centerHz: 3000), NotchSpec(centerHz: 3300),
                       NotchSpec(centerHz: 6000, matchedWidthOctaves: 0.5), NotchSpec(centerHz: 12_000)]
        let pitches = EarPitches(leftNotches: Array(notches.prefix(3)), rightNotches: Array(notches.suffix(3)))
        let sections = pitches.combinedNotch(widthOctaves: NotchDesign.followMatchMinimumOctaves, sampleRate: sampleRate)
        XCTAssertEqual(sections.count, NotchFilterBank.maxSections)
        for notch in notches {
            let edges = matchEdges(notch)
            let expected = expectedEdgeCut(notch, minimum: NotchDesign.followMatchMinimumOctaves)
            XCTAssertGreaterThan(cut(sections, edges.low, sampleRate), expected - 1, "\(notch.centerHz) low edge")
            XCTAssertGreaterThan(cut(sections, edges.high, sampleRate), expected - 1, "\(notch.centerHz) high edge")
        }
    }

    func testShownBandIsTheNotchsMinus3DBEdges() {
        let sampleRate = NotchDesign.displaySampleRate
        for (center, width) in [(500.0, 0.0), (4000, 0.25), (12_000, 1.0), (16_000, 1.0)] {
            let notch = NotchSpec(centerHz: center, matchedWidthOctaves: width)
            let band = NotchDesign.band(for: notch, minimumWidthOctaves: NotchDesign.followMatchMinimumOctaves)
            let sections = NotchDesign.forTinnitus(notches: [notch], minimumWidthOctaves: NotchDesign.followMatchMinimumOctaves, sampleRate: sampleRate)
            XCTAssertEqual(cut(sections, band.low, sampleRate), 3.01, accuracy: 0.05, "\(center) low")
            XCTAssertEqual(cut(sections, band.high, sampleRate), 3.01, accuracy: 0.05, "\(center) high")
            XCTAssertLessThan(band.high, sampleRate / 2)
        }
    }
}
