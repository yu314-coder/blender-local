import SwiftUI

/// Blender's Timeline, docked under the 3D View as Blender's Layout workspace
/// docks it. Shown from More ▸ Timeline or Animation ▸ Timeline; the dock
/// around it (AnimationDock.swift) owns playback and the keyboard.
///
/// The header follows `playback_controls` in Blender 5.2.1's
/// scripts/startup/bl_ui/space_time.py, left to right: the View and Marker
/// menus — with the Dope Sheet's Select and Key menus beside them, whose keys
/// the Timeline answers in Blender too — the Playback popover, the record
/// button and its popover, the transport, then the current frame, the
/// preview-range toggle and the range. Two buttons are added for a screen
/// with no I key: Insert and Delete Keyframe, which Blender keeps in the Dope
/// Sheet's Keying popover. The body is the scrubbing strip with its numbers
/// and playhead box (time_scrub_ui.cc) over the summary of keys, with the
/// frames outside the range darkened (anim_draw.cc), and the markers' row
/// along the bottom (anim_markers.cc).
///
/// Nothing here holds animation state. Blender owns the frame, the range,
/// the keys and the markers; the mirror puts them in the scene, this draws
/// them, and every control goes through `TimelineDriver` (frames, playback)
/// or `TimelineController` (keys and markers, TimelineInput.swift).
struct TimelineView: View {
    var scene: BKScene
    var session: BpySession
    /// Asks before deleting keyframes, as Blender's Alt I does.
    var confirmDelete: () -> Void
    var close: () -> Void

    private let docked: TimelineDriver?
    private let dockedController: TimelineController?
    @State private var standalone = TimelineDriver()
    @State private var standaloneController = TimelineController()
    private var driver: TimelineDriver { docked ?? standalone }
    private var controller: TimelineController { dockedController ?? standaloneController }

    static let scrubHeight = TimelineController.scrubHeight
    static let keysHeight = TimelineController.keysHeight

    init(scene: BKScene, session: BpySession, driver: TimelineDriver, controller: TimelineController,
         confirmDelete: @escaping () -> Void, close: @escaping () -> Void) {
        self.scene = scene
        self.session = session
        self.docked = driver
        self.dockedController = controller
        self.confirmDelete = confirmDelete
        self.close = close
    }

