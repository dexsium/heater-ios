import SwiftUI

// First measure the full content without vertical compression. Only use a
// scroll view when it really does not fit in the available safe area.
struct AdaptiveVerticalScroll<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ScrollView { content }
                .scrollIndicators(.hidden, axes: .vertical)
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                .accessibilityIdentifier("adaptiveOverflowScroll")
        }
    }
}

struct AdjustmentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 26, weight: .regular))
            .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.35))
            .frame(width: 44, height: 44)
            .background(Color.white.opacity(configuration.isPressed ? 0.20 : 0.10), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }
}
