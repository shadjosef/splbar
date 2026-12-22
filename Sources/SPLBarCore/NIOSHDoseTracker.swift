import Foundation

/// Persisted daily hearing exposure summary.
public struct DailyDoseRecord: Codable, Equatable, Sendable {
    /// Calendar day in `yyyy-MM-dd` format (local time zone).
    public let dayKey: String
    /// Accumulated NIOSH daily dose percentage (100.0 == 8h @ 85 dBA).
    public var dosePercent: Double
    /// Active listening seconds recorded on this day.
    public var activeSeconds: Double
    /// Peak dB(A) SPL observed on this day.
    public var peakSPL: Double
    /// Running energy sum `sum(dt * 10^(L/10))` for computing daily Leq.
    public var energySum: Double

    public init(
        dayKey: String,
        dosePercent: Double = 0.0,
        activeSeconds: Double = 0.0,
        peakSPL: Double = 0.0,
        energySum: Double = 0.0
    ) {
        self.dayKey = dayKey
        self.dosePercent = dosePercent
        self.activeSeconds = activeSeconds
        self.peakSPL = peakSPL
        self.energySum = energySum
    }

    /// Daily energy-equivalent average sound level (Leq, dBA).
    public var dailyLeq: Double? {
        guard activeSeconds >= 1.0, energySum > 0 else { return nil }
        return 10.0 * log10(energySum / activeSeconds)
    }
}

/// NIOSH / WHO 3 dB exchange-rate exposure dose & rolling 5-minute Leq tracker.
/// Reference standard: 85.0 dBA for 8 hours = 100% daily dose; every +3 dB halves safe duration.
public struct NIOSHDoseTracker: Sendable {
    public static let criterionLevelDBA: Double = 85.0
    public static let criterionDurationSeconds: Double = 8.0 * 3600.0
    public static let exchangeRateDB: Double = 3.0
    /// WHO 2018 threshold below which continuous listening carries negligible daily hearing risk.
    public static let integrationThresholdDBA: Double = 70.0

    private struct EnergySample: Sendable {
        let timestamp: Date
        let duration: Double
        let energy: Double
    }

    public private(set) var history: [DailyDoseRecord]
    private var recentWindow: [EnergySample] = []
    private let leqWindowSeconds: Double = 300.0 // 5-minute rolling Leq

    public init(history: [DailyDoseRecord] = []) {
        self.history = history
    }

    /// Returns allowable exposure duration in seconds at a constant A-weighted level `splDBA`.
    /// Returns `.infinity` below the 70 dBA WHO safe threshold; clamps extreme SPL to prevent underflow.
    public static func allowableSeconds(at splDBA: Double) -> Double {
        guard splDBA.isFinite else { return .infinity }
        guard splDBA >= integrationThresholdDBA else { return .infinity }
        let clamped = min(splDBA, 160.0)
        return max(criterionDurationSeconds * pow(2.0, (criterionLevelDBA - clamped) / exchangeRateDB), 1e-6)
    }

    /// Computes incremental daily dose percentage for `durationSeconds` at `splDBA`.
    public static func doseDeltaPercent(splDBA: Double, durationSeconds: Double) -> Double {
        guard durationSeconds.isFinite, durationSeconds > 0, splDBA.isFinite, splDBA >= integrationThresholdDBA else {
            return 0.0
        }
        let allowed = allowableSeconds(at: splDBA)
        guard allowed.isFinite, allowed > 0 else { return 0.0 }
        return (durationSeconds / allowed) * 100.0
    }

