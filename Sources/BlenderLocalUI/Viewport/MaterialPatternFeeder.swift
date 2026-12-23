import SwiftUI

/// Keeps Material Preview's patterns (`MaterialVolumes`) in step with the
/// scene: while the 3D View shows Material Preview, each material whose look
/// names a pattern the store lacks has it worked out by Blender, and the
/// patterns nothing names are let go. Out of Material Preview none is kept.
struct MaterialPatternFeeder: View {
    let scene: BKScene
    let session: BpySession
    let bridge: BpyBridge?
    /// Whether the 3D View is in Material Preview.
    let on: Bool
    /// Which 3D View this is: two can be alive at once (Layout's and
    /// Scripting's), and the patterns go only when neither wants them.
    var view = "layout"

    @MainActor private static var wanting = Set<String>()

    private struct Key: Equatable {
        var revision: Int
        var running: Bool
        var on: Bool
    }

    var body: some View {
        KeyedRefresh(key: { Key(revision: session.backendRevision, running: session.isRunning, on: on) },
                     refresh: feed)
            .onDisappear {
                Self.wanting.remove(view)
                if Self.wanting.isEmpty { MaterialVolumes.keepOnly([]); WorldEnvironment.set(path: nil, strength: 1) }
            }
    }

    /// The World's Environment Texture, when it has one, lights Material
    /// Preview in place of the studio lights.
    private func feedEnvironment(_ bridge: BpyBridge) {
        struct State: Decodable { var path: String?; var strength: Double? }
        let text = bridge.capture("import _blenderkit_library\nprint(_blenderkit_library.environment_state())")
        let state = LibraryFiles.decode(State?.self, from: text) ?? nil
        WorldEnvironment.set(path: state?.path, strength: Float(state?.strength ?? 1))
    }

    private func feed() {
        if on { Self.wanting.insert(view) } else { Self.wanting.remove(view) }
        guard on else {
            if Self.wanting.isEmpty { MaterialVolumes.keepOnly([]); WorldEnvironment.set(path: nil, strength: 1) }
            return
        }
        guard let bridge, session.usesRealBlender, !session.isRunning else { return }
        feedEnvironment(bridge)
        let wanted = MaterialVolumes.wanted(in: scene.objects)
        MaterialVolumes.keepOnly(wanted.named)
        guard !wanted.missing.isEmpty else { return }
        _ = bridge.capture(MaterialVolumes.push(wanted.missing))
    }
}
