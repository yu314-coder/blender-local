import Foundation

/// What `_blenderkit_hairdata.state` says of a Curves (hair) object: what its
/// Data tab shows.
public struct HairDataState: Decodable, Equatable, Sendable {
    public struct Attribute: Decodable, Equatable, Identifiable, Sendable {
        public let name: String, domain: String, type: String
        /// Blender's own (`position`): it cannot be removed, renamed or converted.
        public let required: Bool
        public var id: String { name }
    }
    public let data: String
    public let users: Int
    public let fake: Bool, linked: Bool
    /// Every hair data-block of the file.
    public let blocks: [String]
    public let attributes: [Attribute]
    public let active: String?
    /// The domains hair has, and Blender's data types.
    public let domains: [RenderSettings.Choice], types: [RenderSettings.Choice]
    public let surface: String?
    public let meshes: [String]
    public let uvMap: String
    public let uvMaps: [String]

    public var activeAttribute: Attribute? { attributes.first { $0.name == active } }
}

/// The controls of Object Data Properties for hair (`_blenderkit_hairdata`):
/// what the Info log shows, what runs, and the undo step by Blender's name.
public struct HairDataBpy: Equatable, Sendable {
    public let object: String, data: String
    public init(object: String, data: String) { self.object = object; self.data = data }

    static let module = "import _blenderkit_hairdata\n_blenderkit_hairdata."
    /// The Data tab's reading of `object`.
    public static func read(_ object: String) -> String {
        "import _blenderkit_hairdata, json; print(json.dumps(_blenderkit_hairdata.state(\(Bpy.quote(object)))))"
    }

    // The words of the panels and dialogs (`properties_data_curves.py`,
    // `geometry_attributes.cc`), each an operator's or a property's name.
    public static let addAttribute = "Add Attribute", removeAttribute = "Remove Attribute"
    public static let convertAttribute = "Convert Attribute", activeAttribute = "Active Attribute"
    public static let surface = "Surface", uvMap = "UV Map", name = "Name", fakeUser = "Fake User"
    public static let browse = "Browse Curves Data to be linked", singleUser = "Make Single User"
    /// Blender's Add Attribute menu before Custom...: the two hair is most often given.
    public static let offered = [(name: "radius", type: "FLOAT"), (name: "color", type: "FLOAT_COLOR")]
    /// What an attribute lies on and what it holds, by Blender's names, which
    /// `_blenderkit_hairdata` answers with: listed for the translations
    /// (scripts/l10n/extract.py reads this folder, not Python).
    public static let domains = [RenderSettings.Choice("POINT", "Point"), RenderSettings.Choice("CURVE", "Spline")]
    public static let types = [
        RenderSettings.Choice("FLOAT", "Float"), RenderSettings.Choice("INT", "Integer"),
        RenderSettings.Choice("BOOLEAN", "Boolean"), RenderSettings.Choice("FLOAT_VECTOR", "Vector"),
        RenderSettings.Choice("FLOAT_COLOR", "Color"), RenderSettings.Choice("QUATERNION", "Quaternion"),
        RenderSettings.Choice("FLOAT4X4", "4x4 Matrix"), RenderSettings.Choice("STRING", "String"),
        RenderSettings.Choice("INT8", "8-Bit Integer"), RenderSettings.Choice("INT16_2D", "2D 16-Bit Integer Vector"),
        RenderSettings.Choice("INT32_2D", "2D Integer Vector"), RenderSettings.Choice("FLOAT2", "2D Vector"),
        RenderSettings.Choice("FLOAT4", "4D Vector"), RenderSettings.Choice("BYTE_COLOR", "Byte Color"),
    ]

    private var block: String { "bpy.data.hair_curves[\(Bpy.quote(data))]" }
    private func command(_ call: String, _ guarded: String, _ arguments: String..., undo: String) -> BlenderCommand {
        BlenderCommand(call: call, body: Self.module + guarded + "(" + ([Bpy.quote(object)] + arguments).joined(separator: ", ") + ")",
                       undo: undo)
    }

    // MARK: Attributes