    /// Records a live non-silent listening interval.
    public mutating func record(
        splDBA: Double,
        durationSeconds: Double,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard durationSeconds.isFinite, durationSeconds > 0, splDBA.isFinite, splDBA > 10.0 else { return }
        let safeSPL = min(splDBA, 160.0)

        let key = Self.dayKey(for: now, calendar: calendar)
        let energy = durationSeconds * pow(10.0, safeSPL / 10.0)
        let deltaDose = Self.doseDeltaPercent(splDBA: safeSPL, durationSeconds: durationSeconds)

        if let idx = history.firstIndex(where: { $0.dayKey == key }) {
            history[idx].dosePercent += deltaDose
            history[idx].activeSeconds += durationSeconds
            history[idx].peakSPL = max(history[idx].peakSPL, safeSPL)
            history[idx].energySum += energy
        } else {
            let rec = DailyDoseRecord(
                dayKey: key,
                dosePercent: deltaDose,
                activeSeconds: durationSeconds,
                peakSPL: safeSPL,
                energySum: energy
            )
            history.append(rec)
            pruneOldRecords(keepDays: 7)
        }

        recentWindow.append(EnergySample(timestamp: now, duration: durationSeconds, energy: energy))
        let cutoff = now.addingTimeInterval(-leqWindowSeconds)
        recentWindow.removeAll { $0.timestamp < cutoff || $0.timestamp > now.addingTimeInterval(5.0) }
    }

    /// Today's record (or an empty record if no listening has occurred today).
    public func todayRecord(now: Date = Date(), calendar: Calendar = .current) -> DailyDoseRecord {
        let key = Self.dayKey(for: now, calendar: calendar)
        return history.first(where: { $0.dayKey == key }) ?? DailyDoseRecord(dayKey: key)
    }

    /// Rolling 5-minute energy-equivalent average level (dBA), or `nil` if no recent active audio.
    public func rolling5MinLeq(now: Date = Date()) -> Double? {
        let cutoff = now.addingTimeInterval(-leqWindowSeconds)
        let futureLimit = now.addingTimeInterval(5.0)
        var totalDur = 0.0
        var totalEnergy = 0.0
        for s in recentWindow where s.timestamp >= cutoff && s.timestamp <= futureLimit {
            totalDur += s.duration
            totalEnergy += s.energy
        }
        guard totalDur >= 0.5, totalEnergy > 0 else { return nil }
        return 10.0 * log10(totalEnergy / totalDur)
    }

    /// Remaining safe exposure seconds today if continuing at `currentSPL`.
    public func remainingSafeSeconds(at currentSPL: Double, now: Date = Date(), calendar: Calendar = .current) -> Double {
        let remainingFraction = max(0.0, 1.0 - (todayRecord(now: now, calendar: calendar).dosePercent / 100.0))
        if remainingFraction <= 0.0 { return 0.0 }
        let allowed = Self.allowableSeconds(at: currentSPL)
        if !allowed.isFinite { return .infinity }
        return allowed * remainingFraction
    }

    /// Average daily dose across the last 7 recorded days (0 if none).
    public var sevenDayAverageDosePercent: Double {
        guard !history.isEmpty else { return 0.0 }
        let sum = history.reduce(0.0) { $0 + $1.dosePercent }
        return sum / Double(history.count)
    }

    /// Clears today's accumulated dose and 5-minute Leq window.
    public mutating func resetToday(now: Date = Date(), calendar: Calendar = .current) {
        let key = Self.dayKey(for: now, calendar: calendar)
        history.removeAll { $0.dayKey == key }
        recentWindow.removeAll()
    }

    private mutating func pruneOldRecords(keepDays: Int) {
        history.sort { $0.dayKey < $1.dayKey }
        if history.count > keepDays {
            history.removeFirst(history.count - keepDays)
        }
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Formats a remaining safe duration concisely (e.g., ">24h", "6h 15m", "42m", "0m (Limit)").
    public static func formatDuration(_ seconds: Double) -> String {
        if !seconds.isFinite || seconds >= 24.0 * 3600.0 {
            return ">24h safe"
        }
        if seconds <= 0.0 {
            return "Daily limit reached"
        }
        let totalMinutes = Int(round(seconds / 60.0))
        if totalMinutes < 60 {
            return "\(max(totalMinutes, 1))m left"
        }
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return m == 0 ? "\(h)h left" : "\(h)h \(m)m left"
    }
}
