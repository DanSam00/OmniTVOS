// Building blocks shared by the iPhone screens.
//
// The tvOS views are laid out in fixed 1080p points around the focus engine;
// none of that carries to a touch screen that is 400pt wide. The phone UI is a
// separate, adaptive view layer over the same models, stores and view models.
#if os(iOS)
import SwiftUI

/// The safe-area insets on each side. Kept apart because they differ: the
/// iPhone Duo keeps its status column and tab bar down one edge only, and
/// in landscape the Dynamic Island is on one side.
struct PhoneSideInsets: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    init(leading: CGFloat = 0, trailing: CGFloat = 0) {
        self.leading = leading
        self.trailing = trailing
    }

    init(_ insets: EdgeInsets) {
        leading = insets.leading
        trailing = insets.trailing
    }
}

extension View {
    func safeAreaPadding(_ insets: PhoneSideInsets) -> some View {
        safeAreaPadding(.leading, insets.leading)
            .safeAreaPadding(.trailing, insets.trailing)
    }

    func padding(_ insets: PhoneSideInsets, plus extra: CGFloat = 0) -> some View {
        padding(.leading, insets.leading + extra)
            .padding(.trailing, insets.trailing + extra)
    }
}

/// Landscape by the screen's shape, not its size class: on a large screen
/// such as the iPhone Duo's the vertical size class stays regular when it
/// turns, so the layouts never noticed.
func phoneIsLandscape(width: CGFloat, height: CGFloat, fallback: Bool) -> Bool {
    guard width > 0, height > 0 else { return fallback }
    return width > height
}

enum PhoneLayout {
    static let gutter: CGFloat = 16
    static let posterWidth: CGFloat = 112
    static let posterAspect: CGFloat = 1.5
    static let landscapeWidth: CGFloat = 240
}

/// Which shared decoded-image cache a picture goes through. Both downsample
/// once and keep the result in memory, so a card scrolled back into view or
/// a carousel page swiped back to draws at once instead of fetching and
/// decoding the full-size original again, as `AsyncImage` did.
enum PhoneArtKind {
    /// Posters, logos and stills, decoded at card size.
    case poster
    /// Hero and page backdrops, decoded at screen size.
    case backdrop
    /// A collection folder's cover, saved on disk and fetched ahead by
    /// `CollectionArtPrefetch`.
    case cover
}

enum PhoneImageLoader {
    static func image(for urlString: String?, kind: PhoneArtKind) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        switch kind {
        case .poster:
            return await PosterArtworkCache.shared.image(for: url, maxPixelSize: 600)
        case .backdrop:
            return await BackdropImageCache.shared.image(for: url)
        case .cover:
            return await PosterArtworkCache.shared.image(
                for: url, maxPixelSize: CollectionArtPrefetch.coverPixels, isCover: true
            )
        }
    }

    /// Warms the caches, so the next carousel page is ready before it slides in.
    static func prefetch(_ urls: [String?], kind: PhoneArtKind) {
        for url in urls.compactMap({ $0 }) {
            Task.detached(priority: .utility) { _ = await image(for: url, kind: kind) }
        }
    }
}

/// Remote artwork with a quiet placeholder.
///
/// Catalogs often hand over small art (Cinemeta's posters are 300px wide,
/// short of a card on a 3x screen). The catalog's image is shown first, then
/// replaced by the smallest larger rendition the same host serves that is
/// sharp at the size this view is actually drawn — the small one stays as
/// the fallback if the larger one is missing or slow.
struct PhoneArtwork: View {
    let url: String?
    var contentMode: ContentMode = .fill
    var kind: PhoneArtKind = .poster
    /// Lighten black ink so a logo shows on a dark tile (`DarkLogoInk`).
    var lightensDarkInk = false
    /// Tried in order when `url` does not load (an episode still that was
    /// never published, say), so the tile shows the show's art, not nothing.
    var fallbacks: [String?] = []

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var loadedURL: String?
    @State private var pixelWidth: CGFloat = 0
    /// A fallback is showing: `url` itself failed, so no sharper copy of it.
    @State private var showsFallback = false

    /// A cover already in memory, so its tile is never blank first.
    private var immediateCover: UIImage? {
        guard kind == .cover, let coverURL = url.flatMap(URL.init(string:)),
              let raw = PosterArtworkCache.shared.cachedImage(
                  for: coverURL, maxPixelSize: CollectionArtPrefetch.coverPixels
              ) else { return nil }
        return lightensDarkInk ? DarkLogoInk.cachedResult(for: coverURL, original: raw) : raw
    }

