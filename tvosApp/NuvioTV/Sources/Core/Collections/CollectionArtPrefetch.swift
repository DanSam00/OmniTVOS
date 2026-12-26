import Foundation

/// Fetches the covers of Home's collection rows (Directors, Franchises,
/// Streaming Services…) ahead of the rows being drawn.
///
/// Each folder's cover is a separate download that can take seconds, and
/// they were only started when a tile came on screen. Now they start as soon as the profile is
/// in, a few at a time, into `PosterArtworkCache` (on disk across launches),
/// and again whenever the collections change.
enum CollectionArtPrefetch {
    /// Pixels a folder cover is decoded at: enough for a tile on a 4K TV.
    static let coverPixels = 900
    /// Tiles of each row fetched before any row's remainder.
    static let tilesFirst = 8
    /// Covers decoded ahead: the first few rows'.
    private static let decodedAhead = 32

    @MainActor private static var observer: NSObjectProtocol?
    @MainActor private static var pending: Task<Void, Never>?

    @MainActor
    static func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: CollectionsStore.changedNotification, object: nil, queue: .main
            ) { _ in
                Task { @MainActor in schedule(after: 1) }
            }
        }
        schedule(after: 0)
    }

    @MainActor
    private static func schedule(after seconds: Double) {
        pending?.cancel()
        pending = Task(priority: .utility) {
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            let urls = await MainActor.run { coverURLs() }
            await PosterArtworkCache.shared.prefetchCovers(
                urls, maxPixelSize: coverPixels, decoded: decodedAhead
            )
        }
    }

    /// The first tiles of every row, in Home's order, then the rest of each:
    /// what shows without scrolling sideways comes first. Only covers — the
    /// wordmarks are drawn from another cache, so fetching them here was
    /// wasted and held the covers up.
    @MainActor
    private static func coverURLs() -> [URL] {
        ordered(TVHomeSection.collectionRows().map { $0.collectionFolders.map(\.coverImageUrl) })
    }

    static func ordered(_ rows: [[String?]]) -> [URL] {
        var seen = Set<String>()
        let raw = rows.flatMap { $0.prefix(tilesFirst) } + rows.flatMap { $0.dropFirst(tilesFirst) }
        return raw.compactMap { value in
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  text.hasPrefix("http"), let url = URL(string: text),
                  seen.insert(text).inserted else { return nil }
            return url
        }
    }
}
