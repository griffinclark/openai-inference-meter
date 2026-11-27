import AppKit
import SwiftUI

struct MeterView: View {
    static let width: CGFloat = 402
    static let height: CGFloat = 444

    @ObservedObject var model: MeterModel
    var sample = false

    @State private var period: CostPeriod = .today
    @State private var showingSettings = false
    @State private var confirmingDisconnect = false
    @State private var key = ""
    @State private var project = ""
    @State private var scope: CostScope = .inference
    @State private var validation: String?
    @State private var saveTask: Task<Void, Never>?

    private let teal = Color(nsColor: .systemTeal)
    private let costDashboard = URL(string: "https://platform.openai.com/usage")!
    private let adminKeys = URL(string: "https://platform.openai.com/settings/organization/admin-keys")!

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showingSettings {
                settings
            } else if let snapshot = model.snapshot {
                dashboard(snapshot)
            } else {
                connection
            }
            Divider()
            footer
        }
        .frame(width: Self.width, height: Self.height)
        .background(.background)
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            closeSettings()
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "waveform")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(teal)
                .frame(width: 36, height: 36)
                .background(teal.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("OpenAI")
                    .font(.system(size: 15, weight: .semibold))
                Text(showingSettings ? "Billing source" : model.scope.rawValue + (model.scope == .inference ? " costs" : ""))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()

            if !sample {
                if model.loading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Refreshing billing data")
                } else if model.connected && !showingSettings {
                    Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                        .labelStyle(.iconOnly)
                        .help("Refresh billing data")
                }

                Menu {
                    Button(showingSettings ? "Back to billing" : "Settings…") {
                        if showingSettings { closeSettings() } else { editSettings() }
                    }
                    Link("Open OpenAI Usage", destination: costDashboard)
                    Button(model.opensAtLogin ? "Disable Open at Login" : "Open at Login", action: model.toggleLogin)
                    Divider()
                    Button("Quit OpenAI Inference Meter") { NSApplication.shared.terminate(nil) }
                } label: {
                    Label("Billing meter options", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
                .fixedSize()
                .help("Billing meter options")
                .accessibilityLabel("Billing meter options")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    private func dashboard(_ snapshot: CostSnapshot) -> some View {
        TimelineView(.periodic(from: sample ? snapshot.queriedAt : .now, by: 60)) { context in
            let now = sample ? snapshot.queriedAt : context.date
            let lines = snapshot.lines(for: period, scope: model.scope, now: now)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    ForEach(CostPeriod.allCases) { option in
                        let lines = snapshot.lines(for: option, scope: model.scope, now: now)
                        periodCard(option, totals: CurrencyTotal.totals(for: lines))
                    }
                }
                .padding(.bottom, 16)

                HStack {
                    Text("By line item").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(period.dateLabel(at: now))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 5)

                if lines.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(snapshot.covers(period, now: now)
                             ? "No \(model.scope == .inference ? "inference " : "")charges reported for this range."
                             : "Waiting for a refresh for this range.")
                            .font(.system(size: 12, weight: .medium))
                        Text("OpenAI may report charges after usage.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 16)
                    Spacer(minLength: 0)
                } else if sample {
                    lineItems(lines)
                    Spacer(minLength: 0)
                } else {
                    ScrollView { lineItems(lines) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 9)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func periodCard(_ option: CostPeriod, totals: [CurrencyTotal]) -> some View {
        let selected = period == option
        let amount = totals.isEmpty ? "—" : totals.count == 1 ? totals[0].formatted : "Multiple currencies"
        return Button { period = option } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(option.rawValue)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(amount)
                    .font(.system(size: totals.count > 1 ? 12 : 19, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background(selected ? teal.opacity(0.11) : Color.primary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? teal.opacity(0.43) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.rawValue)
        .accessibilityValue(totals.isEmpty ? "No reported charges" : amount)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func lineItems(_ lines: [CostLine]) -> some View {
        let grouped = Dictionary(grouping: lines, by: \.currency)
        let totals = CurrencyTotal.totals(for: lines)

        return VStack(alignment: .leading, spacing: 10) {
            ForEach(totals) { total in
                let group = grouped[total.currency, default: []]
                let largest = group.map { abs($0.amount) }.max() ?? 0
                if totals.count > 1 {
                    Text("\(total.currency)  \(total.formatted)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                ForEach(group) { line in
                    let fraction = largest == 0 ? 0 : NSDecimalNumber(decimal: abs(line.amount) / largest).doubleValue
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(line.item).font(.system(size: 12)).lineLimit(2).help(line.item)
                            Spacer(minLength: 8)
                            Text(line.formatted)
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .fixedSize()
                        }
                        GeometryReader { proxy in
                            Capsule().fill(.primary.opacity(0.065))
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill((line.amount < 0 ? Color.green : teal).opacity(0.65))
                                        .frame(width: proxy.size.width * fraction)
                                }
                        }
                        .frame(height: 3)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.trailing, 2)
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: model.connected ? "clock.arrow.circlepath" : "key")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(teal)
                .accessibilityHidden(true)
                .padding(.bottom, 5)

            if model.loading {
                Text("Checking OpenAI billing…").font(.title3.bold())
                Text("Reading your latest reported API charges.").foregroundStyle(.secondary)
            } else if case .unauthorized? = model.error as? CostsError {
                Text("Billing access denied").font(.title3.bold())
                Text(CostsError.unauthorized.localizedDescription).foregroundStyle(.secondary)
                Link("Open OpenAI Admin API keys", destination: adminKeys)
                Button("Replace Billing Key", action: editSettings)
                    .buttonStyle(.borderedProminent)
            } else if let error = model.error {
                Text("Waiting for billing data").font(.title3.bold())
                Text(error.localizedDescription).foregroundStyle(.secondary)
                Button("Billing Source Settings", action: editSettings)
            } else {
                Text("Connect your OpenAI billing").font(.title3.bold())
                Text("Add an organization Admin API key to load your reported charges.")
                    .foregroundStyle(.secondary)
                Button("Set Up Billing Source", action: editSettings)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 25)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Admin API key").font(.system(size: 12, weight: .semibold))
                SecureField("Admin API key", text: $key,
                            prompt: Text(model.connected ? "Leave blank to keep the saved key" : "Paste your OpenAI Admin API key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .disabled(saveTask != nil)
                Link("Open OpenAI Admin API keys", destination: adminKeys)
                    .font(.system(size: 11))
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Filter spend by project (optional)").font(.system(size: 12, weight: .semibold))
                TextField("Project ID", text: $project, prompt: Text("proj_… · All projects when blank"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .disabled(saveTask != nil)
            }

            VStack(alignment: .leading, spacing: 5) {
                Picker("Show charges", selection: $scope) {
                    ForEach(CostScope.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.segmented)
                .disabled(saveTask != nil)
                Text("Inference uses recognized model-usage line items.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if let validation {
                Text(validation).font(.caption).foregroundStyle(.red)
            }
            Spacer(minLength: 0)

            HStack {
                if model.connected {
                    Button("Disconnect…") { confirmingDisconnect = true }
                        .disabled(saveTask != nil)
                        .confirmationDialog("Remove the saved Admin API key?", isPresented: $confirmingDisconnect) {
                            Button("Disconnect", role: .destructive) {
                                do {
                                    try model.disconnect()
                                    closeSettings()
                                } catch {
                                    validation = error.localizedDescription
                                }
                            }
                        }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: closeSettings)
                Button(saveTask == nil ? "Save" : "Checking…", action: saveSettings)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saveTask != nil)
            }
        }
        .padding(18)
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 6) {
            if sample {
                Text("Sample data")
                Spacer()
                Text("Reported costs can lag")
            } else if let loginError = model.loginError {
                Text(loginError)
                Spacer()
            } else if let snapshot = model.snapshot {
                if let error = model.error {
                    Text("Refresh failed · \(error.localizedDescription)")
                    Spacer()
                }
                Text("Checked \(snapshot.fetchedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                    .help("Time of the last successful API request")
                if model.error == nil {
                    Spacer()
                    Text("Reported costs can lag")
                }
            } else {
                Text(model.connected ? "Reported costs can lag" : "Credentials kept in macOS Keychain")
                Spacer()
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .frame(minHeight: 24, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }

    private func editSettings() {
        key = ""
        project = model.project
        scope = model.scope
        validation = nil
        showingSettings = true
    }

    private func closeSettings() {
        saveTask?.cancel()
        saveTask = nil
        key = ""
        validation = nil
        showingSettings = false
    }

    private func saveSettings() {
        guard saveTask == nil else { return }
        validation = nil
        saveTask = Task { [key, project, scope] in
            do {
                try await model.save(key: key, project: project, scope: scope)
                guard !Task.isCancelled else { return }
                closeSettings()
            } catch {
                guard !Task.isCancelled else { return }
                saveTask = nil
                validation = error.localizedDescription
            }
        }
    }
}
