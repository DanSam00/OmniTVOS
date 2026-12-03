import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Art for a match, drawn by the app: "Team A v Team B" as a broadcaster
/// would draw it — each team's colours on its side of a diagonal, its crest
/// large on that side, the competition's badge between them.
///
/// Sports add-ons give a fixture one small 16:9 picture with both crests baked
/// in, which a portrait hero crops and a large one blows up into blocks. Every
/// sports listing whose name reads as two teams ("Juventus vs. Stade Rennais",
/// "New Zealand vs India - 1st T20I") gets this instead, on tiles, heroes, its
/// page and the widgets.
///
/// Drawn on demand: a match's art addresses use the `omni-fixture` scheme,
/// which `FixtureArtURLProtocol` answers by drawing the picture the first time
/// something shows it and keeping it on disk. A catalog of two hundred
/// fixtures costs nothing until one is on screen.
///
/// Crests, colours and league badges come from TheSportsDB's free tier (no
/// account). A team it does not know gets a monogram in a colour from its name.
enum FixtureArtwork {
    static let scheme = "omni-fixture"

    enum Shape: String {
        case portrait = "p"
        /// Wide, the match centred: tiles, and the iPhone's pages, which crop
        /// the sides.
        case landscape = "l"
        /// Wide, the match on the right: Apple TV and Mac heroes and pages put
        /// the title and buttons over the left.
        case backdrop = "b"
        /// Wide, filled edge to edge: the widgets, which show the whole
        /// picture small, so nothing has to keep clear of a page's title.
        case card = "c"

        var size: CGSize {
            self == .portrait ? CGSize(width: 1000, height: 1500) : CGSize(width: 1600, height: 900)
        }
    }

    /// The wide shape this platform uses for a listing's background.
    static var wideShape: Shape {
        #if os(iOS)
        .landscape
        #else
        .backdrop
        #endif
    }

    // MARK: Addresses

    /// Posted (debounced) when newly drawn pictures are ready, so screens
    /// showing a match's add-on image can swap in the art.
    static let artDrawnNotification = Notification.Name("omni.fixtureArt.drawn")

    /// The listing with the app's art when it is a match whose art is drawn.
    ///
    /// Until then it keeps the add-on's own image — on a slow connection the
    /// first drawing takes a while, and a blank tile is worse than a rough
    /// one — and the match joins the queue to be drawn in the background.
    /// `artDrawnNotification` tells screens to call this again.
    static func decorated(_ meta: NuvioMeta) -> NuvioMeta {
        guard isMatchCached(meta) else { return meta }
        let genres = meta.genres ?? []
        guard isDrawn(title: meta.name, genres: genres),
              let poster = artURL(for: meta, shape: .portrait),
              let background = artURL(for: meta, shape: wideShape) else {
            enqueue(title: meta.name, genres: genres)
            return meta
        }
        // The add-on's logo (its own badge) does not belong over the match.
        return meta.withArtwork(poster: poster, background: background, dropsLogo: true)
    }

    /// The address to hand SwiftUI's `AsyncImage`, which does not go through
    /// `FixtureArtURLProtocol`: match art as its saved file, anything else
    /// unchanged. Art addresses are only given out once the file is saved.
    static func displayURL(_ url: URL?) -> URL? {
        guard let url, url.scheme == scheme,
              let shape = Shape(rawValue: String(url.path.dropFirst())),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let title = query.first(where: { $0.name == "t" })?.value else { return url }
        let genres = (query.first(where: { $0.name == "g" })?.value ?? "")
            .split(separator: "|").map(String.init).filter { !$0.isEmpty }
        guard let file = drawnFile(title: title, genres: genres, shape: shape),
              FileManager.default.fileExists(atPath: file.path) else { return url }
        return file
    }

    /// Draws a match's art now, for the few cards that should never show the
    /// add-on's image (your teams' matches). True when it is ready.
    @MainActor
    static func ensureDrawn(_ meta: NuvioMeta) async -> Bool {
        guard isMatch(meta) else { return false }
        let genres = meta.genres ?? []
        if isDrawn(title: meta.name, genres: genres) { return true }
        await draw(title: meta.name, genres: genres)
        return isDrawn(title: meta.name, genres: genres)
    }

    /// The widgets' wide picture: the match centred, on every platform. The
    /// Mac's own backdrop puts it in the right two-fifths, which the widget's
    /// narrower crop cut through. Drawn now if need be; nil until it is.
    @MainActor
    static func widgetArtURL(for meta: NuvioMeta) async -> String? {
        guard isMatch(meta),
              let address = artURL(for: meta, shape: .card),
              let url = URL(string: address) else { return nil }
        let genres = meta.genres ?? []
        if let file = drawnFile(title: meta.name, genres: genres, shape: .card),
           FileManager.default.fileExists(atPath: file.path) {
            return address
        }
        return await imageData(for: url) == nil ? nil : address
    }

    // MARK: Background drawing

    @MainActor private static var queue: [(title: String, genres: [String])] = []
    @MainActor private static var queuedKeys: Set<String> = []
    /// When each match was last tried, so one that cannot be drawn yet (its
    /// lookups failing) is not retried on every refresh.
    @MainActor private static var lastTried: [String: Date] = [:]
    @MainActor private static var isDrawing = false
    @MainActor private static var announceTask: Task<Void, Never>?

    /// Puts a match on screen at the front of the queue. Home reads several
    /// sports catalogs at once, a few hundred matches, and TheSportsDB allows
    /// one request every two seconds: in listing order, the tiles being
    /// looked at could wait many minutes.
    static func prioritise(_ meta: NuvioMeta) {
        guard isMatchCached(meta), !isDrawn(title: meta.name, genres: meta.genres ?? []) else { return }
        enqueue(title: meta.name, genres: meta.genres ?? [], atFront: true)
    }

    private static func enqueue(title: String, genres: [String], atFront: Bool = false) {
        Task { @MainActor in
            let key = artKey(title: title, genres: genres)
            if atFront {
                // Moved up even when already waiting; a recent failure still
                // holds it back.
                guard lastTried[key].map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
                queue.removeAll { artKey(title: $0.title, genres: $0.genres) == key }
                queuedKeys.insert(key)
                queue.insert((title, genres), at: 0)
            } else {
                guard !queuedKeys.contains(key),
                      lastTried[key].map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
                queuedKeys.insert(key)
                queue.append((title, genres))
            }
            guard !isDrawing else { return }
            isDrawing = true
            while !queue.isEmpty {
                let next = queue.removeFirst()
                let nextKey = artKey(title: next.title, genres: next.genres)
                lastTried[nextKey] = Date()
                await draw(title: next.title, genres: next.genres)
                queuedKeys.remove(nextKey)
                if isDrawn(title: next.title, genres: next.genres) { announce() }
            }
            isDrawing = false
        }
    }

    @MainActor
    private static func draw(title: String, genres: [String]) async {
        for shape in [Shape.portrait, wideShape] {
            guard let url = artURL(title: title, genres: genres, shape: shape).flatMap(URL.init(string:)) else { continue }
            _ = await imageData(for: url)
        }
    }

