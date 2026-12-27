import Foundation
import Observation

/// Reading time and amount, per day. Kept in a small JSON file beside the library.
///
/// - Amount: characters the feed moved past (a book's place moving forward) that were read,
///   not skimmed (`ReadingExposure`). A move of more than `largestStep` characters at once is a
///   jump, not reading, and is not counted.
/// - Time: the time between two such moves, when the gap is at most `idleGap` and the move
///   has read text. The first move after a pause adds no time, so time with the app open but
///   unused is not counted; a skimmed move adds no time either.
/// - Speed: measured only from reading recorded with the skim filter (`speedSeconds`,
///   `speedCharacters`), so older reading, which counted skimming, does not change it.
@MainActor
@Observable
final class ReadingStats {
    struct Day: Codable, Equatable, Sendable {
        /// Local date, "2026-11-04".
        var day: String
        var seconds: Double
        var characters: Int
        /// Characters of steps that came with time (not the first step after a pause).
        var timedCharacters: Int = 0
        /// Reading time and timed characters recorded with the skim filter: the speed is
        /// `speedCharacters` over `speedSeconds`.
        var speedSeconds: Double = 0
        var speedCharacters: Int = 0
        /// Characters the feed moved past too fast to read. Not in `characters`.
        var skimmedCharacters: Int = 0

        init(day: String, seconds: Double, characters: Int, timedCharacters: Int = 0,
             speedSeconds: Double = 0, speedCharacters: Int = 0, skimmedCharacters: Int = 0) {
            self.day = day
            self.seconds = seconds
            self.characters = characters
            self.timedCharacters = timedCharacters
            self.speedSeconds = speedSeconds
            self.speedCharacters = speedCharacters
            self.skimmedCharacters = skimmedCharacters
        }

