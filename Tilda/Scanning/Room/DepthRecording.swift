#if DEBUG
import Foundation
import simd

/// Debug builds only: saves the LiDAR depth maps the wall and ceiling detectors saw, as `lidar.bin` in the scan's folder,
/// so a room they got wrong can be replayed on a Mac. Stays on the phone and is not part of any export. Not thread safe.
///
/// Per frame, little-endian: UInt32 width, UInt32 height, Float fx fy cx cy, 16 Float camera-to-world (columns), then
/// width x height UInt16 depth in millimetres (0 = none) and width x height UInt8 confidence.
final class DepthRecording {
    /// About 150 KB a frame, so a long scan stops at roughly 300 MB.
    private static let maxFrames = 2000
    private let url: URL
    private var handle: FileHandle?
    private var frames = 0

    init?() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = dir.appendingPathComponent("lidar.bin")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
              FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
    }

    deinit {
        // Never handed over, because the scan was cancelled.
        if handle != nil { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    func add(depth: UnsafeRawPointer, depthRow: Int, confidence: UnsafePointer<UInt8>?, confidenceRow: Int,
             width: Int, height: Int, intrinsics k: DepthIntrinsics, cameraToWorld m: simd_float4x4) {
        guard let handle, frames < Self.maxFrames else { return }
        var data = Data(capacity: 88 + width * height * 3)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
        put(UInt32(width)); put(UInt32(height))
        put(k.fx); put(k.fy); put(k.cx); put(k.cy)
        for c in [m.columns.0, m.columns.1, m.columns.2, m.columns.3] { put(c.x); put(c.y); put(c.z); put(c.w) }
        var mm = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (depth + y * depthRow).assumingMemoryBound(to: Float.self)
            for x in 0..<width where row[x].isFinite && row[x] > 0 && row[x] < 65 { mm[y * width + x] = UInt16((row[x] * 1000).rounded()) }
        }
        mm.withUnsafeBytes { data.append(contentsOf: $0) }
        for y in 0..<height {
            if let confidence { data.append(confidence + y * confidenceRow, count: width) }
            else { data.append(contentsOf: repeatElement(2, count: width)) }
        }
        if (try? handle.write(contentsOf: data)) != nil { frames += 1 }
    }

    func finish() -> URL? {
        guard let handle else { return nil }
        try? handle.close()
        self.handle = nil
        return frames > 0 ? url : nil
    }
}
#endif
