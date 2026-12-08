import Foundation

/// Statistical anomaly detector for a stream of sound levels in decibels.
///
/// The detector learns the everyday sound level as an exponentially weighted
/// mean and variance (the baseline). A sample is anomalous when it is far above
/// the baseline in standard deviations (z-score) and also louder by a minimum
/// number of decibels, or when it is above an absolute danger level.
/// Anomalous samples barely move the baseline, so a siren does not teach the
/// detector that sirens are normal, but a lasting change of place still adapts.
struct AnomalyDetector {
    struct Config {
        /// Samples used to learn the first baseline before any detection.
        var warmupSamples = 30
        /// Baseline learning rate for normal samples.
        var alpha = 0.03
        /// Baseline learning rate for anomalous samples.
        var anomalyAlpha = 0.002
        /// Standard deviations above the baseline that count as anomalous.
        var zThreshold = 3.5
        /// Minimum jump above the baseline, in decibels.
        var minJump = 12.0
        /// Lower bound for the standard deviation, so a very quiet and steady
        /// room does not make every small sound an anomaly.
        var minSigma = 2.0
        /// Level that is always anomalous, in decibels.
        var dangerLevel = 90.0
        /// Consecutive anomalous samples needed to trigger.
        var sustainSamples = 3
    }

    struct Result {
        var baseline: Double?
        var zScore: Double
        /// The detector still learns the first baseline.
        var isWarmingUp: Bool
        /// The current sample is anomalous.
        var isAnomalous: Bool
        /// The anomaly lasted long enough and this sample starts an event.
        var didTrigger: Bool
    }

    var config = Config()

    private var mean = 0.0
    private var variance = 0.0
    private var count = 0
    private var streak = 0

    var baseline: Double? { count >= config.warmupSamples ? mean : nil }

    mutating func process(_ level: Double) -> Result {
        if count < config.warmupSamples {
            // Running mean and variance (Welford) during warmup.
            count += 1
            let delta = level - mean
            mean += delta / Double(count)
            variance += (delta * (level - mean) - variance) / Double(count)
            return Result(baseline: nil, zScore: 0, isWarmingUp: true, isAnomalous: false, didTrigger: false)
        }

        let sigma = max(variance.squareRoot(), config.minSigma)
        let jump = level - mean
        let z = jump / sigma
        let isAnomalous = (z >= config.zThreshold && jump >= config.minJump) || level >= config.dangerLevel

        var didTrigger = false
        if isAnomalous {
            streak += 1
            didTrigger = streak == config.sustainSamples
        } else {
            streak = 0
        }

        if isAnomalous {
            // Move the mean slowly and keep the variance. A wider variance
            // would make a siren that continues look normal after a few seconds.
            mean += config.anomalyAlpha * jump
        } else {
            mean += config.alpha * jump
            variance = (1 - config.alpha) * (variance + config.alpha * jump * jump)
        }

        return Result(baseline: mean, zScore: z, isWarmingUp: false, isAnomalous: isAnomalous, didTrigger: didTrigger)
    }
}
