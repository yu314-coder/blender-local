import Metal
import ObjectiveC
import SwiftUI
import simd

// Hair in the 3D View: which strands a frame draws and how (HairPass draws
// them), what a tap takes of them, and the count under the view.

extension ViewportRenderer {
    /// The strands of every hair object among the surfaces drawn so far, and
    /// what lies over them: Sculpt Mode's selection and the outlines. Rendered
    /// draws the two apart, the strands' depth with the surfaces' and the rest
    /// after the overlays.
    func drawHair(_ encoder: MTLRenderCommandEncoder, drawableSize: CGSize, style: HairPass.Style,
                  strands: Bool = true, over: Bool = true) {
        let hairy = scene.objects.filter { $0.visible && !$0.displaysBounds && ($0.hair?.strandCount ?? 0) > 0 }
        guard !hairy.isEmpty, pointSize.width > 0, drawableSize.height > 0,
              let pass = hairPass(device: encoder.device) else { return }
        // The active object first: where two outlines meet its own stays.
        let objects = hairy.filter { $0.id == scene.activeID } + hairy.filter { $0.id != scene.activeID }
        let items = objects.compactMap(hairItem)
        let view = HairView(view: camera.viewMatrix,
                            projection: camera.projectionMatrix(aspect: Float(drawableSize.width / drawableSize.height)),
                            size: SIMD2(Float(drawableSize.width), Float(drawableSize.height)),
                            pixelsPerPoint: Float(drawableSize.width / pointSize.width))
        if strands {
            pass.beginFrame()
            if style == .preview {
                bindEnvironment(encoder, lit: true)
                Self.bindNoVolume(encoder)
                encoder.setFragmentTexture(nil, index: 0)
                encoder.setFragmentSamplerState(linearSampler, index: 0)
            }
            pass.drawStrands(items, style: style, view: view, encoder: encoder) { index in
                // The surface's colour, unlit by a texture: a strand's own
                // place on one is not carried here.
                var u = Self.pbrUniforms(for: objects[index], slot: 0, viewProjection: view.viewProjection,
                                         cameraDistance: camera.distance, eye: view.eye, textured: false)
                u.baseColor.w = items[index].outline == nil ? 1 : 0
                encoder.setFragmentBytes(&u, length: MemoryLayout<PBRUniforms>.stride, index: 1)
            }
        }
        if over {
            pass.drawOver(items, style: style, view: view, encoder: encoder)
            #if DEBUG
            pass.report(style: style, view: view)
            #endif
        }
    }

    private func hairItem(_ obj: BKObject) -> HairItem? {
        guard let hair = obj.hair else { return nil }
        let active = obj.id == scene.activeID, selected = scene.selection.contains(obj.id)
        // Blender draws hair with the first material slot whatever a curve's
        // Material Index says.
        let colour = solidColour(obj, slot: 0), look = obj.materialLook(slot: 0)
        var item = HairItem(hair: hair, model: obj.modelMatrix)
        item.colour = SIMD3(colour.x, colour.y, colour.z)
        item.roughness = look.displayRoughness
        item.metallic = look.displayMetallic
        item.wire = !selected ? SIMD3(0.55, 0.55, 0.55)
            : active ? SIMD3(1.000, 0.627, 0.157) : SIMD3(0.929, 0.341, 0.000)
        // As a surface's outline (`drawSelectionOutlines`): none round the
        // object being sculpted or painted, a fainter one under the Pencil.
        let worked = active && [.sculpt, .sculptCurves, .vertexPaint, .weightPaint, .texturePaint].contains(scene.mode)
        if !worked, selected || obj.id == scene.hoveredID {
            item.outline = SIMD4(selected ? item.wire : SIMD3(1.000, 0.627, 0.157), selected ? 1 : 0.45)
        }
        item.sculpted = active && scene.mode == .sculptCurves && options.showOverlays
        // Surfaces are drawn without In Front here, so strands on one keep
        // their place among them.
        item.inFront = obj.inFront && obj.mesh.indices.isEmpty
        item.onlyOutline = obj.displaysWire && shading != .wireframe
        return item
    }

    /// Hair that Displays As Bounds: its box, in the colour the object's other
    /// overlays have.
    func hairBounds() -> OverlayGeometry {
        var geometry = OverlayGeometry()
        for obj in scene.objects where obj.visible && obj.displaysBounds {
            guard let box = obj.hairBox else { continue }
            let colour = ObjectOverlays.wireColor(for: obj, in: scene)
            geometry.lines += box.map { OverlayGeometry.Line(a: $0.0, b: $0.1, color: colour) }
        }
        return geometry
    }

