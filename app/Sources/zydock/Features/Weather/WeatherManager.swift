import Foundation
import CoreLocation
import AppKit
import Combine
import SwiftUI

enum TemperatureUnit: String, CaseIterable, Identifiable {
    case fahrenheit = "F"
    case celsius = "C"
    var id: String { rawValue }
    var label: String { self == .fahrenheit ? "°F" : "°C" }
}

@MainActor
struct WeatherBadge: View {
    @ObservedObject var weather: WeatherManager
    @ObservedObject private var permissions = PermissionsManager.shared
    @AppStorage("weatherUnit") private var unitRaw: String = TemperatureUnit.fahrenheit.rawValue

    private var unit: TemperatureUnit {
        TemperatureUnit(rawValue: unitRaw) ?? .fahrenheit
    }

    private func display(_ celsius: Double) -> Int {
        switch unit {
        case .celsius: return Int(celsius.rounded())
        case .fahrenheit: return Int((celsius * 9.0 / 5.0 + 32.0).rounded())
        }
    }

    var body: some View {
        switch permissions.location {
        case .authorized:
            if let snap = weather.snapshot {
                Button(action: { openWeatherApp() }) {
                    HStack(spacing: 5) {
                        Image(systemName: snap.symbolName)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 14))
                            .frame(width: 18, height: 16)
                        Text("\(display(snap.temperatureC))°")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .fixedSize()
                    .drawingGroup()
                }
                .buttonStyle(NotchPressStyle())
                .help(snap.description)
                .contextMenu {
                    Button("Refresh Weather", systemImage: "arrow.clockwise") {
                        weather.refresh()
                    }
                }
                .transition(.opacity)
            }
        case .notDetermined, .denied:
            Button(action: { permissions.requestLocation() }) {
                Image(systemName: "location.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .buttonStyle(NotchPressStyle())
            .disabled(permissions.locationPrompt == .requesting)
            .help(permissions.locationPrompt == .openSettings || permissions.location == .denied
                  ? "Open Location Services settings" : "Enable location for weather")
        }
    }

    private func openWeatherApp() {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather") else {
            return
        }

        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
}

@MainActor
final class WeatherManager: ObservableObject {
    struct Snapshot {
        var symbolName: String
        var temperatureC: Double
        var description: String
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var isLoading = false

    private let permissions = PermissionsManager.shared
    private var locationSubscriptions: Set<AnyCancellable> = []
    private var hadLocationAccess = false
    private var refreshTimer: Timer?
    private var permissionObserver: NSObjectProtocol?
    private var didStart = false
    private var lastCoordinate: CLLocationCoordinate2D?
    private var inFlight: Task<Void, Never>?

    deinit {
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
        }
        refreshTimer?.invalidate()
    }

    // MARK: - Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true

        permissions.weatherLocations.sink { [weak self] coordinate in
            guard let self else { return }
            self.lastCoordinate = coordinate
            self.fetch(for: coordinate)
        }
        .store(in: &locationSubscriptions)

        permissions.weatherLocationFailures.sink { [weak self] in
            guard let self, self.permissions.location == .authorized,
                  let coordinate = self.lastCoordinate else { return }
            self.fetch(for: coordinate)
        }
        .store(in: &locationSubscriptions)

        permissionObserver = NotificationCenter.default.addObserver(
            forName: .zydockPermissionsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateLocationAccess() }
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        updateLocationAccess()
    }

    func refresh() {
        permissions.requestWeatherLocation()
    }

    private func updateLocationAccess() {
        let authorized = permissions.location == .authorized
        guard authorized != hadLocationAccess else { return }
        hadLocationAccess = authorized
        if authorized {
            refresh()
        } else {
            inFlight?.cancel()
            lastCoordinate = nil
            snapshot = nil
        }
    }

    // MARK: - Fetch

    private func fetch(for coordinate: CLLocationCoordinate2D) {
        inFlight?.cancel()
        isLoading = true
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        inFlight = Task { [weak self] in
            defer { Task { @MainActor in self?.isLoading = false } }
            guard let url = URL(string:
                "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code,is_day&timezone=auto"
            ) else { return }

            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
                let isDay = decoded.current.is_day == 1
                let symbol = Self.symbolName(for: decoded.current.weather_code, isDay: isDay)
                let desc = Self.description(for: decoded.current.weather_code)
                let snap = Snapshot(
                    symbolName: symbol,
                    temperatureC: decoded.current.temperature_2m,
                    description: desc
                )
                guard !Task.isCancelled, let self, self.permissions.location == .authorized else { return }
                self.snapshot = snap
            } catch {
                // Keep previous snapshot on transient errors.
            }
        }
    }

    // MARK: - WMO mapping

    private static func symbolName(for code: Int, isDay: Bool) -> String {
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55: return "cloud.drizzle.fill"
        case 56, 57: return "cloud.sleet.fill"
        case 61, 63: return "cloud.rain.fill"
        case 65: return "cloud.heavyrain.fill"
        case 66, 67: return "cloud.sleet.fill"
        case 71, 73, 75, 77: return "cloud.snow.fill"
        case 80, 81: return "cloud.rain.fill"
        case 82: return "cloud.heavyrain.fill"
        case 85, 86: return "cloud.snow.fill"
        case 95: return "cloud.bolt.rain.fill"
        case 96, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    private static func description(for code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mainly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61, 63: return "Rain"
        case 65: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71, 73, 75: return "Snow"
        case 77: return "Snow grains"
        case 80, 81: return "Rain showers"
        case 82: return "Heavy showers"
        case 85, 86: return "Snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm w/ hail"
        default: return "Unknown"
        }
    }
}

// MARK: - Open-Meteo decoding

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let weather_code: Int
        let is_day: Int
    }
    let current: Current
}