    public func add(_ attribute: String, domain: String = "POINT", type: String) -> BlenderCommand {
        command("bpy.ops.geometry.attribute_add(name=\(Bpy.quote(attribute)), domain='\(domain)', data_type='\(type)')",
                "attribute_add", Bpy.quote(attribute), "'\(domain)'", "'\(type)'", undo: Self.addAttribute)
    }
    public func remove(_ attribute: String) -> BlenderCommand {
        command("bpy.ops.geometry.attribute_remove()", "attribute_remove", Bpy.quote(attribute), undo: Self.removeAttribute)
    }
    public func convert(_ attribute: String, domain: String, type: String) -> BlenderCommand {
        command("bpy.ops.geometry.attribute_convert(domain='\(domain)', data_type='\(type)')",
                "attribute_convert", Bpy.quote(attribute), "'\(domain)'", "'\(type)'", undo: Self.convertAttribute)
    }
    public func activate(_ attribute: String) -> BlenderCommand {
        command("\(block).attributes.active = \(block).attributes[\(Bpy.quote(attribute))]",
                "attribute_active", Bpy.quote(attribute), undo: Self.activeAttribute)
    }
    public func rename(_ attribute: String, to wanted: String) -> BlenderCommand {
        command("\(block).attributes[\(Bpy.quote(attribute))].name = \(Bpy.quote(wanted))",
                "attribute_rename", Bpy.quote(attribute), Bpy.quote(wanted), undo: Self.name)
    }

    // MARK: Surface

    public func setSurface(_ mesh: String?) -> BlenderCommand {
        command("\(block).surface = " + (mesh.map { "bpy.data.objects[\(Bpy.quote($0))]" } ?? "None"),
                "set_surface", mesh.map(Bpy.quote) ?? "None", undo: Self.surface)
    }
    public func setUVMap(_ map: String) -> BlenderCommand {
        command("\(block).surface_uv_map = \(Bpy.quote(map))", "set_uv_map", Bpy.quote(map), undo: Self.uvMap)
    }

    // MARK: The data-block

    public func renameData(to wanted: String) -> BlenderCommand {
        command("\(block).name = \(Bpy.quote(wanted))", "rename", Bpy.quote(wanted), undo: Self.name)
    }
    public func browse(_ other: String) -> BlenderCommand {
        command("bpy.data.objects[\(Bpy.quote(object))].data = bpy.data.hair_curves[\(Bpy.quote(other))]",
                "browse", Bpy.quote(other), undo: Self.browse)
    }
    public var makeSingleUser: BlenderCommand {
        command("bpy.data.objects[\(Bpy.quote(object))].data = \(block).copy()", "single_user", undo: Self.singleUser)
    }
    public func setFakeUser(_ on: Bool) -> BlenderCommand {
        command("\(block).use_fake_user = \(on ? "True" : "False")", "fake_user", on ? "True" : "False", undo: Self.fakeUser)
    }
}

/// Render Properties ▸ Curves: how the scene draws hair.
public struct HairRenderState: Decodable, Equatable, Sendable {
    public struct Cycles: Decodable, Equatable, Sendable { public let shape: String, subdivisions: Int }
    /// `render.hair_type` and `render.hair_subdiv`: EEVEE's, Workbench's and the 3D View's.
    public let shape: String, subdivision: Int
    /// `scene.cycles_curves`; nil without the Cycles add-on.
    public let cycles: Cycles?

    public static let read =
        "import _blenderkit_hairdata, json; print(json.dumps(_blenderkit_hairdata.render_state()))"
    public static let shapes = [RenderSettings.Choice("STRAND", "Strand"), RenderSettings.Choice("STRIP", "Strip"),
                                RenderSettings.Choice("CYLINDER", "Cylinder")]
    public static let cyclesShapes = [RenderSettings.Choice("RIBBONS", "Rounded Ribbons"),
                                      RenderSettings.Choice("THICK", "3D Curves"),
                                      RenderSettings.Choice("THICK_LINEAR", "Linear 3D Curves")]
    /// The undo steps, by the properties' names.
    public static let shapeUndo = "Curves Shape Type", subdivisionUndo = "Additional Subdivision"
    public static let cyclesShapeUndo = "Shape", cyclesSubdivisionUndo = "Subdivisions"
}