    private var sharperURL: String? {
        url.flatMap { PhoneArtUpgrade.sharper(than: $0, pixelWidth: pixelWidth, kind: kind) }
    }

    var body: some View {
        ZStack {
            if let shown = (loadedURL == url ? image : nil) ?? immediateCover {
                Image(uiImage: shown)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                Rectangle().fill(Color.white.opacity(0.08))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            pixelWidth = width * displayScale
        }
        .task(id: "\(url ?? "")|\(sharperURL ?? "")") {
            if loadedURL != url || image == nil {
                var loaded = await lightenedIfAsked(
                    PhoneImageLoader.image(for: url, kind: kind), url: url
                )
                var fellBack = false
                for fallback in fallbacks where loaded == nil && fallback != nil && fallback != url {
                    guard !Task.isCancelled else { return }
                    loaded = await lightenedIfAsked(
                        PhoneImageLoader.image(for: fallback, kind: kind), url: fallback
                    )
                    fellBack = loaded != nil
                }
                guard !Task.isCancelled else { return }
                showsFallback = fellBack
                withAnimation(.easeOut(duration: 0.2)) {
                    image = loaded
                    loadedURL = url
                }
            }
            guard !showsFallback, let sharperURL else { return }
            guard let sharp = await lightenedIfAsked(
                      PhoneImageLoader.image(for: sharperURL, kind: kind), url: sharperURL
                  ),
                  !Task.isCancelled else { return }
            // Same picture at a higher resolution: swapped without a fade.
            image = sharp
            loadedURL = url
        }
    }
}

extension PhoneArtwork {
    fileprivate func lightenedIfAsked(_ image: UIImage?, url: String?) async -> UIImage? {
        guard lightensDarkInk, let image, let imageURL = url.flatMap(URL.init(string:)) else { return image }
        return await DarkLogoInk.lightened(image, url: imageURL) ?? image
    }
}

/// Larger renditions of the same artwork, from hosts whose URLs name the size.
enum PhoneArtUpgrade {
    /// metahub (Cinemeta): /poster|background|logo/small|medium|large/.
    private static let metahubSizes: [(name: String, width: CGFloat)] = [
        ("small", 300), ("medium", 500), ("large", 780)
    ]
    /// TMDB's /t/p/wNNN/ widths, posters and backdrops.
    private static let tmdbPosterWidths: [CGFloat] = [92, 154, 185, 342, 500, 780]
    private static let tmdbBackdropWidths: [CGFloat] = [300, 780, 1280]

    /// A sharper URL for `pixelWidth`, or nil when the current one already
    /// suffices or the host isn't one whose sizes are known.
    static func sharper(than url: String, pixelWidth: CGFloat, kind: PhoneArtKind) -> String? {
        guard pixelWidth > 1 else { return nil }
        if url.contains("images.metahub.space/") {
            for current in metahubSizes {
                for segment in ["/poster/", "/background/", "/logo/"] {
                    let token = segment + current.name + "/"
                    guard url.contains(token) else { continue }
                    guard current.width < pixelWidth,
                          let target = metahubSizes.first(where: { $0.width >= pixelWidth }) ?? metahubSizes.last,
                          target.width > current.width else { return nil }
                    return url.replacingOccurrences(of: token, with: segment + target.name + "/")
                }
            }
            return nil
        }
        if url.contains("image.tmdb.org/t/p/w"),
           let range = url.range(of: #"/t/p/w(\d+)/"#, options: .regularExpression) {
            let digits = url[range].dropFirst("/t/p/w".count).dropLast()
            guard let current = Double(digits).map({ CGFloat($0) }), current < pixelWidth else { return nil }
            // The current width says which family the image is: 92–500 are
            // poster-only, 300 and 1280 backdrop-only; 780 is in both, so
            // the view's kind decides.
            let widths: [CGFloat]
            if [92, 154, 185, 342, 500].contains(current) {
                widths = tmdbPosterWidths
            } else if current == 300 || current == 1280 {
                widths = tmdbBackdropWidths
            } else {
                widths = kind == .poster ? tmdbPosterWidths : tmdbBackdropWidths
            }
            guard let target = widths.first(where: { $0 >= pixelWidth }) ?? widths.last,
                  target > current else { return nil }
            return url.replacingCharacters(in: range, with: "/t/p/w\(Int(target))/")
        }
        return nil
    }
}

/// A title's logo art, or its name in type when there is no logo or the image
/// fails — never an empty grey box where the title should be.
struct PhoneTitleLogo: View {
    let meta: NuvioMeta
    var maxWidth: CGFloat = 240
    var maxHeight: CGFloat = 90

    private enum State { case loading, loaded(UIImage), failed }
    @SwiftUI.State private var state: State = .loading

