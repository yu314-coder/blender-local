import SwiftUI

/// The two workspaces. Blender ships eleven (Layout, Modeling, Sculpting,
/// UV Editing, …, Scripting); these are the two this app provides, and they
/// appear as workspace tabs in the topbar exactly as Blender's do, under
/// Blender's names: the 3D Viewport with the Outliner, Properties and
/// Timeline to hand is Blender's Layout workspace (it was "3D View" here
/// until round 4, which is the name of no Blender workspace).
/// Asks the top bar to open Preferences (Ctrl+Comma, Blender's key).
extension Notification.Name {
    static let openPreferences = Notification.Name("bk.openPreferences")
}

enum Workspace: String, CaseIterable, Identifiable {
    case scripting     = "Scripting"
    case layout        = "Layout"
    case shading       = "Shading"
    case rendering     = "Rendering"

    // Blender ships eleven workspaces, and this had all eleven. Most were the
    // same 3D viewport in a different mode, which the mode selector already
    // switches — so they cost a tab each and changed almost nothing. Sculpt,
    // Vertex Paint, Weight Paint, Texture Paint and UV all still work; they are
    // reached the way Blender reaches them once you are already in the
    // viewport, from the mode dropdown. Compositing and Geometry Nodes are
    // node editors, and a node graph is better written as bpy than tapped out
    // on glass — the Scripting workspace is where they live now.
    /// Layout and Modeling were the same workspace with a different mode set
    /// on entry, which is a whole tab to change one dropdown. They are one 3D
    /// View now, and the mode selector does what the tab used to.
    case modeling      = "Modeling"
    case sculpting     = "Sculpting"
    case uvEditing     = "UV Editing"
    case texturePaint  = "Texture Paint"
    case animation     = "Animation"
    case compositing   = "Compositing"
    case geometryNodes = "Geometry Nodes"

    /// The tabs the topbar actually shows.
    ///
    /// Two. Shading and Rendering were each the same 3D viewport with one
    /// editor bolted underneath, so each cost a whole tab to change what a
    /// panel showed — and switching tabs reframed the camera and lost your
    /// place in the scene you were working on. They are modes of the panel
    /// under the 3D View now, which is where the work already was.
    ///
    /// Shading is back as a tab (2026-11-30, the user: "should be easy to add
    /// shader"): the Shader Editor was two menus deep. It is the same 3D View
    /// as Layout, not another one, so the camera and the place in the scene
    /// stay: the tab opens the Shader Editor under it and shows Material
    /// Preview, as Blender's Shading workspace does.
    ///
    /// Animation too (2026-12-05): the same 3D View over the Dope Sheet, whose
    /// footer carries the playback controls, as Blender's Animation workspace.
    ///
    /// UV Editing (1.4): the same 3D View in Edit Mode beside the UV Editor,
    /// in Blender's order of tabs.
    static var visible: [Workspace] { [.scripting, .layout, .uvEditing, .shading, .animation] }

    var id: String { rawValue }

    /// All eleven workspaces now have something real behind them.
    var isImplemented: Bool { true }

    /// What each missing workspace would need, shown as its tooltip.
    var requirement: String {
        switch self {
        case .layout, .scripting, .modeling: return ""
        case .sculpting:     return "Needs sculpt mode and dynamic topology"
        case .uvEditing:     return "Needs UV coordinates and an image editor"
        case .texturePaint:  return "Needs texture painting"
        case .shading:       return "Needs the shader node editor"
        case .animation:     return "Needs keyframes and a dope sheet"
        case .rendering:     return "Needs Eevee or Cycles"
        case .compositing:   return "Needs the compositor node editor"
        case .geometryNodes: return "Needs the geometry node system"
        }
    }
}

