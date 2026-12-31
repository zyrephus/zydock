import Foundation
import EventKit
import AppKit
import Combine

@MainActor
final class CalendarManager: ObservableObject {
    @Published private(set) var authorization: PermissionsManager.Status = .notDetermined
    @Published private(set) var eventsByDay: [Date: [EKEvent]] = [:]

    private let permissions = PermissionsManager.shared
    private var store: EKEventStore { permissions.calendarEventStore }
    private let cal = Calendar.current
    private var changeObserver: NSObjectProtocol?
    private var permissionSubscription: AnyCancellable?
    private var refreshTimer: Timer?
    private var didStart = false

    private let lookbackDays = 21
    private let lookaheadDays = 21

    init() {
        authorization = permissions.calendar
    }

    deinit {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
        refreshTimer?.invalidate()
    }

    // MARK: - Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true

        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        permissionSubscription = permissions.$calendar.removeDuplicates().sink { [weak self] status in
            guard let self else { return }
            if authorization != .authorized && status == .authorized {
                store.reset()
            }
            authorization = status
            refresh()
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previousAuthorization = self.authorization
                self.permissions.refreshCalendarAuthorization()
                if self.authorization == previousAuthorization {
                    self.refresh()
                }
            }
        }
    }

    func requestAccess() {
        permissions.requestCalendar()
    }

    func openSystemSettings() {
        permissions.openCalendarSettings()
    }

    // MARK: - Queries

    func events(on date: Date) -> [EKEvent] {
        eventsByDay[cal.startOfDay(for: date)] ?? []
    }

    // MARK: - Refresh

    private func refresh() {
        guard authorization == .authorized else {
            eventsByDay = [:]
            return
        }

        let today = cal.startOfDay(for: Date())
        guard
            let start = cal.date(byAdding: .day, value: -lookbackDays, to: today),
            let end = cal.date(byAdding: .day, value: lookaheadDays + 1, to: today)
        else { return }

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)

        var grouped: [Date: [EKEvent]] = [:]
        for event in events {
            let day = cal.startOfDay(for: event.startDate)
            grouped[day, default: []].append(event)
        }
        for key in grouped.keys {
            grouped[key]?.sort { $0.startDate < $1.startDate }
        }
        eventsByDay = grouped
    }
}