    var body: some View {
        Group {
            switch state {
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .bottomLeading)
            case .failed:
                name
            case .loading:
                Color.clear.frame(width: maxWidth, height: maxHeight * 0.6)
            }
        }
        .task(id: meta.logoUrl) {
            guard meta.logoUrl != nil else { state = .failed; return }
            var image = await PhoneImageLoader.image(for: meta.logoUrl, kind: .poster)
            // Black ink vanishes on the dark screens behind it.
            if let loaded = image, let url = meta.logoUrl.flatMap(URL.init(string:)) {
                image = await DarkLogoInk.lightened(loaded, url: url) ?? loaded
            }
            guard !Task.isCancelled else { return }
            state = image.map(State.loaded) ?? .failed
        }
    }

    private var name: some View {
        Text(meta.name)
            .font(.largeTitle.weight(.bold))
            .lineLimit(2)
            .minimumScaleFactor(0.7)
    }
}

struct PhonePosterCard: View {
    let meta: NuvioMeta
    var width: CGFloat = PhoneLayout.posterWidth
    /// Titles under posters: Settings → Layout → Poster Labels, off by default
    /// as on the TV. Search and Library pass true, where the name is the point.
    var showsLabel: Bool = true

    @AppStorage(SettingsKey.cardCornerRadius) private var cornerRadiusRaw = CardCornerRadiusOption.subtle.rawValue

    /// The TV radii are for a 210pt card; scaled to this one's width.
    private var cornerRadius: CGFloat {
        CardCornerRadiusOption.from(rawValue: cornerRadiusRaw).radius * width / 210
    }

    var body: some View {
        // A match on screen is drawn ahead of the rest of the queue.
        tileBody.onAppear { FixtureArtwork.prioritise(meta) }
    }

    @ViewBuilder
    private var tileBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            PhoneArtwork(url: meta.posterUrl ?? meta.backgroundUrl)
                .frame(width: width, height: width * PhoneLayout.posterAspect)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    if meta.posterUrl == nil {
                        Text(meta.name)
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(8)
                    }
                }
            if showsLabel {
                Text(meta.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Continue Watching card: the landscape still with a progress bar.
struct PhoneContinueCard: View {
    let item: ContinueWatchingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                PhoneArtwork(url: item.episodeThumbnailOverride ?? item.meta.backgroundUrl ?? item.meta.posterUrl)
                    .frame(width: PhoneLayout.landscapeWidth, height: PhoneLayout.landscapeWidth * 9 / 16)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                if item.progress > 0 {
                    GeometryReader { proxy in
                        Capsule().fill(Color.white.opacity(0.25))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.white)
                                    .frame(width: proxy.size.width * min(max(item.progress, 0), 1))
                            }
                    }
                    .frame(height: 3)
                    .padding(8)
                }
            }
            .frame(width: PhoneLayout.landscapeWidth, height: PhoneLayout.landscapeWidth * 9 / 16)
            // Still to air: when, and on the day a countdown to it.
            .overlay(alignment: .topLeading) {
                if ContinueWatchingSortPolicy.isUpcomingItem(item) {
                    CountdownBadgeText(countdown: item.badgeCountdown, text: item.upNextBadgeText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(item.meta.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if PhoneLive.isLive(item) {
                PhoneLiveBadge(font: .caption.weight(.semibold))
            } else {
                // A match or a suggestion says when, or that it is one.
                CountdownBadgeText(
                    countdown: item.isFixture ? item.badgeCountdown : nil,
                    text: item.cardKind != nil ? item.upNextBadgeText : (item.episodeDisplayLine ?? item.remainingText)
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: PhoneLayout.landscapeWidth, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A filter in a row of them: white when chosen, or `onColor` for a switch.
struct PhoneFilterChip: View {
    let title: String
    let isOn: Bool
    var onColor: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isOn ? onColor : Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(isOn && onColor == .white ? .black : .white)
        }
        .buttonStyle(.plain)
    }
}

/// Shows or hides 18+ titles for this session: off at every launch.
struct PhoneNSFWToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label("18+", systemImage: isOn ? "eye" : "eye.slash")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isOn ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? "Hide 18+ titles" : "Show 18+ titles")
    }
}

struct PhoneSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.title3.weight(.bold))
            .padding(.horizontal, PhoneLayout.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Array where Element == NuvioMeta {
    /// First occurrence of each id. Search merges several add-ons' answers and
    /// a catalog page can repeat a title; a repeated id inside one `ForEach`
    /// breaks SwiftUI's diffing and can stall the grid.
    func uniquedByID() -> [NuvioMeta] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

/// Swipe in from the left edge to go back, like a navigation stack's
/// interactive pop. Details and the other full-screen pages are overlays
/// drawn by `ContentView`, not pushed views, so the system gesture never
/// applied to them. The page follows the finger and goes back once dragged
/// past a third of the width or flicked; otherwise it springs back.
struct PhoneEdgeSwipeBack: ViewModifier {
    let action: () -> Void
    var isEnabled = true

    @State private var offset: CGFloat = 0
    @State private var width: CGFloat = 400

    /// Clear of back buttons inset by the 16pt gutter, but wide enough for a
    /// thumb on a real phone to land in.
    private let edgeWidth: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .shadow(color: .black.opacity(offset > 0 ? 0.5 : 0), radius: 16)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
            .overlay(alignment: .leading) {
                if isEnabled {
                Color.clear
                    .frame(width: edgeWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .global)
                            .onChanged { value in
                                offset = max(0, value.translation.width)
                            }
                            .onEnded { value in
                                let goesBack = value.translation.width > width / 3
                                    || value.predictedEndTranslation.width > width * 0.6
                                if goesBack {
                                    withAnimation(.easeOut(duration: 0.2)) { offset = width }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                        // The page stays off-screen while it is removed. The
                                        // back action fades it out over ~0.25s; resetting the
                                        // offset here drew it back in place for that fade,
                                        // which read as the page flashing back. Reset only
                                        // once it is long gone, in case the action kept it.
                                        action()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                            var transaction = Transaction()
                                            transaction.disablesAnimations = true
                                            withTransaction(transaction) { offset = 0 }
                                        }
                                    }
                                } else {
                                    withAnimation(.spring(duration: 0.3)) { offset = 0 }
                                }
                            }
                    )
                    .ignoresSafeArea()
                }
            }
    }
}

