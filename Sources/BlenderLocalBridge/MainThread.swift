import Foundation

/// Run a bridge callback on the main thread.
///
/// Every one of these is entered from Python, and since scripts moved off the
/// main thread that means from a thread SwiftUI knows nothing about. They all
/// touch `BKScene`, which is `@Observable` and read by the interface while it
/// draws — mutating it from another thread is not a race that shows up as a
/// wrong number, it is one that shows up as a crash inside SwiftUI's diffing,
/// a frame later, somewhere else entirely.
///
/// `sync`, not `async`: half of these read the scene back to Python and have to
/// return an answer. It cannot deadlock as long as the main thread never waits
/// on the Python thread without serving these: a script's run is
/// fire-and-forget, and the interface refuses a second one while it is in
/// flight. The one place the main thread does wait, an operation run with the
/// window kept turning (`BpySession.evaluateKeepingResponsive`), serves them
/// itself through `MainWait` — not through the main queue, which does not run
/// a block while the main thread is inside another, as it is in a main-actor
/// task.
@inline(__always)
func onMain<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { return body() }
    if let waiter = MainWait.current { return waiter.run(body) }
    if let hold = MainHold.current, let answer = hold.run(body) { return answer }
    #if DEBUG
    if MainHopTimes.on {
        let asked = DispatchTime.now().uptimeNanoseconds
        return DispatchQueue.main.sync {
            let began = DispatchTime.now().uptimeNanoseconds
            defer { MainHopTimes.add(wait: began - asked, work: DispatchTime.now().uptimeNanoseconds - began) }
            return body()
        }
    }
    #endif
    return DispatchQueue.main.sync(execute: body)
}

#if DEBUG
/// `-main-hop-times`: how long the script thread waited for the main thread,
/// and how long the main thread then worked, summed between two prints.
enum MainHopTimes {
    static let on = ProcessInfo.processInfo.arguments.contains("-main-hop-times")
    nonisolated(unsafe) static var wait: UInt64 = 0
    nonisolated(unsafe) static var work: UInt64 = 0
    nonisolated(unsafe) static var hops = 0
    static func add(wait w: UInt64, work k: UInt64) { wait += w; work += k; hops += 1 }
    /// Main thread only.
    static func report(_ label: String) {
        guard on else { return }
        print(String(format: "[bk-hops] %@: %d hops, waited %.1f ms, worked %.1f ms", label, hops,
                     Double(wait) / 1e6, Double(work) / 1e6))
        fflush(stdout)
        wait = 0; work = 0; hops = 0
    }
}
#endif

/// The main thread waiting for the script thread, and serving its `onMain`
/// calls meanwhile: each is handed over here and run by the waiting loop
/// (`serve`), which a semaphore wakes the moment one arrives.
final class MainWait: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var active: MainWait?
    static var current: MainWait? {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    /// Signalled for each call handed over, and once when the work is done.
    let wake = DispatchSemaphore(value: 0)
    private let queueLock = NSLock()
    private var queue: [Handoff] = []

    /// One call handed over: the work, and the signal that it is done.
    ///
    /// The work holds the caller's closure, which `run` may only lend
    /// (`withoutActuallyEscaping`): by the time the caller is woken, nothing
    /// on the main thread may still hold it, or Swift stops the app ("closure
    /// argument was escaped in withoutActuallyEscaping block"). It did, in
    /// Test All Features' Rewind with the Mac under load: `done` was signalled
    /// from inside the work while the serving loop still held it. Now the
    /// loop drops the work first (`perform`) and signals after.
    private final class Handoff: @unchecked Sendable {
        var work: (() -> Void)?
        let done = DispatchSemaphore(value: 0)
        init(_ work: @escaping () -> Void) { self.work = work }
    }

    /// Begins a wait; nothing is handed over before this.
    static func begin() -> MainWait {
        let waiter = MainWait()
        lock.lock(); active = waiter; lock.unlock()
        return waiter
    }

    /// Ends it, once the work is done and nothing more can be handed over.
    func end() {
        serve()
        Self.lock.lock(); if Self.active === self { Self.active = nil }; Self.lock.unlock()
    }

    /// From the script thread: runs `body` on the main thread, through the
    /// waiting loop, and returns its answer.
    func run<T>(_ body: () -> T) -> T {
        withoutActuallyEscaping(body) { body in
            var result: T?
            let handoff = Handoff { result = body() }
            queueLock.lock()
            queue.append(handoff)
            queueLock.unlock()
            wake.signal()
            handoff.done.wait()
            return result!
        }
    }

    /// On the main thread: runs what has been handed over.
    func serve() {
        while true {
            queueLock.lock()
            let next = queue.isEmpty ? nil : queue.removeFirst()
            queueLock.unlock()
            guard let next else { return }
            Self.perform(next)
            next.done.signal()
        }
    }

    /// Runs the work and lets go of it before returning, so that nothing here
    /// holds the caller's closure once `done` is signalled.
    @inline(never)
    private static func perform(_ handoff: Handoff) {
        guard let work = handoff.work else { return }
        handoff.work = nil
        work()
    }
}


