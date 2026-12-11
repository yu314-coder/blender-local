import SwiftUI
import UniformTypeIdentifiers

/// Blender's Video Sequencer, docked under the 3D View as the Timeline is:
/// the preview of the current frame on the left, the strips on their
/// channels beside it, and the active strip's settings on the right.
///
/// The strips and every change are Blender's (`_blenderkit_sequencer`): an
/// edit is Blender's own operator under a Sequencer, and the preview is the
/// frame its render pipeline makes of the strips.
///
/// Touch: drag the strip along the top to scrub, drag empty space to pan,
/// pinch to zoom, tap a strip to select it, drag it to move it in time and
/// between channels, drag an end of it to trim. The header's Extend
/// Selection button is Shift.
struct SequencerView: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var close: () -> Void

    @State private var state: SequencerState?
    @State private var menus: SequencerMenus?
    @State private var tick = 0
    @State private var window = AnimationEditorWindow()
    @State private var size = CGSize.zero
    @State private var gesture: Gesture?
    @State private var pinchStart: AnimationEditorWindow?
    @State private var framed = false
    @State private var extend = false
    @State private var duplicating = false
    @State private var driver = TimelineDriver()
    @State private var preview: UIImage?
    @State private var previewNote: String?
    @State private var importing: Media?
    @State private var showsStrip = true
    /// The active strip's settings as a sheet, where the editor is too narrow
    /// for them beside the strips.
    @State private var showsSheet = false
    private var narrow: Bool { size.width <= 420 }

    static let scrubHeight: CGFloat = 22
    static let rowHeight: CGFloat = 30
    static let gutter: CGFloat = 22

    private enum Media: String, Identifiable {
        case movie, sound, image
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            case .movie: return [.movie, .video]
            case .sound: return [.audio]
            case .image: return [.image]
            }
        }
    }

    private enum Gesture: Equatable {
        case scrub
        case pan(from: AnimationEditorWindow)
        case strip(name: String, side: SequencerSide, frames: Double, channels: Double)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !session.usesRealBlender {
                message("The Video Sequencer edits Blender's strips: the simulator's stand-in has none")
            } else if let state {
                HStack(spacing: 0) {
                    previewPane(state)
                    BEditorDivider(.vertical)
                    if state.strips.isEmpty {
                        message("Add a movie, a sound, an image, a colour or a text from the Add menu")
                    } else {
                        canvas(state)
                    }
                    if showsStrip, let strip = state.activeStrip, !narrow {
                        BEditorDivider(.vertical)
                        SequencerStripPanel(strip: strip, menus: menus, send: send)
                            .frame(width: 230)
                            .id(strip.name)
                    }
                }
            } else {
                message("Reading the strips from Blender…")
            }
        }
        .background(TimelineColours.back)
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
        .disabled(session.isRunning)
        .onAppear { driver.bind(scene: scene, session: session, bridge: bridge) }
        .sheet(isPresented: $showsSheet) {
            Group {
                if let strip = state?.activeStrip {
                    SequencerStripPanel(strip: strip, menus: menus, send: send).id(strip.name)
                } else {
                    BTheme.properties
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .preferredColorScheme(.dark)
        }
        .task(id: previewKey) { await renderPreview() }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importing?.types ?? [.data]) { result in
            let kind = importing
            importing = nil
            guard case .success(let url) = result, let kind else { return }
            add(kind, from: url)
        }
        #if DEBUG
        .task(id: state != nil) { await runDebugOps() }
        #endif
    }

    // MARK: Blender

    private struct RefreshKey: Equatable {
        var revision: Int
        var running: Bool
        var tick: Int
    }

    private var refreshKey: RefreshKey {
        RefreshKey(revision: session.backendRevision, running: session.isRunning, tick: tick)
    }

    private func read() {
        guard let bridge, session.usesRealBlender, !session.isRunning else { return }
        if menus == nil, let text = bridge.capture(SequencerBpy.menus) { menus = SequencerMenus.parse(text) }
        guard let text = bridge.capture(SequencerBpy.state), let parsed = SequencerState.parse(text) else { return }
        if parsed != state { state = parsed }
        if !framed, size.width > 40, !parsed.strips.isEmpty {
            framed = true
            frame(parsed, selectedOnly: false)
        }
    }

    private func send(_ command: MaterialBpy.Command) {
        _ = bridge?.run(command.call, undo: command.undo, executing: command.executed)
        tick &+= 1
    }

    private func frame(_ state: SequencerState, selectedOnly: Bool) {
        guard let frames = state.extent(selectedOnly: selectedOnly) else { return }
        var next = window
        next.fit(frames: frames, values: 0...1, size: CGSize(width: max(size.width - Self.gutter, 80), height: 100))
        next.frame0 -= Double(Self.gutter) / next.perFrame
        next.scroll = 0
        window = next
    }

    /// A picked file copied into Documents/Sequencer, where Blender can keep
    /// reading it, then added at the current frame.
    private func add(_ kind: Media, from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        guard let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent("Sequencer", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(url.lastPathComponent)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        var count = 1
        while manager.fileExists(atPath: target.path) {
            // The same file picked again is used where it is.
            if let size, (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == size { break }
            count += 1
            let stem = url.deletingPathExtension().lastPathComponent
            target = folder.appendingPathComponent("\(stem) \(count)").appendingPathExtension(url.pathExtension)
        }
        if !manager.fileExists(atPath: target.path) {
            do { try manager.copyItem(at: url, to: target) } catch {
                bridge?.showReport("Video Sequencer", error.localizedDescription)
                return
            }
        }
        switch kind {
        case .movie: send(SequencerBpy.addMovie(target.path))
        case .sound: send(SequencerBpy.addSound(target.path))
        case .image: send(SequencerBpy.addImage(target.path))
        }
    }

    // MARK: the preview

    private struct PreviewKey: Equatable {
        var state: SequencerState?
        var frame: Int
        var running: Bool
    }

    private var previewKey: PreviewKey {
        PreviewKey(state: state, frame: scene.frameCurrent, running: session.isRunning)
    }

    private static let previewPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("bk-sequencer-preview.png")

    /// The frame rendered once the strips and the frame have stopped changing.
    private func renderPreview() async {
        guard let bridge, let state, !state.strips.isEmpty, session.usesRealBlender else {
            preview = nil
            return
        }
        try? await Task.sleep(nanoseconds: 160_000_000)
        guard !Task.isCancelled, !session.isRunning else { return }
        let answer = bridge.capture(SequencerBpy.preview(path: Self.previewPath, width: 480))
        guard !Task.isCancelled else { return }
        if answer?.contains("BK_SEQ_PREVIEW") == true, let data = try? Data(contentsOf: URL(fileURLWithPath: Self.previewPath)),
           let image = UIImage(data: data) {
            preview = image
            previewNote = nil
        } else {
            previewNote = answer?.split(separator: "\n").last.map(String.init)
        }
    }

    private func previewPane(_ state: SequencerState) -> some View {
        let aspect = CGFloat(max(state.width, 1)) / CGFloat(max(state.height, 1))
        return ZStack {
            Color(hex: 0x1D1D1D)
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .padding(6)
                    .accessibilityLabel("Preview")
            } else {
                Rectangle()
                    .fill(Color.black)
                    .aspectRatio(aspect, contentMode: .fit)
                    .padding(6)
                if let previewNote {
                    Text(verbatim: previewNote)
                        .font(BTheme.Font.ui(11))
                        .foregroundStyle(BTheme.textDim)
                        .multilineTextAlignment(.center)
                        .padding(12)
                }
            }
        }
        .frame(width: UIDevice.current.userInterfaceIdiom == .phone ? 150 : 300)
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: "film").font(.system(size: 12))
                Text(Translation.iface("Video Sequencer"))
            }
            .foregroundStyle(BTheme.textDim)
            .padding(.leading, 4)
            Menu("View") {
                Button("Frame Selected") { if let state { frame(state, selectedOnly: true) } }
                Button("Frame All") { if let state { frame(state, selectedOnly: false) } }
                Divider()
                Button("Set Range to Strips") { send(SequencerBpy.setRangeToStrips) }
                    .disabled(state?.selected.isEmpty != false)
                Toggle("Sidebar", isOn: $showsStrip)
            }
            Menu("Select") {
                Button("All") { send(SequencerBpy.selectAll("SELECT")) }
                Button("None") { send(SequencerBpy.selectAll("DESELECT")) }
                Button("Invert") { send(SequencerBpy.selectAll("INVERT")) }
            }
            .disabled(state?.strips.isEmpty != false)
            addMenu
            stripMenu
            Spacer(minLength: 8)
            if duplicating {
                Text("Drag to place the copies")
                    .font(BTheme.Font.ui(12))
                    .foregroundStyle(TimelineColours.keySelected)
                    .lineLimit(1)
            }
            Button { if narrow { showsSheet = true } else { showsStrip.toggle() } } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(showsStrip && !narrow ? TimelineColours.toggleOn : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state?.activeStrip == nil)
            .accessibilityLabel("Sidebar")
            Button { extend.toggle() } label: {
                Image(systemName: "shift")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4).fill(extend ? TimelineColours.toggleOn : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Extend Selection")
            .accessibilityAddTraits(extend ? .isSelected : [])
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .font(BTheme.Font.ui(13))
        .foregroundStyle(BTheme.text)
        .tint(BTheme.text)
        .padding(.horizontal, 6)
        .frame(height: BTheme.Metric.headerHeight)
        .background(BTheme.header)
    }

    private func effect(_ identifier: String, _ title: String? = nil) -> some View {
        Button(Translation.iface(title ?? menus?.effect(identifier) ?? identifier)) {
            send(SequencerBpy.addEffect(identifier))
        }
    }

    /// SEQUENCER_MT_add, as much of it as there is here.
    private var addMenu: some View {
        Menu("Add") {
            Button("Movie…") { importing = .movie }
            Button("Sound…") { importing = .sound }
            Button("Image/Sequence…") { importing = .image }
            Divider()
            effect("COLOR")
            effect("TEXT")
            effect("ADJUSTMENT")
            Divider()
            Menu("Effect Strip") {
                effect("ADD"); effect("SUBTRACT"); effect("MULTIPLY"); effect("ALPHA_OVER"); effect("ALPHA_UNDER")
                effect("COLORMIX")
                Divider()
                effect("SPEED", "Speed Control"); effect("GLOW"); effect("GAUSSIAN_BLUR")
            }
            Menu("Transition") {
                effect("CROSS"); effect("GAMMA_CROSS"); effect("WIPE")
            }
            Menu("Fade") {
                ForEach(menus?.fades ?? [], id: \.self) { item in
                    if item.count == 2 { Button(Translation.iface(item[1])) { send(SequencerBpy.fadesAdd(item[0])) } }
                }
            }
        }
        .disabled(state == nil)
    }

    /// SEQUENCER_MT_strip, as much of it as there is here.
    private var stripMenu: some View {
        let none = state?.selected.isEmpty != false
        return Menu("Strip") {
            Button("Split") { send(SequencerBpy.split) }
            Button("Duplicate") { duplicating = true }
            Button("Delete", role: .destructive) { send(SequencerBpy.delete) }
            Divider()
            Button("Mute Strips") { send(SequencerBpy.mute(true)) }
            Button("Unmute Strips") { send(SequencerBpy.mute(false)) }
            Button("Lock Strips") { send(SequencerBpy.lock(true)) }
            Button("Unlock Strips") { send(SequencerBpy.lock(false)) }
            Divider()
            Button("Make Meta Strip") { send(SequencerBpy.metaMake) }
            Button("UnMeta Strip") { send(SequencerBpy.metaSeparate) }
            Divider()
            Button("Clear Fades") { send(SequencerBpy.fadesClear) }
            Button("Remove Gaps") { send(SequencerBpy.gapRemove) }
        }
        .disabled(none)
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(BTheme.Font.ui(13))
            .foregroundStyle(BTheme.textDim)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: canvas

    private func canvas(_ state: SequencerState) -> some View {
        let moved = movedBy
        return GeometryReader { geo in
            Canvas { context, canvasSize in
                SequencerCanvas(state: state, window: window, moved: moved, frameCurrent: scene.frameCurrent,
                                start: scene.frameStart, end: scene.frameEnd)
                    .draw(in: &context, size: canvasSize)
            }
            .contentShape(Rectangle())
            .gesture(drag(state))
            .simultaneousGesture(pinch)
            .clipped()
            .onAppear { size = geo.size; tick &+= 1 }
            .onChange(of: geo.size) { _, s in size = s }
            .accessibilityLabel(Text(Translation.iface("Video Sequencer")))
        }
    }

    private var movedBy: SequencerCanvas.Moved? {
        guard case .strip(let name, let side, let frames, let channels) = gesture else { return nil }
        return .init(name: name, side: side, frames: frames, channels: channels)
    }

    private func hit(_ p: CGPoint, in state: SequencerState) -> (String, SequencerSide)? {
        for strip in state.strips.sorted(by: { $0.channel > $1.channel }) {
            let rect = SequencerCanvas.rect(of: strip, window: window, height: size.height)
            guard rect.insetBy(dx: -6, dy: 0).contains(p) else { continue }
            guard !strip.lock else { return (strip.name, .none) }
            // The ends are handles when the strip is wide enough to have a middle.
            let grip = min(18, rect.width / 3)
            if rect.width > 30, p.x < rect.minX + grip { return (strip.name, .left) }
            if rect.width > 30, p.x > rect.maxX - grip { return (strip.name, .right) }
            return (strip.name, .none)
        }
        return nil
    }

    private func drag(_ state: SequencerState) -> some SwiftUI.Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if gesture == nil {
                    if value.startLocation.y < Self.scrubHeight {
                        gesture = .scrub
                    } else if let (name, side) = hit(value.startLocation, in: state) {
                        gesture = .strip(name: name, side: side, frames: 0, channels: 0)
                    } else {
                        gesture = .pan(from: window)
                    }
                }
                let dx = Double(value.translation.width), dy = Double(value.translation.height)
                switch gesture {
                case .scrub:
                    driver.scrub(to: Int(window.frame(atX: Double(value.location.x)).rounded()))
                case .pan(let from):
                    var next = from
                    next.frame0 = from.frame0 - dx / from.perFrame
                    let rows = Double(max(state.topChannel + 2, 4))
                    let most = max(0, rows * Double(Self.rowHeight) - Double(size.height - Self.scrubHeight))
                    next.scroll = min(max(from.scroll + dy, 0), most)
                    window = next
                case .strip(let name, let side, _, _):
                    gesture = .strip(name: name, side: side, frames: (dx / window.perFrame).rounded(),
                                     channels: side == .none ? (-dy / Double(Self.rowHeight)).rounded() : 0)
                case nil:
                    break
                }
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) > 6
                let ended = gesture
                gesture = nil
                switch ended {
                case .scrub, nil:
                    break
                case .pan:
                    if !moved, !state.selected.isEmpty { send(SequencerBpy.clickNothing) }
                case .strip(let name, let side, let frames, let channels):
                    if !moved {
                        send(SequencerBpy.click(name, side: side, extend: extend))
                    } else if duplicating {
                        duplicating = false
                        send(SequencerBpy.duplicateMove(frames: frames, channels: channels))
                    } else if frames != 0 || channels != 0 {
                        send(SequencerBpy.drag(name, side: side, frames: frames, channels: channels))
                    }
                }
            }
    }

    private var pinch: some SwiftUI.Gesture {
        MagnificationGesture()
            .onChanged { scale in
                let from = pinchStart ?? window
                if pinchStart == nil { pinchStart = window }
                var next = from
                next.perFrame = min(max(from.perFrame * min(max(Double(scale), 0.05), 20), 0.05), 200)
                let middle = Double(size.width) / 2
                next.frame0 = from.frame(atX: middle) - middle / next.perFrame
                window = next
            }
            .onEnded { _ in pinchStart = nil }
    }

    #if DEBUG
    /// `-seq-ops a,b,…`: the Sequencer's tools through the commands they
    /// send, each followed by what the editor then reads. Tokens: `add:<TYPE>`,
    /// `movie:<path>`, `sound:<path>`, `image:<path>`, `select:<name>[;LEFT|RIGHT]`,
    /// `extend`, `drag:<name>;<side>;<frames>;<channels>`, `dup:<frames>;<channels>`,
    /// `split`, `delete`, `mute`, `unmute`, `fade:<type>`, `text:<name>;<text>`,
    /// `opacity:<name>;<value>`, `all`, `none`, `frame`, `scrub:<frame>`.
    private func runDebugOps() async {
        guard let list = SequencerDebug.pending, state != nil else { return }
        SequencerDebug.pending = nil
        for token in list.split(separator: ",").map(String.init) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
            let a = parts.count > 1 ? parts[1].split(separator: ";").map(String.init) : []
            func text(_ i: Int) -> String { a.indices.contains(i) ? a[i] : "" }
            func number(_ i: Int) -> Double { Double(text(i)) ?? 0 }
            switch parts[0] {
            case "add": send(SequencerBpy.addEffect(text(0)))
            case "movie": send(SequencerBpy.addMovie(text(0)))
            case "sound": send(SequencerBpy.addSound(text(0)))
            case "image": send(SequencerBpy.addImage(text(0)))
            case "select": send(SequencerBpy.click(text(0), side: SequencerSide(rawValue: text(1)) ?? .none, extend: extend))
            case "extend": extend.toggle()
            case "drag": send(SequencerBpy.drag(text(0), side: SequencerSide(rawValue: text(1)) ?? .none, frames: number(2), channels: number(3)))
            case "dup": send(SequencerBpy.duplicateMove(frames: number(0), channels: number(1)))
            case "split": send(SequencerBpy.split)
            case "delete": send(SequencerBpy.delete)
            case "mute": send(SequencerBpy.mute(true))
            case "unmute": send(SequencerBpy.mute(false))
            case "fade": send(SequencerBpy.fadesAdd(text(0)))
            case "text": send(SequencerBpy.setText(text(0), text(1)))
            case "opacity": send(SequencerBpy.setOpacity(text(0), number(1)))
            case "all": send(SequencerBpy.selectAll("SELECT"))
            case "none": send(SequencerBpy.selectAll("DESELECT"))
            case "frame": if let state { frame(state, selectedOnly: false) }
            case "scrub": driver.scrub(to: Int(number(0)))
            default: print("[bk-seq] \(token): unknown")
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            read()
            if let now = self.state {
                let strips = now.strips.map {
                    "\($0.name)[\($0.type) ch\($0.channel) \($0.start)-\($0.end)\($0.select ? " sel" : "")\($0.left ? " L" : "")\($0.right ? " R" : "")\($0.mute ? " mute" : "")\($0.active ? " active" : "")]"
                }
                print("[bk-seq] \(token) [frame \(scene.frameCurrent), preview \(preview.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? previewNote ?? "none")]: "
                      + strips.joined(separator: " "))
            }
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        print("[bk-seq] done, preview \(preview.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? previewNote ?? "none")")
    }
    #endif
}

