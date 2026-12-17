import Foundation
import Combine

/// How the Calendar tab presents its data. Persisted as the raw value under
/// `SettingsKey.calendarViewMode`.
enum CalendarViewMode: String, CaseIterable, Identifiable {
    case list = "List"
    case month = "Month"

    var id: String { rawValue }

    static func from(_ rawValue: String?) -> CalendarViewMode {
        guard let rawValue, let mode = CalendarViewMode(rawValue: rawValue) else { return .list }
        return mode
    }
}

/// What a calendar entry represents. Sports are a genuinely different shape —
/// live fixtures rather than a followed title's episode guide — so they are
/// fetched and filtered separately.
enum CalendarKind: String, Hashable {
    case series, movie, sport
}

/// Calendar tab filter. Shows is the default because the tab began as an
/// episode guide for followed series.
enum CalendarFilter: String, CaseIterable, Identifiable {
    case shows, movies, sports

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shows:  return L10n.string("calendar_filter_shows", fallback: "Shows")
        case .movies: return L10n.string("calendar_filter_movies", fallback: "Movies")
        case .sports: return L10n.string("calendar_filter_sports", fallback: "Sports")
        }
    }

    var kind: CalendarKind {
        switch self {
        case .shows:  return .series
        case .movies: return .movie
        case .sports: return .sport
        }
    }
}

/// A single dated row entry: an episode of a followed series, or a movie
/// release. Built from add-on metadata the app already fetches, so the Calendar
/// needs no extra account or API key.
struct CalendarEntry: Identifiable, Hashable {
    let id: String
    let metaId: String
    /// Type to hand back to details routing (`series` / `movie`).
    let type: String
    let title: String
    let posterUrl: String?
    /// Episode still when the add-on supplies one; falls back to the show's
    /// backdrop, then its poster.
    let imageUrl: String?
    /// Show backdrop, used by the hero behind the Calendar.
    let backdropUrl: String?
    let logoUrl: String?
    let overview: String?
    let season: Int?
    let episode: Int?
    let episodeTitle: String?
    /// `yyyy-MM-dd` in the release's own calendar day. Grouping key.
    let dayKey: String
    let kind: CalendarKind
    /// Sport fixtures carry their competition ("Football", "Fight") for grouping.
    var sportGenre: String? = nil
    /// True for a fixture the add-on reports as in progress right now.
    var isLiveNow: Bool = false
    /// A fixture's kick-off, so a day of matches reads in order of play.
    var startsAt: Date? = nil
    /// An episode's release as its add-on gives it, time and all.
    var released: String? = nil

    var isMovie: Bool { kind == .movie }

    /// `S01E05`, or nil for movies and for episodes missing numbering.
    var episodeCode: String? {
        guard let season, let episode else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }
}

/// One day's worth of entries.
struct CalendarDay: Identifiable, Hashable {
    /// `yyyy-MM-dd`.
    let id: String
    let entries: [CalendarEntry]
}

/// Builds an upcoming-releases calendar from the titles the user actually
/// follows: everything in the Library plus anything in Continue Watching.
///
/// Deliberately local-first — it reuses `CatalogRepository.getMetadata`, so it
/// works against whatever add-ons are installed and needs no Trakt/Simkl/TMDB
/// credentials. Titles the user has not saved never appear.
@MainActor
final class CalendarViewModel: ObservableObject {
    /// Every entry kept in memory, keyed by day. Month browsing reads straight
    /// from this, so paging back and forward costs no extra network work.
    @Published private(set) var entriesByDay: [String: [CalendarEntry]] = [:]

    /// Kept apart by source. `load()` replaces the Library-derived set on every
    /// Calendar appearance, and merging everything into one store meant that
    /// pass silently wiped the sports fixtures and upcoming movies.
    private var libraryDays: [String: [CalendarEntry]] = [:]
    private var sportsDays: [String: [CalendarEntry]] = [:]
    private var upcomingMovieDays: [String: [CalendarEntry]] = [:]

    /// Recombines the three sources. Library entries win on a duplicate title:
    /// they carry the user's own artwork and metadata.
    private func rebuildEntries() {
        var merged = libraryDays
        for source in [sportsDays, upcomingMovieDays] {
            for (day, entries) in source {
                var existing = merged[day] ?? []
                let knownIds = Set(existing.map(\.id))
                let knownMovieMetaIds = Set(
                    existing.filter { $0.kind == .movie }.map(\.metaId)
                )
                existing.append(contentsOf: entries.filter { entry in
                    guard !knownIds.contains(entry.id) else { return false }
                    if entry.kind == .movie, knownMovieMetaIds.contains(entry.metaId) { return false }
                    return true
                })
                merged[day] = existing
            }
        }
        entriesByDay = merged
    }
    /// Independently toggleable, so any combination is possible. Persisted per
    /// profile so the choice survives relaunches.
    @Published var filters: Set<CalendarFilter> = CalendarViewModel.loadFilters() {
        didSet {
            guard oldValue != filters else { return }
            Self.saveFilters(filters)
            fetchForSelectedFilters()
        }
    }

    /// Kinds currently on screen.
    var activeKinds: Set<CalendarKind> { Set(filters.map(\.kind)) }

