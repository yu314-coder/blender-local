import SwiftUI
import UIKit

/// ? ▸ How Do I…: short steps for common tasks, found by searching. The tour
/// (HelpTour.swift) says what each part of the screen is; this says how to
/// get something done (GitHub issue 17 asked for it, question by question).
///
/// A menu path in a step is written `{Mesh ▸ Merge ▸ At Last}`. Each of its
/// names is looked up on its own, as the menu itself looks its label up, so
/// the guide says what the screen says in every language; a translation keeps
/// the English inside the braces.
struct HowToTopic: Identifiable {
    var id: String { title }
    var icon: String
    var title: String
    var steps: [String]
    /// Blender's words for it, which a search finds as well.
    var also: [String] = []
}

struct HowToSection: Identifiable {
    var id: String { title }
    var title: String
    var topics: [HowToTopic]
}

enum GuideText {
    /// The pieces of a guide's text in the interface language: what is said,
    /// and the names in braces, which `isName` marks.
    static func pieces(_ english: String) -> [(text: String, isName: Bool)] {
        var out: [(String, Bool)] = []
        var rest = Substring(Translation.iface(english))
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if open > rest.startIndex { out.append((String(rest[..<open]), false)) }
            let path = rest[rest.index(after: open)..<close].components(separatedBy: " ▸ ")
            out.append((path.map { Translation.iface($0) }.joined(separator: " ▸ "), true))
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty { out.append((String(rest), false)) }
        return out
    }

    static func plain(_ english: String) -> String { pieces(english).map(\.text).joined() }

    /// The names in semibold, as they are to be looked for on the screen.
    static func styled(_ english: String) -> AttributedString {
        pieces(english).reduce(into: AttributedString()) { all, piece in
            var part = AttributedString(piece.text)
            if piece.isName { part.inlinePresentationIntent = .stronglyEmphasized }
            all += part
        }
    }
}

