import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import simd

extension BpyBridge {
    /// Add ▸ Image ▸ Reference..., Background... or Mesh Plane... with the
    /// picture `data`: made into what Blender reads (`ReferenceImages.prepare`:
    /// a PNG or a JPEG, the right way up, at most 4,096 pixels on a side —
    /// Photos gives HEIC, which Blender cannot read), copied to
    /// `ReferenceImages.folder`, then added by Blender's own operator under
    /// the borrowed 3D View, at the 3D cursor, Reference and Background facing
    /// `view` (round 4, group 8). One undo step, named as Blender names it.
    /// The pickers and the `-textimage-ops` hook both come through here.
    @discardableResult
    func addReferenceImage(_ kind: ReferenceImages.Kind, data: Data, name: String,
                           at cursor: SIMD3<Float>, view: ViewportCamera?) -> Outcome {
        let stored: URL
        do {
            let picture = try ReferenceImages.prepare(data, name: name)
            stored = try ReferenceImages.store(picture.data, name: picture.name)
        } catch {
            let row = kind.label.replacingOccurrences(of: "...", with: "")
            let said = "\(row): the picture could not be made ready for Blender: \(error.localizedDescription)."
            return run("raise RuntimeError(\(Bpy.quote(said)))", undo: kind.undo)
        }
        let rotation = view.map { ObjectAddition.eulerXYZ($0.objectRotation) } ?? .zero
        return run(ReferenceImages.add(kind, path: stored.path, location: cursor, rotation: rotation,
                                       orthographic: view?.isOrthographic ?? false),
                   undo: kind.undo)
    }
}

/// Where Reference..., Background... and Mesh Plane... take their picture
/// from: Photos or Files, asked first, as the system's own pickers ask.
/// Whatever either gives is converted before Blender sees it
/// (`BpyBridge.addReferenceImage`).
struct ReferenceImagePicker: ViewModifier {
    @Binding var request: ReferenceImages.Kind?
    /// The picture, read, and the file name it had.
    var picked: (ReferenceImages.Kind, Data, String) -> Void
    /// A picture that could not be read, and why, in words.
    var failed: (ReferenceImages.Kind, String) -> Void

    @State private var asking = false
    @State private var kind: ReferenceImages.Kind = .reference

    func body(content: Content) -> some View {
        content
            .onChange(of: request) { _, now in
                guard let now else { return }
                kind = now
                asking = true
                request = nil
            }
            .modifier(PictureSource(isPresented: $asking, title: kind.label.replacingOccurrences(of: "...", with: ""),
                                    launchHook: true, failed: { failed(kind, $0) }) { data, name in
                #if DEBUG
                print("[bk] picture picked: \(kind.rawValue) \(name) \(data.count) bytes"); fflush(stdout)
                #endif
                picked(kind, data, name)
            })
            #if DEBUG
            // `-ask-image reference|background|plane`: Add ▸ Image's row,
            // 3 s after launch, from its question on (the simulator's
            // stand-in for Blender does not draw the rows).
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                guard let i = args.firstIndex(of: "-ask-image"), i + 1 < args.count else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    request = ReferenceImages.Kind(rawValue: args[i + 1])
                }
            }
            #endif
    }
}

/// A picture asked for from Photos or Files — the stand-in for Blender's
/// file browser wherever a row opens an image: Add ▸ Image's rows and an
/// Image Texture node's Open.
struct PictureSource: ViewModifier {
    @Binding var isPresented: Bool
    var title: String
    /// Whether `-reference-photos` opens this one's Photos picker.
    var launchHook = false
    /// What to say when the picture could not be read: nothing happened at
    /// all then, and Add ▸ Image looked broken (python-ios-lib issue 4).
    var failed: (String) -> Void
    /// The picture, read, and the file name it had.
    var picked: (Data, String) -> Void

    @State private var photos = false
    @State private var files = false
    @State private var selection: PhotosPickerItem?

    /// Whether the Photos picker has been asked for yet.
    @State private var photosWanted = false

    private func unread(_ name: String) -> String { String(localized: "\(name) could not be read.") }

    private func showPhotos() {
        photosWanted = true
        DispatchQueue.main.async { photos = true }
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: $isPresented) {
                Button("Photos") { showPhotos() }
                Button("Files") { files = true }
                Button("Cancel", role: .cancel) {}
            }
            // The Photos picker is attached the first time it is asked for:
            // attached from the start, it opens the photo library (a call to
            // another process) while the interface is first being drawn.
            .background {
                if photosWanted {
                    Color.clear
                    .photosPicker(isPresented: $photos, selection: $selection, matching: .images)
                    .onChange(of: selection) { _, item in
                        guard let item else { return }
                        selection = nil
                        Task { @MainActor in
                            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "png"
                            guard let data = try? await item.loadTransferable(type: Data.self) else {
                                failed(unread("Photo.\(ext)"))
                                return
                            }
                            picked(data, "Photo.\(ext)")
                        }
                    }
                }
            }
            #if DEBUG
            // `-reference-photos`: the Photos picker opened 3 s after launch,
            // to be photographed.
            .onAppear {
                if launchHook, ProcessInfo.processInfo.arguments.contains("-reference-photos") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showPhotos() }
                }
            }
            #endif
            .fileImporter(isPresented: $files, allowedContentTypes: [.image]) { result in
                let url: URL
                switch result {
                case .success(let chosen): url = chosen
                case .failure(let error): failed(error.localizedDescription); return
                }
                guard let data = LibraryFiles.contents(of: url) else {
                    failed(unread(url.lastPathComponent))
                    return
                }
                picked(data, url.lastPathComponent)
            }
    }
}
