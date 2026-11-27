import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class MeterModel: ObservableObject {
    static let refreshInterval: TimeInterval = 30 * 60

    @Published private(set) var connected = false
    @Published private(set) var project = ""
    @Published private(set) var scope: CostScope = .inference
    @Published private(set) var snapshot: CostSnapshot?
    @Published private(set) var loading = false
    @Published private(set) var error: (any Error)?
    @Published private(set) var opensAtLogin = false
    @Published private(set) var loginError: String?

    private let defaults: UserDefaults
    private let credentials: CredentialStore
    private let client: CostsClient
    private var lastAttempt: Date?
    private var refreshTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, credentials: CredentialStore = CredentialStore(),
         client: CostsClient = CostsClient(), sample: CostSnapshot? = nil) {
        self.defaults = defaults
        self.credentials = credentials
        self.client = client
        if let sample {
            snapshot = sample
            return
        }
        project = defaults.string(forKey: "ProjectID") ?? ""
        scope = defaults.string(forKey: "CostScope").flatMap(CostScope.init(rawValue:)) ?? .inference
        do {
            connected = try credentials.read() != nil
        } catch {
            self.error = error
        }
        syncLoginStatus()
    }

    func save(key: String, project: String, scope: CostScope) async throws {
        try Task.checkCancellation()
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !project.isEmpty {
            guard project.hasPrefix("proj_"), project.count > 5,
                  project.dropFirst(5).utf8.allSatisfy(Self.isIdentifierByte) else {
                throw CostsError.project
            }
        }
        let verified: CostSnapshot?
        if candidate.isEmpty {
            guard connected else { throw CostsError.credentials }
            verified = nil
        } else {
            guard candidate.hasPrefix("sk-"), candidate.count > 10,
                  candidate.utf8.allSatisfy(Self.isIdentifierByte) else { throw CostsError.credentials }
            verified = try await client.fetch(key: candidate, project: project.isEmpty ? nil : project)
            try Task.checkCancellation()
            try credentials.save(candidate)
        }

        let changedSource = verified != nil || self.project != project
        if changedSource { clearBilling() }
        connected = true
        self.project = project
        self.scope = scope
        defaults.set(project, forKey: "ProjectID")
        defaults.set(scope.rawValue, forKey: "CostScope")
        if let verified {
            snapshot = verified
            lastAttempt = verified.queriedAt
        } else if changedSource || snapshot == nil {
            refresh()
        }
    }

    private static func isIdentifierByte(_ value: UInt8) -> Bool {
        (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value)
            || value == 45 || value == 95
    }

    func disconnect() throws {
        try credentials.remove()
        connected = false
        clearBilling()
    }

    private func clearBilling() {
        refreshTask?.cancel()
        refreshTask = nil
        snapshot = nil
        loading = false
        lastAttempt = nil
        error = nil
    }

    func refreshIfDue(now: Date = .now) {
        if let lastAttempt,
           CostPeriod.today.start(at: lastAttempt) == CostPeriod.today.start(at: now),
           now.timeIntervalSince(lastAttempt) < Self.refreshInterval { return }
        refresh(now: now)
    }

    func refresh(now: Date = .now) {
        guard connected, refreshTask == nil else { return }
        let key: String
        do {
            guard let stored = try credentials.read() else {
                connected = false
                clearBilling()
                throw CostsError.disconnected
            }
            key = stored
        } catch {
            lastAttempt = now
            self.error = error
            return
        }

        lastAttempt = now
        loading = true
        let project = project.isEmpty ? nil : project
        refreshTask = Task { [weak self, client] in
            do {
                let snapshot = try await client.fetch(key: key, project: project, now: now)
                guard !Task.isCancelled else { return }
                self?.snapshot = snapshot
                self?.error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = error
            }
            self?.refreshTask = nil
            self?.loading = false
        }
    }

    func syncLoginStatus() {
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func toggleLogin() {
        do {
            if opensAtLogin {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            syncLoginStatus()
            loginError = SMAppService.mainApp.status == .requiresApproval
                ? "Allow OpenAI Inference Meter in System Settings → Login Items." : nil
        } catch {
            syncLoginStatus()
            loginError = "Could not change Open at Login. Check System Settings → Login Items."
        }
    }
}
