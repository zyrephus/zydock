import Foundation
import EventKit
import CoreLocation
import AVFoundation
import AppKit
import ApplicationServices
import Combine

extension Notification.Name {
    static let zydockPermissionsDidChange = Notification.Name("com.wilson.zydock.permissionsDidChange")
}

@MainActor
final class PermissionsManager: NSObject, ObservableObject {
    static let shared = PermissionsManager()

    enum Status: Equatable {
        case notDetermined
        case authorized
        case denied

        var label: String {
            switch self {
            case .notDetermined: return "Not Set"
            case .authorized: return "Allowed"
            case .denied: return "Denied"
            }
        }
    }

    enum LocationPrompt: Equatable {
        case ready, requesting, openSettings

        var buttonTitle: String {
            switch self {
            case .ready: return "Allow"
            case .requesting: return "Requesting…"
            case .openSettings: return "Open Settings"
            }
        }
    }

    @Published private(set) var locationPrompt: LocationPrompt = .ready
    let weatherLocations = PassthroughSubject<CLLocationCoordinate2D, Never>()
    let weatherLocationFailures = PassthroughSubject<Void, Never>()

    @Published private(set) var calendar: Status = .notDetermined
    @Published private(set) var location: Status = .notDetermined
    @Published private(set) var camera: Status = .notDetermined
    @Published private(set) var files: Status = .notDetermined
    @Published private(set) var automation: Status = .notDetermined

    nonisolated static let filesRequestedKey = "filesPermissionRequested"

