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
                .modifier(StationaryRefresh())
            ScrollView { content }
                .scrollIndicators(.hidden, axes: .vertical)
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                .accessibilityIdentifier("adaptiveOverflowScroll")
        }
    }
}

// A fitting dashboard has no scroll offset. Listen for a downward pull without
// moving the cards or turning upward drags into a scroll gesture.
private struct StationaryRefresh: ViewModifier {
    @Environment(\.refresh) private var refresh
    @GestureState private var distance: CGFloat = 0
    @State private var updating = false
    private let threshold: CGFloat = 72

    func body(content: Content) -> some View {
        if let refresh {
            content.contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 16)
                    .updating($distance) { value, amount, _ in
                        if value.translation.height > abs(value.translation.width) {
                            amount = value.translation.height
                        }
                    }
                    .onEnded { value in
                        let delta = value.translation
                        if delta.height >= threshold && delta.height > abs(delta.width) {
                            updating = true
                        }
                    })
                .overlay(alignment: .top) {
                    if updating || distance > 0 {
                        Group {
                            if updating {
                                ProgressView().tint(.white).accessibilityLabel("Обновляем состояние")
                            } else {
                                Image(systemName: "arrow.down")
                                    .rotationEffect(.degrees(distance >= threshold ? 180 : 0))
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(.regularMaterial, in: Circle())
                        .offset(y: updating ? 8 : min(8, distance / 2 - 28))
                        .allowsHitTesting(false)
                    }
                }
                .task(id: updating) {
                    guard updating else { return }
                    defer { updating = false }
                    await refresh()
                }
        } else {
            content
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
