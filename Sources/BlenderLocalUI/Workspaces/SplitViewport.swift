import SwiftUI

/// The 3D View split in two (Blender's View ▸ Area ▸ Horizontal Split and
/// Vertical Split): a second 3D View on the same scene with a camera, a
/// shading and a navigation gizmo of its own.
///
/// It takes the drags and taps the first view takes — orbit, pan, zoom,
/// select, the active tool, a brush — through the same `MetalViewportView`.
/// The first view keeps what belongs to the window: the keyboard, the
/// Sidebar, the tool bars and the rulers drawn over it.
enum ViewportSplit: String {
    /// Blender's names: a Vertical Split's line is upright, the views side by
    /// side; a Horizontal Split's lies flat, one view over the other.
    case vertical, horizontal
    /// Blender's View ▸ Area ▸ Toggle Quad View: Top and Front on the left,
    /// the view itself over Right on the right.
    case quad
}

struct SplitViewport: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var tool: ActiveTool
    var options: ViewportOptions
    var circleRadius: CGFloat
    var regionAction: SelectAction
    var pick: SelectPick?
    var pickShift: Bool
    /// The first view's camera when the split was made, as Blender's new
    /// area starts as a copy of the one it was split from.
    @State var camera: ViewportCamera
    @State var shading: ViewportShading
    var onCommit: (String) -> Void
    var onStrokeEnd: (BKObject) -> Void
    var close: () -> Void
    /// A Quad View's axis view: it keeps looking along its axis (Blender's
    /// Lock Rotation, on in a Quad View), so a drag that would orbit does
    /// nothing and pan and zoom stay.
    var locked: ViewportCamera.Viewpoint? = nil

    /// A view's camera turned to look along an axis, for a Quad View.
    static func camera(_ camera: ViewportCamera, along viewpoint: ViewportCamera.Viewpoint) -> ViewportCamera {
        var turned = camera
        turned.snap(to: viewpoint)
        return turned
    }

    private var held: Binding<ViewportCamera> {
        Binding(get: { camera }, set: { moved in
            var kept = moved
            if let locked { kept.snap(to: locked) }
            camera = kept
        })
    }

    var body: some View {
        MetalViewportView(scene: scene, camera: held, tool: tool,
                          shading: shading, options: options,
                          circleRadius: circleRadius, regionAction: regionAction,
                          pick: pick, pickShift: pickShift,
                          bridge: bridge,
                          onSelectionChange: { _ in },
                          onTransform: { session.log($0) },
                          onCommit: onCommit,
                          onStrokeEnd: onStrokeEnd)
            .overlay(alignment: .topLeading) {
                GeometryReader { geo in
                    // In a Quad View only the first view names the grid's unit.
                    ViewportInfoText(scene: scene, camera: camera, throughCamera: false,
                                     size: locked == nil || locked == .top ? geo.size : nil,
                                     showsGrid: options.showOverlays)
                        .padding(.leading, 14).padding(.top, 10)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 8) {
                    if locked == nil {
                        NavigationGizmo(camera: camera, onPick: { camera.snap(to: $0) },
                                        onOrbit: { dx, dy in camera.orbitDrag(dx: Float(dx) * 0.008, dy: Float(dy) * 0.008) })
                    }
                    HStack(spacing: 6) {
                        Menu {
                            ForEach(ViewportShading.allCases) { mode in
                                Button {
                                    shading = mode
                                } label: {
                                    if mode == shading { Label(mode.rawValue, systemImage: "checkmark") }
                                    else { Text(mode.rawValue) }
                                }
                                .disabled(!mode.isImplemented)
                            }
                        } label: {
                            chip(Image(systemName: "circle.lefthalf.filled"))
                        }
                        .accessibilityLabel("Viewport Shading")
                        Button(action: close) { chip(Image(systemName: "xmark")) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Close Area")
                    }
                }
                .padding(10)
            }
            .foregroundStyle(BTheme.text)
    }

    private func chip(_ image: Image) -> some View {
        image
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 34, height: 34)
            .background(BTheme.header.opacity(0.85), in: Circle())
            .contentShape(Circle())
    }
}
