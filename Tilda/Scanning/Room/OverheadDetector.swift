import Foundation
import simd

// Finds the height of open joists, and beams or bulkheads below the ceiling. Foundation + simd only, like
// UnfinishedWallDetector.

/// How many depth points were seen at each height above each 3 cm floor cell, in 2 cm steps. Not thread safe.
struct OverheadGrid: Sendable {
    static let step: Float = 0.02
    static let bins = 128
    /// ARKit's origin is the phone at the start of the scan, so this covers roughly 1.4 to 3.9 m above the floor.
    static let baseY: Float = 0.1

    private(set) var index: [PostGrid.Key: Int] = [:]
    private(set) var counts: [UInt8] = []

    mutating func insert(_ p: SIMD3<Float>) {
        let b = Int(((p.y - Self.baseY) / Self.step).rounded(.down))
        guard b >= 0, b < Self.bins else { return }
        let key = PostGrid.key(SIMD2(p.x, p.z))
        let base: Int
        if let i = index[key] { base = i } else {
            base = counts.count
            index[key] = base
            counts.append(contentsOf: repeatElement(0, count: Self.bins))
        }
        // Halving keeps the proportions once a cell has been seen many times.
        if counts[base + b] == .max { for i in base..<(base + Self.bins) { counts[i] /= 2 } }
        counts[base + b] += 1
    }

    static func y(_ bin: Float) -> Float { baseY + (bin + 0.5) * step }
    static func bin(_ y: Float) -> Int { Int(((y - baseY) / step).rounded(.down)) }
}

/// How many depth points were seen at each height near the floor, in 1 cm steps over 30 cm squares. Not thread safe.
struct FloorGrid: Sendable {
    static let square: Float = 0.3
    static let step: Float = 0.01
    static let bins = 200
    /// ARKit's origin is the phone at the start of the scan, so the floor is 0.4 to 2.4 m below it.
    static let baseY: Float = -2.4

    private var squares: [PostGrid.Key: [Float]] = [:]

    mutating func insert(_ p: SIMD3<Float>) {
        let b = Int(((p.y - Self.baseY) / Self.step).rounded(.down))
        guard b >= 0, b < Self.bins else { return }
        let key = PostGrid.Key(x: Int32((p.x / Self.square).rounded(.down)), z: Int32((p.z / Self.square).rounded(.down)))
        squares[key, default: [Float](repeating: 0, count: Self.bins)][b] += 1
    }

    /// The floor's height close to `guess`, or nil when too little of it was seen. Every square counts the same, however
    /// long the phone lingered over it.
    func level(near guess: Float, in region: [SIMD2<Float>]) -> Float? {
        let mid = Int(((guess - Self.baseY) / Self.step).rounded(.down)), reach = 12, half = 2
        guard mid - reach - half >= 0, mid + reach + half < Self.bins else { return nil }
        var sum = [Float](repeating: 0, count: Self.bins)
        for (k, counts) in squares.sorted(by: { ($0.key.x, $0.key.z) < ($1.key.x, $1.key.z) }) {
            guard OverheadDetector.isInside(SIMD2(Float(k.x) + 0.5, Float(k.z) + 0.5) * Self.square, region) else { continue }
            let window = (mid - reach - half)...(mid + reach + half)
            let total = window.reduce(Float(0)) { $0 + counts[$1] }
            // A patch of floor is one peak. A wall or a box standing there is spread evenly.
            let peak = ((mid - reach)...(mid + reach)).map { b in (b - half...b + half).reduce(Float(0)) { $0 + counts[$1] } }.max() ?? 0
            guard total >= 40, peak >= 0.5 * total else { continue }
            for b in window { sum[b] += counts[b] / total }
        }
        func near(_ b: Int) -> Float { (b - half...b + half).reduce(Float(0)) { $0 + sum[$1] } }
        // Six squares' worth, about half a square metre.
        guard let best = ((mid - reach)...(mid + reach)).max(by: { near($0) < near($1) }), near(best) >= 3 else { return nil }
        let y = (best - half...best + half).reduce(Float(0)) { $0 + sum[$1] * Float($1) } / near(best)
        return Self.baseY + (y + 0.5) * Self.step
    }
}

enum OverheadDetector {
    struct Result: Sendable {
        /// World height of the ceiling: the underside of the joists when they are open. Nil when too little was seen.
        var ceilingY: Float?
        /// Open joists with the subfloor showing between them.
        var joists = false
        var bulkheads: [Bulkhead] = []
    }

    /// Lowest underside worth looking at. Below this it is a cupboard, a shelf or furniture.
    static let minClearance: Float = 1.7
    static let minDrop: Float = 0.10
    static let minLength: Float = 1.0
    static let maxWidth: Float = 1.2
    /// Joist depth, from 2x6 to deep I-joists.
    static let joistDepth: ClosedRange<Float> = 0.12...0.42

    private struct Cell { var p: SIMD2<Float>; var base: Int; var under: Int }

