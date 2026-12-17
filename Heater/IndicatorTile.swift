import SwiftUI

// Shared between the real dashboard and the isolated demo.
struct IndicatorTile: View {
    let title: String
    let detail: String
    let symbol: String
    let accent: Color
    let background: Color
    var active = false
    var spinning = false
    var horizontal = false

    @ViewBuilder private var icon: some View {
        switch symbol {
        case "fan": ComponentIcon(kind: .fan, active: spinning)
        case "fuelpump": ComponentIcon(kind: .pump, active: active)
        case "priming": ComponentIcon(kind: .priming, active: active)
        case "bolt": ComponentIcon(kind: .glowPlug, active: active)
        case "wind": ComponentIcon(kind: .purge, active: active)
        default: Image(systemName: symbol).font(.title2).frame(width: 40, height: 40)
        }
    }
    private var caption: some View {
        VStack(alignment: horizontal ? .leading : .center, spacing: 4) {
            Text(title).font(.subheadline.bold()).multilineTextAlignment(horizontal ? .leading : .center)
                .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.caption).foregroundStyle(active ? accent : Color.secondary)
                .multilineTextAlignment(horizontal ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        Group {
            if horizontal {
                HStack(spacing: 10) {
                    icon.foregroundStyle(active ? accent : Color.gray)
                    caption
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            } else {
                VStack(spacing: 6) {
                    icon.foregroundStyle(active ? accent : Color.gray)
                    caption
                }.padding(.horizontal, 4).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity)
            }
        }.background(background, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1) }
    }
}
