#include <metal_stdlib>
using namespace metal;

struct Params {
    int profile;
    float gain;
    float seed;
    int source;
};

struct BlurParams {
    float focusInv;
    float k;
    float maxR;
    int enabled;
};

constant float kScale = 65535.0 / 64.0;

static float hlgToScene(float e) {
    e = clamp(e, 0.0, 1.0);
    const float a = 0.17883277;
    const float b = 0.28466892;
    const float c = 0.55991073;
    return e <= 0.5 ? (e * e) / 3.0 : (exp((e - c) / a) + b) / 12.0;
}

static float encodeOne(float x, int profile) {
    if (profile <= 1) {
        if (x >= 0.01) return 0.08550479 * log2(x + 0.00964052) + 0.69336945;
        if (x >= -0.05641088) {
            float d = x + 0.05641088;
            return 47.28711236 * d * d;
        }
        return 0.0;
    }
    if (profile == 2) {
        if (x >= 0.01125) return (420.0 + log10((x + 0.01) / 0.19) * 261.5) / 1023.0;
        return (x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0;
    }
    if (profile == 3) {
        if (x < 0.01) return 5.6 * x + 0.125;
        return 0.241514 * log10(x + 0.00873) + 0.598206;
    }
    if (profile == 4) {
        if (x >= -0.01805699611991131) return ((log2(2231.8263090676883 * x + 64.0) - 6.0) / 14.0) * 0.9071358748778103 + 0.09286412512218964;
        return (x - (-0.01805699611991131)) / 0.1135972086105891;
    }
    if (profile == 5) {
        float xp = x + 0.01;
        if (xp < 0.0) return xp * 15.1927;
        return 0.224282 * log10(xp * 155.975327 + 1.0);
    }
    if (profile == 6) {
        if (x < 0.005) return 8.283605932402494 * x + 0.09246575342465753;
        return 0.08692876065491224 * log(x + 0.005494072432257808) + 0.5300133392291939;
    }
    if (profile == 7) {
        if (x >= 0.000889) return 0.245281 * log10(5.555556 * x + 0.064829) + 0.384316;
        return 8.799461 * x + 0.092864;
    }
    if (profile == 8) {
        if (x < 0.328) return (650.0 / 1023.0) * pow(max(x + 0.0075, 0.0), 1.0 / 3.0);
        return (150.0 / 1023.0) * log(x) + 619.0 / 1023.0;
    }
    if (profile == 9) {
        if (x > 0.00262409) return (log2(x + 0.0075) + 7.0) * 0.07329248;
        return x * 10.44426855;
    }
    if (profile == 10) {
        if (x <= 0.0078125) return 10.5402377416545 * x + 0.0729055341958355;
        return (log2(x) + 9.72) / 17.52;
    }
    return x;
}

static float encode(float x, int profile) {
    return encodeOne(x, profile);
}

static float3 gamutFor(float3 s, int profile) {
    if (profile == 1) return float3(dot(float3(0.975043, -0.076856, 0.101814), s), dot(float3(0.000845, 0.861538, 0.137618), s), dot(float3(0.019878, 0.049243, 0.930879), s));
    if (profile == 2) return float3(dot(float3(1.038144, -0.095453, 0.057309), s), dot(float3(0.047949, 0.793862, 0.158189), s), dot(float3(0.030132, 0.040886, 0.928982), s));
    if (profile == 3) return float3(dot(float3(0.929855, 0.012366, 0.057779), s), dot(float3(0.026563, 0.872136, 0.101301), s), dot(float3(0.007960, 0.029203, 0.962837), s));
    if (profile == 4) return float3(dot(float3(0.895475, 0.043615, 0.060910), s), dot(float3(0.044506, 0.854567, 0.100927), s), dot(float3(0.000000, 0.025777, 0.974223), s));
    if (profile == 5) return float3(dot(float3(0.853263, 0.079695, 0.067042), s), dot(float3(0.029375, 0.809195, 0.161430), s), dot(float3(0.051575, 0.208096, 0.740328), s));
    if (profile == 6) return float3(dot(float3(1.052624, -0.088148, 0.035537), s), dot(float3(-0.020353, 0.852524, 0.167850), s), dot(float3(0.024259, 0.082429, 0.893521), s));
    if (profile == 9) return float3(dot(float3(0.892112, 0.024369, 0.083519), s), dot(float3(0.032617, 0.786138, 0.181246), s), dot(float3(0.069977, 0.104749, 0.825273), s));
    if (profile == 10) return float3(dot(float3(0.974895, 0.019599, 0.005506), s), dot(float3(0.002180, 0.995535, 0.002285), s), dot(float3(0.004797, 0.024532, 0.970671), s));
    return s;
}

static float sampleY(texture2d<float> tY, float2 uv, float ks) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return (tY.sample(s, uv).r * ks - 64.0) / 876.0;
}

