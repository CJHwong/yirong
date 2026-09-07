import Foundation

/// The per-frame cost breakdown, formerly nested in FaceSwapPipeline.
/// The nested alias keeps the old `FaceSwapPipeline.Timings` spelling valid.
    public struct PipelineTimings {
        public init() {}
        public var detectMilliseconds: Double = 0
        public var swapMilliseconds: Double = 0
        public var compositeMilliseconds: Double = 0
        public var enhanceMilliseconds: Double = 0
        /// How many faces were actually swapped. Zero means the frame came
        /// through untouched, so a caller can hold the previous one rather than
        /// flash the real face.
        public var facesSwapped: Int = 0
        /// Smoothed quality of the chosen face, 1 good and 0 unusable.
        public var faceQuality: Float = 1
        /// What the frame waited for the mask once the swap was done. This is
        /// the occluder's cost to the frame; near zero when it ran hidden.
        public var occlusionMilliseconds: Double = 0
        /// How long the occluder itself ran, beside the swap.
        public var occlusionRunMilliseconds: Double = 0
        /// Non-rigid landmark change since the last frame, relative to eye spacing.
        public var deformation: Float = 0
        /// |log| of the frame-to-frame size ratio.
        public var scaleChange: Float = 0
        /// The occluder failed on this frame, so the swap painted over
        /// whatever the mask would have kept out.
        public var occlusionFailed: Bool = false
        /// The landmark read for mouth restoration failed on this frame, so
        /// the source's mouth stayed in the paste.
        public var mouthRestoreFailed: Bool = false
        public var totalMilliseconds: Double {
            detectMilliseconds + swapMilliseconds + compositeMilliseconds
                + enhanceMilliseconds + occlusionMilliseconds
        }
    }
