import SceneKit
import UIKit
import simd

/// Draws unfinished walls as 2x4 framing in the 3D preview and the walkthrough. RoomPlan writes the model file and
/// doesn't include them.
enum UnfinishedWallNodes {
    private static let containerName = "unfinished-walls"

    static func install(_ walls: [UnfinishedWall], in scene: SCNScene) {
        scene.rootNode.childNode(withName: containerName, recursively: false)?.removeFromParentNode()
        guard !walls.isEmpty else { return }
        let container = SCNNode()
        container.name = containerName
        for wall in walls where wall.length > 0.1 { container.addChildNode(node(for: wall)) }
        scene.rootNode.addChildNode(container)
    }

    /// Draws bulkheads when the model file doesn't already have them.
    static func install(bulkheads: [Bulkhead], in scene: SCNScene) {
        let name = "bulkheads"
        scene.rootNode.childNode(withName: name, recursively: false)?.removeFromParentNode()
        guard !bulkheads.isEmpty,
              scene.rootNode.childNode(withName: RoomModelPatcher.bulkheadGroup, recursively: true) == nil else { return }
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.80, green: 0.64, blue: 0.43, alpha: 1)
        let container = SCNNode()
        container.name = name
        for b in bulkheads where b.length > 0.1 {
            let box = SCNBox(width: CGFloat(b.length), height: CGFloat(b.drop), length: CGFloat(b.width), chamferRadius: 0)
            box.materials = [material]
            let n = SCNNode(geometry: box)
            let mid = (b.start + b.end) / 2, d = b.end - b.start
            n.simdPosition = SIMD3(mid.x, (b.bottomY + b.topY) / 2, mid.y)
            n.simdOrientation = simd_quatf(angle: -atan2(d.y, d.x), axis: [0, 1, 0])
            container.addChildNode(n)
        }
        scene.rootNode.addChildNode(container)
    }

    private static func node(for wall: UnfinishedWall) -> SCNNode {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.80, green: 0.64, blue: 0.43, alpha: 1)
        let thick: Float = 0.038, deep: Float = 0.089
        let root = SCNNode()
        root.simdPosition = SIMD3(wall.start.x, wall.baseY, wall.start.y)
        let d = wall.end - wall.start
        root.simdOrientation = simd_quatf(angle: -atan2(d.y, d.x), axis: [0, 1, 0])     // local +X runs along the wall

        func add(_ size: SIMD3<Float>, at center: SIMD3<Float>) {
            let box = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0)
            box.materials = [material]
            let n = SCNNode(geometry: box)
            n.simdPosition = center
            root.addChildNode(n)
        }
        for y in [thick / 2, wall.height - thick / 2] { add([wall.length, thick, deep], at: [wall.length / 2, y, 0]) }
        for x in wall.studsToDraw { add([thick, wall.height - 2 * thick, deep], at: [x, wall.height / 2, 0]) }
        return root
    }
}
