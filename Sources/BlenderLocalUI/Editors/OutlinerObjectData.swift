import SwiftUI

/// What Blender's Outliner nests under a camera or a light: its data-block,
/// with the icon Blender gives that data (`tree_element_get_icon_from_id` in
/// `outliner_draw.cc`). An empty has no data, so nothing.
///
/// It stands where a mesh object's mesh, modifier and material rows go — none
/// of which a camera or a light has.
struct OutlinerObjectData: View {
    var object: BKObject

    var body: some View {
        if let display = object.overlayDisplay, let name = display.dataName {
            HStack(spacing: 5) {
                Image(systemName: display.outlinerDataIcon)
                    .font(.system(size: 10)).foregroundStyle(BTheme.textDim)
                Text(verbatim: name)
                    .font(BTheme.Font.ui(11))
                    .foregroundStyle(BTheme.text)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.leading, 2 * 16 + 12)
            .frame(height: 20)
        }
    }
}

/// What the Outliner nests under an object made of strands rather than of
/// faces, hair or a drawing: its data-block, what that holds in the words of
/// Blender's status bar, and the materials of its slots.
struct OutlinerStrandData {
    let icon: String, name: String, counts: String
    let materials: [String]

    /// Nil for every other object, whose data is its mesh.
    init?(_ object: BKObject) {
        if object.isHairCurves, let hair = object.hairInfo {
            name = hair.data.isEmpty ? object.name : hair.data
            counts = "\(hair.strands) curves, \(hair.points) points"
            materials = object.materialLooks.compactMap(\.material)
        } else if let drawing = object.greasePencilInfo {
            name = object.name
            counts = "\(drawing.layers.count) layers, \(drawing.strokeCount) strokes, \(drawing.pointCount) points"
            materials = drawing.materials.compactMap { $0?.name }
        } else {
            return nil
        }
        icon = object.outlinerIcon
    }
}
