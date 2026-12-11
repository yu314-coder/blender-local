import UIKit
import QuickLook

/// The system's own sheets for getting a file out of the app, presented from
/// UIKit.
///
/// File ▸ Export used to write the file into the app's Documents under a
/// random name and say to use File ▸ Share Saved File…, a `ShareLink` inside
/// the File menu. On an iPad a share sheet is a popover, and one asked for
/// from a menu row has nothing to hang from once the menu has closed, so
/// nothing came up at all: the export looked as if it had not worked. Blender
/// asks where to write the file; this does the same with the Files picker.
@MainActor
public enum SystemFileSheets {
    /// What the last call put on screen, for a launch hook to report.
    public private(set) static var lastPresented = "nothing"

    /// The Files picker, to choose where a copy of `url` goes.
    public static func export(_ url: URL) {
        present { _ in UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    }

    /// The share sheet for `url`, hung from the top of the window.
    public static func share(_ url: URL) {
        present { host in
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = host.view
                popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.safeAreaInsets.top + 44,
                                            width: 1, height: 1)
                popover.permittedArrowDirections = [.up]
            }
            return sheet
        }
    }

    /// Whether this is the iPad app running on Apple Vision Pro, where
    /// Quick Look shows a USDZ as a model in the room. (An iPad app reports
    /// the iPad idiom there; this class exists only on visionOS.)
    public static let onVisionPro = NSClassFromString("UIWindowSceneGeometryPreferencesVision") != nil

    /// File ▸ View in Space / View in AR: the row's name for this device.
    public static var spatialPreviewTitle: String { onVisionPro ? "View in Space" : "View in AR" }

    /// Quick Look on a .usdz: the model in the room on Apple Vision Pro, and
    /// AR Quick Look (on a table, at real size) on an iPad or iPhone.
    public static func preview(_ url: URL) {
        present { _ in
            let source = PreviewSource(url: url)
            let preview = QLPreviewController()
            preview.dataSource = source
            previewSource = source   // the controller holds it weakly
            return preview
        }
    }

    private static var previewSource: PreviewSource?

    private final class PreviewSource: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }

    /// Presents once the menu that asked has gone: a view controller on its
    /// way out cannot present another.
    private static func present(tries: Int = 20, _ make: @escaping (UIViewController) -> UIViewController) {
        guard let host = topController() else { lastPresented = "no window"; return }
        if host.isBeingDismissed || host.isBeingPresented || host.transitionCoordinator != nil {
            guard tries > 0 else { lastPresented = "the screen was busy"; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { present(tries: tries - 1, make) }
            return
        }
        let sheet = make(host)
        host.present(sheet, animated: true)
        lastPresented = String(describing: type(of: sheet))
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