    /// Toggle. Every filter may be switched off: an empty calendar is a valid
    /// thing to ask for, and the page says so rather than looking broken.
    func toggle(_ option: CalendarFilter) {
        var updated = filters
        if updated.contains(option) {
            updated.remove(option)
        } else {
            updated.insert(option)
        }
        filters = updated
    }

    /// Competition narrowing the Sports filter, or nil for all of them.
    /// Persisted per profile so the choice survives relaunches.
    @Published var selectedSportGenre: String? = CalendarViewModel.loadSelectedSportGenre() {
        didSet {
            guard oldValue != selectedSportGenre else { return }
            Self.saveSelectedSportGenre(selectedSportGenre)
        }
    }

    /// Every competition present in the loaded fixtures. Comes from the fixtures
    /// themselves rather than a fixed list, so it follows whatever the installed
    /// add-ons publish.
    var availableSportGenres: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entries in sportsDays.values {
            for entry in entries {
                guard let genre = entry.sportGenre, !genre.isEmpty else { continue }
                if seen.insert(genre).inserted { result.append(genre) }
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Kind filter plus, for fixtures, the chosen competition.
    private func matches(_ entry: CalendarEntry) -> Bool {
        guard activeKinds.contains(entry.kind) else { return false }
        guard entry.kind == .sport, let wanted = selectedSportGenre else { return true }
        return entry.sportGenre == wanted
    }

    private static let selectedSportGenreKey =
        "nuvio.tv.settings.layout.calendarSportGenre"

    private static func loadSelectedSportGenre() -> String? {
        guard let raw = ProfileSettings.current.string(forKey: selectedSportGenreKey),
              !raw.isEmpty else { return nil }
        return raw
    }

    private static func saveSelectedSportGenre(_ genre: String?) {
        ProfileSettings.current.set(genre ?? "", forKey: selectedSportGenreKey)
    }

    private func fetchForSelectedFilters() {
        if filters.contains(.sports), !hasLoadedSports {
            Task { await loadSports() }
        }
        if filters.contains(.movies), !hasLoadedUpcomingMovies {
            Task { await loadUpcomingMovies() }
        }
    }

    private static let filtersKey = "nuvio.tv.settings.layout.calendarFilters"

    private static func loadFilters() -> Set<CalendarFilter> {
        // No stored value at all is first run, which defaults to Shows. A stored
        // *empty* value is the user having switched everything off, and has to
        // survive a relaunch rather than snapping back to the default.
        guard let raw = ProfileSettings.current.string(forKey: filtersKey) else { return [.shows] }
        if raw.isEmpty { return [] }
        return Set(raw.split(separator: ",").compactMap { CalendarFilter(rawValue: String($0)) })
    }

    private static func saveFilters(_ filters: Set<CalendarFilter>) {
        let raw = filters.map(\.rawValue).sorted().joined(separator: ",")
        ProfileSettings.current.set(raw, forKey: filtersKey)
    }
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingSports = false
    @Published private(set) var isLoadingMovies = false
    private var hasLoadedSports = false
    private var hasLoadedUpcomingMovies = false
    /// True once a load has finished, so the view can tell "still loading"
    /// apart from "genuinely nothing scheduled".
    @Published private(set) var hasLoaded = false

    /// How far back recently-aired episodes stay visible in **list** mode.
    static let pastWindowDays = 7
    /// How far ahead list mode looks.
    static let futureWindowDays = 90
    /// How much either side is retained for **month** browsing. A series'
    /// episode guide arrives whole, so keeping a wider span costs only memory
    /// and lets the user page through months without refetching.
    static let archiveWindowDays = 420
    /// Metadata fetches in flight at once. Each is one add-on HTTP request and
    /// a cold Library can hold dozens of titles.
    private static let maxConcurrentFetches = 6

    private let repository: CatalogRepository
    private var libraryObserver: NSObjectProtocol?
    private var fixtureArtObserver: NSObjectProtocol?
    private var loadGeneration = 0

    init(repository: CatalogRepository = CinemetaCatalogRepository()) {
        self.repository = repository
        fetchForSelectedFilters()
        libraryObserver = NotificationCenter.default.addObserver(
            forName: LibraryStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.load() }
        }
        // Omni's fixtures come without pictures; the app draws each match's
        // art, and the Sports days are rebuilt as the pictures arrive.
        if AppEdition.isPublic {
            fixtureArtObserver = NotificationCenter.default.addObserver(
                forName: FixtureArtwork.artDrawnNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.hasLoadedSports else { return }
                    await self.loadSports()
                }
            }
        }
    }

    deinit {
        if let libraryObserver {
            NotificationCenter.default.removeObserver(libraryObserver)
        }
        if let fixtureArtObserver {
            NotificationCenter.default.removeObserver(fixtureArtObserver)
        }
    }

    // MARK: - Projections

    /// Day-grouped entries for list mode: recent past through the near future.
    var days: [CalendarDay] {
        let lower = CalendarDayKey.dayKey(offsetFromToday: -Self.pastWindowDays)
        let upper = CalendarDayKey.dayKey(offsetFromToday: Self.futureWindowDays)
        return entriesByDay
            .filter { $0.key >= lower && $0.key <= upper }
            .compactMap { key, value -> CalendarDay? in
                let matching = value.filter { matches($0) }
                return matching.isEmpty ? nil : CalendarDay(id: key, entries: matching)
            }
            .sorted { $0.id < $1.id }
    }

