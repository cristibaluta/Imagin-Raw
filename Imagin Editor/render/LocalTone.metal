// Highlights and Shadows with a fast local Laplacian filter.
// Paris, Hasinoff, Kautz, "Local Laplacian Filters" (SIGGRAPH 2011); sampled-intensity
// speed-up from Aubry et al. (2014).
//
// The input is the linear, scene-referred RAW, before any contrast curve. Everything works on
// luminance in stops around middle grey (log2), so a lift keeps the ratios inside a region and
// therefore its contrast. Colour is restored by scaling the linear RGB, so hue stays put.
#include <metal_stdlib>
using namespace metal;

struct LocalToneParams {
    float shadows;     // -1...1
    float highlights;  // -1...1
    float sigma;       // Differences up to this are texture and keep their contrast.
    float value;       // llRemap, llAccumulate: the sampled intensity.
    float spacing;     // llAccumulate: distance between sampled intensities.
    uint first;        // llAccumulate: overwrite instead of add.
};

// MARK: - Tone curve

constant float llMinEV = -9.0f;
constant float llMaxEV = 4.5f;

static float llStep(float low, float high, float x) {
    float t = clamp((x - low) / (high - low), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

/// 0 below `low`, then bending into a straight line of slope 1 from `high` on.
static float llRamp(float low, float high, float x) {
    if (x <= low) return 0.0f;
    if (x >= high) return x - 0.5f * (low + high);
    return (x - low) * (x - low) / (2.0f * (high - low));
}

/// What the sliders do to a large flat area `ev` stops from middle grey. The identity at 0.
/// Shadows never touches values above middle grey, Highlights never below one and a half stops under it.
/// Negative Highlights has no ceiling: the brighter an area, the further it comes down.
/// Monotone for every slider combination.
static float llTone(float ev, float shadows, float highlights) {
    float shadowStops = shadows > 0.0f ? 2.2f : 1.5f;
    // -100 keeps a tenth of the contrast above the knee. More would flatten highlights to grey.
    float highlightShift = highlights < 0.0f ? 0.9f * llRamp(-1.5f, 0.0f, ev)
                                             : llStep(-0.5f, 3.0f, ev);
    return ev
        + shadows * shadowStops * (1.0f - llStep(-5.0f, 0.0f, ev))
        + highlights * highlightShift;
}

// MARK: - Pyramid helpers

static float llKernelWeight(int d) {
    d = d < 0 ? -d : d;
    return d == 0 ? 6.0f : (d == 1 ? 4.0f : (d == 2 ? 1.0f : 0.0f));
}

/// The coarse level expanded to the fine level's grid, at fine pixel `p`.
static float llUpsample(texture2d<float, access::read> coarse, uint2 p) {
    int width = int(coarse.get_width()), height = int(coarse.get_height());
    int px = int(p.x), py = int(p.y);
    float sum = 0.0f, total = 0.0f;
    for (int y = (py - 1) / 2; y <= (py + 2) / 2; y++) {
        for (int x = (px - 1) / 2; x <= (px + 2) / 2; x++) {
            float w = llKernelWeight(px - 2 * x) * llKernelWeight(py - 2 * y);
            if (w == 0.0f) continue;
            uint2 q = uint2(uint(clamp(x, 0, width - 1)), uint(clamp(y, 0, height - 1)));
            sum += w * coarse.read(q).x;
            total += w;
        }
    }
    return sum / total;
}

// MARK: - Kernels

kernel void llLuminance(texture2d<float, access::read> source [[texture(0)]],
                        texture2d<float, access::write> luma [[texture(1)]],
                        uint2 p [[thread_position_in_grid]]) {
    float4 c = source.read(p);
    float y = 0.2126f * c.x + 0.7152f * c.y + 0.0722f * c.z;
    float ev = log2(max(y, 1e-6f) / 0.18f);
    luma.write(float4(clamp(ev, llMinEV, llMaxEV)), p);
}

kernel void llDownsample(texture2d<float, access::read> fine [[texture(0)]],
                         texture2d<float, access::write> coarse [[texture(1)]],
                         uint2 p [[thread_position_in_grid]]) {
    int width = int(fine.get_width()), height = int(fine.get_height());
    float sum = 0.0f;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            uint2 q = uint2(uint(clamp(2 * int(p.x) + dx, 0, width - 1)),
                            uint(clamp(2 * int(p.y) + dy, 0, height - 1)));
            sum += llKernelWeight(dx) * llKernelWeight(dy) * fine.read(q).x;
        }
    }
    coarse.write(float4(sum / 256.0f), p);
}

