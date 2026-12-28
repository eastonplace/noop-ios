import Observation

/// Local delivery evidence only. An ATT acknowledgement cannot establish
/// whether another receiver can see the strap's heart rate advertisement.
@MainActor @Observable
public final class BroadcastStatus {
    public enum Stage: Sendable { case unknown, requested, sent, declined }
    public private(set) var stage: Stage = .unknown
    public private(set) var requested: Bool?
    public var detail: String {
        guard let requested else { return "Broadcast status unknown" }
        let target = requested ? "on" : "off"
        switch stage {
        case .unknown: return "Broadcast status unknown"
        case .requested: return "Waiting to send the broadcast \(target) request."
        case .sent: return "Sent the broadcast \(target) request. Check the receiving device to confirm."
        case .declined: return "WHOOP declined the broadcast \(target) request. Actual state unknown."
        }
    }

    func update(_ stage: Stage, target: Bool? = nil) {
        self.requested = target
        self.stage = stage
    }
}
