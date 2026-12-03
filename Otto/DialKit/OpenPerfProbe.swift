#if DEBUG || OTTO_LAB
import AppKit
import QuartzCore

// MARK: - Otto Lab: how smooth is the notch opening?
//
// `dial open-perf` closes the notch, opens it as a click would, and records
// the time between frames for the next 0.7 s on the notch's display. The
// result — frame count, the longest gap, every gap over 20 ms — lands in
// /tmp/otto-perf.txt. A frame at 120 Hz is 8.3 ms; a gap of 30 ms is three
// frames dropped, the stutter people see.

@available(macOS 14.0, *)
@MainActor
final class OpenPerfProbe: NSObject {
    static let shared = OpenPerfProbe()
    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    private var label = ""

    func run(_ label: String) {
        self.label = label
        let notch = NotchController.shared
        notch.forceCollapse()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            self.start()
            notch.triggerExpand(trigger: .click)
        }
    }

    private func start() {
        stamps = []
        link?.invalidate()
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self.finish()
        }
    }

    @objc private func tick(_ link: CADisplayLink) { stamps.append(link.timestamp) }

    private func finish() {
        link?.invalidate()
        link = nil
        let gaps = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1000 }
        let longest = gaps.max() ?? 0
        let slow = gaps.enumerated().filter { $0.element > 20 }
            .map { "#\($0.offset)=\(String(format: "%.0f", $0.element))ms" }
        let line = "\(label): frames=\(stamps.count) max=\(String(format: "%.1f", longest))ms slow=[\(slow.joined(separator: " "))]\n"
        if let handle = FileHandle(forWritingAtPath: "/tmp/otto-perf.txt") {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? line.write(toFile: "/tmp/otto-perf.txt", atomically: true, encoding: .utf8)
        }
    }
}
#endif
