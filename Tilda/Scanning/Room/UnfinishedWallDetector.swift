import Foundation
import simd

// Finds framed, unfinished walls in LiDAR depth. Foundation + simd only, so it can be tested without a phone.

/// Counts where upright things stand. Each 3 cm floor cell keeps which 8 cm height bands were hit, once and at least
/// twice (a single hit is often noise). Small and quick to update, unlike a full point cloud. Not thread safe.
struct PostGrid: Sendable {
    static let cell: Float = 0.03
    static let band: Float = 0.08
    /// Bottom of the lowest band. ARKit's origin is the phone at the start of the scan, so this spans one storey.
    static let baseY: Float = -2.56

    struct Column: Sendable { var once: UInt64 = 0; var twice: UInt64 = 0 }
    struct Key: Hashable, Sendable { var x: Int32; var z: Int32 }
    private(set) var columns: [Key: Column] = [:]
    /// Where the phone has been, on the floor plan, about every 30 cm.
    private(set) var trail: [SIMD2<Float>] = []
    /// The same points above head height, in finer steps, for the ceiling and what hangs from it.
    private(set) var overhead = OverheadGrid()
    /// The same points near the floor, in finer steps, so heights are measured from the floor LiDAR saw.
    private(set) var floor = FloorGrid()

    mutating func visit(_ p: SIMD2<Float>) {
        if !trail.contains(where: { simd_distance($0, p) < 0.3 }) { trail.append(p) }
    }

    static func key(_ p: SIMD2<Float>) -> Key {
        Key(x: Int32((p.x / cell).rounded(.down)), z: Int32((p.y / cell).rounded(.down)))
    }
    static func center(_ k: Key) -> SIMD2<Float> { SIMD2(Float(k.x) + 0.5, Float(k.z) + 0.5) * cell }

    /// Adds one point everywhere it is counted.
    mutating func record(_ p: SIMD3<Float>) {
        insert(p)
        overhead.insert(p)
        floor.insert(p)
    }

    mutating func insert(_ p: SIMD3<Float>) {
        let b = Int(((p.y - Self.baseY) / Self.band).rounded(.down))
        guard b >= 0, b < 64 else { return }
        let bit = UInt64(1) << UInt64(b)
        var c = columns[Self.key(SIMD2(p.x, p.z)), default: Column()]
        c.twice |= c.once & bit
        c.once |= bit
        columns[Self.key(SIMD2(p.x, p.z))] = c
    }

    /// Adds one depth map. Skips "flying" pixels, which LiDAR smears between a stud's edge and whatever is behind it.
    mutating func add(depth: UnsafePointer<Float>, rowFloats: Int, width: Int, height: Int,
                      confidence: UnsafePointer<UInt8>?, confidenceRowBytes: Int,
                      intrinsics k: DepthIntrinsics, cameraToWorld: simd_float4x4, maxRange: Float = 4) {
        func flying(_ a: Float, _ d: Float, _ b: Float) -> Bool {
            let j: Float = 0.04
            return (d - a > j && b - d > j) || (a - d > j && d - b > j)
        }
        guard width > 2, height > 2 else { return }
        visit(SIMD2(cameraToWorld.columns.3.x, cameraToWorld.columns.3.z))
        for y in 1..<(height - 1) {
            let row = depth + y * rowFloats
            for x in 1..<(width - 1) {
                let d = row[x]
                guard d.isFinite, d >= 0.2, d <= maxRange else { continue }
                if let confidence, confidence[y * confidenceRowBytes + x] < 1 { continue }
                if flying(row[x - 1], d, row[x + 1]) || flying(row[x - rowFloats], d, row[x + rowFloats]) { continue }
                let c = DepthUnprojection.cameraPoint(u: Float(x) + 0.5, v: Float(y) + 0.5, depth: d, k)
                let w = cameraToWorld * SIMD4<Float>(c.x, c.y, c.z, 1)
                record(SIMD3(w.x, w.y, w.z))
            }
        }
    }
}

