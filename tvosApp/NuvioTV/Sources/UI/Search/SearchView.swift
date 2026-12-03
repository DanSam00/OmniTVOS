import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// Same poster geometry as the See All catalog and Grid Home. Seven columns fit
/// only because of `pageInset` — the old 80pt inset left room for six.
/// Band identifiers for the macOS keyboard model.
enum SearchFocusBand {
    /// Recent-search chips, shown above Discover before anything is typed.
    static let recent = "recent"
    /// Cached searches matching what is being typed, under the field.
    static let suggestions = "suggestions"
    static let field = "field"
    /// The 18+ chip in the filters band.
    static let nsfw = "nsfw"
    static let filters = "filters"
    static let results = "results"
}

private enum SearchGridMetrics {
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let posterGap: CGFloat = 28
    static let columnCount: CGFloat = 7
    /// Width of the seven visible cards, from the first card's leading edge to
    /// the last card's trailing edge. Header controls use this too so their
    /// right edge lands directly above the last card.
    static let cardRowWidth = posterWidth * columnCount + posterGap * (columnCount - 1)
    static let gridContentInset: CGFloat = 12
    /// Leading/trailing inset for the whole screen. With the grid's own 12pt
    /// (which keeps a focused card's 1.06 scale from clipping) this is the 48pt
    /// gutter Grid Home uses, so posters line up across the two screens.
    static let pageInset: CGFloat = 36
}

struct SearchView: View {
    @StateObject private var viewModel: SearchViewModel
    let showDiscover: Bool
    let onContentClick: (String, String) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil

