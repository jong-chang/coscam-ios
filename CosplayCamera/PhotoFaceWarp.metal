#include <metal_stdlib>
#include <CoreImage/CoreImage.h>
using namespace metal;

// Inverse, bounded deformation: unchanged outside the ellipse, with a smooth boundary.
extern "C" float2 photoFaceWarp(float2 center, float2 radii, float2 axis,
                                float amount, float mode, coreimage::destination destination) {
    float2 p = destination.coord();
    float2 v = float2(-axis.y, axis.x);
    float2 offset = p - center;
    float2 local = float2(dot(offset, axis), dot(offset, v));
    float2 q = local / max(radii, float2(1.0));
    float weight = max(0.0, 1.0 - dot(q, q));
    weight *= weight;
    if (mode == 0) return p - offset * amount * weight;
    if (mode == 2) return p - axis * radii.x * amount * weight;
    return p + axis * local.x * amount * weight;
}

// Retain the source texture: lift only the smooth shadow component inside the crease mask.
extern "C" float4 photoFoldLift(coreimage::sample_t source, coreimage::sample_t fine,
                                 coreimage::sample_t broad, coreimage::sample_t mask) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float shadow = max(0.0, dot(broad.rgb - fine.rgb, weights));
    float lift = min(0.06, shadow * 0.8) * clamp(mask.r, 0.0, 1.5);
    return float4(min(source.rgb + lift, float3(source.a)), source.a);
}

// Reduce medium-frequency skin unevenness while retaining fine texture and strong edges.
// Multiplicative shadow lift retains chromaticity; additive white creates gray marks
// on warm-lit skin and facial hair. Keep the older kernel for existing saved edits.
extern "C" float4 photoNaturalFoldLift(coreimage::sample_t source, coreimage::sample_t fine,
                                       coreimage::sample_t broad, coreimage::sample_t mask) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float luminance = dot(source.rgb, weights);
    float low = dot(fine.rgb, weights);
    float shadow = max(0.0, dot(broad.rgb, weights) - low);
    float texture = 1.0 - smoothstep(0.015, 0.07, abs(luminance - low));
    float gain = min(0.22, shadow * 0.65 / max(0.03, low));
    return float4(min(source.rgb * (1.0 + gain * texture * clamp(mask.r, 0.0, 1.5)), float3(source.a)), source.a);
}

// Reduce medium-frequency skin unevenness while retaining fine texture and strong edges.
extern "C" float4 photoSkinDetail(coreimage::sample_t source, coreimage::sample_t fine,
                                  coreimage::sample_t broad, coreimage::sample_t mask) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float edge = abs(dot(source.rgb - broad.rgb, weights));
    float protection = 1.0 - smoothstep(0.035, 0.12, edge);
    float3 correction = clamp(broad.rgb - fine.rgb, float3(-0.04), float3(0.04));
    float3 color = clamp(source.rgb + correction * clamp(mask.r, 0.0, 1.0) * protection,
                         float3(0.0), float3(source.a));
    return float4(color, source.a);
}

// Bounded exposure and temperature shifts preserve skin texture and existing makeup.
extern "C" float4 photoSkinTone(coreimage::sample_t source, coreimage::sample_t mask,
                                float brightness, float warmth) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float luminance = dot(source.rgb, weights);
    float3 tint = source.rgb * exp2(float3(0.16, 0.0, -0.22) * warmth);
    tint *= luminance / max(0.00001, dot(tint, weights));
    float3 adjusted = tint * exp2(brightness * 0.65);
    // Compress all channels together; independent RGB clipping changes skin hue.
    adjusted *= min(1.0, source.a / max(0.00001, max(adjusted.r, max(adjusted.g, adjusted.b))));
    // Roll off bright pixels to avoid turning already bright skin into clipped white.
    float coverage = clamp(mask.r, 0.0, 1.0) * (1.0 - smoothstep(0.7, 1.0, luminance));
    return float4(clamp(mix(source.rgb, adjusted, coverage), float3(0.0), float3(source.a)), source.a);
}

// Suppress narrow neck creases without smoothing the entire neck or brightening
// clothing. Strong edges and broad anatomical shadows are protected.
extern "C" float4 photoNeckWrinkle(coreimage::sample_t source, coreimage::sample_t fine,
                                   coreimage::sample_t broad, coreimage::sample_t mask, float amount) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float low = dot(fine.rgb, weights);
    float shadow = max(0.0, dot(broad.rgb, weights) - low);
    float edge = abs(dot(source.rgb - fine.rgb, weights));
    float protection = (1.0 - smoothstep(0.025, 0.09, edge)) * (1.0 - smoothstep(0.06, 0.16, shadow));
    float gain = min(0.30, shadow * 0.85 / max(0.025, low));
    return float4(min(source.rgb * (1.0 + gain * protection * clamp(mask.r, 0.0, 1.0) * amount), float3(source.a)), source.a);
}