    /// Entries on one calendar day, for the month grid.
    func entries(on dayKey: String) -> [CalendarEntry] {
        (entriesByDay[dayKey] ?? []).filter { matches($0) }
    }

    /// Whether anything at all is scheduled in the given month, so the grid can
    /// hint that paging further is worthwhile.
    func hasEntries(inMonthPrefix prefix: String) -> Bool {
        entriesByDay.contains { key, value in
            key.hasPrefix(prefix) && value.contains { matches($0) }
        }
    }

    /// The titles worth asking about: Library first (explicit intent), then any
    /// Continue Watching entry not already covered.
    private func followedTitles() -> [(id: String, type: String, meta: NuvioMeta)] {
        var seen: Set<String> = []
        var result: [(id: String, type: String, meta: NuvioMeta)] = []

        func append(_ meta: NuvioMeta) {
            let key = "\(meta.id)|\(meta.type)"
            guard seen.insert(key).inserted else { return }
            result.append((id: meta.id, type: meta.type, meta: meta))
        }

        for item in LibraryStore.items() { append(item.meta) }
        for item in ContinueWatchingStore.items() { append(item.meta) }
        return result
    }

    func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true

        let titles = followedTitles()
        guard !titles.isEmpty else {
            libraryDays = [:]
            rebuildEntries()
            isLoading = false
            hasLoaded = true
            return
        }

        let lowerBound = CalendarDayKey.dayKey(offsetFromToday: -Self.archiveWindowDays)
        let upperBound = CalendarDayKey.dayKey(offsetFromToday: Self.archiveWindowDays)
        let repository = self.repository

        let collected: [CalendarEntry] = await withTaskGroup(
            of: [CalendarEntry].self
        ) { group in
            var index = 0
            var entries: [CalendarEntry] = []

            func addTask(for title: (id: String, type: String, meta: NuvioMeta)) {
                group.addTask {
                    await Self.entries(
                        for: title.meta,
                        id: title.id,
                        type: title.type,
                        repository: repository,
                        lowerBound: lowerBound,
                        upperBound: upperBound
                    )
                }
            }

            while index < min(Self.maxConcurrentFetches, titles.count) {
                addTask(for: titles[index])
                index += 1
            }

            for await produced in group {
                entries.append(contentsOf: produced)
                if index < titles.count {
                    addTask(for: titles[index])
                    index += 1
                }
            }
            return entries
        }

        // A newer load started while this one was in flight.
        guard generation == loadGeneration else { return }

