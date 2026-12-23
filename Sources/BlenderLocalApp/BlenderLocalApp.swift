import SwiftUI
import FileProvider

@main
struct BlenderLocalApp: App {
    init() {
        // The interface language's table, before the first view asks for text.
        LaunchTrace.waitForProfiler()
        LaunchTrace.mark("app init")
        // The user's folder is the one Files shows in its sidebar (`AppGroup`):
        // what the app kept in its own Documents moves there, and `~` follows,
        // before the interpreter or anything else looks for a file.
        let left = AppGroup.migrate()
        AppGroup.exportHome()
        #if DEBUG
        print("[bk-files] group \(AppGroup.isAvailable) · documents \(AppGroup.documentsURL.path) · left behind \(left)"
              + " · HOME \(String(cString: getenv("HOME"))) · NSHome \(NSHomeDirectory())"
              + " · support \(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path ?? "?")")
        fflush(stdout)
        #endif
        BpyPrewarm.start()
        Translation.load()
        LaunchTrace.mark("translations loaded")
        // iPadOS's own report of a launch that crashed, into the app's folder.
        CrashReports.start()
    }

    var body: some Scene {
        let _ = LaunchTrace.once("scene body")
        WindowGroup {
            RootView()
                // Preferences ▸ Themes: Blender Dark or Blender Light.
                .themedScheme()
                .statusBarHidden()
        }
        // The Magic Keyboard's way in: every command and its key, per tab.
        // See KeyboardCommands.swift.
        .commands {
            BlenderCommands()
            // Blender's frame and keyframe keys. See AnimationCommands.swift.
            AnimationCommands()
            // Blender's Render menu. See RenderCommands.swift.
            RenderCommands()
        }
    }
}
