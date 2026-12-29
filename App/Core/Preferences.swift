import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import Observation
import UIKit

@MainActor @Observable
final class Preferences {
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let isolated: Bool
    @ObservationIgnored private var library = "original"
    @ObservationIgnored private var loading = false
    var changelogKey: String { isolated ? scoped("noop.lastSeenChangelogVersion") : "noop.lastSeenChangelogVersion" }
    private var key: String { scoped("noop3.preferences.v1") }

    func scoped(_ name: String) -> String {
        library == "original" ? name : name + ".library." + library
    }
    var value: Personalization {
        didSet {
            guard !loading, oldValue != value else { return }
            do { defaults.set(try PropertyListEncoder().encode(value), forKey: key) }
            catch { saveFailed = true }
        }
    }
    private(set) var saveFailed = false
    var clockDisplay: ClockDisplay {
        didSet { defaults.set(clockDisplay.rawValue, forKey: ClockDisplay.key) }
    }
    @ObservationIgnored private var portraitTask: Task<Void, Never>?
    private(set) var portrait: UIImage?
    var avatar: Data? {
        didSet {
            guard avatar != oldValue else { return }
            if !loading { defaults.set(avatar, forKey: scoped("profile.avatarImageData")) }
            preparePortrait()
        }
    }

    /// Share one decoded thumbnail across the header and both profile screens.
    private func preparePortrait() {
        portraitTask?.cancel()
        portrait = nil
        guard let avatar else { portraitTask = nil; return }
        portraitTask = Task { [weak self] in
            let image = await Self.thumbnail(avatar)
            if !Task.isCancelled { self?.portrait = image }
        }
    }

    nonisolated static func thumbnail(_ data: Data) async -> UIImage? {
        guard !Task.isCancelled, let image = UIImage(data: data) else { return nil }
        return await image.byPreparingThumbnail(ofSize: CGSize(width: 320, height: 320))
    }

    private static var disconnected: Personalization {
        var value = Personalization()
        value.autoConnect = false
        return value
    }

    init(_ defaults: UserDefaults, isolated: Bool = false) {
        self.defaults = defaults
        self.isolated = isolated
        clockDisplay = ClockDisplay(defaults: defaults)
        if isolated { library = "isolated" }
        let suffix = isolated ? ".library.isolated" : ""
        if let record = defaults.object(forKey: "noop3.preferences.v1" + suffix) {
            do { value = try Self.decode(record) }
            catch {
                // Once this device has 3.0 settings, a damaged record must never
                // reactivate a previously disabled permission from 2.0.4.
                value = Self.disconnected
                saveFailed = true
            }
        } else if isolated {
            value = Self.disconnected
        } else { value = .previous(in: defaults) }
        if !isolated && !saveFailed { value.adoptLegacyFeatures(in: defaults) }
        avatar = defaults.data(forKey: "profile.avatarImageData" + suffix)
        preparePortrait()
    }

    /// A distinct restored library gets its own sharing choices. Preserve only
    /// the iPhone's own goals, display preferences and wake schedule on entry.
    /// Never use preferences supplied by the archive.
    func selectLibrary(_ id: String) {
        guard !isolated, library != id else { return }
        loading = true
        defer { loading = false }
        let original = value
        library = id
        avatar = defaults.data(forKey: scoped("profile.avatarImageData"))
        if let record = defaults.object(forKey: key) {
            do { value = try Self.decode(record) }
            catch { value = Self.disconnected; saveFailed = true }
        } else if id == "original" {
            value = .previous(in: defaults)
        } else {
            var clean = Personalization()
            clean.onboardingComplete = original.onboardingComplete
            clean.units = original.units
            clean.tiles = original.tiles
            clean.showCoach = original.showCoach
            clean.useBars = original.useBars
            clean.sleepGoal = original.sleepGoal
            clean.stepGoal = original.stepGoal
            clean.autoConnect = false
            clean.phoneBackup = original.phoneBackup
            clean.alarms = original.alarms
            value = clean
        }
        if id == "original", !saveFailed { value.adoptLegacyFeatures(in: defaults) }
    }

    private static func decode(_ record: Any) throws -> Personalization {
        guard let data = record as? Data else { throw CocoaError(.coderReadCorrupt) }
        let decoder = PropertyListDecoder()
        do { return try decoder.decode(Personalization.self, from: data) }
        catch DecodingError.keyNotFound {
            // Retain older choices on additive changes. Merge only missing fields.
            typealias Dictionary = [String: Any]
            func overlay(_ stored: Dictionary, on template: Dictionary) -> Dictionary {
                template.merging(stored) { old, value in
                    if let base = old as? Dictionary, let next = value as? Dictionary {
                        return overlay(next, on: base)
                    }
                    return value
                }
            }
            let base = try PropertyListEncoder().encode(disconnected)
            guard let fallback = try PropertyListSerialization.propertyList(from: base, format: nil) as? Dictionary,
                  let stored = try PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary else {
                throw CocoaError(.coderReadCorrupt)
            }
            let upgraded = try PropertyListSerialization.data(fromPropertyList: overlay(stored, on: fallback),
                                                             format: .binary, options: 0)
            return try decoder.decode(Personalization.self, from: upgraded)
        }
    }

    func options(day: Date, clock: DayClock, source: String, resting: Double?) -> DailyOptions {
        // Each prospective model has its own adoption date, including after
        // restored-library selection. Delayed packets must not backfill old gaps.
        let key = scoped("noop3.modelStart.\(MetricsEngine.modelID).\(source)")
        let adoption: String
        if let prior = defaults.string(forKey: key) {
            adoption = prior
        } else {
            let firstUse = clock.key(day)
            let earlier = defaults.string(forKey: scoped("noop3.scoringStart.\(source)"))
            adoption = max(firstUse, earlier ?? firstUse)
            defaults.set(adoption, forKey: key)
        }
        let profile = AthleteProfile(age: value.years(on: day, clock: clock).map(Double.init),
                        maximumHR: value.hrMax.map(Double.init), restingHR: resting,
                        weightKg: value.weight, heightCm: value.height,
                        sex: AthleteProfile.Sex(rawValue: value.sex) ?? .unspecified, sleepGoalMinutes: Double(value.sleepGoal), waistCm: value.waist)
        return DailyOptions(profile: profile, clock: clock, ticksPerStep: value.ticksPerStep,
                            modelStart: adoption, baselineReset: value.baselineReset, personalStress: value.personalStress)
    }
}