        /// Files from earlier versions lack the newer fields: they read as 0.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            day = try container.decode(String.self, forKey: .day)
            seconds = try container.decode(Double.self, forKey: .seconds)
            characters = try container.decode(Int.self, forKey: .characters)
            timedCharacters = try container.decodeIfPresent(Int.self, forKey: .timedCharacters) ?? 0
            speedSeconds = try container.decodeIfPresent(Double.self, forKey: .speedSeconds) ?? 0
            speedCharacters = try container.decodeIfPresent(Int.self, forKey: .speedCharacters) ?? 0
            skimmedCharacters = try container.decodeIfPresent(Int.self, forKey: .skimmedCharacters) ?? 0
        }
    }

    /// Longest gap between two reading steps that still counts as reading.
    static let idleGap: TimeInterval = 120
    /// Largest single step that counts as reading.
    static let largestStep = 20_000
    /// Speed used until there is enough reading to measure: about 200 words a minute.
    static let defaultCharactersPerMinute: Double = 1_200
    /// Reading time needed before the measured speed is used.
    static let minimumMeasuredSeconds: Double = 600
    /// Characters per word, for word counts shown to the reader.
    static let charactersPerWord: Double = 6

    private(set) var days: [Day] = []

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var calendar: Calendar
    @ObservationIgnored private var lastStep: Date?
    @ObservationIgnored private var unsavedSteps = 0

    nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("ReadingStats.json")
    }

    /// Where a stats file that could not be read is kept.
    nonisolated static func keptURL(for fileURL: URL) -> URL {
        fileURL.deletingPathExtension().appendingPathExtension("damaged.json")
    }

    /// `fileURL` nil keeps the stats in memory only (tests, UI tests).
    init(fileURL: URL? = ReadingStats.defaultURL, calendar: Calendar = .current) {
        self.fileURL = fileURL
        self.calendar = calendar
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        if let data = try? Data(contentsOf: fileURL), let read = try? JSONDecoder().decode([Day].self, from: data) {
            days = read.sorted { $0.day < $1.day }
        } else {
            // The next save would write over a file that cannot be read: keep it aside.
            let kept = Self.keptURL(for: fileURL)
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: fileURL, to: kept)
        }
    }

    // MARK: Recording

    /// The feed moved forward by `characters` at `date`, of which `readCharacters` were read
    /// (nil: all of them). Skimmed characters are not counted, and a step with nothing read
    /// adds no time.
    func record(characters: Int, readCharacters: Int? = nil, at date: Date = .now) {
        guard characters > 0, characters <= Self.largestStep else { return }
        let read = min(max(readCharacters ?? characters, 0), characters)
        var seconds: Double = 0
        if let lastStep, read > 0 {
            let gap = date.timeIntervalSince(lastStep)
            if gap > 0, gap <= Self.idleGap { seconds = gap }
        }
        lastStep = date
        let key = dayKey(date)
        let timed = seconds > 0 ? read : 0
        let index: Int
        if let found = days.lastIndex(where: { $0.day == key }) {
            index = found
        } else {
            days.append(Day(day: key, seconds: 0, characters: 0))
            days.sort { $0.day < $1.day }
            index = days.lastIndex { $0.day == key } ?? days.count - 1
        }
        days[index].seconds += seconds
        days[index].characters += read
        days[index].timedCharacters += timed
        days[index].speedSeconds += seconds
        days[index].speedCharacters += timed
        days[index].skimmedCharacters += characters - read
        // Written when the feed stops moving (`saveIfNeeded`) or on pause, never during a
        // swipe.
        unsavedSteps += 1
    }

    /// The reader stopped (app in the background, another tab). The next step adds no time.
    func pause() {
        lastStep = nil
        save()
    }

    /// Writes the file when steps were recorded since the last write.
    func saveIfNeeded() {
        if unsavedSteps > 0 { save() }
    }

    func save() {
        unsavedSteps = 0
        guard let fileURL, let data = try? JSONEncoder().encode(days) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Puts back the days of a backup. A day that is here too keeps the record with more
    /// reading, so a second restore adds nothing. Days that make no sense (a damaged file) are
    /// left out.
    func restore(_ saved: [Day]) {
        for day in saved where Self.isPossible(day) {
            if let index = days.firstIndex(where: { $0.day == day.day }) {
                if (day.seconds, day.characters) > (days[index].seconds, days[index].characters) { days[index] = day }
            } else {
                days.append(day)
            }
        }
        days.sort { $0.day < $1.day }
        save()
    }

    private static func isPossible(_ day: Day) -> Bool {
        let counts = 0...100_000_000
        let seconds = 0.0...90_000.0 // A day with the clock change has 25 hours.
        return day.day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
            && seconds.contains(day.seconds) && seconds.contains(day.speedSeconds)
            && [day.characters, day.timedCharacters, day.speedCharacters, day.skimmedCharacters].allSatisfy { counts.contains($0) }
    }

    // MARK: Questions

    var totalSeconds: Double { days.reduce(0) { $0 + $1.seconds } }
    var totalCharacters: Int { days.reduce(0) { $0 + $1.characters } }

    /// Measured speed, or nil while there is less than `minimumMeasuredSeconds` of reading
    /// recorded with the skim filter.
    var measuredCharactersPerMinute: Double? {
        let seconds = days.reduce(0) { $0 + $1.speedSeconds }
        guard seconds >= Self.minimumMeasuredSeconds else { return nil }
        let characters = days.reduce(0) { $0 + $1.speedCharacters }
        return characters > 0 ? Double(characters) / (seconds / 60) : nil
    }

    var charactersPerMinute: Double { measuredCharactersPerMinute ?? Self.defaultCharactersPerMinute }

    var wordsPerMinute: Int { Int((charactersPerMinute / Self.charactersPerWord).rounded()) }

    /// Reading time for `characters` at the reader's speed.
    func timeToRead(characters: Int) -> TimeInterval {
        Double(max(0, characters)) / charactersPerMinute * 60
    }

    func day(_ date: Date) -> Day {
        let key = dayKey(date)
        return days.last { $0.day == key } ?? Day(day: key, seconds: 0, characters: 0)
    }

    /// The `count` days up to and including `date`, oldest first, with empty days filled in.
    func lastDays(_ count: Int, until date: Date = .now) -> [(date: Date, day: Day)] {
        let today = calendar.startOfDay(for: date)
        return (0..<count).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (date, day(date))
        }
    }

    /// Seconds and characters in the 7 days up to and including `date`.
    func week(until date: Date = .now) -> Day {
        let days = lastDays(7, until: date).map(\.day)
        return Day(
            day: "week",
            seconds: days.reduce(0) { $0 + $1.seconds },
            characters: days.reduce(0) { $0 + $1.characters },
            timedCharacters: days.reduce(0) { $0 + $1.timedCharacters },
            speedSeconds: days.reduce(0) { $0 + $1.speedSeconds },
            speedCharacters: days.reduce(0) { $0 + $1.speedCharacters },
            skimmedCharacters: days.reduce(0) { $0 + $1.skimmedCharacters }
        )
    }

    /// Days in a row with reading, ending today, or yesterday when today has none yet.
    func streak(until date: Date = .now) -> Int {
        let read = Set(days.filter { $0.characters > 0 }.map(\.day))
        var current = calendar.startOfDay(for: date)
        if !read.contains(dayKey(current)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: current) else { return 0 }
            current = yesterday
        }
        var count = 0
        while read.contains(dayKey(current)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: current) else { break }
            current = previous
        }
        return count
    }

    private func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: Formatting

    /// "about 3 h 20 min", rounded to 5 minutes (1 minute under 10 minutes).
    nonisolated static func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = seconds / 60
        let step: Double = minutes < 10 ? 1 : 5
        let rounded = max(1, (minutes / step).rounded() * step)
        let hours = Int(rounded) / 60
        let rest = Int(rounded) % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// Time spent reading: "0 min", "45 min", "2 h 5 min" (not rounded to 5).
    nonisolated static func formatReadingTime(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        if hours == 0 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min"
    }
}
