import AVFoundation
import Metal

enum Mat3 {
    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                for k in 0..<3 {
                    r[i * 3 + j] += a[i * 3 + k] * b[k * 3 + j]
                }
            }
        }
        return r
    }

    static func vec(_ a: [Double], _ v: [Double]) -> [Double] {
        var result = [Double](repeating: 0, count: 3)
        for i in 0..<3 {
            result[i] = a[i * 3] * v[0] + a[i * 3 + 1] * v[1] + a[i * 3 + 2] * v[2]
        }
        return result
    }

    static func inv(_ m: [Double]) -> [Double]? {
        let a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5], g = m[6], h = m[7], i = m[8]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        if abs(det) < 1e-12 { return nil }
        let k = 1 / det
        return [(e * i - f * h) * k, (c * h - b * i) * k, (b * f - c * e) * k,
                (f * g - d * i) * k, (a * i - c * g) * k, (c * d - a * f) * k,
                (d * h - e * g) * k, (b * g - a * h) * k, (a * e - b * d) * k]
    }

    static func xyz(_ x: Double, _ y: Double) -> [Double] {
        [x / y, 1, (1 - x - y) / y]
    }

    static let bradford: [Double] = [0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296]

    static func adapt(from src: [Double], to dst: [Double]) -> [Double] {
        guard let bi = inv(bradford) else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        let s = vec(bradford, src)
        let d = vec(bradford, dst)
        let diag: [Double] = [d[0] / s[0], 0, 0, 0, d[1] / s[1], 0, 0, 0, d[2] / s[2]]
        return mul(bi, mul(diag, bradford))
    }
}

final class RawEngine {
    private let device = MTLCreateSystemDefaultDevice()!
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private var rawTex: MTLTexture?
    private var scene: [MTLTexture] = []
    private var flip = 0
    private(set) var rawW = 4032
    private(set) var rawH = 3024
    private(set) var black: Float = 0
    private(set) var invRange: Float = 1
    private(set) var baseGain: Float = 1
    private(set) var note = ""

    init() {
        queue = device.makeCommandQueue()!
        let lib = device.makeDefaultLibrary()!
        pipeline = try! device.makeComputePipelineState(function: lib.makeFunction(name: "rawDevelop")!)
    }

    func outputSize(cropUHD: Bool) -> (Int, Int) {
        cropUHD ? (3840, 2160) : (rawW, rawH)
    }

    private func nums(_ any: Any?) -> [Double] {
        if let a = any as? [Double] { return a }
        if let a = any as? [NSNumber] { return a.map { $0.doubleValue } }
        if let a = any as? [Any] { return a.compactMap { ($0 as? NSNumber)?.doubleValue } }
        if let n = any as? NSNumber { return [n.doubleValue] }
        return []
    }

    private func kelvin(_ illuminant: Int) -> Double {
        switch illuminant {
        case 17: return 2856
        case 18: return 4874
        case 19: return 6774
        case 20: return 5503
        case 21: return 6504
        case 22: return 7504
        case 23: return 5003
        default: return 5000
        }
    }

    private func cameraToRec2020(_ dng: [String: Any]) -> [Double]? {
        let neutral = nums(dng["AsShotNeutral"])
        let cm1 = nums(dng["ColorMatrix1"])
        let cm2 = nums(dng["ColorMatrix2"])
        guard neutral.count == 3, cm1.count == 9, cm2.count == 9, neutral.allSatisfy({ $0 > 0 }) else { return nil }
        let t1 = kelvin(Int(nums(dng["CalibrationIlluminant1"]).first ?? 17))
        let t2 = kelvin(Int(nums(dng["CalibrationIlluminant2"]).first ?? 21))
        var w = 0.5
        var cm = cm1
        for _ in 0..<12 {
            cm = zip(cm1, cm2).map { w * $0 + (1 - w) * $1 }
            guard let ci = Mat3.inv(cm) else { return nil }
            let xw = Mat3.vec(ci, neutral)
            let sum = xw[0] + xw[1] + xw[2]
            if sum <= 0 { break }
            let x = xw[0] / sum
            let y = xw[1] / sum
            let n = (x - 0.3320) / (0.1858 - y)
            var t = 449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33
            t = min(max(t, min(t1, t2)), max(t1, t2))
            if abs(t1 - t2) > 1 {
                let m = 1 / t
                let m1 = 1 / t1
                let m2 = 1 / t2
                w = min(max((m - m2) / (m1 - m2), 0), 1)
            }
        }
        guard let ci = Mat3.inv(cm) else { return nil }
        let xw = Mat3.vec(ci, neutral)
        let wy = xw[1] == 0 ? 1 : xw[1]
        let whiteN = xw.map { $0 / wy }
        let d50 = Mat3.xyz(0.3457, 0.3585)
        let d65 = Mat3.xyz(0.3127, 0.3290)
        let toXYZ50 = Mat3.mul(Mat3.adapt(from: whiteN, to: d50), ci)
        let toXYZ65 = Mat3.mul(Mat3.adapt(from: d50, to: d65), toXYZ50)
        let xyz2020: [Double] = [1.7166511880, -0.3556707838, -0.2533662814,
                                 -0.6666843518, 1.6164812366, 0.0157685458,
                                 0.0176398574, -0.0427706133, 0.9421031212]
        return Mat3.mul(xyz2020, toXYZ65)
    }

