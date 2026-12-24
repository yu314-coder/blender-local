import Foundation

/// Which thread a script or console line runs on.
///
/// Scripts run off the main thread when the setting says so, which keeps the
/// interface drawing while they work. Four things work on the main thread
/// only. One is `Context.temp_override` with a window, screen, area or region.
/// Blender gives those members out on the main thread and reads None for them
/// anywhere else, so off it the override cannot reach the operators inside the
/// block, and before `_blenderkit_context.py` it also wiped the main thread's
/// window and screen as it ended. The others are loading a file (`fileReads`),
/// picking a brush (`brushPicks`) and Blender's own window and screen
/// (`interfaceNames`).
///
/// What a script needs the main thread for one call at a time — Edit Mode's
/// operators, a move, an export, the mode it is in — is not decided here: the
/// script stays on its thread and has the main one make that call
/// (`_blenderkit_context.py`, "What a script's thread has the main thread do").
public enum ScriptThread {
    /// Whether `source` runs on the main thread even when scripts normally run
    /// off it: whenever it mentions `temp_override`, one of `fileReads`, one
    /// of `brushPicks` or one of `interfaceNames` at all.
    ///
    /// Deliberately blunt. The members arrive in every shape — keywords,
    /// `**override`, a dict built from `context.copy()` — and a mention in a
    /// comment only costs one run on the main thread, which is how every
    /// script ran before build 20.
    public static func needsMainThread(_ source: String) -> Bool {
        source.contains("temp_override") || readsFile(source) || picksBrush(source) || namesInterface(source)
    }

    /// Blender's window, screen and workspace, as a script reads them:
    /// `for area in bpy.context.screen.areas`, the way half the scripts on the
    /// web switch a 3D View to Rendered.
    ///
    /// Off the main thread `bpy.context.window`, `.screen` and `.workspace`
    /// are None, and that line stopped the script: "'NoneType' object has no
    /// attribute 'areas'". Handed over from the main thread they would not do
    /// either: setting `window.scene` or an area's type asks the context for
    /// the window again as it is set, which off it left the scene as it was
    /// or took the main thread's window with it.
    public static let interfaceNames = [
        "window", "windows", "screen", "screens", "areas", "workspace", "workspaces",
    ]

    /// Whether `source` reads one of `interfaceNames` of something. Whole
    /// names only — `context.window_manager` is there on every thread — and
    /// not `bpy.ops.screen`, whose operators poll for themselves.
    public static func namesInterface(_ source: String) -> Bool {
        interfaceNames.contains { name in
            var from = source.startIndex
            while let found = source.range(of: "." + name, range: from..<source.endIndex) {
                let next = source[found.upperBound...].first
                let goesOn = next.map { $0 == "_" || $0.isLetter || $0.isNumber } ?? false
                if !goesOn, !source[..<found.lowerBound].hasSuffix("ops") { return true }
                from = found.upperBound
            }
            return false
        }
    }

    /// The operators that pick a brush: `brush.asset_activate`, the line
    /// Blender's Info editor logs for every brush pick.
    ///
    /// It gives the brush to the 3D View's tool in Blender's workspace, which
    /// Blender gives out on the main thread only: off it the pick crashed
    /// desktop Blender 5.2.1 with the app's context (exit 139 in
    /// `WM_toolsystem_activate_brush_and_tool`) whether or not the mode had a
    /// tool, and on the main thread `_blenderkit_context.give_brush_tool`
    /// makes the tool a file opened in a paint mode lacks (round 4's fix
    /// round). The same names as `BRUSH_PICKS` in `_blenderkit_context.py`,
    /// which refuses the pick off the main thread for the calls this check
    /// cannot see; run-scriptthread-tests.sh compares the two lists.
    public static let brushPicks = ["asset_activate"]

    /// Whether `source` mentions one of `brushPicks`.
    public static func picksBrush(_ source: String) -> Bool {
        brushPicks.contains { source.contains($0) }
    }

    /// The `bpy.ops.wm` operators that load a .blend over the scene.
    ///
    /// Each takes down Blender's screen on the way: `wm_file_read_setup_wm_init`
    /// calls `ED_screen_exit` for every window, whatever `load_ui` says, and
    /// that asks the context for the window, which Blender gives out on the
    /// main thread only. On the script thread it read NULL, and a script's
    /// `bpy.ops.wm.read_homefile()` crashed the app in
    /// `WM_event_modal_handler_region_replace` (EXC_BAD_ACCESS at 0xf0,
    /// reports BlenderLocal-2026-09-22-100656 and -100743). On the main thread
    /// all six load, measured in desktop Blender 5.2.1 with the app's context.
    ///
    /// The same names as `FILE_READS` in `_blenderkit_context.py`, which
    /// refuses them off the main thread for the calls this check cannot see;
    /// run-scriptthread-tests.sh compares the two lists.
    public static let fileReads = [
        "read_homefile", "read_factory_settings", "open_mainfile",
        "revert_mainfile", "recover_last_session", "recover_auto_save",
    ]

    /// Whether `source` mentions one of `fileReads`.
    public static func readsFile(_ source: String) -> Bool {
        fileReads.contains { source.contains($0) }
    }

    /// Whether `source` may start Blender's GPU module, which has to be
    /// started on the main thread first (`BpySession.startGPUOnMainThread`):
    /// an Eevee or Solid render, a viewport render, or the `gpu` module
    /// itself. As blunt as `needsMainThread`, for the same reason — a false
    /// match costs one call that returns at once.
    public static func mayStartGPU(_ source: String) -> Bool {
        source.contains("render.render") || source.contains("render.opengl")
            || source.contains("gpu")
    }

    /// What starts it. A build without the module, or one that cannot start
    /// it, is left to fail in the script that wanted it, in that script's
    /// own words.
    public static let gpuStart = """
    try:
        import gpu as _bk_gpu
        _bk_gpu.init()
    except Exception:
        pass
    """

    /// Said in the console when that is why a run is on the main thread.
    public static let mainThreadNote =
        "Running on the main thread: temp_override needs the window, area and region Blender gives out there only."

    /// Said instead when the run is there because it loads a file.
    public static let fileReadNote =
        "Running on the main thread: loading a file takes down Blender's screen, which exists there only."

    /// Said instead when the run is there because it picks a brush.
    public static let brushPickNote =
        "Running on the main thread: picking a brush needs Blender's workspace, which Blender gives out there only."

    /// Said instead when the run is there because it names Blender's window,
    /// screen or workspace.
    public static let interfaceNote =
        "Running on the main thread: Blender gives out its window, screen and workspace there only."

    /// The note for a run of `source` that `needsMainThread` put on the main thread.
    public static func note(for source: String) -> String {
        if readsFile(source) { return fileReadNote }
        if source.contains("temp_override") { return mainThreadNote }
        return picksBrush(source) ? brushPickNote : interfaceNote
    }
}