    let calendarEventStore = EKEventStore()
    private var isRequestingCalendarAccess = false
    private let locationManager = CLLocationManager()
    private var didRequestLocationPrompt = false
    private var locationPromptTimeout: Task<Void, Never>?
    private var activeObserver: NSObjectProtocol?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        refreshAll()

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
                self?.presentLocationPromptIfActive()
            }
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    func refreshAll() {
        let prevCal = calendar
        let prevCam = camera
        let prevFiles = files
        let prevAuto = automation

        let nextCam = currentCameraStatus()
        let nextFiles = currentFilesStatus()
        let nextAuto = currentAutomationStatus()

        // Guard against transient TCC cache lag right after granting a permission,
        // where macOS briefly reports .notDetermined before settling on .authorized.
        refreshCalendarAuthorization()
        let locationChanged = refreshLocationStatus()
        if !(prevCam == .authorized && nextCam == .notDetermined) {
            camera = nextCam
        }
        if !(prevFiles == .authorized && nextFiles == .notDetermined) {
            files = nextFiles
        }
        if !(prevAuto == .authorized && nextAuto == .notDetermined) {
            automation = nextAuto
        }

        if prevCal != calendar || locationChanged || prevCam != camera || prevFiles != files || prevAuto != automation {
            NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
        }
    }

    // MARK: - Calendar

    func requestCalendar(onComplete: (() -> Void)? = nil) {
        if calendar == .denied {
            openCalendarSettings()
            return
        }
        guard calendar == .notDetermined, !isRequestingCalendarAccess else { return }
        isRequestingCalendarAccess = true
        Task {
            let granted = (try? await calendarEventStore.requestFullAccessToEvents()) ?? false
            isRequestingCalendarAccess = false
            calendar = granted ? .authorized : currentCalendarStatus()
            NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            onComplete?()
        }
    }

    func refreshCalendarAuthorization() {
        let status = currentCalendarStatus()
        // EventKit can briefly report .notDetermined after a successful request.
        guard status != calendar, !(calendar == .authorized && status == .notDetermined) else { return }
        calendar = status
    }

    func openCalendarSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }

    // MARK: - Location (Weather)

    func requestLocation() {
        if refreshLocationStatus() {
            NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
        }
        if location == .denied || (location == .notDetermined && locationPrompt == .openSettings) {
            openLocationSettings()
            return
        }
        guard location == .notDetermined, locationPrompt == .ready else { return }

        locationPrompt = .requesting
        didRequestLocationPrompt = false
        // The notch is a nonactivating panel. Core Location presents the system
        // prompt only while zydock is in the foreground.
        NSApp.activate()
        presentLocationPromptIfActive()
        locationPromptTimeout?.cancel()
        locationPromptTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, location == .notDetermined else { return }
            // A system-managed or previously dismissed prompt may never call back.
            // Leave the prompt alone if it is visible and provide a recovery action.
            locationPrompt = .openSettings
        }
    }

    private func presentLocationPromptIfActive() {
        guard NSApp.isActive, location == .notDetermined, locationPrompt == .requesting,
              !didRequestLocationPrompt else { return }
        didRequestLocationPrompt = true
        locationManager.requestWhenInUseAuthorization()
    }

    func requestWeatherLocation() {
        guard location == .authorized else { return }
        locationManager.requestLocation()
    }

    func openLocationSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
    }

    private func refreshLocationStatus() -> Bool {
        let next = currentLocationStatus()
        let changed = location != next
        if changed { location = next }
        if next != .notDetermined {
            locationPromptTimeout?.cancel()
            locationPromptTimeout = nil
            locationPrompt = .ready
        }
        return changed
    }

    // MARK: - Camera (Quick Mirror)

    func requestCamera() {
        if camera == .denied {
            openCameraSettings()
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                self.camera = granted ? .authorized : self.currentCameraStatus()
                NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            }
        }
    }

    func openCameraSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
    }

    // MARK: - Files & Folders (Desktop / Screenshots)

    func requestFiles() {
        if files == .denied {
            openFilesSettings()
            return
        }
        UserDefaults.standard.set(true, forKey: Self.filesRequestedKey)
        let desktopPath = NSHomeDirectory() + "/Desktop"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let granted = (try? FileManager.default.contentsOfDirectory(atPath: desktopPath)) != nil
            Task { @MainActor in
                guard let self else { return }
                self.files = granted ? .authorized : .denied
                NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            }
        }
    }

    func openFilesSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    }

    // MARK: - Automation (Music & Spotify)

    nonisolated private static let mediaBundleIDs = ["com.spotify.client", "com.apple.Music"]

    func requestAutomation() {
        if automation == .denied {
            openAutomationSettings()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Prefer currently running media apps; fall back to Music.app so the
            // system Automation prompt can still be triggered when neither is open.
            let running = Self.mediaBundleIDs.filter {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
            }
            let targets = running.isEmpty ? ["com.apple.Music"] : running
            var anyAuthorized = false
            var anyDenied = false
            for bundleID in targets {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                let status = AEDeterminePermissionToAutomateTarget(
                    target.aeDesc,
                    typeWildCard,
                    typeWildCard,
                    true
                )
                if status == noErr {
                    anyAuthorized = true
                } else if status == OSStatus(errAEEventNotPermitted) {
                    anyDenied = true
                }
            }
            Task { @MainActor in
                guard let self else { return }
                if anyAuthorized {
                    self.automation = .authorized
                } else if anyDenied {
                    self.automation = .denied
                } else {
                    self.automation = self.currentAutomationStatus()
                }
                NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            }
        }
    }

    func openAutomationSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    // MARK: - Private status readers

    private func currentCalendarStatus() -> Status {
        Self.calendarStatus(for: EKEventStore.authorizationStatus(for: .event))
    }

    nonisolated static func calendarStatus(for status: EKAuthorizationStatus) -> Status {
        switch status {
        case .authorized, .fullAccess: return .authorized
        case .denied, .restricted, .writeOnly: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private func currentLocationStatus() -> Status {
        Self.locationStatus(for: locationManager.authorizationStatus)
    }

    nonisolated static func locationStatus(for status: CLAuthorizationStatus) -> Status {
        switch status {
        case .authorized, .authorizedAlways, .authorizedWhenInUse: return .authorized
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private func currentCameraStatus() -> Status {
        Self.cameraStatus(for: AVCaptureDevice.authorizationStatus(for: .video))
    }

    nonisolated static func cameraStatus(for status: AVAuthorizationStatus) -> Status {
        switch status {
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private func currentFilesStatus() -> Status {
        // Never touch ~/Desktop passively until the user has explicitly asked
        // to grant Files & Folders access, otherwise macOS fires a cold TCC prompt.
        guard UserDefaults.standard.bool(forKey: Self.filesRequestedKey) else {
            return .notDetermined
        }
        let desktopPath = NSHomeDirectory() + "/Desktop"
        return (try? FileManager.default.contentsOfDirectory(atPath: desktopPath)) != nil ? .authorized : .denied
    }

    private func currentAutomationStatus() -> Status {
        var anyDenied = false
        for bundleID in Self.mediaBundleIDs {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
                continue
            }
            let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
            let status = AEDeterminePermissionToAutomateTarget(
                target.aeDesc,
                typeWildCard,
                typeWildCard,
                false
            )
            if status == noErr {
                return .authorized
            }
            if status == OSStatus(errAEEventNotPermitted) {
                anyDenied = true
            }
        }
        return anyDenied ? .denied : .notDetermined
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

extension PermissionsManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.refreshLocationStatus() {
                NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in
            guard self.location == .authorized else { return }
            self.weatherLocations.send(coordinate)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if self.refreshLocationStatus() {
                NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
            }
            self.weatherLocationFailures.send(())
        }
    }
}
