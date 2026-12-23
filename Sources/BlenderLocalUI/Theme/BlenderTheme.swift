import SwiftUI
import UIKit

/// Blender's two theme presets, Blender Dark and Blender Light
/// (Preferences ▸ Themes).
///
/// Every dark value here was extracted from Blender's own source of truth,
/// `release/datafiles/userdef/userdef_default_theme.c`, and every light one
/// from `scripts/presets/interface_theme/Blender_Light.xml` (5.2.1), so the
/// interface matches the desktop application rather than approximating it.
/// Do not hand-tune these — re-extract if Blender changes.
///
/// A colour here is both: it resolves by the colour scheme of the view that
/// draws it. Blender Light keeps its text and node editors, its console and
/// the 3D View's own overlays dark, and so do those views (`staysDark`).
public enum BTheme {

    /// Preferences ▸ Themes: the preset the interface is drawn in.
    public enum Preset: String, CaseIterable, Identifiable, Sendable {
        case dark, light
        public var id: String { rawValue }
        /// Blender's names for the two presets.
        public var label: String { self == .dark ? "Blender Dark" : "Blender Light" }
        public var scheme: ColorScheme { self == .dark ? .dark : .light }
    }
    /// Where the chosen preset is kept (`@AppStorage`).
    public static let presetKey = "theme.preset"
    public static var preset: Preset {
        Preset(rawValue: UserDefaults.standard.string(forKey: presetKey) ?? "") ?? .dark
    }
    /// The 3D View's background, which Metal clears to: `.space_view3d.back`
    /// in Blender Dark, the gradient's one grey in Blender Light.
    public static func viewportClear(_ preset: Preset) -> (red: Double, green: Double, blue: Double) {
        preset == .dark ? (0.239, 0.239, 0.239) : (0.392, 0.392, 0.392)
    }

    // MARK: Editor backgrounds (.space_*.back)

    /// `.space_view3d.back` — the 3D viewport.
    public static let viewport      = Color(dark: 0x3D3D3D, light: 0x646464)
    /// `.space_properties.back`
    public static let properties    = Color(dark: 0x303030, light: 0xB3B3B3)
    /// `.space_outliner.back`
    public static let outliner      = Color(dark: 0x282828, light: 0x999999)
    /// `.space_text.back` — the text editor.
    public static let textEditor    = Color(dark: 0x232323, light: 0x313133)
    /// `.space_console.back`
    public static let console       = Color(dark: 0x1D1D1D, light: 0x1D1D1D)
    /// `.space_info.back`
    public static let info          = Color(dark: 0x1D1D1D, light: 0x727272)
    /// `.space_topbar.back`.
    ///
    /// The theme file says 0x181818, but Blender renders 0x171717 — the header
    /// colours carry an alpha (0xB3) that composites against the editor
    /// beneath. These are the values sampled from a screenshot of Blender
    /// itself, because matching what it looks like beats matching what its
    /// theme file says.
    public static let topbar        = Color(dark: 0x171717, light: 0x999999)
    /// Workspace tab fills, measured the same way.
    public static let tabActive     = Color(dark: 0x2F2F2F, light: 0xB3B3B3)
    public static let tabInactive   = Color(dark: 0x1C1C1C, light: 0x8A8A8A)
    /// Datablock name fields in the topbar.
    public static let fieldTopbar   = Color(dark: 0x1C1C1C, light: 0xB3B3B3)
    /// `.space_statusbar.back`
    public static let statusbar     = Color(dark: 0x303030, light: 0x999999)

    // MARK: Headers (.space_*.header — alpha 0xB3 in Blender, opaque here
    // because our editors do not overlap)

    /// 0x303030 at 0xB3 over the editor background renders as 0x272727.
    public static let header        = Color(dark: 0x272727, light: 0xADADAD)
    public static let headerOutliner = Color(dark: 0x282828, light: 0xB3B3B3)
    public static let headerTopbar  = Color(dark: 0x181818, light: 0x999999)

    // MARK: Widgets (.tui.wcol_*)