    func develop(_ pb: CVPixelBuffer, meta: [String: Any], cropUHD: Bool, ev: Float) -> (texture: MTLTexture, width: Int, height: Int)? {
        let W = CVPixelBufferGetWidth(pb)
        let H = CVPixelBufferGetHeight(pb)
        guard W >= 3840, H >= 2160 else { return nil }
        rawW = W
        rawH = H
        if rawTex == nil || rawTex!.width != W || rawTex!.height != H {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: W, height: H, mipmapped: false)
            d.usage = .shaderRead
            rawTex = device.makeTexture(descriptor: d)
        }
        guard let rt = rawTex else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(pb) {
            rt.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: base, bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)

        let dng = (meta["{DNG}"] as? [String: Any]) ?? [:]
        let bl = nums(dng["BlackLevel"])
        let blk = bl.isEmpty ? 0 : bl.reduce(0, +) / Double(bl.count)
        let wl = nums(dng["WhiteLevel"]).first ?? 16383
        let range = max(wl - blk, 1)
        let be = nums(dng["BaselineExposure"]).first ?? 0
        black = Float(blk)
        invRange = Float(1 / range)
        baseGain = Float(pow(2.0, be))

        var m = cameraToRec2020(dng)
        if m == nil {
            let n = nums(dng["AsShotNeutral"])
            let wb: [Double] = n.count == 3 && n.allSatisfy({ $0 > 0 }) ? [n[1] / n[0], 1, n[1] / n[2]] : [1, 1, 1]
            let srgb2020: [Double] = [0.627404, 0.329283, 0.043313, 0.069097, 0.919540, 0.011362, 0.016391, 0.088013, 0.895595]
            m = Mat3.mul(srgb2020, [wb[0], 0, 0, 0, wb[1], 0, 0, 0, wb[2]])
            note = "approximate colors, no camera matrix in the frame"
        } else {
            note = ""
        }
        let mat = m ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]

        let (outW, outH) = outputSize(cropUHD: cropUHD)
        let cropX = cropUHD ? ((W - outW) / 2) & ~1 : 0
        let cropY = cropUHD ? ((H - outH) / 2) & ~1 : 0

        var rp = [Float](repeating: 0, count: 32)
        rp[0] = Float(outW)
        rp[1] = Float(outH)
        rp[2] = Float(cropX)
        rp[3] = Float(cropY)
        rp[4] = black
        rp[5] = invRange
        rp[6] = baseGain * pow(2, ev)
        for i in 0..<9 { rp[8 + i] = Float(mat[i]) }

        let vig = nums(dng["FixVignetteRadial"])
        if vig.count >= 5 {
            let cx = vig.count >= 7 ? vig[5] : 0.5
            let cy = vig.count >= 7 ? vig[6] : 0.5
            let cxPx = cx * Double(W)
            let cyPx = cy * Double(H)
            let maxDist = max(hypot(cxPx, cyPx), hypot(Double(W) - cxPx, cyPx), hypot(cxPx, Double(H) - cyPx), hypot(Double(W) - cxPx, Double(H) - cyPx))
            let edgeGain = 1 + vig[0] + vig[1] + vig[2] + vig[3] + vig[4]
            if maxDist > 1, edgeGain > 0.8, edgeGain < 4 {
                rp[7] = 1
                for i in 0..<5 { rp[17 + i] = Float(vig[i]) }
                rp[22] = Float(cxPx)
                rp[23] = Float(cyPx)
                rp[24] = Float(maxDist)
            }
        }
        rp[25] = Float(W)
        rp[26] = Float(H)

        if scene.count != 2 || scene[0].width != outW || scene[0].height != outH {
            scene = (0..<2).compactMap { _ in
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: outW, height: outH, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                return device.makeTexture(descriptor: d)
            }
        }
        guard scene.count == 2 else { return nil }
        flip ^= 1
        let out = scene[flip]

        guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(pipeline)
        enc.setTexture(rt, index: 0)
        enc.setTexture(out, index: 1)
        enc.setBytes(rp, length: rp.count * MemoryLayout<Float>.size, index: 0)
        enc.dispatchThreads(MTLSize(width: outW, height: outH, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return (out, outW, outH)
    }
}
