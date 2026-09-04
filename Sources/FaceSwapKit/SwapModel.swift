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
    /// Whether the model emits its own normalised range and needs the mean and
    /// deviation undone before the result is readable as pixels. ghost,
    /// hififace, hyperswap and uniface do; inswapper and simswap emit 0...1
    /// directly. Skipping it renders the face as a dark block, because every
    /// negative value clamps to black.
    public let denormalisesOutput: Bool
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
        denormalisesOutput: false, licenceNote: "Non-commercial")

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
        denormalisesOutput: false, licenceNote: "Non-commercial")

    public static let simswap512 = SwapModelSpec(
        id: "simswap_unofficial_512", displayName: "simswap 512",
        fileName: "simswap_unofficial_512.onnx", cropSize: 512,
        normalisedTemplate: arcFace112v1,
        // The 512 variant takes plain 0...1, not the 256's ImageNet values.
        mean: SIMD3(repeating: 0), standardDeviation: SIMD3(repeating: 1),
        conversion: .converterNormalised(fileName: "crossface_simswap.onnx"),
        denormalisesOutput: false, licenceNote: "Non-commercial")

    static func ghost(_ variant: Int) -> SwapModelSpec {
        SwapModelSpec(
            id: "ghost_\(variant)_256", displayName: "ghost \(variant) 256",
            fileName: "ghost_\(variant)_256.onnx", cropSize: 256,
            normalisedTemplate: arcFace112v1,
            mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
            conversion: .converterRaw(fileName: "crossface_ghost.onnx"),
            denormalisesOutput: true, licenceNote: "Apache-2.0")
    }

    public static let hififace256 = SwapModelSpec(
        // The shipped file leaves its batch dimension unbounded, which CoreML
        // will not compile. Scripts/the model preparation pins it: 68ms to 48ms.
        id: "hififace_unofficial_256", displayName: "hififace 256",
        fileName: "hififace_unofficial_256_b1.onnx", cropSize: 256,
        normalisedTemplate: mtcnn512,
        mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
        conversion: .converterNormalised(fileName: "crossface_hififace.onnx"),
        denormalisesOutput: true, licenceNote: "Unknown licence")

    public static let alphaface256 = SwapModelSpec(
        // Batch pinned as well, worth 464ms to 360ms. The remainder is real
        // compute: profiling puts 100% of it inside two CoreML partitions, so
        // this model is simply about five times inswapper's weight.
        id: "alphaface_256", displayName: "alphaface 256",
        fileName: "alphaface_256_b1.onnx", cropSize: 256,
        normalisedTemplate: arcFace128,
        mean: SIMD3(repeating: 0), standardDeviation: SIMD3(repeating: 1),
        conversion: .rawEmbedding,
        denormalisesOutput: false, licenceNote: "Non-commercial")

    static func hyperswap(_ variant: String) -> SwapModelSpec {
        SwapModelSpec(
            id: "hyperswap_1\(variant)_256", displayName: "hyperswap 1\(variant) 256",
            fileName: "hyperswap_1\(variant)_256.onnx", cropSize: 256,
            normalisedTemplate: arcFace128,
            mean: SIMD3(repeating: 0.5), standardDeviation: SIMD3(repeating: 0.5),
            conversion: .normalisedEmbedding,
            denormalisesOutput: true, licenceNote: "Research only")
    }

    /// Everything benchmarkable. The app's picker uses `installed`.
    public static let candidates: [SwapModelSpec] = [
        inswapper128, simswap256, simswap512,
        ghost(1), ghost(2), ghost(3),
        hififace256, alphaface256,
        hyperswap("a"), hyperswap("b"), hyperswap("c"),
    ]

    /// Benchmarked on an M1 Pro. Identity is the ArcFace cosine between the
    /// swapped face and the source face; higher carries the source better.
    /// id(tgt) is the same score against the original target, so a high value
    /// there means more of the target's own face survived.
    ///
    ///   simswap 256      38.2ms   src 0.807   tgt 0.431
    ///   hififace 256     48.0ms   src 0.753   tgt 0.494   blends toward the target
    ///   ghost 1 256      49.1ms   src 0.858   tgt 0.408   Apache-2.0
    ///   hyperswap 1c     51.2ms   src 0.842   tgt 0.504
    ///   hyperswap 1a     52.2ms   src 0.876   tgt 0.521
    ///   hyperswap 1b     52.2ms   src 0.835   tgt 0.475
    ///   inswapper 128    63.5ms   src 0.928   tgt 0.470   strongest identity
    ///   ghost 2 256      66.4ms   src 0.859   tgt 0.413
    ///   ghost 3 256      84.9ms   src 0.856   tgt 0.411
    ///   simswap 512      93.9ms   src 0.756   tgt 0.443
    ///   alphaface 256   361.9ms   src 0.886   tgt 0.470   accurate, very heavy
    ///
    /// ghost 2 and ghost 3 are dominated by ghost 1: the same identity for 1.4x
    /// and 1.7x the cost.
    /// What the picker offers. Everything else stays in `candidates` for
    /// modelbench; the full table is above.
    ///
    /// alphaface is excluded despite scoring 0.886. Reaching 10fps would need
    /// the swap under about 76ms and it runs at 362ms, with nothing left to
    /// reclaim: profiling puts all of it inside fused CoreML partitions, ALL
    /// computes no faster, the Neural Engine is five times slower, and fp16 is
    /// worth about 1.15x on this hardware.
    ///
    /// ghost is dropped on looks rather than numbers. It scores 0.858 but reads
    /// wrong, and its id(tgt) of 0.398 is the lowest measured, so it discards
    /// more of the original face than anything else here.
    public static var all: [SwapModelSpec] = [
        hyperswap("c"),   // 51.2ms  src 0.842  tgt 0.504
        inswapper128,     // 63.5ms  src 0.928  tgt 0.470
    ]

    /// True when every file this model needs is present.
    public func isInstalled(in directory: URL) -> Bool {
        var required = [fileName]
        switch conversion {
        case .embeddingMap(let name), .converterNormalised(let name), .converterRaw(let name):
            required.append(name)
        case .rawEmbedding, .normalisedEmbedding:
            break
        }
        return required.allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }
}
