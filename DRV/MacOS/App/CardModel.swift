// SPDX-License-Identifier: BSD-3-Clause
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SceneKit
import SwiftUI

// Geometry is shared with the Windows sensor panel. Keep the viewing rotation
// outside the measured quaternion so orbiting never alters the reported angles.
enum CardModel {
    static func node(in folder: URL) throws -> SCNNode {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("TimeCard.mesh"))
        let invalid = CocoaError(.fileReadCorruptFile)
        var cursor = 0
        func read() throws -> Int {
            guard bytes.count - cursor >= 4 else { throw invalid }
            defer { cursor += 4 }
            return bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))) }
        }
        guard try read() == 0x314D4354 else { throw invalid }
        let count = try read()
        guard (2...64).contains(count) else { throw invalid }
        let card = SCNNode()
        for _ in 0..<count {
            let id = try read(), n = try read()
            guard n > 0, n % 3 == 0, n <= (bytes.count - cursor) / 32 else { throw invalid }
            let data = bytes.subdata(in: cursor..<(cursor + n * 32))
            cursor += n * 32
            func source(_ semantic: SCNGeometrySource.Semantic, _ components: Int, _ offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: data, semantic: semantic, vectorCount: n, usesFloatComponents: true,
                    componentsPerVector: components, bytesPerComponent: 4, dataOffset: offset, dataStride: 32)
            }
            let triangles = SCNGeometryElement(indices: (0..<n).map { UInt32($0) }, primitiveType: .triangles)
            let mesh = SCNGeometry(sources: [source(.vertex,3,0), source(.normal,3,12), source(.texcoord,2,24)], elements: [triangles])
            let material = SCNMaterial()
            if id < 2 {
                let file = folder.appendingPathComponent(id == 0 ? "TimeCardFront.jpg" : "TimeCardBack.jpg")
                #if os(macOS)
                guard let photo = NSImage(contentsOf: file) else { throw invalid }
                #else
                guard let photo = UIImage(contentsOfFile: file.path) else { throw invalid }
                #endif
                material.diffuse.contents = photo
                material.diffuse.mipFilter = .linear
                material.diffuse.maxAnisotropy = 8
                material.lightingModel = .constant
            } else {
                material.diffuse.contents = CGColor(srgbRed: CGFloat(id >> 16 & 255)/255,
                    green: CGFloat(id >> 8 & 255)/255, blue: CGFloat(id & 255)/255, alpha: 1)
                material.lightingModel = .blinn
                material.specular.contents = CGColor(gray: 0.26, alpha: 1)
            }
            mesh.materials = [material]
            card.addChildNode(SCNNode(geometry: mesh))
        }
        guard cursor == bytes.count else { throw invalid }
        return card
    }

    static func scene(card: SCNNode) -> SCNScene {
        let scene = SCNScene()
        scene.rootNode.addChildNode(card)
        let eye = SCNNode()
        let lens = SCNCamera()
        lens.usesOrthographicProjection = true
        lens.orthographicScale = 1.18
        eye.camera = lens
        eye.position.z = 5
        scene.rootNode.addChildNode(eye)
        func light(_ type: SCNLight.LightType, _ intensity: CGFloat, _ angles: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.eulerAngles = angles
            scene.rootNode.addChildNode(node)
        }
        light(.ambient, 540, SCNVector3Zero)
        light(.directional, 900, SCNVector3(-0.6, -0.5, 0))
        light(.directional, 520, SCNVector3(0.3, 2.3, 0))
        return scene
    }
}

#if os(macOS)
struct CardViewport: NSViewRepresentable {
    let rotation: simd_quatd
    let aspect: Double

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        if let folder = Bundle.main.resourceURL, let model = try? CardModel.node(in: folder) {
            model.name = "TimeCard"
            view.scene = CardModel.scene(card: model)
            view.pointOfView = view.scene?.rootNode.childNodes.first { $0.camera != nil }
        } else {
            let label = NSTextField(labelWithString: "Time Card model unavailable")
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                         label.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        }
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        guard let card = view.scene?.rootNode.childNode(withName: "TimeCard", recursively: false) else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        card.simdOrientation = simd_quatf(vector: SIMD4<Float>(rotation.vector))
        view.pointOfView?.camera?.orthographicScale = CardModel.scale(rotation, aspect: aspect)
        SCNTransaction.commit()
    }
}

#endif

extension CardModel {
    // Orthographic scale is the half-height in SceneKit. Keep the bracket and
    // contacts in frame even in a narrow sidebar or a vertical mounting.
    static func scale(_ rotation: simd_quatd, aspect: Double) -> Double {
        let basis = simd_double3x3(rotation)
        let extent = simd_abs(basis.columns.0) * 1.01 + simd_abs(basis.columns.1) * 0.70 + simd_abs(basis.columns.2) * 0.12
        return 1.09 * max(0.79, extent.y, max(1.04, extent.x) / max(0.1, aspect))
    }
}