enum HowTo {
    static let sections: [HowToSection] = [
        HowToSection(title: "First steps", topics: [
            HowToTopic(icon: "rotate.3d", title: "Look around the scene", steps: [
                "Drag with one finger to rotate the view, drag with two to move it, and pinch to zoom.",
                "If a tool is using the drag, drag the Rotate View button at the right of the view instead.",
                "Lost your object? Tap {Frame All} under the axis gizmo.",
            ], also: ["Navigation", "Zoom", "Rotate View"]),
            HowToTopic(icon: "plus", title: "Add, copy or delete an object", steps: [
                "Tap {Add} and choose a shape, a light or a camera. It appears at the 3D cursor.",
                "To copy an object, select it and choose {Object ▸ Duplicate Objects}.",
                "To delete it, choose {Object ▸ Delete}.",
            ], also: ["Duplicate", "Remove"]),
            HowToTopic(icon: "checklist", title: "Select several things", steps: [
                "Turn on the Shift key on the screen, then tap each thing. Turn it off when you are done.",
                "Or hold the first tool button, pick {Select Box} and drag over them.",
            ], also: ["Select All", "Box"]),
            HowToTopic(icon: "link", title: "Attach an object to another, or to the camera", steps: [
                "In {Object Mode}, tap the object, turn Shift on and tap the camera, or the object to follow, last.",
                "Choose {Object ▸ Parent ▸ Object}. It now moves along with the last one you tapped.",
                "To detach it, select it and choose {Object ▸ Parent ▸ Clear and Keep Transformation}.",
            ], also: ["Parent", "Child", "Follow", "Group"]),
            HowToTopic(icon: "ruler", title: "Set an exact size or position", steps: [
                "Select the object and open {Properties ▸ Object}.",
                "Tap a number under {Transform} and type the new one.",
                "The unit, such as millimeters, is in {Properties ▸ Scene ▸ Units}.",
            ], also: ["Scale", "Rotation", "Location", "Dimensions"]),
            HowToTopic(icon: "arrow.uturn.backward", title: "Go back after a mistake", steps: [
                "Tap the view with two fingers to undo, or with three to redo.",
                "To go back many steps at once, choose one in {Edit ▸ Undo History}.",
            ], also: ["Redo"]),
            HowToTopic(icon: "gearshape", title: "Change the theme or the language", steps: [
                "Tap the gear at the top right, or {Preferences…} in the ? menu on an iPhone.",
                "{Themes ▸ Presets} has {Blender Dark} and {Blender Light}. The language is under {Translation ▸ Language}.",
            ], also: ["Theme", "Light mode", "Dark mode"]),
        ]),
        HowToSection(title: "Modeling and sculpting", topics: [
            HowToTopic(icon: "cube", title: "Change the shape of an object", steps: [
                "Select it, open the mode menu at the left of the header and pick {Edit Mode}.",
                "Choose vertices, edges or faces in the header, then tap the ones to change.",
                "Use Move, Extrude or another tool from the toolbar. Pick {Object Mode} when you are done.",
            ], also: ["Inset Faces", "Loop Cut"]),
            HowToTopic(icon: "arrow.left.and.right", title: "Work on both sides at once", steps: [
                "In Edit Mode, Sculpt Mode and the paint modes, tap X, Y or Z in the header. What you do on one side happens on the other.",
                "For a whole object, use {Properties ▸ Modifiers ▸ Add Modifier ▸ Generate ▸ Mirror} and model one half.",
            ], also: ["Symmetry", "Symmetrize"]),
            HowToTopic(icon: "arrow.triangle.merge", title: "Merge two corners into one", steps: [
                "In Edit Mode, tap corner A, turn Shift on and tap corner B.",
                "{Mesh ▸ Merge ▸ At Last} moves A to B, {At First} moves B to A, and {At Center} meets in the middle.",
            ], also: ["Snap", "Vertex"]),
            HowToTopic(icon: "circle.dashed", title: "Select a whole loop of edges", steps: [
                "In Edit Mode, choose edges in the header and tap one edge.",
                "Choose {Select ▸ Select Loops ▸ Edge Loops}.",
            ], also: ["Loop Select"]),
            HowToTopic(icon: "wrench.and.screwdriver", title: "Round edges or smooth a shape", steps: [
                "Open {Properties ▸ Modifiers ▸ Add Modifier ▸ Generate} and pick {Bevel} for round edges, or {Subdivision Surface} for a smooth shape.",
                "Change its numbers at any time: a modifier never changes the mesh itself.",
                "The {Show in Edit Mode} switch on the modifier shows its result while you edit.",
            ], also: ["Modifier", "Shade Smooth"]),
            HowToTopic(icon: "paintbrush.pointed", title: "Sculpt with brushes", steps: [
                "Select a mesh, open the mode menu and pick {Sculpt Mode}.",
                "Pick a brush and drag on the mesh. A drag that starts off the mesh rotates the view.",
                "If the surface looks blocky, use {Remesh} in the header with a smaller {Voxel Size}.",
            ], also: ["Dyntopo", "Brush"]),
            HowToTopic(icon: "comb", title: "Give something fur or hair", steps: [
                "The mesh needs a UV map. Shapes from {Add ▸ Mesh} have one. For any other, select all of it in {Edit Mode} and choose {UV ▸ Smart UV Project}.",
                "In {Object Mode}, select the mesh and choose {Object ▸ Quick Effects ▸ Quick Fur}. The panel that opens sets {Density}, {Length} and {Hair Radius}.",
                "The hair is an object of its own. Its color is {Base Color} in {Properties ▸ Material}.",
                "To change it later, open {Properties ▸ Modifiers}. {Interpolate Hair Curves} has the {Density}, and {Trim Hair Curves}, from {Add Modifier ▸ Hair ▸ Deformation}, sets the {Length}.",
                "For a beard, or hair in one place only, choose {Add ▸ Curve ▸ Empty Hair} and plant it with the brushes of Sculpt Mode.",
            ], also: ["Quick Fur", "Grass", "Beard", "Eyebrows", "Fuzz", "Wool", "Carpet", "Strands"]),
            HowToTopic(icon: "scissors", title: "Comb and cut hair", steps: [
                "Select the hair, not the mesh under it. Open the mode menu and pick {Sculpt Mode}.",
                "Pick {Comb} from the brushes at the bottom of the view and drag over the hair. {Smooth} straightens it and {Puff} makes it stand up.",
                "To cut it, pick {Grow/Shrink}, tap − in the header and drag. With + the same brush makes it longer.",
                "{Density} fills in thin places, {Add} plants single hairs and {Delete} takes hair away.",
            ], also: ["Hair", "Fur", "Trim", "Shave", "Haircut", "Grooming"]),
            HowToTopic(icon: "scribble.variable", title: "Make curls, braids or clumps", steps: [
                "Select the hair and open {Properties ▸ Modifiers ▸ Add Modifier ▸ Hair ▸ Guides}.",
                "Pick {Curl Hair Curves}, {Braid Hair Curves} or {Clump Hair Curves}. {Frizz Hair Curves}, under {Deformation}, makes hair untidy.",
                "On short fur, turn off {Existing Guide Map}: {Guide Distance} then sets how far apart the curls or clumps are. A smaller {Radius} and a higher {Frequency} make finer curls.",
            ], also: ["Curly hair", "Wavy hair", "Dreadlocks", "Frizz", "Fur"]),
        ]),
        HowToSection(title: "Color and light", topics: [
            HowToTopic(icon: "paintpalette", title: "Give an object a color", steps: [
                "Select it, open {Properties ▸ Material} and tap {New}.",
                "Tap {Base Color} and choose the color.",
                "To see it, tap the … button and pick {Viewport Shading ▸ Material Preview}.",
            ], also: ["Roughness", "Metallic"]),
            HowToTopic(icon: "circle.lefthalf.filled", title: "Make something see-through", steps: [
                "Select it and lower {Alpha} in {Properties ▸ Material}.",
                "In the same tab, open {Settings} and set {Render Method} to {Blended}.",
                "To see it, tap the … button and pick {Viewport Shading ▸ Rendered}.",
            ], also: ["Transparent", "Transparency", "Opacity", "Blend Mode", "Glass"]),
            HowToTopic(icon: "photo", title: "Put pictures on an object", steps: [
                "With a set of texture images, select the object and use {File ▸ Import ▸ PBR Textures as Material}.",
                "For a picture to model from, use {Add ▸ Image ▸ Reference...}. {Mesh Plane...} makes a flat object with the picture on it. Its picture shows in {Viewport Shading ▸ Material Preview} and {Rendered}.",
                "With one picture, open the {Shading} tab, add an {Image Texture} node, open the picture in it and connect its Color to {Base Color}.",
            ], also: ["Texture", "UV Editing"]),
            HowToTopic(icon: "lightbulb", title: "Light the scene", steps: [
                "Choose {Add ▸ Light} and move the light like any object. Its power is in {Properties ▸ Data}.",
                "To light everything with a picture, use {Properties ▸ World}: {Environment Texture}, then {Open}.",
            ], also: ["Shadow", "HDRI", "Sun"]),
            HowToTopic(icon: "square.on.square.dashed", title: "Bake a texture", steps: [
                "The object needs a material and a UV map. In {Properties ▸ Render}, set {Render Engine} to Cycles.",
                "Open the {Bake} panel, choose what to bake and tap {New Image}.",
                "Tap {Bake}. The picture is saved inside the .blend file.",
            ], also: ["Normal", "Ambient Occlusion"]),
        ]),
        HowToSection(title: "Movement", topics: [
            HowToTopic(icon: "play.rectangle", title: "Animate an object", steps: [
                "Go to frame 1 in the Timeline, place the object and tap the key button, {Insert Keyframe}.",
                "Go to a later frame, move the object and tap the key button again.",
                "Tap Play. The {Animation} tab has the editors for changing the keys.",
            ], also: ["Keyframe", "Timeline"]),
            HowToTopic(icon: "figure.walk", title: "Give a character bones and pose it", steps: [
                "Choose {Add ▸ Armature}. In its Edit Mode, extrude the bones to fit the character.",
                "In Object Mode, tap the character, turn Shift on and tap the armature last. Choose {Object ▸ Parent ▸ Armature Deform With Automatic Weights}.",
                "Select the armature, pick {Pose Mode} in the mode menu, and rotate or move its bones.",
                "To copy painted weights to the other side, use {Weights ▸ Mirror} in Weight Paint.",
            ], also: ["Rigging", "Weight Paint", "Bone"]),
            HowToTopic(icon: "wind", title: "Make cloth fall, or things collide", steps: [
                "Select the object, open {Properties ▸ Physics} and tap {Cloth}, {Soft Body} or {Rigid Body}.",
                "Give what it lands on {Collision}, or for rigid bodies {Rigid Body} with its type set to {Passive}.",
                "Play the animation from its first frame.",
            ], also: ["Simulation", "Fluid", "Smoke"]),
            HowToTopic(icon: "point.3.connected.trianglepath.dotted", title: "Build a shape with nodes", steps: [
                "Select a mesh, open the {Geometry Nodes} tab and tap {New}.",
                "Add nodes with {Add}, then drag from one node's dot to another's to connect them.",
            ], also: ["Node Editor", "Scatter"]),
        ]),
        HowToSection(title: "Render and files", topics: [
            HowToTopic(icon: "camera", title: "Render a picture", steps: [
                "Turn the view to what you want to see. Tap the … button and pick {Align Active Camera to View}.",
                "Choose {Render ▸ Render Image}, then tap {Render Image} in the sheet.",
                "Share it from the sheet, or find it later in the Files app, in Blender Local's Renders folder.",
            ], also: ["Camera", "EEVEE", "Cycles", "Animation"]),
            HowToTopic(icon: "doc", title: "Save and find my files", steps: [
                "Use {File ▸ Save As…} and give the file a name.",
                "Your .blend files are in the Files app under Blender Local, and in {File ▸ Open Recent}.",
            ], also: ["Open"]),
            HowToTopic(icon: "square.and.arrow.up", title: "Bring in or send out a model", steps: [
                "{File ▸ Import} opens glTF, FBX, OBJ, USD, STL and more.",
                "{File ▸ Export} writes the same kinds. To export part of the scene, select it first and choose the selection in the export sheet.",
            ], also: ["VRM", "Append", "Link"]),
        ]),
    ]

