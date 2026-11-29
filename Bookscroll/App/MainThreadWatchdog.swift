#if DEBUG
import SwiftUI
import UIKit

/// UI tests: finds the moments the main thread is too busy to draw (the lag a person sees).
/// A background thread asks the main thread to answer every 50 ms; an answer that comes late
/// is a stall. Started with the `-UITestWatchdog` launch argument; the UI tests read the
/// stalls from the hidden `debug.watchdog` element. Compiled into debug builds only.
final class MainThreadWatchdog: @unchecked Sendable {
    static let argument = "-UITestWatchdog"
    static let shared = MainThreadWatchdog()
    /// Waits shorter than this are not kept.
    static let threshold: TimeInterval = 0.1

    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    private let lock = NSLock()
    /// (wall-clock start, length in seconds), oldest first; the newest 400.
    private var stalls: [(start: TimeInterval, length: TimeInterval)] = []
    private var started = false

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "Bookscroll.MainThreadWatchdog"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func run() {
        while true {
            let sent = Date().timeIntervalSince1970
            let clock = DispatchTime.now().uptimeNanoseconds
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            answered.wait()
            let length = TimeInterval(DispatchTime.now().uptimeNanoseconds - clock) / 1_000_000_000
            if length >= Self.threshold {
                lock.lock()
                stalls.append((sent, length))
                if stalls.count > 400 { stalls.removeFirst(stalls.count - 400) }
                lock.unlock()
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// "start:milliseconds" pairs, separated by ";". Start is seconds since 1970, which the
    /// UI test process shares, so it can keep only the stalls inside each of its steps.
    var report: String {
        lock.lock()
        defer { lock.unlock() }
        return stalls.map { String(format: "%.3f:%.0f", $0.start, $0.length * 1000) }.joined(separator: ";")
    }
}

/// The hidden element the UI tests read. Its value is read when asked, so nothing redraws.
struct WatchdogReadout: UIViewRepresentable {
    final class ReadoutView: UIView {
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.watchdog" } set {} }
        override var accessibilityLabel: String? { get { "Watchdog" } set {} }
        override var accessibilityValue: String? { get { MainThreadWatchdog.shared.report } set {} }
    }

    func makeUIView(context: Context) -> ReadoutView {
        let view = ReadoutView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ReadoutView, context: Context) {}
}
#endif

import SwiftUI

extension View {
    /// Debug builds with `-UITestWatchdog`: adds the watchdog's hidden readout. Otherwise
    /// nothing.
    @ViewBuilder
    func watchdogReadout() -> some View {
        #if DEBUG
        if MainThreadWatchdog.isRequested {
            overlay(alignment: .topTrailing) {
                WatchdogReadout().frame(width: 2, height: 2)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