/// Looks for framed walls in two ways, both along every direction and offset:
/// 1. Open studs: a straight row of thin, tall posts at a regular framing spacing. Missing studs and a door-sized gap
///    are allowed.
/// 2. Part-covered framing (drywall on the far side, plastic, insulation): the gaps are filled in, so instead a rough
///    upright line that is mostly filled and reaches wall height.
/// Walls already on the plan are left alone, as are furniture, things stored against a wall, and anything only seen
/// through another wall.
enum UnfinishedWallDetector {
    static let bandHalfWidth: Float = 0.055
    static let maxPostWidth: Float = 0.20
    static let maxGap: Float = 1.3
    static let minLength: Float = 1.15
    /// Half the thickness of a rough, part-covered wall: a 2x4 plus some unevenness.
    static let roughHalfWidth: Float = 0.10
    /// 12 in to 24 in on centre, with some slack.
    static let spacingRange: ClosedRange<Float> = 0.29...0.64

    /// - Parameters:
    ///   - walls: walls already on the plan; framing along one of them is not reported again.
    ///   - objects: furniture on the plan, which is never framing.
    ///   - floorY: world height of the floor, or nil to estimate it from the grid.
    static func detect(in grid: PostGrid, walls: [FloorPlan.Segment], objects: [FloorPlan.Box] = [],
                       floorY: Float?) -> [UnfinishedWall] {
        guard let floor = floorY ?? estimateFloor(grid) else { return [] }
        var cells = tallCells(grid, floorY: floor).filter { p in
            !walls.contains { distance(p, $0) < 0.12 } && !objects.contains { covers($0, p) }
        }
        var found: [UnfinishedWall] = []
        // Rows of studs first, since their pattern is the stronger evidence, then rough walls in what is left.
        for search in [bestLine, { bestRoughWall($0, grid: grid, floorY: floor) }] {
            for _ in 0..<12 {
                guard cells.count >= 4, let best = search(cells) else { break }
                cells.removeAll { distance($0, best.segment) < 0.15 }
                let known = walls + found.map(\.segment)
                if !known.contains(where: { isAlongside(best.segment, $0) }) { found.append(best) }
            }
        }
        let joined = found.map { joinCorners($0, walls: walls) }
        return joined.indices.filter { i in
            let others = walls + joined.indices.filter { $0 != i }.map { joined[$0].segment }
            return isInView(joined[i].segment, from: grid.trail, past: others)
        }.map { joined[$0] }
    }

    /// The lowest band holding a good share of the points: the floor.
    static func estimateFloor(_ grid: PostGrid) -> Float? {
        var counts = [Int](repeating: 0, count: 64)
        for c in grid.columns.values { for b in 0..<64 where c.twice >> UInt64(b) & 1 == 1 { counts[b] += 1 } }
        guard let peak = counts.max(), peak > 200, let b = counts.firstIndex(where: { $0 * 3 >= peak }) else { return nil }
        return PostGrid.baseY + (Float(b) + 0.5) * PostGrid.band
    }

    /// Cells filled over most of the height between knee and head. Neighbours are pooled because drift and noise
    /// spread one stud over a few cells.
    static func tallCells(_ grid: PostGrid, floorY: Float) -> [SIMD2<Float>] {
        let lo = max(0, Int(((floorY + 0.4 - PostGrid.baseY) / PostGrid.band).rounded(.up)))
        let hi = min(63, Int(((floorY + 1.9 - PostGrid.baseY) / PostGrid.band).rounded(.down)))
        guard hi - lo >= 8 else { return [] }
        let n = hi - lo + 1
        let window = ((UInt64(1) << UInt64(n)) - 1) << UInt64(lo)
        var out: [SIMD2<Float>] = []
        for (k, c) in grid.columns {
            guard (c.twice & window).nonzeroBitCount * 4 >= n else { continue }
            var pooled: UInt64 = 0
            for dx in Int32(-1)...1 { for dz in Int32(-1)...1 {
                pooled |= grid.columns[.init(x: k.x + dx, z: k.z + dz)]?.twice ?? 0
            } }
            if (pooled & window).nonzeroBitCount * 10 >= n * 7 { out.append(PostGrid.center(k)) }
        }
        // Dictionary order changes from run to run; keep results repeatable.
        return out.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    }