    @FocusState private var searchBarFocused: Bool
    #if os(macOS)
    /// macOS has no focus engine; the results grid keeps its own highlight.
    /// See `MacGridFocus`.
    @StateObject private var macFocus = MacScreenFocus("search")
    private let keyRouter = MacKeyRouter.shared
    @ObservedObject private var macTabState = MacTabState.shared
    #endif
    @FocusState private var focusedResultID: String?
    @FocusState private var clearRecentFocused: Bool
    /// Last card focused in the results grid, kept so returning from details
    /// (which steals focus and nils `focusedResultID`) restores that card
    /// instead of snapping back to the first result.
    @State private var lastFocusedResultID: String?
    @State private var shouldRestoreResultFocus = false
    /// Debounced arming of the restore flag: a rapid vertical move blips
    /// `focusedResultID` to nil while the next lazy cell materializes, and
    /// arming instantly on that blip bounces focus back to the previous card.
    @State private var restoreArmTask: Task<Void, Never>?
    /// Card to actively re-focus once the Details overlay dismisses; captured
    /// when the tab view gets disabled (overlay up), consumed on re-enable.
    @State private var overlayRestoreResultID: String?
    @State private var overlayRestoreGeneration = 0
    @State private var discoverOverlayTransitionActive = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var searchTextInputActive = false
    @ObservedObject private var nsfw = NSFWVisibility.shared
    /// Bumped to make the hidden field take the caret again even when
    /// `searchTextInputActive` is already true (see `macActivate`).
    @State private var caretRequest = 0
    #if os(macOS)
    /// Discover's own rows, handed up by the section — see
    /// `MacFocusContribution`.
    @State private var macDiscover = MacFocusContribution()
    #endif
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.hideUnreleased) private var hideUnreleased = false

    init(viewModel: SearchViewModel, showDiscover: Bool = true, onContentClick: @escaping (String, String) -> Void, onLongPress: ((NuvioMeta) -> Void)? = nil) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.showDiscover = showDiscover
        self.onContentClick = onContentClick
        self.onLongPress = onLongPress
    }

    /// True when the macOS highlight is on this control; always false on tvOS,
    /// where the focus engine drives the same appearance.
    private func macIsFocused(_ band: String, _ item: String) -> Bool {
        #if os(macOS)
        return macFocus.isFocused(band, item)
        #else
        return false
        #endif
    }

    #if os(macOS)
    /// The screen as the keyboard sees it: the field, then the filters, then
    /// the results. Republished whenever any of the three changes.
    private var macBands: [MacFocusBand] {
        var bands = [MacFocusBand(id: SearchFocusBand.field, items: [SearchFocusBand.field])]
        if !cachedSearchMatches.isEmpty {
            bands.append(MacFocusBand(id: SearchFocusBand.suggestions, items: cachedSearchMatches))
        }
        guard viewModel.hasQuery else {
            // Nothing typed yet, so the screen is the recent chips above the
            // embedded Discover section — which describes its own rows, since
            // its contents live in its view model. Without these the screen had
            // exactly one band and Down from the field went nowhere.
            if !viewModel.recentSearches.isEmpty {
                bands.append(MacFocusBand(
                    id: SearchFocusBand.recent,
                    items: viewModel.recentSearches + ["clear"]
                ))
            }
            if showDiscover { bands += macDiscover.bands }
            return bands
        }
        bands.append(MacFocusBand(
            id: SearchFocusBand.filters,
            items: SearchContentType.visibleCases.map(\.rawValue)
                + (AdultContent.shared.hasAdultSources ? [SearchFocusBand.nsfw] : [])
        ))
        bands.append(MacFocusBand(
            id: SearchFocusBand.results,
            items: visibleResults.map(\.id),
            columns: Int(SearchGridMetrics.columnCount)
        ))
        return bands
    }

    private func macActivate(band: String, item: String) {
        switch band {
        case SearchFocusBand.field:
            // Return on the field hands the keyboard to the text cursor —
            // which means `searchTextInputActive`, not `searchBarFocused`.
            // Writing the focus state hands the window's first responder to
            // the capsule's hidden proxy and takes it off the text field, the
            // very thing the caret sync above documents avoiding. So pressing
            // Return on the field was the one action that stopped it accepting
            // typing: the log shows three activates on band=field and no text.
            //
            // The field can also lose the caret while this stays true (after
            // a Discover filter panel, say), and setting true again changed
            // nothing, so Return did nothing. The request makes it ask again.
            searchTextInputActive = true
            caretRequest += 1
        case SearchFocusBand.filters:
            if item == SearchFocusBand.nsfw {
                nsfw.showsInSearch.toggle()
                return
            }
            guard let type = SearchContentType(rawValue: item) else { return }
            viewModel.setType(type)
        case SearchFocusBand.suggestions:
            searchTextInputActive = false
            viewModel.applyRecent(item)
        case SearchFocusBand.recent:
            if item == "clear" { viewModel.clearRecent() } else { viewModel.applyRecent(item) }
        case DiscoverFocusBand.filters, DiscoverFocusBand.grid:
            macDiscover.activate(band, item)
        default:
            guard let result = visibleResults.first(where: { $0.id == item }) else { return }
            lastFocusedResultID = item
            onContentClick(result.id, result.type)
        }
    }
    #endif

    /// Cached searches that match the query so far, newest first.
    ///
    /// Only while typing: the list is a way to finish a thought, not a thing to
    /// browse, so it stays out of the way until there is a thought to finish.
    var cachedSearchMatches: [String] {
        let query = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return viewModel.recentSearches
            .filter { $0.localizedCaseInsensitiveContains(query) && $0.localizedCaseInsensitiveCompare(query) != .orderedSame }
            .prefix(6)
            .map { $0 }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                header
                    .overlay(alignment: .bottomLeading) {
                        if !cachedSearchMatches.isEmpty {
                            searchSuggestionsList
                                .offset(y: 62)
                        }
                    }
                    .zIndex(2)
                    // Outside the capsule: applied within it, the inset only
                    // moved the magnifier inwards and left the bar's own left
                    // edge sitting under the menu icon.
                    #if os(macOS)
                    .macMenuAlignedHeader(containerLeading: SearchGridMetrics.pageInset)
                    #endif
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(overlayRestoreResultID != nil || discoverOverlayTransitionActive)
                    .zIndex(1)

                if viewModel.hasQuery {
                    typeFilter
                        .frame(width: SearchGridMetrics.cardRowWidth, alignment: .leading)
                        .padding(.horizontal, SearchGridMetrics.gridContentInset)
                        .disabled(overlayRestoreResultID != nil)
                        .zIndex(1)
                    resultsContainer
                        .zIndex(0)
                } else {
                    if showDiscover {
                        discoverSection
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        centeredState {
                            messageState(
                                icon: "rectangle.grid.2x2",
                                title: L10n.string(
                                    "search_start_subtitle_no_discover",
                                    fallback: "Discover is disabled. Enter at least 2 characters"
                                )
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, SearchGridMetrics.pageInset)
            #if os(macOS)
            .padding(.top, MacMenuMetrics.edgeTop)
            #else
            .padding(.top, 56)
            #endif
            // Let the results viewport use the space below tvOS's bottom safe
            // area instead of leaving a black bar at the screen edge.
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .onAppear {
            viewModel.reloadRecent()
            #if os(macOS)
            macFocus.update(macBands)
            macFocus.syncClaim(isCurrent: macTabState.current == .search)
            #endif
        }
        #if os(macOS)
        .onDisappear { macFocus.release() }
        .environment(\.macScreenOwner, "search")
        .onChange(of: macTabState.current, initial: true) { _, tab in
            macFocus.update(macBands)
            macFocus.syncClaim(isCurrent: tab == .search)
        }
        .onChange(of: visibleResults.map(\.id)) { _, _ in macFocus.update(macBands) }
        .onChange(of: viewModel.hasQuery) { _, _ in macFocus.update(macBands) }
        // 18+ adds or drops the Adult filter.
        .onChange(of: nsfw.showsInSearch) { _, _ in macFocus.update(macBands) }
        .onChange(of: viewModel.recentSearches) { _, _ in macFocus.update(macBands) }
        .onReceive(keyRouter.presses.map(Optional.some)) { press in
            guard let press else { return }
            macFocus.handle(press.key, activate: macActivate)
        }
        // The caret being on the field means the field is ready to type into —
        // a focus ring that does not accept text is worse than none.
        //
        // `searchBarFocused` is a `@FocusState` and only draws the ring; the
        // text field is an `NSViewRepresentable` whose editing is driven by
        // `searchTextInputActive`, which calls `makeFirstResponder` itself.
        // Setting the focus state alone left the ring on a field that could
        // not be typed into.
        .onChange(of: macFocus.bandID, initial: true) { _, band in
            let onField = band == SearchFocusBand.field
            // Deliberately NOT `searchBarFocused`. Writing that focus state
            // makes SwiftUI focus the capsule's hidden proxy view, which takes
            // the window's first responder away from the text field a moment
            // after it was given it — the log showed the caret land on
            // `KeyViewProxy` every time. The ring already reads the caret
            // directly (see `GlassCapsule` below).
            guard searchTextInputActive != onField else { return }
            searchTextInputActive = onField
        }
        #endif
        .onChange(of: focusedResultID) { _, newValue in
            if let newValue {
                restoreArmTask?.cancel()
                lastFocusedResultID = newValue
                shouldRestoreResultFocus = false
                // Restoration complete -- lift the focus restriction.
                if isEnabled, newValue == overlayRestoreResultID { overlayRestoreResultID = nil }
            } else if lastFocusedResultID != nil {
                scheduleRestoreArm()
            }
        }
        // Overlay dismissal re-places focus geometrically without consulting
        // `defaultFocus`. While `overlayRestoreResultID` is set every other
        // card is unfocusable, so the engine can only land back on the saved
        // card -- no scroll-to-top flash. See TVHomeView for the full story.
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                overlayRestoreGeneration &+= 1
                overlayRestoreResultID = focusedResultID ?? lastFocusedResultID
            } else if let target = overlayRestoreResultID {
                restoreOverlayFocus(to: target, generation: overlayRestoreGeneration)
            }
        }
    }

    /// Arms the restore flag only after focus has stayed off the cards long
    /// enough that the nil is a real departure (menu/tab) instead of the
    /// one-frame blip of a rapid vertical move between lazy cells.
    private func scheduleRestoreArm() {
        guard lastFocusedResultID != nil, focusedResultID == nil else { return }
        restoreArmTask?.cancel()
        restoreArmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, focusedResultID == nil else { return }
            shouldRestoreResultFocus = true
        }
    }

    private func restoreOverlayFocus(to target: String, generation: Int) {
        for delay in [0.12, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if overlayRestoreGeneration == generation, overlayRestoreResultID == target {
                    focusedResultID = target
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if overlayRestoreGeneration == generation, overlayRestoreResultID == target {
                overlayRestoreResultID = nil
            }
        }
    }

    /// Discover, wired to this screen's caret on macOS so its filters and grid
    /// are part of the same keyboard model as the field above them.
    @ViewBuilder
    private var discoverSection: some View {
        let section = DiscoverSection(
            onContentClick: onContentClick,
            onLongPress: onLongPress,
            parentTransitionActive: $discoverOverlayTransitionActive
        )
        #if os(macOS)
        section.macFocusModel(macFocus) { contribution in
            macDiscover = contribution
            macFocus.update(macBands)
        }
        #else
        section
        #endif
    }

    // MARK: - Header + glass search bar

    private var header: some View {
        searchBar
    }

    /// Cached searches under the field, offered while typing.
    ///
    /// Replaces the row of recent chips that used to sit above Discover: that
    /// row occupied the screen whether or not it was wanted, and could only be
    /// reached by leaving the field. This is on the way to the results instead
    /// — Down walks into it, Return runs one.
    private var searchSuggestionsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(cachedSearchMatches, id: \.self) { term in
                suggestionRow(term)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 760, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }

    @ViewBuilder
    private func suggestionRow(_ term: String) -> some View {
        Button {
            searchTextInputActive = false
            viewModel.applyRecent(term)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 20))
                    .foregroundColor(.white.opacity(0.5))
                Text(term)
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .frame(height: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(suggestionFill(term))
        }
        .buttonStyle(.plain)
    }

    private func suggestionFill(_ term: String) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(isSuggestionFocused(term) ? 0.14 : 0))
    }

    private func isSuggestionFocused(_ term: String) -> Bool {
        #if os(macOS)
        return macIsFocused(SearchFocusBand.suggestions, term)
        #else
        return false
        #endif
    }

    private var searchBar: some View {
        ZStack(alignment: .leading) {
            HiddenSearchTextField(
                text: $viewModel.searchText,
                isEditing: $searchTextInputActive,
                caretRequest: caretRequest
            )
            .frame(width: 1, height: 1)
            .offset(x: -4_000)
            .allowsHitTesting(false)

            Button {
                #if os(macOS)
                // Not `searchBarFocused`: on the Mac that hands the caret to
                // the capsule's hidden proxy, so a click left the field dead.
                searchTextInputActive = true
                caretRequest += 1
                #else
                searchBarFocused = true
                searchTextInputActive = true
                #endif
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PosterCardButtonStyle())
            .nuvioFocusable()
            .focused($searchBarFocused)
            .focusEffectDisabledIfAvailable()

            // Glass overlay: magnifier + typed text / placeholder + clear.
            HStack(spacing: 18) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))

                Text(
                    viewModel.searchText.isEmpty
                        ? L10n.string("search_placeholder", fallback: "Search movies & series")
                        : viewModel.searchText
                )
                    .font(.system(size: 30, weight: .regular))
                    .foregroundColor(viewModel.searchText.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                    .allowsHitTesting(false)

                Spacer(minLength: 0)

                if viewModel.hasQuery {
                    Button {
                        viewModel.clear()
                        searchBarFocused = true
                        searchTextInputActive = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focusEffectDisabledIfAvailable()
                }
            }
        }
        .padding(.horizontal, 34)
        .frame(height: 72)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The caret starts here on macOS, so the capsule has to show it —
        // otherwise the screen looks unfocused until something is clicked.
        .modifier(GlassCapsule(
            focused: searchBarFocused
                || searchTextInputActive
                || macIsFocused(SearchFocusBand.field, SearchFocusBand.field)
        ))

    }

    // MARK: - Type filter

    private var typeFilter: some View {
        HStack(spacing: 16) {
            ForEach(SearchContentType.visibleCases) { type in
                GlassChip(
                    title: type.title,
                    isSelected: viewModel.selectedType == type,
                    macIsFocused: macIsFocused(SearchFocusBand.filters, type.rawValue)
                ) {
                    viewModel.setType(type)
                }
            }

            // 18+ results only while this is on; off at every launch.
            if AdultContent.shared.hasAdultSources {
                GlassChip(
                    title: "18+",
                    isSelected: nsfw.showsInSearch,
                    leadingSystemImage: nsfw.showsInSearch ? "eye" : "eye.slash",
                    macIsFocused: macIsFocused(SearchFocusBand.filters, SearchFocusBand.nsfw)
                ) {
                    nsfw.showsInSearch.toggle()
                }
            }

            Spacer()

            if !visibleResults.isEmpty {
                Text(resultsCountLabel)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
    }

    // MARK: - Results / states

    private var visibleResults: [NuvioMeta] {
        guard hideUnreleased else { return viewModel.results }
        return viewModel.results.filter { !ContentReleasePolicy.isUnreleased($0) }
    }

    @ViewBuilder
    private var resultsContainer: some View {
        if viewModel.isLoading {
            centeredState {
                ProgressView()
                    .scaleEffect(1.6)
                    .tint(.white)
            }
        } else if let error = viewModel.error {
            centeredState {
                messageState(icon: "wifi.exclamationmark", title: error)
            }
        } else if visibleResults.isEmpty {
            centeredState {
                messageState(
                    icon: "magnifyingglass",
                    title: L10n.string("search_no_results_title", fallback: "No Results"),
                    subtitle: L10n.format(
                        "tvos_search_no_results_for",
                        fallback: "No results for “%@”",
                        viewModel.searchText
                    )
                )
            }
        } else {
            resultsGrid
        }
    }

    private var resultsCountLabel: String {
        let count = visibleResults.count
        if count == 1 {
            return L10n.format("tvos_search_result_count_one", fallback: "%d result", count)
        }
        return L10n.format("tvos_search_result_count_other", fallback: "%d results", count)
    }

    private var resultsGrid: some View {
        #if os(macOS)
        // The highlight is a plain value, so it lands on cards below the fold
        // that the viewport never follows — arrowing down simply looked like
        // nothing happening. Keep the grid on the focused card.
        ScrollViewReader { proxy in
            resultsScrollView
                .onChange(of: macFocus.itemID) { _, id in
                    guard let id, macFocus.bandID == SearchFocusBand.results else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
        }
        #else
        resultsScrollView
        #endif
    }

    private var resultsScrollView: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: SearchGridMetrics.posterGap) {
                ForEach(visibleResults) { item in
                    PosterGridCard(
                        meta: item,
                        width: SearchGridMetrics.posterWidth,
                        height: SearchGridMetrics.posterHeight,
                        externalFocus: $focusedResultID,
                        retainFocusAppearance: overlayRestoreResultID == item.id,
                        onLongPress: onLongPress.map { cb in { cb(item) } },
                        forceShowLabels: true,
                        macIsFocused: macIsFocused(SearchFocusBand.results, item.id)
                    ) {
                        overlayRestoreResultID = item.id
                        lastFocusedResultID = item.id
                        onContentClick(item.id, item.type)
                    }
                    .disabled(overlayRestoreResultID != nil && overlayRestoreResultID != item.id)
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, SearchGridMetrics.gridContentInset)
        }
        .focusSection()
        .defaultFocusIfAvailable($focusedResultID, defaultResultFocusID)
    }

    /// Card the grid should focus when it (re)gains focus: the card the user
    /// left on when armed and still present in the results, else the first one.
    private var defaultResultFocusID: String? {
        if shouldRestoreResultFocus,
           let saved = lastFocusedResultID,
           visibleResults.contains(where: { $0.id == saved }) {
            return saved
        }
        return visibleResults.first?.id
    }

    private var gridColumns: [GridItem] {
        [GridItem(
            .adaptive(minimum: SearchGridMetrics.posterWidth, maximum: SearchGridMetrics.posterWidth),
            spacing: SearchGridMetrics.posterGap,
            alignment: .top
        )]
    }

    // MARK: Recent searches (shown above Discover when idle)

    /// tvOS reads the focus engine; macOS reads the caret.
    private var clearRecentShowsFocus: Bool {
        clearRecentFocused || macIsFocused(SearchFocusBand.recent, "clear")
    }

    private var recentRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.string("search_recent_title", fallback: "Recent searches"))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(viewModel.recentSearches, id: \.self) { term in
                        GlassChip(
                            title: term,
                            isSelected: false,
                            leadingSystemImage: "clock.arrow.circlepath",
                            macIsFocused: macIsFocused(SearchFocusBand.recent, term)
                        ) {
                            viewModel.applyRecent(term)
                        }
                    }

                    Button { viewModel.clearRecent() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash")
                            Text(L10n.string("action_clear", fallback: "Clear"))
                        }
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(clearRecentShowsFocus ? .black : .white.opacity(0.85))
                        .padding(.horizontal, 22)
                        .frame(height: 50)
                        .modifier(GlassChipBackground(filled: clearRecentShowsFocus))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .nuvioFocusable()
                    .focused($clearRecentFocused)
                    .focusEffectDisabledIfAvailable()
                    .scaleEffect(clearRecentShowsFocus ? 1.06 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: clearRecentShowsFocus)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .padding(.trailing, 80)
            }
            .scrollClipDisabledIfAvailable()
        }
    }

    private func centeredState<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack {
            Spacer(minLength: 40)
            content()
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    private func messageState(icon: String, title: String, subtitle: String? = nil) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 64, weight: .light))
                .foregroundColor(.white.opacity(0.4))
            Text(title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 700)
    }
}