    /// Without a dock: a driver of its own, which moves the frame and changes
    /// settings but has no bridge to key with.
    init(scene: BKScene, session: BpySession) {
        self.scene = scene
        self.session = session
        self.docked = nil
        self.dockedController = nil
        self.confirmDelete = {}
        self.close = {}
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .overlay(alignment: .leading) { TimelineModalBar(controller: controller, state: controller.state) }
            TimelineBody(scene: scene, driver: driver, controller: controller, state: controller.state)
        }
        .background(TimelineColours.back)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1)
        }
        .disabled(session.isRunning)
        .onAppear {
            if docked == nil {
                standalone.bind(scene: scene, session: session, bridge: nil)
                standaloneController.bind(scene: scene, session: session, bridge: nil, driver: standalone)
            }
        }
    }

    // MARK: header

    private var header: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(BTheme.textDim)
                        .padding(.leading, 4)
                        .accessibilityHidden(true)
                    TimelineHeaderMenu(id: "TIME_MT_view", controller: controller, scene: scene)
                    TimelineHeaderMenu(id: "DOPESHEET_MT_select", controller: controller, scene: scene)
                    if controller.state.showMarkers {
                        TimelineHeaderMenu(id: "DOPESHEET_MT_marker", controller: controller, scene: scene)
                    }
                    TimelineHeaderMenu(id: "DOPESHEET_MT_key", controller: controller, scene: scene)
                    playbackMenu
                    selectionDelete
                    Spacer(minLength: 16)
                    TimelineAutoKeying(scene: scene, driver: driver)
                    keyingButtons
                    TimelineTransport(scene: scene, driver: driver)
                    Spacer(minLength: 16)
                    TimelineCurrentFrame(scene: scene, driver: driver)
                    TimelineRange(scene: scene, driver: driver)
                    closeButton
                }
                .padding(.horizontal, 6)
                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
        }
        .frame(height: BTheme.Metric.headerHeight)
    }

    /// TIME_PT_playback, as much of it as applies: the loop mode. Playback
    /// always drops frames rather than slow down, whatever the scene's Sync
    /// says, and the menu says so.
    private var playbackMenu: some View {
        Menu("Playback") {
            Picker("Loop", selection: Binding(get: { scene.animation.loopMode },
                                              set: { driver.setLoopMode($0) })) {
                ForEach(PlaybackLoopMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            Divider()
            Text("Sync: Frame Dropping").disabled(true)
            Text("Frame Rate: \(Self.rate(scene.animation.fps)) fps").disabled(true)
        }
        .menuStyle(BlenderMenuStyle())
    }

    static func rate(_ fps: Double) -> String {
        fps.rounded() == fps ? String(Int(fps)) : String(format: "%.2f", fps)
    }

    private var keyingButtons: some View {
        HStack(spacing: 1) {
            TimelineButton(label: "Insert Keyframe", action: { driver.insertKeyframe() }) {
                Image(systemName: "key.fill").font(.system(size: 11))
            }
            TimelineButton(label: "Delete Keyframe", action: confirmDelete) {
                Image(systemName: "key.slash").font(.system(size: 11))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
    }

    /// What is selected can be deleted from the header: the keys, or with
    /// none selected the selected markers.
    @ViewBuilder private var selectionDelete: some View {
        if scene.timelineKeys.contains(where: \.selected) {
            trash("Delete Keyframes") { controller.perform(.delete) }
        } else if controller.state.showMarkers, scene.animation.markers.contains(where: \.selected) {
            trash("Delete Marker") { controller.askDeleteMarkers() }
        }
    }

    private func trash(_ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            HStack(spacing: 5) {
                Image(systemName: "trash").font(.system(size: 12, weight: .semibold))
                if UIDevice.current.userInterfaceIdiom != .phone {
                    Text(label).font(BTheme.Font.ui(12)).lineLimit(1)
                }
            }
            .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(BTheme.textDim)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        // The app's own way to put the Timeline away; Blender closes an area.
        .accessibilityLabel("Close Area")
    }
}

// MARK: - Colours

/// The default theme's Timeline colours, as Blender 5.2.1 reports them from
/// `bpy.context.preferences.themes[0]`, and the shading its drawing code
/// applies to them.
enum TimelineColours {
    /// `dopesheet_editor.space.back`
    static let back = Color(hex: 0x303030)
    /// `regions.scrubbing.back` — TH_TIME_SCRUB_BACKGROUND
    static let scrubBack = Color(hex: 0x1D1D1D)
    /// `regions.scrubbing.text` — TH_TIME_SCRUB_TEXT
    static let scrubText = Color(hex: 0x808080)
    /// `common.anim.playhead` — TH_CFRAME
    static let playhead = Color(hex: 0x4772B3)
    /// `dopesheet_editor.space.header_text_hi` — TH_HEADER_TEXT_HI
    static let playheadText = Color(hex: 0xFFFFFF)
    /// `dopesheet_editor.grid`
    static let grid = Color(hex: 0x161616)
    /// ANIM_draw_framerange: TH_BACK shaded -25, its alpha lowered by 100.
    static let outsideRange = Color(hex: 0x171717).opacity(155.0 / 255.0)
    /// …and a line at each end in TH_BACK shaded -60, which clamps to black.
    static let rangeLine = Color(hex: 0x000000)
    /// ANIM_draw_previewrange: TH_ANIM_PREVIEW_RANGE (#A14D0066) shaded -25,
    /// its alpha lowered by 30.
    static let previewCurtain = Color(hex: 0x883400).opacity(72.0 / 255.0)
    /// `common.anim.keyframe` and `keyframe_selected`, drawn with
    /// `dopesheet_editor.keyframe_border`.
    static let key = Color(hex: 0xBFBFBF)
    static let keySelected = Color(hex: 0xFFBE33)
    static let keyBorder = Color(hex: 0x000000)
    /// `user_interface.wcol_toggle.inner_sel`: a toggle that is on.
    static let toggleOn = Color(hex: 0x4772B3)
    /// `user_interface.wcol_num.inner_sel`: a number field being edited.
    static let fieldActive = Color(hex: 0x222222)
    /// `user_interface.icon_autokey`, "Auto Keying Indicator": the colour
    /// RECORD_ON's themed dot is drawn in.
    static let autoKey = Color(hex: 0xAB3C48)

    /// `common.anim.keyframe_*` and their `_selected`, one pair a key type
    /// (`draw_keyframe_shape`).
    static func key(_ type: KeyframeType, selected: Bool) -> Color {
        switch type {
        case .keyframe: return selected ? keySelected : key
        case .breakdown: return Color(hex: selected ? 0x54BFED : 0xB3DBE8)
        case .movingHold: return Color(hex: selected ? 0xFFAF23 : 0x808080)
        case .extreme: return Color(hex: selected ? 0xF28080 : 0xE8B3CC)
        case .jitter: return Color(hex: selected ? 0x61C042 : 0x94E575)
        case .generated: return Color(hex: selected ? 0xA28962 : 0x585858)
        }
    }

    /// `regions.scrubbing.time_marker` and `time_marker_selected`
    /// (TH_TIME_MARKER_LINE): white at half and at full strength.
    static func marker(selected: Bool) -> Color { Color.white.opacity(selected ? 1 : 0x80 / 255.0) }

    /// A box being drawn, as the 3D View draws its own.
    static let box = BTheme.select
}

// MARK: - Controls

/// One of the header's buttons: `wcol_regular`, or `wcol_toggle` when on.
/// Grouped buttons sit 1 point apart and share rounded ends, the way Blender
/// draws an aligned row.
private struct TimelineButton<Content: View>: View {
    var label: String
    /// Blender's name for the property that sets this button's direction,
    /// when it is set ("Last Frame", "Next Keyframe", "Play in Reverse"):
    /// Blender's tooltip names the operator alone, the same both ways.
    var value: String? = nil
    var enabled = true
    var on = false
    var width: CGFloat = 30
    var action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(on ? Color.white : BTheme.text.opacity(enabled ? 1 : 0.3))
                .frame(width: width, height: 26)
                .background(on ? TimelineColours.toggleOn : BTheme.widget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .help(label)
    }
}

/// PREV_KEYFRAME and NEXT_KEYFRAME: a key with an arrow pointing the way.
private struct KeyframeJumpIcon: View {
    var next: Bool

    var body: some View {
        HStack(spacing: 1) {
            if !next { Image(systemName: "arrowtriangle.left.fill").font(.system(size: 6)) }
            Image(systemName: "diamond.fill").font(.system(size: 9))
            if next { Image(systemName: "arrowtriangle.right.fill").font(.system(size: 6)) }
        }
    }
}

/// RECORD_OFF is a ring in white at 60%; RECORD_ON a filled dot inside a
/// ring at 80% (release/datafiles/icons_svg).
private struct RecordIcon: View {
    var on: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.white.opacity(on ? 0.8 : 0.6), lineWidth: 1.2)
            if on {
                Circle().fill(TimelineColours.autoKey).padding(2.6)
            }
        }
        .frame(width: 12, height: 12)
    }
}

