import Foundation
import NOOPBluetooth
@_spi(History) import NOOPStorage

extension SourceSession {
    /// Called by the protocol only after frame validation. A return permits ACK, a throw withholds it.
    public func commit(_ batch: StrapBatch) async throws -> CommitReceipt {
        guard let device = source.peripheralID, batch.deviceID == device,
              batch.samples.allSatisfy({ $0.deviceID == device && $0.family == batch.family }) else {
            throw StorageError.staleSource
        }
        var wire = Data()
        wire.reserveCapacity(batch.frames.reduce(0) { $0 + $1.count + 4 })
        for frame in batch.frames {
            guard var length = UInt32(exactly: frame.count)?.bigEndian else { throw StorageError.invalid("frame length") }
            withUnsafeBytes(of: &length) { wire.append(contentsOf: $0) }
            wire.append(frame)
        }
        let decoded = Self.translate(batch.samples)
        let batchID: String
        if batch.historical, !wire.isEmpty {
            // Cursors wrap. Use the complete delimited bytes and token to identify exact redelivery.
            var identity = wire
            if let end = batch.endToken { identity.append(end) }
            batchID = "history.\(device.uuidString).\(identity.contentID)"
        } else {
            // Realtime frame content may repeat at different timestamps. Include decoded times in the identity.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let digest = try encoder.encode(batch.samples).contentID
            batchID = "live.\(device.uuidString).\(digest)"
        }
        let packet = SensorBatch(id: batchID, samples: decoded, raw: wire.isEmpty ? nil : wire, cursor: batch.endToken)
        do {
            return try await store.ingest(packet, for: token)
        } catch StorageError.conflictingReceipt where batch.historical {
            // Re-decode only on conflict. The saved interval may extend beyond
            // today's accepted range. Use its upper bound for verification only.
            let anchor = try await store.historyAnchor(packet, device: device, for: token)
            let dates = batch.samples.lazy.map(\.date)
            let through = max(anchor.through, dates.max() ?? .distantPast)
            let proof = try StrapReplay.decode(batch.frames, family: batch.family, deviceID: device,
                                               observedAt: through)
            guard proof.historical, proof.endToken == batch.endToken, proof.endTimestamp == batch.endTimestamp else {
                throw StorageError.conflictingReceipt
            }
            if let first = dates.min(), let last = dates.max() {
                guard proof.samples.filter({ (first...last).contains($0.date) }) == batch.samples else {
                    throw StorageError.conflictingReceipt
                }
            }
            try Task.checkCancellation()
            return try await store.extendHistory(packet, anchor: anchor, decoded: Self.translate(proof.samples))
        }
    }

    public static func translate(_ values: [StrapSample]) -> [SensorSample] {
        var rows: [SensorSample] = []
        rows.reserveCapacity(values.count * 4)
        struct Instant: Hashable { let transport: String; let date: Date }
        var nextOrdinal: [Instant: Int] = [:]
        for sample in values {
            let at = sample.date, origin = sample.transport.rawValue
            func emit(_ kind: SampleKind, _ value: Double?, _ secondary: Double? = nil, _ tertiary: Double? = nil) {
                guard let value, value.isFinite else { return }
                rows.append(SensorSample(kind, at: at, value: value, secondary: secondary, tertiary: tertiary, transport: origin))
            }
            if let worn = sample.worn { emit(.worn, worn ? 1 : 0) }
            emit(.heartRate, sample.bpm.map(Double.init))
            if !sample.rr.isEmpty {
                let key = Instant(transport: origin, date: at)
                var ordinal = nextOrdinal[key, default: 0]
                for rr in sample.rr {
                    let suspect = sample.family == .whoop5 && rr == 500 &&
                        (sample.transport == .historical || sample.transport == .standard) &&
                        sample.bpm.map { (1..<100).contains($0) } == true
                    rows.append(SensorSample(.rr, at: at, value: Double(rr), ordinal: ordinal,
                                             transport: origin, suspect: suspect ? true : nil))
                    ordinal += 1
                }
                nextOrdinal[key] = ordinal
            }
            emit(.skinTemperature, sample.skinTemperature)
            emit(.skinTemperatureRaw, sample.skinTemperatureRaw.map(Double.init))
            emit(.respiration, sample.respiratoryRate)
            emit(.respirationRaw, sample.respirationRaw.map(Double.init))
            emit(.spo2, sample.spo2)
            emit(.oxygenRaw, sample.red.map(Double.init), sample.infrared.map(Double.init))
            emit(.motion, sample.motion)
            if let g = sample.gravity { emit(.gravity, g.x, g.y, g.z) }
            emit(.stepCounter, sample.stepCounter.map(Double.init))
            emit(.activityClass, sample.activityClass.map(Double.init))
            emit(.sleepState, sample.sleepState.map(Double.init))
        }
        return rows
    }
}