// MARK: - Result card

// MARK: - Hidden text input

// Internal (not private) so `NetflixSearchView` can reuse the same hidden
// text field to fall back to tvOS's system keyboard for Siri dictation.
#if os(macOS)
/// AppKit counterpart of the off-screen field below. Search keeps the hidden
/// field on both platforms — not to dodge a focus pill, but because the visible
/// query text is drawn by the search bar itself while an invisible responder
/// collects the keystrokes.
struct HiddenSearchTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    /// A new value re-asks for the caret while `isEditing` is already true.
    var caretRequest = 0

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.textColor = .clear
        textField.cell?.usesSingleLineMode = true
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        let requested = context.coordinator.takeRequest(caretRequest)
        context.coordinator.apply(isEditing: isEditing, to: nsView, log: requested)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isEditing: $isEditing)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let text: Binding<String>
        private let isEditing: Binding<Bool>
        private var caretTask: Task<Void, Never>?

        init(text: Binding<String>, isEditing: Binding<Bool>) {
            self.text = text
            self.isEditing = isEditing
        }

        private var lastRequest = 0

        /// Whether `request` is new since the last update.
        func takeRequest(_ request: Int) -> Bool {
            guard request != lastRequest else { return false }
            lastRequest = request
            return true
        }

        private func holdsCaret(_ field: NSTextField) -> Bool {
            guard let responder = field.window?.firstResponder else { return false }
            return responder === field || responder === field.currentEditor()
        }

        /// Takes or gives up the caret.
        ///
        /// Search asks for it as the screen appears, which is before the field
        /// is in a window — a single `makeFirstResponder` then is dropped on
        /// the floor, and nothing calls back to try again because `isEditing`
        /// has not changed. So keep asking until it takes.
        @MainActor
        func apply(isEditing: Bool, to field: NSTextField, log: Bool = false) {
            caretTask?.cancel()
            caretTask = nil
            guard isEditing else {
                if holdsCaret(field) { field.window?.makeFirstResponder(nil) }
                return
            }
            guard !holdsCaret(field) else {
                if log { MacDiagnostics.log("search.caret held") }
                return
            }
            let before = field.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            caretTask = Task { @MainActor [weak field] in
                for _ in 0..<30 {
                    guard let field, !Task.isCancelled else { return }
                    if let window = field.window {
                        window.makeFirstResponder(field)
                        if self.holdsCaret(field) {
                            if log { MacDiagnostics.log("search.caret taken from=\(before)") }
                            return
                        }
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if log {
                    let now = field?.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
                    MacDiagnostics.log("search.caret failed responder=\(now) inWindow=\(field?.window != nil)")
                }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            isEditing.wrappedValue = false
            control.window?.makeFirstResponder(nil)
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            isEditing.wrappedValue = false
        }
    }
}
#else
struct HiddenSearchTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    /// The Mac's caret re-request; the focus engine needs none here.
    var caretRequest = 0

    func makeUIView(context: Context) -> HiddenSearchUITextField {
        let textField = HiddenSearchUITextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.backgroundColor = .clear
        textField.textColor = .clear
        textField.tintColor = .clear
        textField.returnKeyType = .search
        textField.keyboardAppearance = .dark
        textField.autocorrectionType = .no
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        return textField
    }

    func updateUIView(_ uiView: HiddenSearchUITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }

        if isEditing && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isEditing && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isEditing: $isEditing)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let isEditing: Binding<Bool>

        init(text: Binding<String>, isEditing: Binding<Bool>) {
            self.text = text
            self.isEditing = isEditing
        }

        @objc func textDidChange(_ sender: UITextField) {
            text.wrappedValue = sender.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            isEditing.wrappedValue = false
            textField.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            isEditing.wrappedValue = false
        }
    }
}

