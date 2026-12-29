import Foundation
import simd

/// Something boxed in or hanging below the ceiling along a line: a dropped beam, a soffit or a duct run. Found from LiDAR
/// depth, because RoomPlan only models walls, floors and furniture.
struct Bulkhead: Codable, Sendable, Equatable {
    /// Centre line on the floor plan (x = world x, y = world z), end to end.
    var start: SIMD2<Float>
    var end: SIMD2<Float>
    /// Across the centre line. Reaches the wall when it runs along one.
    var width: Float
    /// World heights of its underside, and of the ceiling (or joists) it hangs from.
    var bottomY: Float
    var topY: Float
    /// Headroom under it, in metres.
    var clearance: Float

    var length: Float { simd_distance(start, end) }
    var drop: Float { topY - bottomY }

    /// Footprint on the floor plan, in order around the edge.
    var corners: [SIMD2<Float>] {
        guard length > 0 else { return [] }
        let u = (end - start) / length, n = SIMD2(-u.y, u.x) * (width / 2)
        return [start - n, end - n, end + n, start + n]
    }
}