/// The record button — `tool_settings.use_keyframe_insert_auto` — and
/// TIME_PT_auto_keyframing beside it, dimmed while auto keying is off.
private struct TimelineAutoKeying: View {
    var scene: BKScene
    var driver: TimelineDriver

    var body: some View {
        let on = scene.animation.autoKey
        HStack(spacing: 1) {
            TimelineButton(label: "Auto Keying", on: on, action: { driver.setAutoKeying(!on) }) {
                RecordIcon(on: on)
            }
            Menu {
                Picker("Auto-Keying Mode", selection: Binding(get: { scene.animation.autoKeyReplace },
                                                              set: { driver.setAutoKeyingReplace($0) })) {
                    Text("Add & Replace").tag(false)
                    Text("Replace").tag(true)
                }
                .pickerStyle(.inline)
                // A preference in Blender, and the one that decides whether
                // auto keying keys anything not already animated; there is no
                // Preferences editor here to find it in.
                Toggle("Only Insert Available", isOn: Binding(get: { scene.animation.onlyInsertAvailable },
                                                              set: { driver.setOnlyInsertAvailable($0) }))
                BUnavailable("Only Active Keying Set")
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(BTheme.text.opacity(on ? 1 : 0.5))
                    .frame(width: 18, height: 26)
                    .background(BTheme.widget)
            }
            .accessibilityLabel("Auto Keyframing")
        }
        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
    }
}

/// Jump to Endpoint, Jump to Keyframe, Play Animation backwards and forwards —
/// or its pause, which Blender draws twice as wide in place of both play
/// buttons while playing.
private struct TimelineTransport: View {
    var scene: BKScene
    var driver: TimelineDriver

