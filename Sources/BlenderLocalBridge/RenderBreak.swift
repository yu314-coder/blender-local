import Foundation
#if os(iOS)
import BackgroundTasks
#endif

/// Stopping a render that is under way.
///
/// Blender stops a render when its `G.is_break` is set: Escape sets it in the
/// desktop app, and every engine asks for it as it goes (Cycles between
/// samples, Eevee between samples, the animation loop between frames). The
/// Python a render runs through is inside that one call until it ends, so the
/// flag is set from here, in Blender's own memory: `blender::G` is a symbol
/// the bpy library exports, and `is_break` sits after two pointers, three
/// 1024-byte paths and a list (BKE_global.hh, 5.2/5.3). `background`, the
/// byte after it, is 1 in a bpy module: it is read first, and a build where
/// it is not 1 there has another layout and is left alone.
public enum RenderBreak {
    private static let offset = 8 + 8 + 3 * 1024 + 16

    private static func flag() -> UnsafeMutablePointer<UInt8>? {
        guard let global = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_ZN7blender1GE") else { return nil }
        let bytes = global.assumingMemoryBound(to: UInt8.self) + offset
        guard bytes[1] == 1, bytes[0] <= 1 else { return nil }
        return bytes
    }

    /// Whether a render can be stopped in this build.
    public static var available: Bool { flag() != nil }

    /// Asks the render under way to stop. Worth repeating until it has: the
    /// render operator clears the flag as it starts.
    public static func request() { flag()?.pointee = 1 }

    /// After the render: other long work in Blender reads the same flag.
    public static func clear() { flag()?.pointee = 0 }
}

#if os(iOS)
/// A render that goes on when the app is left.
///
/// iPadOS 26's continued processing: work its owner started keeps running
/// with the app in the background, shown by the system with its progress and
/// a stop of its own. A render on the GPU needs the system's leave to use the
/// GPU there, which an iPad gives and an iPhone does not; without it the
/// request is made for the CPU alone, and a GPU render waits for the app to
/// come back, as before. On an older system nothing is asked for.
@MainActor
public final class RenderInBackground {
    public static let shared = RenderInBackground()

    private var identifier: String { (Bundle.main.bundleIdentifier ?? "euleryu.blenderkit") + ".render" }
    private var registered = false
    private var wanted = false
    private var onStop: (() -> Void)?
    private var title = ""
    private var fraction = 0.0
    private var held: AnyObject?
    /// What the last request came to, for the `viewport` report and the log.
    public private(set) var state = "not asked"

    public func begin(title: String, onStop: @escaping () -> Void) {
        guard #available(iOS 26.0, *) else { state = "needs iPadOS 26"; return }
        self.title = title
        self.onStop = onStop
        fraction = 0
        wanted = true
        if !registered {
            registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated { RenderInBackground.shared.started(task) }
            }
            guard registered else { state = "identifier not permitted"; return }
        }
        submit(gpu: BGTaskScheduler.supportedResources.contains(.gpu))
    }

    @available(iOS 26.0, *)
    private func submit(gpu: Bool) {
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: "Starting")
        request.strategy = .queue
        if gpu { request.requiredResources = .gpu }
        do {
            try BGTaskScheduler.shared.submit(request)
            state = gpu ? "asked, with the GPU" : "asked, CPU only"
        } catch {
            if gpu { submit(gpu: false) } else { state = "refused: \(error.localizedDescription)" }
        }
        print("[bk-render] background: \(state)"); fflush(stdout)
    }

    private func started(_ task: BGTask) {
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        guard wanted else { task.setTaskCompleted(success: true); return }
        held = task
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(fraction * 1000)
        task.expirationHandler = {
            // The system's stop, or its owner's from the system's own card.
            DispatchQueue.main.async { RenderInBackground.shared.onStop?() }
        }
        state += ", running"
    }

    /// How far along the render is, 0 to 1, and what it is doing.
    public func update(fraction: Double?, text: String) {
        guard #available(iOS 26.0, *), let task = held as? BGContinuedProcessingTask else { return }
        if let fraction { self.fraction = max(self.fraction, min(fraction, 1)) }
        task.progress.completedUnitCount = Int64(self.fraction * 1000)
        if !text.isEmpty { task.updateTitle(title, subtitle: text) }
    }

    public func end(success: Bool) {
        wanted = false
        onStop = nil
        guard #available(iOS 26.0, *) else { return }
        if let task = held as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        } else if registered {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        held = nil
    }
}
#else
/// A Mac has no continued processing; the checks under scripts/ compile this
/// folder for one.
@MainActor
public final class RenderInBackground {
    public static let shared = RenderInBackground()
    public private(set) var state = "not on a Mac"
    public func begin(title: String, onStop: @escaping () -> Void) {}
    public func update(fraction: Double?, text: String) {}
    public func end(success: Bool) {}
}
#endif
