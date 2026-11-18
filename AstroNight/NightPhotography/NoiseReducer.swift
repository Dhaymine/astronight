import CoreImage

enum NoiseReducer {
    /// Light finishing only: optional extra noise reduction, then a gentle shadow lift.
    /// Stacking does most of the noise reduction, so nothing here sharpens aggressively.
    static func finish(_ input: CIImage, shadowLift: Double, denoise: Bool) -> CIImage {
        var image = input

        if denoise, let filter = CIFilter(name: "CINoiseReduction") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(0.015, forKey: "inputNoiseLevel")
            filter.setValue(0.2, forKey: "inputSharpness")
            if let out = filter.outputImage { image = out }
        }

        if shadowLift > 0.001, let filter = CIFilter(name: "CIHighlightShadowAdjust") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(shadowLift * 0.8, forKey: "inputShadowAmount")
            filter.setValue(1.0, forKey: "inputHighlightAmount")
            if let out = filter.outputImage { image = out }
        }

        return image
    }
}