    /// - Parameters:
    ///   - walls: every wall on the plan, unfinished ones included.
    ///   - region: the room's floor outline, or empty for everything seen.
    static func detect(in grid: PostGrid, walls: [FloorPlan.Segment], region: [SIMD2<Float>] = [], floorY: Float) -> Result {
        let over = grid.overhead
        let all = over.index.map { (p: PostGrid.center($0.key), key: $0.key, base: $0.value) }
            .filter { isInside($0.p, region) }.sorted { ($0.p.x, $0.p.y) < ($1.p.x, $1.p.y) }
        // Only where nothing stands below: walls and tall furniture also reach up here.
        let cells: [Cell] = all.compactMap { c in
            guard !isOccupied(c.key, grid, floorY: floorY), let under = underside(over, c.base, floorY: floorY) else { return nil }
            return Cell(p: c.p, base: c.base, under: under)
        }
        var out = Result()
        guard let (ceiling, joists) = ceilingLevel(cells, over) else { return out }
        out.joists = joists
        let points = all.map { (p: $0.p, base: $0.base) }
        // Beams along a wall first: they are found by their shape, so what they cover is not looked at again.
        out.bulkheads = wallBeams(points, over: over, walls: walls, region: region, ceilingY: ceiling, floorY: floorY)
        out.bulkheads += bulkheads(cells, all: points, over: over, trail: grid.trail, walls: walls,
                                   ceilingY: ceiling, floorY: floorY).filter { b in
            !out.bulkheads.contains { overlap($0, b) }
        }
        // RoomPlan's floor can be several centimetres off. Heights are measured from the floor LiDAR saw, then given
        // relative to RoomPlan's, which is where the model's floor is.
        let shift = floorY - (grid.floor.level(near: floorY, in: region) ?? floorY)
        out.ceilingY = ceiling + shift
        for i in out.bulkheads.indices {
            out.bulkheads[i].bottomY += shift
            out.bulkheads[i].topY += shift
            out.bulkheads[i].clearance += shift
        }
        return out
    }

    private static func isOccupied(_ key: PostGrid.Key, _ grid: PostGrid, floorY: Float) -> Bool {
        guard let c = grid.columns[key] else { return false }
        let lo = max(0, Int((floorY + 0.5 - PostGrid.baseY) / PostGrid.band)), hi = min(63, Int((floorY + 1.6 - PostGrid.baseY) / PostGrid.band))
        guard lo <= hi else { return false }
        let window = ((UInt64(1) << UInt64(hi - lo + 1)) - 1) << UInt64(lo)
        return (c.twice & window).nonzeroBitCount > 2
    }

    /// The lowest height with a fair share of the cell's points: the underside of whatever is over it.
    private static func underside(_ over: OverheadGrid, _ base: Int, floorY: Float) -> Int? {
        let lo = max(1, OverheadGrid.bin(floorY + minClearance)), hi = OverheadGrid.bins - 2
        guard lo < hi else { return nil }
        func near(_ b: Int) -> Int { Int(over.counts[base + b - 1]) + Int(over.counts[base + b]) + Int(over.counts[base + b + 1]) }
        var peak = 0
        for b in lo...hi { peak = max(peak, near(b)) }
        guard peak >= 3, var b = (lo...hi).first(where: { near($0) * 4 >= peak && near($0) >= 3 }) else { return nil }
        while b < hi, near(b + 1) > near(b) { b += 1 }
        // Cut off by the lower limit: the front of a cupboard that carries on down, not an underside.
        return b <= lo + 1 ? nil : b
    }

    // MARK: Ceiling

    private static func ceilingLevel(_ cells: [Cell], _ over: OverheadGrid) -> (y: Float, joists: Bool)? {
        // About a square metre of ceiling, or there is nothing to go on.
        guard cells.count >= 1000 else { return nil }
        var hist = [Int](repeating: 0, count: OverheadGrid.bins)
        for c in cells { hist[c.under] += 1 }
        func near(_ b: Int) -> Int { hist[max(0, b - 1)] + hist[b] + hist[min(OverheadGrid.bins - 1, b + 1)] }
        func isPeak(_ b: Int) -> Bool { (max(0, b - 2)...min(OverheadGrid.bins - 1, b + 2)).allSatisfy { near($0) <= near(b) } }
        guard let top = hist.indices.reversed().first(where: { near($0) * 8 >= cells.count && isPeak($0) }) else { return nil }

        // Joists: a second level below the top one, in stripes all over the room. A bulkhead is in one place only.
        func tile(_ p: SIMD2<Float>) -> SIMD2<Int32> { SIMD2(Int32((p.x / 0.7).rounded(.down)), Int32((p.y / 0.7).rounded(.down))) }
        var tops: [SIMD2<Int32>: Int] = [:]
        for c in cells where abs(c.under - top) <= 1 { tops[tile(c.p), default: 0] += 1 }
        let open = Set(tops.filter { $0.value >= 25 }.keys)
        let range = (top - Int(joistDepth.upperBound / OverheadGrid.step))...(top - Int(joistDepth.lowerBound / OverheadGrid.step))
        var best: Int?
        for b in range where b > 0 && open.count >= 2 && isPeak(b) {
            var hits: [SIMD2<Int32>: Int] = [:]
            for c in cells where abs(c.under - b) <= 1 { hits[tile(c.p), default: 0] += 1 }
            guard open.filter({ hits[$0, default: 0] >= 5 }).count * 5 >= open.count * 3 else { continue }
            if near(b) > best.map(near) ?? 0 { best = b }
        }
        let b = best ?? top
        return (level(cells, over, at: b), best != nil)
    }