static float cocPx(float d, constant BlurParams &b) {
    if (d < 0.05) return 0.0;
    return min(b.maxR, b.k * fabs(1.0 / d - b.focusInv));
}

static float3 sampleYCC(texture2d<float> tY, texture2d<float> tC, float2 uv, float ks) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float y = (tY.sample(s, uv).r * ks - 64.0) / 876.0;
    float2 c = tC.sample(s, uv).rg * ks;
    return float3(y, (c.x - 512.0) / 896.0, (c.y - 512.0) / 896.0);
}

static float3 fetchYCC(texture2d<float> tY, texture2d<float> tC, texture2d<float> tD,
                       float2 uv, float2 size, constant BlurParams &b, float ks) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 center = sampleYCC(tY, tC, uv, ks);
    if (b.enabled == 0) return center;
    float r0 = cocPx(tD.sample(s, uv).r, b);
    if (r0 < 0.7) return center;
    float3 acc = center;
    float wsum = 1.0;
    for (int i = 0; i < 20; i++) {
        float a = float(i) * 2.39996323;
        float rr = sqrt((float(i) + 0.5) / 20.0);
        float2 off = float2(cos(a), sin(a)) * rr * r0;
        float2 uvT = uv + off / size;
        float rT = cocPx(tD.sample(s, uvT).r, b);
        float w = clamp(rT / r0, 0.05, 1.0);
        acc += sampleYCC(tY, tC, uvT, ks) * w;
        wsum += w;
    }
    return acc / wsum;
}

static float sdrToLinear(float v) {
    return v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1.0 / 0.45);
}

static void decodeSource(float3 ycc, int source, float gain, thread float3 &e, thread float3 &sc) {
    float y = ycc.x;
    float cb = ycc.y;
    float cr = ycc.z;
    if (source == 0) {
        e.r = y + 1.4746 * cr;
        e.b = y + 1.8814 * cb;
        e.g = (y - 0.2627 * e.r - 0.0593 * e.b) / 0.6780;
        e = clamp(e, 0.0, 1.0);
        sc = float3(hlgToScene(e.r), hlgToScene(e.g), hlgToScene(e.b)) * 3.77 * gain;
    } else {
        float3 c;
        c.r = y + 1.5748 * cr;
        c.b = y + 1.8556 * cb;
        c.g = (y - 0.2126 * c.r - 0.0722 * c.b) / 0.7152;
        c = clamp(c, 0.0, 1.0);
        e = c;
        float3 lin = float3(sdrToLinear(c.r), sdrToLinear(c.g), sdrToLinear(c.b));
        sc = float3(dot(float3(0.627404, 0.329283, 0.043313), lin),
                    dot(float3(0.069097, 0.919540, 0.011362), lin),
                    dot(float3(0.016391, 0.088013, 0.895595), lin)) * gain;
    }
}

