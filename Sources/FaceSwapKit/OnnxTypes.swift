import Foundation

/// A dense float tensor. Everything in this pipeline is float32 at the graph
/// boundary, even where the weights are fp16.
public struct Tensor {
    public var shape: [Int64]
    public var data: [Float]

    public init(shape: [Int64], data: [Float]) {
        self.shape = shape
        self.data = data
    }

    public init(shape: [Int64], repeating value: Float = 0) {
        self.shape = shape
        self.data = [Float](repeating: value, count: Int(shape.reduce(1, *)))
    }

    public var count: Int { data.count }
}

/// Compute unit selection for the CoreML provider.
///
/// `CPUAndGPU` is deliberate. `ALL` lets CoreML schedule onto the Neural
/// Engine, which is slower for these convolution graphs: 96ms against 63ms for
/// inswapper on an M1 Pro. `MLProgram` is likewise not optional. The older
/// NeuralNetwork format rejects fp16 Cast nodes and drops the whole graph to
/// the CPU, which costs about 1050ms per swap.
public enum ComputeUnits: String {
    case cpuAndGPU = "CPUAndGPU"
    case all = "ALL"
    /// The Neural Engine takes fp16 only. An fp32 model under this setting
    /// runs entirely on the CPU, and CoreML says nothing about it: the only
    /// evidence is the compute plan, which lists every op on the CPU device.
    case cpuAndNeuralEngine = "CPUAndNeuralEngine"
    /// CoreML's own CPU path. Slower than the GPU for every model here, but
    /// it runs beside the GPU instead of queueing behind it: xseg measures
    /// 44.6ms alone and adds 2.1ms to a swap running at the same time.
    case coreMLCPU = "CPUOnly"
    /// onnxruntime's CPU provider with no CoreML at all: the fp32 reference a
    /// graph rewrite is checked against.
    case cpuOnly = "OnnxRuntimeCPU"
}

/// CoreML settings that change how a compiled graph runs, rather than what it
/// computes. Each one is off by default: they are only worth turning on where a
/// measurement says so, and `AllowLowPrecisionAccumulationOnGPU` in particular
/// trades accuracy for speed.
public struct CoreMLTuning: Sendable, Hashable {
    /// Accumulate in fp16 on the GPU instead of fp32.
    public var lowPrecisionAccumulation = false
    /// Ask CoreML to specialise for prediction latency rather than load time.
    public var fastPrediction = false
    /// Log the hardware CoreML picked for each operator, and its estimated cost.
    public var profileComputePlan = false

    public init(lowPrecisionAccumulation: Bool = false,
                fastPrediction: Bool = false,
                profileComputePlan: Bool = false) {
        self.lowPrecisionAccumulation = lowPrecisionAccumulation
        self.fastPrediction = fastPrediction
        self.profileComputePlan = profileComputePlan
    }

    /// Provider options for whatever is switched on.
    public var providerOptions: [(String, String)] {
        var options: [(String, String)] = []
        if lowPrecisionAccumulation { options.append(("AllowLowPrecisionAccumulationOnGPU", "1")) }
        if fastPrediction { options.append(("SpecializationStrategy", "FastPrediction")) }
        if profileComputePlan { options.append(("ProfileComputePlan", "1")) }
        return options
    }

    /// Part of the cache key. onnxruntime keys its compiled form on the model
    /// alone, so without this a run would load a graph compiled under different
    /// settings and report its time as this one's.
    var cacheKey: String {
        providerOptions.isEmpty ? "" : "-" + providerOptions.map { $0.0 }.joined(separator: "-")
    }
}
