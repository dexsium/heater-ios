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
                        FirmwareDial(phase: info.phase, percent: info.progress)
                        Text("Идёт обновление").font(.title.bold()).accessibilityIdentifier("resumedFirmwareTitle")
                        Text(store.devices.first { $0.id == id }?.name ?? "Отопитель")
                            .font(.title2.weight(.semibold))
                        if let target = info.target ?? info.latest {
                            Text(target.label).foregroundStyle(glow).font(.headline)
                        }
                        Text(updates.errors[id] ?? info.message).foregroundStyle(.secondary)
                        Text("Можно закрыть приложение. Не отключайте питание пульта.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(maxHeight: 490)
                Spacer()
                Button("Свернуть") { updates.resumedID = nil }.buttonStyle(ActionStyle()).padding()
            }
            .background(Color.black.ignoresSafeArea())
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
                    Text(title(info, ongoing: ongoing)).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .foregroundStyle(glow)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(glow.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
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
            if let info, info.phase == "sending" { return "Обновление · \(info.progress) %" }
            return "Проверяем установку"
        }
        if info?.reason == "usb" { return "Обновление по USB" }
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
            let waiting = scenePhase == .active && !updates.pending(deviceID) &&
                updates.errors[deviceID] == nil && updates.states[deviceID]?.waitingForReadiness == true
            FirmwareScreen(name: device.name, demo: false, info: updates.states[deviceID],
                           error: updates.errors[deviceID], pending: updates.pending(deviceID),
                           sending: updates.submittingCommand(deviceID),
                           refresh: { await updates.refresh(device, store: store) },
                           install: { release, live in await updates.install(release, on: device, store: store, live: live) },
                           restore: { await updates.restoreForUpdate(device, store: store) })
                .task(id: scenePhase) {
                    if scenePhase == .active { await updates.refresh(device, store: store) }
                }
                .task(id: waiting) {
                    guard waiting else { return }
                    // ESP32 reports readiness every three seconds. Only poll
                    // while this page is visible and a newer build is blocked.
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        await updates.refresh(device, store: store)
                    }
                }
        } else {
            Text("Устройство удалено")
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
    let sending: Bool
    let refresh: @MainActor () async -> Void
    let install: @MainActor (FirmwareInfo.Release, Bool) async -> Void
    var restore: (@MainActor () async -> String)? = nil
    @State private var proposedLive = false
    @State private var proposed: FirmwareInfo.Release?
    @State private var confirm = false
    @State private var checking = false
    @State private var restoring = false
    @State private var recoveryMessage: String?

    var body: some View {
        List {
            if demo { Text("ДЕМО · Обновление имитируется").foregroundStyle(glow) }
            if pending || (info?.phase == "installed" && info?.newer == nil) || info?.phase == "failed" {
                FirmwareDial(phase: pending ? (info?.installing == true ? (info?.phase ?? "pending") : "pending") : info?.phase ?? "idle",
                             percent: info?.progress ?? 0)
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            Section(name) {
                LabeledContent("Установлено", value: info?.installed?.label ?? "Нет данных")
                LabeledContent("На сервере", value: info?.latest?.label ?? "Нет данных")
            }
            Section {
                if let error { Text(error).foregroundStyle(glow) }
                else if sending {
                    ProgressView("Отправляем команду")
                } else if pending && info?.installing != true {
                    ProgressView("Проверяем состояние установки")
                } else if let info {
                    Text(info.message)
                } else { ProgressView("Проверяем версию") }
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
                            recoveryMessage = nil
                            await refresh()
                            checking = false
                        }
                    }.disabled(checking || sending || restoring)
                }
                if !pending, info?.newer != nil {
                    Button("Установить обновление") {
                        guard error == nil, !restoring, let release = info?.offer else { return }
                        proposedLive = info?.canInstallRunning == true
                        proposed = release
                        confirm = true
                    }.disabled(checking || sending || restoring || error != nil || info?.offer == nil)
                }
            } footer: {
                Text(pending && info?.installing == true
                    ? "Можно закрыть приложение. Пульт продолжит установку сам. Не отключайте питание до завершения обновления."
                    : "Во время обновления не отключайте питание. Пульт проверит подпись и перезапустится. Wi-Fi и привязка сохранятся.")
            }
        }
        .navigationTitle("Обновление прошивки")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Обновить пульт?", isPresented: $confirm, presenting: proposed) { release in
            Button("Установить") {
                let live = proposedLive
                guard error == nil, !pending, !restoring, !checking, !sending,
                      release == info?.offer, live == (info?.canInstallRunning == true) else { return }
                Task { await install(release, live) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { release in
            Text(proposedLive
                ? "Версия \(release.label). Пульт перезапустится без выключения отопителя. До восстановления связи управление с телефона будет недоступно. Оставьте штатный пульт под рукой."
                : "Версия \(release.label). Во время установки управление будет недоступно. После начала передачи приложение можно закрыть.")
        }
        .refreshable { await refresh() }
    }
}

struct FirmwareDial: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let phase: String
    let percent: Int
    @State private var spin = false
    private var value: Int { min(max(0, percent), 100) }
    private var active: Bool { phase != "failed" && phase != "installed" }
    private var color: Color { active ? glow : phase == "installed" ? .green : .red }

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [color.opacity(0.17), .clear], center: .center, startRadius: 0, endRadius: 82))
            Circle().stroke(color.opacity(0.15), lineWidth: 8)
            Circle().trim(from: 0, to: phase == "sending" ? CGFloat(value) / 100 : active ? 0.27 : 1)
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
            if phase == "sending" {
                Text("\(value) %").font(.title.bold().monospacedDigit()).foregroundStyle(glow)
                    .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut, value: value)
                    .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 10)
            } else {
                Image(systemName: active ? "arrow.triangle.2.circlepath" : phase == "installed" ? "checkmark" : "exclamationmark")
                    .font(.system(size: 48, weight: .semibold)).foregroundStyle(color)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 144, height: 144).padding(.vertical, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase == "sending" ? "Передано \(value) процентов" : active ? "Проверка" : phase == "installed" ? "Готово" : "Ошибка")
        .accessibilityIdentifier("firmwareDial")
    }
}

private struct FirmwareResult: View {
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
                    FirmwareDial(phase: notice.failure == nil ? "installed" : "failed", percent: 100)
                        .scaleEffect(presented || reduceMotion ? 1 : 0.75)
                    Text(notice.failure == nil ? "Обновление установлено" : "Не удалось обновить пульт")
                        .font(.title.bold()).accessibilityIdentifier("firmwareResultTitle")
                    Text(name).font(.title2.weight(.semibold))
                    Text(notice.target.label).foregroundStyle(glow).font(.headline)
                    if let failure = notice.failure {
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
        .background(Color.black.ignoresSafeArea())
        .onAppear { withAnimation(.spring(duration: 0.45)) { presented = true } }
    }
}