    /// `wcol_regular.inner` / `wcol_tool.inner`
    public static let widget        = Color(dark: 0x545454, light: 0xDBDBDB)
    /// `wcol_*.outline`
    public static let outline       = Color(dark: 0x3D3D3D, light: 0x4D4D4D)
    /// `wcol_text.inner` — text fields and number sliders.
    public static let field         = Color(dark: 0x1D1D1D, light: 0xD3D3D3)
    /// `wcol_menu_back.inner` — dropdowns and popovers.
    public static let menuBack      = Color(dark: 0x181818, light: 0xC0C0C0)

    // MARK: Text

    /// `wcol_*.text` — standard label text.
    public static let text          = Color(dark: 0xE6E6E6, light: 0x1A1A1A)
    /// `.space_view3d.title`
    public static let title         = Color(dark: 0xEEEEEE, light: 0x000000)
    public static let textDim       = Color(dark: 0xE6E6E6, light: 0x1A1A1A).opacity(0.55)

    // MARK: Accents

    /// `.tui.select` — Blender's selection orange.
    public static let select        = Color(hex: 0xED5700)
    /// `.tui.active` — active (last-selected) object.
    public static let active        = Color(hex: 0xFFA028)
    /// Tracebacks and failed runs. The console's error red, named here so the
    /// top bar, the console and the editor's error card agree on it.
    public static let error         = Color(dark: 0xFF6B5E, light: 0xB3261E)
    /// `.tui.editor_outline` — the hairline between editors.
    public static let editorOutline = Color(dark: 0xFFFFFF, light: 0x000000).opacity(0x15 / 255.0)
    /// `.space_view3d.grid`
    public static let grid          = Color(dark: 0x545454, light: 0x000000).opacity(0x80 / 255.0)

    // MARK: Axis colors (Blender's standard X/Y/Z)

    public static let axisX = Color(hex: 0xE5486A)
    public static let axisY = Color(hex: 0x7BC629)
    public static let axisZ = Color(hex: 0x2F83E3)

    // MARK: Metrics
    //
    // Blender's headers are 26px at 1.0 UI scale. On a touch screen that is
    // below the 44pt comfortable-target guidance, so chrome is scaled up while
    // keeping Blender's proportions.

    public enum Metric {
        public static let headerHeight: CGFloat   = 34
        public static let topbarHeight: CGFloat   = 38
        public static let statusHeight: CGFloat   = 24
        public static let rowHeight: CGFloat      = 26
        public static let corner: CGFloat         = 4      // Blender widget radius
        public static let sidebarWidth: CGFloat   = 290
        public static let hairline: CGFloat       = 1
        /// The side panels' sizes for a finger (2026-11-03, the user on an
        /// iPad: "all of it hard to use"): fields and rows 32 points tall, a
        /// panel's header 36, a small button's target 36 square. Blender's own
        /// 20-pixel rows are a mouse's.
        public static let touchField: CGFloat     = 32
        public static let touchRow: CGFloat       = 36
        public static let touchButton: CGFloat    = 36
    }

    public enum Font {
        /// Blender ships DejaVu Sans; the closest always-present iOS face at
        /// these sizes is the system font at a slightly tightened size.
        public static func ui(_ size: CGFloat = 12, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            .system(size: size, weight: weight)
        }
        public static func mono(_ size: CGFloat = 12) -> SwiftUI.Font {
            .system(size: size, design: .monospaced)
        }
    }
}

extension Color {
    /// One colour of each preset, 0xRRGGBB: `dark` where the view is drawn in
    /// the dark colour scheme, `light` in the light one.
    init(dark: UInt32, light: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .light ? light : dark
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    /// 0xRRGGBB, matching the literals in Blender's theme source.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >>  8) & 0xFF) / 255.0,
            blue:  Double( hex        & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

extension View {
    /// Drawn in Blender Dark whatever the preset: what Blender Light itself
    /// keeps dark (the text and node editors, the console) and what is drawn
    /// over the 3D View.
    public func staysDark() -> some View { environment(\.colorScheme, .dark) }

    /// For a sheet or a cover, which does not take the window's scheme from
    /// the view that presents it: the chosen preset's.
    public func themedScheme() -> some View { modifier(ThemedScheme()) }
}

private struct ThemedScheme: ViewModifier {
    @AppStorage(BTheme.presetKey) private var preset = BTheme.Preset.dark.rawValue
    func body(content: Content) -> some View {
        content.preferredColorScheme((BTheme.Preset(rawValue: preset) ?? .dark).scheme)
    }
}