        libraryDays = Self.group(collected)
        rebuildEntries()
        isLoading = false
        hasLoaded = true
        #if os(iOS) || os(macOS)
        EpisodeReminders.calendarDidLoad(self)
        #endif
    }

    /// Followed shows' episodes from today through the next `days`, soonest
    /// first, for the new-episode alerts.
    func upcomingEpisodes(days: Int) -> [CalendarEntry] {
        let today = CalendarDayKey.dayKey(offsetFromToday: 0)
        let last = CalendarDayKey.dayKey(offsetFromToday: days)
        return libraryDays
            .filter { $0.key >= today && $0.key <= last }
            .sorted { $0.key < $1.key }
            .flatMap { $0.value.filter { $0.kind == .series } }
    }



    // MARK: - Upcoming movies

    /// Catalog ids/names that mean "not out yet, or only just out".
    private static let upcomingCatalogHints = [
        "upcoming", "coming soon", "comingsoon", "in theaters", "in theatres",
        "now playing", "now_playing", "latest release", "new release"
    ]

    /// Builds a "coming soon" movie schedule from installed add-on catalogs.
    ///
    /// Library movies alone are far too thin — a movie has to already be saved
    /// *and* unreleased to appear. Add-ons that aggregate release calendars
    /// (verified: an "Upcoming" catalog returning 50 titles with full
    /// `released` timestamps) give a real schedule without needing a Rotten
    /// Tomatoes or IMDb key of our own. Titles route to the normal details
    /// page, so a stream attaches automatically once one exists.
    func loadUpcomingMovies() async {
        guard !isLoadingMovies else { return }
        isLoadingMovies = true
        defer { isLoadingMovies = false }

        let catalogs = await repository.availableAddonCatalogs().filter { option in
            guard option.type.lowercased() == "movie" else { return false }
            let haystack = "\(option.catalogId) \(option.catalogName)".lowercased()
            return Self.upcomingCatalogHints.contains { haystack.contains($0) }
        }
        guard !catalogs.isEmpty else { hasLoadedUpcomingMovies = true; return }

        let repository = self.repository
        let lower = CalendarDayKey.dayKey(offsetFromToday: -Self.archiveWindowDays)
        let upper = CalendarDayKey.dayKey(offsetFromToday: Self.archiveWindowDays)

        let collected: [CalendarEntry] = await withTaskGroup(of: [CalendarEntry].self) { group in
            var index = 0
            var out: [CalendarEntry] = []

            func addTask(_ option: AddonCatalogOption) {
                group.addTask {
                    guard let page = try? await repository.browseCatalog(
                        addonId: option.addonId,
                        contentType: option.type,
                        catalogId: option.catalogId,
                        skip: 0,
                        genre: nil
                    ) else { return [] }
                    return page.items.compactMap { meta in
                        guard let day = CalendarDayKey.dayKey(from: meta.released),
                              day >= lower, day <= upper else { return nil }
                        return CalendarEntry(
                            id: "upcoming|\(meta.id)",
                            metaId: meta.id,
                            type: meta.type,
                            title: meta.name,
                            posterUrl: meta.posterUrl,
                            imageUrl: meta.backgroundUrl ?? meta.posterUrl,
                            backdropUrl: meta.backgroundUrl,
                            logoUrl: meta.logoUrl,
                            overview: meta.description,
                            season: nil,
                            episode: nil,
                            episodeTitle: nil,
                            dayKey: day,
                            kind: .movie
                        )
                    }
                }
            }

            while index < min(Self.maxConcurrentFetches, catalogs.count) {
                addTask(catalogs[index]); index += 1
            }
            for await produced in group {
                out.append(contentsOf: produced)
                if index < catalogs.count { addTask(catalogs[index]); index += 1 }
            }
            return out
        }

        upcomingMovieDays = Self.group(collected)
        rebuildEntries()
        hasLoadedUpcomingMovies = true
    }

    // MARK: - Sports fixtures

    /// Loads dated fixtures from every installed add-on that publishes `sport`
    /// catalogs (football, fight, basketball, rugby, cricket, motor sports …).
    ///
    /// Unlike shows and movies these are not tied to the user's Library — they
    /// are a live schedule — so they load on demand the first time Sports is
    /// selected rather than on every Calendar visit.
    func loadSports() async {
        guard !isLoadingSports else { return }
        isLoadingSports = true
        defer { isLoadingSports = false }

        let catalogs = await repository.availableAddonCatalogs()
            .filter { $0.type.lowercased() == "sport" || $0.type.lowercased() == "sports" }
        // Omni has no sports add-ons: its fixtures come from ESPN's
        // scoreboards, and each page offers the viewer's own matching IPTV
        // channels.
        var scheduled: [CalendarEntry] = []
        if AppEdition.isPublic {
            // Match art is drawn for the next three days only, soonest (and
            // live) first: a week of every competition is several hundred
            // matches, and in listing order tonight's waited behind them.
            let soon = Date().addingTimeInterval(72 * 3600)
            let fixtures = await SportsSchedule.fixtures()
                .map { item in (item, FixtureTime.parse(item.meta.releaseInfo ?? "") ?? .distantPast) }
                .sorted { $0.1 < $1.1 }
            scheduled = fixtures.compactMap { item, start in
                Self.sportEntry(
                    from: start < soon ? FixtureArtwork.decorated(item.meta) : item.meta,
                    catalog: AddonCatalogOption(
                        addonId: "omni.sports", addonName: "Fixtures", type: "sport",
                        catalogId: item.league.id, catalogName: item.league.name
                    )
                )
            }
        }
        guard !catalogs.isEmpty else {
            sportsDays = Self.group(scheduled)
            rebuildEntries()
            hasLoadedSports = true
            return
        }

        let repository = self.repository
        let collected: [CalendarEntry] = await withTaskGroup(of: [CalendarEntry].self) { group in
            var index = 0
            var out: [CalendarEntry] = []

            func addTask(_ option: AddonCatalogOption) {
                group.addTask {
                    guard let page = try? await repository.browseCatalog(
                        addonId: option.addonId,
                        contentType: option.type,
                        catalogId: option.catalogId,
                        skip: 0,
                        genre: nil
                    ) else { return [] }
                    return page.items.compactMap { Self.sportEntry(from: $0, catalog: option) }
                }
            }

            while index < min(Self.maxConcurrentFetches, catalogs.count) {
                addTask(catalogs[index]); index += 1
            }
            for await produced in group {
                out.append(contentsOf: produced)
                if index < catalogs.count { addTask(catalogs[index]); index += 1 }
            }
            return out
        }

        sportsDays = Self.group(collected + scheduled)
        rebuildEntries()
        hasLoadedSports = true
    }

    /// Maps one fixture to a dated entry.
    ///
    /// Sports add-ons put the kick-off in `releaseInfo`: `25 Oct 2026 · 1:00 PM`
    /// in local time, `07 Sep 2026 · 00:00 UTC`, or the literal `LIVE` for
    /// something already in progress. A bare UTC clock time has already been
    /// made local from `released` (`FixtureTime.localised`).
    nonisolated private static func sportEntry(
        from meta: NuvioMeta,
        catalog: AddonCatalogOption
    ) -> CalendarEntry? {
        let info = meta.releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isLive = info.uppercased() == "LIVE"
        guard let day = isLive
            ? CalendarDayKey.dayKey(offsetFromToday: 0)
            : CalendarDayKey.dayKey(fromFixtureInfo: info)
        else { return nil }

        // The first genre is the competition; the second is usually a channel slug.
        let sport = meta.genres?.first(where: { !$0.contains("-") })

        return CalendarEntry(
            id: "sport|\(catalog.addonId)|\(meta.id)",
            metaId: meta.id,
            type: meta.type,
            title: meta.name,
            posterUrl: meta.posterUrl,
            imageUrl: meta.backgroundUrl ?? meta.posterUrl,
            backdropUrl: meta.backgroundUrl,
            logoUrl: meta.logoUrl,
            overview: meta.description,
            season: nil,
            episode: nil,
            episodeTitle: nil,
            dayKey: day,
            kind: .sport,
            sportGenre: sport ?? catalog.catalogName,
            isLiveNow: isLive,
            startsAt: isLive ? .distantPast : FixtureTime.parse(info)
        )
    }

    /// Episodes (or the release date, for a movie) that fall inside the window.
    private static func entries(
        for cachedMeta: NuvioMeta,
        id: String,
        type: String,
        repository: CatalogRepository,
        lowerBound: String,
        upperBound: String
    ) async -> [CalendarEntry] {
        // A movie needs no episode guide — the cached release date is enough.
        if !cachedMeta.isSeries {
            guard let day = CalendarDayKey.dayKey(from: cachedMeta.released),
                  day >= lowerBound, day <= upperBound else { return [] }
            return [
                CalendarEntry(
                    id: "\(id)|movie",
                    metaId: id,
                    type: type,
                    title: cachedMeta.name,
                    posterUrl: cachedMeta.posterUrl,
                    imageUrl: cachedMeta.backgroundUrl ?? cachedMeta.posterUrl,
                    backdropUrl: cachedMeta.backgroundUrl,
                    logoUrl: cachedMeta.logoUrl,
                    overview: cachedMeta.description,
                    season: nil,
                    episode: nil,
                    episodeTitle: nil,
                    dayKey: day,
                    kind: .movie
                )
            ]
        }

        // Library snapshots store a compact meta without `videos`, so the
        // episode guide has to be fetched (the repository caches it).
        let meta: NuvioMeta
        if let videos = cachedMeta.videos, !videos.isEmpty {
            meta = cachedMeta
        } else if let fetched = try? await repository.getMetadata(id: id, type: type) {
            meta = fetched
        } else {
            return []
        }

        guard let videos = meta.videos else { return [] }

        return videos.compactMap { video -> CalendarEntry? in
            guard let day = CalendarDayKey.dayKey(from: video.released),
                  day >= lowerBound,
                  day <= upperBound else { return nil }
            return CalendarEntry(
                id: "\(id)|\(video.id)",
                metaId: id,
                type: type,
                title: meta.name,
                posterUrl: meta.posterUrl,
                imageUrl: video.thumbnail ?? meta.backgroundUrl ?? meta.posterUrl,
                backdropUrl: meta.backgroundUrl,
                logoUrl: meta.logoUrl,
                overview: video.overview ?? meta.description,
                season: video.season,
                episode: video.episode,
                episodeTitle: video.title,
                dayKey: day,
                kind: .series,
                released: video.released
            )
        }
    }

    /// Groups by day, sorted within a day so a multi-episode drop reads in order.
    private static func group(_ entries: [CalendarEntry]) -> [String: [CalendarEntry]] {
        // A series can legitimately appear twice for the same slot across
        // Library and Continue Watching; entry ids make that collapse.
        var unique: [String: CalendarEntry] = [:]
        for entry in entries { unique[entry.id] = entry }

        return Dictionary(grouping: unique.values, by: \.dayKey)
            .mapValues { items in
                items.sorted {
                    // Matches by kick-off, those under way first.
                    if let a = $0.startsAt, let b = $1.startsAt, a != b { return a < b }
                    if $0.title != $1.title { return $0.title < $1.title }
                    if ($0.season ?? 0) != ($1.season ?? 0) {
                        return ($0.season ?? 0) < ($1.season ?? 0)
                    }
                    return ($0.episode ?? 0) < ($1.episode ?? 0)
                }
            }
    }
}