    /// Height of an underside to better than a step. A joist or beam shows up as a bump at its underside plus an even
    /// amount all the way up its side. Taking the average would land too high, so this solves for the edge that gives the
    /// same count and the same average as what was seen.
    private static func level(_ cells: [Cell], _ over: OverheadGrid, at bin: Int) -> Float {
        var profile = [Float](repeating: 0, count: OverheadGrid.bins)
        for c in cells where abs(c.under - bin) <= 2 {
            for b in max(0, bin - 4)...min(OverheadGrid.bins - 1, bin + 6) { profile[b] += Float(over.counts[c.base + b]) }
        }
        let above = (bin + 3...bin + 6).filter { $0 < OverheadGrid.bins }.map { profile[$0] }
        let side = above.isEmpty ? 0 : above.reduce(0, +) / Float(above.count)
        let window = max(0, bin - 4)...min(OverheadGrid.bins - 1, bin + 2)
        let count = window.reduce(Float(0)) { $0 + profile[$1] }
        guard count > 0 else { return OverheadGrid.y(Float(bin)) }
        let top = Float(window.upperBound) + 0.5
        let below = window.reduce(Float(0)) { $0 + profile[$1] * (top - Float($1)) }       // count * average depth below `top`
        let root = count * count - 2 * side * below
        let depth = side * 20 < count || root < 0 ? below / count : (count - root.squareRoot()) / side
        return OverheadGrid.y(top - depth)
    }

    // MARK: Bulkheads

    private static func bulkheads(_ cells: [Cell], all: [(p: SIMD2<Float>, base: Int)], over: OverheadGrid, trail: [SIMD2<Float>],
                                  walls: [FloorPlan.Segment], ceilingY: Float, floorY: Float) -> [Bulkhead] {
        let limit = OverheadGrid.bin(ceilingY - minDrop)
        let spots = stride(from: 0, to: trail.count, by: max(1, trail.count / 30)).map { trail[$0] }
        // Right at a wall it is the wall itself, trim, or the header over a door. Past one it is another room.
        func isCandidate(_ p: SIMD2<Float>) -> Bool {
            !walls.contains { UnfinishedWallDetector.distance(p, $0) < 0.045 } && isInView(p, from: spots, past: walls)
        }
        var left = cells.filter { $0.under <= limit && isCandidate($0.p) }
        var found: [Bulkhead] = []
        for _ in 0..<8 {
            guard left.count >= 15, let strip = bestStrip(left, walls: walls) else { break }
            let u = strip.u, n = SIMD2(-u.y, u.x)
            func inStrip(_ p: SIMD2<Float>, _ margin: Float) -> Bool {
                let s = simd_dot(p, n), t = simd_dot(p, u)
                return s >= strip.across.lowerBound - margin && s <= strip.across.upperBound + margin
                    && t >= strip.along.lowerBound - margin && t <= strip.along.upperBound + margin
            }
            let mine = left.filter { inStrip($0.p, 0.001) }
            left.removeAll { inStrip($0.p, 0.08) }
            if let b = measure(strip, mine, all: all, over: over, walls: walls, ceilingY: ceilingY, floorY: floorY, isCandidate) {
                found.append(b)
            }
        }
        return found
    }

    /// Whether two are the same thing: side by side along much of the shorter one.
    private static func overlap(_ a: Bulkhead, _ b: Bulkhead) -> Bool {
        let d = simd_normalize(a.end - a.start), e = simd_normalize(b.end - b.start), n = SIMD2(-d.y, d.x)
        guard abs(simd_dot(d, e)) > 0.95 else { return false }
        let t = [simd_dot(b.start - a.start, d), simd_dot(b.end - a.start, d)].sorted()
        let shared = min(t[1], a.length) - max(t[0], 0)
        return shared > 0.3 * min(a.length, b.length)
            && abs(simd_dot((b.start + b.end - a.start - a.end) / 2, n)) < (a.width + b.width) / 2 + 0.1
    }

