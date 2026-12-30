import Foundation

/// A mirrored display may be inactive in CGDisplayIsActive while online.
/// Switching iPad apps, an idle desktop and lack of input are not disconnects.
public enum SessionObservation: Equatable {
    case absent, online, noDisplay, unknown
    public static func observe(listed: Bool, displayOnline: Bool?) -> Self {
        guard listed else { return .absent }
        guard let displayOnline else { return .unknown }
        return displayOnline ? .online : .noDisplay
    }
}

public enum SessionAction: Equatable {
    case keep, release, retireStale
}

/// Lives only in the single worker created for an authenticated connection.
/// The clock is the Mac's monotonic uptime, not a wall clock or an idle timer.
public struct SessionLifetime {
    private let started: TimeInterval
    private var lastGood: TimeInterval?
    private var missingSince: TimeInterval?
    private var sawSession = false
    private var absentSince: TimeInterval?

    public init(start: TimeInterval) { started = start }

    public mutating func update(_ sample: SessionObservation, at time: TimeInterval) -> SessionAction {
        switch sample {
        case .online:
            sawSession = true
            lastGood = time
            absentSince = nil
            missingSince = nil
        case .absent:
            missingSince = nil
            if !sawSession { return time - started >= 33 ? .release : .keep }
            if absentSince == nil { absentSince = time }
            if let since = absentSince, time - since >= 2.5 { return .release }
        case .noDisplay:
            sawSession = true
            absentSince = nil
            if missingSince == nil { missingSince = time }
            // Let Sidecar settle during entry, rotation and a transient link loss.
            if let since = missingSince, time - since >= (lastGood == nil ? 20 : 12) {
                return .retireStale
            }
        case .unknown:
            // An unsuccessful macOS query alone never authorizes a disconnect.
            absentSince = nil
            missingSince = nil
            if !sawSession && time - started >= 33 { return .release }
        }
        return .keep
    }
}