extension View {
    /// `isEnabled` false for a page left underneath another, which keeps its
    /// place without taking the swipe.
    func phoneEdgeSwipeBack(_ action: @escaping () -> Void, isEnabled: Bool = true) -> some View {
        modifier(PhoneEdgeSwipeBack(action: action, isEnabled: isEnabled))
    }

    /// A nested page's scroller (Details), moved by the tab bar's
    /// back-to-top arrow drawn over it (`PhoneNestedTabBar`), which shows
    /// once the page is a screen or more down. `isActive` false for a page
    /// left underneath another.
    func phoneNestedBackToTop(isActive: Bool) -> some View {
        modifier(PhoneNestedBackToTop(isActive: isActive))
    }
}

private struct PhoneNestedBackToTop: ViewModifier {
    let isActive: Bool
    @State private var position = ScrollPosition(edge: .top)
    @State private var isFar = false

    func body(content: Content) -> some View {
        content
            // Clear of the bar drawn over it.
            .contentMargins(.bottom, 72, for: .scrollContent)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > geometry.containerSize.height
            } action: { _, far in
                isFar = far
                guard isActive else { return }
                withAnimation(.spring(duration: 0.35)) { PhoneTabBarState.shared.nestedScrolledFar = far }
            }
            .onChange(of: isActive) { _, active in
                if active { PhoneTabBarState.shared.nestedScrolledFar = isFar }
            }
            .onReceive(PhoneTabBarState.shared.$topRequest.dropFirst()) { _ in
                guard isActive, PhoneTabBarState.shared.nestedPageActive else { return }
                withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .top) }
            }
    }
}

/// A two-to-four column poster grid for search and library results.
struct PhonePosterGrid: View {
    let items: [NuvioMeta]
    let onSelect: (NuvioMeta) -> Void

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)]

    var body: some View {
        // Search, Discover and "see all" grids all come through here.
        PhoneKidsFiltered(items: items) { visible in
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(visible.uniquedByID(), id: \.id) { meta in
                    Button { onSelect(meta) } label: {
                        PhoneFlexiblePoster(meta: meta)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, PhoneLayout.gutter)
        }
    }
}

/// A poster that takes its grid column's width. Sized by aspect ratio alone:
/// measuring each cell with a GeometryReader inside a lazy grid re-runs layout
/// whenever the container resizes — the keyboard appearing over Search did
/// exactly that and froze the page.
struct PhoneFlexiblePoster: View {
    let meta: NuvioMeta
    var showsLabel = true

    @AppStorage(SettingsKey.cardCornerRadius) private var cornerRadiusRaw = CardCornerRadiusOption.subtle.rawValue

    var body: some View {
        // A match on screen is drawn ahead of the rest of the queue.
        tileBody.onAppear { FixtureArtwork.prioritise(meta) }
    }

