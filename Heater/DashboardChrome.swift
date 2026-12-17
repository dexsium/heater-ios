import SwiftUI

struct HeatExchangerCard: View {
    let value: String
    let hasData: Bool
    private let accent = Color(red: 1, green: 0.70, blue: 0.41)
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "heat.waves")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(accent).frame(width: 26)
                .accessibilityHidden(true)
            Text("Температура теплообменника")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(.headline.bold()).foregroundStyle(accent)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("heatExchangerValue")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 36)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.13), lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Температура теплообменника")
        .accessibilityValue(hasData ? value : "Нет данных")
        .accessibilityIdentifier("heatExchangerCard")
    }
}

struct DashboardHeader: View {
    let title: String
    let back: () -> Void
    let settings: () -> Void
    var screens: (() -> Void)? = nil
    var body: some View {
        ZStack {
            Text(title).font(.system(size: 20, weight: .bold)).lineLimit(1)
                .minimumScaleFactor(0.75).padding(.horizontal, screens == nil ? 55 : 82)
            HStack(spacing: 0) {
                Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 20, weight: .medium)).frame(width: 44, height: 44) }.accessibilityLabel("Назад")
                Spacer(minLength: 0)
                Button(action: settings) { Image(systemName: "gearshape").font(.system(size: 23, weight: .medium)).frame(width: 44, height: 44) }.accessibilityLabel("Настройки")
                if let screens {
                    Button(action: screens) { Image(systemName: "square.grid.2x2").font(.system(size: 17)).frame(width: 38, height: 44) }.accessibilityLabel("Все экраны демо")
                }
            }
        }.foregroundStyle(.white).frame(height: 48).padding(.horizontal, 4)
    }
}

struct DashboardFooter: View {
    let voltage: String
    let error: String
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) { Image(systemName: "battery.100"); Text(voltage) }
                .frame(maxWidth: .infinity)
            Rectangle().fill(Color.gray.opacity(0.6)).frame(width: 1, height: 20)
            HStack(spacing: 8) { Image(systemName: error == "Нет ошибок" ? "checkmark.circle" : "exclamationmark.triangle"); Text(error).lineLimit(2) }
                .frame(maxWidth: .infinity)
        }.font(.footnote).foregroundStyle(.white).padding(.vertical, 4)
    }
}

struct DashboardCardBackground: View {
    let color: Color
    let accent: Color
    var body: some View {
        RoundedRectangle(cornerRadius: 20).fill(color)
            .overlay {
                RadialGradient(colors: [accent.opacity(0.10), .clear], center: .center, startRadius: 0, endRadius: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
            }
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.07), lineWidth: 1) }
    }
}
