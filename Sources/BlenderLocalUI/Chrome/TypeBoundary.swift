import SwiftUI

extension View {
    /// Ends this view's type here, so the view around it is not one type
    /// that names every view inside it.
    ///
    /// SwiftUI writes a screen's whole layout into its type. The first time a
    /// body runs, the Swift runtime works that type out by recursion, one
    /// level for each level of nesting, on the main thread's stack: 1 MB on
    /// an iPhone or iPad. The main screen's type had grown deep enough to use
    /// all of it on iOS 26, and the app closed at launch (issue 16). A
    /// boundary makes two shallow types of one deep one. Put one around a
    /// large section of a large body, not around small views: each is one
    /// more box for SwiftUI to look inside when the screen updates.
    func typeBoundary() -> AnyView { AnyView(self) }
}