    /// What a tap takes where the strands of a hair object and a surface
    /// (`mesh`, the nearest under the tap) are both in reach; nil leaves the
    /// tap to the surface.
    ///
    /// A strand takes it when it is not behind the surface: 12 points away at
    /// most over the background, and 6 over a surface, so the skin between
    /// sparse strands can still be tapped. Dense fur leaves no such place: with
    /// `cycles`, a tap on the hair that is active already goes to what is
    /// under it, and the next one to the hair again.
    ///
    /// `hovering` looks at a few thousand strands, spread evenly, as it runs
    /// for every move of the pointer.
    func hairHitTest(ndc: SIMD2<Float>, aspect: Float, over mesh: BKObject?, hovering: Bool, cycles: Bool) -> BKObject? {
        let hairy = scene.objects.filter { $0.visible && ($0.hair?.strandCount ?? 0) > 0 }
        guard !hairy.isEmpty, pointSize.width > 0, pointSize.height > 0 else { return nil }
        let view = OverlayView(camera: camera, size: pointSize)
        let tap = SIMD2((ndc.x + 1) / 2 * Float(pointSize.width), (1 - ndc.y) / 2 * Float(pointSize.height))
        var wall = Float.infinity
        if let mesh, let hit = surfaceHit(ndc: ndc, aspect: aspect, on: mesh) {
            wall = view.distance((mesh.modelMatrix * SIMD4(hit.localPoint, 1)).xyz)
        }
        let reach: Float = wall.isFinite ? 6 : 12
        var best: (object: BKObject, hit: HairHit)?
        for obj in hairy {
            guard let hair = obj.hair else { continue }
            let hit: HairHit?
            if obj.displaysBounds {
                hit = obj.hitHairBox(at: tap, view: view, reach: reach, wall: wall)
            } else {
                hit = hair.hit(at: tap, aim: HairAim(view: view, model: obj.modelMatrix), reach: reach,
                               wall: obj.inFront && obj.mesh.indices.isEmpty ? .infinity : wall,
                               rooted: mesh != nil && (mesh === obj || mesh?.name == obj.hairInfo?.surface),
                               ribbons: hair.shape != .strand || shading == .material || shading == .rendered,
                               strands: hovering ? 8_000 : nil)
            }
            if let hit, best.map({ hit.isBetter(than: $0.hit) }) ?? true { best = (obj, hit) }
        }
        guard let found = best?.object else { return nil }
        if cycles, let mesh, mesh !== found, found.id == scene.activeID, scene.selection.contains(found.id) { return nil }
        return found
    }

    /// Lazily made, one per renderer; said once when it cannot be.
    private func hairPass(device: MTLDevice) -> HairPass? {
        let stored = objc_getAssociatedObject(self, &HairPass.association)
        if let pass = stored as? HairPass { return pass }
        guard stored == nil else { return nil }
        let pass = HairPass(device: device)
        if pass == nil { print("[Blender Local] the hair pass could not be made") }
        objc_setAssociatedObject(self, &HairPass.association, pass ?? NSNull(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return pass
    }
}

extension HairPass {
    fileprivate static var association: UInt8 = 0

    #if DEBUG
    /// `-hair-stats`: what the hair of a frame costs, printed whenever it
    /// changes.
    fileprivate static let reports = ProcessInfo.processInfo.arguments.contains("-hair-stats")

    fileprivate func report(style: Style, view: HairView) {
        guard Self.reports, cost != reported else { return }
        reported = cost
        print("[bk] hair-stats: \(style) \(Int(view.size.x))x\(Int(view.size.y)): \(cost.strands) strands, "
              + "\(cost.vertices) vertices, outline \(cost.outlineVertices)")
    }
    #endif
}

/// "60,000 of 100,000 strands" under the 3D View, while the active object has
/// more strands than this device draws. `HairInfo` is small and observed; the
/// strands themselves are not read here.
struct HairShownLabel: View {
    var scene: BKScene

    var body: some View {
        if let hair = scene.active?.hairInfo, hair.shown > 0, hair.shown < hair.strands {
            Text("\(hair.shown.formatted()) of \(hair.strands.formatted()) strands")
                .font(.system(size: 12))
                .foregroundStyle(BTheme.textDim)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
