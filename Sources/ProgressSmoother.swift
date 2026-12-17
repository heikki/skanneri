import Foundation

/// Follows a value that moves in steps, with a smooth speed.
/// The shown value has a speed that changes gradually, so it starts and stops softly.
/// It aims to reach each step at about the time the next step comes, and it never passes the last step.
@MainActor
final class ProgressSmoother {
    private var target = 0.0
    private var shown = 0.0
    private var speed = 0.0
    private var lastDate: Date?
    private var lastStep: Date?
    /// The time between two steps. The scanner sends its blocks at a steady pace.
    private var interval = 0.5
    /// How fast the speed follows its goal, in seconds. A bigger value gives a softer start.
    private let easing = 0.4

    func set(_ step: Double, at now: Date = Date()) {
        if step < target {
            // A new job starts from the beginning.
            reset()
        }
        _ = value(at: now)
        target = step
        if let lastStep {
            // Smooth the time between steps, because one late block must not change the speed much.
            interval = interval * 0.6 + min(max(now.timeIntervalSince(lastStep), 0.05), 3) * 0.4
        }
        lastStep = now
    }

    /// The scanner has sent the last block. The shown value then moves to the end in a short time.
    func finish() {
        _ = value(at: Date())
        target = 1
        interval = 0.15
    }

    func reset() {
        target = 0
        shown = 0
        speed = 0
        lastDate = nil
        lastStep = nil
        interval = 0.5
    }

    /// The value to show at a time. Several views ask for the same frame, so the same time gives the same value.
    func value(at date: Date) -> Double {
        guard let lastDate else {
            self.lastDate = date
            return shown
        }
        var time = date.timeIntervalSince(lastDate)
        guard time > 0 else { return shown }
        self.lastDate = date
        while time > 0 {
            let dt = min(time, 1.0 / 120)
            time -= dt
            // The goal speed reaches the step in a little more than one interval.
            let goal = max(0, target - shown) / (interval * 1.5)
            // The speed rises softly. It falls with the goal, so the value slows down before a step and never overshoots.
            speed = goal < speed ? goal : speed + (goal - speed) * min(1, dt / easing)
            shown = min(target, shown + speed * dt)
        }
        return shown
    }
}