#if DEBUG
enum SequencerDebug {
    nonisolated(unsafe) static var pending: String? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-seq-ops"), a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }()
}
#endif

/// The active strip's settings, a few of the Sequencer sidebar's Strip tab.
private struct SequencerStripPanel: View {
    var strip: SequencerState.Strip
    var menus: SequencerMenus?
    var send: (MaterialBpy.Command) -> Void

    @State private var name = ""
    @State private var text = ""
    @State private var opacity = 1.0
    @State private var volume = 1.0
    @State private var fontSize = 60.0
    @State private var tint = Color.white

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                field("Name") {
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .onSubmit { if name != strip.name, !name.isEmpty { send(SequencerBpy.setName(strip.name, to: name)) } }
                }
                if strip.text != nil {
                    field("Text") {
                        TextField("", text: $text, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...4)
                            .onSubmit { send(SequencerBpy.setText(strip.name, text)) }
                    }
                    slider("Size", value: $fontSize, in: 4...400) { send(SequencerBpy.setSize(strip.name, fontSize)) }
                }
                if strip.tint != nil {
                    field("Color") {
                        ColorPicker("", selection: $tint, supportsOpacity: strip.type == "TEXT")
                            .labelsHidden()
                            .onChange(of: tint) { _, new in
                                let rgba = Self.components(new)
                                if rgba != strip.tint { send(SequencerBpy.setTint(strip.name, rgba)) }
                            }
                    }
                }
                if strip.volume != nil {
                    slider("Volume", value: $volume, in: 0...2) { send(SequencerBpy.setVolume(strip.name, volume)) }
                } else {
                    field("Blend") {
                        Menu(Translation.iface(menus?.blend.first { $0.first == strip.blend }?.last ?? strip.blend)) {
                            ForEach(menus?.blend ?? [], id: \.self) { item in
                                if item.count == 2 {
                                    Button(Translation.iface(item[1])) { send(SequencerBpy.setBlend(strip.name, item[0])) }
                                }
                            }
                        }
                    }
                    slider("Opacity", value: $opacity, in: 0...1) { send(SequencerBpy.setOpacity(strip.name, opacity)) }
                }
                Text(verbatim: "\(strip.start) – \(strip.end - 1)  ·  \(strip.end - strip.start)")
                    .font(BTheme.Font.ui(11))
                    .foregroundStyle(BTheme.textDim)
                    .accessibilityLabel("Frames \(strip.start) to \(strip.end - 1)")
            }
            .padding(10)
        }
        .font(BTheme.Font.ui(12))
        .foregroundStyle(BTheme.text)
        .background(Color(hex: 0x282828))
        .onAppear { load() }
        .onChange(of: strip) { _, _ in load() }
    }

    private func load() {
        name = strip.name
        text = strip.text ?? ""
        opacity = strip.opacity
        volume = strip.volume ?? 1
        fontSize = strip.size ?? 60
        if let t = strip.tint, t.count >= 3 {
            tint = Color(.sRGB, red: t[0], green: t[1], blue: t[2], opacity: t.count > 3 ? t[3] : 1)
        }
    }

    static func components(_ colour: Color) -> [Double] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(colour).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a].map { (Double($0) * 10000).rounded() / 10000 }
    }

    private func field<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(BTheme.textDim)
            content()
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>,
                        commit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).foregroundStyle(BTheme.textDim)
                Spacer()
                Text(verbatim: String(format: "%.2f", value.wrappedValue)).monospacedDigit()
            }
            Slider(value: value, in: range) { editing in if !editing { commit() } }
                .accessibilityLabel(title)
        }
    }
}

