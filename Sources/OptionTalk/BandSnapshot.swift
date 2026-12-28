import Foundation

/// The visual meter always has exactly seven lanes, ordered from bass to treble.
struct BandSnapshot: Equatable, Sendable {
    var bass: Double = 0
    var low: Double = 0
    var lowMid: Double = 0
    var mid: Double = 0
    var highMid: Double = 0
    var presence: Double = 0
    var air: Double = 0

    static let zero = BandSnapshot()
    var levels: [Double] { [bass, low, lowMid, mid, highMid, presence, air] }
    init() {}
    init(_ values: [Double]) {
        precondition(values.count == 7)
        bass = values[0]; low = values[1]; lowMid = values[2]; mid = values[3]
        highMid = values[4]; presence = values[5]; air = values[6]
    }
}