    static func matching(_ search: String) -> [HowToSection] {
        let words = search.split(separator: " ")
        guard !words.isEmpty else { return sections }
        return sections.compactMap { section in
            let topics = section.topics.filter { topic in
                // In the interface language and in English, as most of the
                // tutorials a person comes from are.
                let english = [topic.title] + topic.steps + topic.also
                let text = (english + english.map(GuideText.plain)).joined(separator: " ")
                return words.allSatisfy { text.localizedStandardContains($0) }
            }
            return topics.isEmpty ? nil : HowToSection(title: section.title, topics: topics)
        }
    }
}

struct HowToSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var open: Set<String> = []

    var body: some View {
        let found = HowTo.matching(search)
        NavigationStack {
            ScrollViewReader { scroll in
            List {
                ForEach(found) { section in
                    Section {
                        ForEach(section.topics) { topicRow($0) }
                    } header: {
                        Text(section.title)
                    }
                }
                Section {
                    Button { UIApplication.shared.open(Feedback.discord) } label: {
                        Label("Join the Discord Server", systemImage: "bubble.left.and.bubble.right")
                    }
                } header: {
                    Text("Still stuck?")
                } footer: {
                    Text("Ask there how to do something, and see what others make.")
                }
            }
            #if DEBUG
            .onAppear {
                let topics = HowTo.sections.flatMap(\.topics)
                guard let i = Self.requested.flatMap(Int.init), topics.indices.contains(i) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { scroll.scrollTo(topics[i].id, anchor: .top) }
            }
            #endif
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search"))
            .navigationTitle(Translation.iface("How Do I…"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if DEBUG
        // `-how-to <topic>`: that topic open, counted from 0; or `all`.
        .onAppear {
            guard let arg = Self.requested else { return }
            let titles = HowTo.sections.flatMap(\.topics).map(\.title)
            if let i = Int(arg), titles.indices.contains(i) { open = [titles[i]] }
            if arg == "all" { open = Set(titles) }
            // `-how-to find:<words>`: those words in the search.
            if arg.hasPrefix("find:") { search = String(arg.dropFirst(5)) }
        }
        #endif
    }

    #if DEBUG
    static var requested: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-how-to"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    #endif

    private func topicRow(_ topic: HowToTopic) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { open.contains(topic.id) },
            set: { if $0 { open.insert(topic.id) } else { open.remove(topic.id) } })) {
            ForEach(Array(topic.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "\(i + 1)")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(BTheme.textDim)
                        .frame(minWidth: 14)
                    Text(GuideText.styled(step))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        } label: {
            Label(topic.title, systemImage: topic.icon)
        }
    }
}