/// The image as it should look around intensity `value`: texture is carried along unchanged,
/// larger steps (edges) follow the tone curve.
kernel void llRemap(texture2d<float, access::read> luma [[texture(0)]],
                    texture2d<float, access::write> remapped [[texture(1)]],
                    constant LocalToneParams &params [[buffer(0)]],
                    uint2 p [[thread_position_in_grid]]) {
    float i = luma.read(p).x;
    float g = params.value, s = params.sigma;
    float d = i - g;
    float out;
    if (abs(d) <= s) {
        out = llTone(g, params.shadows, params.highlights) + d;
    } else {
        float side = d > 0.0f ? s : -s;
        out = llTone(i - side, params.shadows, params.highlights) + side;
    }
    remapped.write(float4(out), p);
}

/// Adds this sample's share of one Laplacian level: a pixel takes its coefficient from the
/// two samples nearest to its own brightness at this scale.
kernel void llAccumulate(texture2d<float, access::read> fine [[texture(0)]],
                         texture2d<float, access::read> coarse [[texture(1)]],
                         texture2d<float, access::read> guide [[texture(2)]],
                         texture2d<float, access::read_write> laplacian [[texture(3)]],
                         constant LocalToneParams &params [[buffer(0)]],
                         uint2 p [[thread_position_in_grid]]) {
    float weight = max(0.0f, 1.0f - abs(guide.read(p).x - params.value) / params.spacing);
    float sum = params.first != 0 ? 0.0f : laplacian.read(p).x;
    if (weight > 0.0f) sum += weight * (fine.read(p).x - llUpsample(coarse, p));
    laplacian.write(float4(sum), p);
}

/// The coarsest level gets the tone curve directly.
kernel void llResidual(texture2d<float, access::read> guide [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant LocalToneParams &params [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    out.write(float4(llTone(guide.read(p).x, params.shadows, params.highlights)), p);
}

kernel void llCollapse(texture2d<float, access::read> laplacian [[texture(0)]],
                       texture2d<float, access::read> coarse [[texture(1)]],
                       texture2d<float, access::write> out [[texture(2)]],
                       uint2 p [[thread_position_in_grid]]) {
    out.write(float4(laplacian.read(p).x + llUpsample(coarse, p)), p);
}

kernel void llApply(texture2d<float, access::read> source [[texture(0)]],
                    texture2d<float, access::read> luma [[texture(1)]],
                    texture2d<float, access::read> toned [[texture(2)]],
                    texture2d<float, access::write> out [[texture(3)]],
                    uint2 p [[thread_position_in_grid]]) {
    float4 c = source.read(p);
    float gain = pow(2.0f, clamp(toned.read(p).x - luma.read(p).x, -4.0f, 4.0f));
    out.write(float4(c.x * gain, c.y * gain, c.z * gain, c.w), p);
}

/// How strongly each pixel moved, relative to the largest move the curve makes. `params` hold
/// the probe settings of one slider.
kernel void llMask(texture2d<float, access::read> luma [[texture(0)]],
                   texture2d<float, access::read> toned [[texture(1)]],
                   texture2d<float, access::write> mask [[texture(2)]],
                   constant LocalToneParams &params [[buffer(0)]],
                   uint2 p [[thread_position_in_grid]]) {
    float peak = 1e-4f;
    for (int k = 0; k <= 32; k++) {
        float v = llMinEV + (llMaxEV - llMinEV) * float(k) / 32.0f;
        peak = max(peak, abs(llTone(v, params.shadows, params.highlights) - v));
    }
    float weight = clamp(abs(toned.read(p).x - luma.read(p).x) / peak, 0.0f, 1.0f);
    mask.write(float4(weight, weight, weight, 1.0f), p);
}
