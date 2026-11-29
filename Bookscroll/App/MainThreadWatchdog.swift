import Darwin
import SwiftUI
import UIKit

#if DEBUG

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
    /// (wall-clock start, length in seconds, XCTest was reading the screen), oldest first;
    /// the newest 400.
    private var stalls: [(start: TimeInterval, length: TimeInterval, byTest: Bool)] = []
    /// What the main thread was doing during long stalls: (stall start, time into the stall,
    /// frames); the newest 60.
    private var samples: [(start: TimeInterval, at: TimeInterval, frames: [String])] = []
    private var started = false
    private var mainThread: thread_act_t = 0
    /// Buffers made before the main thread is stopped: nothing may allocate while it is
    /// stopped, because it could hold the allocator's lock.
    private let addresses = UnsafeMutablePointer<UInt>.allocate(capacity: 64)
    private let state = UnsafeMutablePointer<UInt64>.allocate(capacity: 64)
    private let frame = UnsafeMutablePointer<UInt>.allocate(capacity: 2)
    /// Times into a stall at which the main thread's stack is read.
    private static let sampleTimes: [TimeInterval] = [0.25, 0.75, 2, 5]

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        // `start` runs on the main thread.
        mainThread = mach_thread_self()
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
            var next = 0
            var byTest = false
            while true {
                let wait = next < Self.sampleTimes.count ? Self.sampleTimes[next] : 3600
                let deadline = DispatchTime(uptimeNanoseconds: clock + UInt64(wait * 1_000_000_000))
                if answered.wait(timeout: deadline) == .success { break }
                next += 1
                if let frames = sampleMainThread() {
                    // XCTest reads the screen on the app's main thread between gestures; a
                    // person using the app never waits for that.
                    // iOS also makes the keyboard the first time a text field is tapped, in every
                    // app; no app code runs then. Both are marked and left out by the test.
                    // A menu closing makes UIKit search the whole window for the next focused
                    // view (`_UIDeepestPreferredEnvironmentSearch`); in a debug build on a CI
                    // simulator that alone can take 2 s. It is marked too.
                    if frames.contains(where: { $0.hasPrefix("XCTAutomationSupport") || $0.hasPrefix("XCTest") || $0.contains("UIKeyboard") || $0.contains("DeepestPreferredEnvironmentSearch") }) { byTest = true }
                    lock.lock()
                    samples.append((sent, wait, frames))
                    if samples.count > 60 { samples.removeFirst(samples.count - 60) }
                    lock.unlock()
                }
            }
            let length = TimeInterval(DispatchTime.now().uptimeNanoseconds - clock) / 1_000_000_000
            if length >= Self.threshold {
                lock.lock()
                stalls.append((sent, length, byTest))
                if stalls.count > 400 { stalls.removeFirst(stalls.count - 400) }
                lock.unlock()
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Reads the main thread's stack: stops it, follows its frame pointers, starts it again,
    /// then names the addresses. Frames of the app are kept, after the top 4 of any library.
    private func sampleMainThread() -> [String]? {
        let thread = mainThread
        guard thread != 0, thread_suspend(thread) == KERN_SUCCESS else { return nil }
        var count = 0
        let mask: UInt = 0x0000_7FFF_FFFF_FFFF
        #if arch(arm64)
        let flavor = thread_state_flavor_t(6) // ARM_THREAD_STATE64
        var stateCount = mach_msg_type_number_t(68)
        let fpIndex = 29, pcIndex = 32, lrIndex = 30
        #else
        let flavor = thread_state_flavor_t(4) // x86_THREAD_STATE64
        var stateCount = mach_msg_type_number_t(42)
        let fpIndex = 6, pcIndex = 16, lrIndex = -1
        #endif
        let result = state.withMemoryRebound(to: natural_t.self, capacity: 128) {
            thread_get_state(thread, flavor, $0, &stateCount)
        }
        if result == KERN_SUCCESS {
            addresses[0] = UInt(state[pcIndex]) & mask
            count = 1
            if lrIndex >= 0 {
                addresses[1] = UInt(state[lrIndex]) & mask
                count = 2
            }
            var pointer = UInt(state[fpIndex]) & mask
            while pointer != 0 && count < 64 {
                var size: vm_size_t = 0
                let read = vm_read_overwrite(mach_task_self_, vm_address_t(pointer), 16, vm_address_t(UInt(bitPattern: frame)), &size)
                guard read == KERN_SUCCESS else { break }
                let previous = frame[0] & mask, back = frame[1] & mask
                guard back != 0 else { break }
                addresses[count] = back
                count += 1
                guard previous > pointer else { break }
                pointer = previous
            }
        }
        thread_resume(thread)
        guard count > 0 else { return nil }
        var frames: [String] = []
        for index in 0..<count {
            let (image, symbol) = Self.name(of: addresses[index])
            if index < 12 || image.contains("Bookscroll") {
                frames.append("\(image): \(symbol)")
            }
            if frames.count >= 24 { break }
        }
        return frames
    }

    private typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
    private static let demangle: Demangle? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return nil }
        return unsafeBitCast(symbol, to: Demangle.self)
    }()

    private static func name(of address: UInt) -> (image: String, symbol: String) {
        var info = Dl_info()
        guard address > 1, dladdr(UnsafeRawPointer(bitPattern: address - 1), &info) != 0 else { return ("?", String(address, radix: 16)) }
        let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
        guard let raw = info.dli_sname else { return (image, "?") }
        var symbol = String(cString: raw)
        if let demangle, let readable = demangle(raw, strlen(raw), nil, nil, 0) {
            symbol = String(cString: readable)
            free(readable)
        }
        if symbol.count > 160 { symbol = String(symbol.prefix(160)) + "…" }
        return (image, symbol)
    }

    /// The stack samples: "start:milliseconds into the stall" then the frames, one per line;
    /// samples separated by "§".
    var sampleReport: String {
        lock.lock()
        defer { lock.unlock() }
        return samples.map { sample in
            String(format: "%.3f:%.0f", sample.start, sample.at * 1000) + "\n" + sample.frames.joined(separator: "\n")
        }.joined(separator: "§")
    }

    /// "start:milliseconds" pairs, with ":t" when XCTest was seen reading the screen during the
    /// stall, separated by ";". Start is seconds since 1970, which the
    /// UI test process shares, so it can keep only the stalls inside each of its steps.
    var report: String {
        lock.lock()
        defer { lock.unlock() }
        return stalls.map { String(format: "%.3f:%.0f", $0.start, $0.length * 1000) + ($0.byTest ? ":t" : "") }.joined(separator: ";")
    }
}

/// The hidden element the UI tests read. Its value is read when asked, so nothing redraws.
struct WatchdogReadout: UIViewRepresentable {
    /// False: the stalls; true: the stack samples.
    var samples = false

    final class ReadoutView: UIView {
        var samples = false
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { samples ? "debug.watchdog.samples" : "debug.watchdog" } set {} }
        override var accessibilityLabel: String? { get { "Watchdog" } set {} }
        override var accessibilityValue: String? {
            get { samples ? MainThreadWatchdog.shared.sampleReport : MainThreadWatchdog.shared.report }
            set {}
        }
    }

    func makeUIView(context: Context) -> ReadoutView {
        let view = ReadoutView()
        view.samples = samples
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ReadoutView, context: Context) {}
}
#endif

extension View {
    /// Debug builds with `-UITestWatchdog`: adds the watchdog's hidden readout. Otherwise
    /// nothing.
    @ViewBuilder
    func watchdogReadout() -> some View {
        #if DEBUG
        if MainThreadWatchdog.isRequested {
            overlay(alignment: .topTrailing) {
                HStack(spacing: 2) {
                    WatchdogReadout().frame(width: 2, height: 2)
                    WatchdogReadout(samples: true).frame(width: 2, height: 2)
                }
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