// Recolor the existing strands without flattening their luminance. Shine enhances
// existing midtone highlights; it never paints new white streaks or reconstructs hair.
extern "C" float4 photoHairTone(coreimage::sample_t source, coreimage::sample_t mask,
                                float brightness, float tint, float shine, float3 color) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float luminance = dot(source.rgb, weights);
    float3 linearColor = pow(max(color, float3(0.0)), float3(2.2));
    float3 pigment = linearColor * luminance / max(0.01, dot(linearColor, weights));
    float3 adjusted = mix(source.rgb, pigment, clamp(tint, 0.0, 1.0) * 0.8 + clamp(tint - 1.0, 0.0, 0.5) * 0.4);
    adjusted *= exp2(brightness * 1.1);
    float shineBand = smoothstep(0.001, 0.03, luminance) * (1.0 - smoothstep(0.2, 0.7, luminance));
    adjusted *= 1.0 + clamp(shine, 0.0, 1.5) * 0.55 * shineBand;
    return float4(clamp(mix(source.rgb, adjusted, clamp(mask.r, 0.0, 1.0)), float3(0.0), float3(source.a)), source.a);
}

float cubicWeight(float x) {
    x = abs(x);
    if (x < 1.0) return (1.5 * x - 2.5) * x * x + 1.0;
    if (x < 2.0) return ((-0.5 * x + 2.5) * x - 4.0) * x + 2.0;
    return 0.0;
}

// Fill narrow horizontal valleys in the forehead's tilted coordinate system.
// Both sides must be brighter: a hairline, highlight edge or broad slope is
// not a wrinkle. Source texture is retained; pixels are never displaced.
extern "C" float4 photoForeheadWrinkle(coreimage::sampler source, coreimage::sampler fine,
                                      coreimage::sampler mask, float2 axis, float radius,
                                      coreimage::destination destination) {
    float2 p = destination.coord(), up = float2(-axis.y, axis.x);
    float4 pixel = source.sample(source.transform(p));
    float coverage = clamp(mask.sample(mask.transform(p)).r, 0.0, 1.5);
    if (coverage < 0.00001) return pixel;
    float3 luma = float3(0.2126, 0.7152, 0.0722);
    float center = dot(fine.sample(fine.transform(p)).rgb, luma);
    float above = dot(fine.sample(fine.transform(p + up * radius)).rgb, luma);
    float below = dot(fine.sample(fine.transform(p - up * radius)).rgb, luma);
    float left = dot(fine.sample(fine.transform(p - axis * radius)).rgb, luma);
    float right = dot(fine.sample(fine.transform(p + axis * radius)).rgb, luma);
    float a = above - center, b = below - center;
    float dark = max(0.0, min(a, b));
    float upperHalf = dot(fine.sample(fine.transform(p + up * radius * 0.5)).rgb, luma);
    float lowerHalf = dot(fine.sample(fine.transform(p - up * radius * 0.5)).rgb, luma);
    float upperFar = dot(fine.sample(fine.transform(p + up * radius * 1.5)).rgb, luma);
    float lowerFar = dot(fine.sample(fine.transform(p - up * radius * 1.5)).rgb, luma);
    // A lit rim is reduced only next to a detected shadow valley. A bright
    // forehead reflection or a one-sided hair edge has no such paired valley.
    float pairedValley = max(max(min(center - upperHalf, above - upperHalf),
                                 min(center - lowerHalf, below - lowerHalf)),
                             max(min(upperHalf - above, upperFar - above),
                                 min(lowerHalf - below, lowerFar - below)));
    float bright = max(0.0, center - 0.5 * (upperFar + lowerFar));
    float rim = min(bright, max(0.0, pairedValley));
    float band = dark - rim;
    float vertical = max(abs(above + below - 2.0 * center), 2.0 * rim);
    float horizontal = abs(left + right - 2.0 * center);
    float coherence = smoothstep(0.25, 0.75, (vertical - horizontal) / max(0.00001, vertical + horizontal));
    float highlight = 1.0 - smoothstep(0.65, 0.95, max(above, below));
    float gain = clamp(band * 0.85 / max(0.025, center), -0.30, 0.45) * coverage * coherence * highlight;
    return float4(min(pixel.rgb * (1.0 + gain), float3(pixel.a)), pixel.a);
}