/// Blender's topbar: application menus on the left, workspace tabs across the
/// middle, scene state on the right.
struct TopBar: View {
    @Binding var workspace: Workspace
    var scene: BKScene
    var session: BpySession
    var undo: UndoStack
    @Binding var showStatusBar: Bool
    /// The view the Render menu renders from.
    var renderCamera: ViewportCamera
    var catalogue: OperatorCatalogue
    var bridge: BpyBridge?
    @Binding var showSearch: Bool
    @State private var savedFiles: [URL] = []
    /// Preferences, from the gear or File ▸ Preferences….
    @State private var showPreferences = false
    /// An iPhone or a narrow window: tighter spacing, and the run status
    /// (also in the console) leaves its room to the menus.
    @Environment(\.horizontalSizeClass) private var hSize
    /// The bar's own width, once it is laid out: what fits is decided by
    /// that, since an iPhone on its side and an iPad held upright are both
    /// "regular" and neither has room for everything.
    @State private var barWidth: CGFloat = 0
    /// An iPhone held upright: one workspace button, no gear, no names.
    private var compact: Bool { barWidth > 0 ? barWidth < 600 : hSize == .compact }
    /// Narrower than an iPad on its side: the run status leaves, and the
    /// memory gauge keeps only its graph.
    /// Five tabs need about 530 points to show their names whole, beside
    /// everything else on the bar.
    private var foldsTabs: Bool { compact || (barWidth > 0 && barWidth < 1010) }
    private var tight: Bool { compact || (barWidth > 0 && barWidth < 1000) }