    /// Batches notices: a row of matches finishing together refreshes once.
    @MainActor
    private static func announce() {
        guard announceTask == nil else { return }
        announceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            announceTask = nil
            NotificationCenter.default.post(name: artDrawnNotification, object: nil)
        }
    }

    private static let matchLock = NSLock()
    nonisolated(unsafe) private static var matchMemo: [String: Bool] = [:]

    /// `isMatch`, remembered: screens ask on every redraw.
    private static func isMatchCached(_ meta: NuvioMeta) -> Bool {
        let key = meta.type + "|" + meta.id + "|" + meta.name + "|" + (meta.genres ?? []).joined(separator: "|")
        matchLock.lock()
        if let known = matchMemo[key] { matchLock.unlock(); return known }
        matchLock.unlock()
        let answer = isMatch(meta)
        matchLock.lock()
        if matchMemo.count > 4000 { matchMemo.removeAll() }
        matchMemo[key] = answer
        matchLock.unlock()
        return answer
    }

    /// A sports listing naming two teams: a "sport" item, or a live one
    /// from a sports add-on ("tv", `nuvio_sport_…`). Never a film or a show,
    /// whatever its name ("Coyote vs. Acme").
    static func isMatch(_ meta: NuvioMeta) -> Bool {
        let type = meta.type.lowercased()
        let genres = (meta.genres ?? []).map { $0.lowercased() }
        // Some add-ons list matches as films ("Real Madrid vs RB Leipzig",
        // genres Soccer, La Liga): a sports genre says what they are.
        let sportsGenre = genres.contains { genre in sportWords.contains { genre.contains($0) } }
        if ["movie", "series"].contains(type), !sportsGenre { return false }
        let isSports = type.contains("sport") || meta.id.lowercased().contains("sport") || sportsGenre
        return isSports && (teams(in: meta.name) != nil || race(title: meta.name, genres: meta.genres ?? []) != nil)
    }

    private static let sportWords = [
        "soccer", "football", "basketball", "cricket", "rugby", "tennis", "hockey", "baseball", "volleyball",
        "handball", "nfl", "nba", "nhl", "mlb", "afl", "nrl", "mma", "ufc", "boxing", "motorsport", "formula",
        "golf", "la liga", "laliga", "premier league", "serie a", "bundesliga", "ligue 1", "champions league",
        "europa league", "uefa", "mls", "eredivisie",
    ]

    /// The same match's art in another shape (a small list thumbnail wants
    /// the widget's edge-to-edge card, not a page header's safe zones); any
    /// other address unchanged. Drawn on demand like the rest.
    static func reshaped(_ address: String?, to shape: Shape) -> String? {
        guard let address, var components = URLComponents(string: address),
              components.scheme == scheme else { return address }
        components.path = "/" + shape.rawValue
        return components.url?.absoluteString ?? address
    }

    static func artURL(for meta: NuvioMeta, shape: Shape) -> String? {
        artURL(title: meta.name, genres: meta.genres ?? [], shape: shape)
    }

    static func artURL(title: String, genres: [String], shape: Shape) -> String? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "art"
        components.path = "/" + shape.rawValue
        components.queryItems = [
            URLQueryItem(name: "t", value: title),
            URLQueryItem(name: "g", value: genres.joined(separator: "|")),
            URLQueryItem(name: "v", value: String(designVersion)),
        ]
        return components.url?.absoluteString
    }

    // MARK: Reading the fixture

    /// "Juventus vs. Stade Rennais", "New Zealand vs India - 1st T20I",
    /// "Arsenal v Chelsea", "Lakers @ Celtics", "🔴 LIVE: WTA - Singles:
    /// Katie Boulter vs Viktorija Golubic" → the two teams, and the match's
    /// label from before or after them.
    static func teams(in title: String) -> (home: String, away: String, suffix: String?)? {
        // "at" is how American leagues write it: "Dallas Cowboys at Philadelphia Eagles".
        let versus = #"\s(vs\.?|v|@|at)\s"#
        // A live marker in front ("🔴 LIVE: ") is not part of the match.
        var text = title.replacingOccurrences(
            of: #"^[^\p{L}\p{N}]*(live\s*[:\-–]\s*)?"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        var prefix: String?
        // "WTA - Singles: A vs B": the competition before a colon.
        if let colon = text.range(of: ": "),
           text[colon.upperBound...].range(of: versus, options: [.regularExpression, .caseInsensitive]) != nil,
           text[..<colon.lowerBound].range(of: versus, options: [.regularExpression, .caseInsensitive]) == nil {
            prefix = text[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            text = String(text[colon.upperBound...])
        }
        var suffix: String?
        for separator in [" - ", " – ", " — ", " | "] {
            if let range = text.range(of: separator) {
                let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                let head = String(text[..<range.lowerBound])
                // Only a tail after the teams, not a hyphen inside one name.
                if head.range(of: versus, options: [.regularExpression, .caseInsensitive]) != nil {
                    text = head
                    suffix = tail.isEmpty ? nil : tail
                    break
                }
            }
        }
        guard let range = text.range(of: versus, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let home = cleanTeamName(String(text[..<range.lowerBound]))
        let away = cleanTeamName(String(text[range.upperBound...]))
        guard !home.isEmpty, !away.isEmpty else { return nil }
        let label = [prefix, suffix].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return (home, away, label.isEmpty ? nil : label)
    }

    /// A team's name without what listings tack on after it: "RB Leipzig UEFA
    /// Champions League Football download free at Real Madrid" → "RB Leipzig",
    /// "Arsenal (H)" → "Arsenal".
    static func cleanTeamName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: #"\s*[\(\[].*$"#, with: "", options: .regularExpression)
        let noise = #"(?i)\s(uefa|champions league|europa league|conference league|premier league|la ?liga|serie a|bundesliga|ligue 1|eredivisie|mls|football|soccer|download|highlights|full match|replay|live stream|stream|free|hd|fhd|4k)\b.*$"#
        name = name.replacingOccurrences(of: noise, with: "", options: .regularExpression)
        return name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// TheSportsDB's sport for the listing, to pick India's cricket side for a
    /// T20 rather than its football team.
    private static func sportHint(title: String, genres: [String]) -> String? {
        let text = ([title] + genres).joined(separator: " ").lowercased()
        let hints: [(String, String)] = [
            ("cricket", "Cricket"), ("t20", "Cricket"), ("odi", "Cricket"), ("test day", "Cricket"),
            ("nfl", "American Football"), ("american football", "American Football"),
            ("nba", "Basketball"), ("basketball", "Basketball"), ("nhl", "Ice Hockey"), ("hockey", "Ice Hockey"),
            ("mlb", "Baseball"), ("baseball", "Baseball"), ("nrl", "Rugby"), ("rugby", "Rugby"),
            ("afl", "Australian Football"),
            ("football", "Soccer"), ("soccer", "Soccer"), ("premier league", "Soccer"), ("uefa", "Soccer"),
        ]
        return hints.first(where: { text.contains($0.0) })?.1
    }

    // MARK: Drawing

    /// The design's version. Part of every art address, so a new design is a
    /// new address and no image cache keeps showing the old one.
    static let designVersion = 30
    private static var folderName: String { "fixture-art-v\(designVersion)" }

    /// The picture behind an `omni-fixture` address, drawn once and kept.
    @MainActor
    static func imageData(for url: URL) async -> Data? {
        guard url.scheme == scheme,
              let shape = Shape(rawValue: String(url.path.dropFirst())),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let title = query.first(where: { $0.name == "t" })?.value else { return nil }
        let genres = (query.first(where: { $0.name == "g" })?.value ?? "")
            .split(separator: "|").map(String.init).filter { !$0.isEmpty }

        let file = drawnFile(title: title, genres: genres, shape: shape)
        if let file, let data = try? Data(contentsOf: file) { return data }

        // A race weekend's session: no sides at all.
        if let race = race(title: title, genres: genres) {
            return await drawRace(race, shape: shape, file: file)
        }
        guard let names = teams(in: title) else { return nil }

        // One against one (a fight, a tennis match): drawn as a bout, not as
        // two clubs' crests.
        if let bout = bout(title: title, genres: genres) {
            return await drawBout(bout, shape: shape, file: file)
        }

        let sport = sportHint(title: title, genres: genres)
        // ESPN first (a whole league per request, no tight limit), then
        // TheSportsDB for a side it does not know.
        let espn = await SportsLogos.match(home: names.home, away: names.away, sport: sport)
        var (home, homeAnswered) = await espnTeam(espn?.home, named: names.home)
        if home == nil { (home, homeAnswered) = await team(named: names.home, sport: sport) }
        var (away, awayAnswered) = await espnTeam(espn?.away, named: names.away)
        if away == nil { (away, awayAnswered) = await team(named: names.away, sport: sport) }
        let homeSide = home!, awaySide = away!
        let badge: CGImage?
        let badgeAnswered: Bool
        if let league = espn?.league {
            badge = await image(at: league.logo)
            badgeAnswered = league.logo == nil || badge != nil
        } else {
            (badge, badgeAnswered) = await leagueBadge(
                home: homeSide, away: awaySide, listing: ([title] + genres).joined(separator: " ")
            )
        }
        // Kept only when every lookup was answered: a picture drawn while
        // TheSportsDB was busy is shown now and drawn again next time.
        let complete = homeAnswered && awayAnswered && badgeAnswered
        // The badge stands for the competition; without one, the sport is
        // written instead. A match label ("1st T20I") is kept either way.
        let sportName = genres.first(where: { !$0.contains("-") })
        let label = badge == nil ? [sportName, names.suffix].compactMap { $0 }.joined(separator: " · ") : names.suffix

        let renderer = ImageRenderer(
            content: FixtureArtView(
                home: homeSide, away: awaySide, badge: badge, label: label?.nilIfEmpty,
                shape: shape == .card ? .landscape : shape
            )
                .frame(width: shape.size.width, height: shape.size.height)
        )
        renderer.scale = 1
        guard let image = renderer.cgImage, let data = jpeg(image) else { return nil }
        if complete, let file { try? data.write(to: file, options: .atomic) }
        return data
    }

    // MARK: Teams

    private struct Team {
        let name: String
        let crest: CGImage?
        /// The crest is a country's flag.
        var isFlag = false
        let colour: Color
        let secondColour: Color
        /// The competitions it plays in, as (id, name), main league first.
        let leagues: [(id: String, name: String)]
    }

    /// What TheSportsDB said about a team. Saved, so each team is asked once.
    private struct TeamRecord: Codable {
        struct League: Codable {
            let id: String
            let name: String
        }
        let crest: String?
        let colour: String?
        let secondColour: String?
        let leagues: [League]
        let savedAt: Date
    }

    private struct LookupStore: Codable {
        var teams: [String: TeamRecord] = [:]
        /// League id → badge address ("" when it has none).
        var leagueBadges: [String: String] = [:]
        /// "sport|name" → what was found for an athlete. Optional so stores
        /// saved before bouts were drawn still load.
        var athletes: [String: AthleteRecord]?
        /// Promotion key → its logo's address ("" when none was found).
        var promotionLogos: [String: String]?
    }

    private struct AthleteRecord: Codable {
        let fullName: String?
        let photo: String?
        let savedAt: Date
    }

    @MainActor private static var store: LookupStore = loadStore()
    /// When the next TheSportsDB request may go: its free tier allows about
    /// 30 a minute, and a row of matches asks for far more at once. Going
    /// over failed whole rows into monograms.
    @MainActor private static var nextRequestSlot = Date.distantPast

    private struct SearchResponse: Decodable {
        struct Team: Decodable {
            let strSport: String?
            let strBadge: String?
            let strColour1: String?
            let strColour2: String?
            let strLeague: String?, idLeague: String?
            let strLeague2: String?, idLeague2: String?
            let strLeague3: String?, idLeague3: String?
            let strLeague4: String?, idLeague4: String?
            let strLeague5: String?, idLeague5: String?
            let strLeague6: String?, idLeague6: String?
            let strLeague7: String?, idLeague7: String?

            var leagues: [TeamRecord.League] {
                [(idLeague, strLeague), (idLeague2, strLeague2), (idLeague3, strLeague3), (idLeague4, strLeague4),
                 (idLeague5, strLeague5), (idLeague6, strLeague6), (idLeague7, strLeague7)]
                    .compactMap { id, name in
                        guard let id, !id.isEmpty, let name, !name.isEmpty else { return nil }
                        return TeamRecord.League(id: id, name: name)
                    }
            }
        }
        let teams: [Team]?
    }

    /// While TheSportsDB is turning requests away, it is not asked at all.
    @MainActor private static var sportsDBBusyUntil = Date.distantPast

    /// One TheSportsDB request, spaced from the last. Nil when it could not
    /// be answered (not when it found nothing).
    ///
    /// A busy answer is not waited out: that held the whole drawing queue
    /// for minutes behind one team, while matches ESPN could draw at once sat
    /// waiting. The match is drawn later instead, keeping the add-on's image
    /// meanwhile.
    @MainActor
    private static func sportsDB(_ url: URL) async -> Data? {
        guard Date() >= sportsDBBusyUntil else { return nil }
        let wait = nextRequestSlot.timeIntervalSinceNow
        nextRequestSlot = max(nextRequestSlot, Date()).addingTimeInterval(2.2)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        guard let (data, response) = try? await URLSession.shared.data(from: url) else { return nil }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            return data
        case 429:
            sportsDBBusyUntil = Date().addingTimeInterval(60)
            return nil
        default:
            return nil
        }
    }

    /// The forms a name is searched under, in turn: as written, without club
    /// initials ("F.C. København" → "København"), and without accents.
    static func searchNames(for name: String) -> [String] {
        var names = [name]
        let bare = name.replacingOccurrences(
            of: #"(?i)(^|\s)(f\.?c\.?|c\.?f\.?|a\.?f\.?c\.?|s\.?c\.?|fk|sk|ac|as|cd|cf|sc)(?=\s|$)"#,
            with: " ", options: .regularExpression
        ).trimmingCharacters(in: .whitespaces)
        if !bare.isEmpty, bare != name { names.append(bare) }
        let folded = bare.folding(options: .diacriticInsensitive, locale: nil)
        if folded != bare { names.append(folded) }
        return names
    }

    /// A side from ESPN's lists, with its crest downloaded; nil when ESPN did
    /// not know it.
    @MainActor
    private static func espnTeam(_ entry: SportsLogos.Team?, named name: String) async -> (Team?, Bool) {
        // ESPN lists some leagues without crests (EuroLeague): TheSportsDB then.
        guard let entry, entry.logo != nil else { return (nil, true) }
        let crest = await image(at: entry.logo)
        return (
            Team(
                name: name,
                crest: crest,
                colour: colour(hex: entry.colour) ?? colour(seed: name),
                secondColour: colour(hex: entry.secondColour) ?? .white,
                leagues: []
            ),
            entry.logo == nil || crest != nil
        )
    }

    /// The team, and whether it could be looked up (a busy or unreachable
    /// TheSportsDB is not the same as a team it does not know).
    @MainActor
    private static func team(named name: String, sport: String?) async -> (team: Team, answered: Bool) {
        let key = name.lowercased() + "|" + (sport ?? "")
        var answered = true
        if store.teams[key] == nil {
            var found: TeamRecord?
            for candidate in searchNames(for: name) {
                var components = URLComponents(string: "https://www.thesportsdb.com/api/v1/json/123/searchteams.php")
                components?.queryItems = [URLQueryItem(name: "t", value: candidate)]
                guard let url = components?.url else { continue }
                guard let data = await sportsDB(url) else { answered = false; break }
                let teams = (try? JSONDecoder().decode(SearchResponse.self, from: data))?.teams ?? []
                let pick = teams.first { team in
                    guard let sport, let teamSport = team.strSport else { return false }
                    return teamSport.caseInsensitiveCompare(sport) == .orderedSame
                } ?? (sport == nil ? teams.first : nil)
                if let pick {
                    found = TeamRecord(
                        crest: pick.strBadge, colour: pick.strColour1, secondColour: pick.strColour2,
                        leagues: pick.leagues, savedAt: Date()
                    )
                    break
                }
            }
            if answered {
                store.teams[key] = found
                    ?? TeamRecord(crest: nil, colour: nil, secondColour: nil, leagues: [], savedAt: Date())
                saveStore()
            }
        }
        let entry = store.teams[key]
        var crest = await image(at: entry?.crest)
        if entry?.crest != nil, crest == nil { answered = false }
        // A national side TheSportsDB does not know (Jersey's cricketers,
        // say): its country's flag.
        if crest == nil, entry?.crest == nil, let code = countryCode(for: name) {
            crest = await image(at: "https://flagcdn.com/w640/\(code).png")
        }
        let isFlag = entry?.crest == nil && crest != nil
        return (
            Team(
                name: name,
                crest: crest,
                isFlag: isFlag,
                colour: colour(hex: entry?.colour) ?? colour(seed: name),
                secondColour: colour(hex: entry?.secondColour) ?? .white,
                leagues: (entry?.leagues ?? []).map { ($0.id, $0.name) }
            ),
            answered
        )
    }

    private struct LeagueResponse: Decodable {
        struct League: Decodable { let strBadge: String? }
        let leagues: [League]?
    }

    /// The competition's badge: the league both teams play in (NBA for
    /// Lakers v Warriors, the Europa League for Juventus v Rennes), the one
    /// the listing names when it names one, never a friendly.
    @MainActor
    private static func leagueBadge(home: Team, away: Team, listing: String) async -> (badge: CGImage?, answered: Bool) {
        let awayIds = Set(away.leagues.map(\.id))
        var shared = home.leagues.filter { awayIds.contains($0.id) && !$0.name.lowercased().contains("friendl") }
        if shared.isEmpty, away.crest == nil {
            // Only one side known (a national side, say): its main league.
            shared = Array(home.leagues.prefix(1))
        }
        let lower = listing.lowercased()
        guard let league = shared.first(where: { lower.contains($0.name.lowercased()) }) ?? shared.first else {
            return (nil, true)
        }
        if store.leagueBadges[league.id] == nil {
            guard let url = URL(string: "https://www.thesportsdb.com/api/v1/json/123/lookupleague.php?id=\(league.id)"),
                  let data = await sportsDB(url) else { return (nil, false) }
            store.leagueBadges[league.id] =
                (try? JSONDecoder().decode(LeagueResponse.self, from: data))?.leagues?.first?.strBadge ?? ""
            saveStore()
        }
        let address = store.leagueBadges[league.id] ?? ""
        guard !address.isEmpty else { return (nil, true) }
        let badge = await image(at: address)
        return (badge, badge != nil)
    }

    /// The ISO region code of a country named exactly, in English.
    static func countryCode(for name: String) -> String? {
        let wanted = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let english = Locale(identifier: "en_US")
        for code in Locale.Region.isoRegions.map(\.identifier) where code.count == 2 {
            guard let country = english.localizedString(forRegionCode: code) else { continue }
            if country.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == wanted {
                return code.lowercased()
            }
        }
        return nil
    }

    private static func image(at address: String?) async -> CGImage? {
        guard let address, let url = URL(string: address) else { return nil }
        let isWikimedia = url.host?.hasSuffix("wikimedia.org") == true || url.host?.hasSuffix("wikipedia.org") == true
        let request = isWikimedia ? wikimediaRequest(url) : URLRequest(url: url)
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static var storeFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("sportsdb-lookups.json")
    }

    private static func loadStore() -> LookupStore {
        guard let file = storeFile, let data = try? Data(contentsOf: file),
              var store = try? JSONDecoder().decode(LookupStore.self, from: data) else { return LookupStore() }
        // A month on, a team may have a new crest; ask again.
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        store.teams = store.teams.filter { $0.value.savedAt > cutoff }
        return store
    }

    @MainActor
    private static func saveStore() {
        guard let file = storeFile, let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private static func colour(hex: String?) -> Color? {
        guard var hex = hex?.trimmingCharacters(in: .whitespaces), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    private static func colour(seed: String) -> Color {
        Color(hue: Double(stableHash(seed) % 360) / 360, saturation: 0.6, brightness: 0.55)
    }

    // MARK: Storage

    private static func artKey(title: String, genres: [String]) -> String {
        String(stableHash(title + "|" + genres.joined(separator: "|")), radix: 16)
    }

    private static func drawnFile(title: String, genres: [String], shape: Shape) -> URL? {
        folder?.appendingPathComponent(artKey(title: title, genres: genres) + "-" + shape.rawValue + ".jpg")
    }

    /// Both shapes are on disk.
    private static func isDrawn(title: String, genres: [String]) -> Bool {
        [Shape.portrait, wideShape].allSatisfy { shape in
            drawnFile(title: title, genres: genres, shape: shape).map {
                FileManager.default.fileExists(atPath: $0.path)
            } ?? false
        }
    }

    private static var folder: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 1_469_598_103_934_665_603 // FNV-1a
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    // MARK: Bouts

    /// A contest between two people: the event it is part of, and the two.
    struct Bout: Equatable {
        enum Kind: Equatable { case combat, tennis, other, race }
        let kind: Kind
        /// "UFC Fight Night 295", or the listing's label ("1st Round").
        let event: String?
        let first: String
        let second: String
        /// The title and genres, lowercased: where the promotion is named.
        var source: String = ""
    }

    private static let combatWords = [
        "ufc", "mma", "boxing", "bkfc", "bare knuckle", "kickboxing", "muay thai", "oktagon", "pfl",
        "bellator", "one championship", "one fc", "cage warriors", "ksw", "glory", "fight", "fighting",
        "wrestling", "wwe", "aew", "dazn boxing", "matchroom", "top rank", "misfits",
    ]
    private static let tennisWords = ["tennis", "atp", "wta", "itf", "grand slam", "wimbledon", "roland garros"]
    private static let otherSoloWords = [
        "darts", "pdc", "snooker", "wst", "world snooker", "table tennis", "badminton", "squash", "chess",
    ]

    /// Words an event's name is made of, ahead of the first fighter:
    /// "UFC Fight Night 295 Adesanya" → the event is everything but the name.
    private static let eventWords: Set<String> = [
        "ufc", "bkfc", "pfl", "bellator", "oktagon", "ksw", "glory", "one", "cage", "warriors", "fight", "night",
        "fightnight", "card", "main", "event", "prelims", "early", "boxing", "mma", "matchroom", "dazn", "top",
        "rank", "misfits", "championship", "world", "title", "bare", "knuckle", "wwe", "aew", "on", "espn", "abc",
        "fox", "fx", "live", "ppv", "apex", "noche", "series", "contender", "atp", "wta", "final", "semi-final",
        "quarter-final", "round", "of", "the",
    ]

    /// The listing as a bout, when it is a one-against-one sport. Two
    /// countries (a Davis Cup tie) stay a match between teams.
    static func bout(title: String, genres: [String]) -> Bout? {
        let text = ([title] + genres).joined(separator: " ").lowercased()
        func mentions(_ words: [String]) -> Bool {
            words.contains { word in
                text.range(of: #"(^|[^a-z])"# + NSRegularExpression.escapedPattern(for: word) + #"($|[^a-z])"#,
                           options: .regularExpression) != nil
            }
        }
        let kind: Bout.Kind
        if mentions(combatWords) { kind = .combat }
        else if mentions(tennisWords) { kind = .tennis }
        else if mentions(otherSoloWords) { kind = .other }
        else { return nil }
        guard let names = teams(in: title) else { return nil }
        if countryCode(for: names.home) != nil, countryCode(for: names.away) != nil { return nil }

        // The first side often carries the event: "UFC Fight Night 295
        // Adesanya". After the last number, or else the words that are not
        // the event's, as many as the second side has (at least one).
        var event: String?
        var first = names.home
        let words = names.home.split(separator: " ").map(String.init)
        if words.count > 1 {
            if let lastNumber = words.lastIndex(where: { $0.rangeOfCharacter(from: .decimalDigits) != nil }),
               lastNumber < words.count - 1 {
                event = words[...lastNumber].joined(separator: " ")
                first = words[(lastNumber + 1)...].joined(separator: " ")
            } else if eventWords.contains(words[0].lowercased()) {
                let wanted = min(3, max(1, names.away.split(separator: " ").count))
                var nameStart = max(1, words.count - wanted)
                // Never leave an event word in the name.
                while nameStart < words.count - 1, eventWords.contains(words[nameStart].lowercased()) { nameStart += 1 }
                event = words[..<nameStart].joined(separator: " ")
                first = words[nameStart...].joined(separator: " ")
            }
        }
        // No event in the title ("Conah Walker vs Alexis Rocha"): the most
        // specific genre stands in ("Boxing"), never just "Fight".
        let generic: Set<String> = ["fight", "fighting", "sport", "sports", "live", "tv"]
        let genreName = genres.first { !generic.contains($0.lowercased()) && !$0.contains("-") }
        let label = [event, names.suffix].compactMap { $0?.nilIfEmpty }.joined(separator: " · ").nilIfEmpty
            ?? genreName
        return Bout(kind: kind, event: label, first: first, second: names.away, source: text)
    }

    // MARK: Races

    /// A session of a race weekend: "Abu Dhabi Grand Prix Practice 1" →
    /// the event and the session. `source` is where the series is named.
    struct Race: Equatable {
        let event: String
        let session: String?
        let source: String
    }

    private static let motorWords = [
        "formula 1", "formula one", "f1", "formula 2", "f2", "formula 3", "f3", "formula e", "e-prix", "motogp",
        "moto2", "moto3", "indycar", "nascar", "wec", "le mans", "world endurance", "wrc", "world rally", "superbike",
        "wsbk", "supercars", "dtm", "motorsport", "motorsports", "motor sport", "motor sports", "motor racing",
        "grand prix",
    ]

    /// A channel, not an event: "(4K) : SKY SPORTS F1", "Live on …".
    private static let channelPattern = #"(?i)(\((4k|uhd|fhd|hd|sd)\)|sky sports|tnt sport|dazn|espn|channel|live on)"#

    /// The session, at the end of the title.
    private static let sessionPattern =
        #"(?i)[\s\-–—:|·,]*\b((free\s+)?practice(\s*\d)?|fp\s*\d|(sprint\s+)?qualifying(\s*\d)?|sprint(\s+(shootout|race))?|(main|feature)\s+race|race(\s*\d)?|warm[\s-]?up|(pre|post)[\s-]?race(\s+show)?|shakedown|highlights|build[\s-]?up)\s*$"#

    private static func mentions(_ words: [String], in text: String) -> Bool {
        words.contains { word in
            text.range(of: #"(^|[^a-z0-9])"# + NSRegularExpression.escapedPattern(for: word) + #"($|[^a-z0-9])"#,
                       options: .regularExpression) != nil
        }
    }

    /// The listing as a motor race's session, when it is one: a motor sport,
    /// no "vs", and not a channel's listing.
    static func race(title: String, genres: [String]) -> Race? {
        let text = ([title] + genres).joined(separator: " ").lowercased()
        // "vs" makes it a contest; "at" does not ("Practice 1 at Yas Marina").
        guard mentions(motorWords, in: text),
              title.range(of: #"(?i)\s(vs\.?|v)\s"#, options: .regularExpression) == nil,
              title.range(of: channelPattern, options: .regularExpression) == nil else { return nil }
        var rest = title
        var session: String?
        if let range = rest.range(of: sessionPattern, options: .regularExpression) {
            session = rest[range].trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|·,"))
            rest = String(rest[..<range.lowerBound])
        }
        // The series and round ahead of the event, and the year.
        for pattern in [
            #"(?i)^\s*(formula\s*(1|one|2|3|e)|f[123]|motogp|moto[23]|indycar|nascar(\s+cup\s+series)?|wec|wrc|wsbk|world\s*sbk|supercars|dtm)\b\s*[-–—:|·]?\s*"#,
            #"(?i)^\s*(round|rd)\s*\d+\s*[-–—:|·]?\s*"#,
            #"\b(19|20)\d\d\b"#,
        ] {
            rest = rest.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let event = rest.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|·,"))
        guard event.rangeOfCharacter(from: .letters) != nil else { return nil }
        return Race(event: event, session: session?.nilIfEmpty, source: text)
    }

    @MainActor
    private static func drawRace(_ race: Race, shape: Shape, file: URL?) async -> Data? {
        let series = promotion(in: race.source)
        var logo: CGImage?
        var answered = true
        if let series { (logo, answered) = await promotionLogo(series) }
        logo = logo.map(trimmed)
        let renderer = ImageRenderer(
            content: BoutArtView(
                kind: .race, event: race.event, seed: series?.key ?? race.event,
                logo: logo, logoTreatment: logo.map(treatment(for:)) ?? .asIs,
                photos: [], shape: shape, session: race.session
            )
            .frame(width: shape.size.width, height: shape.size.height)
        )
        renderer.scale = 1
        guard let image = renderer.cgImage, let data = jpeg(image) else { return nil }
        if answered, let file { try? data.write(to: file, options: .atomic) }
        return data
    }

    private struct Athlete {
        let name: String
        let fullName: String?
        let photo: CGImage?
    }

    /// ESPN's search, then TheSportsDB for a full name ESPN does not know.
    /// A surname alone is trusted only when one person in the sport has it:
    /// a wrong face is worse than none.
    @MainActor
    private static func athlete(named name: String, kind: Bout.Kind) async -> (athlete: Athlete, answered: Bool) {
        let key = "\(kind)|" + name.lowercased()
        if let saved = store.athletes?[key] {
            return (Athlete(name: name, fullName: saved.fullName, photo: await image(at: saved.photo)), true)
        }
        let folded = { (text: String) in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let wanted = folded(name)
        let isFullName = name.split(separator: " ").count >= 2
        func fits(_ candidate: String) -> Bool {
            let candidate = folded(candidate)
            if isFullName { return candidate == wanted }
            return candidate.split(separator: " ").last.map(String.init) == wanted
        }
        let espnSports: Set<String> = kind == .combat ? ["mma", "boxing"] : kind == .tennis ? ["tennis"] : ["golf"]

        var found: (fullName: String, photo: String?)?
        var answered = false
        var components = URLComponents(string: "https://site.web.api.espn.com/apis/common/v3/search")
        components?.queryItems = [
            URLQueryItem(name: "query", value: name), URLQueryItem(name: "type", value: "player"),
            URLQueryItem(name: "limit", value: "10"),
        ]
        if let url = components?.url, let (data, response) = try? await URLSession.shared.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            answered = true
            struct Search: Decodable {
                struct Item: Decodable {
                    struct Headshot: Decodable { let href: String? }
                    let displayName: String?
                    let sport: String?
                    let headshot: Headshot?
                }
                let items: [Item]?
            }
            let matches = ((try? JSONDecoder().decode(Search.self, from: data))?.items ?? []).filter {
                espnSports.contains($0.sport ?? "") && fits($0.displayName ?? "")
            }
            if matches.count == 1, let match = matches.first, let full = match.displayName {
                let photo = match.headshot?.href.flatMap { $0.contains("default") ? nil : $0 }
                found = (full, photo)
            }
        }
        if found == nil, isFullName {
            var tsdb = URLComponents(string: "https://www.thesportsdb.com/api/v1/json/123/searchplayers.php")
            tsdb?.queryItems = [URLQueryItem(name: "p", value: name)]
            if let url = tsdb?.url {
                if let data = await sportsDB(url) {
                    struct Search: Decodable {
                        struct Player: Decodable { let strPlayer: String?; let strCutout: String?; let strThumb: String? }
                        let player: [Player]?
                    }
                    let players = ((try? JSONDecoder().decode(Search.self, from: data))?.player ?? [])
                        .filter { fits($0.strPlayer ?? "") }
                    if players.count == 1, let player = players.first, let full = player.strPlayer {
                        found = (full, player.strCutout?.nilIfEmpty)
                    }
                } else {
                    answered = false
                }
            }
        }
        let photo = await image(at: found?.photo)
        if answered {
            var athletes = store.athletes ?? [:]
            athletes[key] = AthleteRecord(fullName: found?.fullName, photo: photo == nil ? nil : found?.photo, savedAt: Date())
            store.athletes = athletes
            saveStore()
        }
        return (Athlete(name: name, fullName: found?.fullName, photo: photo), answered)
    }

    // MARK: Promotions

    /// A promotion, tour or league a bout can belong to, and where its
    /// official logo is found: ESPN's league logos, else the logo on its
    /// Wikipedia page.
    private struct Promotion {
        let key: String
        /// Words in the listing that name it.
        let words: [String]
        let wikipedia: String
        var espn: String? = nil
        /// Its Wikidata item, whose logo property names the official logo.
        var wikidata: String? = nil
    }

    private static let promotions: [Promotion] = [
        Promotion(key: "ufc", words: ["ufc"], wikipedia: "Ultimate_Fighting_Championship", espn: "ufc", wikidata: "Q186471"),
        Promotion(key: "bkfc", words: ["bkfc", "bare knuckle"], wikipedia: "Bare_Knuckle_Fighting_Championship", wikidata: "Q61653213"),
        Promotion(key: "oktagon", words: ["oktagon"], wikipedia: "Oktagon_MMA", wikidata: "Q89469436"),
        Promotion(key: "pfl", words: ["pfl", "professional fighters league"], wikipedia: "Professional_Fighters_League", espn: "pfl", wikidata: "Q891610"),
        Promotion(key: "bellator", words: ["bellator"], wikipedia: "Bellator_MMA"),
        Promotion(key: "one", words: ["one championship", "one fc", "one fight night", "one friday fights"], wikipedia: "ONE_Championship"),
        Promotion(key: "cagewarriors", words: ["cage warriors"], wikipedia: "Cage_Warriors"),
        Promotion(key: "ksw", words: ["ksw"], wikipedia: "Konfrontacja_Sztuk_Walki", wikidata: "Q3198646"),
        Promotion(key: "glory", words: ["glory"], wikipedia: "Glory_(kickboxing)"),
        Promotion(key: "aew", words: ["aew", "dynamite", "collision"], wikipedia: "All_Elite_Wrestling", wikidata: "Q60324825"),
        Promotion(key: "wwe", words: ["wwe", "smackdown", "raw"], wikipedia: "WWE", wikidata: "Q35339"),
        Promotion(key: "njpw", words: ["njpw", "new japan"], wikipedia: "New_Japan_Pro-Wrestling"),
        Promotion(key: "matchroom", words: ["matchroom"], wikipedia: "Matchroom_Boxing"),
        Promotion(key: "misfits", words: ["misfits"], wikipedia: "Misfits_Boxing"),
        Promotion(key: "atp", words: ["atp"], wikipedia: "ATP_Tour"),
        Promotion(key: "wta", words: ["wta"], wikipedia: "WTA_Tour"),
        Promotion(key: "pdc", words: ["pdc", "darts"], wikipedia: "Professional_Darts_Corporation"),
        Promotion(key: "wst", words: ["wst", "world snooker", "snooker"], wikipedia: "World_Snooker_Tour"),
        // Motor racing series.
        Promotion(key: "f1", words: ["formula 1", "formula one", "f1"], wikipedia: "Formula_One", espn: "f1", wikidata: "Q1968"),
        Promotion(key: "formulae", words: ["formula e", "e-prix"], wikipedia: "Formula_E", wikidata: "Q319565"),
        Promotion(key: "motogp", words: ["motogp", "moto2", "moto3"], wikipedia: "MotoGP", wikidata: "Q10858737"),
        Promotion(key: "indycar", words: ["indycar"], wikipedia: "IndyCar_Series", wikidata: "Q832052"),
        Promotion(key: "nascar", words: ["nascar"], wikipedia: "NASCAR_Cup_Series", wikidata: "Q2707177"),
        Promotion(key: "wec", words: ["wec", "world endurance", "le mans"], wikipedia: "FIA_World_Endurance_Championship"),
        Promotion(key: "wrc", words: ["wrc", "world rally"], wikipedia: "World_Rally_Championship"),
        Promotion(key: "wsbk", words: ["wsbk", "superbike"], wikipedia: "Superbike_World_Championship"),
        Promotion(key: "supercars", words: ["supercars"], wikipedia: "Supercars_Championship"),
    ]

    private static func promotion(in text: String) -> Promotion? {
        promotions.first { promotion in
            promotion.words.contains { word in
                text.range(of: #"(^|[^a-z])"# + NSRegularExpression.escapedPattern(for: word) + #"($|[^a-z])"#,
                           options: .regularExpression) != nil
            }
        }
    }

    /// The promotion's logo, found once and remembered. Answered is false
    /// when a source could not be reached (drawn again later).
    @MainActor
    private static func promotionLogo(_ promotion: Promotion) async -> (logo: CGImage?, answered: Bool) {
        // Versioned: a new source means asking again, not trusting an old "none".
        let key = "2|" + promotion.key
        if let saved = store.promotionLogos?[key] {
            return (saved.isEmpty ? nil : await image(at: saved), true)
        }
        var found: String?
        var answered = true
        if let slug = promotion.espn {
            let address = "https://a.espncdn.com/i/teamlogos/leagues/500/\(slug).png"
            if await image(at: address) != nil { found = address }
        }
        if found == nil, let item = promotion.wikidata {
            (found, answered) = await wikidataLogo(item: item)
        }
        if found == nil, answered {
            (found, answered) = await wikipediaLogo(page: promotion.wikipedia)
        }
        if answered {
            var logos = store.promotionLogos ?? [:]
            logos[key] = found ?? ""
            store.promotionLogos = logos
            saveStore()
        }
        return (await image(at: found), answered)
    }

    private static func wikimediaRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        // Wikimedia asks automated clients to say what they are.
        request.setValue("Omni/1.0 (sports artwork)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// The logo a Wikidata item names (P154), as a PNG drawn by Wikimedia
    /// Commons at a usable size, SVG logos included.
    private static func wikidataLogo(item: String) async -> (address: String?, answered: Bool) {
        var components = URLComponents(string: "https://www.wikidata.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "wbgetclaims"), URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "entity", value: item), URLQueryItem(name: "property", value: "P154"),
        ]
        guard let url = components?.url else { return (nil, true) }
        guard let (data, response) = try? await URLSession.shared.data(for: wikimediaRequest(url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return (nil, false) }
        struct Answer: Decodable {
            struct Claim: Decodable {
                struct Snak: Decodable {
                    struct Value: Decodable { let value: String? }
                    let datavalue: Value?
                }
                let mainsnak: Snak
            }
            let claims: [String: [Claim]]?
        }
        guard let file = (try? JSONDecoder().decode(Answer.self, from: data))?.claims?["P154"]?
            .compactMap({ $0.mainsnak.datavalue?.value }).first else { return (nil, true) }
        var commons = URLComponents(string: "https://commons.wikimedia.org/wiki/Special:FilePath/")
        commons?.path += file
        commons?.queryItems = [URLQueryItem(name: "width", value: "800")]
        return (commons?.url?.absoluteString, true)
    }

    /// The image at the top of a Wikipedia article (its infobox logo),
    /// non-free logos included.
    private static func wikipediaLogo(page: String) async -> (address: String?, answered: Bool) {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "prop", value: "pageimages"), URLQueryItem(name: "piprop", value: "thumbnail"),
            URLQueryItem(name: "pithumbsize", value: "800"),
            URLQueryItem(name: "pilicense", value: "any"), URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "titles", value: page),
        ]
        guard let url = components?.url else { return (nil, true) }
        guard let (data, response) = try? await URLSession.shared.data(for: wikimediaRequest(url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return (nil, false) }
        struct Answer: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct Thumbnail: Decodable { let source: String? }
                    let thumbnail: Thumbnail?
                }
                let pages: [String: Page]?
            }
            let query: Query?
        }
        let source = (try? JSONDecoder().decode(Answer.self, from: data))?.query?.pages?.values
            .compactMap { $0.thumbnail?.source }.first
        return (source, true)
    }

    /// How a logo sits on a dark card: as it is, made white (a dark one-colour
    /// mark, like UFC's black wordmark), or on a white plate (no transparent
    /// background).
    enum LogoTreatment { case asIs, white, knockout, plate }

    static func treatment(for logo: CGImage) -> LogoTreatment {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .asIs }
        context.draw(logo, in: CGRect(x: 0, y: 0, width: side, height: side))
        var transparent = 0, opaque = 0
        var luminance = 0.0, saturation = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            if alpha < 0.1 { transparent += 1; continue }
            guard alpha > 0.5 else { continue }
            let r = Double(pixels[i]) / 255 / alpha, g = Double(pixels[i + 1]) / 255 / alpha, b = Double(pixels[i + 2]) / 255 / alpha
            luminance += 0.2126 * r + 0.7152 * g + 0.0722 * b
            let high = max(r, g, b), low = min(r, g, b)
            saturation += high == 0 ? 0 : (high - low) / high
            opaque += 1
        }
        guard opaque > 0 else { return .asIs }
        if transparent < side * side / 20 {
            // A dark mark on a white box (BKFC's): the white is dropped and
            // the mark drawn in white. Anything with colour keeps its plate.
            return saturation / Double(opaque) < 0.15 ? .knockout : .plate
        }
        let meanLuminance = luminance / Double(opaque), meanSaturation = saturation / Double(opaque)
        return meanLuminance < 0.35 && meanSaturation < 0.3 ? .white : .asIs
    }

    /// The logo without the empty margin around it (ESPN's sit small in a
    /// square), so it is drawn as large as its space allows.
    static func trimmed(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        guard width > 2, height > 2, width * height <= 4_000_000 else { return image }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 12 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return image }
        let pad = max(2, (maxX - minX) / 50)
        // The buffer's rows run bottom-up from the context's origin.
        let rect = CGRect(
            x: max(0, minX - pad), y: max(0, height - 1 - maxY - pad),
            width: min(width, maxX - minX + 1 + pad * 2), height: min(height, maxY - minY + 1 + pad * 2)
        )
        return image.cropping(to: rect) ?? image
    }

    // MARK: Drawing a bout

    @MainActor
    private static func drawBout(_ bout: Bout, shape: Shape, file: URL?) async -> Data? {
        let (first, firstAnswered) = await athlete(named: bout.first, kind: bout.kind)
        let (second, secondAnswered) = await athlete(named: bout.second, kind: bout.kind)
        let promotion = promotion(in: bout.source)
        var logo: CGImage?
        var logoAnswered = true
        if let promotion { (logo, logoAnswered) = await promotionLogo(promotion) }
        logo = logo.map(trimmed)
        // With the logo shown, the event need not repeat the promotion's
        // name: "UFC Fight Night 295" → "Fight Night 295" (but "Oktagon 99"
        // keeps it, a number alone saying nothing).
        var event = bout.event
        if logo != nil, let promotion, let text = event {
            for word in promotion.words {
                let trimmed = text.replacingOccurrences(
                    of: #"(?i)^"# + NSRegularExpression.escapedPattern(for: word) + #"\s+"#, with: "",
                    options: .regularExpression
                )
                if trimmed != text {
                    // "WTA - Singles" → "Singles", not "- Singles".
                    let rest = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|·,"))
                    if rest.rangeOfCharacter(from: .letters) != nil { event = rest }
                    break
                }
            }
        }
        let renderer = ImageRenderer(
            content: BoutArtView(
                // Darts and snooker take their tour's colours; others the names'.
                kind: bout.kind, event: event,
                seed: bout.kind == .other ? (promotion?.key ?? bout.first + bout.second) : bout.first + bout.second,
                logo: logo, logoTreatment: logo.map(treatment(for:)) ?? .asIs,
                photos: [first.photo, second.photo], shape: shape
            )
            .frame(width: shape.size.width, height: shape.size.height)
        )
        renderer.scale = 1
        guard let image = renderer.cgImage, let data = jpeg(image) else { return nil }
        if firstAnswered, secondAnswered, logoAnswered, let file { try? data.write(to: file, options: .atomic) }
        return data
    }

    /// A bout as a fight poster draws it: the corners' colours (red and blue
    /// for a fight) meeting at a slash of light; the promotion's logo and the
    /// event's name; and whichever fighters' photos are known for certain,
    /// one or both. The fighters' names are left to the title beside it.
    private struct BoutArtView: View {
        let kind: Bout.Kind
        let event: String?
        let seed: String
        let logo: CGImage?
        let logoTreatment: LogoTreatment
        /// First and second fighter; nil where no photo was found.
        let photos: [CGImage?]
        let shape: Shape
        /// A race's session ("Practice 1"), on a tag under the event.
        var session: String? = nil

        private var corners: (Color, Color) {
            switch kind {
            case .combat: return (Color(red: 0.80, green: 0.07, blue: 0.13), Color(red: 0.09, green: 0.32, blue: 0.86))
            case .tennis: return (Color(red: 0.16, green: 0.55, blue: 0.30), Color(red: 0.45, green: 0.22, blue: 0.70))
            case .other:
                switch seed {
                case "pdc": return (Color(red: 0.80, green: 0.07, blue: 0.13), Color(red: 0.05, green: 0.50, blue: 0.22))
                case "wst": return (Color(red: 0.04, green: 0.50, blue: 0.22), Color(red: 0.70, green: 0.05, blue: 0.10))
                default: return (FixtureArtwork.colour(seed: seed), FixtureArtwork.colour(seed: String(seed.reversed())))
                }
            case .race:
                // The series' own colours; seed is its key.
                switch seed {
                case "f1": return (Color(red: 0.88, green: 0.02, blue: 0.0), Color(red: 0.42, green: 0.0, blue: 0.02))
                case "motogp": return (Color(red: 0.86, green: 0.08, blue: 0.05), Color(red: 0.30, green: 0.30, blue: 0.34))
                case "formulae": return (Color(red: 0.10, green: 0.45, blue: 0.95), Color(red: 0.36, green: 0.12, blue: 0.70))
                case "indycar": return (Color(red: 0.08, green: 0.30, blue: 0.82), Color(red: 0.82, green: 0.08, blue: 0.10))
                case "nascar": return (Color(red: 0.98, green: 0.72, blue: 0.0), Color(red: 0.82, green: 0.08, blue: 0.10))
                default: return (FixtureArtwork.colour(seed: seed), FixtureArtwork.colour(seed: String(seed.reversed())))
                }
            }
        }

        /// Where the art sits across the width: the middle, or (Apple TV and
        /// Mac backdrops) the right two-fifths, clear of their titles.
        private var centreX: CGFloat { shape == .backdrop ? 0.775 : 0.5 }

        var body: some View {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    Color(red: 0.04, green: 0.04, blue: 0.06)
                    backdrop(size)
                    fighters(size)
                    // Darkens behind the logo and event so they read over a photo.
                    RadialGradient(
                        colors: [.black.opacity(0.55), .clear],
                        center: UnitPoint(x: centreX, y: (hasPhoto ? layout(size).logoY : solo(size).centreY) / size.height),
                        startRadius: 0, endRadius: max(size.width, size.height) * 0.35
                    )
                    masthead(size)
                }
            }
            .background(Color.black)
        }

        @ViewBuilder
        private func backdrop(_ size: CGSize) -> some View {
            if kind == .race { raceBackdrop(size) } else { boutBackdrop(size) }
        }

        /// A race: the series' colour from one corner, speed lines across,
        /// and a chequered flag fading in along the bottom.
        private func raceBackdrop(_ size: CGSize) -> some View {
            let (main, second) = corners
            let reach = max(size.width, size.height) * (shape == .backdrop ? 0.55 : 0.9)
            let cx = size.width * centreX
            let square = max(size.width, size.height) * 0.035
            return ZStack {
                RadialGradient(colors: [main.opacity(0.95), main.opacity(0.35), .clear],
                               center: UnitPoint(x: shape == .backdrop ? 0.6 : 0.05, y: 0.15),
                               startRadius: 0, endRadius: reach)
                RadialGradient(colors: [second.opacity(0.8), second.opacity(0.25), .clear],
                               center: UnitPoint(x: 1, y: 0.9), startRadius: 0, endRadius: reach * 0.8)
                // Speed lines, leaning forward.
                Path { path in
                    let lean = size.height * 0.35
                    for (index, offset) in [-0.22, -0.16, 0.18].enumerated() {
                        let x = cx + size.width * offset + CGFloat(index) * 2
                        path.move(to: CGPoint(x: x + lean, y: 0))
                        path.addLine(to: CGPoint(x: x - lean, y: size.height))
                    }
                }
                .stroke(.white.opacity(0.18), lineWidth: max(3, size.width * 0.006))
                // The chequered flag, two rows deep at the bottom.
                Path { path in
                    let columns = Int(size.width / square) + 2
                    for row in 0..<3 {
                        for column in 0..<columns where (row + column) % 2 == 0 {
                            path.addRect(CGRect(x: CGFloat(column) * square,
                                                y: size.height - CGFloat(row + 1) * square,
                                                width: square, height: square))
                        }
                    }
                }
                .fill(.white.opacity(0.16))
                .mask(LinearGradient(colors: [.clear, .black, .black.opacity(0.3)],
                                     startPoint: .leading, endPoint: .trailing))
                LinearGradient(colors: [.white.opacity(0.06), .clear, .black.opacity(0.45)],
                               startPoint: .top, endPoint: .bottom)
                if shape == .backdrop {
                    LinearGradient(colors: [.black, .black.opacity(0.0)],
                                   startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5))
                }
            }
        }

        private func boutBackdrop(_ size: CGSize) -> some View {
            let (left, right) = corners
            let cx = size.width * centreX
            let reach = max(size.width, size.height) * (shape == .backdrop ? 0.5 : 0.85)
            return ZStack {
                RadialGradient(colors: [left.opacity(0.95), left.opacity(0.35), .clear],
                               center: UnitPoint(x: shape == .backdrop ? 0.55 : 0, y: 0.55),
                               startRadius: 0, endRadius: reach)
                RadialGradient(colors: [right.opacity(0.95), right.opacity(0.35), .clear],
                               center: UnitPoint(x: 1, y: 0.45), startRadius: 0, endRadius: reach)
                Path { path in
                    let lean = size.height * 0.16
                    path.move(to: CGPoint(x: cx + lean, y: 0))
                    path.addLine(to: CGPoint(x: cx - lean, y: size.height))
                }
                .stroke(.white.opacity(0.75), lineWidth: max(4, size.width * 0.004))
                .shadow(color: .white.opacity(0.8), radius: 18)
                .shadow(color: .white.opacity(0.4), radius: 60)
                LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
                if shape == .backdrop {
                    LinearGradient(colors: [.black, .black.opacity(0.0)],
                                   startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5))
                }
            }
        }

        /// Where things go, per shape. An iPhone page shows only the middle
        /// three-fifths of a landscape picture, under its status bar, with
        /// its title over the lower half; a portrait hero covers the lower
        /// third; Apple TV and Mac backdrops keep to the right two-fifths.
        private struct Layout {
            let logoY: CGFloat, logoHeight: CGFloat, logoWidth: CGFloat
            let eventY: CGFloat, eventFont: CGFloat, eventWidth: CGFloat, eventLines: Int
            /// Photos: their height, the middle of their row, and how far
            /// each sits from the centre.
            let photoHeight: CGFloat, photoY: CGFloat, photoSpread: CGFloat
        }

        private func layout(_ size: CGSize) -> Layout {
            let w = size.width, h = size.height
            switch shape {
            case .portrait:
                return Layout(logoY: h * 0.1, logoHeight: h * 0.12, logoWidth: w * 0.7,
                              eventY: h * 0.235, eventFont: w * 0.12, eventWidth: w * 0.92, eventLines: 2,
                              photoHeight: h * 0.36, photoY: h * 0.53, photoSpread: w * 0.24)
            case .landscape:
                return Layout(logoY: h * 0.27, logoHeight: h * 0.17, logoWidth: w * 0.3,
                              eventY: h * 0.45, eventFont: h * 0.075, eventWidth: w * 0.56, eventLines: 1,
                              photoHeight: h * 0.78, photoY: h * 0.56, photoSpread: w * 0.21)
            case .backdrop:
                return Layout(logoY: h * 0.3, logoHeight: h * 0.18, logoWidth: w * 0.26,
                              eventY: h * 0.5, eventFont: h * 0.07, eventWidth: w * 0.4, eventLines: 2,
                              photoHeight: h * 0.8, photoY: h * 0.55, photoSpread: w * 0.12)
            case .card:
                return Layout(logoY: h * 0.32, logoHeight: h * 0.3, logoWidth: w * 0.42,
                              eventY: h * 0.68, eventFont: h * 0.12, eventWidth: w * 0.86, eventLines: 1,
                              photoHeight: h * 0.95, photoY: h * 0.53, photoSpread: w * 0.33)
            }
        }

        @ViewBuilder
        private func fighters(_ size: CGSize) -> some View {
            let spot = layout(size)
            let cx = size.width * centreX
            let (left, right) = corners
            let known = photos.enumerated().compactMap { index, photo in photo.map { (index, $0) } }
            if shape == .portrait, let (index, image) = known.first {
                // A poster: one fighter, as large as the width allows,
                // standing on the bottom edge.
                let aspect = CGFloat(image.height) / CGFloat(max(1, image.width))
                let height = min(size.width * 1.05 * aspect, size.height * 0.62)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: height)
                    .shadow(color: (index == 0 ? left : right).opacity(0.8), radius: height * 0.05)
                    .position(x: size.width / 2, y: size.height - height / 2)
            } else if shape != .portrait {
            ForEach(known, id: \.0) { index, image in
                // One fighter alone stands in his own corner, not the middle.
                let side: CGFloat = index == 0 ? -1 : 1
                fighter(image, height: spot.photoHeight, accent: index == 0 ? left : right, fadesTowards: side)
                    .position(x: cx + side * spot.photoSpread, y: spot.photoY)
            }
            }
        }

        private func fighter(_ image: CGImage, height: CGFloat, accent: Color, fadesTowards side: CGFloat) -> some View {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: height)
                .shadow(color: accent.opacity(0.8), radius: height * 0.05)
                // Fades out at the bottom, into the card.
                .mask(LinearGradient(colors: [.black, .black, .black.opacity(0)],
                                     startPoint: .top, endPoint: .bottom))
        }

        /// With no fighter to show, the logo and event are the whole picture:
        /// stacked, centred and as large as the shape allows, so they read on
        /// the smallest tile. Landscape keeps to an iPhone page's safe zone
        /// (middle three-fifths, between the status bar and the title).
        private struct Solo {
            let centreY: CGFloat, logoWidth: CGFloat, logoHeight: CGFloat
            let eventFont: CGFloat, eventWidth: CGFloat, eventLines: Int, gap: CGFloat
        }

        private func solo(_ size: CGSize) -> Solo {
            let w = size.width, h = size.height
            switch shape {
            case .portrait:
                return Solo(centreY: h * 0.47, logoWidth: w * 0.9, logoHeight: h * 0.3,
                            eventFont: w * 0.21, eventWidth: w * 0.94, eventLines: 2, gap: h * 0.035)
            case .landscape where session != nil:
                // A race's session tag too: a smaller logo keeps all three
                // above the page title (from ~57% down).
                return Solo(centreY: h * 0.355, logoWidth: w * 0.34, logoHeight: h * 0.14,
                            eventFont: h * 0.1, eventWidth: w * 0.56, eventLines: 1, gap: h * 0.02)
            case .landscape:
                return Solo(centreY: h * 0.37, logoWidth: w * 0.42, logoHeight: h * 0.22,
                            eventFont: h * 0.11, eventWidth: w * 0.56, eventLines: 1, gap: h * 0.025)
            case .backdrop:
                return Solo(centreY: h * 0.45, logoWidth: w * 0.32, logoHeight: h * 0.28,
                            eventFont: h * 0.1, eventWidth: w * 0.4, eventLines: 2, gap: h * 0.03)
            case .card:
                return Solo(centreY: h * 0.5, logoWidth: w * 0.62, logoHeight: h * 0.42,
                            eventFont: h * 0.2, eventWidth: w * 0.92, eventLines: 1, gap: h * 0.04)
            }
        }

        private var hasPhoto: Bool { photos.contains { $0 != nil } }

        /// The promotion's logo over the event's name; the name alone, large,
        /// without a logo.
        @ViewBuilder
        private func masthead(_ size: CGSize) -> some View {
            let spot = layout(size)
            let cx = size.width * centreX
            if !hasPhoto {
                let solo = solo(size)
                VStack(spacing: solo.gap) {
                    if let logo {
                        logoView(logo, width: solo.logoWidth, height: solo.logoHeight)
                        if let event {
                            eventText(event, font: solo.eventFont, width: solo.eventWidth, lines: solo.eventLines)
                        }
                    } else if let event {
                        eventText(event, font: solo.eventFont * 1.6, width: solo.eventWidth,
                                  lines: solo.eventLines + 1)
                    }
                    if let session {
                        sessionTag(session, font: solo.eventFont * 0.62)
                    }
                }
                .position(x: cx, y: solo.centreY)
            } else if let logo {
                logoView(logo, width: spot.logoWidth, height: spot.logoHeight)
                    .position(x: cx, y: spot.logoY)
                if let event {
                    eventText(event, font: spot.eventFont, width: spot.eventWidth, lines: spot.eventLines)
                        .position(x: cx, y: spot.eventY)
                }
            } else if let event {
                // No logo: the event is the headline, between where the logo
                // and the line under it would be.
                eventText(event, font: spot.eventFont * 1.6, width: spot.eventWidth, lines: 2)
                    .position(x: cx, y: (spot.logoY + spot.eventY) / 2)
            }
        }

        @ViewBuilder
        private func logoView(_ logo: CGImage, width: CGFloat, height: CGFloat) -> some View {
            let image = Image(decorative: logo, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            switch logoTreatment {
            case .asIs:
                image.frame(maxWidth: width, maxHeight: height)
                    .shadow(color: .black.opacity(0.6), radius: height * 0.08)
            case .white:
                image.colorInvert()
                    .frame(maxWidth: width, maxHeight: height)
                    .shadow(color: .black.opacity(0.6), radius: height * 0.08)
            case .knockout:
                // Dark parts become opaque white, the white box transparent.
                Color.white
                    .mask(image.colorInvert().luminanceToAlpha())
                    .aspectRatio(CGFloat(logo.width) / CGFloat(max(1, logo.height)), contentMode: .fit)
                    .frame(maxWidth: width, maxHeight: height)
                    .shadow(color: .black.opacity(0.6), radius: height * 0.08)
            case .plate:
                image.frame(maxWidth: width * 0.8, maxHeight: height * 0.8)
                    .padding(height * 0.1)
                    .background(RoundedRectangle(cornerRadius: height * 0.14, style: .continuous).fill(.white))
                    .shadow(color: .black.opacity(0.5), radius: height * 0.08, y: height * 0.03)
            }
        }

        private func sessionTag(_ text: String, font: CGFloat) -> some View {
            Text(text.uppercased())
                .font(.system(size: font, weight: .heavy))
                .fontWidth(.condensed)
                .tracking(font * 0.08)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, font * 0.7)
                .padding(.vertical, font * 0.25)
                .background(Capsule().fill(corners.0))
                .shadow(color: .black.opacity(0.5), radius: font * 0.2, y: font * 0.05)
        }

        private func eventText(_ text: String, font: CGFloat, width: CGFloat, lines: Int) -> some View {
            Text(text.uppercased())
                .font(.system(size: font, weight: .black))
                .fontWidth(.condensed)
                .tracking(font * 0.04)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(lines)
                .minimumScaleFactor(0.45)
                .frame(width: width)
                .shadow(color: .black.opacity(0.7), radius: font * 0.15, y: font * 0.04)
        }
    }

    // MARK: The picture

    /// Two halves split on a slant, each in its team's colour with a band of
    /// its second colour; the crests large on their sides; the competition's
    /// badge between them, smaller than the crests.
    private struct FixtureArtView: View {
        let home: Team
        let away: Team
        let badge: CGImage?
        let label: String?
        let shape: Shape

        private var isPortrait: Bool { shape == .portrait }

        var body: some View {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    half(home, size: size, isFirst: true)
                    half(away, size: size, isFirst: false)
                    seam(size: size)
                    // Light from above, shade below.
                    LinearGradient(
                        colors: [.white.opacity(0.10), .clear, .black.opacity(0.35)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if isPortrait {
                        // Stacked: home above the seam, away below, the
                        // badge on the seam. All above the lower third, which
                        // a portrait hero covers with its text.
                        let crest = size.width * 0.38
                        crestView(home, size: crest).position(x: size.width / 2, y: size.height * 0.15)
                        centre(badgeSize: crest * 0.46).position(x: size.width / 2, y: size.height * 0.365)
                        crestView(away, size: crest).position(x: size.width / 2, y: size.height * 0.575)
                    } else if shape == .backdrop {
                        // The match in the right two-fifths: the left is where
                        // an Apple TV or Mac hero and page put their title
                        // (which can run past half the width) and buttons.
                        let crest = size.height * 0.4
                        let row = size.height * 0.42
                        crestView(home, size: crest).position(x: size.width * 0.59, y: row)
                        centre(badgeSize: crest * 0.48).position(x: size.width * 0.745, y: row)
                        crestView(away, size: crest).position(x: size.width * 0.875, y: row)
                    } else {
                        // Side by side, the badge on the seam between them —
                        // close enough in that a narrower header cropping
                        // the sides keeps both crests whole.
                        // A little above the middle: a page's title sits
                        // over the art's lower part.
                        let crest = size.height * 0.48
                        let row = size.height * 0.4
                        crestView(home, size: crest).position(x: size.width * 0.3, y: row)
                        centre(badgeSize: crest * 0.5).position(x: size.width / 2, y: row)
                        crestView(away, size: crest).position(x: size.width * 0.7, y: row)
                    }
                }
            }
            .background(Color.black)
        }

        /// The seam's two ends. Landscape: a slant from top to bottom, home on
        /// the left. Portrait: a slant from side to side, home on top.
        private func seamEnds(_ size: CGSize) -> (CGPoint, CGPoint) {
            switch shape {
            case .portrait:
                return (CGPoint(x: 0, y: size.height * 0.43), CGPoint(x: size.width, y: size.height * 0.30))
            case .landscape, .card:
                return (CGPoint(x: size.width * 0.57, y: 0), CGPoint(x: size.width * 0.43, y: size.height))
            case .backdrop:
                // Through the badge, between the two crests on the right.
                return (CGPoint(x: size.width * 0.8, y: 0), CGPoint(x: size.width * 0.67, y: size.height))
            }
        }

        private func halfPath(size: CGSize, isFirst: Bool) -> Path {
            Path { path in
                let (start, end) = seamEnds(size)
                let corners: [CGPoint]
                if isPortrait {
                    corners = isFirst
                        ? [.zero, CGPoint(x: size.width, y: 0), end, start]
                        : [start, end, CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)]
                } else {
                    corners = isFirst
                        ? [.zero, start, end, CGPoint(x: 0, y: size.height)]
                        : [start, CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), end]
                }
                path.addLines(corners)
                path.closeSubpath()
            }
        }

        private func half(_ team: Team, size: CGSize, isFirst: Bool) -> some View {
            ZStack {
                team.colour
                // A band of the second colour across the side, running with
                // the seam.
                Rectangle()
                    .fill(team.secondColour.opacity(0.85))
                    .frame(width: max(size.width, size.height) * 1.8, height: min(size.width, size.height) * 0.13)
                    .rotationEffect(.degrees(isPortrait ? -7.5 : -58))
                    .offset(
                        x: isPortrait ? 0 : (isFirst ? -size.width * 0.30 : size.width * 0.30),
                        y: isPortrait ? (isFirst ? -size.height * 0.30 : size.height * 0.36) : 0
                    )
                // Depth: darker towards the outside edge.
                LinearGradient(
                    colors: [.black.opacity(0.35), .clear],
                    startPoint: isPortrait ? (isFirst ? .top : .bottom) : (isFirst ? .leading : .trailing),
                    endPoint: isPortrait ? (isFirst ? .bottom : .top) : (isFirst ? .trailing : .leading)
                )
            }
            .frame(width: size.width, height: size.height)
            .clipShape(halfPath(size: size, isFirst: isFirst))
        }

        private func seam(size: CGSize) -> some View {
            Path { path in
                let (start, end) = seamEnds(size)
                path.move(to: start)
                path.addLine(to: end)
            }
            .stroke(Color.black.opacity(0.55), lineWidth: isPortrait ? 14 : 16)
            .shadow(color: .black.opacity(0.6), radius: 18)
        }

        private func crestView(_ team: Team, size: CGFloat) -> some View {
            Group {
                if let crest = team.crest {
                    VStack(spacing: size * 0.06) {
                        Image(decorative: crest, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .modifier(FlagFrame(isFlag: team.isFlag, size: size))
                        // A flag says less than a crest: name the side.
                        if team.isFlag {
                            Text(team.name)
                                .font(.system(size: size * 0.12, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                    }
                } else {
                    VStack(spacing: size * 0.06) {
                        Circle()
                            .fill(team.colour)
                            .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: size * 0.03))
                            .overlay(
                                Text(Self.monogram(team.name))
                                    .font(.system(size: size * 0.3, weight: .heavy))
                                    .foregroundStyle(.white)
                            )
                            .frame(width: size * 0.78, height: size * 0.78)
                        // No crest to recognise it by: name it.
                        Text(team.name)
                            .font(.system(size: size * 0.11, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                    }
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.55), radius: size * 0.06, y: size * 0.03)
        }

        /// The competition's badge on a dark plate, or "VS" without one; a
        /// match label under it when there is one.
        private func centre(badgeSize: CGFloat) -> some View {
            VStack(spacing: badgeSize * 0.12) {
                ZStack {
                    RoundedRectangle(cornerRadius: badgeSize * 0.22, style: .continuous)
                        .fill(Color.black.opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: badgeSize * 0.22, style: .continuous)
                                .stroke(.white.opacity(0.35), lineWidth: 3)
                        )
                    if let badge {
                        Image(decorative: badge, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(badgeSize * 0.14)
                    } else {
                        Text("VS")
                            .font(.system(size: badgeSize * 0.34, weight: .heavy))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: badgeSize, height: badgeSize)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                if let label {
                    Text(label.uppercased())
                        .font(.system(size: badgeSize * 0.13, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .frame(width: badgeSize * 1.8)
                }
            }
        }

        /// A flag gets rounded corners and a thin edge, as a badge would.
        struct FlagFrame: ViewModifier {
            let isFlag: Bool
            let size: CGFloat

            func body(content: Content) -> some View {
                if isFlag {
                    content
                        .frame(width: size * 0.82)
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.06, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.06, style: .continuous)
                                .stroke(.white.opacity(0.7), lineWidth: size * 0.015)
                        )
                } else {
                    content
                }
            }
        }

        /// "Stade Rennais" → "SR", "Juventus" → "JUV".
        private static func monogram(_ name: String) -> String {
            let words = name.split(separator: " ").filter { !$0.isEmpty }
            if words.count >= 2 { return words.prefix(3).compactMap(\.first).map(String.init).joined().uppercased() }
            return String(name.prefix(3)).uppercased()
        }
    }
}

/// Answers `omni-fixture` addresses with `FixtureArtwork`'s picture, so the
/// image loaders that use the shared session (and the poster cache, which is
/// given it too) treat match art like any other.
final class FixtureArtURLProtocol: URLProtocol, @unchecked Sendable {
    private var drawing: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == FixtureArtwork.scheme
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        drawing = Task { [weak self] in
            let data = await FixtureArtwork.imageData(for: url)
            guard let self, !Task.isCancelled else { return }
            if let data,
               let response = HTTPURLResponse(
                   url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                   headerFields: ["Content-Type": "image/jpeg", "Content-Length": String(data.count)]
               ) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
            }
        }
    }

    override func stopLoading() {
        drawing?.cancel()
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
