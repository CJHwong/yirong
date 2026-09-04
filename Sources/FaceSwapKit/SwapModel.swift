import Foundation
import simd

/// How a swapper turns an ArcFace embedding into the latent it wants.
/// Each family prepares the ArcFace vector differently. Taken from
/// facefusion's prepare_source_embedding; getting this wrong yields a face that
/// is aligned correctly but is not the right person.
public enum EmbeddingConversion {
    /// inswapper multiplies by a 512x512 matrix stored inside its own ONNX
    /// initialisers, extracted to a sidecar by Scripts/the model preparation.
    case embeddingMap(fileName: String)
    /// simswap and hififace: converter model, then normalise.
    case converterNormalised(fileName: String)
    /// ghost: converter model, left unnormalised.
    case converterRaw(fileName: String)
    /// alphaface takes the raw ArcFace vector.
    case rawEmbedding
    /// hyperswap takes the normalised one.
    case normalisedEmbedding

    var converterFileName: String? {
        switch self {
        case .converterNormalised(let name), .converterRaw(let name): return name
        default: return nil
        }
    }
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

    /// arcface_112_v1, used by simswap and ghost.
    static let arcFace112v1: [SIMD2<Float>] = [
        SIMD2(0.35473214, 0.45658929), SIMD2(0.64526786, 0.45658929),
        SIMD2(0.50000000, 0.61154464), SIMD2(0.37913393, 0.77687500),
        SIMD2(0.62086607, 0.77687500),
    ]

    /// mtcnn_512, used by hififace.
    static let mtcnn512: [SIMD2<Float>] = [
        SIMD2(0.36562865, 0.46733799), SIMD2(0.63305391, 0.46585885),
        SIMD2(0.50019127, 0.61942959), SIMD2(0.39032951, 0.77598822),
        SIMD2(0.61178945, 0.77476328),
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
        licenceNote: "Non-commercial")

    public static let simswap256 = SwapModelSpec(
        id: "simswap_256",
        displayName: "simswap 256",
        fileName: "simswap_256.onnx",
        cropSize: 256,
        normalisedTemplate: arcFace112v1,
        // ImageNet normalisation, unlike inswapper's plain 0...1.
        mean: SIMD3(0.485, 0.456, 0.406),
        standardDeviation: SIMD3(0.229, 0.224, 0.225),
        conversion: .converterNormalised(fileName: "crossface_simswap.onnx"),
        licenceNote: "Non-commercial")

    public static let simswap512 = SwapModelSpec(
        id: "simswap_unofficial_512", displayName: "simswap 512",
        fileName: "simswap_unofficial_512.onnx", cropSize: 512,
        normalisedTemplate: arcFace112v1,
        mean: SIMD3(0.485, 0.456, 0.406), standardDeviation: SIMD3(0.229, 0.224, 0.225),
        conversion: .converterNormalised(fileName: "crossface_simswap.onnx"),
        licenceNote: "Non-commercial")

    static func ghost(_ variant: Int) -> SwapModelSpec {
        SwapModelSpec(
            id: "ghost_\(variant)_256", displayName: "ghost \(variant) 256",
            fileName: "ghost_\(variant)_256.onnx", cropSize: 256,
            normalisedTemplate: arcFace112v1,
            mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
            conversion: .converterRaw(fileName: "crossface_ghost.onnx"),
            licenceNote: "Apache-2.0")
    }

    public static let hififace256 = SwapModelSpec(
        id: "hififace_unofficial_256", displayName: "hififace 256",
        fileName: "hififace_unofficial_256.onnx", cropSize: 256,
        normalisedTemplate: mtcnn512,
        mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
        conversion: .converterNormalised(fileName: "crossface_hififace.onnx"),
        licenceNote: "Unknown licence")

    public static let alphaface256 = SwapModelSpec(
        id: "alphaface_256", displayName: "alphaface 256",
        fileName: "alphaface_256.onnx", cropSize: 256,
        normalisedTemplate: arcFace128,
        mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
        conversion: .rawEmbedding,
        licenceNote: "Non-commercial")

    static func hyperswap(_ variant: String) -> SwapModelSpec {
        SwapModelSpec(
            id: "hyperswap_1\(variant)_256", displayName: "hyperswap 1\(variant) 256",
            fileName: "hyperswap_1\(variant)_256.onnx", cropSize: 256,
            normalisedTemplate: arcFace128,
            mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
            conversion: .normalisedEmbedding,
            licenceNote: "Research only")
    }

    /// Everything benchmarkable. The app's picker uses `installed`.
    public static let candidates: [SwapModelSpec] = [
        inswapper128, simswap256, simswap512,
        ghost(1), ghost(2), ghost(3),
        hififace256, alphaface256,
        hyperswap("a"), hyperswap("b"), hyperswap("c"),
    ]

    /// The models that survived benchmarking, ordered fastest first. Measured
    /// on an M1 Pro, with identity scored as ArcFace cosine between the swapped
    /// face and the source face:
    ///
    ///   simswap 256     38.6ms   0.807
    ///   ghost 1 256     51.4ms   0.845   Apache-2.0
    ///   hyperswap 1a    52.7ms   0.856
    ///   inswapper 128   64.6ms   0.928   strongest identity
    ///
    /// simswap 512 and alphaface are excluded: both produced invalid output
    /// here, which may be this implementation rather than the models.
    public static var all: [SwapModelSpec] = [
        simswap256, ghost(1), hyperswap("a"), inswapper128,
    ]
}