/// Day-key maths, kept out of `CalendarViewModel` so it stays nonisolated: the
/// view formats headings synchronously and would otherwise be calling
/// main-actor-isolated members from a nonisolated context.
enum CalendarDayKey {

    /// Calendar-day key for a release string.
    ///
    /// A date-only value like `2026-08-13` is a statement about a calendar day,
    /// not an instant, so it is taken verbatim rather than pushed through a time
    /// zone — the same reasoning as `EpisodeReleasePolicy.hasAired`. Only a full
    /// timestamp gets converted, and then into the viewer's local day.
    static func dayKey(from released: String?) -> String? {
        guard let raw = released?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }

        if raw.count >= 10 {
            let candidate = String(raw.prefix(10))
            if isDayKey(candidate) {
                // Date-only: keep the stated day.
                if raw.count == 10 { return candidate }
                // Full timestamp: convert to the viewer's local day.
                if let date = EpisodeReleasePolicy.releaseDate(for: raw) {
                    return dayKey(from: date)
                }
                return candidate
            }
        }

        guard let date = EpisodeReleasePolicy.releaseDate(for: raw) else { return nil }
        return dayKey(from: date)
    }

    private static func isDayKey(_ value: String) -> Bool {
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        return parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayKey(from date: Date) -> String {
        dayKeyFormatter.string(from: date)
    }

    static func dayKey(offsetFromToday days: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
        return dayKey(from: date)
    }

    /// Parses a sports add-on's `releaseInfo`, e.g. `07 Sep 2026 · 00:00 UTC`.
    /// Converted into the viewer's local day, since a UTC kick-off can land on
    /// the neighbouring date locally.
    static func dayKey(fromFixtureInfo info: String) -> String? {
        FixtureTime.parse(info, allowDateOnly: true).map { dayKey(from: $0) }
    }

    /// `yyyy-MM` prefix, for "does this month hold anything" checks.
    static func monthPrefix(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    static func dayKey(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Parses a day key back to local noon — noon, not midnight, so DST shifts
    /// cannot tip the value into the neighbouring day when it is formatted.
    static func date(fromDayKey key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = 12
        return Calendar.current.date(from: components)
    }
}

/// A sports add-on's kick-off text as a moment. "UTC" in the text means UTC;
/// anything else is the viewer's local time. Strict: a lenient formatter
/// matched unmarked times against the UTC pattern.
enum FixtureTime {
    private static func formatter(_ format: String, utc: Bool) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc ? TimeZone(identifier: "UTC") : .current
        formatter.isLenient = false
        formatter.dateFormat = format
        return formatter
    }

    private static let timeFormats = ["dd MMM yyyy · HH:mm", "dd MMM yyyy · h:mm a", "d MMM yyyy · HH:mm", "d MMM yyyy · h:mm a"]
    private static let utcFormatters = timeFormats.map { formatter($0, utc: true) }
    private static let localFormatters = timeFormats.map { formatter($0, utc: false) }
    private static let dayFormatters = ["dd MMM yyyy", "d MMM yyyy"].map { formatter($0, utc: false) }

    private static let clockFormatters = ["h:mm a", "HH:mm"].map { formatter($0, utc: true) }
    private static let timestampFormatters: [ISO8601DateFormatter] = {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [fractional, ISO8601DateFormatter()]
    }()

    /// A listing's time as local kick-off text. Nuvio Live Sports gives only a
    /// UTC clock time ("2:00 AM", 1 pm in Sydney) with the exact start in
    /// `released`; that is restated in Highfly's local form ("25 Oct 2026 ·
    /// 1:00 PM"), which every screen already reads. Anything else is kept.
    ///
    /// `sourceZone` is the zone the add-on writes unmarked times in, when its
    /// configuration names one (`addonZone(for:)`): those are restated in the
    /// viewer's own time, which is what unmarked text means everywhere else.
    static func localised(releaseInfo: String?, released: String?, sourceZone: TimeZone? = nil) -> String? {
        if let sourceZone, let info = releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines),
           info.range(of: "UTC", options: .caseInsensitive) == nil {
            let formatters = zoneFormatters(for: sourceZone)
            for (index, formatter) in formatters.enumerated() {
                if let start = formatter.date(from: info) { return localFormatters[index].string(from: start) }
            }
        }
        guard let info = releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines),
              clockFormatters.contains(where: { $0.date(from: info) != nil }),
              let released,
              let start = timestampFormatters.lazy.compactMap({ $0.date(from: released) }).first
        else { return releaseInfo }
        return localFormatters[1].string(from: start)
    }

    /// A description from the same add-on: any line that is just a kick-off
    /// time in `sourceZone` ("08 Dec 2026 · 11:15") restated in local time.
    static func localisedLines(_ text: String?, sourceZone: TimeZone?) -> String? {
        guard let text, let sourceZone else { return text }
        let formatters = zoneFormatters(for: sourceZone)
        return text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.range(of: "UTC", options: .caseInsensitive) == nil else { return line }
            for (index, formatter) in formatters.enumerated() {
                if let start = formatter.date(from: trimmed) { return localFormatters[index].string(from: start) }
            }
            return line
        }.joined(separator: "\n")
    }

    private static let zoneLock = NSLock()
    nonisolated(unsafe) private static var zoneFormatterCache: [Int: [DateFormatter]] = [:]

    /// `timeFormats` read in another zone, made once per offset.
    private static func zoneFormatters(for zone: TimeZone) -> [DateFormatter] {
        let key = zone.secondsFromGMT()
        zoneLock.lock()
        defer { zoneLock.unlock() }
        if let cached = zoneFormatterCache[key], cached.first?.timeZone == zone { return cached }
        let made = timeFormats.map { format -> DateFormatter in
            let formatter = Self.formatter(format, utc: false)
            formatter.timeZone = zone
            return formatter
        }
        zoneFormatterCache[key] = made
        return made
    }

    /// The zone an add-on writes its unmarked kick-off times in, from the
    /// configuration in its address: a path segment holding JSON (plain or
    /// base64url) with a `timezone`/`timeZone`/`tz` key, or such a query item.
    /// One sports add-on configured "AEST" sends Brisbane time all year, an
    /// hour behind Sydney in summer, with nothing in the text to say so.
    static func addonZone(for url: URL?) -> TimeZone? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let keys = ["timezone", "timeZone", "tz"]
        if let value = components.queryItems?.first(where: { keys.contains($0.name) })?.value, let zone = zone(named: value) {
            return zone
        }
        for segment in url.pathComponents where segment.count > 8 {
            let text = segment.removingPercentEncoding ?? segment
            var candidates = [text]
            let padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                + String(repeating: "=", count: (4 - text.count % 4) % 4)
            if let data = Data(base64Encoded: padded), let decoded = String(data: data, encoding: .utf8) {
                candidates.append(decoded)
            }
            for candidate in candidates {
                guard let data = candidate.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                for key in keys {
                    if let value = object[key] as? String, let zone = zone(named: value) { return zone }
                }
            }
        }
        return nil
    }

    /// A zone by IANA name ("Australia/Sydney", with its daylight saving), or
    /// by abbreviation or offset as a fixed offset: "AEST" means +10 all
    /// year, as the add-on that uses it means it.
    static func zone(named raw: String) -> TimeZone? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        if name.contains("/"), let zone = TimeZone(identifier: name) { return zone }
        let fixed: [String: Double] = [
            "UTC": 0, "GMT": 0, "Z": 0, "WET": 0, "BST": 1, "CET": 1, "WEST": 1, "CEST": 2, "EET": 2, "SAST": 2,
            "EEST": 3, "MSK": 3, "GST": 4, "PKT": 5, "IST": 5.5, "ICT": 7, "WIB": 7, "SGT": 8, "HKT": 8,
            "AWST": 8, "PHT": 8, "JST": 9, "KST": 9, "ACST": 9.5, "ACDT": 10.5, "AEST": 10, "AEDT": 11,
            "NZST": 12, "NZDT": 13, "BRT": -3, "ART": -3, "EST": -5, "EDT": -4, "CST": -6, "CDT": -5,
            "MST": -7, "MDT": -6, "PST": -8, "PDT": -7, "AKST": -9, "AKDT": -8, "HST": -10,
        ]
        if let hours = fixed[name.uppercased()] { return TimeZone(secondsFromGMT: Int(hours * 3600)) }
        if let match = name.range(of: #"^(?i:UTC|GMT)?\s*([+-])(\d{1,2})(?::?(\d{2}))?$"#, options: .regularExpression) {
            let body = String(name[match]).uppercased()
                .replacingOccurrences(of: "UTC", with: "").replacingOccurrences(of: "GMT", with: "")
                .trimmingCharacters(in: .whitespaces)
            let sign = body.hasPrefix("-") ? -1 : 1
            let digits = body.dropFirst().split(separator: ":")
            var hours = 0, minutes = 0
            if digits.count == 2 {
                hours = Int(digits[0]) ?? 0; minutes = Int(digits[1]) ?? 0
            } else if let only = digits.first {
                if only.count > 2 { hours = Int(only.prefix(only.count - 2)) ?? 0; minutes = Int(only.suffix(2)) ?? 0 }
                else { hours = Int(only) ?? 0 }
            }
            return TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
        }
        return TimeZone(identifier: name)
    }

    static func parse(_ text: String, allowDateOnly: Bool = false) -> Date? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isUTC = trimmed.uppercased().hasSuffix("UTC")
        if isUTC {
            trimmed = String(trimmed.dropLast(3)).trimmingCharacters(in: .whitespaces)
        }
        for formatter in (isUTC ? utcFormatters : localFormatters) {
            if let date = formatter.date(from: trimmed) { return date }
        }
        guard allowDateOnly else { return nil }
        for formatter in dayFormatters {
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }
}

