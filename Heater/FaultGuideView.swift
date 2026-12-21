import SwiftUI

// The reference numbers describe the REDBO and Motorwerk tables, not a
// numeric fault read from this particular heater. Keep the text available offline.
extension HeaterFault {
    var guideTitle: String {
        switch self {
        case .fan: return "Двигатель вентилятора"
        case .controllerLink: return "Связь со штатной панелью"
        case .sensor: return "Датчик температуры корпуса"
        case .overheat: return "Перегрев корпуса"
        default: return title
        }
    }

    var guide: (cause: String, action: String) {
        switch self {
        case .lowVoltage:
            return ("Напряжение питания упало ниже рабочего диапазона.",
                    "Проверьте заряд аккумулятора, состояние предохранителя и контактов питания.")
        case .highVoltage:
            return ("Напряжение питания выше допустимого.",
                    "Сверьте выходное напряжение источника с маркировкой отопителя. До устранения причины не запускайте его.")
        case .glowPlug:
            return ("Возможны обрыв или замыкание в цепи свечи.",
                    "Осмотрите доступный провод и разъём. Проверку свечи поручите сервису.")
        case .pump:
            return ("Возможны обрыв провода или короткое замыкание в цепи насоса.",
                    "Осмотрите разъём и провод насоса. До проверки насоса в сервисе не запускайте отопитель.")
        case .overheat:
            return ("Корпус слишком горячий. Поток воздуха может быть перекрыт.",
                    "Проверьте вход и выход нагреваемого воздуха. Уберите внешние препятствия. При повторном перегреве обратитесь в сервис.")
        case .fan:
            return ("Нарушено питание двигателя или датчик не видит вращение.",
                    "Проверьте, свободен ли воздухозаборник. Двигатель и датчик Холла должен проверить специалист.")
        case .controllerLink:
            return ("Штатная панель потеряла связь с блоком управления.",
                    "Осмотрите соединительный кабель и разъёмы панели. Настройки Wi-Fi менять не нужно.")
        case .flameOut:
            return ("Подача топлива могла прерваться из-за воздуха или засора.",
                    "Проверьте уровень топлива. Осмотрите трубку на перегибы и пузырьки. Не вскрывайте магистраль.")
        case .sensor:
            return ("В цепи датчика температуры корпуса возможен обрыв или замыкание.",
                    "Осмотрите доступную проводку. Для проверки датчика отопителя обратитесь в сервис.")
        case .ignition:
            return ("При запуске не появилось устойчивое пламя.",
                    "Проверьте запас топлива и осмотрите трубку. После двух неудачных запусков прекратите попытки и обратитесь в сервис.")
        case .ambientSensor:
            return ("Датчик воздуха отопителя не передаёт корректную температуру.",
                    "Осмотрите кабель выносного датчика, если он есть. Для проверки цепи обратитесь в сервис.")
        case .controllerHeat:
            return ("Перегрелась плата управления.",
                    "Убедитесь, что воздушные отверстия свободны. Перед следующим запуском передайте блок управления на проверку в сервис.")
        }
    }
}