kernel void depthPrep(texture2d<float, access::read> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant float &fb [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float v = src.read(gid).r;
    if (!isfinite(v) || v < 0.15) v = fb;
    dst.write(float4(v, 0.0, 0.0, 1.0), gid);
}

kernel void logConvert(texture2d<float> inY [[texture(0)]],
                       texture2d<float> inC [[texture(1)]],
                       texture2d<float, access::write> outY [[texture(2)]],
                       texture2d<float, access::write> outC [[texture(3)]],
                       texture2d<float> inD [[texture(4)]],
                       constant Params &p [[buffer(0)]],
                       constant BlurParams &b [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outC.get_width() || gid.y >= outC.get_height()) return;

    float2 size = float2(float(inY.get_width()), float(inY.get_height()));
    float ks = (p.source == 0) ? kScale : 1020.0;
    int prof = (p.source == 1 && p.profile == 11) ? 0 : p.profile;
    float sumCb = 0.0;
    float sumCr = 0.0;

    for (uint i = 0; i < 4; i++) {
        uint2 pos = gid * 2 + uint2(i & 1, i >> 1);
        float2 uv = (float2(float(pos.x), float(pos.y)) + 0.5) / size;
        float3 ycc = fetchYCC(inY, inC, inD, uv, size, b, ks);
        float3 e;
        float3 sc;
        decodeSource(ycc, p.source, p.gain, e, sc);

        float3 o = e;
        if (prof != 11) {
            float3 g = gamutFor(sc, prof);
            o = float3(encode(g.r, prof), encode(g.g, prof), encode(g.b, prof));
            float2 pf = float2(float(pos.x), float(pos.y));
            float n1 = fract(sin(dot(pf, float2(12.9898, 78.233)) + p.seed) * 43758.5453);
            float n2 = fract(sin(dot(pf, float2(39.3468, 11.1351)) + p.seed * 1.7) * 24634.6345);
            o += (n1 + n2 - 1.0) * (1.0 / 1023.0);
        }
        o = clamp(o, 0.0, 1.0);

        float yo = 0.2627 * o.r + 0.6780 * o.g + 0.0593 * o.b;
        sumCb += (o.b - yo) / 1.8814;
        sumCr += (o.r - yo) / 1.4746;
        outY.write(float4((yo * 876.0 + 64.0) / kScale, 0.0, 0.0, 1.0), pos);
    }

    float cbo = sumCb * 0.25;
    float cro = sumCr * 0.25;
    outC.write(float4((cbo * 896.0 + 512.0) / kScale, (cro * 896.0 + 512.0) / kScale, 0.0, 1.0), gid);
}

struct DisplayParams {
    int mode;
    int profile;
    float gain;
    int lutSize;
    int overlays;
    float zebra;
    int source;
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut monitorVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float3 viewTransform(float3 sc) {
    float3 lin = float3(1.6605 * sc.r - 0.5876 * sc.g - 0.0728 * sc.b,
                        -0.1246 * sc.r + 1.1329 * sc.g - 0.0083 * sc.b,
                        -0.0182 * sc.r - 0.1006 * sc.g + 1.1187 * sc.b);
    lin = max(lin, float3(0.0)) * 1.3;
    const float w = 3.77;
    lin = lin * (1.0 + lin / (w * w)) / (1.0 + lin);
    float3 hi = 1.055 * pow(lin, float3(1.0 / 2.4)) - 0.055;
    float3 lo = lin * 12.92;
    return select(lo, hi, lin > float3(0.0031308));
}

fragment float4 monitorFragment(VOut in [[stage_in]],
                                texture2d<float> texY [[texture(0)]],
                                texture2d<float> texC [[texture(1)]],
                                texture3d<float> lut [[texture(2)]],
                                texture2d<float> depth [[texture(3)]],
                                constant DisplayParams &p [[buffer(0)]],
                                constant BlurParams &b [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(float(texY.get_width()), float(texY.get_height()));
    float ks = (p.source == 0) ? kScale : 1020.0;
    int prof = (p.source == 1 && p.profile == 11) ? 0 : p.profile;
    float3 ycc = fetchYCC(texY, texC, depth, in.uv, size, b, ks);
    float3 e;
    float3 sc;
    decodeSource(ycc, p.source, p.gain, e, sc);

    float3 logv = e;
    if (prof != 11) {
        float3 g = gamutFor(sc, prof);
        logv = float3(encode(g.r, prof), encode(g.g, prof), encode(g.b, prof));
    }
    logv = clamp(logv, 0.0, 1.0);

    float3 outc;
    if (p.mode == 1) {
        outc = logv;
    } else if (p.mode == 2) {
        outc = viewTransform(sc);
    } else {
        float n = float(p.lutSize);
        float3 coord = (logv * (n - 1.0) + 0.5) / n;
        outc = lut.sample(s, coord).rgb;
    }
    float3 res = clamp(outc, 0.0, 1.0);
    float luma = dot(res, float3(0.2126, 0.7152, 0.0722));
    if ((p.overlays & 1) != 0 && luma >= p.zebra) {
        float stripe = fmod(in.pos.x + in.pos.y, 18.0);
        if (stripe < 7.0) {
            res = mix(res, float3(0.0), 0.6);
        }
    }
    if ((p.overlays & 2) != 0) {
        float2 px = 1.5 / size;
        float yc = sampleY(texY, in.uv, ks);
        float yu = sampleY(texY, in.uv + float2(0.0, -px.y), ks);
        float yd = sampleY(texY, in.uv + float2(0.0, px.y), ks);
        float yl = sampleY(texY, in.uv + float2(-px.x, 0.0), ks);
        float yr = sampleY(texY, in.uv + float2(px.x, 0.0), ks);
        float edge = fabs(4.0 * yc - yu - yd - yl - yr);
        if (edge > 0.07) {
            res = mix(res, float3(1.0, 0.15, 0.15), 0.85);
        }
    }
    return float4(res, 1.0);
}

static float rawVal(texture2d<uint, access::read> raw, constant float *rp, int2 q) {
    int W = int(rp[25]);
    int H = int(rp[26]);
    q = int2(clamp(q.x, 0, W - 1), clamp(q.y, 0, H - 1));
    return (float(raw.read(uint2(q)).r) - rp[4]) * rp[5];
}

kernel void rawDevelop(texture2d<uint, access::read> raw [[texture(0)]],
                       texture2d<float, access::write> outTex [[texture(1)]],
                       constant float *rp [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int outW = int(rp[0]);
    int outH = int(rp[1]);
    if (int(gid.x) >= outW || int(gid.y) >= outH) return;

    int2 p = int2(int(gid.x) + int(rp[2]), int(gid.y) + int(rp[3]));
    int px = p.x & 1;
    int py = p.y & 1;

    float c = rawVal(raw, rp, p);
    float l = rawVal(raw, rp, p + int2(-1, 0));
    float r = rawVal(raw, rp, p + int2(1, 0));
    float u = rawVal(raw, rp, p + int2(0, -1));
    float d = rawVal(raw, rp, p + int2(0, 1));
    float l2 = rawVal(raw, rp, p + int2(-2, 0));
    float r2 = rawVal(raw, rp, p + int2(2, 0));
    float u2 = rawVal(raw, rp, p + int2(0, -2));
    float d2 = rawVal(raw, rp, p + int2(0, 2));
    float tl = rawVal(raw, rp, p + int2(-1, -1));
    float tr = rawVal(raw, rp, p + int2(1, -1));
    float bl = rawVal(raw, rp, p + int2(-1, 1));
    float br = rawVal(raw, rp, p + int2(1, 1));

    float diag = tl + tr + bl + br;
    float crossSum = l + r + u + d;
    float farSum = l2 + r2 + u2 + d2;
    float R;
    float G;
    float B;
    if (px == 0 && py == 0) {
        R = c;
        G = (4.0 * c + 2.0 * crossSum - farSum) / 8.0;
        B = (6.0 * c + 2.0 * diag - 1.5 * farSum) / 8.0;
    } else if (px == 1 && py == 1) {
        B = c;
        G = (4.0 * c + 2.0 * crossSum - farSum) / 8.0;
        R = (6.0 * c + 2.0 * diag - 1.5 * farSum) / 8.0;
    } else if (px == 1 && py == 0) {
        G = c;
        R = (5.0 * c + 4.0 * (l + r) - diag - (l2 + r2) + 0.5 * (u2 + d2)) / 8.0;
        B = (5.0 * c + 4.0 * (u + d) - diag - (u2 + d2) + 0.5 * (l2 + r2)) / 8.0;
    } else {
        G = c;
        B = (5.0 * c + 4.0 * (l + r) - diag - (l2 + r2) + 0.5 * (u2 + d2)) / 8.0;
        R = (5.0 * c + 4.0 * (u + d) - diag - (u2 + d2) + 0.5 * (l2 + r2)) / 8.0;
    }

    float3 cam = float3(R, G, B);
    float3 sc = float3(dot(float3(rp[8], rp[9], rp[10]), cam),
                       dot(float3(rp[11], rp[12], rp[13]), cam),
                       dot(float3(rp[14], rp[15], rp[16]), cam));

    float vg = 1.0;
    if (rp[7] > 0.5) {
        float dx = float(p.x) - rp[22];
        float dy = float(p.y) - rp[23];
        float rr = (dx * dx + dy * dy) / (rp[24] * rp[24]);
        vg = 1.0 + rr * (rp[17] + rr * (rp[18] + rr * (rp[19] + rr * (rp[20] + rr * rp[21]))));
    }
    sc *= rp[6] * vg;
    outTex.write(float4(sc, 1.0), gid);
}

kernel void rawLog(texture2d<float, access::read> scene [[texture(0)]],
                   texture2d<float, access::write> outY [[texture(2)]],
                   texture2d<float, access::write> outC [[texture(3)]],
                   constant Params &p [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outC.get_width() || gid.y >= outC.get_height()) return;
    int prof = (p.profile == 11) ? 0 : p.profile;
    float sumCb = 0.0;
    float sumCr = 0.0;
    for (uint i = 0; i < 4; i++) {
        uint2 pos = gid * 2 + uint2(i & 1, i >> 1);
        float3 sc = scene.read(pos).rgb;
        float3 g = gamutFor(sc, prof);
        float3 o = float3(encode(g.r, prof), encode(g.g, prof), encode(g.b, prof));
        float2 pf = float2(float(pos.x), float(pos.y));
        float n1 = fract(sin(dot(pf, float2(12.9898, 78.233)) + p.seed) * 43758.5453);
        float n2 = fract(sin(dot(pf, float2(39.3468, 11.1351)) + p.seed * 1.7) * 24634.6345);
        o += (n1 + n2 - 1.0) * (1.0 / 1023.0);
        o = clamp(o, 0.0, 1.0);
        float yo = 0.2627 * o.r + 0.6780 * o.g + 0.0593 * o.b;
        sumCb += (o.b - yo) / 1.8814;
        sumCr += (o.r - yo) / 1.4746;
        outY.write(float4((yo * 876.0 + 64.0) / kScale, 0.0, 0.0, 1.0), pos);
    }
    float cbo = sumCb * 0.25;
    float cro = sumCr * 0.25;
    outC.write(float4((cbo * 896.0 + 512.0) / kScale, (cro * 896.0 + 512.0) / kScale, 0.0, 1.0), gid);
}

static float sceneLuma(float3 c) {
    return sqrt(max(dot(c, float3(0.2627, 0.6780, 0.0593)), 0.0));
}

fragment float4 monitorSceneFragment(VOut in [[stage_in]],
                                     texture2d<float> scene [[texture(0)]],
                                     texture3d<float> lut [[texture(2)]],
                                     constant DisplayParams &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 sc = scene.sample(s, in.uv).rgb;
    int prof = (p.profile == 11) ? 0 : p.profile;
    float3 g = gamutFor(sc, prof);
    float3 logv = clamp(float3(encode(g.r, prof), encode(g.g, prof), encode(g.b, prof)), 0.0, 1.0);

    float3 outc;
    if (p.mode == 1) {
        outc = logv;
    } else if (p.mode == 2) {
        outc = viewTransform(sc);
    } else {
        float n = float(p.lutSize);
        float3 coord = (logv * (n - 1.0) + 0.5) / n;
        outc = lut.sample(s, coord).rgb;
    }
    float3 res = clamp(outc, 0.0, 1.0);
    float luma = dot(res, float3(0.2126, 0.7152, 0.0722));
    if ((p.overlays & 1) != 0 && luma >= p.zebra) {
        float stripe = fmod(in.pos.x + in.pos.y, 18.0);
        if (stripe < 7.0) {
            res = mix(res, float3(0.0), 0.6);
        }
    }
    if ((p.overlays & 2) != 0) {
        float2 size = float2(float(scene.get_width()), float(scene.get_height()));
        float2 px = 1.5 / size;
        float yc = sceneLuma(sc);
        float yu = sceneLuma(scene.sample(s, in.uv + float2(0.0, -px.y)).rgb);
        float yd = sceneLuma(scene.sample(s, in.uv + float2(0.0, px.y)).rgb);
        float yl = sceneLuma(scene.sample(s, in.uv + float2(-px.x, 0.0)).rgb);
        float yr = sceneLuma(scene.sample(s, in.uv + float2(px.x, 0.0)).rgb);
        float edge = fabs(4.0 * yc - yu - yd - yl - yr);
        if (edge > 0.07) {
            res = mix(res, float3(1.0, 0.15, 0.15), 0.85);
        }
    }
    return float4(res, 1.0);
}
