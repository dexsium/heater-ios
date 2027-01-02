import SwiftUI

private let glow = Color(red: 1, green: 0.70, blue: 0.41)

struct FirmwareHost: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var updates = FirmwareTracker()

    var body: some View {
        DeviceList()
            .environmentObject(updates)
            .onChange(of: phase, initial: true) { _, value in
                updates.setMonitoring(active: value == .active, store: store)
            }
            .onChange(of: store.devices.map { $0.id.uuidString + ($0.cloudDeviceID ?? "") }) { _, _ in
                updates.setMonitoring(active: phase == .active, store: store)
            }
            .fullScreenCover(isPresented: Binding(
                get: { updates.notice != nil || updates.resumedID != nil }, set: { _ in }
            )) {
                FirmwareOverlay().environmentObject(updates).environmentObject(store)
                    .interactiveDismissDisabled()
            }
    }
}

private struct FirmwareOverlay: View {
    @EnvironmentObject private var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    var body: some View {
        if let notice = updates.notice {
            FirmwareResult(notice: notice, name: store.devices.first { $0.id == notice.deviceID }?.name ?? "Отопитель") {
                updates.acknowledge(notice)
            }
        } else if let id = updates.resumedID, let info = updates.states[id] {
            VStack {
                Spacer()
                ScrollView {
                    VStack(spacing: 20) {
                        FirmwareProgressPanel(info: info, pending: true, restart: updates.restart(id),
                                              disconnected: updates.errors[id] != nil)
                        Text(info.downloadOnly == true ? "Идёт загрузка" : "Идёт обновление")
                            .font(.title.bold()).accessibilityIdentifier("resumedFirmwareTitle")
                        Text(store.devices.first { $0.id == id }?.name ?? "Отопитель")
                            .font(.title2.weight(.semibold))
                        if let target = info.target ?? info.latest {
                            Text(target.label).foregroundStyle(glow).font(.headline)
                        }
                        if let error = updates.errors[id] {
                            Text(error).foregroundStyle(.secondary)
                        } else if info.phase != "rebooting" || info.runningTransfer == true || info.moduleOTA == true {
                            Text(info.message).foregroundStyle(.secondary)
                        }
                        Text("Можно закрыть приложение. Не отключайте питание пульта.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(maxHeight: 565)
                Spacer()
                Button("Свернуть") { updates.resumedID = nil }.buttonStyle(ActionStyle()).padding()
            }
            .heaterPageBackground()
        }
    }
}

struct FirmwareBadge: View {
    @EnvironmentObject private var updates: FirmwareTracker
    let deviceID: UUID
    var body: some View {
        let info = updates.states[deviceID]
        let ongoing = updates.pending(deviceID)
        if ongoing || info?.newer != nil || info?.reason == "usb" {
            NavigationLink {
                FirmwareDevicePage(deviceID: deviceID)
            } label: {
                HStack(spacing: 10) {
                    if ongoing {
                        ProgressView().tint(glow).controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Group {
                        if ongoing, updates.errors[deviceID] == nil, let restart = updates.restart(deviceID) {
                            FirmwareRestartLabel(restart: restart)
                        } else {
                            Text(title(info, ongoing: ongoing))
                        }
                    }.font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .foregroundStyle(glow)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background { HeaterCardSurface() }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("firmwareBadge")
        }
    }

    private func title(_ info: FirmwareInfo?, ongoing: Bool) -> String {
        if ongoing {
            if updates.errors[deviceID] != nil { return "Уточняем ход обновления" }
            if info?.phase == "rebooting" { return "Пульт перезапускается" }
            if info?.waitingForHeaterActivation == true { return "Файл передан · Ждём ответа отопителя" }
            if info?.verifiedTransfer == true { return "Файл передан · 100 %" }
            if let info, info.phase == "sending", info.downloadOnly == true { return "Загрузка · \(info.transferPercent) %" }
            if let info, info.phase == "sending" { return "Обновление · \(info.transferPercent) %" }
            return "Проверяем установку"
        }
        if info?.reason == "usb" { return "Обновление по USB" }
        if updates.errors[deviceID] == nil, info?.savedOnController == true { return "Прошивка скачана на пульт" }
        return "Доступно обновление" + (info?.latest.map { " · \($0.version)" } ?? "")
    }
}

struct FirmwareDevicePage: View {
    @EnvironmentObject private var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID

    var body: some View {
        if let device = store.devices.first(where: { $0.id == deviceID }) {
            let state = updates.states[deviceID]
            let waiting = scenePhase == .active && !updates.pending(deviceID) &&
                (updates.errors[deviceID] != nil || state?.waitingForReadiness == true || state?.newer != nil)
            FirmwareScreen(name: device.name, demo: false, info: updates.states[deviceID],
                           error: updates.errors[deviceID], pending: updates.pending(deviceID),
                           restart: updates.restart(deviceID), sending: updates.submittingCommand(deviceID),
                           refresh: { await updates.refresh(device, store: store) },
                           install: { proposal in await updates.install(proposal, on: device, store: store) },
                           restore: { await updates.restoreForUpdate(device, store: store) },
                           savingAutoUpdate: updates.savingAutoUpdate[deviceID],
                           autoUpdateError: updates.autoUpdateErrors[deviceID],
                           setAutoUpdate: { await updates.setAutoUpdate($0, for: device, store: store) },
                           localDevice: device)
                .task(id: scenePhase) {
                    if scenePhase == .active { await updates.refresh(device, store: store) }
                }
                .task(id: waiting) {
                    guard waiting else { return }
                    // Follow the ESP32 reporting interval even if the connection
                    // drops or an available offer changes while the alert is open.
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        await updates.refresh(device, store: store)
                    }
                }
        } else {
            Text("Устройство удалено").frame(maxWidth: .infinity, maxHeight: .infinity)
                .heaterPageBackground()
        }
    }
}

struct DeviceFirmwareLink: View {
    @EnvironmentObject private var updates: FirmwareTracker
    let deviceID: UUID
    var body: some View {
        NavigationLink {
            FirmwareDevicePage(deviceID: deviceID)
        } label: {
            Label("Обновление прошивки", systemImage: "arrow.down.circle")
            if updates.pending(deviceID) { ProgressView().controlSize(.small) }
            else if updates.states[deviceID]?.newer != nil {
                Image(systemName: "circle.fill").font(.caption2).foregroundStyle(glow)
                    .accessibilityLabel("Доступно обновление")
            }
        }
    }
}

struct FirmwareScreen: View {
    let name: String
    let demo: Bool
    let info: FirmwareInfo?
    let error: String?
    let pending: Bool
    var restart: FirmwareRestart? = nil
    let sending: Bool
    let refresh: @MainActor () async -> Void
    let install: @MainActor (FirmwareInfo.Proposal) async -> Void
    var restore: (@MainActor () async -> String)? = nil
    var savingAutoUpdate: Bool? = nil
    var autoUpdateError: String? = nil
    var setAutoUpdate: (@MainActor (Bool) async -> Void)? = nil
    var localDevice: SavedDevice? = nil
    @State private var demoAutoUpdate = false
    @State private var proposed: FirmwareInfo.Proposal?
    @State private var confirm = false
    @State private var checking = false
    @State private var restoring = false
    @State private var recoveryMessage: String?
    @State private var offerChanged = false

    var body: some View {
        HeaterList {
            if demo { Text("ДЕМО · Обновление имитируется").foregroundStyle(glow) }
            if pending || (info?.confirmedInstallation == true && info?.newer == nil) {
                FirmwareProgressPanel(info: info, pending: pending, restart: restart, disconnected: error != nil)
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            Section(name) {
                LabeledContent("Установлено", value: info?.installed?.label ?? "Нет данных")
                LabeledContent("На сервере", value: info?.latest?.label ?? "Нет данных")
                if error == nil, let info, info.savedOnController, let latest = info.latest {
                    LabeledContent("Скачано на пульт", value: latest.label)
                    if info.offer == nil {
                        Text("Файл проверен. Автоматической установки не будет. Когда условия позволят, подтвердите установку вручную.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if let error { Text(error).foregroundStyle(glow) }
                else if sending {
                    ProgressView(info?.submissionMessage ?? "Отправляем команду")
                } else if pending && info?.installing != true {
                    ProgressView("Проверяем состояние установки")
                } else if let info {
                    if info.phase != "rebooting" || info.runningTransfer == true || info.moduleOTA == true {
                        Text(info.message)
                    } else {
                        Label("Передача прошивки завершена", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.subheadline)
                    }
                } else { ProgressView("Проверяем версию") }
                if offerChanged && !pending {
                    Text("Условия установки изменились. Проверьте состояние и подтвердите обновление заново.")
                        .foregroundStyle(glow)
                }
                if !pending, error == nil, !demo, let restore, info?.needsRecovery == true || restoring {
                    if restoring {
                        ProgressView("Сверяем состояние с пультом…")
                    } else {
                        Button("Восстановить управление") {
                            guard !restoring else { return }
                            restoring = true
                            recoveryMessage = nil
                            Task {
                                recoveryMessage = await restore()
                                restoring = false
                            }
                        }.disabled(checking || sending)
                    }
                    if let recoveryMessage {
                        Text(recoveryMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !pending || error != nil {
                    Button(checking ? "Проверяем…" : "Проверить обновления") {
                        Task {
                            checking = true
                            offerChanged = false
                            recoveryMessage = nil
                            await refresh()
                            checking = false
                        }
                    }.disabled(checking || sending || restoring)
                }
                if !pending, info?.newer != nil {
                    Button(info?.proposal?.downloadOnly == true ? "Скачать на пульт" : "Установить обновление") {
                        guard error == nil, !restoring, let proposal = info?.proposal else { return }
                        offerChanged = false
                        proposed = proposal
                        confirm = true
                    }.disabled(checking || sending || restoring || savingAutoUpdate != nil || error != nil || info?.proposal == nil)
                }
            } footer: {
                if info?.moduleOTA == true {
                    Text("Не отключайте питание пульта до конца обновления. Во время перезапуска используйте штатный пульт.")
                } else if info?.stagedOTA == true {
                    Text("Для передачи файла ответ отопителя не нужен. Перед перезапуском пульт ждёт свежего ответа до 30 секунд. Не отключайте питание пульта.")
                } else if info?.installed?.build == 46, info?.newer != nil {
                    Text("Пока на пульте сборка 46, для передачи прошивки нужны свежие ответы отопителя. Отдельная загрузка станет доступна после установки сборки 47.")
                } else {
                    Text(pending && info?.installing == true
                        ? "Можно закрыть приложение. Пульт продолжит установку сам. Не отключайте питание до завершения обновления."
                        : "Во время обновления не отключайте питание. Пульт проверит подпись и перезапустится. Wi-Fi и привязка сохранятся.")
                }
            }
            if !pending, let failure = info?.previousFailure {
                Section("Предыдущая попытка") {
                    if let target = info?.target { Text(target.label).font(.subheadline) }
                    Text(failure).foregroundStyle(.secondary).accessibilityIdentifier("previousFirmwareFailure")
                }
            }
            autoUpdateSection
            if !demo, let localDevice, !localDevice.isSecond {
                LocalFirmwareSection(device: localDevice, installedBuild: info?.installed?.build)
            }
        }
        .navigationTitle("Обновление прошивки")
        .navigationBarTitleDisplayMode(.inline)
        .alert(proposed?.downloadOnly == true ? "Скачать прошивку на пульт?" : "Обновить пульт?",
               isPresented: $confirm, presenting: proposed) { proposal in
            Button(proposal.downloadOnly ? "Скачать на пульт" : "Установить") {
                guard error == nil, !pending, !restoring, !checking, !sending,
                      proposal == info?.proposal else {
                    offerChanged = true
                    Task { await refresh() }
                    return
                }
                Task { await install(proposal) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { proposal in
            if proposal.downloadOnly {
                Text("Версия \(proposal.release.label). Пульт скачает и проверит файл без перезагрузки. Управление временно ограничено. Установку нужно будет подтвердить отдельно.")
            } else if proposal.moduleOTA {
                Text("Версия \(proposal.release.label). Пульт перезапустится независимо от состояния отопителя. До восстановления связи управление с телефона будет недоступно. Оставьте штатный пульт под рукой.")
            } else {
                Text(proposal.live
                    ? "Версия \(proposal.release.label). Пульт перезапустится без выключения отопителя. До восстановления связи управление с телефона будет недоступно. Оставьте штатный пульт под рукой."
                    : "Версия \(proposal.release.label). Во время установки управление будет недоступно. После начала передачи приложение можно закрыть.")
            }
        }
        .refreshable { await refresh() }
    }

    private var autoUpdateSection: some View {
        Section {
            Toggle("Обновлять автоматически", isOn: demo ? $demoAutoUpdate : Binding(
                get: { savingAutoUpdate ?? info?.autoUpdate ?? false },
                set: { enabled in
                    guard let setAutoUpdate else { return }
                    Task { await setAutoUpdate(enabled) }
                }
            ))
            .disabled(!demo && (info?.autoUpdate == nil || setAutoUpdate == nil || savingAutoUpdate != nil ||
                                error != nil || sending || restoring))
            .accessibilityIdentifier("firmwareAutoUpdate")
            if savingAutoUpdate != nil {
                ProgressView("Сохраняем на сервере…")
            } else if let autoUpdateError {
                Text(autoUpdateError).foregroundStyle(glow)
            }
        } footer: {
            if demo {
                Text("В деморежиме настройка не отправляется на сервер.")
            } else if let info, info.autoUpdate == nil {
                Text("Сервер пока не поддерживает автоматическое обновление.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let info, info.moduleOTA != true {
                        Text("Сборку 53 установите вручную. Настройку для следующих версий можно сохранить уже сейчас.")
                    }
                    Text("При включённой настройке сервер устанавливает новые версии даже при закрытом приложении. Если пульт занят или отопитель сообщил об аварии, сервер отложит установку.")
                    Text("Пульт может перезапуститься во время обогрева. Управление с телефона временно прервётся.")
                    if info?.phase == "failed" || info?.savedOnController == true {
                        Text("Для этой версии подтвердите установку вручную.")
                    }
                    if pending { Text("Выключение этой настройки не прервёт начатое обновление.") }
                }
            }
        }
    }
}

struct FirmwareRestartLabel: View {
    let restart: FirmwareRestart
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text("Перезапуск · ≈\(restart.estimate(at: context.date)) %").monospacedDigit()
        }
    }
}

private struct FirmwareProgressPanel: View {
    let info: FirmwareInfo?
    let pending: Bool
    let restart: FirmwareRestart?
    let disconnected: Bool

    var body: some View {
        if pending, let restart {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = restart.seconds(at: context.date)
                let value = restart.estimate(at: context.date)
                VStack(spacing: 7) {
                    Text("Этап 2 из 2 · Перезапуск пульта")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(glow)
                    FirmwareDial(phase: "rebooting", percent: value)
                    Label(disconnected ? "Ждём связи с сервером" :
                          (restart.online == nil ? "Ждём ответа пульта" : "Версия получена. Ждём подтверждения"),
                          systemImage: disconnected ? "wifi.slash" : (restart.online == nil ? "antenna.radiowaves.left.and.right" : "checkmark.circle"))
                        .font(.headline).multilineTextAlignment(.center)
                    Text(String(format: "Время ожидания  %02d:%02d", seconds / 60, seconds % 60))
                        .monospacedDigit().foregroundStyle(.secondary).font(.subheadline)
                        .accessibilityIdentifier("restartElapsed")
                    if seconds >= 30 {
                        Text("Ожидание затянулось. Проверка продолжается автоматически.")
                            .foregroundStyle(glow).font(.footnote).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } else if pending, let info, info.phase == "sending" {
            VStack(spacing: 7) {
                Text(info.verifiedTransfer ? "Файл передан и проверен" :
                     info.downloadOnly == true ? "Загрузка на пульт" : "Этап 1 из 2 · Передача")
                    .foregroundStyle(glow).font(.subheadline.weight(.semibold))
                FirmwareDial(phase: "sending", percent: info.transferPercent)
            }
        } else {
            FirmwareDial(phase: pending ? "pending" : (info?.confirmedInstallation == true ? "installed" : "failed"),
                         percent: 0)
        }
    }
}

struct FirmwareDial: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let phase: String
    let percent: Int
    @State private var spin = false
    private var value: Int { phase == "installed" ? 100 : min(max(0, percent), phase == "sending" ? 100 : 99) }
    private var quantified: Bool { phase == "sending" || phase == "rebooting" || phase == "installed" }
    private var spoken: String {
        if phase == "rebooting" { return "Перезапуск, оценка \(value) процентов" }
        if phase == "sending" { return "Передано \(value) процентов" }
        if phase == "installed" { return "Обновление завершено, 100 процентов" }
        return active ? "Проверка" : "Ошибка"
    }
    private var active: Bool { phase != "failed" && phase != "installed" }
    private var color: Color { active ? glow : phase == "installed" ? .green : .red }

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [color.opacity(0.17), .clear], center: .center, startRadius: 0, endRadius: 82))
            Circle().stroke(color.opacity(0.15), lineWidth: 8)
            Circle().trim(from: 0, to: quantified ? CGFloat(value) / 100 : active ? 0.27 : 1)
                .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: value)
            if active && !reduceMotion {
                Circle().trim(from: 0, to: 0.09)
                    .stroke(AngularGradient(colors: [.clear, glow], center: .center, startAngle: .zero, endAngle: .degrees(32)),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .padding(-8).rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear { withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { spin = true } }
            }
            if quantified {
                VStack(spacing: 4) {
                    if phase == "installed" {
                        Image(systemName: "checkmark").font(.title2.bold())
                    }
                    Text("\(value) %").font(.title.bold().monospacedDigit())
                        .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut, value: value)
                        .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 10)
                    if phase == "rebooting" {
                        Text("оценка").font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }.foregroundStyle(color)
            } else {
                Image(systemName: active ? "arrow.triangle.2.circlepath" : "exclamationmark")
                    .font(.system(size: 48, weight: .semibold)).foregroundStyle(color)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 144, height: 144).padding(.vertical, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityIdentifier("firmwareDial")
    }
}

private struct FirmwareResult: View {
    @EnvironmentObject private var updates: FirmwareTracker
    let notice: FirmwareNotice
    let name: String
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    var body: some View {
        VStack {
            Spacer()
            ScrollView {
                VStack(spacing: 18) {
                    FirmwareDial(phase: notice.failure == nil ? "installed" : "failed", percent: 0)
                        .scaleEffect(presented || reduceMotion ? 1 : 0.75)
                    Text(notice.failure == nil ? "Обновление завершено" : "Не удалось обновить пульт")
                        .font(.title.bold()).accessibilityIdentifier("firmwareResultTitle")
                    Text(name).font(.title2.weight(.semibold))
                    Text(notice.target.label).foregroundStyle(glow).font(.headline)
                    if let failure = notice.failure {
                        if failure == "conflict" {
                            if let issue = updates.errors[notice.deviceID] {
                                Text(issue)
                            } else if let state = updates.states[notice.deviceID] {
                                Text(state.message)
                            } else {
                                ProgressView("Уточняем состояние пульта…")
                            }
                        }
                        Text(FirmwareInfo.problem(failure)).foregroundStyle(.secondary)
                    } else {
                        Text("После перезапуска пульт подтвердил новую версию прошивки.").foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .frame(maxHeight: 460)
            Spacer()
            Button("Понятно", action: dismiss).buttonStyle(ActionStyle()).padding()
        }
        .heaterPageBackground()
        .onAppear { withAnimation(.spring(duration: 0.45)) { presented = true } }
    }
}
