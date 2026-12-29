import Foundation
import simd
import zlib

/// Corrects the model file RoomPlan writes: lowers walls that run up past open joists, and adds bulkheads. RoomPlan has no
/// way to do either. Its USDZ is an uncompressed zip of text layers, so only those lines change and the rest is kept as is.
enum RoomModelPatcher {
    static let bulkheadGroup = "Bulkhead_grp"

    /// - Parameter wallTop: the height walls should stop at, given a wall's centre on the floor plan, or nil to leave it.
    /// - Returns: false, with the file untouched, when it isn't laid out as expected.
    @discardableResult
    static func patch(_ url: URL, bulkheads: [Bulkhead], wallTop: (SIMD2<Float>) -> Float?) -> Bool {
        guard let data = try? Data(contentsOf: url), var files = USDZArchive.read(data), !files.isEmpty else { return false }
        for i in files.indices where files[i].name.hasSuffix(".usda") {
            guard let text = String(data: files[i].data, encoding: .utf8), text.contains("string Category = \"Wall\"") else { continue }
            if let lowered = lowerWall(text, wallTop) { files[i].data = Data(lowered.utf8) }
        }
        if !bulkheads.isEmpty {
            // The first file in a USDZ is the one that opens. It is text in every export seen so far.
            guard files[0].name.hasSuffix(".usda"), let root = String(data: files[0].data, encoding: .utf8),
                  let close = root.lastIndex(of: "}"), let prim = slice(root, from: "defaultPrim = \"", to: "\"") else { return false }
            files[0].data = Data((root[..<close] + usd(bulkheads, in: String(root[prim])) + root[close...]).utf8)
        }
        return (try? USDZArchive.write(files).write(to: url, options: .atomic)) != nil
    }

    // MARK: Walls

    /// Moves every point above the new top down to it. Nil when nothing changes.
    static func lowerWall(_ text: String, _ wallTop: (SIMD2<Float>) -> Float?) -> String? {
        guard let m = slice(text, from: "matrix4d xformOp:transform = (", to: "\n").map({ numbers(text[$0]) }), m.count == 16,
              abs(m[5] - 1) < 0.01,                       // upright
              let top = wallTop(SIMD2(m[12], m[14])),
              let range = slice(text, from: "point3f[] points = [", to: "]") else { return nil }
        let limit = top - m[13]
        var p = numbers(text[range])
        guard p.count % 3 == 0, !p.isEmpty else { return nil }
        let ys = stride(from: 1, to: p.count, by: 3)
        // A wall that starts above the joists isn't one of ours.
        guard let low = ys.map({ p[$0] }).min(), low < limit - 0.5, ys.contains(where: { p[$0] > limit }) else { return nil }
        for i in ys { p[i] = min(p[i], limit) }
        let points = stride(from: 0, to: p.count, by: 3).map { "(\(p[$0]), \(p[$0 + 1]), \(p[$0 + 2]))" }.joined(separator: ", ")
        return text.replacingCharacters(in: range, with: points)
    }

    private static func slice(_ text: String, from: String, to: String) -> Range<String.Index>? {
        guard let a = text.range(of: from), let b = text.range(of: to, range: a.upperBound..<text.endIndex) else { return nil }
        return a.upperBound..<b.lowerBound
    }

    private static func numbers(_ text: Substring) -> [Float] {
        text.split { "(), ".contains($0) }.compactMap { Float($0) }
    }

    // MARK: Bulkheads

    private static func usd(_ bulkheads: [Bulkhead], in prim: String) -> String {
        var out = "\n    def Xform \"\(bulkheadGroup)\" (\n        kind = \"group\"\n    )\n    {\n"
        for (i, b) in bulkheads.enumerated() where b.corners.count == 4 {
            let mesh = boxMesh(b)
            func list(_ v: [SIMD3<Float>]) -> String { v.map { "(\($0.x), \($0.y), \($0.z))" }.joined(separator: ", ") }
            let indices = (0..<6).flatMap { f in [0, 1, 2, 0, 2, 3].map { String(f * 4 + $0) } }.joined(separator: ", ")
            out += """
                    def Xform "Bulkhead\(i)" (
                        customData = {
                            string Category = "Bulkhead"
                        }
                        kind = "component"
                    )
                    {
                        def Mesh "Bulkhead\(i)" (
                            prepend apiSchemas = ["MaterialBindingAPI"]
                        )
                        {
                            uniform bool doubleSided = 1
                            int[] faceVertexCounts = [\(Array(repeating: "3", count: 12).joined(separator: ", "))]
                            int[] faceVertexIndices = [\(indices)]
                            rel material:binding = </\(prim)/\(bulkheadGroup)/Bulkhead\(i)/Bulkhead\(i)_color>
                            normal3f[] normals = [\(list(mesh.normals))] (
                                interpolation = "vertex"
                            )
                            point3f[] points = [\(list(mesh.points))]
                            uniform token subdivisionScheme = "none"
                        }

                        def Material "Bulkhead\(i)_color"
                        {
                            token outputs:surface.connect = </\(prim)/\(bulkheadGroup)/Bulkhead\(i)/Bulkhead\(i)_color/surfaceShader.outputs:surface>

                            def Shader "surfaceShader"
                            {
                                uniform token info:id = "UsdPreviewSurface"
                                color3f inputs:diffuseColor = (0.8, 0.64, 0.43)
                                token outputs:surface
                            }
                        }
                    }

            """
        }
        return out + "    }\n"
    }

