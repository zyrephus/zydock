import Foundation
import EventKit
import CoreLocation
import AVFoundation
import AppKit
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

    @Published private(set) var calendar: Status = .notDetermined
    @Published private(set) var location: Status = .notDetermined
    @Published private(set) var camera: Status = .notDetermined
    @Published private(set) var files: Status = .notDetermined

    static let filesRequestedKey = "filesPermissionRequested"

    private let eventStore = EKEventStore()
    private let locationManager = CLLocationManager()
    private var activeObserver: NSObjectProtocol?

    override init() {
        super.init()
        locationManager.delegate = self
        refreshAll()

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    func refreshAll() {
        let prevCal = calendar
        let prevLoc = location
        let prevCam = camera
        let prevFiles = files

        let nextCal = currentCalendarStatus()
        let nextLoc = currentLocationStatus()
        let nextCam = currentCameraStatus()
        let nextFiles = currentFilesStatus()

        // Guard against transient TCC cache lag right after granting a permission,
        // where macOS briefly reports .notDetermined before settling on .authorized.
        if !(prevCal == .authorized && nextCal == .notDetermined) {
            calendar = nextCal
        }
        if !(prevLoc == .authorized && nextLoc == .notDetermined) {
            location = nextLoc
        }
        if !(prevCam == .authorized && nextCam == .notDetermined) {
            camera = nextCam
        }
        if !(prevFiles == .authorized && nextFiles == .notDetermined) {
            files = nextFiles
        }

        if prevCal != calendar || prevLoc != location || prevCam != camera || prevFiles != files {
            NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
        }
    }

    // MARK: - Calendar

    func requestCalendar() {
        if calendar == .denied {
            openCalendarSettings()
            return
        }
        Task {
            let granted: Bool
            if #available(macOS 14, *) {
                granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
            } else {
                granted = await withCheckedContinuation { cont in
                    eventStore.requestAccess(to: .event) { ok, _ in cont.resume(returning: ok) }
                }
            }
            calendar = granted ? .authorized : currentCalendarStatus()
            NotificationCenter.default.post(name: .zydockPermissionsDidChange, object: nil)
        }
    }

    func openCalendarSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }

    // MARK: - Location (Weather)

    func requestLocation() {
        if location == .denied {
            openLocationSettings()
            return
        }
        locationManager.requestWhenInUseAuthorization()
    }

    func openLocationSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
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

    // MARK: - Private status readers

    private func currentCalendarStatus() -> Status {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14, *) {
            switch status {
            case .authorized, .fullAccess: return .authorized
            case .denied, .restricted, .writeOnly: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        } else {
            switch status {
            case .authorized: return .authorized
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }
    }

    private func currentLocationStatus() -> Status {
        switch locationManager.authorizationStatus {
        case .authorized, .authorizedAlways, .authorizedWhenInUse: return .authorized
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private func currentCameraStatus() -> Status {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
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

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

extension PermissionsManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refreshAll()
        }
    }
}