    // MARK: Line search

    private static func bestLine(_ cells: [SIMD2<Float>]) -> UnfinishedWall? {
        var best: (score: Float, wall: UnfinishedWall)?
        func consider(_ theta: Float) {
            let u = SIMD2(cos(theta), sin(theta)), n = SIMD2(-u.y, u.x)
            let step: Float = 0.03
            var buckets: [Int: [Int]] = [:]
            for (i, p) in cells.enumerated() { buckets[Int((simd_dot(p, n) / step).rounded()), default: []].append(i) }
            for b in buckets.keys.sorted() {
                let offset = Float(b) * step
                var ts: [Float] = []
                for d in -2...2 {
                    for i in buckets[b + d] ?? [] where abs(simd_dot(cells[i], n) - offset) <= bandHalfWidth {
                        ts.append(simd_dot(cells[i], u))
                    }
                }
                guard ts.count >= 4, let row = studRow(ts.sorted()) else { continue }
                // More cells near the middle of the band breaks ties between neighbouring offsets.
                let score = row.score + 0.001 * Float(min(ts.count, 400))
                if score > (best?.score ?? 0) {
                    let a = u * row.start + n * offset, e = u * row.end + n * offset
                    best = (score, UnfinishedWall(start: a, end: e, studs: row.studs.map { $0 - row.start }, spacing: row.spacing))
                }
            }
        }
        for degree in stride(from: Float(0), to: 180, by: 2) { consider(degree * .pi / 180) }
        // Two degrees is 17 cm over a 5 m wall, so fit the line through the cells it caught, then read it again.
        for _ in 0..<3 {
            guard let wall = best?.wall, let line = fitLine(cells.filter { distance($0, wall.segment) < 0.1 }) else { break }
            let n = SIMD2(-line.u.y, line.u.x), offset = simd_dot(line.center, n)
            let ts = cells.filter { abs(simd_dot($0, n) - offset) <= bandHalfWidth }.map { simd_dot($0, line.u) }
            guard let row = studRow(ts.sorted()), row.studs.count * 4 >= wall.studs.count * 3 else { break }
            best = (row.score, UnfinishedWall(start: line.u * row.start + n * offset, end: line.u * row.end + n * offset,
                                        studs: row.studs.map { $0 - row.start }, spacing: row.spacing))
        }
        return best?.wall
    }