    var body: some View {
        let previous = scene.keyframeJumpTarget(next: false) != nil
        let next = scene.keyframeJumpTarget(next: true) != nil
        HStack(spacing: 1) {
            // Blender's tooltips: each operator's name, the same both ways.
            TimelineButton(label: "Jump to Endpoint", action: { driver.jumpToEndpoint(end: false) }) {
                Image(systemName: "backward.end.fill").font(.system(size: 10))
            }
            TimelineButton(label: "Jump to Keyframe", enabled: previous,
                           action: { driver.jumpToKeyframe(next: false) }) {
                KeyframeJumpIcon(next: false)
            }
            if driver.isPlaying {
                TimelineButton(label: "Play Animation", width: 61, action: { driver.pause() }) {
                    Image(systemName: "pause.fill").font(.system(size: 10))
                }
            } else {
                TimelineButton(label: "Play Animation", value: "Play in Reverse", action: { driver.play(reverse: true) }) {
                    Image(systemName: "play.fill").font(.system(size: 10)).scaleEffect(x: -1, y: 1)
                }
                TimelineButton(label: "Play Animation", action: { driver.play() }) {
                    Image(systemName: "play.fill").font(.system(size: 10))
                }
            }
            TimelineButton(label: "Jump to Keyframe", value: "Next Keyframe", enabled: next,
                           action: { driver.jumpToKeyframe(next: true) }) {
                KeyframeJumpIcon(next: true)
            }
            TimelineButton(label: "Jump to Endpoint", value: "Last Frame", action: { driver.jumpToEndpoint(end: true) }) {
                Image(systemName: "forward.end.fill").font(.system(size: 10))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
    }
}

/// `scene.frame_current`, in its own view so a frame change redraws only this.
private struct TimelineCurrentFrame: View {
    var scene: BKScene
    var driver: TimelineDriver

    var body: some View {
        TimelineNumberField(label: "", value: scene.frameCurrent, width: 62,
                            onDrag: { driver.scrub(to: $0) },
                            onCommit: { frame in
                                driver.scrub(to: frame)
                                driver.flushPendingFrame()
                            })
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            .accessibilityLabel("Current Frame")
    }
}

/// The preview-range toggle, then Start and End — the preview range's while
/// it is on, as Blender's header swaps them.
private struct TimelineRange: View {
    var scene: BKScene
    var driver: TimelineDriver

    var body: some View {
        let a = scene.animation
        HStack(spacing: 6) {
            TimelineButton(label: "Use Preview Range", on: a.usePreviewRange,
                           action: { driver.setUsePreviewRange(!a.usePreviewRange) }) {
                Image(systemName: "stopwatch").font(.system(size: 11))
            }
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            HStack(spacing: 1) {
                if a.usePreviewRange {
                    TimelineNumberField(label: "Start", value: a.previewStart, width: 86,
                                        onCommit: { driver.setPreviewStart($0) })
                        .accessibilityLabel("Preview Range Start Frame")
                    TimelineNumberField(label: "End", value: a.previewEnd, width: 86,
                                        onCommit: { driver.setPreviewEnd($0) })
                        .accessibilityLabel("Preview Range End Frame")
                } else {
                    TimelineNumberField(label: "Start", value: scene.frameStart, width: 86,
                                        onCommit: { driver.setFrameStart($0) })
                        .accessibilityLabel("Start Frame")
                    TimelineNumberField(label: "End", value: scene.frameEnd, width: 86,
                                        onCommit: { driver.setFrameEnd($0) })
                        .accessibilityLabel("End Frame")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        }
    }
}

/// Blender's integer field (`wcol_num`): drag across it to change the value,
/// tap it to type one. A drag shows its value as it goes and is kept when the
/// finger lifts, so it is one undo step rather than one per frame of the drag.
private struct TimelineNumberField: View {
    var label: String
    var value: Int
    var width: CGFloat
    /// Called as a drag changes the value, for a field the scene follows live.
    var onDrag: ((Int) -> Void)? = nil
    /// The value to keep, once a drag or an edit ends.
    var onCommit: (Int) -> Void

    @State private var dragStart: Int?
    @State private var dragValue: Int?
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            if editing {
                TextField("", text: $text)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.center)
                    .font(BTheme.Font.mono(11))
                    .foregroundStyle(Color.white)
                    .focused($focused)
                    .onSubmit(finishTyping)
                    .padding(.horizontal, 4)
                    .onAppear { DispatchQueue.main.async { focused = true } }
            } else {
                HStack(spacing: 4) {
                    if !label.isEmpty {
                        Text(label).foregroundStyle(BTheme.textDim)
                    }
                    Text(verbatim: "\(dragValue ?? value)")
                        .monospacedDigit()
                        .foregroundStyle(dragStart == nil ? BTheme.text : Color.white)
                }
                .font(BTheme.Font.ui(11))
                .lineLimit(1)
            }
        }
        .frame(width: width, height: 26)
        .background(editing || dragStart != nil ? TimelineColours.fieldActive : BTheme.widget)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !editing else { return }
            text = String(value)
            editing = true
        }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { g in
                    guard !editing else { return }
                    let base = dragStart ?? value
                    if dragStart == nil { dragStart = value }
                    let next = base + Int((g.translation.width / 4).rounded(.towardZero))
                    if next != dragValue {
                        dragValue = next
                        onDrag?(next)
                    }
                }
                .onEnded { _ in
                    let final = dragValue
                    dragStart = nil
                    dragValue = nil
                    if let final { onCommit(final) }
                }
        )
        .onChange(of: focused) { _, isFocused in
            if !isFocused, editing { finishTyping() }
        }
        .accessibilityValue(Text(verbatim: "\(value)"))
    }

    private func finishTyping() {
        guard editing else { return }
        editing = false
        if let typed = Int(text.trimmingCharacters(in: .whitespaces)) { onCommit(typed) }
    }
}

