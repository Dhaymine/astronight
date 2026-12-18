# AstroNight

Night and astrophotography camera for iPhone (iOS 16+, tested target: iPhone 8). Everything is processed on the device; nothing is uploaded.

## Build

1. `brew install xcodegen`
2. `xcodegen generate` (creates `AstroNight.xcodeproj` from `project.yml`)
3. Open the project, pick your team under *Signing & Capabilities*, run on a device.
   The GitHub workflow also builds an unsigned IPA and draws the app icon.

## Star pipeline (phase 5)

| Step | File | What it does |
|------|------|--------------|
| Detection | `Astrophotography/StarDetector.swift` | Smooths the frame, estimates noise per 48 px block, finds local maxima above the noise, rejects hot pixels (raw-neighbor test) and extended objects (ring test), refines positions with a weighted centroid. |
| Matching | `Astrophotography/StarMatcher.swift` | Votes for a shift, refines a rotation + shift transform by iterated least squares with a shrinking tolerance, falls back to star-pair hypotheses for larger rotations. A "few stars" fallback is used only with 12 stars or fewer. |
| Fallback | `Astrophotography/ImageShift.swift` | Gradient pyramid + sum of absolute differences with sub-pixel refinement, used when too few stars are found. |
| Alignment | `Astrophotography/StarAlignment.swift` | Computes the area every frame covers (invalid borders are cropped) and renders each frame through Core Image. |

Limits: the transform is rotation + shift (scale ≈ 1). It is meant for hand-held or tripod frames that differ by a small shift or rotation, not for lens distortion or large field rotation. Phone sensors cannot replace a motorized mount.

## Tests

`Tests/AstroNightTests` uses deterministic synthetic skies (`SyntheticSky.swift`), so no photo is needed:

- `StarDetectorTests`: sub-pixel accuracy, hot pixels, extended objects, noise estimate, scale, star limit.
- `StarMatcherTests`: least squares, shift, large shift, rotation, missing and extra stars, unrelated fields, sparse fields, detection + matching on rendered frames.
- `ImageShiftTests`: pyramid, known shift, identity, mismatched pyramids.
- `StarAlignmentTests`: valid crop, Core Image transform, real rendering of a PNG with shift, crop and half-size output.

Run: `xcodebuild test -project AstroNight.xcodeproj -scheme AstroNight -destination 'platform=iOS Simulator,name=iPhone 15'`
or press ⌘U in Xcode. Still to do on a real iPhone 8: timing and memory of a full stack (Instruments).
