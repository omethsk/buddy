import SwiftUI

/// The widget's text font: Apple's San Francisco, matching the app.
extension Font {
    static func buddy(_ size: CGFloat) -> Font { .system(size: size) }
    static func buddyBold(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
}
