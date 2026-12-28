import Foundation
import simd

/// A framed wall without its finish (bare 2x4s, or studs with only the far side covered). Found from LiDAR depth, because
/// RoomPlan tends to miss these.
struct UnfinishedWall: Codable, Sendable, Equatable {
    /// The face of the wall on the floor plan (x = world x, y = world z), end to end.
    var start: SIMD2<Float>
    var end: SIMD2<Float>
    /// Distance of each stud from `start`, in metres, in order. Empty when the studs can't be told apart.
    var studs: [Float]
    /// Centre to centre stud spacing, in metres (about 0.41 for 16 in). Nil when the studs can't be told apart.
    var spacing: Float?

    /// World height of the floor under it, and how tall it is, in metres.
    var baseY: Float = 0
    var height: Float = 2.44

    var length: Float { simd_distance(start, end) }
    var segment: FloorPlan.Segment { .init(start: start, end: end) }

    /// Stud positions for the 3D view, with one at each end. When the real ones are unknown, 16 in on centre stands in.
    var studsToDraw: [Float] {
        let inner = studs.isEmpty ? Array(stride(from: Float(0.4064), to: length, by: 0.4064)) : studs
        let lo: Float = 0.019, hi = max(lo, length - 0.019)
        return [lo] + inner.filter { $0 > lo + 0.06 && $0 < hi - 0.06 } + [hi]
    }
}