    /// Beams that sit on or against a wall. They may stand only a few centimetres proud of it, less than LiDAR can
    /// separate from the wall in plan view. What gives them away is the wall's shape from bottom to top: a face that
    /// runs unbroken up to the ceiling, with the wall set back underneath.
    private static func wallBeams(_ all: [(p: SIMD2<Float>, base: Int)], over: OverheadGrid, walls: [FloorPlan.Segment],
                                  region: [SIMD2<Float>], ceilingY: Float, floorY: Float) -> [Bulkhead] {
        let slot: Float = 0.1, reach: Float = 0.6, back: Float = 0.12, fine: Float = 0.02
        let lowest = max(0, OverheadGrid.bin(floorY + minClearance - 0.2)), highest = min(OverheadGrid.bins - 1, OverheadGrid.bin(ceilingY - 0.03))
        let rows = highest - lowest + 1, across = Int(((reach + back) / fine).rounded(.up))
        guard rows > 10 else { return [] }
        var found: [Bulkhead] = []
        for wall in walls {
            let length = simd_distance(wall.start, wall.end)
            guard length >= minLength else { continue }
            let u = (wall.end - wall.start) / length, slots = Int((length / slot).rounded(.up)), mid = (wall.start + wall.end) / 2
            for n in [SIMD2(-u.y, u.x), SIMD2(u.y, -u.x)] where region.isEmpty || isWithin(mid + n * 0.4, region) {
                // Running totals across, so any stretch of the profile is one subtraction.
                var sums = [Int32](repeating: 0, count: slots * rows * (across + 1))
                func at(_ i: Int, _ r: Int, _ s: Int) -> Int { (i * rows + r) * (across + 1) + s }
                for c in all {
                    let d = c.p - wall.start, t = simd_dot(d, u), s = simd_dot(d, n) + back
                    guard t >= 0, t < length, s >= 0, s < reach + back else { continue }
                    let i = min(slots - 1, Int(t / slot)), k = min(across - 1, Int(s / fine))
                    for r in 0..<rows { sums[at(i, r, k + 1)] += Int32(over.counts[c.base + lowest + r]) }
                }
                for i in 0..<slots { for r in 0..<rows { for k in 1...across { sums[at(i, r, k)] += sums[at(i, r, k - 1)] } } }
                func total(_ i: Int, _ r: Int, _ a: Int, _ b: Int) -> Int32 { sums[at(i, r, min(across, b))] - sums[at(i, r, max(0, a))] }

                var best: (score: Int, face: Int, row: Int, run: ClosedRange<Int>)?
                for face in stride(from: Int((back + 0.055) / fine), through: Int((back + 0.4) / fine), by: 1) {
                    // +1: the face is there. -1: something behind it is seen instead. 0: hidden or not looked at.
                    var state = [Int](repeating: 0, count: slots * rows)
                    for i in 0..<slots { for r in 0..<rows {
                        let front = total(i, r, face - 1, face + 2), behind = total(i, r, 0, face - 2)
                        if front >= 2, front > 2 * behind { state[i * rows + r] = 1 } else if behind >= 2, behind > front { state[i * rows + r] = -1 }
                    } }
                    for row in stride(from: 10, through: rows - Int(minDrop / OverheadGrid.step), by: 1) {
                        var good: [Int] = [], setBack = Set<Int>(), score = 0
                        for i in 0..<slots {
                            var up = 0, gone = 0, below = 0, stays = 0
                            for r in row..<rows { let s = state[i * rows + r]; if s > 0 { up += 1 } else if s < 0 { gone += 1 } }
                            for r in max(0, row - 10)..<(row - 1) { let s = state[i * rows + r]; if s < 0 { below += 1 } else if s > 0 { stays += 1 } }
                            guard up * 5 >= 2 * (rows - row), gone * 3 <= up, stays <= max(2, below) else { continue }
                            good.append(i)
                            if below >= 3 { setBack.insert(i) }
                            score += 2 * (up - gone) + 3 * (below - stays)
                        }
                        // The longest stretch, past gaps where nothing was seen.
                        guard var lo = good.first else { continue }
                        var last = lo, run = lo...lo, count = 1, most = 0
                        for i in good.dropFirst() + [Int.max] {
                            if i == .max || i - last > 4 { if count > most { most = count; run = lo...last }; lo = i; count = 0 }
                            count += 1; last = i
                        }
                        guard Float(run.count) * slot >= minLength, most * 2 >= run.count,
                              setBack.filter(run.contains).count * 10 >= run.count * 3 else { continue }
                        if score > best?.score ?? 0 { best = (score, face, row, run) }
                    }
                }
                guard var best else { continue }
                // On past slots where little was seen, as long as something of the face turns up again within half a metre
                // and nowhere is the wall seen where the beam should be.
                func support(_ i: Int) -> Int {
                    var up = 0, gone = 0
                    for r in best.row..<rows {
                        let front = total(i, r, best.face - 1, best.face + 2), behind = total(i, r, 0, best.face - 2)
                        if front >= 2, front > 2 * behind { up += 1 } else if behind >= 2, behind > front { gone += 1 }
                    }
                    return gone > max(1, up) ? -1 : up >= 2 ? 1 : 0
                }
                for step in [-1, 1] {
                    var i = (step < 0 ? best.run.lowerBound : best.run.upperBound) + step, unseen = 0
                    while i >= 0, i < slots, unseen < 5 {
                        let s = support(i)
                        if s < 0 { break }
                        unseen = s > 0 ? 0 : unseen + 1
                        if s > 0 { best.run = min(i, best.run.lowerBound)...max(i, best.run.upperBound) }
                        i += step
                    }
                }
                var start = Float(best.run.lowerBound) * slot, end = min(length, Float(best.run.upperBound + 1) * slot)
                // It runs into the corners unless it clearly stops short.
                if start <= 0.35 { start = 0 }
                if length - end <= 0.35 { end = length }
                let width = (Float(best.face) + 1) * fine - back
                let bottom = OverheadGrid.baseY + Float(lowest + best.row) * OverheadGrid.step
                let line = wall.start + n * (width / 2)
                let b = Bulkhead(start: line + u * start, end: line + u * end, width: width, bottomY: bottom, topY: ceilingY,
                                 clearance: bottom - floorY)
                if !found.contains(where: { overlap($0, b) }) { found.append(b) }
            }
        }
        return found
    }