/// The main thread held for one mirroring pass (`_blenderkit_sync.sync`), so
/// its thirty-odd `onMain` calls are served one after another with nothing in
/// between.
///
/// Each call used to queue behind whatever the main thread was doing, and
/// what it was doing was drawing the half-mirrored scene the call before had
/// just changed: measured on a 163,842-vertex mesh in Edit Mode, 370 ms of a
/// 620 ms pass was the script thread waiting its turn.
///
/// It cannot outlive the pass: the script thread ends it in a `finally`, and
/// the main thread lets go by itself after `limit` seconds. A call that
/// arrives once it is closed is told so (`run` answers nil) and takes the
/// main queue as before.
final class MainHold: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var active: MainHold?
    static var current: MainHold? {
        lock.lock(); defer { lock.unlock() }
        return active
    }
    static let limit: TimeInterval = 4

    private let wake = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)
    private let queueLock = NSLock()
    /// One call handed over. A class emptied by `perform`, as `MainWait`'s
    /// is: the queue's entries were tuples, and the serving loop's own copy
    /// of one still held the caller's closure when `done` woke the caller,
    /// which Swift stops the app for ("non-escaping closure has escaped",
    /// BlenderLocal-2026-12-11-030140, a script's mirroring pass with the Mac
    /// under load).
    private final class Handoff: @unchecked Sendable {
        var work: (() -> Void)?
        let done = DispatchSemaphore(value: 0)
        init(_ work: @escaping () -> Void) { self.work = work }
    }
    private var queue: [Handoff] = []
    private var closed = false
    private var finished = false

    /// From the script thread, at the start of a pass. Nothing when the pass
    /// runs on the main thread or the main thread is already serving it.
    static func begin() {
        guard !Thread.isMainThread, MainWait.current == nil, current == nil else { return }
        let hold = MainHold()
        lock.lock(); active = hold; lock.unlock()
        DispatchQueue.main.async { hold.serveUntilFinished() }
    }

    /// From the script thread, when the pass is over: returns once the main
    /// thread has let go.
    static func end() {
        lock.lock(); let hold = active; active = nil; lock.unlock()
        guard let hold else { return }
        hold.queueLock.lock(); hold.finished = true; hold.queueLock.unlock()
        hold.wake.signal()
        hold.released.wait()
    }

    /// nil once the hold is closed: the caller takes the main queue.
    func run<T>(_ body: () -> T) -> T? {
        withoutActuallyEscaping(body) { body in
            var result: T?
            queueLock.lock()
            if closed { queueLock.unlock(); return nil }
            let handoff = Handoff { result = body() }
            queue.append(handoff)
            queueLock.unlock()
            wake.signal()
            handoff.done.wait()
            return result
        }
    }

    @inline(never)
    private static func perform(_ handoff: Handoff) {
        guard let work = handoff.work else { return }
        handoff.work = nil
        work()
    }

    private func serveUntilFinished() {
        let deadline = Date().addingTimeInterval(Self.limit)
        while true {
            queueLock.lock()
            let over = finished || Date() > deadline
            if queue.isEmpty && over { closed = true }
            let next = queue.isEmpty ? nil : queue.removeFirst()
            let isClosed = closed
            queueLock.unlock()
            if let next {
                // Run, and the caller's closure let go of, before it is woken.
                Self.perform(next)
                next.done.signal()
                continue
            }
            if isClosed { break }
            _ = wake.wait(timeout: .now() + 0.25)
        }
        released.signal()
    }
}

@_cdecl("bk_main_hold")
func bk_main_hold(_ on: Int32) {
    if on != 0 { MainHold.begin() } else { MainHold.end() }
}

/// One call of `_blenderkit.on_main`: Python the script's thread has the main
/// thread run, because Blender gives out its window and screen there only
/// (`_blenderkit_context.py`). The script's thread has let go of Python's lock
/// before it gets here, which `work` takes: with it held, a main thread that
/// wanted it for anything else would wait for the script and the script for
/// the main thread.
///
/// `turning`: for Python that takes seconds, such as Blender's glTF exporter.
/// The heartbeat gives the window its turns between two bytecodes, as in a
/// script that runs on the main thread. A thread of its own for that is not
/// worth starting for the calls that take microseconds.
@_cdecl("bk_run_on_main")
func bk_run_on_main(_ work: @convention(c) (UnsafeMutableRawPointer?) -> Void,
                    _ info: UnsafeMutableRawPointer?, _ turning: Int32) {
    onMain {
        let heartbeat = turning != 0 ? ConsoleStream.startHeartbeat() : nil
        work(info)
        heartbeat?.cancel()
    }
}
