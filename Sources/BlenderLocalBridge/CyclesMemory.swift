import MetricKit
#if canImport(UIKit)
import UIKit
#endif
import Foundation
import Metal
import os

/// How much memory Cycles may take for its GPU path states, set before bpy
/// loads.
///
/// Cycles sizes its integrator states to the Metal device's
/// `recommendedMaxWorkingSetSize` (90 % of it), then doubles them twice when
/// that leaves half free (`MetalDeviceQueue::num_concurrent_states`). It never
/// asks how much the process may use, and on iPadOS that is far less than the
/// GPU's working set. Measured on an M4 Mac, 1920×1080, one cube, after Add
/// Camera: 7,866 MB at the peak, of which ~5.7 GB was path states. On the
/// user's 8 GB iPad Air the same render ended the app.
///
/// Blender reads `CYCLES_METAL_WORKING_SET_PERCENT` at every render, so the
/// share is set here from the budget iPadOS gives the app (what it can still
/// allocate plus what it already has). Measured on the same scene: a 3 %
/// share (570 MB of states) peaked at 2,655 MB and rendered in 15.1 s, the
/// default in 21.0 s — fewer states cost no speed. A scene that needs more
/// than the share gets Cycles' own "Out of memory" error, which the Render
/// panel shows, instead of the app being ended.
public enum CyclesMemory {
    public static let percentVariable = "CYCLES_METAL_WORKING_SET_PERCENT"

    /// The share of the process budget Cycles' device memory may take: the
    /// rest is Blender, the kernels, the film and OIDN (about 2.1 GB on that
    /// 1080p render, outside the states).
    public static let budgetShare = 0.25

    /// The percent of the working set that is `budgetShare` of `budget`,
    /// between 1 and Cycles' own 90; nil when there is no budget (macOS, where
    /// nothing ends an app for its memory).
    public static func workingSetPercent(budget: UInt64, workingSet: UInt64) -> Int? {
        guard budget > 0, workingSet > 0 else { return nil }
        let percent = Int((Double(budget) * budgetShare / Double(workingSet) * 100).rounded(.down))
        return max(1, min(90, percent))
    }

    /// The process's budget: what it can still allocate plus its footprint.
    /// `-memory-limit-mb <n>` (Debug) stands in for an iPad's on a Mac.
    public static func processBudget() -> UInt64 {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-memory-limit-mb"), i + 1 < args.count, let mb = UInt64(args[i + 1]) {
            return mb * 1_048_576
        }
        #endif
        #if os(iOS)
        let available = UInt64(os_proc_available_memory())
        #else
        let available: UInt64 = 0
        #endif
        guard available > 0 else { return 0 }
        return available + (MemoryFootprint.now()?.current ?? 0)
    }

    /// The lean share's ceiling: Cycles' device memory up to this, the scene
    /// included. Measured, one cube and a sphere at 1920×1080: 360 MB of states
    /// (2 % of the M4's working set) rendered as fast as 900 MB (5.25 s against
    /// 5.03 s) and peaked 560 MB lower; 180 MB took 2.4× as long. It was 768 MB
    /// until a 251,001-vertex plane was measured at 1920×1080 (2026-11-29): the
    /// render peaked 1,852 MB at 768 and 1,482 MB at 384, in 13.8 s and 11.5 s.
    public static let leanBytes: UInt64 = 384 << 20

    /// The lean ceiling for a process budget. The 384 MB above was measured on
    /// scenes of a cube or a plane, where a path ends in a bounce or two. On
    /// twelve glass, metal and glossy heads at 1920×1080 (2026-12-13, desktop
    /// 5.2.1 on the M4, the share set the same way) it held Cycles to about
    /// one million path states against the four million it asks for: 1,024
    /// samples with Noise Threshold took 130–150 s, and 52–94 s with the four
    /// million (1.5 GB of states), for a peak 1.1 GB higher (2.8 GB against
    /// 1.7 GB). Twice and four times that many states gained little more and
    /// peaked at 4.3 GB and 7.3 GB. So an iPad whose budget has the room
    /// gets the four million; an 8 GB iPad, whose budget is about 5 GB and
    /// which a 1080p render once ended the app on, keeps the lean 384 MB.
    public static func leanBytes(budget: UInt64) -> UInt64 {
        let gb: UInt64 = 1 << 30
        if budget >= 15 * gb / 2 { return 1536 << 20 }
        if budget >= 6 * gb { return 768 << 20 }
        // A 3 GB iPad (budget under 2 GB): the default cube at 1920×1080
        // peaked 1,780 MB with the 384 MB of states and 1,578 MB with 180 MB
        // (2026-12-20, `-memory-limit-mb 1800`), in 26 s and 21 s. A tenth
        // of the budget, and never under 128 MB.
        if budget < 3 * gb { return max(128 << 20, budget / 10) }
        return leanBytes
    }

    /// The shares this launch uses: `lean` first, `full` (a quarter of the
    /// budget) once a scene has needed more.
    public static func shares(budget: UInt64, workingSet: UInt64) -> (lean: Int, full: Int)? {
        guard let full = workingSetPercent(budget: budget, workingSet: workingSet) else { return nil }
        let leanBudget = min(budget, UInt64(Double(leanBytes(budget: budget)) / budgetShare))
        let lean = workingSetPercent(budget: leanBudget, workingSet: workingSet) ?? full
        return (min(lean, full), full)
    }

    nonisolated(unsafe) private static var current: (lean: Int, full: Int, widened: Bool)?

    /// Sets Cycles' lean share for this launch; returns what was set.
    @discardableResult
    public static func fit() -> Int? {
        guard getenv(percentVariable) == nil,
              let device = MTLCreateSystemDefaultDevice(),
              let shares = shares(budget: processBudget(), workingSet: device.recommendedMaxWorkingSetSize)
        else { return nil }
        current = (shares.lean, shares.full, false)
        setenv(percentVariable, String(shares.lean), 1)
        print("[bk] Cycles: \(shares.lean)% of the GPU working set "
              + "(\(MemoryFootprint.megabytes(device.recommendedMaxWorkingSetSize))), "
              + "\(shares.full)% for a scene that needs it; budget \(MemoryFootprint.megabytes(processBudget()))")
        return shares.lean
    }

    /// Whether a render failed for want of Cycles' memory.
    public static func isOutOfMemory(_ message: String?) -> Bool {
        message?.localizedCaseInsensitiveContains("out of memory") ?? false
    }

    /// After a render ran out: the full share for the rest of the launch.
    /// True when that is more than before, so the render is worth repeating.
    /// Called between renders, never during one (Cycles reads the variable
    /// as a render starts).
    public static func widen() -> Bool {
        guard let now = current, !now.widened, now.full > now.lean else { return false }
        current = (now.lean, now.full, true)
        setenv(percentVariable, String(now.full), 1)
        print("[bk] Cycles: the scene needed more; \(now.full)% from now on")
        return true
    }

    /// What the panel says when even the full share was not enough.
    public static let outOfMemoryMessage = "This scene needs more memory than iPadOS gives Blender Local "
        + "for Cycles on the GPU. A lower Resolution %, smaller textures, Cycles on the CPU, "
        + "or Eevee needs less."
}

