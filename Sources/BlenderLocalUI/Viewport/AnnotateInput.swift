import SwiftUI
import UIKit

extension MetalViewportView.Coordinator {
    /// A drag with one of the Annotate tools in hand: shown as it goes, and
    /// made by Blender's own Annotate when it ends.
    func handleAnnotate(_ g: UIPanGestureRecognizer) -> Bool {
        guard let view, let mode = parent.tool.annotateMode, let bridge = parent.bridge else { return false }
        let here = g.location(in: view)
        if mode == "DRAW_POLY" {
            // Blender's click and drag: the corner follows the pointer and
            // is placed where it is let go.
            switch g.state {
            case .began, .changed: parent.scene.annotationDraft = annotatePolygon + [here]
            case .ended:           addAnnotatePolygonCorner(here)
            default:               parent.scene.annotationDraft = annotatePolygon
            }
            return true
        }
        switch g.state {
        case .began:
            let travelled = g.translation(in: view)
            parent.scene.annotationDraft = [CGPoint(x: here.x - travelled.x, y: here.y - travelled.y), here]
        case .changed:
            if mode == "DRAW_STRAIGHT", let first = parent.scene.annotationDraft.first {
                parent.scene.annotationDraft = [first, here]
            } else {
                parent.scene.annotationDraft.append(here)
            }
        case .ended:
            let points = parent.scene.annotationDraft
            parent.scene.annotationDraft = []
            guard points.count >= 2 else { return true }
            runAnnotate(points, mode: mode, in: view, bridge: bridge)
        case .cancelled, .failed:
            parent.scene.annotationDraft = []
        default:
            break
        }
        return true
    }

    private func runAnnotate(_ points: [CGPoint], mode: String, in view: UIView, bridge: BpyBridge) {
        let c = parent.camera
        let camera = SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                  elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                  near: c.near, far: c.far, roll: c.roll)
        bridge.run(AnnotateBpy.draw(points, camera: camera, viewWidth: Float(view.bounds.width),
                                    viewHeight: Float(view.bounds.height), mode: mode),
                   undo: AnnotateBpy.undo)
        if let shown = bridge.annotations() { parent.scene.annotations = shown }
    }

    /// A tap with Annotate Polygon in hand: a corner, as Blender's takes one
    /// per click. A tap on the last corner ends the polygon (Blender ends it
    /// with Enter), and so does taking another tool.
    func annotatePolygonTap(at point: CGPoint, in view: UIView) -> Bool {
        guard parent.tool == .annotatePolygon, parent.bridge != nil else { return false }
        if annotatePolygon.count >= 2, let last = annotatePolygon.last,
           hypot(point.x - last.x, point.y - last.y) <= 24 {
            finishAnnotatePolygon()
        } else {
            addAnnotatePolygonCorner(point)
        }
        return true
    }

    private func addAnnotatePolygonCorner(_ point: CGPoint) {
        annotatePolygon.append(point)
        parent.scene.annotationDraft = annotatePolygon
    }

    func finishAnnotatePolygon() {
        let points = annotatePolygon
        annotatePolygon = []
        parent.scene.annotationDraft = []
        guard points.count >= 2, let view, let bridge = parent.bridge else { return }
        runAnnotate(points, mode: "DRAW_POLY", in: view, bridge: bridge)
    }
}

/// Blender's annotations over the 3D View, and the stroke being drawn.
struct AnnotateOverlay: View {
    var scene: BKScene
    var camera: ViewportCamera
    var erasing: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let view = (ViewportCameraFeed.shared.live ?? camera).snapView(size)
            for stroke in scene.annotations where stroke.c.count >= 3 {
                var path = Path()
                var pen = false
                for p in stroke.p where p.count == 3 {
                    guard let s = view.project(SIMD3(p[0], p[1], p[2])) else { pen = false; continue }
                    let at = CGPoint(x: CGFloat(s.x), y: CGFloat(s.y))
                    if pen { path.addLine(to: at) } else { path.move(to: at); pen = true }
                }
                context.stroke(path, with: .color(Color(red: Double(stroke.c[0]), green: Double(stroke.c[1]),
                                                        blue: Double(stroke.c[2])).opacity(Double(stroke.o))),
                               style: StrokeStyle(lineWidth: CGFloat(max(stroke.t, 1)), lineCap: .round, lineJoin: .round))
            }
            if scene.annotationDraft.count == 1, let corner = scene.annotationDraft.first {
                context.fill(Path(ellipseIn: CGRect(x: corner.x - 3, y: corner.y - 3, width: 6, height: 6)),
                             with: .color(Color(red: 0.38, green: 0.61, blue: 0.78)))
            }
            if scene.annotationDraft.count >= 2 {
                var path = Path()
                path.addLines(scene.annotationDraft)
                context.stroke(path, with: .color(erasing ? Color.white.opacity(0.5)
                                                           : Color(red: 0.38, green: 0.61, blue: 0.78)),
                               style: StrokeStyle(lineWidth: erasing ? 12 : 3, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
    }
}
