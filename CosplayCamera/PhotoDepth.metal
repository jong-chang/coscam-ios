#include <metal_stdlib>
#include <CoreImage/CoreImage.h>
using namespace metal;
extern "C" float4 photoDepthMask(coreimage::sample_t depth, coreimage::sample_t person, float focus, float range, float protect, float subjectFocus) {
    float distance = abs(depth.r - focus);
    float amount = smoothstep(range, min(1.0, range + 0.35), distance);
    // Only protect people near the focus plane, not every person in the background.
    float nearFocus = 1.0 - smoothstep(range + 0.04, range + 0.22, distance);
    amount *= 1.0 - clamp(person.r, 0.0, 1.0) * nearFocus * protect;
    // Estimated ears, hair and clothing can sit behind the face in the map.
    // Cap their blur continuously while focused near this person, but release
    // the cap when the user focuses on the background instead.
    float subjectPlane = 1.0 - smoothstep(range + 0.10, range + 0.30, abs(focus - subjectFocus));
    amount = mix(amount, min(amount, 0.35), clamp(person.r, 0.0, 1.0) * protect * subjectPlane);
    return float4(float3(amount), 1.0);
}
extern "C" float4 photoDepthBackgroundMask(coreimage::sample_t depth, coreimage::sample_t person, float focus, float range, float protect, float subjectFocus) {
    // Inverse depth decreases away from the camera. Foreground stays sharp.
    float distance = max(0.0, focus - depth.r);
    float amount = smoothstep(range, min(1.0, range + 0.35), distance);
    // Automatic batches protect every confidently segmented person, including
    // other people behind the focus plane. The mask has a small expanded edge.
    float protection = smoothstep(0.10, 0.50, clamp(person.r, 0.0, 1.0));
    amount *= 1.0 - protection * protect;
    return float4(float3(amount), 1.0);
}
extern "C" float4 photoDepthWeight(coreimage::sample_t source, coreimage::sample_t mask) {
    return float4(source.rgb * mask.r, 1.0);
}
extern "C" float4 photoDepthMerge(coreimage::sample_t previous, coreimage::sample_t original, coreimage::sample_t blurred, coreimage::sample_t coverage, coreimage::sample_t amount, float level) {
    float3 normalized = coverage.r > 0.0001 ? blurred.rgb / coverage.r : original.rgb;
    float blend = clamp(amount.r * 4.0 - (level - 1.0), 0.0, 1.0);
    return float4(mix(previous.rgb, normalized, blend), original.a);
}