    private struct Strip { var u: SIMD2<Float>; var across: ClosedRange<Float>; var along: ClosedRange<Float> }

    /// The longest straight run of low cells, widened sideways for as long as it stays filled.
    private static func bestStrip(_ cells: [Cell], walls: [FloorPlan.Segment]) -> Strip? {
        var best: (filled: Float, strip: Strip)?
        let half: Float = 0.045
        for angle in directions(walls) {
            let u = SIMD2(cos(angle), sin(angle)), n = SIMD2(-u.y, u.x)
            let pts = cells.map { (s: simd_dot($0.p, n), t: simd_dot($0.p, u)) }.sorted { $0.t < $1.t }
            guard let lo = pts.map(\.s).min(), let hi = pts.map(\.s).max() else { continue }
            for s in stride(from: lo, through: hi, by: PostGrid.cell) {
                for run in runs(pts.filter { abs($0.s - s) <= half }.map(\.t)) where run.filled > (best?.filled ?? 0) + 0.001 {
                    best = (run.filled, Strip(u: u, across: (s - half)...(s + half), along: run.along))
                }
            }
        }
        guard var strip = best?.strip else { return nil }
        let n = SIMD2(-strip.u.y, strip.u.x)
        let pts = cells.map { (s: simd_dot($0.p, n), t: simd_dot($0.p, strip.u)) }.filter { strip.along.contains($0.t) }
        let length = strip.along.upperBound - strip.along.lowerBound
        func isFilled(_ a: Float, _ b: Float) -> Bool {
            let steps = Set(pts.filter { $0.s >= a && $0.s <= b }.map { Int($0.t / 0.06) })
            return Float(steps.count) * 0.06 >= 0.4 * length
        }
        var lo = strip.across.lowerBound, hi = strip.across.upperBound
        while hi - lo <= maxWidth + 0.1, isFilled(lo - 0.06, lo) { lo -= 0.03 }
        while hi - lo <= maxWidth + 0.1, isFilled(hi, hi + 0.06) { hi += 0.03 }
        strip.across = lo...hi
        return strip
    }

    private static func directions(_ walls: [FloorPlan.Segment]) -> [Float] {
        var out: [Float] = []
        for w in walls where simd_distance(w.start, w.end) > 0.5 {
            let d = w.end - w.start
            for a in [atan2(d.y, d.x), atan2(d.y, d.x) + .pi / 2] {
                let a = a - .pi * (a / .pi).rounded(.down)
                if !out.contains(where: { let d = abs($0 - a); return min(d, .pi - d) < 0.035 }) { out.append(a) }
            }
        }
        return out.isEmpty ? stride(from: Float(0), to: .pi, by: .pi / 60).map { $0 } : out
    }

    private static func runs(_ ts: [Float]) -> [(along: ClosedRange<Float>, filled: Float)] {
        guard var lo = ts.first else { return [] }
        var out: [(along: ClosedRange<Float>, filled: Float)] = []
        var last = lo, filled = PostGrid.cell
        func close() { if last - lo >= minLength, filled >= 0.5 * (last - lo) { out.append((lo...last, filled)) } }
        for t in ts.dropFirst() {
            if t - last > 0.35 { close(); lo = t; filled = 0 }
            filled += min(t - last, PostGrid.cell * 1.5)
            last = t
        }
        close()
        return out
    }