/// The strips drawn: channels as rows, the first at the bottom, each strip a
/// box in its type's colour, with the scrubbing strip and playhead over them.
struct SequencerCanvas {
    struct Moved: Equatable {
        var name: String
        var side: SequencerSide
        var frames: Double
        var channels: Double
    }

    var state: SequencerState
    var window: AnimationEditorWindow
    var moved: Moved?
    var frameCurrent: Int
    var start: Int
    var end: Int

    private static var scrub: CGFloat { SequencerView.scrubHeight }
    private static var row: CGFloat { SequencerView.rowHeight }

    /// A channel's top edge: channel 1 sits on the bottom of the canvas.
    static func top(ofChannel channel: Double, window: AnimationEditorWindow, height: CGFloat) -> CGFloat {
        height - CGFloat(channel) * row + CGFloat(window.scroll)
    }

    static func rect(of strip: SequencerState.Strip, window: AnimationEditorWindow, height: CGFloat,
                     start: Double? = nil, end: Double? = nil, channel: Double? = nil) -> CGRect {
        let a = window.x(start ?? Double(strip.start)), b = window.x(end ?? Double(strip.end))
        return CGRect(x: a, y: top(ofChannel: channel ?? Double(strip.channel), window: window, height: height) + 2,
                      width: max(b - a, 2), height: row - 4)
    }