// MARK: - Menus

/// One of the Timeline's header menus, built from Blender's rows
/// (`TimelineMenus`): View, Select, Marker and Key.
private struct TimelineHeaderMenu: View {
    var id: String
    var controller: TimelineController
    var scene: BKScene

    var body: some View {
        Menu(TimelineMenus.title(id)) {
            TimelineMenuContent(id: id, controller: controller, scene: scene)
        }
        .menuStyle(BlenderMenuStyle())
    }
}

/// A menu's rows as SwiftUI's menu draws them: a heading starts a section, a
/// submenu is a menu inside it, a toggle shows its tick, a row Blender has
/// and the app does not is greyed.
private struct TimelineMenuContent: View {
    var id: String
    var controller: TimelineController
    var scene: BKScene

    var body: some View {
        let rows = TimelineMenus.rows(id, usePreviewRange: scene.animation.usePreviewRange)
        ForEach(Array(sections(rows).enumerated()), id: \.offset) { _, section in
            if let heading = section.heading {
                Section(heading) { rowViews(section.rows) }
            } else {
                rowViews(section.rows)
            }
        }
    }

    private func sections(_ rows: [TimelineMenuRow]) -> [(heading: String?, rows: [TimelineMenuRow])] {
        var out: [(heading: String?, rows: [TimelineMenuRow])] = [(nil, [])]
        for row in rows {
            if row.kind == .heading { out.append((row.title, [])) } else { out[out.count - 1].rows.append(row) }
        }
        return out.filter { $0.heading != nil || !$0.rows.isEmpty }
    }

    @ViewBuilder
    private func rowViews(_ rows: [TimelineMenuRow]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            switch row.kind {
            case .separator:
                Divider()
            case .heading:
                EmptyView()
            case .unavailable:
                BUnavailable(row.title)
            case .submenu(let sub):
                Menu(row.title) {
                    TimelineMenuContent(id: sub, controller: controller, scene: scene)
                }
            case .action(let action):
                Button(row.title) { controller.perform(action) }
            case .interface(let name):
                if controller.isToggle(name) {
                    Toggle(row.title, isOn: Binding(get: { controller.checked(name) },
                                                    set: { _ in controller.interface(name) }))
                } else {
                    Button(row.title) { controller.interface(name) }
                }
            }
        }
    }
}

/// G, S and Shift+D's line, where Blender writes it in the header, with
/// Cancel and Confirm for a finger. In a view of its own: it changes with
/// every sample of the drag.
private struct TimelineModalBar: View {
    var controller: TimelineController
    var state: TimelineViewState

