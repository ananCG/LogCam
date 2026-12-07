import Foundation

enum LogMath {
    static func hlgToScene(_ v: Float) -> Float {
        let e = min(max(v, 0), 1)
        let a: Float = 0.17883277
        let b: Float = 0.28466892
        let c: Float = 0.55991073
        return e <= 0.5 ? (e * e) / 3 : (exp((e - c) / a) + b) / 12
    }

    static func sdrToLinear(_ v: Float) -> Float {
        v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1 / 0.45)
    }

    static func encode(_ x: Float, profile: Int) -> Float {
        switch profile {
        case 0, 1:
            if x >= 0.01 { return 0.08550479 * log2(x + 0.00964052) + 0.69336945 }
            if x >= -0.05641088 {
                let d = x + 0.05641088
                return 47.28711236 * d * d
            }
            return 0
        case 2:
            if x >= 0.01125 { return (420 + log10((x + 0.01) / 0.19) * 261.5) / 1023 }
            return (x * (171.2102946929 - 95) / 0.01125 + 95) / 1023
        case 3:
            if x < 0.01 { return 5.6 * x + 0.125 }
            return 0.241514 * log10(x + 0.00873) + 0.598206
        case 4:
            let t: Float = -0.01805699611991131
            if x >= t { return ((log2(2231.8263090676883 * x + 64) - 6) / 14) * 0.9071358748778103 + 0.09286412512218964 }
            return (x - t) / 0.1135972086105891
        case 5:
            let xp = x + 0.01
            if xp < 0 { return xp * 15.1927 }
            return 0.224282 * log10(xp * 155.975327 + 1)
        case 6:
            if x < 0.005 { return 8.283605932402494 * x + 0.09246575342465753 }
            return 0.08692876065491224 * log(x + 0.005494072432257808) + 0.5300133392291939
        case 7:
            if x >= 0.000889 { return 0.245281 * log10(5.555556 * x + 0.064829) + 0.384316 }
            return 8.799461 * x + 0.092864
        case 8:
            if x < 0.328 { return (650.0 / 1023.0) * pow(max(x + 0.0075, 0), 1.0 / 3.0) }
            return (150.0 / 1023.0) * log(x) + 619.0 / 1023.0
        case 9:
            if x > 0.00262409 { return (log2(x + 0.0075) + 7) * 0.07329248 }
            return x * 10.44426855
        case 10:
            if x <= 0.0078125 { return 10.5402377416545 * x + 0.0729055341958355 }
            return (log2(x) + 9.72) / 17.52
        default:
            return x
        }
    }
}