    private static func measure(_ strip: Strip, _ mine: [Cell], all: [(p: SIMD2<Float>, base: Int)], over: OverheadGrid,
                                walls: [FloorPlan.Segment], ceilingY: Float, floorY: Float,
                                _ isCandidate: (SIMD2<Float>) -> Bool) -> Bulkhead? {
        guard mine.count >= 15 else { return nil }
        // One flat underside. A sloped ceiling or a jumble of pipes is spread over many heights.
        var hist = [Int](repeating: 0, count: OverheadGrid.bins)
        for c in mine { hist[c.under] += 1 }
        func near(_ b: Int) -> Int { hist[max(0, b - 1)] + hist[b] + hist[min(OverheadGrid.bins - 1, b + 1)] }
        guard let b = hist.indices.max(by: { near($0) < near($1) }), near(b) * 10 >= mine.count * 4 else { return nil }
        let bottom = level(mine, over, at: b)
        guard ceilingY - bottom >= minDrop, bottom - floorY >= minClearance else { return nil }

        let u = strip.u, n = SIMD2(-u.y, u.x)
        let level = mine.filter { abs($0.under - b) <= 2 }.map { simd_dot($0.p, n) }.sorted()
        var lo = level[level.count / 20] - PostGrid.cell / 2, hi = level[level.count - 1 - level.count / 20] + PostGrid.cell / 2
        guard hi - lo <= maxWidth else { return nil }
        // Tracking drift can make one joist read several centimetres low. Real beams this narrow hang further down.
        guard hi - lo > 0.15 || ceilingY - bottom >= 0.15 else { return nil }

        // Its side, from the underside up to the ceiling. Without one it is a shelf or a light, not part of the ceiling. The
        // side also carries it past places where something stands underneath, such as a door leaning on the wall.
        let from = OverheadGrid.bin(bottom), to = OverheadGrid.bin(ceilingY - 0.03)
        let upper = from + (to - from) * 6 / 10
        // Bins between the two, clear of the blur at the underside and of the joists.
        let between = (from + 2)...max(from + 2, to - 2)
        var sides: [Float] = [], high = Set<Int>(), face: [SIMD2<Int>: Set<Int>] = [:]
        for c in all {
            let s = simd_dot(c.p, n)
            guard s >= lo - 0.04, s <= hi + 0.04, isCandidate(c.p) else { continue }
            let t = simd_dot(c.p, u)
            let hit = (from...to).filter { over.counts[c.base + $0] > 0 }
            if hit.count >= 3 { sides.append(t) }
            if strip.along.contains(t) { 
                // Two overlapping 6 cm columns, so a face is never split between them.
                for shift in [Float(0), 0.03] {
                    let column = Int(((s + shift) / 0.06).rounded(.down)) * 2 + (shift > 0 ? 1 : 0)
                    face[SIMD2(Int((t / 0.1).rounded(.down)), column), default: []].formUnion(hit.filter(between.contains))
                }
            }
            if strip.along.contains(t), hit.contains(where: { $0 >= upper }) { high.insert(Int((t / 0.06).rounded(.down))) }
        }
        var start = strip.along.lowerBound, end = strip.along.upperBound
        guard Float(high.count) * 0.06 >= 0.3 * (end - start) else { return nil }
        // Solid all the way up. Boards on a rack have a gap over them, and only the joists above fill in the top.
        let solid = Set(face.filter { $0.value.count * 10 >= between.count * 6 }.map(\.key.x)).count
        guard Float(solid) * 0.1 >= 0.4 * (end - start) else { return nil }
        // Nor can the wall behind it be seen above the underside.
        let gap = (between.lowerBound + between.count / 3)...between.upperBound
        for w in walls where simd_distance(w.start, w.end) > 0.5 {
            let c = simd_dot((w.start + w.end) / 2, n), a0 = simd_dot(w.start, u), a1 = simd_dot(w.end, u)
            guard abs(simd_dot(simd_normalize(w.end - w.start), u)) > 0.985, min(abs(c - lo), abs(c - hi)) < 0.8,
                  min(end, max(a0, a1)) - max(start, min(a0, a1)) >= 0.4 * (end - start) else { continue }
            let behind = c < (lo + hi) / 2 ? (min(c, lo) - 0.1)...(lo - 0.05) : (hi + 0.05)...(max(c, hi) + 0.1)
            var ours = 0, past = 0
            for cell in all {
                let s = simd_dot(cell.p, n), t = simd_dot(cell.p, u)
                guard t >= start, t <= end, behind.contains(s) || (s >= lo - 0.04 && s <= hi + 0.04) else { continue }
                let seen = gap.reduce(0) { $0 + Int(over.counts[cell.base + $1]) }
                if behind.contains(s) { past += seen } else { ours += seen }
            }
            if past * 2 > ours { return nil }
        }
        sides.sort()
        for t in sides where t > end && t - end <= 0.35 { end = t }
        for t in sides.reversed() where t < start && start - t <= 0.35 { start = t }

        // Run it to the wall it is against, and to the walls at its ends.
        var reachStart: Float = 0.3, reachEnd: Float = 0.3, s0 = start, s1 = end
        var toLo: Float = 0.3, toHi: Float = 0.3, w0 = lo, w1 = hi
        for w in walls {
            let d = w.end - w.start, l = simd_length(d)
            guard l > 0.05 else { continue }
            let a0 = simd_dot(w.start, u), a1 = simd_dot(w.end, u), c = simd_dot((w.start + w.end) / 2, n)
            if abs(simd_dot(d / l, u)) > 0.985 {
                guard min(end, max(a0, a1)) - max(start, min(a0, a1)) >= 0.4 * (end - start) else { continue }
                if c <= lo + 0.05, lo - c < toLo { toLo = lo - c; w0 = c }
                if c >= hi - 0.05, c - hi < toHi { toHi = c - hi; w1 = c }
            } else if abs(simd_dot(d / l, n)) > 0.9 {
                let c0 = simd_dot(w.start, n), c1 = simd_dot(w.end, n), at = (a0 + a1) / 2
                guard min(c0, c1) <= hi + 0.2, max(c0, c1) >= lo - 0.2 else { continue }
                if abs(at - start) < reachStart { reachStart = abs(at - start); s0 = at }
                if abs(at - end) < reachEnd { reachEnd = abs(at - end); s1 = at }
            }
        }
        (start, end, lo, hi) = (s0, s1, w0, w1)
        guard end - start >= minLength, hi - lo >= 0.05, hi - lo <= maxWidth, end - start >= hi - lo else { return nil }
        let mid = n * ((lo + hi) / 2)
        return Bulkhead(start: u * start + mid, end: u * end + mid, width: hi - lo, bottomY: bottom, topY: ceilingY,
                        clearance: bottom - floorY)
    }