/// Football's competitions, for folders that sort or filter matches by them
/// (the iPhone folder's sections and chips; the Apple TV and Mac folder's
/// competition tabs). Football alone has leagues enough to need it.
enum FootballCompetitions {
    /// The chip for what has no competition: channels, mostly.
    static let otherKey = "\u{0}other"
    static var otherTitle: String { L10n.string("football_competition_other", fallback: "Channels & other") }

    /// Competitions under one name however a listing spells them, longest
    /// first so "AFC Champions League" wins over "Champions League".
    private static let known: [(phrase: String, name: String)] = [
        ("afc champions league", "AFC Champions League"), ("uefa champions league", "Champions League"),
        ("champions league", "Champions League"), ("europa conference league", "Conference League"),
        ("conference league", "Conference League"), ("europa league", "Europa League"),
        ("english premier league", "Premier League"), ("premier league", "Premier League"),
        ("scottish premiership", "Scottish Premiership"), ("efl championship", "Championship"),
        ("english championship", "Championship"), ("fa cup", "FA Cup"), ("carabao cup", "EFL Cup"),
        ("efl cup", "EFL Cup"), ("league cup", "EFL Cup"), ("laliga", "La Liga"), ("la liga", "La Liga"),
        ("segunda division", "Segunda División"), ("segunda división", "Segunda División"),
        ("copa del rey", "Copa del Rey"), ("serie a", "Serie A"), ("serie b", "Serie B"),
        ("coppa italia", "Coppa Italia"), ("2. bundesliga", "2. Bundesliga"), ("bundesliga", "Bundesliga"),
        ("dfb pokal", "DFB-Pokal"), ("dfb-pokal", "DFB-Pokal"), ("ligue 1", "Ligue 1"), ("ligue 2", "Ligue 2"),
        ("coupe de france", "Coupe de France"), ("eredivisie", "Eredivisie"), ("primeira liga", "Primeira Liga"),
        ("saudi pro league", "Saudi Pro League"), ("copa libertadores", "Copa Libertadores"),
        ("copa sudamericana", "Copa Sudamericana"), ("liga profesional argentina", "Liga Profesional"),
        ("liga mx", "Liga MX"), ("major league soccer", "MLS"), ("mls", "MLS"), ("a-league", "A-League"),
        ("super lig", "Süper Lig"), ("süper lig", "Süper Lig"), ("superliga", "Superliga"),
        ("ekstraklasa", "Ekstraklasa"), ("liga i", "Liga I"),
    ]