final class HiddenSearchUITextField: UITextField {
    override var canBecomeFocused: Bool { false }
}
#endif

// MARK: - Glass components

struct GlassChip: View {
    let title: String
    let isSelected: Bool
    var leadingSystemImage: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var focusValue: String = ""
    /// Driven by `MacScreenFocus`; macOS has no focus engine to set `focused`.
    var macIsFocused = false
    let action: () -> Void
    @FocusState private var focused: Bool

    private var showsFocus: Bool {
        #if os(macOS)
        return macIsFocused
        #else
        return focused
        #endif
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 20, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
            }
            .foregroundColor(isSelected || showsFocus ? .black : .white.opacity(0.85))
            .padding(.horizontal, 30)
            .frame(height: 60)
            .modifier(GlassChipBackground(filled: isSelected || showsFocus))
        }
        .buttonStyle(PosterCardButtonStyle())
        .nuvioFocusable()
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusValue))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(showsFocus ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: showsFocus)
    }
}

/// Liquid Glass capsule for the search bar, with a material fallback for tvOS < 26.
struct GlassCapsule: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        glassed(content)
            .overlay(
                Capsule().stroke(
                    focused ? AppFocusOutline.color : Color.white.opacity(0.18),
                    lineWidth: focused ? AppFocusOutline.width : 1
                )
            )
            .scaleEffect(focused ? 1.012 : 1.0)
            .animation(.easeOut(duration: 0.18), value: focused)
    }

    @ViewBuilder
    private func glassed(_ content: Content) -> some View {
        if #available(tvOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// Full-width rounded-rectangle glass field for Search (Netflix-style), with a
/// material fallback for tvOS < 26.
struct GlassSearchBar: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        glassed(content)
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        focused ? AppFocusOutline.color : Color.white.opacity(0.18),
                        lineWidth: focused ? AppFocusOutline.width : 1
                    )
            )
            .scaleEffect(focused ? 1.008 : 1.0)
            .animation(.easeOut(duration: 0.18), value: focused)
    }

    @ViewBuilder
    private func glassed(_ content: Content) -> some View {
        if #available(tvOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

struct GlassChipBackground: ViewModifier {
    let filled: Bool

    func body(content: Content) -> some View {
        glassBody(content).liquidGlassPressSurface(Capsule())
    }

    @ViewBuilder
    private func glassBody(_ content: Content) -> some View {
        if filled {
            content.background(Color.white, in: Capsule())
        } else if #available(tvOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

extension View {
    /// Disables the system's default tvOS focus highlight (the bloated light
    /// "lift" card) so custom focus styling isn't drawn over. No-op below tvOS 17.
    @ViewBuilder
    func focusEffectDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, macOS 14.0, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }

    /// Lets focused content (which scales up 1.06) spill outside the scroll
    /// view's bounds instead of being clipped. No-op below tvOS 17.
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, macOS 14.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }
}
