import SwiftUI

/// Blender's Bone Collections panel in the armature's Data tab
/// (`DATA_PT_bone_collections`, 5.2.1): the list with each collection's
/// visibility and solo, add / remove / move beside it, and Assign, Remove,
/// Select and Deselect under it. Every control is Blender's operator or
/// property on the armature's active collection (`_blenderkit_bones.collection`).
struct BoneCollectionsPanel: View {
    var session: BpySession
    var bridge: BpyBridge?
    var object: BKObject
    var armature: ArmatureSettings

    @State private var renaming: String?
    @State private var draft = ""

    private var active: String { armature.activeCollection }

    var body: some View {
        BPanel("Bone Collections") {
            VStack(alignment: .leading, spacing: 4) {
                if armature.collections.isEmpty {
                    Text("No bone collections")
                        .font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
                        .padding(.horizontal, 10)
                }
                ForEach(armature.collections) { row($0) }
                HStack(spacing: 4) {
                    button("plus", "Add Bone Collection") { run("add", undo: "Add Bone Collection") }
                    button("minus", "Remove Bone Collection", enabled: !active.isEmpty) {
                        run("remove", undo: "Remove Bone Collection")
                    }
                    button("chevron.up", "Move Up", enabled: !active.isEmpty) { run("up", undo: "Move Bone Collection") }
                    button("chevron.down", "Move Down", enabled: !active.isEmpty) {
                        run("down", undo: "Move Bone Collection")
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                HStack(spacing: 4) {
                    wide("Assign") { run("assign", undo: "Add Selected Bones to Collection") }
                    wide("Remove") { run("unassign", undo: "Remove Selected from Bone Collection") }
                }
                .padding(.horizontal, 10)
                HStack(spacing: 4) {
                    wide("Select") { run("select", undo: "Select Bones of Bone Collection") }
                    wide("Deselect") { run("deselect", undo: "Deselect Bone Collection") }
                }
                .padding(.horizontal, 10)
            }
            .disabled(session.isRunning || bridge == nil)
        }
    }

    private func row(_ group: BoneCollection) -> some View {
        HStack(spacing: 6) {
            // Blender's dot: the active bone is in this collection.
            Image(systemName: group.holdsActiveBone ? "circle.fill" : "circle")
                .font(.system(size: 6)).foregroundStyle(BTheme.textDim).frame(width: 10)
            if renaming == group.name {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text)
                    .autocorrectionDisabled()
                    .onSubmit {
                        let wanted = draft.trimmingCharacters(in: .whitespaces)
                        if !wanted.isEmpty, wanted != group.name {
                            run("rename", group: group.name, value: Bpy.quote(wanted), undo: "Name")
                        }
                        renaming = nil
                    }
            } else {
                Text(verbatim: group.name).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text).lineLimit(1)
            }
            Spacer()
            toggle(group.solo ? "star.fill" : "star", "Solo", on: group.solo) {
                run("solo", group: group.name, value: group.solo ? "False" : "True", undo: "Solo")
            }
            toggle(group.visible ? "eye" : "eye.slash", "Visible", on: group.visible) {
                run("visible", group: group.name, value: group.visible ? "False" : "True", undo: "Visible")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: BTheme.Metric.rowHeight)
        .background(group.name == active ? BTheme.select.opacity(0.55) : BTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { draft = group.name; renaming = group.name }
        .onTapGesture { if group.name != active { run("active", group: group.name, undo: nil) } }
        .padding(.horizontal, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.name)
    }

    private func toggle(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12))
                .foregroundStyle(on ? BTheme.text : BTheme.textDim)
                .frame(width: 30, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func button(_ icon: String, _ label: String, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(BTheme.text)
                .frame(width: 38, height: 30)
                .background(BTheme.widget)
                .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }

    private func wide(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(BTheme.widget)
                .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        }
        .buttonStyle(.plain)
        .disabled(active.isEmpty)
        .opacity(active.isEmpty ? 0.4 : 1)
    }

    private func run(_ action: String, group: String = "", value: String = "None", undo: String?) {
        let python = PointsBpy.boneCollection(action, group: group, value: value, object: object.name)
        if let undo { bridge?.run(python, undo: undo) } else { bridge?.select(python) }
    }
}