    /// Least-squares line: the mean and the main direction of the points.
    private static func fitLine(_ points: [SIMD2<Float>]) -> (center: SIMD2<Float>, u: SIMD2<Float>)? {
        guard points.count >= 4 else { return nil }
        let mean = points.reduce(SIMD2<Float>.zero, +) / Float(points.count)
        var xx: Float = 0, xy: Float = 0, yy: Float = 0
        for p in points { let d = p - mean; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        let theta = 0.5 * atan2(2 * xy, xx - yy)
        return (mean, SIMD2(cos(theta), sin(theta)))
    }

    private struct Row { var start: Float; var end: Float; var studs: [Float]; var spacing: Float; var score: Float }

    /// Reads sorted positions along a line as posts and gaps, and returns the best evenly spaced row of posts.
    private static func studRow(_ ts: [Float]) -> Row? {
        var runs: [(lo: Float, hi: Float)] = []
        for t in ts {
            if let last = runs.last, t - last.hi <= PostGrid.cell * 2.2 { runs[runs.count - 1].hi = t }
            else { runs.append((t, t)) }
        }
        // A long run is a finished wall or a cabinet: it ends the row.
        var best: Row?
        var chain: [Float] = []
        func close() {
            if let row = fit(chain), row.score > (best?.score ?? 0) { best = row }
            chain = []
        }
        for r in runs {
            guard r.hi - r.lo + PostGrid.cell <= maxPostWidth else { close(); continue }
            let c = (r.lo + r.hi) / 2
            if let last = chain.last, c - last > maxGap { close() }
            chain.append(c)
        }
        close()
        return best
    }

    private static func fit(_ posts: [Float]) -> Row? {
        guard posts.count >= 4 else { return nil }
        var best: Row?
        for spacing in stride(from: spacingRange.lowerBound, through: spacingRange.upperBound, by: 0.005) {
            for phase in posts {
                var on: [(slot: Int, t: Float)] = []
                for p in posts {
                    let slot = ((p - phase) / spacing).rounded()
                    if abs(p - phase - slot * spacing) <= 0.035, on.last?.slot != Int(slot) { on.append((Int(slot), p)) }
                }
                guard on.count >= 4, let first = on.first, let last = on.last else { continue }
                let slots = last.slot - first.slot + 1
                let coverage = Float(on.count) / Float(slots)
                // Four posts could line up by luck, so a short row must be complete.
                guard on.count >= 5 ? coverage >= 0.65 : coverage == 1 else { continue }
                // Extra posts are normal (door jacks, corners, end studs off the layout), but not most of them.
                let inside = posts.filter { $0 >= first.t - spacing && $0 <= last.t + spacing }
                guard on.count * 4 >= inside.count * 3, let lo = inside.first, let hi = inside.last,
                      hi - lo >= minLength else { continue }
                let score = Float(on.count) * coverage - 0.5 * Float(inside.count - on.count)
                if score > (best?.score ?? 0) {
                    let fitted = (last.t - first.t) / Float(slots - 1)
                    best = Row(start: lo, end: hi, studs: inside, spacing: fitted, score: score)
                }
            }
        }
        return best
    }

    // MARK: Rough walls

    private static func bestRoughWall(_ cells: [SIMD2<Float>], grid: PostGrid, floorY: Float) -> UnfinishedWall? {
        var best: (score: Float, wall: FloorPlan.Segment)?
        func consider(_ u: SIMD2<Float>, offsets: [Float]?) {
            let n = SIMD2(-u.y, u.x)
            let ns = cells.map { simd_dot($0, n) }
            let across = offsets ?? Array(stride(from: ns.min() ?? 0, through: ns.max() ?? 0, by: 0.05))
            for offset in across {
                let ts = cells.indices.filter { abs(ns[$0] - offset) <= roughHalfWidth }.map { simd_dot(cells[$0], u) }.sorted()
                for run in filledRuns(ts) where run.filled > (best?.score ?? 0) {
                    let wall = FloorPlan.Segment(start: u * run.lo + n * offset, end: u * run.hi + n * offset)
                    if reachesWallHeight(wall, grid: grid, floorY: floorY) { best = (run.filled, wall) }
                }
            }
        }
        for degree in stride(from: Float(0), to: 180, by: 3) {
            consider(SIMD2(cos(degree * .pi / 180), sin(degree * .pi / 180)), offsets: nil)
        }
        for _ in 0..<3 {
            guard let wall = best?.wall, let line = fitLine(cells.filter { distance($0, wall) < 0.15 }) else { break }
            best?.score *= 0.9          // prefer the fitted line even if it catches slightly less
            consider(line.u, offsets: [simd_dot(line.center, SIMD2(-line.u.y, line.u.x))])
        }
        return best.map { UnfinishedWall(start: $0.wall.start, end: $0.wall.end, studs: [], spacing: nil) }
    }

    /// Stretches at least `minLength` long, with no gap over a stud bay and a half, that are more than half filled.
    private static func filledRuns(_ ts: [Float]) -> [(lo: Float, hi: Float, filled: Float)] {
        var out: [(lo: Float, hi: Float, filled: Float)] = []
        guard var lo = ts.first else { return [] }
        var last = lo, filled = PostGrid.cell
        func close() {
            if last - lo >= minLength, filled >= 0.55 * (last - lo) { out.append((lo, last, filled)) }
        }
        for t in ts.dropFirst() {
            if t - last > 0.6 { close(); lo = t; filled = 0 }
            filled += min(t - last, PostGrid.cell * 1.5)
            last = t
        }
        close()
        return out
    }

    /// Whether most of the line carries on up past cupboards and shelving (1.9 to 2.15 m).
    private static func reachesWallHeight(_ wall: FloorPlan.Segment, grid: PostGrid, floorY: Float) -> Bool {
        let lo = Int(((floorY + 1.9 - PostGrid.baseY) / PostGrid.band).rounded(.up))
        let hi = Int(((floorY + 2.15 - PostGrid.baseY) / PostGrid.band).rounded(.down))
        guard lo >= 0, hi < 64, lo <= hi else { return false }
        let window = ((UInt64(1) << UInt64(hi - lo + 1)) - 1) << UInt64(lo)
        let length = simd_distance(wall.start, wall.end)
        let u = (wall.end - wall.start) / length, n = SIMD2(-u.y, u.x)
        let steps = max(1, Int(length / 0.1))
        let hits = (0..<steps).filter { i in
            let p = wall.start + u * ((Float(i) + 0.5) * length / Float(steps))
            for a in stride(from: Float(-0.12), through: 0.12, by: PostGrid.cell) {
                for b in [Float(-0.03), 0, 0.03] {
                    if let c = grid.columns[PostGrid.key(p + n * a + u * b)], c.twice & window != 0 { return true }
                }
            }
            return false
        }.count
        return hits * 2 >= steps
    }

    // MARK: Against known walls

    private static func covers(_ box: FloorPlan.Box, _ p: SIMD2<Float>, margin: Float = 0.08) -> Bool {
        let u = SIMD2(cos(box.rotation), sin(box.rotation)), d = p - box.center
        return abs(simd_dot(d, u)) <= box.size.x / 2 + margin
            && abs(simd_dot(d, SIMD2(-u.y, u.x))) <= box.size.y / 2 + margin
    }

    /// False when nearly every place the phone has been has another wall in between, such as the far side of the next
    /// room showing between the studs. Unknown (no trail) counts as in view.
    private static func isInView(_ wall: FloorPlan.Segment, from trail: [SIMD2<Float>], past others: [FloorPlan.Segment]) -> Bool {
        guard !trail.isEmpty else { return true }
        func side(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let mid = (wall.start + wall.end) / 2
        let clear = trail.filter { p in
            !others.contains { side(p, mid, $0.start) * side(p, mid, $0.end) < 0 && side($0.start, $0.end, p) * side($0.start, $0.end, mid) < 0 }
        }.count
        return clear * 5 >= trail.count
    }

    static func distance(_ p: SIMD2<Float>, _ s: FloorPlan.Segment) -> Float {
        let d = s.end - s.start
        let l2 = simd_dot(d, d)
        let t = l2 > 0 ? min(max(simd_dot(p - s.start, d) / l2, 0), 1) : 0
        return simd_distance(p, s.start + d * t)
    }

    /// Running roughly along a wall that is already there, closer than any hallway: framing in front of a foundation,
    /// things stored against the wall, or the false "posts" that blurred depth leaves behind a row of studs.
    private static func isAlongside(_ a: FloorPlan.Segment, _ b: FloorPlan.Segment) -> Bool {
        let da = a.end - a.start, db = b.end - b.start
        let la = simd_length(da), lb = simd_length(db)
        guard la > 0.01, lb > 0.01, abs(simd_dot(da / la, db / lb)) > cos(25 * Float.pi / 180) else { return false }
        let u = db / lb, n = SIMD2(-u.y, u.x)
        guard abs(simd_dot((a.start + a.end) / 2 - b.start, n)) <= 0.75 else { return false }
        let t0 = simd_dot(a.start - b.start, u), t1 = simd_dot(a.end - b.start, u)
        return min(lb, max(t0, t1)) - max(0, min(t0, t1)) >= la * 0.5
    }

    /// Extends an end that stops just short of a crossing wall, so the room closes at the corner.
    private static func joinCorners(_ wall: UnfinishedWall, walls: [FloorPlan.Segment]) -> UnfinishedWall {
        let length = wall.length
        guard length > 0 else { return wall }
        let u = (wall.end - wall.start) / length
        var lo: Float = 0, hi = length
        // The stud against the crossing wall is usually hidden in it, so the next one can be a full space away.
        let reach = max(wall.spacing ?? 0, 0.45) + 0.12
        var bestLo = reach, bestHi = reach
        for w in walls {
            let d = w.end - w.start, l = simd_length(d)
            guard l > 0.01 else { continue }
            let v = d / l
            let cross = u.x * v.y - u.y * v.x
            guard abs(cross) > 0.5 else { continue }
            let r = w.start - wall.start
            let t = (r.x * v.y - r.y * v.x) / cross         // along the stud wall
            let s = (r.x * u.y - r.y * u.x) / cross         // along the crossing wall
            guard s >= -0.3, s <= l + 0.3 else { continue }
            if abs(t) < bestLo { bestLo = abs(t); lo = t }
            if abs(t - length) < bestHi { bestHi = abs(t - length); hi = t }
        }
        var out = wall
        out.start = wall.start + u * lo
        out.end = wall.start + u * hi
        out.studs = wall.studs.map { $0 - lo }.filter { $0 >= -0.05 && $0 <= hi - lo + 0.05 }
        return out
    }
}

#if DEBUG
extension UnfinishedWallDetector {
    /// Scans made-up rooms with a simulated LiDAR camera. Run with `-TildaSelfCheck`; returns failure messages.
    static func selfCheck(seed firstSeed: UInt64 = 7) -> [String] {
        var failures: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }

        /// Upright box: footprint min and max (x, z) and height range.
        struct Box { var lo: SIMD3<Float>; var hi: SIMD3<Float> }
        func box(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, _ y0: Float = 0, _ y1: Float = 2.4) -> Box {
            Box(lo: [x0, y0, z0], hi: [x1, y1, z1])
        }
        // 5 x 4 m basement: finished on three sides, the far side (z = 0) is the one under test, more space behind it.
        let shell = [box(-0.1, -3, 0, 4), box(5, -3, 5.1, 4), box(0, 4, 5, 4.1), box(-1, -4, 6, 5, -0.1, 0),
                     box(-1, -4, 6, 5, 2.4, 2.5), box(0, -3.1, 5, -3)]
        func studs(_ xs: [Float]) -> [Box] {
            xs.map { box($0 - 0.019, -0.089, $0 + 0.019, 0) } + [box(0, -0.089, 5, 0, 0, 0.038), box(0, -0.089, 5, 0, 2.324, 2.4)]
        }

        var seed = firstSeed
        func noise() -> Float {     // roughly normal, sigma 1
            var s: Float = 0
            for _ in 0..<6 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; s += Float(seed >> 40) / Float(1 << 24) }
            return (s - 3) * 1.41
        }
        /// Walks along the room facing the far side, tilting up and down, `turn` radians of world rotation applied.
        func scan(_ boxes: [Box], turn: Float = 0, drift: Float = 0.01, smear: Bool = false) -> PostGrid {
            var grid = PostGrid()
            let w = 96, h = 72
            let k = DepthIntrinsics(fx: 80, fy: 80, cx: 48, cy: 36)
            let floor: Float = -1.4
            let world = simd_float4x4(columns: (SIMD4(cos(turn), 0, -sin(turn), 0), SIMD4(0, 1, 0, 0),
                                                SIMD4(sin(turn), 0, cos(turn), 0), SIMD4(0, floor, 0, 1)))
            for i in 0..<72 {
                let along = Float(i) / 71
                let eye = SIMD3<Float>(0.5 + 4 * along, 1.4, 2.0 + 0.4 * sin(Float(i)))
                let pitch = 0.45 * sin(Float(i) * 0.9), yaw = 0.35 * sin(Float(i) * 0.37)
                let ry = simd_float4x4(columns: (SIMD4(cos(yaw), 0, -sin(yaw), 0), SIMD4(0, 1, 0, 0),
                                                 SIMD4(sin(yaw), 0, cos(yaw), 0), SIMD4(0, 0, 0, 1)))
                let rx = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, cos(pitch), sin(pitch), 0),
                                                 SIMD4(0, -sin(pitch), cos(pitch), 0), SIMD4(0, 0, 0, 1)))
                var pose = ry * rx
                pose.columns.3 = SIMD4(eye, 1)
                var depth = [Float](repeating: .infinity, count: w * h)
                for y in 0..<h { for x in 0..<w {
                    let c = DepthUnprojection.cameraPoint(u: Float(x) + 0.5, v: Float(y) + 0.5, depth: 1, k)
                    let r4 = pose * SIMD4<Float>(c.x, c.y, c.z, 0)
                    let ix = 1 / r4.x, iy = 1 / r4.y, iz = 1 / r4.z
                    var near = Float.infinity
                    for b in boxes {
                        let x0 = (b.lo.x - eye.x) * ix, x1 = (b.hi.x - eye.x) * ix
                        var t0 = x0 < x1 ? x0 : x1, t1 = x0 < x1 ? x1 : x0
                        let z0 = (b.lo.z - eye.z) * iz, z1 = (b.hi.z - eye.z) * iz
                        t0 = max(t0, z0 < z1 ? z0 : z1); t1 = min(t1, z0 < z1 ? z1 : z0)
                        guard t0 <= t1 else { continue }
                        let y0 = (b.lo.y - eye.y) * iy, y1 = (b.hi.y - eye.y) * iy
                        t0 = max(t0, y0 < y1 ? y0 : y1); t1 = min(t1, y0 < y1 ? y1 : y0)
                        if t0 <= t1, t0 > 0.05, t0 < near { near = t0 }
                    }
                    depth[y * w + x] = near * (1 + 0.005 * noise())
                } }
                // Real depth maps are upsampled, which blurs a stud's edges into what is behind it.
                if smear {
                    let sharp = depth
                    for y in 0..<h { for x in 1..<(w - 1) {
                        let i = y * w + x
                        depth[i] = 0.2 * sharp[i - 1] + 0.6 * sharp[i] + 0.2 * sharp[i + 1]
                    } }
                }
                // Tracking drift.
                var seen = pose
                seen.columns.3 += SIMD4(drift * noise(), 0, drift * noise(), 0)
                depth.withUnsafeBufferPointer {
                    grid.add(depth: $0.baseAddress!, rowFloats: w, width: w, height: h, confidence: nil,
                             confidenceRowBytes: 0, intrinsics: k, cameraToWorld: world * seen)
                }
            }
            return grid
        }
        func layout(_ spacing: Float) -> [Float] { Array(stride(from: Float(0.02), to: 4.98, by: spacing)) + [4.98] }
        let known: [FloorPlan.Segment] = [.init(start: [0, 0], end: [0, 4]), .init(start: [5, 0], end: [5, 4]),
                                          .init(start: [0, 4], end: [5, 4])]
        // Everything solid around the test side, for checks where the camera can see right through it.
        let around: [FloorPlan.Segment] = [.init(start: [0, -3], end: [0, 4]), .init(start: [5, -3], end: [5, 4]),
                                           .init(start: [0, 4], end: [5, 4]), .init(start: [0, -3], end: [5, -3])]
        func check(_ found: [UnfinishedWall], _ name: String, spacing: Float?) {
            guard found.count == 1, let w = found.first else { expect(false, "\(name): 1 wall expected, got \(found.count)"); return }
            expect(abs(w.length - 5) < 0.12, "\(name): 5 m long (got \(w.length))")
            expect(abs(w.start.y) < 0.12 && abs(w.end.y) < 0.12, "\(name): on the framing line (got \(w.start.y), \(w.end.y))")
            if let spacing { expect(abs((w.spacing ?? 0) - spacing) < 0.015, "\(name): spacing \(spacing) (got \(w.spacing ?? 0))") }
        }

        let sixteen = scan(shell + studs(layout(0.4064)))
        check(detect(in: sixteen, walls: known, floorY: -1.4), "16 in studs", spacing: 0.4064)
        expect(abs((estimateFloor(sixteen) ?? 9) + 1.4) < 0.09, "floor estimate (got \(estimateFloor(sixteen) ?? 9))")
        check(detect(in: scan(shell + studs(layout(0.6096))), walls: known, floorY: -1.4), "24 in studs", spacing: 0.6096)
        check(detect(in: scan(shell + studs(layout(0.4064)), drift: 0.015, smear: true), walls: known, floorY: -1.4),
              "blurry scan", spacing: 0.4064)
        // Framing 5 cm in front of a bare foundation wall, which the camera sees between the studs.
        let furred = scan(shell + studs(layout(0.4064)) + [box(0, -0.3, 5, -0.14)])
        check(detect(in: furred, walls: known, floorY: -1.4), "in front of concrete", spacing: 0.4064)
        // Like a real basement: drywall on the far side of half the bays, blocking, and clutter seen through the rest.
        let mixed = scan(shell + studs(layout(0.4064)) + [box(0, -0.102, 2.8, -0.089), box(0, -0.089, 5, 0, 1.1, 1.14),
                                                          box(3.2, -1.2, 3.8, -0.6, 0, 1.4), box(4, -0.7, 4.6, -0.5)], drift: 0.015, smear: true)
        check(detect(in: mixed, walls: known, floorY: -1.4), "part covered", spacing: nil)
        // A doorway: three studs missing, doubled ones at the sides.
        let door = layout(0.4064).filter { $0 < 2 || $0 > 2.95 } + [2.0, 2.96]
        check(detect(in: scan(shell + studs(door)), walls: known, floorY: -1.4), "with a doorway", spacing: 0.4064)
        func turn(_ s: FloorPlan.Segment) -> FloorPlan.Segment {
            func at(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(cos(0.6) * p.x + sin(0.6) * p.y, -sin(0.6) * p.x + cos(0.6) * p.y) }
            return .init(start: at(s.start), end: at(s.end))
        }
        // The house rarely lines up with ARKit's axes.
        let turned = detect(in: scan(shell + studs(layout(0.4064)), turn: 0.6), walls: around.map(turn), floorY: -1.4)
        expect(turned.count == 1, "turned room: 1 wall expected, got \(turned.count)")
        if let w = turned.first {
            let d = (w.end - w.start) / w.length
            expect(abs(abs(simd_dot(d, SIMD2(cos(0.6), -sin(0.6)))) - 1) < 0.001, "turned room: direction")
        }

        // Not framing.
        let solid = scan(shell + [box(0, -0.1, 5, 0)])
        expect(detect(in: solid, walls: known, floorY: -1.4).allSatisfy { $0.studs.isEmpty }, "finished walls are not studs")
        expect(detect(in: scan(shell), walls: around, floorY: -1.4).isEmpty, "an empty side is not studs")
        let posts = scan(shell + [box(0.9, -0.1, 1, 0), box(2.9, -0.1, 3, 0)])
        expect(detect(in: posts, walls: around, floorY: -1.4).isEmpty, "support posts are not studs")
        let rail = scan(shell + layout(0.4064).map { box($0 - 0.019, -0.04, $0 + 0.019, 0, 0, 1) })
        expect(detect(in: rail, walls: around, floorY: -1.4).isEmpty, "a railing is not studs")
        let shelf = [box(1.5, -0.3, 3.5, 0, 0, 1.8)]
        expect(detect(in: scan(shell + shelf), walls: around, floorY: -1.4).isEmpty, "a bookcase is not a wall")
        let wardrobe = scan(shell + [box(1.5, -0.6, 3.5, 0, 0, 2.2)])
        let objects = [FloorPlan.Box(center: [2.5, -0.3], size: [2, 0.6], rotation: 0, label: "storage")]
        expect(detect(in: wardrobe, walls: around, objects: objects, floorY: -1.4).isEmpty, "known furniture is not a wall")
        // RoomPlan already has the wall.
        let all = known + [.init(start: [0, -0.1], end: [5, -0.1])]
        expect(detect(in: sixteen, walls: all, floorY: -1.4).isEmpty, "a wall already on the plan is not added twice")
        return failures
    }
}
#endif