    var body: some View {
        if let header = state.header {
            HStack(spacing: 8) {
                Text(verbatim: header)
                    .font(BTheme.Font.mono(11))
                    .foregroundStyle(BTheme.text)
                    .lineLimit(1)
                if controller.modal != nil {
                    Button("Cancel") { controller.cancelModal() }
                        .buttonStyle(.bordered)
                    Button("Confirm") { controller.confirmModal() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .font(BTheme.Font.ui(11))
            .padding(.horizontal, 10)
            // Over the menus, as Blender's header shows the line in their place.
            .frame(minWidth: 470, maxHeight: .infinity, alignment: .leading)
            .background(TimelineColours.back)
        }
    }
}

// MARK: - Body

/// The scrubbing strip along the top, the keys under it and the markers along
/// the bottom, over the view that takes their touches and keys.
private struct TimelineBody: View {
    var scene: BKScene
    var driver: TimelineDriver
    var controller: TimelineController
    var state: TimelineViewState

    var body: some View {
        let height = TimelineController.scrubHeight + TimelineController.keysHeight
            + (state.showMarkers ? TimelineController.markersHeight : 0)
        GeometryReader { geo in
            let window = state.shownWindow(for: scene, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                TimelineKeyLayer(scene: scene, controller: controller, state: state, window: window)
                if state.showMarkers {
                    TimelineMarkerLayer(scene: scene, state: state, window: window)
                }
                TimelineScrubNumbers(scene: scene, state: state, window: window)
                TimelinePlayhead(scene: scene, state: state, window: window)
                TimelineInputLayer(controller: controller)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { place(geo) }
            .onChange(of: geo.size) { _, _ in place(geo) }
            .onChange(of: geo.frame(in: .named("bk-layout")).origin) { _, _ in place(geo) }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(Text(verbatim: "Frame \(scene.frameCurrent)"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: driver.offset(1)
            case .decrement: driver.offset(-1)
            @unknown default: break
            }
        }
    }

    private func place(_ geo: GeometryProxy) {
        controller.bodySize = geo.size
        // The workspace's own space, which its pop-up menus are drawn in.
        controller.bodyOrigin = geo.frame(in: .named("bk-layout")).origin
    }
}

/// The grid, the range, a diamond per column of keys in its type's size and
/// colours, a move's preview and a box. Redrawn when the keys, the range or
/// a gesture change, not when the frame does.
private struct TimelineKeyLayer: View {
    var scene: BKScene
    var controller: TimelineController
    var state: TimelineViewState
    var window: TimelineWindow

    var body: some View {
        let start = scene.frameStart
        let end = scene.frameEnd
        let a = scene.animation
        let preview: (Int, Int)? = a.usePreviewRange ? (a.previewStart, a.previewEnd) : nil
        let keys = shownKeys()
        let box = state.box
        let lines = window.numbered(step: TimelineScrubNumbers.step(window: window, fps: a.fps,
                                                                     seconds: state.showSeconds))
        let scrub = TimelineController.scrubHeight
        Canvas { context, size in
            let full = CGRect(origin: .zero, size: size)
            context.fill(Path(full), with: .color(TimelineColours.back))

            for f in lines {
                let x = window.x(Double(f)).rounded()
                context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                             with: .color(TimelineColours.grid))
            }

            // ANIM_draw_framerange.
            let xs = window.x(Double(start))
            let xe = window.x(Double(end))
            if start < end {
                context.fill(Path(CGRect(x: 0, y: 0, width: max(xs, 0), height: size.height)),
                             with: .color(TimelineColours.outsideRange))
                context.fill(Path(CGRect(x: xe, y: 0, width: max(size.width - xe, 0), height: size.height)),
                             with: .color(TimelineColours.outsideRange))
            } else {
                context.fill(Path(full), with: .color(TimelineColours.outsideRange))
            }
            for x in [xs, xe] {
                context.fill(Path(CGRect(x: x.rounded() - 0.5, y: 0, width: 1, height: size.height)),
                             with: .color(TimelineColours.rangeLine))
            }

            // ANIM_draw_previewrange.
            if let preview {
                let ps = window.x(Double(preview.0))
                let pe = window.x(Double(preview.1))
                if preview.0 < preview.1 {
                    context.fill(Path(CGRect(x: 0, y: 0, width: max(ps, 0), height: size.height)),
                                 with: .color(TimelineColours.previewCurtain))
                    context.fill(Path(CGRect(x: pe, y: 0, width: max(size.width - pe, 0), height: size.height)),
                                 with: .color(TimelineColours.previewCurtain))
                } else {
                    context.fill(Path(full), with: .color(TimelineColours.previewCurtain))
                }
            }

            // The box being drawn, over the keys' row.
            if let box {
                let rect = CGRect(x: min(box.0, box.1), y: scrub, width: abs(box.1 - box.0),
                                  height: TimelineController.keysHeight)
                context.fill(Path(rect), with: .color(TimelineColours.box.opacity(0.14)))
                context.stroke(Path(rect), with: .color(TimelineColours.box), lineWidth: 1)
            }

            // The summary: a diamond per column, in the middle of the key
            // row, unselected under selected.
            let y = scrub + TimelineController.keysHeight / 2
            for pass in [false, true] {
                for key in keys where key.selected == pass {
                    let r: CGFloat = 6 * key.type.size
                    let x = window.x(Double(key.frame))
                    guard x > -r, x < size.width + r else { continue }
                    var diamond = Path()
                    diamond.move(to: CGPoint(x: x, y: y - r))
                    diamond.addLine(to: CGPoint(x: x + r, y: y))
                    diamond.addLine(to: CGPoint(x: x, y: y + r))
                    diamond.addLine(to: CGPoint(x: x - r, y: y))
                    diamond.closeSubpath()
                    context.fill(diamond, with: .color(TimelineColours.key(key.type, selected: key.selected)))
                    context.stroke(diamond, with: .color(TimelineColours.keyBorder), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The columns, where a drag or G would leave them.
    private func shownKeys() -> [TimelineKey] {
        let keys = scene.timelineKeys
        switch state.preview {
        case .keys(let raw, let duplicate, let inverted):
            return TimelinePreview.moved(keys, raw: raw, snap: controller.editor.snap, inverted: inverted,
                                         duplicate: duplicate)
        case .scale(let factor, let inverted):
            return TimelinePreview.scaled(keys, factor: factor, pivot: Double(scene.frameCurrent),
                                          snap: controller.editor.snap, inverted: inverted)
        default:
            return keys
        }
    }
}

/// The markers along the bottom, as `ED_markers_draw` draws them: the strip,
/// a dashed line up from each, its triangle — filled when selected — and its
/// name beside it, raised for the selected one and the one the current frame
/// is at.
private struct TimelineMarkerLayer: View {
    var scene: BKScene
    var state: TimelineViewState
    var window: TimelineWindow

    var body: some View {
        let placed = TimelineMarkerLayout.place(scene.animation.markers, current: scene.frameCurrent)
        let (moved, duplicate) = movement
        let strip = TimelineController.markersHeight
        let scrub = TimelineController.scrubHeight
        Canvas { context, size in
            let bottom = size.height
            context.fill(Path(CGRect(x: 0, y: bottom - strip, width: size.width, height: strip)),
                         with: .color(TimelineColours.scrubBack))
            for p in placed {
                var frames = [(p.marker.frame + (p.marker.selected ? moved : 0), p.marker.selected)]
                if duplicate && p.marker.selected { frames.append((p.marker.frame, false)) }
                for (frame, selected) in frames {
                    let x = window.x(Double(frame)).rounded()
                    guard x > -200, x < size.width + 20 else { continue }
                    let colour = TimelineColours.marker(selected: selected)
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: scrub))
                    line.addLine(to: CGPoint(x: x, y: bottom - 15))
                    context.stroke(line, with: .color(colour), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    // ICON_MARKER / ICON_MARKER_HLT: a triangle pointing up.
                    var tri = Path()
                    tri.move(to: CGPoint(x: x, y: bottom - 15))
                    tri.addLine(to: CGPoint(x: x + 6, y: bottom - 6))
                    tri.addLine(to: CGPoint(x: x - 6, y: bottom - 6))
                    tri.closeSubpath()
                    if selected {
                        context.fill(tri, with: .color(colour))
                    } else {
                        context.stroke(tri, with: .color(colour), lineWidth: 1.2)
                    }
                    let name = p.marker.shownName
                    guard !name.isEmpty else { continue }
                    let elevated = p.elevated || selected
                    let left = x + 9
                    var end = size.width
                    if !elevated, let next = p.nameEnd { end = window.x(next + Double(selected ? moved : 0)) - 4 }
                    guard end - left > 8 else { continue }
                    let text = context.resolve(Text(verbatim: name).font(BTheme.Font.ui(10)).foregroundStyle(colour))
                    let y = bottom - strip / 2 - (elevated ? 5 : 0) - 2
                    context.drawLayer { layer in
                        layer.clip(to: Path(CGRect(x: left, y: 0, width: end - left, height: size.height)))
                        layer.draw(text, at: CGPoint(x: left, y: y), anchor: .leading)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// A marker drag's frames, and whether it is Shift+D's copies.
    private var movement: (Int, Bool) {
        if case .markers(let delta, let duplicate) = state.preview { return (delta, duplicate) }
        return (0, false)
    }
}

/// The scrubbing strip along the top, with its frame numbers — or, with Use
/// Timecode, the time (`view2d_draw_scale_x`, `frame_to_time_string`).
private struct TimelineScrubNumbers: View {
    var scene: BKScene
    var state: TimelineViewState
    var window: TimelineWindow

    /// Blender's step: from the scene's rate as the base, at least the grid's
    /// 45 points and the widest label apart.
    static func step(window: TimelineWindow, fps: Double, seconds: Bool) -> Int {
        let base = max(Int(fps.rounded()), 1)
        let ends = [abs(window.first), abs(window.last)]
        let labels = ends.map { f in seconds ? Timecode.label(frame: f, step: 1, fps: fps) : "\(Int(f))" }
        return window.step(base: base, minimumDistance: TimelineGrid.minimumDistance(labels: labels))
    }

    var body: some View {
        let fps = scene.animation.fps
        let seconds = state.showSeconds
        let step = Self.step(window: window, fps: fps, seconds: seconds)
        let height = TimelineController.scrubHeight
        Canvas { context, size in
            context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: height)),
                         with: .color(TimelineColours.scrubBack))
            for f in window.numbered(step: step) {
                let label = seconds ? Timecode.label(frame: Double(f), step: step, fps: fps) : "\(f)"
                context.draw(Text(verbatim: label)
                                .font(BTheme.Font.ui(10))
                                .foregroundStyle(TimelineColours.scrubText),
                             at: CGPoint(x: window.x(Double(f)), y: height / 2))
            }
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

/// ANIM_draw_cfra's line, and the playhead box with the frame — or the time,
/// with Use Timecode (`get_current_time_str`) — in it.
private struct TimelinePlayhead: View {
    var scene: BKScene
    var state: TimelineViewState
    var window: TimelineWindow

    var body: some View {
        let subframe = scene.animation.subframe
        let frame = Double(scene.frameCurrent) + Double(subframe)
        let x = window.x(frame)
        let label = state.showSeconds ? Timecode.playhead(frame: frame, fps: scene.animation.fps)
            : subframe == 0 ? "\(scene.frameCurrent)" : String(format: "%.1f", frame)
        let scrubHeight = TimelineController.scrubHeight
        GeometryReader { geo in
            if x >= -12, x <= geo.size.width + 12 {
                Rectangle()
                    .fill(TimelineColours.playhead)
                    .frame(width: 2, height: geo.size.height)
                    .position(x: x, y: geo.size.height / 2)
                Text(verbatim: label)
                    .font(BTheme.Font.ui(10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TimelineColours.playheadText)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 24, minHeight: scrubHeight - 4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(TimelineColours.playhead))
                    .fixedSize()
                    .position(x: min(max(x, 14), geo.size.width - 14), y: scrubHeight / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Footer

/// The playback controls as Blender 5's Dope Sheet carries them in its
/// footer (`playback_controls`, space_time.py): the Playback and Keying
/// popovers on the left, the record button and the transport in the middle,
/// then the current frame, the preview-range toggle and the range.
struct TimelineFooter: View {
    var scene: BKScene
    var driver: TimelineDriver
    /// Asks before deleting keyframes, as Blender's Alt I does.
    var confirmDelete: () -> Void

    var body: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Menu("Playback") {
                        Picker("Loop", selection: Binding(get: { scene.animation.loopMode },
                                                          set: { driver.setLoopMode($0) })) {
                            ForEach(PlaybackLoopMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        Divider()
                        Text("Sync: Frame Dropping").disabled(true)
                        Text("Frame Rate: \(TimelineView.rate(scene.animation.fps)) fps").disabled(true)
                    }
                    .menuStyle(BlenderMenuStyle())
                    // TIME_PT_keyframing_settings: the two key buttons.
                    Menu {
                        Button("Insert Keyframes") { driver.insertKeyframe() }
                        Button("Delete Keyframes", role: .destructive, action: confirmDelete)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "diamond.fill").font(.system(size: 8))
                                .foregroundStyle(TimelineColours.keySelected)
                            Text("Keying")
                        }
                    }
                    .menuStyle(BlenderMenuStyle())
                    Spacer(minLength: 16)
                    TimelineAutoKeying(scene: scene, driver: driver)
                    TimelineTransport(scene: scene, driver: driver)
                    Spacer(minLength: 16)
                    TimelineCurrentFrame(scene: scene, driver: driver)
                    TimelineRange(scene: scene, driver: driver)
                }
                .padding(.horizontal, 6)
                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
        }
        .frame(height: BTheme.Metric.headerHeight)
        .background(BTheme.header)
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
    }
}
