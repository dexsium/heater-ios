import SwiftUI

extension WeatherPlace {
    var regionAndCountry: String {
        [region, country].compactMap { $0 }.joined(separator: ", ")
    }
}

extension WeatherStore {
    var dashboardWeather: DashboardWeather {
        let label = place?.name ?? (usingLocation ? "Текущее местоположение" : nil)
        return DashboardWeather(temperature: reading?.temperatureText, place: label,
                                symbol: reading?.symbol ?? "cloud.sun",
                                condition: reading?.conditionText ?? "",
                                stale: isStale, loading: isLoading)
    }
}

struct WeatherSettings: View {
    @ObservedObject var weather: WeatherStore
    @Environment(\.dismiss) private var dismiss
    @State private var choosingCity = false
    @State private var height: PresentationDetent = .height(465)
    @Environment(\.dynamicTypeSize) private var typeSize
    private let accent = Color(red: 0.38, green: 0.76, blue: 1)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if weather.place != nil || weather.usingLocation { conditions }
                    VStack(spacing: 0) {
                        choice("Выбрать город", icon: "building.2", subtitle: citySubtitle,
                               selected: !weather.usingLocation && weather.place != nil) {
                            height = .large
                            choosingCity = true
                        }
                        .accessibilityIdentifier("weatherChooseCity")
                        Divider().padding(.leading, 56)
                        choice("Моё местоположение", icon: "location",
                               subtitle: "По геопозиции iPhone", selected: weather.usingLocation) {
                            Task { await weather.useLocation() }
                        }
                        .accessibilityIdentifier("weatherUseLocation")
                    }.background { HeaterCardSurface() }
                    if weather.usingLocation, let city = weather.savedCity {
                        Button {
                            Task { await weather.selectCity(city) }
                        } label: {
                            Label("Вернуться к городу \(city.name)", systemImage: "arrow.uturn.left")
                                .multilineTextAlignment(.leading)
                        }
                        .font(.subheadline.weight(.medium)).tint(accent)
                    }
                    attribution
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .heaterPageBackground()
            .navigationTitle("Погода")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }.tint(accent)
                }
            }
            .navigationDestination(isPresented: $choosingCity) {
                WeatherCitySearch(weather: weather) { place in
                    Task { await weather.selectCity(place) }
                    dismiss()
                }
            }
        }
        .tint(accent)
        .presentationDetents([.height(465), .large], selection: $height)
        .presentationDragIndicator(.visible)
        .presentationBackground(DashboardBackdrop.top)
        .onAppear { if typeSize > .large { height = .large } }
        .onChange(of: weather.errorMessage) { _, message in
            if message != nil { height = .large }
        }
    }

    private var citySubtitle: String {
        if let city = weather.savedCity {
            return [city.name, city.regionAndCountry].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return "Город останется прежним в поездках"
    }

    private func choice(_ title: String, icon: String, subtitle: String,
                        selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(accent)
                    .frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(selected ? accent : DashboardLayout.hint)
                    .font(selected ? .title3 : .footnote.bold())
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).multilineTextAlignment(.leading)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: weather.reading?.symbol ?? "cloud")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(weather.place?.name ?? "Текущее местоположение")
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let reading = weather.reading {
                        Text("\(reading.temperatureText) · \(reading.conditionText)")
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    if let date = weather.updatedAt {
                        Text("Обновлено \(date.formatted(.dateTime.locale(Locale(identifier: "ru_RU")).day().month(.abbreviated).hour().minute()))")
                            .font(.footnote).foregroundStyle(DashboardLayout.hint)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if weather.isLoading {
                    ProgressView().tint(accent).frame(width: 44)
                } else if weather.errorMessage == nil {
                    Button { Task { await weather.retry() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }.accessibilityLabel("Обновить погоду")
                }
            }
            if let text = weather.errorMessage {
                Text(text).font(.subheadline).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if weather.locationDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Открыть настройки iPhone", destination: url)
                } else {
                    Button("Повторить запрос") { Task { await weather.retry() } }
                        .disabled(weather.isLoading)
                }
            }
        }
        .padding(.leading, 15).padding(.trailing, 10).padding(.vertical, 13)
        .background { HeaterCardSurface() }
    }

    private var attribution: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Погода — [Open-Meteo](https://open-meteo.com/) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)")
            Text("Города — [GeoNames](https://www.geonames.org/). Температура округлена до целых градусов.")
            Text("Для прогноза Open-Meteo получает координаты города или примерную геопозицию iPhone.")
        }.font(.caption).foregroundStyle(DashboardLayout.hint).tint(accent)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

private struct WeatherCitySearch: View {
    @ObservedObject var weather: WeatherStore
    let choose: (WeatherPlace) -> Void
    @State private var query = ""
    @State private var matches: [WeatherPlace] = []
    @State private var loading = false
    @State private var failed = false
    @State private var retryCount = 0
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if term.count < 2 {
                    Label("Введите хотя бы две буквы названия города.", systemImage: "magnifyingglass")
                        .font(.subheadline).foregroundStyle(DashboardLayout.hint)
                } else if loading {
                    ProgressView("Ищем города…")
                } else if failed {
                    Text("Не удалось загрузить города.")
                    Button("Повторить поиск") { retryCount += 1 }
                } else if matches.isEmpty {
                    Text("Город не найден. Уточните название.")
                } else {
                    ForEach(matches) { city in
                        Button { choose(city) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(city.name).font(.headline)
                                    if !city.regionAndCountry.isEmpty {
                                        Text(city.regionAndCountry).font(.subheadline)
                                            .foregroundStyle(DashboardLayout.hint)
                                    }
                                }
                                Spacer(minLength: 4)
                                if !weather.usingLocation && weather.savedCity?.id == city.id {
                                    Image(systemName: "checkmark").foregroundStyle(.cyan)
                                }
                            }
                            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle()).background { HeaterCardSurface() }
                        }
                        .buttonStyle(.plain).multilineTextAlignment(.leading)
                        .accessibilityIdentifier("weatherCityResult")
                    }
                }
            }.padding()
        }
        .heaterPageBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Выбрать город").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название города")
        .task(id: [term, String(retryCount)]) {
            let input = term
            failed = false
            matches = []
            loading = input.count >= 2
            guard loading else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                let found = try await weather.searchCities(input)
                try Task.checkCancellation()
                matches = found
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            loading = false
        }
    }
}
