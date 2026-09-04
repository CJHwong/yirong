import Foundation
import simd

/// How a swapper turns an ArcFace embedding into the latent it wants.
public enum EmbeddingConversion {
    /// inswapper multiplies by a 512x512 matrix stored inside its own ONNX
    /// initialisers, extracted to a sidecar file by Scripts/the model preparation.
    case embeddingMap(fileName: String)
    /// simswap and ghost use a separate small ONNX model instead.
    case converterModel(fileName: String)
}

/// Everything that differs between face swapper models: the crop template, the
/// crop size, the input normalisation and how the identity vector is prepared.
/// Values follow facefusion's model registry, which is the reference for every
/// checkpoint here except inswapper, where insightface is.
public struct SwapModelSpec: Identifiable, Hashable {
    public let id: String
    public let displayName: String
    public let fileName: String
    public let cropSize: Int
    /// Five-point template in 0...1, scaled by cropSize when used.
    public let normalisedTemplate: [SIMD2<Float>]
    public let mean: SIMD3<Float>
    public let standardDeviation: SIMD3<Float>
    public let conversion: EmbeddingConversion
    public let licenceNote: String?

    public var template: [SIMD2<Float>] {
        normalisedTemplate.map { $0 * Float(cropSize) }
    }

    public static func == (lhs: SwapModelSpec, rhs: SwapModelSpec) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// arcface_128, the template inswapper was trained on.
    static let arcFace128: [SIMD2<Float>] = [
        SIMD2(0.36167656, 0.40387734), SIMD2(0.63696719, 0.40235469),
        SIMD2(0.50019687, 0.56044219), SIMD2(0.38710391, 0.72160547),
        SIMD2(0.61507734, 0.72034453),
    ]

    /// arcface_112_v1, used by simswap.
    static let arcFace112v1: [SIMD2<Float>] = [
        SIMD2(0.35473214, 0.45658929), SIMD2(0.64526786, 0.45658929),
        SIMD2(0.50000000, 0.61154464), SIMD2(0.37913393, 0.77687500),
        SIMD2(0.62086607, 0.77687500),
    ]

    public static let inswapper128 = SwapModelSpec(
        id: "inswapper_128",
        displayName: "inswapper 128",
        fileName: "inswapper_128_fp16.onnx",
        cropSize: 128,
        normalisedTemplate: arcFace128,
        mean: SIMD3(0, 0, 0),
        standardDeviation: SIMD3(1, 1, 1),
        conversion: .embeddingMap(fileName: "emap.bin"),
        licenceNote: nil)

    public static let simswap256 = SwapModelSpec(
        id: "simswap_256",
        displayName: "simswap 256",
        fileName: "simswap_256.onnx",
        cropSize: 256,
        normalisedTemplate: arcFace112v1,
        // ImageNet normalisation, unlike inswapper's plain 0...1.
        mean: SIMD3(0.485, 0.456, 0.406),
        standardDeviation: SIMD3(0.229, 0.224, 0.225),
        conversion: .converterModel(fileName: "crossface_simswap.onnx"),
        licenceNote: "Non-commercial")

    public static let all: [SwapModelSpec] = [inswapper128, simswap256]
}
