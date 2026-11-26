import AppKit
import Combine
import SwiftUI

@main
enum OpenAIInferenceMeter {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        if arguments.count == 3 && ["--preview", "--preview-dark"].contains(arguments[1]) {
            do {
                try renderPreview(path: arguments[2], dark: arguments[1] == "--preview-dark")
            } catch {
                fputs("Could not render the sample preview.\n", stderr)
                exit(1)
            }
            return
        }

        let controller = MeterController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }

    @MainActor
    private static func renderPreview(path: String, dark: Bool) throws {
        let now = ISO8601DateFormatter().date(from: "2026-06-18T20:30:00Z")!
        let day = CostPeriod.today.start(at: now)
        let items: [(String, Decimal)] = [
            ("gpt-6.2-astra, output_tokens", 6.28), ("gpt-6.2-astra, input_tokens", 4.12),
            ("gpt-6.1-sol, output_tokens", 1.72), ("gpt-6.1-sol, input_tokens", 0.24),
            ("text-embedding-3-small, input", 0.12), ("gpt-6.1-sol, cached_input_tokens", -0.06)
        ]
        let buckets = [(0, Decimal(1)), (-1, Decimal(3.2)), (-10, Decimal(13.1))].map { offset, multiplier in
            let date = day.addingTimeInterval(Double(offset) * 86_400)
            return CostBucket(startTime: Int64(date.timeIntervalSince1970), results: items.map { item, amount in
                CostBucket.Entry(amount: .init(value: amount * multiplier, currency: "usd"), lineItem: item)
            })
        }
        let snapshot = CostSnapshot(queriedAt: now, fetchedAt: now, buckets: buckets)
        let view = MeterView(model: MeterModel(sample: snapshot), sample: true)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "en_US"))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2

        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

@MainActor
final class MeterController: NSObject, NSApplicationDelegate {
    private let model = MeterModel()
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var subscriptions: Set<AnyCancellable> = []
    private var rolloverTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        item.autosaveName = "OpenAIInferenceMeter"
        item.button?.target = self
        item.button?.action = #selector(togglePopover)

        popover.behavior = .transient
        popover.contentSize = NSSize(width: MeterView.width, height: MeterView.height)
        popover.contentViewController = NSHostingController(rootView: MeterView(model: model))

        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
            self?.updateStatusItem()
        }.store(in: &subscriptions)

        Timer.publish(every: MeterModel.refreshInterval, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.model.refreshIfDue() }
            .store(in: &subscriptions)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
                self?.model.refreshIfDue()
                self?.scheduleDayChange()
            }
            .store(in: &subscriptions)

        updateStatusItem()
        scheduleDayChange()
        model.refresh()
    }

    private func scheduleDayChange() {
        rolloverTimer?.invalidate()
        let tomorrow = CostPeriod.today.start(at: .now).addingTimeInterval(86_401)
        let timer = Timer(fire: tomorrow, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItem()
                self?.model.refreshIfDue()
                self?.scheduleDayChange()
            }
        }
        rolloverTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateStatusItem() {
        guard let button = item?.button else { return }
        let spend = MenuBarSpend(snapshot: model.snapshot, scope: model.scope, now: .now)
        button.title = spend.title
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        button.toolTip = spend.description
        button.setAccessibilityLabel(spend.description)
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item?.button else { return }
        model.syncLoginStatus()
        model.refreshIfDue()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}
