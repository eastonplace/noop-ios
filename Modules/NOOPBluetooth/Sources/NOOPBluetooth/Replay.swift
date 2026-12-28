import Foundation

public extension StrapStatus {
    /// A live standard HR measurement alone does not authorize commands.
    var verifiedDevice: StrapDevice? {
        switch self {
        case .ready(let device), .syncing(let device): device
        default: nil
        }
    }
}

public extension StrapClient {
    var activeID: UUID? { status.verifiedDevice?.id }
}

/// Decode one archived block or live packet using the same integrity checks as
/// the active radio, without creating a central manager or sending an ACK.
public enum StrapReplay {
    public enum Failure: Error, Equatable { case invalidFrame, invalidBlock, invalidLiveSample }

    public static func decode(_ frames: [Data], family: StrapFamily, deviceID: UUID,
                              observedAt: Date) throws -> StrapBatch {
        guard !frames.isEmpty, frames.count <= 4096,
              frames.reduce(0, { $0 + $1.count }) <= 4 * 1024 * 1024 else { throw Failure.invalidBlock }
        let device = StrapDevice(id: deviceID, name: family.title, family: family, rssi: nil)
        let h = family.headerSize
        var deframer = Deframer(family)
        var samples: [StrapSample] = []
        var token: Data?
        var timestamp: UInt32?
        var historical = false
        for (index, bytes) in frames.enumerated() {
            let outputs = deframer.read(bytes)
            guard outputs.count == 1, case .packet(let packet) = outputs[0], packet.count == bytes.count else {
                throw Failure.invalidFrame
            }
            let type = packet[h]
            let meta = type == 49 || (family == .whoop5 && type == 56)
            if index == 0 { historical = meta }
            if !historical {
                guard type == 40, let sample = Sensors.live(packet, device: device, now: observedAt) else {
                    throw Failure.invalidLiveSample
                }
                samples.append(sample)
            } else if index == 0 {
                guard packet[h + 2] == 1 else { throw Failure.invalidBlock }
            } else if index == frames.count - 1 {
                guard meta, packet[h + 2] == 2, h + 21 <= packet.count - 4 else { throw Failure.invalidBlock }
                token = Data(packet[(h+13)..<(h+21)])
                timestamp = packet.word(h + 3)
            } else if meta {
                throw Failure.invalidBlock
            } else if let sample = Sensors.history(packet, device: device, now: observedAt) {
                samples.append(sample)
            }
        }
        if historical && token == nil { throw Failure.invalidBlock }
        return StrapBatch(deviceID: deviceID, family: family, samples: samples, frames: frames,
                          historical: historical, endToken: token, endTimestamp: timestamp)
    }
}
