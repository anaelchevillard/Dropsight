import SceneKit
import ShowCore
import SwiftUI

/// 3D simulator of the room: positions are normalized room coords (x width, y depth, z height, 0...1)
/// from `ShowEngine.positions`; colors are the engine output (same count).
struct Room3DView: NSViewRepresentable {
    let positions: [SIMD3<Float>]
    let colors: [RGB]

    private static let size = SCNVector3(4, 2.5, 3)   // metres: width, height, depth
    private static let maxNodes = 2000

    final class Coordinator {
        var positions: [SIMD3<Float>] = []
        var nodes: [(index: Int, material: SCNMaterial)] = []
        let ledRoot = SCNNode()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = .black
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        let scene = SCNScene()
        v.scene = scene
        let s = Self.size

        let cam = SCNCamera()
        cam.wantsHDR = true
        cam.bloomIntensity = 1.2
        cam.bloomThreshold = 0.3
        cam.bloomBlurRadius = 8
        let camNode = SCNNode()
        camNode.camera = cam
        camNode.position = SCNVector3(s.x / 2, s.y * 1.3, s.z * 1.6)
        camNode.look(at: SCNVector3(s.x / 2, s.y * 0.35, -s.z / 2))
        scene.rootNode.addChildNode(camNode)
        v.pointOfView = camNode

        let floor = SCNFloor()
        floor.reflectivity = 0.15
        floor.firstMaterial?.diffuse.contents = NSColor(white: 0.06, alpha: 1)
        scene.rootNode.addChildNode(SCNNode(geometry: floor))

        // Faint wireframe of the room
        let box = SCNBox(width: s.x, height: s.y, length: s.z, chamferRadius: 0)
        box.firstMaterial?.fillMode = .lines
        box.firstMaterial?.lightingModel = .constant
        box.firstMaterial?.diffuse.contents = NSColor(white: 0.25, alpha: 1)
        let boxNode = SCNNode(geometry: box)
        boxNode.position = SCNVector3(s.x / 2, s.y / 2, -s.z / 2)
        scene.rootNode.addChildNode(boxNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.color = NSColor(white: 0.15, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        scene.rootNode.addChildNode(context.coordinator.ledRoot)
        update(context.coordinator)
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) { update(context.coordinator) }

    private func update(_ c: Coordinator) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        if c.positions != positions { rebuild(c) }
        for n in c.nodes where n.index < colors.count {
            let col = colors[n.index]
            n.material.diffuse.contents = NSColor(red: CGFloat(col.x), green: CGFloat(col.y), blue: CGFloat(col.z), alpha: 1)
        }
        SCNTransaction.commit()
    }

    private func rebuild(_ c: Coordinator) {
        c.ledRoot.childNodes.forEach { $0.removeFromParentNode() }
        c.nodes = []
        c.positions = positions
        let step = max(1, Int((Double(positions.count) / Double(Self.maxNodes)).rounded(.up)))
        let s = Self.size
        for i in stride(from: 0, to: positions.count, by: step) {
            let p = positions[i]
            let sphere = SCNSphere(radius: 0.02)
            sphere.segmentCount = 8
            let m = SCNMaterial()
            m.lightingModel = .constant
            sphere.materials = [m]
            let node = SCNNode(geometry: sphere)
            node.position = SCNVector3(CGFloat(p.x) * s.x, CGFloat(p.z) * s.y, -CGFloat(p.y) * s.z)
            c.ledRoot.addChildNode(node)
            c.nodes.append((i, m))
        }
    }
}
