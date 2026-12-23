import Foundation
import Metal
import simd
#if canImport(UIKit)
import UIKit
#endif

/// What the terminal's `viewport` command prints: everything about the 3D
/// Viewport that helps someone else see why it draws what it draws, as text
/// to copy.
///
/// Each viewport on screen leaves its state here as it updates
/// (`MetalViewportView`); the scene the viewport draws from and Blender's own
/// account of it (`_blenderkit_debug.viewport`) are added when the command
/// runs. Main thread only.
public enum ViewportDebug {

    public struct ViewState {
        public var label: String
        public var lines: [String]
        public var seen = Date()
        /// The same lines read again while the view is alive: its size is
        /// not known at its first update.
        public var live: (() -> [String]?)?
        public init(label: String, lines: [String], live: (() -> [String]?)? = nil) {
            self.label = label
            self.lines = lines
            self.live = live
        }
    }

    nonisolated(unsafe) private static var views: [ObjectIdentifier: ViewState] = [:]

    /// A viewport's state, as of its last update.
    public static func record(_ view: AnyObject, _ state: ViewState) {
        views[ObjectIdentifier(view)] = state
        // A view that went away keeps its last state for the report (the
        // Layout tab's, read from the Scripting tab's terminal), not for ever.
        if views.count > 8, let oldest = views.min(by: { $0.value.seen < $1.value.seen }) {
            views[oldest.key] = nil
        }
    }

    public static func number(_ value: Float) -> String { String(format: "%.4g", value) }
    public static func vector(_ v: SIMD3<Float>) -> String {
        "(\(number(v.x)), \(number(v.y)), \(number(v.z)))"
    }

    private static var machine: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }

    /// The whole report. `blender` is what Blender said of the same scene.
    public static func report(scene: BKScene, blender: String?) -> [String] {
        var out: [String] = []
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let process = ProcessInfo.processInfo
        out.append("===== Blender Local viewport report =====")
        #if canImport(UIKit)
        out.append("app \(version) | \(machine) | \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
        let screen = UIScreen.main
        out.append("screen \(Int(screen.bounds.width))x\(Int(screen.bounds.height)) pt @\(number(Float(screen.scale)))x | \(screen.maximumFramesPerSecond) Hz")
        #endif
        let gpu = MTLCreateSystemDefaultDevice()
        out.append("gpu \(gpu?.name ?? "none") | memory in use \(MemoryFootprint.now().map { "\($0.current / 1_048_576) MB" } ?? "?") of \(process.physicalMemory / 1_073_741_824) GB | thermal \(process.thermalState.rawValue) | low power \(process.isLowPowerModeEnabled)")

        out.append("")
        out.append("--- views (newest first) ---")
        let now = Date()
        for state in views.values.sorted(by: { $0.seen > $1.seen }) {
            out.append("[\(state.label)] updated \(String(format: "%.1f", now.timeIntervalSince(state.seen))) s ago")
            let live = state.live?()
            if live == nil { out.append("  (no longer on screen: as it last was)") }
            out += (live ?? state.lines).map { "  " + $0 }
        }
        if views.isEmpty { out.append("no viewport has drawn yet") }

        out.append("")
        out.append("--- what the viewport draws from (the app's copy of the scene) ---")
        out.append("mode \(scene.mode) | \(scene.objects.count) objects | \(scene.selection.count) selected | active \(scene.active?.name ?? "none")")
        for object in scene.objects.prefix(40) {
            let mesh = object.mesh
            var flags: [String] = []
            if !object.visible { flags.append("not drawn") }
            if object.hiddenInViewLayer { flags.append("hidden") }
            if object.disabledInViewports { flags.append("disabled in viewports") }
            if scene.selection.contains(object.id) { flags.append("selected") }
            out.append("\(object.name) [\(object.blenderType)]\(flags.isEmpty ? "" : " " + flags.joined(separator: ", "))")
            out.append("  loc \(vector(object.location)) rot \(vector(object.rotation)) scale \(vector(object.scale))")
            out.append("  drawn mesh: \(mesh.vertices.count) vertices, \(mesh.indices.count / 3) triangles, \(mesh.edges.count / 2) edges | shading by \(mesh.shadingDomain) (\(mesh.shadingNormals.count / 3) normals, fits \(mesh.shadingFits)) | uvs \(mesh.hasUVs) | modifiers \(object.modifiers.count)")
            if let first = mesh.vertices.first {
                var low = first.position, high = first.position
                var badNormals = 0
                for v in mesh.vertices {
                    low = simd_min(low, v.position)
                    high = simd_max(high, v.position)
                    let length = simd_length(v.normal)
                    if !(length > 0.9 && length < 1.1) { badNormals += 1 }
                }
                out.append("  bounds \(vector(low)) to \(vector(high)) | vertex normals off unit length: \(badNormals)")
            }
        }
        if scene.objects.count > 40 { out.append("... and \(scene.objects.count - 40) more objects") }

        out.append("")
        out.append("--- Blender's account ---")
        out += (blender ?? "Blender did not answer.").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        out.append("===== end of report =====")
        return out
    }
}
