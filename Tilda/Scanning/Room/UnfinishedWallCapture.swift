import ARKit
import CoreVideo
import simd

/// Collects LiDAR depth during a room scan so `UnfinishedWallDetector` can look for framing afterwards.
/// `consider(_:)` is cheap: the work runs on one background queue, and frames that arrive while it is busy are dropped.
final class UnfinishedWallCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Tilda.UnfinishedWalls", qos: .utility)
    private let lock = NSLock()
    private var inFlight = false
    private var lastTime: TimeInterval = -1
    private static let minInterval: TimeInterval = 0.2
    private var grid = PostGrid()       // touched only on `queue`

    #if DEBUG
    private let recording = DepthRecording()    // touched only on `queue`

    /// Finishes the raw depth recording, for replaying a scan on a Mac when the detector gets a room wrong.
    func finishRecording() -> URL? { queue.sync { recording?.finish() } }
    #endif

    private struct Job: @unchecked Sendable {
        var depth: CVPixelBuffer
        var confidence: CVPixelBuffer?
        var cameraToWorld: simd_float4x4
        var intrinsics: simd_float3x3
        var imageSize: CGSize
    }

    /// RoomPlan starts its AR session with LiDAR depth frames turned off. Turns them back on without resetting
    /// tracking. Call each time the capture session has started.
    static func enableDepth(on session: ARSession) {
        guard let config = session.configuration as? ARWorldTrackingConfiguration,
              !config.frameSemantics.contains(.sceneDepth),
              ARWorldTrackingConfiguration.supportsFrameSemantics(config.frameSemantics.union(.sceneDepth)) else { return }
        config.frameSemantics.insert(.sceneDepth)
        session.run(config, options: [])
    }

    func consider(_ frame: ARFrame) {
        guard case .normal = frame.camera.trackingState, let data = frame.sceneDepth else { return }
        let go: Bool = lock.withLock {
            guard !inFlight, frame.timestamp - lastTime >= Self.minInterval else { return false }
            inFlight = true
            lastTime = frame.timestamp
            return true
        }
        guard go else { return }
        // Only the depth buffers are kept, not the ARFrame.
        let job = Job(depth: data.depthMap, confidence: data.confidenceMap, cameraToWorld: frame.camera.transform,
                      intrinsics: frame.camera.intrinsics, imageSize: frame.camera.imageResolution)
        queue.async { [self] in
            process(job)
            lock.withLock { inFlight = false }
        }
    }

    /// Everything seen so far. Blocking: call off the main thread.
    func snapshot() -> PostGrid { queue.sync { grid } }

    private func process(_ job: Job) {
        let depth = job.depth
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        if let c = job.confidence { CVPixelBufferLockBaseAddress(c, .readOnly) }
        defer {
            if let c = job.confidence { CVPixelBufferUnlockBaseAddress(c, .readOnly) }
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
        }
        guard CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              let base = CVPixelBufferGetBaseAddress(depth) else { return }
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        var confidence: UnsafePointer<UInt8>?
        var confidenceRow = 0
        if let c = job.confidence, let cBase = CVPixelBufferGetBaseAddress(c),
           CVPixelBufferGetWidth(c) == w, CVPixelBufferGetHeight(c) == h {
            confidence = UnsafePointer(cBase.assumingMemoryBound(to: UInt8.self))
            confidenceRow = CVPixelBufferGetBytesPerRow(c)
        }
        let k = DepthUnprojection.scaledIntrinsics(job.intrinsics, imageWidth: Float(job.imageSize.width),
                                                   imageHeight: Float(job.imageSize.height), depthWidth: w, depthHeight: h)
        #if DEBUG
        recording?.add(depth: base, depthRow: CVPixelBufferGetBytesPerRow(depth), confidence: confidence,
                       confidenceRow: confidenceRow, width: w, height: h, intrinsics: k, cameraToWorld: job.cameraToWorld)
        #endif
        grid.add(depth: UnsafePointer(base.assumingMemoryBound(to: Float.self)),
                 rowFloats: CVPixelBufferGetBytesPerRow(depth) / MemoryLayout<Float>.size, width: w, height: h,
                 confidence: confidence, confidenceRowBytes: confidenceRow, intrinsics: k, cameraToWorld: job.cameraToWorld)
    }
}