struct FaultGuideView: View {
    let state: HeaterFaultState
    let v1: Bool
    var device: SavedDevice? = nil
    var voltage: Double? = nil
    var demo = false
    @State private var showJournal = false
    @State private var showRecordings = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: HeaterFault?

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(size: proxy.size)
            VStack(spacing: 0) {
                header
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            currentStatus(layout)
                            if let device, let voltage,
                               let warning = SupplyWarning.check(voltage, nominal: SupplyWarning.profile(device.id)) {
                                Label(warning.rawValue + " · " + voltage.formatted(.number.precision(.fractionLength(1))) + " В",
                                      systemImage: "bolt.trianglebadge.exclamationmark")
                                    .font(.headline).foregroundStyle(DashboardLayout.orange)
                                    .padding(.horizontal, 6)
                            }
                            Button { showJournal = true } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(DashboardLayout.orange)
                                    Text("Журнал и питание").font(.headline)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(DashboardLayout.hint)
                                }.padding(.horizontal, 16).frame(minHeight: 54)
                                    .background { DashboardGlass(layout: layout) }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("openFaultJournal")
                            if device?.isSecond != true {
                            Button { showRecordings = true } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "waveform").foregroundStyle(DashboardLayout.orange)
                                    Text("Запись ответов V1").font(.headline)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(DashboardLayout.hint)
                                }.padding(.horizontal, 16).frame(minHeight: 54)
                                    .background { DashboardGlass(layout: layout) }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("openV1Recordings")
                            }
                            if v1 {
                                Text("Пульт V1 распознаёт ошибки насоса, свечи, датчика и потерю пламени. Другие коды ищите по штатной панели.")
                                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
                                    .padding(.horizontal, 6)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Коды ошибок").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                Text("Нумерация зависит от модели. Сверьте код с инструкцией к вашему отопителю.")
                                    .font(.subheadline).foregroundStyle(DashboardLayout.hint)
                            }.padding(.horizontal, 6).padding(.top, 6)
                            VStack(spacing: 0) {
                                ForEach(HeaterFault.allCases) { fault in
                                    if fault != HeaterFault.allCases.first {
                                        Divider().overlay(Color.white.opacity(0.12)).padding(.leading, 16)
                                    }
                                    entry(fault).id(fault)
                                }
                            }
                            .background { DashboardGlass(layout: layout) }
                            sources(layout)
                        }
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 14).padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: expanded) { _, selected in
                        guard let selected else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            reader.scrollTo(selected)
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .heaterPageBackground()
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.hidden)
        .sheet(isPresented: $showRecordings) {
            V1RecordingView(device: device, demo: demo)
        }
        .sheet(isPresented: $showJournal) {
            FaultJournalView(device: device, demo: demo)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 44, height: 44)
            VStack(spacing: 2) {
                Text("Ошибки отопителя").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if demo { Text("ДЕМО").font(.caption2.bold()).foregroundStyle(DashboardLayout.orange) }
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32).background(.white.opacity(0.10), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Закрыть справочник")
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
    }

    private var detail: String {
        switch state {
        case .clear: return "В последнем ответе нет распознанных ошибок."
        case .fault(let fault): return "Справочный код \(fault.code)"
        case .unknown: return "Пульт не распознал ответ. Сверьте время в журнале с кодом на штатной панели."
        case .unavailable: return "Нет свежих данных об ошибках. Справочник доступен без связи с отопителем."
        }
    }

    private func currentStatus(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                Image(systemName: state.symbol)
                    .font(.system(size: 27, weight: .medium)).foregroundStyle(state.tint)
                    .frame(width: 48, height: 48).background(state.tint.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.current?.title ?? state.buttonTitle)
                        .font(.title3.bold()).accessibilityIdentifier("currentFaultTitle")
                    Text(detail).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                }
            }
            if let active = state.current {
                Divider()
                FaultAdvice(fault: active)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background { DashboardGlass(layout: layout) }
    }

    private func entry(_ fault: HeaterFault) -> some View {
        let open = expanded == fault
        let active = state.current == fault
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    expanded = open ? nil : fault
                }
            } label: {
                HStack(spacing: 13) {
                    Text(fault.code).font(.system(.subheadline, design: .monospaced).bold())
                        .foregroundStyle(active ? state.tint : DashboardLayout.orange)
                        .fixedSize()
                    Text(fault.guideTitle).font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if active {
                        Image(systemName: state.symbol).foregroundStyle(state.tint)
                    }
                    Image(systemName: "chevron.down").font(.footnote.bold())
                        .foregroundStyle(DashboardLayout.hint).rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.vertical, 12).frame(minHeight: 54)
                .padding(.horizontal, 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(fault.code), \(fault.guideTitle)" + (active ? ", текущая ошибка" : "")))
            .accessibilityValue(open ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("faultGuide-\(fault.code)")
            if open {
                FaultAdvice(fault: fault).padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
    }

    private func sources(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Руководства").font(.headline).padding(.bottom, 6)
            manual("REDBO RDH-12-24/5000 · стр. 10–11",
                   "https://www.edon.su/upload/iblock/4e7/f3pr1x1a83strmuke0vd767a1fdee6ty.pdf#page=11")
            manual("Motorwerk Diesel Air Heater · стр. 20",
                   "https://img.karkkainen.com/kayttoohjeet/6438014372372_k%C3%A4ytt%C3%B6ohje_Motorwerk_Diesel_Air_Heater_FI_SV_EN.pdf#page=20")
        }
        .padding(16)
        .background { DashboardGlass(layout: layout) }
    }

    @ViewBuilder private func manual(_ title: String, _ address: String) -> some View {
        if let url = URL(string: address) {
            Link(destination: url) {
                HStack {
                    Text(title).multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                }.font(.subheadline).foregroundStyle(DashboardLayout.orange)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
        }
    }
}

private struct FaultAdvice: View {
    let fault: HeaterFault

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(fault.guide.cause)
            Text("Что делать").font(.headline).padding(.top, 5)
            Text("Дождитесь окончания продувки и остывания. Только после этого отключите питание перед осмотром.")
                .foregroundStyle(DashboardLayout.hint)
            Text(fault.guide.action).accessibilityIdentifier("faultAdvice-\(fault.code)")
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }
}