    // MARK: Geometry

    /// Seen from at least a fifth of the places the phone has been, without a wall in between.
    private static func isInView(_ p: SIMD2<Float>, from spots: [SIMD2<Float>], past walls: [FloorPlan.Segment]) -> Bool {
        guard !spots.isEmpty else { return true }
        func side(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        let clear = spots.filter { s in
            !walls.contains { side(s, p, $0.start) * side(s, p, $0.end) < 0 && side($0.start, $0.end, s) * side($0.start, $0.end, p) < 0 }
        }.count
        return clear * 5 >= spots.count
    }

    /// Inside the outline or within 30 cm of it. Everything is inside an empty outline.
    static func isInside(_ p: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
        guard polygon.count >= 3 else { return true }
        return isWithin(p, polygon) || polygon.indices.contains {
            UnfinishedWallDetector.distance(p, .init(start: polygon[$0], end: polygon[($0 + 1) % polygon.count])) < 0.3
        }
    }

    private static func isWithin(_ p: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }
}

#if DEBUG
extension OverheadDetector {
    /// Made-up rooms seen by a simulated LiDAR camera. Run with `-TildaSelfCheck`; returns failure messages.
    static func selfCheck(seed firstSeed: UInt64 = 7) -> [String] {
        var failures: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        struct Box { var lo: SIMD3<Float>; var hi: SIMD3<Float> }
        func box(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, _ y0: Float, _ y1: Float) -> Box { Box(lo: [x0, y0, z0], hi: [x1, y1, z1]) }

        // 4 x 3.5 m room, floor at 0. Walls carry on up past the joists.
        let shell = [box(-1, -1, 5, 5, -0.1, 0), box(-0.1, -0.1, 0, 3.6, 0, 3), box(4, -0.1, 4.1, 3.6, 0, 3),
                     box(-0.1, -0.1, 4.1, 0, 0, 3), box(-0.1, 3.5, 4.1, 3.6, 0, 3)]
        let walls: [FloorPlan.Segment] = [.init(start: [0, 0], end: [4, 0]), .init(start: [4, 0], end: [4, 3.5]),
                                          .init(start: [4, 3.5], end: [0, 3.5]), .init(start: [0, 3.5], end: [0, 0])]
        // 2x10 joists running to the z = 0 wall, 16 in apart, with the subfloor on top.
        let joists = stride(from: Float(0.2), to: 4, by: 0.4064).map { box($0 - 0.019, 0, $0 + 0.019, 3.5, 2.33, 2.565) }
            + [box(-0.1, -0.1, 4.1, 3.6, 2.565, 2.6)]
        let flat = [box(-0.1, -0.1, 4.1, 3.6, 2.44, 2.5)]

        var seed = firstSeed
        func noise() -> Float {     // roughly normal, sigma 1
            var s: Float = 0
            for _ in 0..<6 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; s += Float(seed >> 40) / Float(1 << 24) }
            return (s - 3) * 1.41
        }
        /// Stands around the middle of the room and turns, looking level and up. The world is turned by `turn` radians.
        func scan(_ boxes: [Box], turn: Float = 0.4, down: Bool = false) -> PostGrid {
            var grid = PostGrid()
            let w = 96, h = 72, floor: Float = -1.3
            let k = DepthIntrinsics(fx: 68, fy: 68, cx: 48, cy: 36)
            let world = simd_float4x4(simd_quatf(angle: turn, axis: [0, 1, 0]))
            for i in 0..<90 {
                let f = Float(i)
                let eye = SIMD3<Float>(2 + 0.8 * cos(f * 0.21), 1.45, 1.75 + 0.6 * sin(f * 0.21))
                var pose = simd_float4x4(simd_quatf(angle: f * 0.37, axis: [0, 1, 0]) * simd_quatf(angle: down && i % 3 == 0 ? -0.8 : 0.35 + 0.45 * sin(f * 0.9), axis: [1, 0, 0]))
                pose.columns.3 = SIMD4(eye, 1)
                var depth = [Float](repeating: .infinity, count: w * h)
                for y in 0..<h { for x in 0..<w {
                    let c = DepthUnprojection.cameraPoint(u: Float(x) + 0.5, v: Float(y) + 0.5, depth: 1, k)
                    let r4 = pose * SIMD4<Float>(c.x, c.y, c.z, 0)
                    let inv = 1 / SIMD3(r4.x, r4.y, r4.z)
                    var near = Float.infinity
                    for b in boxes {
                        let a = (b.lo - eye) * inv, z = (b.hi - eye) * inv
                        let t0 = simd_reduce_max(simd_min(a, z)), t1 = simd_reduce_min(simd_max(a, z))
                        if t0 <= t1, t0 > 0.05, t0 < near { near = t0 }
                    }
                    depth[y * w + x] = near * (1 + 0.005 * noise())
                } }
                // Real depth maps are blurred across edges, and tracking drifts a little.
                let sharp = depth
                for y in 0..<h { for x in 1..<(w - 1) {
                    let i = y * w + x
                    depth[i] = 0.2 * sharp[i - 1] + 0.6 * sharp[i] + 0.2 * sharp[i + 1]
                } }
                var seen = pose
                seen.columns.3 += SIMD4(0.01 * noise(), floor + 0.005 * noise(), 0.01 * noise(), 0)
                depth.withUnsafeBufferPointer {
                    grid.add(depth: $0.baseAddress!, rowFloats: w, width: w, height: h, confidence: nil, confidenceRowBytes: 0,
                             intrinsics: k, cameraToWorld: world * seen)
                }
            }
            return grid
        }
        func find(_ boxes: [Box], floorError: Float) -> (Result, (SIMD2<Float>) -> SIMD2<Float>) {
            let turn: Float = 0.4
            func out(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(cos(turn) * p.x + sin(turn) * p.y, -sin(turn) * p.x + cos(turn) * p.y) }
            func back(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(cos(turn) * p.x - sin(turn) * p.y, sin(turn) * p.x + cos(turn) * p.y) }
            let r = detect(in: scan(shell + boxes, turn: turn, down: floorError != 0), walls: walls.map { .init(start: out($0.start), end: out($0.end)) },
                           region: [[0, 0], [4, 0], [4, 3.5], [0, 3.5]].map(out), floorY: -1.3 + floorError)
            return (r, back)
        }
        func check(_ name: String, _ boxes: [Box], ceiling: Float, joists: Bool, bulkhead: Box?, floorError: Float = 0) {
            let (r, back) = find(boxes, floorError: floorError)
            let y = (r.ceilingY ?? 0) + 1.3 - floorError
            expect(abs(y - ceiling) < 0.015, "\(name): ceiling \(ceiling) (got \(y))")
            expect(r.joists == joists, "\(name): joists \(joists)")
            guard let want = bulkhead else { expect(r.bulkheads.isEmpty, "\(name): no bulkhead (got \(r.bulkheads))"); return }
            guard r.bulkheads.count == 1, let b = r.bulkheads.first else {
                expect(false, "\(name): 1 bulkhead (got \(r.bulkheads.count))"); return
            }
            expect(abs(b.clearance - want.lo.y) < 0.02, "\(name): underside \(want.lo.y) (got \(b.clearance))")
            let c = b.corners.map(back)
            let lo = c.reduce(c[0], simd_min), hi = c.reduce(c[0], simd_max)
            for (got, w, what) in [(lo.x, want.lo.x, "left"), (lo.y, want.lo.z, "back"), (hi.x, want.hi.x, "right"), (hi.y, want.hi.z, "front")] {
                expect(abs(got - w) < 0.05, "\(name): \(what) edge \(w) (got \(got))")
            }
        }

