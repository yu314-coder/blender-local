import Foundation

/// Blender's viewport shading modes. Wireframe, Solid and Material Preview
/// are the app's own renderer; Rendered is Blender's picture of the view,
/// drawn by the scene's render engine (RenderedPass.swift).
enum ViewportShading: String, CaseIterable, Identifiable {
    case wireframe, solid, material, rendered

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .wireframe: return "circle.dotted"
        case .solid:     return "circle.fill"
        case .material:  return "circle.lefthalf.filled"
        case .rendered:  return "sun.max.fill"
        }
    }

    var label: String {
        switch self {
        case .wireframe: return "Wireframe"
        case .solid:     return "Solid"
        case .material:  return "Material Preview"
        case .rendered:  return "Rendered"
        }
    }

    var isImplemented: Bool { true }
}
