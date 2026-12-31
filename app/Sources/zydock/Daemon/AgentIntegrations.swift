import Combine
import Foundation

@MainActor
final class AgentIntegrations: ObservableObject {
    static let shared = AgentIntegrations()

    @Published private(set) var statuses: [AgentHookInfo] = []

    private let installer: HookInstaller
    private let defaults: UserDefaults
    private let updateTracking: (Set<CodingAgent>) -> Void
    private var allowed: Set<CodingAgent>
    private var pendingCleanup: Set<CodingAgent>
    private var errors: [CodingAgent: String] = [:]

    private static let allowedKey = "agents.connected"
    private static let cleanupKey = "agents.pendingCleanup"
    private static let migrationKey = "agents.optInMigrationComplete"
    private static let noticeKey = "agents.showUpgradeNotice"

    init(installer: HookInstaller = HookInstaller(), defaults: UserDefaults = .standard,
         updateTracking: @escaping (Set<CodingAgent>) -> Void = { HookServer.shared.setAllowedAgents($0) }) {
        self.installer = installer
        self.defaults = defaults
        self.updateTracking = updateTracking
        allowed = Set((defaults.stringArray(forKey: Self.allowedKey) ?? []).compactMap(CodingAgent.init(rawValue:)))
        pendingCleanup = Set((defaults.stringArray(forKey: Self.cleanupKey) ?? []).compactMap(CodingAgent.init(rawValue:)))
    }

    var canRemoveHooks: Bool {
        statuses.contains { [.connected, .unapproved, .needsRepair, .cleanupNeeded].contains($0.status) }
    }

    func prepareForLaunch() {
        if !defaults.bool(forKey: Self.migrationKey) {
            allowed.removeAll()
            let wasSetUp = defaults.bool(forKey: OnboardingState.completedKey)
            var shouldNotify = false
            for agent in CodingAgent.allCases {
                do {
                    if try installer.remove(for: agent) { shouldNotify = true }
                } catch {
                    // A fresh account may already have a malformed third-party config.
                    // Surface it during detection without writing to it.
                    if wasSetUp {
                        pendingCleanup.insert(agent)
                        errors[agent] = error.localizedDescription
                        shouldNotify = true
                    }
                }
            }
            defaults.set(shouldNotify && wasSetUp, forKey: Self.noticeKey)
            defaults.set(true, forKey: Self.migrationKey)
        }
        saveChoices()
        refresh()
    }

    func consumeUpgradeNotice() -> Bool {
        let show = defaults.bool(forKey: Self.noticeKey)
        defaults.removeObject(forKey: Self.noticeKey)
        return show
    }

    func connect(_ agents: Set<CodingAgent>) {
        for agent in CodingAgent.allCases where agents.contains(agent) && !pendingCleanup.contains(agent) {
            do {
                try installer.install(for: agent)
                allowed.insert(agent)
                errors.removeValue(forKey: agent)
            } catch {
                errors[agent] = error.localizedDescription
            }
        }
        saveChoices()
        refresh()
    }

    func disconnect(_ agent: CodingAgent) {
        disconnect([agent])
    }

    func disconnectAll() {
        disconnect(Set(CodingAgent.allCases))
    }

    func refresh() {
        statuses = CodingAgent.allCases.map { agent in
            let status: AgentHookStatus
            var detail = errors[agent]
            if pendingCleanup.contains(agent) {
                status = .cleanupNeeded
                detail = detail ?? "Zydock could not remove its hooks. Retry cleanup."
            } else {
                do {
                    if try installer.containsHooks(for: agent) {
                        if !allowed.contains(agent) {
                            status = .unapproved
                        } else {
                            status = (try? installer.isConfigured(agent)) == true ? .connected : .needsRepair
                        }
                    } else if allowed.contains(agent) {
                        status = .needsRepair
                    } else {
                        status = installer.isDetected(agent) ? .detectedNotHooked : .notDetected
                    }
                } catch {
                    status = allowed.contains(agent) ? .needsRepair : .unavailable
                    detail = error.localizedDescription
                }
            }
            return AgentHookInfo(agent: agent, status: status, error: detail)
        }
    }

    private func disconnect(_ agents: Set<CodingAgent>) {
        allowed.subtract(agents)
        saveChoices()
        for agent in CodingAgent.allCases where agents.contains(agent) {
            do {
                try installer.remove(for: agent)
                pendingCleanup.remove(agent)
                errors.removeValue(forKey: agent)
            } catch {
                pendingCleanup.insert(agent)
                errors[agent] = error.localizedDescription
            }
        }
        saveChoices()
        refresh()
    }

    private func saveChoices() {
        defaults.set(allowed.map(\.rawValue).sorted(), forKey: Self.allowedKey)
        defaults.set(pendingCleanup.map(\.rawValue).sorted(), forKey: Self.cleanupKey)
        updateTracking(allowed)
    }
}