/// A render that ended the app — iPadOS ends one that runs out of memory, and
/// Metal can abort inside Blender — leaves nothing the app can catch. So a
/// render leaves a note on disk as it starts and takes it away when it ends;
/// a note still there at the next launch means the last render never
/// finished, and the Render panel says so instead of saying nothing.
public enum RenderInterrupted {
    static var url: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("render-in-progress.txt")
    }

    /// What is rendering, as the message will name it ("Cycles on the GPU
    /// at 1920×1080").
    public static func begin(_ what: String) {
        _ = pending
        try? Data(what.utf8).write(to: url, options: .atomic)
    }

    public static func end() {
        try? FileManager.default.removeItem(at: url)
    }

    /// The last launch's note, read before this launch's first render
    /// writes its own.
    nonisolated(unsafe) private static var pending: String? = {
        guard let what = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return message(what)
    }()

    /// The message for a render the last launch never finished, once.
    public static func take() -> String? {
        let message = pending
        pending = nil
        return message
    }

    public static func message(_ what: String) -> String {
        "Blender Local closed during the last render (\(what.isEmpty ? "unknown engine" : what)). "
            + "iPadOS closes an app that runs out of memory: a lower Resolution %, fewer samples, "
            + "Eevee, or Cycles on the CPU needs less."
    }
}

/// What iPadOS itself recorded about a launch that ended badly, kept where
/// its owner can reach it: Files ▸ Blender Local ▸ Diagnostics.
///
/// A crash on an iPad leaves the app nothing to catch, and a Mac running the
/// same build does not always crash the same way (an Eevee render that closed
/// the app on an iPad Air in December 2026 rendered on the Mac every time).
/// MetricKit hands the system's own report — the reason, the signal, the
/// call stack — to the app at its next launch; this writes each one as a
/// JSON file and does nothing else with it. Nothing is sent anywhere: the
/// file leaves the iPad only if its owner shares it.
public final class CrashReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    public static let shared = CrashReports()

    /// Asks iPadOS for its reports, once, at launch.
    public static func start() {
        MXMetricManager.shared.add(shared)
    }

    static var folder: URL {
        let documents = SceneDocument.documentsURL
        return documents.appendingPathComponent("Diagnostics", isDirectory: true)
    }

    /// The newest reports only: the folder is the user's, and stays small.
    static let kept = 12

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads where payload.crashDiagnostics?.isEmpty == false {
            Self.write(payload.jsonRepresentation(), named: "Crash", at: payload.timeStampEnd)
        }
    }

    public func didReceive(_ payloads: [MXMetricPayload]) {
        // How the app's launches ended that day, by reason: the count iPadOS
        // keeps of the ones it ended for memory is the only word there is
        // on those, since they leave no crash report.
        for payload in payloads {
            guard let exits = payload.applicationExitMetrics else { continue }
            Self.write(exits.jsonRepresentation(), named: "Exits", at: payload.timeStampEnd)
        }
    }

    static func write(_ data: Data, named name: String, at date: Date) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("\(name) \(format.string(from: date)).json"),
                           options: .atomic)
            let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent.dropFirst(6) > $1.lastPathComponent.dropFirst(6) }
            for old in files.dropFirst(kept) { try? manager.removeItem(at: old) }
        } catch {
            // A report that cannot be written is not worth a word to anyone.
        }
    }
}

/// The screen stays on while Blender is working.
///
/// An iPad left alone locks itself after two minutes, and iPadOS suspends the
/// app behind a locked screen: a Render Animation of 250 frames, or one long
/// Cycles frame, stopped there with nothing said, and Metal refuses work from
/// an app in the background. A Mac never locks under a render, so it never
/// showed. Blender working is the one time nobody touches the screen for
/// minutes on purpose; the moment it is done the iPad may sleep again.
public enum KeepAwake {
    public static func set(_ working: Bool) {
        #if canImport(UIKit)
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = working
        }
        #endif
    }
}
