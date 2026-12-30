import Foundation
import ModelIO
import simd

/// Writes every mesh of a model into one binary PLY: positions in world space, a colour per vertex, triangles.
enum MeshPLY {
    enum Failure: LocalizedError {
        case empty
        var errorDescription: String? { "This model has no surfaces to export." }
    }

    static func write(_ asset: MDLAsset, to url: URL) throws {
        var vertices = Data(), faces = Data()
        var vertexCount = 0, faceCount = 0
        for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            let world = MDLTransform.globalTransform(with: mesh, atTime: 0)
            let points = (0..<mesh.vertexCount).map { i -> SIMD3<Float> in
                let p = (positions.dataStart + i * positions.stride).loadUnaligned(as: (Float, Float, Float).self)
                let w = world * SIMD4(p.0, p.1, p.2, 1)
                return SIMD3(w.x, w.y, w.z)
            }
            let mirrored = simd_determinant(world) < 0
            for case let part as MDLSubmesh in mesh.submeshes ?? [] {
                let corners = triangles(of: part)
                guard !corners.isEmpty else { continue }
                // Each part gets its own vertices, since parts of one mesh can have different colours.
                let color = color(of: part.material)
                var renumbered: [Int: UInt32] = [:]
                func number(_ i: Int) -> UInt32 {
                    if let n = renumbered[i] { return n }
                    let n = UInt32(vertexCount)
                    renumbered[i] = n
                    vertexCount += 1
                    for v in [points[i].x, points[i].y, points[i].z] { append(v.bitPattern, to: &vertices) }
                    vertices.append(contentsOf: [color.x, color.y, color.z])
                    return n
                }
                for t in corners where t.x < points.count && t.y < points.count && t.z < points.count {
                    faces.append(3)
                    for i in mirrored ? [t.x, t.z, t.y] : [t.x, t.y, t.z] { append(number(i), to: &faces) }
                    faceCount += 1
                }
            }
        }
        guard faceCount > 0 else { throw Failure.empty }
        let header = """
        ply
        format binary_little_endian 1.0
        comment Tilda, metres, +Y up
        element vertex \(vertexCount)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        element face \(faceCount)
        property list uchar int vertex_indices
        end_header

        """
        try (Data(header.utf8) + vertices + faces).write(to: url)
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func triangles(of part: MDLSubmesh) -> [SIMD3<Int>] {
        let count = part.indexCount
        guard count > 0 else { return [] }
        let buffer = part.indexBuffer(asIndexType: .uInt32)
        let map = buffer.map()
        return withExtendedLifetime(map) {
            let index = (0..<count).map { Int(map.bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
            func fan(_ start: Int, _ n: Int) -> [SIMD3<Int>] {
                guard n >= 3, start + n <= count else { return [] }
                return (1..<(n - 1)).map { SIMD3(index[start], index[start + $0], index[start + $0 + 1]) }
            }
            switch part.geometryType {
            case .triangles: return stride(from: 0, to: count - 2, by: 3).flatMap { fan($0, 3) }
            case .quads: return stride(from: 0, to: count - 3, by: 4).flatMap { fan($0, 4) }
            case .triangleStrips:
                return (0..<max(0, count - 2)).map { $0 % 2 == 0 ? SIMD3(index[$0], index[$0 + 1], index[$0 + 2])
                                                                 : SIMD3(index[$0 + 1], index[$0], index[$0 + 2]) }
            case .variableTopology:
                guard let topology = part.topology, let sizes = topology.faceTopology else { return [] }
                let sizeMap = sizes.map()
                return withExtendedLifetime(sizeMap) {
                    var start = 0, out: [SIMD3<Int>] = []
                    for f in 0..<topology.faceCount {
                        let n = Int(sizeMap.bytes.load(fromByteOffset: f, as: UInt8.self))
                        out += fan(start, n)
                        start += n
                    }
                    return out
                }
            default: return []
            }
        }
    }

    /// The material's flat colour as sRGB bytes, or light grey when it has none (a photo texture, say).
    private static func color(of material: MDLMaterial?) -> SIMD3<UInt8> {
        guard let base = material?.property(with: .baseColor) else { return SIMD3(repeating: 200) }
        let c: SIMD3<Float>
        switch base.type {
        case .float3: c = base.float3Value
        case .float4: c = SIMD3(base.float4Value.x, base.float4Value.y, base.float4Value.z)
        case .color:
            guard let parts = base.color?.components, parts.count >= 3 else { return SIMD3(repeating: 200) }
            c = SIMD3(Float(parts[0]), Float(parts[1]), Float(parts[2]))
        default: return SIMD3(repeating: 200)
        }
        func byte(_ v: Float) -> UInt8 {
            let v = min(1, max(0, v))
            return UInt8((255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)).rounded())
        }
        return SIMD3(byte(c.x), byte(c.y), byte(c.z))
    }
}