    /// Six separate faces, wound to face outwards.
    static func boxMesh(_ b: Bulkhead) -> (points: [SIMD3<Float>], normals: [SIMD3<Float>]) {
        let c = b.corners
        guard c.count == 4 else { return ([], []) }
        let lo = c.map { SIMD3<Float>($0.x, b.bottomY, $0.y) }, hi = c.map { SIMD3<Float>($0.x, b.topY, $0.y) }
        let center = (lo[0] + hi[2]) / 2
        var points: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        var faces = [lo, hi]
        for i in 0..<4 {
            let j = (i + 1) % 4
            faces.append([lo[i], lo[j], hi[j], hi[i]])
        }
        for face in faces {
            let n = simd_normalize(simd_cross(face[1] - face[0], face[2] - face[0]))
            let out = simd_dot(n, face[0] - center) > 0
            points += out ? face : face.reversed()
            normals += Array(repeating: out ? n : -n, count: 4)
        }
        return (points, normals)
    }
}

/// Just enough zip for USDZ: stored (uncompressed) files, each starting on a 64 byte boundary.
enum USDZArchive {
    struct File { var name: String; var data: Data }

    /// Nil for anything unexpected, compressed files included.
    static func read(_ data: Data) -> [File]? {
        let d = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard d.count >= 22, let end = stride(from: d.count - 22, through: max(0, d.count - 22 - 65_535), by: -1)
            .first(where: { u32($0) == 0x0605_4b50 }) else { return nil }
        var at = u32(end + 16), out: [File] = []
        for _ in 0..<u16(end + 10) {
            guard at + 46 <= d.count, u32(at) == 0x0201_4b50, u16(at + 10) == 0 else { return nil }
            let size = u32(at + 24), nameLength = u16(at + 28), local = u32(at + 42)
            guard at + 46 + nameLength <= d.count, local + 30 <= d.count, u32(local) == 0x0403_4b50 else { return nil }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + size <= d.count, let name = String(bytes: d[(at + 46)..<(at + 46 + nameLength)], encoding: .utf8) else { return nil }
            out.append(File(name: name, data: Data(d[start..<(start + size)])))
            at += 46 + nameLength + u16(at + 30) + u16(at + 32)
        }
        return out
    }

    static func write(_ files: [File]) -> Data {
        var out = Data(), directory = Data()
        func put(_ v: Int, _ bytes: Int, _ to: inout Data) { for i in 0..<bytes { to.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
        for f in files {
            let name = Data(f.name.utf8), offset = out.count
            let crc = f.data.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
            // An extra field pads the header so the data lands on the boundary. It is 4 bytes at least.
            var pad = (64 - (offset + 30 + name.count) % 64) % 64
            if pad > 0, pad < 4 { pad += 64 }
            func shared(_ to: inout Data) {
                put(0, 2, &to); put(0, 2, &to); put(0, 2, &to); put(0x21, 2, &to)      // flags, stored, 1980-01-01
                put(crc, 4, &to); put(f.data.count, 4, &to); put(f.data.count, 4, &to); put(name.count, 2, &to)
            }
            put(0x0403_4b50, 4, &out); put(20, 2, &out); shared(&out); put(pad, 2, &out)
            out.append(name)
            if pad > 0 { put(0x1986, 2, &out); put(pad - 4, 2, &out); out.append(Data(count: pad - 4)) }
            out.append(f.data)
            put(0x0201_4b50, 4, &directory); put(20, 2, &directory); put(20, 2, &directory); shared(&directory)
            put(0, 2, &directory); put(0, 2, &directory); put(0, 2, &directory); put(0, 2, &directory); put(0, 4, &directory)
            put(offset, 4, &directory)
            directory.append(name)
        }
        let start = out.count
        out.append(directory)
        put(0x0605_4b50, 4, &out); put(0, 4, &out); put(files.count, 2, &out); put(files.count, 2, &out)
        put(directory.count, 4, &out); put(start, 4, &out); put(0, 2, &out)
        return out
    }
}
