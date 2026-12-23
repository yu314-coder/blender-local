import SwiftUI

/// Blender's Preferences, as far as this app has any: the version and build it
/// is, and the two tests of the build on this device. The top bar's gear and
/// File ▸ Preferences… open it (Blender keeps Preferences… in its Edit menu,
/// which this top bar does not have).
///
/// Testing holds the two app-only features, under their own names: Test All
/// Features (`FeatureTestSheet`), which runs every feature and rates how
/// smooth each is, and the Self-Test (`SelfTestSheet`), the crash fixes'
/// checks. Both ship in Release, since the TestFlight build is the one they
/// have to check. The Self-Test used to open only after seven taps on the
/// Version row; it is a button beside the other now.
struct PreferencesSheet: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    @Binding var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var showSelfTest = false
    @State private var showFeatureTest = false
    @State private var language = Translation.chosen
    @AppStorage(ViewportCamera.reverseOrbitKey) private var reverseOrbit = false
    @AppStorage(BTheme.presetKey) private var themePreset = BTheme.Preset.dark.rawValue
    @AppStorage(ViewportInfoRow.shownKey) private var showStatusBar = true
    @AppStorage(TouchUndo.key) private var twoFingerUndo = true
    @AppStorage(PencilAction.doubleTapKey) private var pencilDoubleTap = PencilAction.doubleTapDefault.rawValue
    @AppStorage(PencilAction.squeezeKey) private var pencilSqueeze = PencilAction.squeezeDefault.rawValue

    var body: some View {
        NavigationStack {
            Form {
                // Blender's Preferences ▸ Interface ▸ Translation.
                Section {
                    Picker("Language", selection: $language) {
                        ForEach(Translation.languages, id: \.code) { lang in
                            Text(verbatim: lang.code.isEmpty ? Translation.iface(lang.name) : lang.name).tag(lang.code)
                        }
                    }
                    .onChange(of: language) { _, code in Translation.chosen = code }
                } header: {
                    Text("Translation")
                } footer: {
                    Text("Automatic uses the iPad's language, or the one set for Blender Local in Settings. Blender's own names come from Blender's translations.")
                }
                // Blender's Preferences ▸ Themes, with its two presets.
                Section {
                    Picker("Presets", selection: $themePreset) {
                        ForEach(BTheme.Preset.allCases) { preset in
                            Text(preset.label).tag(preset.rawValue)
                        }
                    }
                } header: {
                    Text("Themes")
                }
                // Blender's Preferences ▸ Navigation ▸ Orbit & Pan has no
                // such option; the name is the app's own.
                Section {
                    Toggle("Reverse Orbit", isOn: $reverseOrbit)
                } header: {
                    Text("Navigation")
                } footer: {
                    Text("Off, a drag turns the scene with your finger, as in Blender. On, it turns the view the other way.")
                }
                // Blender's Window ▸ Show Status Bar: the row under the 3D View
                // that says what a tap, a drag and a pinch do.
                Section {
                    Toggle("Show Status Bar", isOn: $showStatusBar)
                } header: {
                    Text("Interface")
                } footer: {
                    Text("The row at the foot of the 3D View that names each gesture. Off, it shows only while moving, rotating or scaling.")
                }
                // The app's own, as drawing apps on the iPad have it.
                Section {
                    Toggle("Two-Finger Tap to Undo", isOn: $twoFingerUndo)
                } header: {
                    Text("Touch")
                } footer: {
                    Text("A two-finger tap in the 3D View undoes the last step, and a three-finger tap redoes it.")
                }
                // The app's own: Blender has no Apple Pencil.
                Section {
                    Picker("Double Tap", selection: $pencilDoubleTap) {
                        ForEach(PencilAction.allCases) { Text(Translation.iface($0.label)).tag($0.rawValue) }
                    }
                    Picker("Squeeze", selection: $pencilSqueeze) {
                        ForEach(PencilAction.allCases) { Text(Translation.iface($0.label)).tag($0.rawValue) }
                    }
                } header: {
                    Text("Apple Pencil")
                } footer: {
                    Text("What a double tap on the Pencil's side and a squeeze do in the 3D View. A gesture set to Off in the iPad's Settings stays off here.")
                }
                Section("About") {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(StatusBar.versionString)
                            .foregroundStyle(BTheme.textDim)
                    }
                }
                Section {
                    Button { Feedback.openMail() } label: {
                        Label("Email Feedback", systemImage: "envelope")
                    }
                    Button { Feedback.openGmail() } label: {
                        Label("Email Feedback with Gmail", systemImage: "paperplane")
                    }
                    Button { UIApplication.shared.open(Feedback.issues) } label: {
                        Label("Report a Bug on GitHub", systemImage: "ladybug")
                    }
                    Button { UIApplication.shared.open(Feedback.discord) } label: {
                        Label("Join the Discord Server", systemImage: "bubble.left.and.bubble.right")
                    }
                } header: {
                    Text("Feedback")
                } footer: {
                    Text("Email goes to \(Feedback.address), with the app's version and your iPad's model and system version added below your message. Bug reports go to the app's GitHub page.")
                }
                #if DEBUG
                // Test All Features and the Self-Test are for development: not
                // in App Store builds (user, 2026-11-13).
                Section("Testing") {
                    testRow("Test All Features",
                            "Runs every feature on this device and rates each Smooth, OK, Slow, Freeze or Failed, "
                            + "with a report. About three minutes.") { showFeatureTest = true }
                    testRow("Self-Test",
                            "Runs the app's crash-fix checks and vertex-budget refusals, with a report. "
                            + "About a minute.") { showSelfTest = true }
                }
                #endif
            }
            .sheet(isPresented: $showFeatureTest) {
                FeatureTestSheet(scene: scene, session: session, bridge: bridge, workspace: $workspace)
            }
            .navigationTitle("Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(isPresented: $showSelfTest) {
            SelfTestSheet(session: session)
        }
        #if DEBUG
        // `-self-test` and `-feature-test`: the button pressed, through its
        // own action.
        .onAppear {
            if SelfTestLaunch.requested, !SelfTestLaunch.tapped {
                SelfTestLaunch.tapped = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { showSelfTest = true }
            }
            if FeatureTestLaunch.requested, !FeatureTestLaunch.opened {
                FeatureTestLaunch.opened = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { showFeatureTest = true }
            }
        }
        #endif
    }

    /// A test's button, with one line of what it does.
    private func testRow(_ title: String, _ explanation: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(title, action: action)
                .disabled(session.isRunning || session.gestureHold != nil)
            Text(explanation)
                .font(BTheme.Font.ui(12))
                .foregroundStyle(BTheme.textDim)
        }
        .padding(.vertical, 2)
    }
}

#if DEBUG
/// DEBUG `-self-test`: Preferences opened at launch, its Self-Test button
/// pressed through its own action, and the Self-Test's Run pressed; the
/// report's path is printed when it ends. The whole way in, for a Mac whose
/// screen cannot be clicked (a locked screen refuses synthetic clicks). Once
/// per launch.
enum SelfTestLaunch {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-self-test") }
    static var tapped = false
    static var ran = false
}
#endif