    func draw(in c: inout GraphicsContext, size: CGSize) {
        let scrub = Self.scrub
        c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(TimelineColours.back))
        let body = CGRect(x: 0, y: scrub, width: size.width, height: max(size.height - scrub, 0))
        var inner = c
        inner.clip(to: Path(body))

        // Channel rows, alternately shaded, and their numbers.
        let rows = Int((size.height + CGFloat(window.scroll)) / Self.row) + 1
        for channel in 1...max(rows, 1) {
            let y = Self.top(ofChannel: Double(channel), window: window, height: size.height)
            guard y < size.height, y + Self.row > scrub else { continue }
            if channel % 2 == 0 {
                inner.fill(Path(CGRect(x: 0, y: y, width: size.width, height: Self.row)), with: .color(Color.white.opacity(0.03)))
            }
        }

        let step = AnimationEditorWindow.step(perUnit: window.perFrame, minimum: 64)
        var lines: [Double] = []
        var f = (window.frame0 / step).rounded(.down) * step
        while window.x(f) < size.width + 1 {
            lines.append(f)
            f += step
        }
        for f in lines {
            inner.fill(Path(CGRect(x: window.x(f).rounded() - 0.5, y: scrub, width: 1, height: body.height)),
                       with: .color(TimelineColours.grid))
        }
        let xs = window.x(Double(start)), xe = window.x(Double(end) + 1)
        inner.fill(Path(CGRect(x: 0, y: scrub, width: max(xs, 0), height: body.height)), with: .color(TimelineColours.outsideRange))
        inner.fill(Path(CGRect(x: xe, y: scrub, width: max(size.width - xe, 0), height: body.height)),
                   with: .color(TimelineColours.outsideRange))