extern "C" float4 photoFaceRemap(coreimage::sampler source, coreimage::sampler field,
                                  float2 imageSize, float4 region, float4 extent,
                                  coreimage::destination destination) {
    float2 p = destination.coord();
    if (any(p < region.xy) || any(p > region.xy + region.zw)) return source.sample(source.transform(p));
    float2 delta = field.sample(field.transform(p)).rg * imageSize;
    if (length(delta) < 0.0001) return source.sample(source.transform(p));
    float2 q = clamp(p + delta, extent.xy + 0.5, extent.xy + extent.zw - 0.5);
    float2 base = floor(q - 0.5) + 0.5;
    float4 result = float4(0.0);
    float4 low = float4(1.0), high = float4(0.0);
    for (int y = -1; y <= 2; ++y) for (int x = -1; x <= 2; ++x) {
        float2 s = base + float2(x, y);
        float w = cubicWeight(q.x - s.x) * cubicWeight(q.y - s.y);
        s = clamp(s, extent.xy + 0.5, extent.xy + extent.zw - 0.5);
        float4 sample = source.sample(source.transform(s));
        result += sample * w;
        if (x >= 0 && x <= 1 && y >= 0 && y <= 1) {
            low = min(low, sample); high = max(high, sample);
        }
    }
    // Catmull-Rom's negative lobes can draw a second light/dark rim around
    // eyelashes and hair. Bound reconstruction to the enclosing source texels.
    return clamp(result, low, high);
}

// Continuous, image-guided protection: dark hairs are not represented by a wide
// binary eyebrow hole. Skin between hairs receives the normal tone adjustment.
extern "C" float4 photoSkinCoverage(coreimage::sample_t source, coreimage::sample_t local,
                                     coreimage::sample_t mask, coreimage::sample_t search, float smoothing, float darkening) {
    float3 weights = float3(0.2126, 0.7152, 0.0722);
    float luminance = dot(source.rgb, weights);
    float neighborhood = dot(local.rgb, weights);
    float relativeDark = max(0.0, neighborhood - luminance) / max(0.025, neighborhood);
    // Only look for facial hair around actual features. Wrinkles and under-eye
    // shadows should receive the same exposure shift as surrounding skin.
    float hair = smoothstep(0.10, 0.42, relativeDark) * clamp(search.r, 0.0, 1.0);
    float protection = smoothing > 0.5 ? 1.0 : (darkening > 0.5 ? 0.10 : 0.55);
    float coverage = mask.r * (1.0 - hair * protection);
    return float4(float3(clamp(coverage, 0.0, 1.0)), 1.0);
}