        check("open joists", joists, ceiling: 2.33, joists: true, bulkhead: nil)
        // The real basement this was made for: a 2x10 beam 10 cm proud of an insulated wall.
        let beam = box(0, 0, 4, 0.10, 2.095, 2.33)
        check("beam under joists", joists + [beam], ceiling: 2.33, joists: true, bulkhead: beam)
        check("doors leaning under the beam", joists + [beam, box(2.6, 0, 3.4, 0.2, 0, 2.03)], ceiling: 2.33, joists: true, bulkhead: beam)
        let middle = box(0, 1.2, 4, 1.34, 2.05, 2.33)
        check("beam across the room", joists + [middle], ceiling: 2.33, joists: true, bulkhead: middle)
        check("flat ceiling", flat, ceiling: 2.44, joists: false, bulkhead: nil)
        let soffit = box(3.4, 0, 4, 3.5, 2.13, 2.44)
        check("boxed-in soffit", flat + [soffit], ceiling: 2.44, joists: false, bulkhead: soffit)
        check("cupboards and a shelf", flat + [box(0.5, 0, 2.5, 0.35, 1.4, 2.44), box(3.7, 1, 4, 2.6, 1.85, 1.88)],
              ceiling: 2.44, joists: false, bulkhead: nil)
        // The other half of the same basement: boards on wall racks, with the wall showing over them.
        check("lumber on racks", joists + [beam, box(0.3, 3.1, 3.8, 3.44, 1.85, 1.95), box(0.3, 3.1, 3.8, 3.44, 1.6, 1.65)],
              ceiling: 2.33, joists: true, bulkhead: beam)
        check("low floor", flat, ceiling: 2.44, joists: false, bulkhead: nil, floorError: -0.065)
        check("wardrobe", flat + [box(0, 0, 2, 0.6, 0, 2.2)], ceiling: 2.44, joists: false, bulkhead: nil)
        return failures
    }
}
#endif
