import CoreImage

enum NoiseReducer {
    /// Only sets keys the filter really has, so a missing key can never crash the app.
    private static func configure(_ filter: CIFilter, _ values: [String: Any]) {
        let keys = filter.inputKeys
        for (key, value) in values where keys.contains(key) {
            filter.setValue(value, forKey: key)
        }
    }

    /// Finishing steps after stacking: noise reduction, shadow detail, color, then sharpening last.
    static func finish(_ input: CIImage, shadowLift: Double, noiseReduction: Double,
                       sharpness: Double, saturation: Double) -> CIImage {
        var image = input

        if noiseReduction > 0.01, let filter = CIFilter(name: "CINoiseReduction") {
            filter.setValue(image, forKey: kCIInputImageKey)
            configure(filter, [
                "inputNoiseLevel": 0.004 + 0.02 * noiseReduction,
                "inputSharpness": 0.5
            ])
            if let out = filter.outputImage { image = out }
        }

        if shadowLift > 0.001, let filter = CIFilter(name: "CIHighlightShadowAdjust") {
            filter.setValue(image, forKey: kCIInputImageKey)
            configure(filter, [
                "inputShadowAmount": shadowLift * 0.8,
                "inputHighlightAmount": 1.0
            ])
            if let out = filter.outputImage { image = out }
        }

        if abs(saturation - 1.0) > 0.005, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(image, forKey: kCIInputImageKey)
            configure(filter, ["inputSaturation": saturation])
            if let out = filter.outputImage { image = out }
        }

        if sharpness > 0.01, let filter = CIFilter(name: "CISharpenLuminance") {
            filter.setValue(image, forKey: kCIInputImageKey)
            configure(filter, [
                "inputSharpness": 0.2 + 0.9 * sharpness,
                "inputRadius": 1.2 + 0.6 * sharpness
            ])
            if let out = filter.outputImage { image = out }
        }

        return image
    }
}
