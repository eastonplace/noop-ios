import Foundation

/// Power concentration in the 0.15...0.40 Hz RSA band, used only for sleep staging.
/// A linearly interpolated RR series on a 4 Hz grid is the sum of a periodic
/// triangular upsampler and an endpoint correction. This identity lets us run
/// Goertzel on 1 Hz values, in four bins at once, retaining the 4 Hz response.
/// Tables belong to the current night and are keyed by the duration in seconds.
struct RespiratorySpectrum {
    private typealias Vector = SIMD4<Double>
    private struct Bank {
        var cosine = Vector.zero, sine = Vector.zero
        var amplitude = Vector.zero, real = Vector.zero, imaginary = Vector.zero
    }
    private var tables = [Int: [Bank]]()

    private func coefficients(_ n: Int) -> [Bank] {
        let lower = Int(ceil(0.15 * Double(n))), upper = Int(floor(0.4 * Double(n)))
        guard lower <= upper else { return [] }
        return stride(from: lower, through: upper, by: 4).map { first in
            var bank = Bank()
            for k in first...min(first + 3, upper) {
                let lane = k - first
                let w = 2 * Double.pi * Double(k) / Double(n)
                bank.cosine[lane] = cos(w)
                bank.sine[lane] = sin(w)
                let gain = sin(w / 2) / sin(w / 8)
                bank.amplitude[lane] = gain * gain / 4
                for j in 1...3 {
                    let position = Double(j) / 4
                    bank.real[lane] += (1 - position) * cos(w * position)
                    bank.imaginary[lane] += (1 - position) * sin(w * position)
                }
            }
            return bank
        }
    }

    /// A second containing distinct beats has a lower sample on the incoming
    /// edge and a higher sample on the outgoing edge in both legacy stagers.
    /// Each outgoing jump contributes 3/4, 1/2 and 1/4 of its value at the
    /// following quarter seconds. The filter is the conjugate of the endpoint
    /// correction. A second transform is only needed for windows with jumps.
    mutating func concentration(_ values: ArraySlice<Double>, jumps: ArraySlice<Double>? = nil) -> Double? {
        let n = values.count - 1
        guard n >= 4, n <= 210, let first = values.first, let last = values.last else { return nil }
        if let jumps, jumps.count != values.count { return nil }
        let banks = tables[n] ?? coefficients(n)
        tables[n] = banks
        var sum = Vector.zero, peak = 0.0
        let jump = last - first
        for bank in banks {
            let multiplier = 2 * bank.cosine
            var a = Vector.zero, b = Vector.zero
            for value in values.dropLast() {
                let next = multiplier * a + (value - first) - b
                b = a
                a = next
            }
            var re = (bank.cosine * a - b) * bank.amplitude + bank.real * jump
            var im = bank.sine * a * bank.amplitude + bank.imaginary * jump
            if let jumps {
                a = .zero
                b = .zero
                for delta in jumps.dropLast() {
                    let next = multiplier * a + delta - b
                    b = a
                    a = next
                }
                let x = bank.cosine * a - b, y = bank.sine * a
                re += x * bank.real + y * bank.imaginary
                im += y * bank.real - x * bank.imaginary
            }
            let power = re * re + im * im
            peak = max(peak, power.max())
            sum += power
        }
        return sum.sum() > 1e-12 ? peak / sum.sum() : nil
    }
}
