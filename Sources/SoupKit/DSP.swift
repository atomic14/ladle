import Accelerate

/// Hann-windowed power spectrum in dBFS, ordered -fs/2...+fs/2. A full-scale tone reads 0 dB.
public final class Spectrum {
    public let size: Int
    private let setup: FFTSetup, log2n: vDSP_Length, window: [Float], scale: Float
    public init(size: Int) {
        self.size = size
        log2n = vDSP_Length(size.trailingZeroBitCount); setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        let s = vDSP.sum(window); scale = 1 / (s * s)
    }
    deinit { vDSP_destroy_fftsetup(setup) }
    /// Averages every full block of `size` samples in the interleaved input.
    public func db(_ iq: [Float]) -> [Float] {
        var re = [Float](repeating: 0, count: size), im = re, power = re, sum = re
        let blocks = iq.count / 2 / size
        let mi = blocks == 0 ? 0 : stride(from: 0, to: iq.count, by: 2).reduce(Float(0)) { $0 + iq[$1] } / Float(iq.count / 2)
        let mq = blocks == 0 ? 0 : stride(from: 1, to: iq.count, by: 2).reduce(Float(0)) { $0 + iq[$1] } / Float(iq.count / 2)
        for b in 0..<blocks {
            for k in 0..<size { let o = 2 * (b * size + k); re[k] = (iq[o] - mi) * window[k]; im[k] = (iq[o + 1] - mq) * window[k] }
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
                var s = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &s, 1, log2n, FFTDirection(FFT_FORWARD))   // complex input; vDSP.FFT is the real-input transform
                vDSP.squareMagnitudes(s, result: &power)
            } }
            vDSP.add(sum, power, result: &sum)
        }
        let g = scale / Float(max(blocks, 1)), h = size / 2
        return (0..<size).map { 10 * log10(max(sum[($0 + h) % size] * g, 1e-13)) }
    }
}