float3 photoLinearToOKLab(float3 rgb) {
    float3 lms = float3(dot(rgb, float3(0.4122214708, 0.5363325363, 0.0514459929)),
                        dot(rgb, float3(0.2119034982, 0.6806995451, 0.1073969566)),
                        dot(rgb, float3(0.0883024619, 0.2817188376, 0.6299787005)));
    lms = pow(max(lms, 0.0), float3(1.0 / 3.0));
    return float3(dot(lms, float3(0.2104542553, 0.7936177850, -0.0040720468)),
                  dot(lms, float3(1.9779984951, -2.4285922050, 0.4505937099)),
                  dot(lms, float3(0.0259040371, 0.7827717662, -0.8086757660)));
}
float3 photoOKLabToLinear(float3 lab) {
    float3 lms = float3(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z,
                        lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z,
                        lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z);
    lms = lms * lms * lms;
    return float3(dot(lms, float3(4.0767416621, -3.3077115913, 0.2309699292)),
                  dot(lms, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
                  dot(lms, float3(-0.0041960863, -0.7034186147, 1.7076147010)));
}
// Add a bounded chroma shift at the original perceptual lightness. Color blend
// replaces chroma, so one cheek can lose its tint when the other is in shadow.
extern "C" float4 photoCheekColor(coreimage::sample_t source, coreimage::sample_t mask, float3 color) {
    float coverage = clamp(mask.r, 0.0, 1.0);
    if (coverage < 0.00001 || source.a < 0.00001) return source;
    float3 srgbLinear = select(color / 12.92, pow((color + 0.055) / 1.055, float3(2.4)), color > 0.04045);
    float2 direction = photoLinearToOKLab(srgbLinear).yz;
    direction /= max(0.00001, length(direction));
    float3 lab = photoLinearToOKLab(source.rgb / source.a);
    float3 shift = float3(0.0, direction * (0.07 * coverage));
    float3 rgb = photoOKLabToLinear(lab + shift);
    if (any(rgb < 0.0) || any(rgb > 1.0)) {
        float low = 0.0, high = 1.0;
        for (int i = 0; i < 8; ++i) {
            float t = (low + high) * 0.5;
            float3 candidate = photoOKLabToLinear(lab + shift * t);
            if (all(candidate >= 0.0) && all(candidate <= 1.0)) low = t; else high = t;
        }
        rgb = photoOKLabToLinear(lab + shift * low);
    }
    return float4(clamp(rgb, 0.0, 1.0) * source.a, source.a);
}

// Joint color/spatial refinement in a narrow band. Confident skin and facial
// features veto recoloring; the person's assigned mask remains the spatial gate.
extern "C" float4 photoHairSkinReference(coreimage::sample_t source, coreimage::sample_t skin, coreimage::sample_t hair) {
    float weight = smoothstep(0.60, 0.90, skin.r) * (1.0 - clamp(hair.r, 0.0, 1.0));
    return float4(source.rgb * weight, weight);
}

extern "C" float4 photoHairBoundary(coreimage::sampler source, coreimage::sampler mask,
                                    coreimage::sampler skin, coreimage::sampler features,
                                    coreimage::sampler skinReference, float radius, coreimage::destination destination) {
    float2 p = destination.coord();
    float prior = clamp(mask.sample(mask.transform(p)).r, 0.0, 1.0);
    float skinPrior = clamp(skin.sample(skin.transform(p)).r, 0.0, 1.0);
    float protection = clamp(features.sample(features.transform(p)).r, 0.0, 1.0);
    float3 rgb = source.sample(source.transform(p)).rgb;
    float3 guide = photoLinearToOKLab(rgb);
    float weighted = 0.0, total = 0.0, localMaximum = 0.0;
    float3 hairColor = float3(0.0), skinColor = float3(0.0);
    float hairWeight = 0.0, skinWeight = 0.0, darkHairLightness = 1.0;
    for (int y = -2; y <= 2; ++y) for (int x = -2; x <= 2; ++x) {
        float2 q = p + float2(x, y) * (radius * 0.5);
        float h = clamp(mask.sample(mask.transform(q)).r, 0.0, 1.0);
        float s = clamp(skin.sample(skin.transform(q)).r, 0.0, 1.0);
        float3 lab = photoLinearToOKLab(source.sample(source.transform(q)).rgb);
        float spatial = exp(-float(x*x + y*y) * 0.35);
        float3 delta = lab - guide;
        float bilateral = spatial * exp(-dot(delta, delta) / 0.0032);
        weighted += bilateral * h; total += bilateral;
        localMaximum = max(localMaximum, h * exp(-float(x*x+y*y)*0.10));
        float hw = smoothstep(0.60, 0.95, h) * (1.0-s) * spatial;
        hairColor += lab * hw; hairWeight += hw;
        if (h > 0.60 && s < 0.35) darkHairLightness = min(darkHairLightness, lab.x);
        // Scalp can be several mask pixels inside the apparent hair edge.
        // Look farther for skin references without extending the spatial gate
        // that permits painting hair/background pixels.
        float2 sq = p + float2(x, y) * (radius * 1.5);
        float ss = clamp(skin.sample(skin.transform(sq)).r, 0.0, 1.0);
        float sh = clamp(mask.sample(mask.transform(sq)).r, 0.0, 1.0);
        float sw = smoothstep(0.55, 0.9, ss) * (1.0-sh) * spatial;
        float3 sl = photoLinearToOKLab(source.sample(source.transform(sq)).rgb);
        skinColor += sl * sw; skinWeight += sw;
    }
    float alpha = weighted / max(0.00001, total);
    float hairLikelihood = prior;
    if (hairWeight > 0.02 && skinWeight > 0.02) {
        float3 hc = hairColor / hairWeight, sc = skinColor / skinWeight;
        float3 axis = hc - sc;
        float separation = dot(axis, axis);
        float certainty = smoothstep(0.001, 0.01, separation);
        hairLikelihood = smoothstep(0.15, 0.85, dot(guide-sc, axis) / max(0.00001, separation));
        alpha = mix(alpha, hairLikelihood * localMaximum, certainty * 0.85);
    }
    // Keep the interior and background stable; do not invent disconnected hair.
    alpha = mix(alpha, prior, smoothstep(0.88, 0.99, prior));
    alpha = min(alpha, max(prior, localMaximum));
    alpha *= 1.0 - smoothstep(0.35, 0.85, skinPrior) * (1.0 - hairLikelihood);
    if (skinWeight > 0.02) {
        // Fine roots can have high hair confidence even where scalp shows
        // through. An independent skin-color veto must also apply there; a
        // high hair prior is not proof that every source pixel is a strand.
        float3 sc = skinColor / skinWeight;
        float2 chroma = guide.yz - sc.yz;
        float similarSkin = exp(-dot(chroma, chroma) / 0.0012);
        float skinLightness = smoothstep(sc.x * 0.45, sc.x * 0.80, guide.x);
        alpha *= 1.0 - 0.97 * similarSkin * skinLightness;
    }
    // The scalp in a part may have no skin-labelled neighbor. Use this
    // person's robust skin reference only for bright, skin-colored pixels
    // against darker local hair, preserving solid blond/gray hair interiors.
    float4 reference = skinReference.sample(skinReference.transform(p));
    if (reference.a > 0.0001 && hairWeight > 0.02) {
        float3 sc = photoLinearToOKLab(reference.rgb / reference.a);
        float2 chroma = guide.yz - sc.yz;
        float similarSkin = exp(-dot(chroma, chroma) / 0.0025);
        float brightStrandGap = smoothstep(0.015, 0.07, guide.x - darkHairLightness);
        float darkSurroundings = 1.0 - smoothstep(0.40, 0.58, darkHairLightness);
        float skinLightness = smoothstep(sc.x * 0.30, sc.x * 0.65, guide.x);
        alpha *= 1.0 - 0.98 * similarSkin * brightStrandGap * skinLightness * darkSurroundings;
    }
    // A detected brow contour can lie behind an opaque bang. Do not cut a
    // gray notch into that strand; protect features where hair is uncertain.
    alpha *= 1.0 - protection * (1.0 - smoothstep(0.55, 0.90, prior));
    return float4(float3(clamp(alpha, 0.0, 1.0)), 1.0);
}

// Opt-in facial hair: retain only fine dark strands inside anatomical regions.
// Broad shadows alone have no high-frequency contrast and receive no color.
extern "C" float4 photoFacialHairCoverage(coreimage::sample_t source, coreimage::sample_t broad,
    coreimage::sample_t fine, coreimage::sample_t region, coreimage::sample_t skin) {
    float3 l = float3(0.2126,0.7152,0.0722);
    float y = dot(source.rgb,l), local = dot(broad.rgb,l);
    float detail = max(0.0,dot(fine.rgb-source.rgb,l));
    float strand = smoothstep(0.004,0.035, detail / max(0.08,local));
    float dark = smoothstep(0.025,0.22,(local-y)/max(0.08,local));
    float a = region.r * strand * dark * 0.85;
    return float4(float3(clamp(a,0.0,1.0)),1.0);
}

extern "C" float4 photoHairCoverageAdjust(coreimage::sample_t mask, float amount) {
    float p=clamp(mask.r,0.0,1.0);
    float alpha=p / max(0.00001,p+(1.0-p)*exp(-amount*1.8));
    return float4(float3(alpha),1.0);
}

// Pores and fold shadows are sparse or skin-colored. A beard must have both
// local strand density and a meaningful departure from this person's skin.
extern "C" float4 photoBeardSeed(coreimage::sample_t strands, coreimage::sample_t density,
    coreimage::sample_t source, coreimage::sample_t reference, coreimage::sample_t core) {
    float a=0.0;
    if (reference.a>0.0001) {
        float3 skin=photoLinearToOKLab(reference.rgb/reference.a), pixel=photoLinearToOKLab(source.rgb);
        float2 delta=pixel.yz-skin.yz;
        a=strands.r*smoothstep(0.035,0.13,density.r)
            *smoothstep(0.12,0.40,(skin.x-pixel.x)/max(0.1,skin.x))
            *(1.0-0.95*exp(-dot(delta,delta)/0.0008))*core.r;
    }
    return float4(float3(smoothstep(0.10,0.28,a)),1.0);
}

extern "C" float4 photoBeardRefinement(coreimage::sample_t strands, coreimage::sample_t density,
    coreimage::sample_t source, coreimage::sample_t reference, coreimage::sample_t region,
    coreimage::sample_t supportMask, coreimage::sample_t fine, float beard) {
    float a = 0.0;
    if (reference.a > 0.0001) {
        float3 skin = photoLinearToOKLab(reference.rgb / reference.a);
        float3 pixel = photoLinearToOKLab(source.rgb);
        float2 delta = pixel.yz-skin.yz;
        float similar = exp(-dot(delta,delta)/0.0008);
        float darkness = (skin.x-pixel.x)/max(0.10,skin.x);
        float dark = smoothstep(0.12,0.40,darkness);
        // Texture supports a continuous matte, rather than coloring isolated
        // high-frequency pixels. The original photograph retains its hair detail.
        float support = smoothstep(0.022,0.085,density.r);
        if (beard > 0.5) {
            a = region.r * support * dark * (1.0-0.95*similar) * 0.72 * smoothstep(0.035,0.15,supportMask.r);
            // Dense neighboring hair cannot turn a smooth shadow into facial hair.
            // Require detail at this pixel too, including lighter individual strands.
            float3 luma=float3(0.2126,0.7152,0.0722);
            float contrast=dot(abs(source.rgb-fine.rgb),luma)/max(0.08,dot(fine.rgb,luma));
            a *= smoothstep(0.015,0.075,contrast);
        } else {
            // Dark drawn brows also count; skin-colored concealer does not.
            float drawn = smoothstep(0.12,0.38,darkness);
            float browDark = smoothstep(0.06,0.26,darkness);
            a = region.r * max(support,drawn) * browDark * 0.65;
        }
    }
    return float4(float3(clamp(a,0.0,1.0)),1.0);
}

// Adjust the estimated hair component of a mixed facial-hair pixel. Keep the
// observed skin/residual unchanged instead of multiplying the whole pixel.
extern "C" float4 photoFacialHairTone(coreimage::sample_t current, coreimage::sample_t source,
    coreimage::sample_t fine, coreimage::sample_t dark, coreimage::sample_t localSkin,
    coreimage::sample_t fallbackSkin, coreimage::sample_t gate,
    float brightness, float tint, float shine, float3 color, float coverage) {
    float4 ref = localSkin.a > 0.02 ? float4(localSkin) : float4(fallbackSkin);
    if (ref.a < 0.0001 || gate.r < 0.00001) return current;
    float3 S = ref.rgb/ref.a, C=source.rgb, H=min(dark.rgb,C);
    float3 luma=float3(0.2126,0.7152,0.0722);
    float signedDetail=dot(fine.rgb-C,luma)/max(0.08,dot(fine.rgb,luma));
    float strand=smoothstep(0.008,0.060,signedDetail);
    // Positive/light edges and flat skin never obtain coverage by blurring.
    if (strand <= 0.0) return current;
    float3 direction=S-H;
    // Stabilize the mixture estimate at roughly the strand width. The
    // original-pixel skin gate below still protects bright gaps between hairs.
    float3 mixture=mix(C,min(fine.rgb,S),0.35);
    float alpha=clamp(dot(S-mixture,direction)/max(0.0001,dot(direction,direction)),0.0,1.0);
    float3 skinLab=photoLinearToOKLab(S), pixelLab=photoLinearToOKLab(C), hairLab=photoLinearToOKLab(H);
    float skinGap=skinLab.x-pixelLab.x;
    float skinProtection=smoothstep(0.025,0.12,skinGap);
    float confidence=clamp(gate.r/0.65,0.0,1.0)*strand*skinProtection;
    alpha=alpha / max(0.00001,alpha+(1.0-alpha)*exp(-coverage*1.8));
    float3 target=hairLab;
    // Darkening amplifies contrast between strands and skin; compress that
    // direction to keep individual pixels from looking like drawn stippling.
    float lightnessChange=brightness*(brightness < 0.0 ? 0.065 : 0.14);
    target.x=clamp(target.x+lightnessChange+shine*0.025,0.015,max(0.015,skinLab.x-0.035));
    float warm=clamp(brightness,0.0,1.5)*(1.0-smoothstep(0.4,0.7,hairLab.x))*(1.0-clamp(tint,0.0,1.0));
    target.yz+=float2(0.006,0.012)*warm;
    float3 colorLab=photoLinearToOKLab(pow(max(color,float3(0.0)),float3(2.2)));
    target.yz=mix(target.yz,colorLab.yz,clamp(tint*0.65,0.0,0.95));
    float3 changed=photoOKLabToLinear(target);
    float3 delta=clamp(changed,float3(0.0),float3(1.0))-H;
    return float4(clamp(current.rgb+delta*alpha*confidence,float3(0.0),float3(current.a)),current.a);
}