    /// `known` as whole-word patterns, built once: building them on every
    /// call, for every match, on every redraw of the Apple TV and Mac folder
    /// (whose 24 competition tabs each asked again) froze it for seconds.
    private static let knownPatterns: [(regex: NSRegularExpression, name: String)] = known.compactMap { entry in
        let pattern = #"(^|[^\p{L}0-9])"# + NSRegularExpression.escapedPattern(for: entry.phrase) + #"($|[^\p{L}0-9])"#
        return (try? NSRegularExpression(pattern: pattern)).map { ($0, entry.name) }
    }
    private static let channelPrefix = try? NSRegularExpression(pattern: #"(?i)^\s*\((4k|uhd|fhd|hd|sd)\)\s*:"#)

    private static func knownCompetition(in text: String) -> String? {
        let lowered = text.lowercased()
        let range = NSRange(lowered.startIndex..., in: lowered)
        return knownPatterns.first { $0.regex.firstMatch(in: lowered, range: range) != nil }?.name
    }

    private static let memoLock = NSLock()
    nonisolated(unsafe) private static var memo: [String: String] = [:]

    /// A football listing's competition. The title first: one replay add-on
    /// tags every match "La Liga" but names the real one in the title
    /// ("… English Premier League Football download free"). Then the genre
    /// after the sport ("Serie A"). Nil for a channel ("Sky Sports Premier
    /// League", "(FHD) : SKY SPORTS …"), whatever competition its name
    /// carries.
    static func competition(of meta: NuvioMeta) -> String? {
        // Remembered per listing: a folder asks about the same matches on
        // every redraw.
        let key = meta.id + "\u{1f}" + meta.name + "\u{1f}" + (meta.genres ?? []).joined(separator: "\u{1e}")
        memoLock.lock()
        if let known = memo[key] {
            memoLock.unlock()
            return known.isEmpty ? nil : known
        }
        memoLock.unlock()
        let answer = workOutCompetition(of: meta)
        memoLock.lock()
        if memo.count > 20_000 { memo.removeAll(keepingCapacity: true) }
        memo[key] = answer ?? ""
        memoLock.unlock()
        return answer
    }

    private static func workOutCompetition(of meta: NuvioMeta) -> String? {
        let channelGenre = (meta.genres ?? []).contains { genre in
            let name = genre.lowercased()
            return ["network", "channel", "iptv", "recording"].contains { name.contains($0) }
        }
        let nameRange = NSRange(meta.name.startIndex..., in: meta.name)
        if channelGenre || meta.name.hasPrefix("📺")
            || channelPrefix?.firstMatch(in: meta.name, range: nameRange) != nil {
            return nil
        }
        if let named = knownCompetition(in: meta.name) { return named }
        let generic: Set<String> = ["football", "soccer", "sport", "sports", "live", "tv", "recap", "replay", "highlights"]
        let genre = meta.genres?.first { genre in
            let name = genre.lowercased().trimmingCharacters(in: .whitespaces)
            return !name.isEmpty && !generic.contains(name)
                && !name.contains("iptv") && !name.contains("recording") && !name.contains("channel")
                && !name.contains("network")
        }
        guard let genre else { return nil }
        return knownCompetition(in: genre) ?? genre
    }

    /// A football folder: its title says so, or most of what it shows is
    /// football.
    static func isFootball(folderTitle: String, items: [NuvioMeta]) -> Bool {
        let title = folderTitle.lowercased()
        if title.contains("football") || title.contains("soccer") { return true }
        let football = items.filter { meta in
            (meta.genres ?? []).contains { ["football", "soccer"].contains($0.lowercased()) }
        }.count
        return !items.isEmpty && football * 2 > items.count
    }

    /// The competitions among `items`, busiest first (ties in listing
    /// order); empty when it is not football or there is only one.
    static func competitions(folderTitle: String, items: [NuvioMeta]) -> [String] {
        guard isFootball(folderTitle: folderTitle, items: items) else { return [] }
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for meta in items {
            guard let name = competition(of: meta) else { continue }
            counts[name, default: 0] += 1
            if firstSeen[name] == nil { firstSeen[name] = firstSeen.count }
        }
        guard counts.count > 1 else { return [] }
        return counts.keys.sorted {
            counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : firstSeen[$0]! < firstSeen[$1]!
        }
    }

    /// Whether `meta` belongs under the chip `key` (a competition's name, or
    /// `otherKey`); nil matches everything.
    static func matches(_ meta: NuvioMeta, key: String?) -> Bool {
        guard let key else { return true }
        let name = competition(of: meta)
        return key == otherKey ? name == nil : name == key
    }
}