    @ViewBuilder
    private var tileBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1 / PhoneLayout.posterAspect, contentMode: .fit)
                .overlay { PhoneArtwork(url: meta.posterUrl ?? meta.backgroundUrl) }
                .clipShape(RoundedRectangle(
                    cornerRadius: CardCornerRadiusOption.from(rawValue: cornerRadiusRaw).radius / 2,
                    style: .continuous
                ))
            if showsLabel {
                Text(meta.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}
#endif

/// The source list's filters, as the Mac's episode page and player have them:
/// provider, resolution, sort, and cached-only with a debrid service. Each
/// chip opens a menu; the active ones are filled.
struct PhoneSourceFilterBar: View {
    struct Provider: Hashable {
        let id: String
        let name: String
    }

    let providers: [Provider]
    let selectedProvider: String?
    let onSelectProvider: (String?) -> Void
    @Binding var resolution: StreamResolutionFilter
    @Binding var sort: StreamSortOption
    @Binding var cachedOnly: Bool
    let showsCachedOnly: Bool
    /// Format, codec, audio or size (`StreamExtraFilter`).
    var extra: Binding<StreamExtraFilter>? = nil
    /// White on the player's dark panel; the system's colours in a sheet.
    var onDarkBackground = false
    var horizontalInset: CGFloat = 16

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button { onSelectProvider(nil) } label: {
                        menuLabel(L10n.string("action_all", fallback: "All"), selected: selectedProvider == nil)
                    }
                    ForEach(providers, id: \.self) { provider in
                        Button { onSelectProvider(provider.id) } label: {
                            menuLabel(provider.name, selected: selectedProvider == provider.id)
                        }
                    }
                } label: {
                    chip(
                        L10n.format("details_provider_format", fallback: "Provider: %@",
                                    providers.first { $0.id == selectedProvider }?.name
                                        ?? L10n.string("action_all", fallback: "All")),
                        isActive: selectedProvider != nil
                    )
                }
                Menu {
                    ForEach(StreamResolutionFilter.allCases) { option in
                        Button { resolution = option } label: { menuLabel(option.title, selected: resolution == option) }
                    }
                } label: {
                    chip(L10n.format("details_resolution_format", fallback: "Res: %@", resolution.title),
                         isActive: resolution != .any)
                }
                Menu {
                    ForEach(StreamSortOption.allCases, id: \.self) { option in
                        Button { sort = option } label: {
                            menuLabel(option.title, selected: sort == option)
                        }
                    }
                } label: {
                    chip(L10n.format("details_sort_format", fallback: "Sort: %@", sort.title),
                         isActive: sort != .quality)
                }
                if let extra {
                    Menu {
                        ForEach(StreamExtraFilter.allCases) { option in
                            Button { extra.wrappedValue = option } label: {
                                menuLabel(option.title, selected: extra.wrappedValue == option)
                            }
                        }
                    } label: {
                        chip(extra.wrappedValue.chipTitle, isActive: extra.wrappedValue != .any)
                    }
                }
                if showsCachedOnly {
                    Button { cachedOnly.toggle() } label: {
                        chip(cachedOnly
                                ? L10n.string("details_cached_only", fallback: "Cached only")
                                : L10n.string("details_all_cache", fallback: "All cache"),
                             isActive: cachedOnly)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func menuLabel(_ text: String, selected: Bool) -> some View {
        if selected { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    private func chip(_ text: String, isActive: Bool) -> some View {
        let base: Color = onDarkBackground ? .white : .primary
        return Text(text)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(isActive ? (onDarkBackground ? Color.black : Color(uiColor: .systemBackground)) : base)
            .background(isActive ? base : base.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

// MARK: - Live

enum PhoneLive {
    /// Live content: a channel, a sports listing the add-on marks LIVE, or a
    /// favourite team's match under way. Its button always says Watch Live.
    static func isLive(_ meta: NuvioMeta) -> Bool {
        meta.isLiveContent
    }

    static func isLive(_ item: ContinueWatchingItem) -> Bool {
        item.isFixtureLive || (item.cardKind == nil && isLive(item.meta))
    }
}

/// "● LIVE": a red dot that glows and breathes, so what is on now stands out.
struct PhoneLiveBadge: View {
    var font: Font = .caption.weight(.bold)
    @State private var glowing = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .shadow(color: .red.opacity(glowing ? 0.95 : 0.35), radius: glowing ? 6 : 2)
                .scaleEffect(glowing ? 1.15 : 0.9)
            Text("LIVE")
                .font(font)
                .foregroundStyle(.white)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { glowing = true }
        }
        .accessibilityLabel("Live")
    }
}