        for pass in [false, true] {
            for strip in state.strips where strip.select == pass { draw(strip, in: &inner, size: size) }
        }

        // Channel numbers down the left.
        inner.fill(Path(CGRect(x: 0, y: scrub, width: SequencerView.gutter, height: body.height)),
                   with: .color(Color(hex: 0x282828).opacity(0.92)))
        for channel in 1...max(rows, 1) {
            let y = Self.top(ofChannel: Double(channel), window: window, height: size.height)
            guard y < size.height, y + Self.row > scrub else { continue }
            inner.draw(Text(verbatim: "\(channel)").font(.system(size: 10)).foregroundColor(TimelineColours.scrubText),
                       at: CGPoint(x: SequencerView.gutter / 2, y: y + Self.row / 2))
        }

        c.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: scrub)), with: .color(TimelineColours.scrubBack))
        for f in lines {
            c.draw(Text(verbatim: AnimationEditorCanvas.number(f)).font(.system(size: 10))
                .foregroundColor(TimelineColours.scrubText), at: CGPoint(x: window.x(f), y: scrub / 2))
        }
        let px = window.x(Double(frameCurrent)).rounded()
        c.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: size.height)), with: .color(TimelineColours.playhead))
        let label = Text(verbatim: "\(frameCurrent)").font(.system(size: 11, weight: .semibold))
            .foregroundColor(TimelineColours.playheadText)
        let width = max(c.resolve(label).measure(in: CGSize(width: 200, height: 40)).width + 10, 24)
        c.fill(Path(roundedRect: CGRect(x: px - width / 2, y: 2, width: width, height: scrub - 4), cornerRadius: 4),
               with: .color(TimelineColours.playhead))
        c.draw(label, at: CGPoint(x: px, y: scrub / 2))
    }

    private func draw(_ strip: SequencerState.Strip, in c: inout GraphicsContext, size: CGSize) {
        var first = Double(strip.start), last = Double(strip.end), channel = Double(strip.channel)
        if let moved {
            let grabbed = moved.name == strip.name
            switch moved.side {
            case .none where strip.select || grabbed:
                first += moved.frames; last += moved.frames; channel = max(1, channel + moved.channels)
            case .left where grabbed: first = min(first + moved.frames, last - 1)
            case .right where grabbed: last = max(last + moved.frames, first + 1)
            default: break
            }
        }
        let rect = Self.rect(of: strip, window: window, height: size.height, start: first, end: last, channel: channel)
        guard rect.maxX > 0, rect.minX < size.width else { return }
        let rgb = strip.colour.count >= 3 ? strip.colour : [0.5, 0.5, 0.5]
        let fill = Color(red: rgb[0], green: rgb[1], blue: rgb[2]).opacity(strip.mute ? 0.35 : 1)
        let shape = Path(roundedRect: rect, cornerRadius: 4)
        c.fill(shape, with: .color(fill))
        if strip.select {
            // The handles: the strip's ends, darker, brighter when taken.
            let grip = min(8, rect.width / 3)
            for (x, taken) in [(rect.minX, strip.left), (rect.maxX - grip, strip.right)] {
                c.fill(Path(roundedRect: CGRect(x: x, y: rect.minY, width: grip, height: rect.height), cornerRadius: 3),
                       with: .color(taken ? Color.white.opacity(0.85) : Color.black.opacity(0.3)))
            }
        }
        // `sequence_editor.selected_strip` and `active_strip`.
        let outline: Color = strip.active && strip.select ? .white : strip.select ? Color(hex: 0xFF8F0D) : Color.black.opacity(0.6)
        c.stroke(shape, with: .color(outline), lineWidth: strip.select ? 2 : 1)
        if rect.width > 34 {
            var clipped = c
            clipped.clip(to: Path(rect.insetBy(dx: 8, dy: 0)))
            let title = strip.lock ? "🔒 " + strip.name : strip.name
            clipped.draw(Text(verbatim: title).font(.system(size: 11, weight: .medium))
                .foregroundColor(Color.black.opacity(strip.mute ? 0.5 : 0.85)),
                         at: CGPoint(x: max(rect.minX, SequencerView.gutter) + 10, y: rect.midY), anchor: .leading)
        }
    }
}
