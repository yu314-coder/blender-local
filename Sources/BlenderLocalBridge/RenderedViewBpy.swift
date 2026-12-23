import Foundation

/// Blender's picture of the 3D View in Rendered shading
/// (`_blenderkit_rendered`): where its bytes are, and its size in pixels.
public struct RenderedPicture {
    /// RGBA, 8 bits each, the bottom row first, in display colours. Blender's
    /// own memory: good until the next `renderedFrame` or `renderedStop`.
    public let bytes: UnsafeRawPointer
    public let width: Int
    public let height: Int
    /// `scene.render.engine` that drew it.
    public let engine: String
}

/// What `renderedFrame` came back with.
public enum RenderedAnswer {
    case picture(RenderedPicture)
    /// Blender could not draw it, and says why in a sentence.
    case refused(String)
    /// Blender is busy (a script, a render): ask again later.
    case busy
}

extension BpyBridge {
    /// Has Blender draw the app's 3D View `view` as `camera` sees it,
    /// `width` × `height` pixels, with the scene's render engine.
    public func renderedFrame(view: Int, camera: SculptCamera, width: Int, height: Int) -> RenderedAnswer {
        guard usesRealBlender else { return .refused("Rendered shading needs Blender.") }
        guard let said = capture("import _blenderkit_rendered as _r\n"
                                 + "_r.frame(\(camera.python), \(width), \(height), \(view))")
        else { return .busy }
        let line = said.split(separator: "\n").last.map(String.init) ?? ""
        if line.hasPrefix("NO ") { return .refused(Self.renderedRefusal(String(line.dropFirst(3)))) }
        let parts = line.split(separator: " ")
        guard parts.count >= 5, parts[0] == "OK", let address = UInt(parts[1]),
              let w = Int(parts[2]), let h = Int(parts[3]),
              let bytes = UnsafeRawPointer(bitPattern: address), w > 0, h > 0
        else { return .refused("Blender did not answer with a picture.") }
        return .picture(RenderedPicture(bytes: bytes, width: w, height: h, engine: String(parts[4])))
    }

    /// The app's view `view` left Rendered shading: Blender frees its picture.
    public func renderedStop(view: Int) {
        guard usesRealBlender else { return }
        _ = capture("import _blenderkit_rendered as _r\n_r.stop(\(view))")
    }

    /// The sentence for what `_blenderkit_rendered.frame` refused with. The
    /// sentences are here and not in the Python so that they are in the
    /// app's language tables (l10n/computed.json).
    static func renderedRefusal(_ code: String) -> String {
        let parts = code.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "memory":
            let sizes = rest.split(separator: " ").map(String.init)
            guard sizes.count == 2 else { return rest }
            return "Rendered shading needs about \(sizes[0]) GB of free memory for this scene, and "
                + "\(sizes[1]) GB is left. Material Preview shows the materials with less."
        case "one-view":
            return "\(rest) renders one 3D View at a time in this app. This view shows Solid shading."
        case "lens":
            return "The view is too wide or too narrow for Blender's 3D View to match "
                + "(it would need a \(rest) mm lens)."
        default:
            return rest
        }
    }

    /// Changes whenever Blender's scene may have: the picture is drawn again.
    public var renderedRevision: String { historyMarkForRendered }
}