    var body: some View {
        HStack(spacing: compact ? 4 : tight ? 8 : 12) {
            HStack(spacing: 0) {
                FileMenu(scene: scene, session: session, bridge: bridge, savedFiles: $savedFiles,
                         showPreferences: $showPreferences)
                    .helpAnchor(.fileMenu)
                    .fixedSize()
                // Blender's Render menu, after File as in its top bar.
                RenderMenu(session: session)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if foldsTabs {
                // Where there is no room for four tabs with their names
                // whole: the one shown, and the rest under it.
                Menu {
                    Picker("Workspace", selection: $workspace) {
                        Text(Workspace.scripting.rawValue).tag(Workspace.scripting)
                        Text(Workspace.layout.rawValue).tag(Workspace.layout)
                        Text(Workspace.uvEditing.rawValue).tag(Workspace.uvEditing)
                        Text(Workspace.shading.rawValue).tag(Workspace.shading)
                        Text(Workspace.animation.rawValue).tag(Workspace.animation)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(workspace.rawValue).font(BTheme.Font.ui(13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(BTheme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(BTheme.widget)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .fixedSize()
                .accessibilityLabel("Workspace")
                .helpAnchor(.workspaces)
            } else {
                Picker("Workspace", selection: $workspace) {
                    Text("Scripting").tag(Workspace.scripting)
                    Text(Workspace.layout.rawValue).tag(Workspace.layout)
                    Text(Workspace.uvEditing.rawValue).tag(Workspace.uvEditing)
                    Text(Workspace.shading.rawValue).tag(Workspace.shading)
                    Text(Workspace.animation.rawValue).tag(Workspace.animation)
                }.pickerStyle(.segmented).frame(maxWidth: tight ? 520 : 620)
                    .helpAnchor(.workspaces)
            }
            // Undo, Redo and what the last run did, the same on both tabs.
            //
            // Undo and Redo were two items deep in the 3D View's More menu and
            // absent from Scripting, where Run Script is itself an undo step.
            // They sit beside the run status so that nothing moves when the
            // tab changes: a control that jumps sideways between two screens is
            // one you have to look for twice.
            HStack(spacing: 2) {
                historyButton("Undo", icon: "arrow.uturn.backward", enabled: canUndo) {
                    session.performUndo()
                }
                historyButton("Redo", icon: "arrow.uturn.forward", enabled: canRedo) {
                    session.performRedo()
                }
                if !compact {
                    Rectangle().fill(BTheme.outline).frame(width: 1, height: 18)
                        .padding(.horizontal, 8)
                }
                // Memory, over the last minute (MemoryGauge).
                MemoryGauge(compact: tight)
                    .padding(.trailing, tight ? 0 : 6)
                if !tight {
                    RunStatusPill(session: session)
                }
            }
            .helpAnchor(.history)
            .frame(maxWidth: .infinity, alignment: .trailing)
            // The help tour (HelpTour.swift): each part of the screen and how
            // to use it. It opens by itself on the first launch; this brings
            // it back. In Layout, where the parts it shows are.
            // Its menu also holds Send Feedback and Report a Bug (Feedback.swift),
            // as Blender's Help menu holds Report a Bug.
            Menu {
                Button {
                    workspace = .layout
                    HelpTour.shared.start()
                } label: {
                    Label("Tour of the Screen", systemImage: "questionmark.circle")
                }
                Button {
                    workspace = .layout
                    HelpTour.shared.startWhatsNew()
                } label: {
                    Label("What's New", systemImage: "sparkles")
                }
                Divider()
                Menu {
                    Button("Email (Mail)") { Feedback.openMail() }
                    Button("Email (Gmail)") { Feedback.openGmail() }
                    Button("Copy Email Address") { UIPasteboard.general.string = Feedback.address }
                } label: {
                    Label("Send Feedback", systemImage: "envelope")
                }
                Button { UIApplication.shared.open(Feedback.issues) } label: {
                    Label("Report a Bug", systemImage: "ladybug")
                }
                // An iPhone held upright has no room for the gear beside
                // this: Preferences is here instead.
                if compact {
                    Divider()
                    Button { showPreferences = true } label: {
                        Label("Preferences…", systemImage: "gearshape")
                    }
                }
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(BTheme.text)
                    .frame(width: compact ? 38 : 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Help")
            .help("Help: a tour of the screen, what is new, feedback and bug reports")
            .helpAnchor(.help)
            .fixedSize()
            .layoutPriority(1)
            // Preferences, where Test All Features and the Self-Test are: the
            // last thing on the bar, its size fixed, so a bar too narrow for
            // everything squeezes the rest before it.
            if !compact {
            Button { showPreferences = true } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(BTheme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Preferences")
            .help("Preferences")
            .fixedSize()
            .layoutPriority(1)
            }
        }
        .padding(.horizontal, compact ? 6 : 12).frame(height: 48)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { barWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, width in barWidth = width }
        })
        .background(BTheme.topbar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(BTheme.editorOutline).frame(height: BTheme.Metric.hairline)
        }
        .onAppear { savedFiles = SceneDocument.listSaved() }
        .sheet(isPresented: $showPreferences) {
            PreferencesSheet(scene: scene, session: session, bridge: bridge, workspace: $workspace)
        }
        // Ctrl+Comma, Blender's key for Preferences.
        .onReceive(NotificationCenter.default.publisher(for: .openPreferences)) { _ in showPreferences = true }
        #if DEBUG
        // `-self-test` and `-feature-test` open Preferences at launch
        // (`SelfTestLaunch`, `FeatureTestLaunch`); `-preferences` only opens it.
        .onAppear {
            guard SelfTestLaunch.requested || FeatureTestLaunch.requested
                    || ProcessInfo.processInfo.arguments.contains("-preferences") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showPreferences = true }
        }
        #endif
    }

    private var canUndo: Bool {
        // Held while a sculpt stroke is down, or points are being dragged,
        // too (BpySession.gestureHold).
        !session.isRunning && session.gestureHold == nil
            && (session.usesRealBlender ? session.backendCanUndo : undo.canUndo)
    }

    private var canRedo: Bool {
        !session.isRunning && session.gestureHold == nil
            && (session.usesRealBlender ? session.backendCanRedo : undo.canRedo)
    }

    private func historyButton(_ label: String, icon: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(BTheme.text.opacity(enabled ? 1 : 0.35))
                .frame(width: compact ? 38 : 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }

    /// The workspace tabs.
    ///
    /// Eleven tabs plus the menus and the scene selectors do not fit across a
    /// portrait iPad, and the strip used to share one scroll view with the
    /// menus — where a greedy `Spacer` meant it was squeezed and clipped rather
    /// than scrolled, so Scripting simply could not be reached.
    ///
    /// It now scrolls on its own, and the active tab is always brought into
    /// view, so switching workspaces from a menu never leaves you looking at a
    /// strip that does not show where you are.
    @ViewBuilder
    private var workspaceTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(Workspace.visible, id: \.self) { ws in
                        workspaceTab(ws).id(ws)
                    }
                    // Blender's "add workspace" tab.
                    Text("+")
                        .font(BTheme.Font.ui(14))
                        .foregroundStyle(BTheme.textDim.opacity(0.5))
                        .padding(.horizontal, 9)
                        .frame(height: BTheme.Metric.topbarHeight - 5)
                        .background(BTheme.tabInactive)
                        .clipShape(UnevenRoundedRectangle(
                            topLeadingRadius: 5, bottomLeadingRadius: 0,
                            bottomTrailingRadius: 0, topTrailingRadius: 5))
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            // Fading the edges is the only hint that the strip runs past them:
            // scroll indicators do not show on a bar this short.
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: 0.02),
                                       .init(color: .black, location: 0.98),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
            .onAppear { proxy.scrollTo(workspace, anchor: .center) }
            .onChange(of: workspace) { _, ws in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ws, anchor: .center) }
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    /// One workspace tab. Split out because the inline expression was complex
    /// enough that the type-checker resolved ForEach to its Binding overload.
    @ViewBuilder
    private func workspaceTab(_ ws: Workspace) -> some View {
        let selected: Bool = (workspace == ws)
        let enabled: Bool = ws.isImplemented
        // Blender fills every tab, not only the active one — the active tab is
        // lighter, and a hairline gap separates them.
        let fill: Color = selected ? BTheme.tabActive : BTheme.tabInactive
        let titleColour: Color = selected ? BTheme.title
                                          : BTheme.textDim.opacity(enabled ? 0.95 : 0.6)
        Button {
            if enabled { workspace = ws }
        } label: {
            Text(ws.rawValue)
                .font(BTheme.Font.ui(12, weight: selected ? .medium : .regular))
                .foregroundStyle(titleColour)
                .padding(.horizontal, 10)
                .frame(height: BTheme.Metric.topbarHeight - 4)
                .background(fill)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: 5, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0, topTrailingRadius: 5))
        }
        .buttonStyle(.plain)
                .hoverEffect(.highlight)
        .disabled(!enabled)
        .help(enabled ? ws.rawValue : ws.requirement)
    }

}

/// What the last run did, where it can be seen from either tab.
///
/// The Scripting tab had no sign a script was running beyond a disabled Run
/// button, and a failed run said so in orange in the far corner of the
/// preview. Both belong in one place, and the top bar is the one place on
/// screen whichever tab is open — a script that fails while you are looking at
/// the 3D View is still worth knowing about.
struct RunStatusPill: View {
    var session: BpySession

    var body: some View {
        HStack(spacing: 7) {
            if session.isRunning {
                ProgressView().controlSize(.small).tint(BTheme.active)
                    .scaleEffect(0.7).frame(width: 12, height: 12)
                // An operation names itself ("Add UV Sphere", "Exporting
                // glTF 2.0"); a script or a console line is "Running".
                Text(session.runKind == .operation ? (session.workLabel ?? "Working") : "Running")
                    .foregroundStyle(BTheme.text)
                    .lineLimit(1)
                Text(String(format: "%.1f s", session.runElapsed))
                    .font(BTheme.Font.mono(11)).foregroundStyle(BTheme.textDim).fixedSize()
            } else if let run = session.lastRun {
                Circle().fill(run.succeeded ? BTheme.textDim : BTheme.error)
                    .frame(width: 6, height: 6)
                if run.succeeded {
                    Text(run.lines == 1 ? "Ran 1 line" : "Ran \(run.lines) lines")
                        .foregroundStyle(BTheme.text).lineLimit(1).fixedSize()
                    Text(run.timing).font(BTheme.Font.mono(11)).foregroundStyle(BTheme.textDim).fixedSize()
                } else if let line = run.errorLine {
                    Text("Stopped at line \(line)").foregroundStyle(BTheme.error).lineLimit(1).fixedSize()
                    Text(run.timing).font(BTheme.Font.mono(11)).foregroundStyle(BTheme.textDim).fixedSize()
                } else {
                    // "Nothing to run — the editor is empty." and its kind:
                    // no line to point at, so the sentence is the status.
                    Text(run.error ?? "Run failed").foregroundStyle(BTheme.error).lineLimit(1)
                }
            } else {
                Circle().fill(BTheme.textDim).frame(width: 6, height: 6)
                Text("Ready").foregroundStyle(BTheme.textDim)
            }
        }
        .font(BTheme.Font.ui(12))
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(BTheme.header)
        .clipShape(Capsule())
        .overlay {
            Capsule().strokeBorder(failed ? BTheme.error.opacity(0.45) : BTheme.outline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var failed: Bool { !session.isRunning && session.lastRun?.succeeded == false }
}
