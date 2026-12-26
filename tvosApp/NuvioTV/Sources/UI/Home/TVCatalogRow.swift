//
//  TVCatalogRow.swift
//  NuvioTV
//
//  Created for NuvioTVOS modularization.
//

import SwiftUI
import Foundation
#if os(macOS)
import AppKit
#endif

/// Shared Home vertical rhythm for catalog *and* collection folder rows.
enum TVHomeLayout {
    static let sectionSpacing: CGFloat = 28
    /// Keep the first catalog heading close to the hero description.
    static let heroBottomPadding: CGFloat = 20
    static let rowsTopPadding: CGFloat = 4
    /// Top of the first row when Home has no hero above it. macOS draws its
    /// menu icon over the top-left corner of the canvas and has no safe-area
    /// margin to push content clear of it, so without this the first row's
    /// title sat above the icon. tvOS gets that margin from the safe area.
    static var noHeroTopPadding: CGFloat {
        #if os(macOS)
        90
        #else
        rowsTopPadding
        #endif
    }
    /// Extra scroll room so the last row can reach the same fixed anchor as
    /// earlier rows instead of being clamped to the viewport bottom.
    static let finalRowScrollRunway: CGFloat = 24
    /// Focus breathing room above/below cards inside a strip.
    static let stripVerticalPadding: CGFloat = 24
    /// Section title line (~30pt) + VStack spacing under the title (~10pt) + slack.
    static let rowTitleBlock: CGFloat = 46

    /// Horizontal strip motion with no spring settling.
    static let scrollAnimation = Animation.easeOut(duration: 0.22)
    /// Keep successive remote presses from stacking long-running vertical
    /// transactions while retaining a visible native scroll transition.
    static let verticalScrollAnimation = Animation.easeOut(duration: 0.22)
}

enum TVLayout {
    static let contentLeading: CGFloat = 150
    static let rowLeading: CGFloat = 48
}

/// Grid metrics matching Search / Library poster cards (Tabs view mode).
enum CollectionFolderGridMetrics {
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let posterGap: CGFloat = 28

    /// Tile size for a folder's declared shape.
    ///
    /// Sports and live-TV catalogs carry fixture and channel artwork — two
    /// crests, a scoreline, a channel bug — which a 2:3 poster crop destroys.
    /// Those folders declare `LANDSCAPE`, so the browse grid has to size from
    /// the shape rather than always laying out portrait posters.
    static func tileSize(for shape: CollectionTileShape) -> (width: CGFloat, height: CGFloat) {
        switch shape {
        case .poster:
            return (posterWidth, posterHeight)
        case .landscape:
            // Wider tile so a 16:9 still keeps useful detail on a 7-up grid.
            let width: CGFloat = 340
            return (width, (width / shape.aspectRatio).rounded())
        case .square:
            return (posterWidth, posterWidth)
        }
    }
}

/// A row whose catalog is still in flight: its real title over a lightweight
/// skeleton strip, sized exactly like `TVCatalogRow` so the row keeps its height
/// and the rows below it do not jump when the real cards arrive.
struct TVLoadingCatalogRow: View {
    let title: String
    var addonName: String? = nil

    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    @AppStorage(SettingsKey.catalogAddonNames) private var catalogAddonNames = true
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue

    private var cardWidth: CGFloat { homeLayout == "Compact" ? 170 : 210 }
    private var cardHeight: CGFloat { homeLayout == "Compact" ? 255 : 315 }
    private var cardSpacing: CGFloat { homeLayout == "Compact" ? 22 : 28 }

    /// Matches `TVCatalogRow.stripHeight`, so swapping a skeleton for the real
    /// row changes nothing about the rows below it.
    private var stripHeight: CGFloat {
        cardHeight + (posterLabels ? 48 : 0) + TVHomeLayout.stripVerticalPadding * 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                Text(title)
                    .font(.custom("Inter-Bold", size: 30))
                    .foregroundColor(.white)

                if catalogAddonNames, let addonName = addonName, !addonName.isEmpty {
                    Text(addonName)
                        .font(.custom("Inter-SemiBold", size: 16))
                        .foregroundColor(SettingsAccent.color(for: theme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(SettingsAccent.color(for: theme).opacity(0.18), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(SettingsAccent.color(for: theme).opacity(0.35), lineWidth: 1)
                        )
                }
            }
            .padding(.leading, TVLayout.rowLeading)
            .frame(maxWidth: .infinity, alignment: .leading)

            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: cardSpacing) {
                    ForEach(0..<9, id: \.self) { _ in
                        LoadingPosterCard(
                            width: cardWidth,
                            height: cardHeight,
                            isLiquidGlassEnabled: liquidGlassCards
                        )
                    }
                }
                .padding(.leading, TVLayout.rowLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                .clipped()
            }
            .frame(height: stripHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVCatalogRow: View {
    let id: String
    let title: String
    var addonName: String? = nil
    let horizontalEdgeInset: CGFloat
    let items: [NuvioMeta]
    var progressByItemId: [String: ContinueWatchingItem] = [:]
    var watchedTitleKeys: Set<String> = []
    var initialScrollIndex: Int = 0
    var onScrollIndexChange: (Int) -> Void = { _ in }
    let initialFocusCardKey: String?
    let landscapeFocusedId: String?
    /// Home's focused card key as a plain value — see PosterCard for why the
    /// focus binding alone cannot drive a re-render.
    var macFocusedCardKey: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var restrictFocusToCardKey: String? = nil
    var retainFocusAppearanceForCardKey: String? = nil
    var suppressFocusAnimations: Bool = false
    var isRowFocused: Bool = false
    let onInitialFocusRequested: () -> Void
    let onFocus: (NuvioMeta) -> Void
    let onBlur: (NuvioMeta) -> Void
    let onApproachEnd: (NuvioMeta) -> Void
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    var onOpenDetails: ((NuvioMeta) -> Void)? = nil
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil

    @State private var scrollIndex: Int?
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.catalogAddonNames) private var catalogAddonNames = true
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    /// Sport and live-TV catalogs carry fixture and channel artwork, which a
    /// 2:3 poster crop mangles. Detected from the items themselves so it follows
    /// whatever the add-on publishes rather than a hardcoded catalog list.
    private var usesLandscapeTiles: Bool {
        guard let type = items.first?.type.lowercased() else { return false }
        return ["sport", "sports", "tv", "channel"].contains(type)
    }

    private var compactPosterWidth: CGFloat {
        if usesLandscapeTiles {
            return homeLayout == "Compact"
                ? PosterCard.landscapeTileCompactWidth
                : PosterCard.landscapeTileWidth
        }
        return homeLayout == "Compact" ? 170 : 210
    }

    private var rowSpacing: CGFloat {
        homeLayout == "Compact" ? 22 : 28
    }

    private var step: CGFloat { compactPosterWidth + rowSpacing }

    private var effectiveScrollIndex: Int {
        let raw = scrollIndex ?? initialScrollIndex
        guard !items.isEmpty else { return 0 }
        return min(max(raw, 0), items.count - 1)
    }

    #if os(macOS)
    /// Moves this row's scroll window to a card Home has just focused.
    ///
    /// macOS has no focus engine, so Home writes `focusedCardID` directly. Only
    /// a window of cards around `effectiveScrollIndex` is mounted, so a write
    /// aimed past that window lands on a view that does not exist — and because
    /// focus never arrives, the row never scrolls to mount it. Following the
    /// intended key here breaks that deadlock.
    private func macFollowExternalFocus(_ key: String?) {
        let prefix = "\(id)\u{1}"
        guard let key, key.hasPrefix(prefix) else { return }
        let itemId = String(key.dropFirst(prefix.count))
        guard let index = items.firstIndex(where: { $0.id == itemId }) else {
            MacDiagnostics.log("row.follow.miss row=" + id + " item=" + itemId + " items=" + String(items.count))
            return
        }
        guard effectiveScrollIndex != index else { return }
        MacDiagnostics.log("row.follow row=" + id + " index=" + String(index))
        scrollIndex = index
        onScrollIndexChange(index)
    }

    /// A trackpad swipe or Shift+wheel over the row moves it a card at a time.
    private func macStep(_ delta: Int) {
        guard !items.isEmpty else { return }
        let index = min(max(effectiveScrollIndex + delta, 0), items.count - 1)
        guard index != effectiveScrollIndex else { return }
        withAnimation(TVHomeLayout.scrollAnimation) { scrollIndex = index }
        onScrollIndexChange(index)
    }
    #endif

    private func materializedCardIndices(visibleCardCount: Int) -> [Int] {
        guard !items.isEmpty else { return [] }
        let focusIndex = effectiveScrollIndex
        #if os(macOS)
        // Wide enough that arrowing cannot outrun it between re-centres, and no
        // wider. At 40 a row mounted up to eighty-one cards, so every row the
        // viewport passed over cost that many card bodies — around seventy-five
        // of them a tenth of a second after a key press, blocking the main
        // thread in the middle of the scroll and felt as the glide stalling and
        // then completing.
        //
        // The 40 was reasoned from the focus engine: an unmounted card cannot
        // take focus. That does not hold here — the caret is a plain value the
        // card compares against, and the window recentres on it every render —
        // so it only has to cover what is on screen plus a margin.
        let backtrack = 10
        #else
        let backtrack = 4
        #endif
        var lowerBound = max(0, focusIndex - backtrack)
        var upperBound = min(items.count - 1, focusIndex + max(visibleCardCount, backtrack))

        let rowPrefix = "\(id)\u{1}"
        for key in [initialFocusCardKey, restrictFocusToCardKey] {
            guard let key, key.hasPrefix(rowPrefix) else { continue }
            let itemID = String(key.dropFirst(rowPrefix.count))
            if let targetIndex = items.firstIndex(where: { $0.id == itemID }) {
                lowerBound = min(lowerBound, targetIndex)
                upperBound = max(upperBound, targetIndex)
            }
        }

        return Array(lowerBound...upperBound)
    }

    private var stripHeight: CGFloat {
        let imageHeight: CGFloat = homeLayout == "Compact" ? 255 : 315
        return imageHeight + (posterLabels ? 48 : 0) + TVHomeLayout.stripVerticalPadding * 2
    }

    /// The row's own height, declared rather than measured.
    ///
    /// Home's rows live in a `LazyVStack`, which has to mount a row to learn
    /// how tall it is. Moving down therefore scrolled against an estimate,
    /// mounted the rows it passed — around seventy-five cards, a tenth of a
    /// second after the key press — and then corrected the offset once their
    /// real heights were known. That correction is the stutter: the viewport
    /// stops, then continues to the right place. Moving up never did it,
    /// because those rows were still mounted from a moment earlier.
    ///
    /// `stripHeight` was already exact; only the title above it was unknown,
    /// so it gets a declared height too and the sum becomes the row's.
    private var headerHeight: CGFloat { 44 }

    private var rowHeight: CGFloat { headerHeight + 10 + stripHeight }

    private func isWatched(_ item: NuvioMeta) -> Bool? {
        let normalizedType = item.type.lowercased()
        let titleWatched = !watchedTitleKeys.isDisjoint(
            with: WatchedStore.catalogTitleIdentityKeys(for: item)
        )
        guard ["series", "tv", "show", "tvshow"].contains(normalizedType) else {
            return titleWatched
        }
        return titleWatched ? true : nil
    }

    private var defaultFocusCardKey: String? {
        guard !items.isEmpty else { return nil }
        // Every row shares one FocusState, so an unfocused row that keeps
        // offering a default can re-assert its own key on any body re-render
        // and drag focus back off the row the user just moved to. Only offer
        // one while this row holds focus, or while nothing is focused at all
        // (launch, and returning from an overlay).
        #if os(macOS)
        // macOS has no focus engine, so Home drives focus explicitly and is the
        // single authority for it. A row must never offer a default: focus dips
        // through nil on every re-render, and a row that answers that dip
        // re-seeds its own first card — which is what kept dragging horizontal
        // moves back to the start of the row.
        return nil
        #else
        guard isRowFocused || externalFocus?.wrappedValue == nil else { return nil }
        #endif
        let idx = effectiveScrollIndex
        return "\(id)\u{1}\(items[idx].id)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                Text(title)
                    .font(.custom("Inter-Bold", size: 30))
                    .foregroundColor(.white)

                if catalogAddonNames, let addonName = addonName, !addonName.isEmpty {
                    Text(addonName)
                        .font(.custom("Inter-SemiBold", size: 16))
                        .foregroundColor(SettingsAccent.color(for: theme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(SettingsAccent.color(for: theme).opacity(0.18), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(SettingsAccent.color(for: theme).opacity(0.35), lineWidth: 1)
                        )
                }
            }
            .padding(.leading, TVLayout.rowLeading)
            .offset(y: 8)
            #if os(macOS)
            .frame(height: headerHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            #else
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            .zIndex(1)

            cardStrip
                .zIndex(0)
        }
        #if os(macOS)
        // See `rowHeight`: a declared height is what lets the lazy stack place
        // this row without mounting it first.
        .frame(height: rowHeight, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        #if !os(macOS)
        // On macOS a focus section swallows the arrow keys trying to move focus
        // within it, and Home never sees the command. Focus is driven here, so
        // the section earns nothing.
        .focusSection()
        #endif
        .defaultFocusIfAvailable(externalFocus, defaultFocusCardKey)
        #if os(macOS)
        .onChange(of: macFocusedCardKey) { _, key in
            macFollowExternalFocus(key)
        }
        #endif
    }

    private var cardStrip: some View {
        GeometryReader { geo in
            #if DEBUG
            let rowLayoutStarted = TVHomeDebugTrace.now()
            #endif
            let stripWidth = max(1920, geo.size.width + horizontalEdgeInset * 2)
            let rowHomeLayout = homeLayout
            let rowPosterLabels = posterLabels
            let rowSmoothFocus = smoothFocus
            let rowFocusHighlighter = focusHighlighter
            let rowCardFocusAnimations = rowSmoothFocus && !suppressFocusAnimations
            // Must match the tile actually rendered: this drives the per-index
            // scroll offset and the leading pad for materialized cards, so a
            // portrait width in a landscape row shifts the strip by the
            // difference on every card.
            let rowPosterWidth: CGFloat = compactPosterWidth
            let rowCardSpacing: CGFloat = rowHomeLayout == "Compact" ? 22 : 28
            let visibleCardCount = max(1, Int(ceil(stripWidth / (rowPosterWidth + rowCardSpacing))) + 1)
            let materializedIndices = materializedCardIndices(visibleCardCount: visibleCardCount)

            #if DEBUG
            if TVHomeDebugTrace.enabled {
                traceRowLayout(
                    enabled: true,
                    rowID: id,
                    itemCount: items.count,
                    mountedCount: materializedIndices.count,
                    guideEntries: 0,
                    index: effectiveScrollIndex
                )
            }
            #endif

            HStack(alignment: .top, spacing: rowCardSpacing) {
                ForEach(materializedIndices, id: \.self) { itemIndex in
                    let item = items[itemIndex]
                    let cardKey = "\(id)\u{1}\(item.id)"
                    let shouldRequestInitialFocus = cardKey == initialFocusCardKey
                    let progressItem = progressByItemId[item.id]
                    let handleFocus: (NuvioMeta) -> Void = { focused in
                        let focusStarted = TVHomeDebugTrace.now()
                        TVHomeDebugTrace.log(
                            "focus.begin row=\(id) index=\(itemIndex) items=\(items.count) "
                                + "mounted=\(materializedIndices.count) meta=\(focused.id)"
                        )
                        if effectiveScrollIndex != itemIndex {
                            let updateScrollPosition = {
                                scrollIndex = itemIndex
                                onScrollIndexChange(itemIndex)
                            }
                            if rowSmoothFocus && !suppressFocusAnimations {
                                withAnimation(TVHomeLayout.scrollAnimation) {
                                    updateScrollPosition()
                                }
                            } else {
                                var transaction = Transaction()
                                transaction.animation = nil
                                withTransaction(transaction) {
                                    updateScrollPosition()
                                }
                            }
                        }
                        let approachStarted = TVHomeDebugTrace.now()
                        onApproachEnd(focused)
                        TVHomeDebugTrace.log(
                            "focus.approach row=\(id) index=\(itemIndex) "
                                + "elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: approachStarted))"
                        )
                        let parentStarted = TVHomeDebugTrace.now()
                        onFocus(focused)
                        TVHomeDebugTrace.log(
                            "focus.end row=\(id) index=\(itemIndex) "
                                + "parentMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: parentStarted)) "
                                + "totalMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: focusStarted))"
                        )
                    }
                    PosterCard(
                        meta: item,
                        // The focus-expand effect is redundant on a tile that is
                        // already landscape, and would fight its layout width.
                        isLandscape: !usesLandscapeTiles
                            && rowHomeLayout == "Modern"
                            && landscapeFocusedId == cardKey,
                        landscapeTile: usesLandscapeTiles,
                        continueProgress: progressItem?.progress,
                        continueRemainingText: progressItem?.remainingText,
                        continueEpisodeText: progressItem?.episodeLabel,
                        continueEpisodeTitleText: progressItem?.episodeDisplayTitle,
                        continueEpisodeArtworkURL: progressItem?.episodeArtworkURL,
                        continueIsUpNext: progressItem?.isUpNextEntry == true,
                        continueUpNextBadgeText: progressItem?.upNextBadgeText,
                        continueBadgeCountdown: progressItem?.badgeCountdown,
                        showsWatchedBadge: id != TVHomeSection.continueWatchingId && id != TVHomeSection.upcomingId,
                        shouldRequestInitialFocus: shouldRequestInitialFocus,
                        onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
                        onFocus: handleFocus,
                        onBlur: onBlur,
                        macFocusedCardKey: macFocusedCardKey,
                        externalFocus: externalFocus,
                        externalFocusValue: cardKey,
                        onLongPress: onLongPress,
                        onOpenDetails: onOpenDetails != nil ? { onOpenDetails?(item) } : nil,
                        onPlayManually: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                            if let p = progressItem { onPlayContinueWatchingManually?(p) }
                        } : nil,
                        onStartFromBeginning: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                            if let p = progressItem { onStartContinueWatchingFromBeginning?(p) }
                        } : nil,
                        onRemoveFromContinueWatching: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                            if let p = progressItem { onRemoveFromContinueWatching?(p) }
                        } : nil,
                        onMarkWatched: (id == TVHomeSection.continueWatchingId && progressItem != nil) ? {
                            if let p = progressItem { ContinueWatchingActions.markWatched(p) }
                        } : nil,
                        onNotInterested: (id == TVHomeSection.continueWatchingId && progressItem?.isRecommendation == true) ? {
                            if let p = progressItem { ContinueWatchingActions.notInterested(p) }
                        } : nil,
                        layoutMode: rowHomeLayout,
                        showPosterLabels: rowPosterLabels,
                        smoothFocusAnimations: rowCardFocusAnimations,
                        focusHighlighterEnabled: rowFocusHighlighter,
                        retainFocusAppearance: retainFocusAppearanceForCardKey == cardKey,
                        allowsFocus: true,
                        isWatched: isWatched(item)
                    ) {
                        onSelect(item)
                    }
                    .disabled(
                        {
                            if restrictFocusToCardKey != nil, restrictFocusToCardKey != cardKey {
                                return true
                            }
                            #if os(macOS)
                            // Home drives focus directly here, so every mounted
                            // card has to be able to receive it. Narrowing this
                            // to the scrolled-to card is a focus-engine device
                            // that only makes sense on tvOS.
                            return false
                            #else
                            return !isRowFocused && itemIndex != effectiveScrollIndex
                            #endif
                        }()
                    )
                }
            }
            .padding(.leading, CGFloat(materializedIndices.first ?? 0) * (rowPosterWidth + rowCardSpacing))
            .padding(.vertical, TVHomeLayout.stripVerticalPadding)
            .offset(
                x: horizontalEdgeInset + TVLayout.rowLeading
                    - CGFloat(effectiveScrollIndex) * (rowPosterWidth + rowCardSpacing)
            )
            .frame(
                width: stripWidth,
                height: stripHeight,
                alignment: .topLeading
            )
            .clipped()
            .offset(x: -horizontalEdgeInset)
            #if os(macOS)
            .modifier(MacRowSwipe { macStep($0) })
            #endif
            .animation(rowCardFocusAnimations ? TVHomeLayout.scrollAnimation : nil, value: landscapeFocusedId)
            .onAppear {
                #if DEBUG
                if TVHomeDebugTrace.enabled {
                    TVHomeDebugTrace.log(
                        "row.layout.appear row=\(id) ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: rowLayoutStarted))"
                    )
                }
                #endif
            }
        }
        .frame(height: stripHeight)
    }

    private func traceRowLayout(
        enabled: Bool,
        rowID: String,
        itemCount: Int,
        mountedCount: Int,
        guideEntries: Int,
        index: Int
    ) {
        TVHomeDebugTrace.log("row.layout row=\(rowID) items=\(itemCount) mounted=\(mountedCount) index=\(index)")
    }
}

extension TVCatalogRow: Equatable {
    static func == (lhs: TVCatalogRow, rhs: TVCatalogRow) -> Bool {
        let lhsTargetInRow = lhs.restrictFocusToCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsTargetInRow = rhs.restrictFocusToCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        let restrictEqual = (lhs.restrictFocusToCardKey != nil) == (rhs.restrictFocusToCardKey != nil)
            && (lhsTargetInRow == rhsTargetInRow)
            && (!lhsTargetInRow || lhs.restrictFocusToCardKey == rhs.restrictFocusToCardKey)

        let lhsRetainInRow = lhs.retainFocusAppearanceForCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRetainInRow = rhs.retainFocusAppearanceForCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        let retainEqual = (lhsRetainInRow == rhsRetainInRow)
            && (!lhsRetainInRow || lhs.retainFocusAppearanceForCardKey == rhs.retainFocusAppearanceForCardKey)

        #if os(macOS)
        // Same reasoning as `restrictFocusToCardKey` above: compare the focused
        // key only while it belongs to this row, so the row re-renders (and
        // scrolls) when focus moves inside it without waking every other row.
        let lhsFocusInRow = lhs.macFocusedCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsFocusInRow = rhs.macFocusedCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        if lhsFocusInRow != rhsFocusInRow { return false }
        if lhsFocusInRow, lhs.macFocusedCardKey != rhs.macFocusedCardKey { return false }
        #endif
        return lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.addonName == rhs.addonName
            && lhs.horizontalEdgeInset == rhs.horizontalEdgeInset
            && lhs.items == rhs.items
            && lhs.watchedTitleKeys == rhs.watchedTitleKeys
            && lhs.initialScrollIndex == rhs.initialScrollIndex
            && lhs.initialFocusCardKey == rhs.initialFocusCardKey
            && lhs.landscapeFocusedId == rhs.landscapeFocusedId
            && restrictEqual
            && retainEqual
            && lhs.suppressFocusAnimations == rhs.suppressFocusAnimations
            && lhs.isRowFocused == rhs.isRowFocused
    }
}

enum TVHomeGridLayout {
    static let columns = 7
    static let rows = 3
    static let previewItemCount = columns * rows - 1
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let itemSpacing: CGFloat = 28
    static let sectionSpacing: CGFloat = 54
    static let heroPageLimit = 7
    static let seeAllID = "__see_all__"

    static var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.fixed(posterWidth), spacing: itemSpacing, alignment: .top),
            count: columns
        )
    }

    static func isWatched(_ item: NuvioMeta, watchedTitleKeys: Set<String>) -> Bool? {
        let type = item.type.lowercased()
        let titleWatched = !watchedTitleKeys.isDisjoint(
            with: WatchedStore.catalogTitleIdentityKeys(for: item)
        )
        guard ["series", "tv", "show", "tvshow"].contains(type) else {
            return titleWatched
        }
        return titleWatched ? true : nil
    }
}

struct TVHomeCatalogGridSection: View {
    let section: TVHomeSection
    let watchedTitleKeys: Set<String>
    let initialFocusCardKey: String?
    /// Home's focused card key as a plain value — see PosterCard for why the
    /// focus binding alone cannot drive a re-render.
    var macFocusedCardKey: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var restrictFocusToCardKey: String? = nil
    var suppressFocusAnimations = false
    let onInitialFocusRequested: () -> Void
    let onFocus: (NuvioMeta) -> Void
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    let onSeeAllFocus: () -> Void
    let onSeeAll: () -> Void

    @AppStorage(SettingsKey.catalogAddonNames) private var catalogAddonNames = true
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue

    private var previewItems: [NuvioMeta] {
        Array(section.items.prefix(TVHomeGridLayout.previewItemCount))
    }

    private var seeAllKey: String {
        "\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                Text(section.title)
                    .font(.custom("Inter-Bold", size: 30))
                    .foregroundColor(.white)

                if catalogAddonNames, let addonName = section.addonName, !addonName.isEmpty {
                    Text(addonName)
                        .font(.custom("Inter-SemiBold", size: 16))
                        .foregroundColor(SettingsAccent.color(for: theme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(SettingsAccent.color(for: theme).opacity(0.18), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(SettingsAccent.color(for: theme).opacity(0.35), lineWidth: 1)
                        )
                }
            }

            LazyVGrid(
                columns: TVHomeGridLayout.gridColumns,
                alignment: .leading,
                spacing: TVHomeGridLayout.itemSpacing
            ) {
                ForEach(previewItems) { item in
                    let cardKey = "\(section.id)\u{1}\(item.id)"
                    let shouldRequestInitialFocus = cardKey == initialFocusCardKey
                    PosterGridCard(
                        meta: item,
                        width: TVHomeGridLayout.posterWidth,
                        height: TVHomeGridLayout.posterHeight,
                        externalFocus: externalFocus,
                        focusValue: cardKey,
                        retainFocusAppearance: restrictFocusToCardKey == cardKey,
                        isWatched: TVHomeGridLayout.isWatched(item, watchedTitleKeys: watchedTitleKeys),
                        shouldRequestInitialFocus: shouldRequestInitialFocus,
                        onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
                        onFocus: { onFocus($0) },
                        onLongPress: onLongPress.map { cb in { cb(item) } },
                        // Handed in all along but never passed on, so on macOS
                        // no grid card could ever show the caret.
                        macIsFocused: macFocusedCardKey == cardKey
                    ) {
                        onSelect(item)
                    }
                    .disabled(restrictFocusToCardKey != nil && restrictFocusToCardKey != cardKey)
                    // Scroll target: Home brings each line of the grid to the
                    // middle as the macOS caret reaches it.
                    .id(cardKey)
                }

                TVHomeSeeAllCard(
                    title: section.title,
                    macFocusedCardKey: macFocusedCardKey,
                    externalFocus: externalFocus,
                    externalFocusValue: seeAllKey,
                    retainFocusAppearance: restrictFocusToCardKey == seeAllKey,
                    onFocus: onSeeAllFocus,
                    action: onSeeAll
                )
                .disabled(restrictFocusToCardKey != nil && restrictFocusToCardKey != seeAllKey)
                .id(seeAllKey)
            }
        }
        .padding(.horizontal, TVLayout.rowLeading)
    }
}

struct TVHomeSeeAllCard: View {
    let title: String
    /// Home's focused card key as a plain value — see PosterCard for why the
    /// focus binding alone cannot drive a re-render.
    var macFocusedCardKey: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    let externalFocusValue: String
    var retainFocusAppearance = false
    let onFocus: () -> Void
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw

    private var showsFocusedAppearance: Bool {
        isFocused || retainFocusAppearance
            || (macFocusedCardKey != nil && macFocusedCardKey == externalFocusValue)
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 18) {
                Image(systemName: "rectangle.grid.3x2.fill")
                    .font(.system(size: 48, weight: .medium))
                Text(L10n.string("action_see_all", fallback: "See All"))
                    .font(.system(size: 24, weight: .bold))
                Text(title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .foregroundColor(.white)
            .frame(width: TVHomeGridLayout.posterWidth, height: TVHomeGridLayout.posterHeight)
            .modifier(LiquidGlassSurface(cornerRadius: cardCornerRadius, prominent: showsFocusedAppearance))
            .overlay(
                shape.stroke(
                    showsFocusedAppearance ? AppFocusOutline.color : .clear,
                    lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                )
            )
            .shadow(
                color: .black.opacity(showsFocusedAppearance ? 0.5 : 0.2),
                radius: showsFocusedAppearance ? 16 : 6
            )
            .scaleEffect(showsFocusedAppearance ? 1.06 : 1)
        }
        .buttonStyle(PosterCardButtonStyle())
        .nuvioFocusable()
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue))
        .focusEffectDisabledIfAvailable()
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus() }
        }
        .animation(smoothFocus ? .spring(response: 0.28, dampingFraction: 0.75) : nil, value: showsFocusedAppearance)
    }
}

struct TVHomeCatalogBrowseView: View {
    let section: TVHomeSection
    let repository: CatalogRepository
    let watchedTitleKeys: Set<String>
    let onDismiss: () -> Void
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil

    @State private var items: [NuvioMeta]
    @State private var pendingItems: [NuvioMeta]
    @State private var nextSkip: Int
    @State private var hasMore: Bool
    @State private var isLoadingMore = false
    @FocusState private var focusedItemID: String?
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    init(
        section: TVHomeSection,
        repository: CatalogRepository,
        watchedTitleKeys: Set<String>,
        onDismiss: @escaping () -> Void,
        onSelect: @escaping (NuvioMeta) -> Void,
        onLongPress: ((NuvioMeta) -> Void)?
    ) {
        self.section = section
        self.repository = repository
        self.watchedTitleKeys = watchedTitleKeys
        self.onDismiss = onDismiss
        self.onSelect = onSelect
        self.onLongPress = onLongPress
        _items = State(initialValue: section.items)
        _pendingItems = State(initialValue: section.pendingItems)
        _nextSkip = State(initialValue: section.nextSkip ?? section.items.count)
        _hasMore = State(initialValue: section.hasMore || !section.pendingItems.isEmpty)
    }

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title)
                        .font(.system(size: 42, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("1 catalog")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                }
                .padding(.horizontal, 60)
                .padding(.top, 48)

                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(
                                minimum: CollectionFolderGridMetrics.posterWidth,
                                maximum: CollectionFolderGridMetrics.posterWidth
                            ),
                            spacing: CollectionFolderGridMetrics.posterGap,
                            alignment: .top
                        )],
                        alignment: .leading,
                        spacing: CollectionFolderGridMetrics.posterGap
                    ) {
                        ForEach(items) { item in
                            CollectionFolderResultCard(
                                meta: item,
                                externalFocus: $focusedItemID
                            ) {
                                onSelect(item)
                            }
                            .onAppear {
                                loadMoreIfNeeded(currentItem: item)
                            }
                        }

                        if isLoadingMore {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.25)
                                .frame(
                                    width: CollectionFolderGridMetrics.posterWidth,
                                    height: CollectionFolderGridMetrics.posterHeight
                                )
                        }
                    }
                    .padding(.top, 16)
                    .padding(.horizontal, 60)

                    Color.clear.frame(height: 60)
                }
                .scrollIndicators(.hidden)
                .focusSection()
                .defaultFocusIfAvailable($focusedItemID, items.first?.id)
            }
        }
        .onExitCommand(perform: onDismiss)
    }

    @MainActor
    private func loadMoreIfNeeded(currentItem: NuvioMeta) {
        guard hasMore,
              !isLoadingMore,
              let index = items.firstIndex(where: { $0.id == currentItem.id }),
              index >= max(items.count - TVHomeRowPrefetchThreshold, 0) else { return }

        if !pendingItems.isEmpty {
            let batchCount = min(50, pendingItems.count)
            let batch = Array(pendingItems.prefix(batchCount))
            pendingItems.removeFirst(batchCount)
            let currentIDs = Set(items.map(\.id))
            items.append(contentsOf: batch.filter { !currentIDs.contains($0.id) })
            hasMore = !pendingItems.isEmpty || (section.contentType != nil && section.catalogId != nil)
            isLoadingMore = true
            Task { @MainActor in
                defer { isLoadingMore = false }
                let enrichedBatch = await TmdbDetailsService.localizedMetadata(for: batch)
                let enrichedById = Dictionary(uniqueKeysWithValues: enrichedBatch.map { ($0.id, $0) })
                items = items.map { enrichedById[$0.id] ?? $0 }
            }
            return
        }

        guard let contentType = section.contentType,
              let catalogId = section.catalogId else {
            hasMore = false
            return
        }

        isLoadingMore = true
        let requestedSkip = nextSkip
        Task { @MainActor in
            defer { isLoadingMore = false }
            do {
                let page = try await repository.browseCatalog(
                    addonId: section.addonId,
                    contentType: contentType,
                    catalogId: catalogId,
                    skip: requestedSkip,
                    genre: section.catalogGenre
                )
                let existingIDs = Set(items.map(\.id))
                let newItems = page.items.filter { !existingIDs.contains($0.id) }
                items.append(contentsOf: newItems)
                nextSkip = page.nextSkip ?? (requestedSkip + page.items.count)
                hasMore = page.hasMore && !newItems.isEmpty
            } catch {
                hasMore = false
            }
        }
    }
}

enum TVCollectionFolderCardLayout {
    static func cardHeight(layoutMode: String) -> CGFloat {
        layoutMode == "Compact" ? 255 : 315
    }

    static func cardWidth(shape: CollectionTileShape, layoutMode: String) -> CGFloat {
        let height = cardHeight(layoutMode: layoutMode)
        switch shape {
        case .poster:
            return layoutMode == "Compact" ? 170 : 210
        case .landscape:
            return layoutMode == "Compact" ? (height * CGFloat(shape.aspectRatio)).rounded() : 560
        case .square:
            return (height * CGFloat(shape.aspectRatio)).rounded()
        }
    }

    static func rowSpacing(layoutMode: String) -> CGFloat {
        layoutMode == "Compact" ? 22 : 28
    }

    static func scrollOffset(
        to index: Int,
        folders: [TVCollectionFolderItem],
        layoutMode: String
    ) -> CGFloat {
        guard index > 0 else { return 0 }
        let spacing = rowSpacing(layoutMode: layoutMode)
        var offset: CGFloat = 0
        let end = min(index, folders.count)
        for i in 0..<end {
            offset += cardWidth(shape: folders[i].tileShape, layoutMode: layoutMode) + spacing
        }
        return offset
    }
}

struct TVCollectionFolderRow: View {
    let id: String
    let title: String
    let horizontalEdgeInset: CGFloat
    let folders: [TVCollectionFolderItem]
    let initialScrollIndex: Int
    let onScrollIndexChange: (Int) -> Void
    let initialFocusCardKey: String?
    /// Home's focused card key as a plain value — see PosterCard for why the
    /// focus binding alone cannot drive a re-render.
    var macFocusedCardKey: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var restrictFocusToCardKey: String? = nil
    var retainFocusAppearanceForCardKey: String? = nil
    var suppressFocusAnimations = false
    var isRowFocused = false
    let onInitialFocusRequested: () -> Void
    let onFocus: (TVCollectionFolderItem) -> Void
    let onSelect: (TVCollectionFolderItem) -> Void

    @State private var scrollIndex: Int?
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    private var effectiveScrollIndex: Int {
        let raw = scrollIndex ?? initialScrollIndex
        guard !folders.isEmpty else { return 0 }
        return min(max(raw, 0), folders.count - 1)
    }

    private var rowSpacing: CGFloat {
        TVCollectionFolderCardLayout.rowSpacing(layoutMode: homeLayout)
    }

    private var imageHeight: CGFloat {
        TVCollectionFolderCardLayout.cardHeight(layoutMode: homeLayout)
    }

    /// Matches a catalog row exactly — header, spacing and strip — whether or
    /// not these folders show their titles. Reserving the label space only
    /// when some folder had a title made Sports and Discover, whose tiles hide
    /// theirs, 48 pt shorter than every row around them; with the caret
    /// pinning each row to the same place, the glass edge and the next row
    /// then landed somewhere else for those rows alone.
    private var stripHeight: CGFloat {
        imageHeight + (posterLabels ? 48 : 0) + TVHomeLayout.stripVerticalPadding * 2
    }

    private static let headerHeight: CGFloat = 44

    private var rowHeight: CGFloat { Self.headerHeight + 10 + stripHeight }


    #if os(macOS)
    /// Folder-row counterpart of the meta row's follower: moves this row's
    /// scroll window to a folder Home has just focused, so a card outside the
    /// mounted window can exist for focus to land on.
    private func macFollowExternalFocus(_ key: String?) {
        let prefix = "\(id)\u{1}"
        guard let key, key.hasPrefix(prefix) else { return }
        let folderId = String(key.dropFirst(prefix.count))
        guard let index = folders.firstIndex(where: { $0.id == folderId }),
              effectiveScrollIndex != index else { return }
        scrollIndex = index
        onScrollIndexChange(index)
    }

    /// A trackpad swipe or Shift+wheel over the row moves it a folder at a time.
    private func macStep(_ delta: Int) {
        guard !folders.isEmpty else { return }
        let index = min(max(effectiveScrollIndex + delta, 0), folders.count - 1)
        guard index != effectiveScrollIndex else { return }
        scrollIndex = index
        onScrollIndexChange(index)
    }
    #endif

    private func materializedCardIndices(
        stripWidth: CGFloat,
        layoutMode: String
    ) -> [Int] {
        guard !folders.isEmpty else { return [] }

        let focusIndex = effectiveScrollIndex
        #if os(macOS)
        // Wide enough that arrowing cannot outrun it between re-centres, and no
        // wider. At 40 a row mounted up to eighty-one cards, so every row the
        // viewport passed over cost that many card bodies — around seventy-five
        // of them a tenth of a second after a key press, blocking the main
        // thread in the middle of the scroll and felt as the glide stalling and
        // then completing.
        //
        // The 40 was reasoned from the focus engine: an unmounted card cannot
        // take focus. That does not hold here — the caret is a plain value the
        // card compares against, and the window recentres on it every render —
        // so it only has to cover what is on screen plus a margin.
        let backtrack = 10
        #else
        let backtrack = 4
        #endif
        var lowerBound = max(0, focusIndex - backtrack)
        var upperBound = focusIndex
        let spacing = TVCollectionFolderCardLayout.rowSpacing(layoutMode: layoutMode)
        var coveredWidth: CGFloat = 0

        for index in focusIndex..<folders.count {
            coveredWidth += TVCollectionFolderCardLayout.cardWidth(
                shape: folders[index].tileShape,
                layoutMode: layoutMode
            ) + spacing
            upperBound = index
            if coveredWidth >= stripWidth { break }
        }

        #if os(macOS)
        // The loop above only mounts as far as the strip is wide; extend it so
        // arrowing past the visible edge still finds a card to focus.
        upperBound = min(folders.count - 1, max(upperBound, focusIndex + backtrack))
        #endif

        let rowPrefix = "\(id)\u{1}"
        for key in [initialFocusCardKey, restrictFocusToCardKey] {
            guard let key, key.hasPrefix(rowPrefix) else { continue }
            let folderID = String(key.dropFirst(rowPrefix.count))
            if let targetIndex = folders.firstIndex(where: { $0.id == folderID }) {
                lowerBound = min(lowerBound, targetIndex)
                upperBound = max(upperBound, targetIndex)
            }
        }

        return Array(lowerBound...upperBound)
    }

    private var defaultFocusFolderKey: String? {
        guard !folders.isEmpty else { return nil }
        // See TVCatalogRow.defaultFocusCardKey — an unfocused row must not
        // re-assert itself into the shared FocusState.
        #if os(macOS)
        // macOS has no focus engine, so Home drives focus explicitly and is the
        // single authority for it. A row must never offer a default: focus dips
        // through nil on every re-render, and a row that answers that dip
        // re-seeds its own first card — which is what kept dragging horizontal
        // moves back to the start of the row.
        return nil
        #else
        guard isRowFocused || externalFocus?.wrappedValue == nil else { return nil }
        #endif
        let idx = effectiveScrollIndex
        return "\(id)\u{1}\(folders[idx].id)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.custom("Inter-Bold", size: 30))
                .foregroundColor(.white)
                .padding(.leading, TVLayout.rowLeading)
                .offset(y: 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.headerHeight, alignment: .leading)
                .zIndex(2)

            cardStrip
                .zIndex(0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: rowHeight, alignment: .topLeading)
        #if !os(macOS)
        // On macOS a focus section swallows the arrow keys trying to move focus
        // within it, and Home never sees the command. Focus is driven here, so
        // the section earns nothing.
        .focusSection()
        #endif
        .defaultFocusIfAvailable(externalFocus, defaultFocusFolderKey)
        #if os(macOS)
        .onChange(of: macFocusedCardKey) { _, key in
            macFollowExternalFocus(key)
        }
        #endif
    }

    private var cardStrip: some View {
        GeometryReader { geo in
            let stripWidth = max(1920, geo.size.width + horizontalEdgeInset * 2)
            let rowHomeLayout = homeLayout
            let rowPosterLabels = posterLabels
            let rowSmoothFocus = smoothFocus
            let rowFocusHighlighter = focusHighlighter
            let rowSpacing = TVCollectionFolderCardLayout.rowSpacing(layoutMode: rowHomeLayout)
            let scrollX = TVCollectionFolderCardLayout.scrollOffset(
                to: effectiveScrollIndex,
                folders: folders,
                layoutMode: rowHomeLayout
            )
            let materializedIndices = materializedCardIndices(
                stripWidth: stripWidth,
                layoutMode: rowHomeLayout
            )

            HStack(alignment: .top, spacing: rowSpacing) {
                ForEach(materializedIndices, id: \.self) { index in
                    let folder = folders[index]
                    let cardKey = "\(id)\u{1}\(folder.id)"
                    let shouldRequestInitialFocus = cardKey == initialFocusCardKey
                    TVCollectionFolderCard(
                        folder: folder,
                        shouldRequestInitialFocus: shouldRequestInitialFocus,
                        onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
                        macFocusedCardKey: macFocusedCardKey,
                        externalFocus: externalFocus,
                        externalFocusValue: cardKey,
                        onFocus: {
                            if effectiveScrollIndex != index {
                                scrollIndex = index
                                onScrollIndexChange(index)
                            }
                            onFocus(folder)
                        },
                        layoutMode: rowHomeLayout,
                        showPosterLabels: rowPosterLabels,
                        smoothFocusAnimations: rowSmoothFocus,
                        focusHighlighterEnabled: rowFocusHighlighter,
                        retainFocusAppearance: retainFocusAppearanceForCardKey == cardKey,
                        allowsFocus: true,
                        onSelect: { onSelect(folder) }
                    )
                    .disabled(
                        {
                            if restrictFocusToCardKey != nil, restrictFocusToCardKey != cardKey {
                                return true
                            }
                            #if os(macOS)
                            // Home drives focus directly here, so every mounted
                            // card has to be able to receive it. Narrowing this
                            // to the scrolled-to card is a focus-engine device
                            // that only makes sense on tvOS.
                            return false
                            #else
                            return !isRowFocused && index != effectiveScrollIndex
                            #endif
                        }()
                    )
                }
            }
            .padding(
                .leading,
                TVCollectionFolderCardLayout.scrollOffset(
                    to: materializedIndices.first ?? 0,
                    folders: folders,
                    layoutMode: rowHomeLayout
                )
            )
            .padding(.vertical, TVHomeLayout.stripVerticalPadding)
            .offset(x: horizontalEdgeInset + TVLayout.rowLeading - scrollX)
            .frame(
                width: stripWidth,
                height: stripHeight,
                alignment: .topLeading
            )
            .clipped()
            .offset(x: -horizontalEdgeInset)
            #if os(macOS)
            .modifier(MacRowSwipe { macStep($0) })
            #endif
            .animation(
                rowSmoothFocus && !suppressFocusAnimations ? TVHomeLayout.scrollAnimation : nil,
                value: effectiveScrollIndex
            )
        }
        .frame(height: stripHeight)
    }
}

extension TVCollectionFolderRow: Equatable {
    static func == (lhs: TVCollectionFolderRow, rhs: TVCollectionFolderRow) -> Bool {
        let lhsRestrictInRow = lhs.restrictFocusToCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRestrictInRow = rhs.restrictFocusToCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        let restrictEqual = (lhsRestrictInRow == rhsRestrictInRow)
            && (!lhsRestrictInRow || lhs.restrictFocusToCardKey == rhs.restrictFocusToCardKey)

        let lhsRetainInRow = lhs.retainFocusAppearanceForCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRetainInRow = rhs.retainFocusAppearanceForCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        let retainEqual = (lhsRetainInRow == rhsRetainInRow)
            && (!lhsRetainInRow || lhs.retainFocusAppearanceForCardKey == rhs.retainFocusAppearanceForCardKey)

        #if os(macOS)
        // Same reasoning as `restrictFocusToCardKey` above: compare the focused
        // key only while it belongs to this row, so the row re-renders (and
        // scrolls) when focus moves inside it without waking every other row.
        let lhsFocusInRow = lhs.macFocusedCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsFocusInRow = rhs.macFocusedCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        if lhsFocusInRow != rhsFocusInRow { return false }
        if lhsFocusInRow, lhs.macFocusedCardKey != rhs.macFocusedCardKey { return false }
        #endif
        return lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.horizontalEdgeInset == rhs.horizontalEdgeInset
            && lhs.folders == rhs.folders
            && lhs.initialScrollIndex == rhs.initialScrollIndex
            && lhs.initialFocusCardKey == rhs.initialFocusCardKey
            && restrictEqual
            && retainEqual
            && lhs.suppressFocusAnimations == rhs.suppressFocusAnimations
            && lhs.isRowFocused == rhs.isRowFocused
    }
}

/// A folder's cover, held in the shared in-memory image cache.
///
/// `AsyncImage` keeps nothing: every time a row scrolled back into a lazy
/// stack, or re-rendered with a new identity, it started the download again
/// and drew the empty tile until it finished. These covers are 250–370 KB and
/// take one to three seconds each, so a row that had been on screen a moment
/// earlier could sit blank — the Sports row in Grid View did exactly that.
struct CachedFolderCover<Content: View, Placeholder: View>: View {
    let url: URL
    /// Lighten black ink so a logo shows on a dark tile (`DarkLogoInk`).
    var lightensDarkInk = false
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var loadedURL: URL?

    /// Already in memory from an earlier draw or the prefetch, so the tile
    /// shows at once instead of after a hop to the cache.
    private var immediate: UIImage? {
        guard let raw = PosterArtworkCache.shared.cachedImage(
            for: url, maxPixelSize: CollectionArtPrefetch.coverPixels
        ) else { return nil }
        return lightensDarkInk ? DarkLogoInk.cachedResult(for: url, original: raw) : raw
    }

    var body: some View {
        Group {
            if let image, loadedURL == url {
                content(Image(uiImage: image))
            } else if let immediate {
                content(Image(uiImage: immediate))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard loadedURL != url || image == nil else { return }
            TVHomeDebugTrace.log("folderCover.begin \(url.lastPathComponent)")
            // The poster cache: on disk across launches, one fetch per
            // address however many tiles ask, decoded at tile size. The
            // backdrop cache decoded every cover at screen size, in memory
            // only, so a Home full of folders refetched and redecoded them.
            var fetched = await PosterArtworkCache.shared.image(
                for: url, maxPixelSize: CollectionArtPrefetch.coverPixels, isCover: true
            )
            if fetched == nil, !Task.isCancelled {
                // A slow host timed out: once more before leaving it blank.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                fetched = await PosterArtworkCache.shared.image(
                    for: url, maxPixelSize: CollectionArtPrefetch.coverPixels, isCover: true
                )
            }
            guard let loaded = fetched, !Task.isCancelled else {
                TVHomeDebugTrace.log("folderCover.none cancelled=\(Task.isCancelled) \(url.lastPathComponent)")
                return
            }
            TVHomeDebugTrace.log("folderCover.done \(url.lastPathComponent)")
            var shown = loaded
            if lightensDarkInk, let lightened = await DarkLogoInk.lightened(loaded, url: url) {
                guard !Task.isCancelled else { return }
                shown = lightened
            }
            image = shown
            loadedURL = url
        }
    }
}

/// Logos drawn in black or dark grey — Apple TV+, A24, Pixar, DC, the
/// HBO in "HBO max", Marvel's "STUDIOS" — vanish on Home's dark tiles. This
/// turns that ink light and leaves colored ink alone, so Marvel keeps its
/// red box and Peacock its dots; inverting the whole logo would recolor them.
/// Covers with no see-through area (a picture rather than a logo) are left
/// as they are.
enum DarkLogoInk {
    private static let cache = NSCache<NSURL, UIImage>()
    /// URLs whose logo needed no change.
    private static var unchanged = Set<URL>()
    private static let lock = NSLock()

    /// What was already worked out for `url`: the lightened logo, the
    /// original when it needed no change, or nil when not yet measured.
    static func cachedResult(for url: URL, original: UIImage) -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        lock.lock()
        defer { lock.unlock() }
        return unchanged.contains(url) ? original : nil
    }

    /// The lightened logo, or nil when it has no dark ink to lighten.
    static func lightened(_ image: UIImage, url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        lock.lock()
        let known = unchanged.contains(url)
        lock.unlock()
        if known { return nil }

        guard let source = cgImage(of: image) else { return nil }
        let result = await Task.detached(priority: .utility) { lighten(source) }.value
        guard let result else {
            lock.lock()
            unchanged.insert(url)
            lock.unlock()
            return nil
        }
        let lightened = makeImage(result, like: image)
        cache.setObject(lightened, forKey: url as NSURL)
        return lightened
    }

    private static func lighten(_ source: CGImage) -> CGImage? {
        // Logos are drawn a few hundred points wide; more pixels add nothing.
        let scale = min(1, 1200 / Double(max(source.width, 1)))
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: space, bitmapInfo: info
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var opaque = 0, clear = 0, darkInk = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            if alpha < 0.1 { clear += 1; continue }
            guard alpha > 0.5 else { continue }
            opaque += 1
            let (value, saturation) = valueAndSaturation(pixels, index, alpha)
            if value < 0.3, saturation < 0.2 { darkInk += 1 }
        }
        let total = width * height
        guard opaque > 0,
              Double(clear) / Double(total) > 0.05,
              Double(darkInk) / Double(opaque) > 0.1 else { return nil }

        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alphaByte = pixels[index + 3]
            guard alphaByte > 0 else { continue }
            let alpha = Double(alphaByte) / 255
            let (value, saturation) = valueAndSaturation(pixels, index, alpha)
            // Grey ink only, fading out as the color gets stronger; dark
            // greys flip to light (0.5 stays 0.5, so the change is smooth).
            let weight = min(1, max(0, (0.25 - saturation) / 0.1))
            guard weight > 0, value < 0.5 else { continue }
            let lift = (1 - 2 * value) * weight
            for channel in 0..<3 {
                let c = Double(pixels[index + channel]) / 255 / alpha
                let lifted = min(1, c + lift)
                pixels[index + channel] = UInt8((lifted * alpha * 255).rounded())
            }
        }

        return pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: space, bitmapInfo: info
            )?.makeImage()
        }
    }

    /// Brightness (largest channel) and saturation of a premultiplied pixel.
    private static func valueAndSaturation(_ pixels: [UInt8], _ index: Int, _ alpha: Double) -> (Double, Double) {
        let r = Double(pixels[index]) / 255 / alpha
        let g = Double(pixels[index + 1]) / 255 / alpha
        let b = Double(pixels[index + 2]) / 255 / alpha
        let high = max(r, g, b), low = min(r, g, b)
        return (high, high - low)
    }

    private static func cgImage(of image: UIImage) -> CGImage? {
        #if os(macOS)
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        image.cgImage
        #endif
    }

    private static func makeImage(_ cgImage: CGImage, like original: UIImage) -> UIImage {
        #if os(macOS)
        NSImage(cgImage: cgImage, size: original.size)
        #else
        UIImage(cgImage: cgImage, scale: original.scale, orientation: original.imageOrientation)
        #endif
    }
}

struct TVCollectionFolderCard: View {
    let folder: TVCollectionFolderItem
    var shouldRequestInitialFocus: Bool = false
    var onInitialFocusRequested: (() -> Void)? = nil
    /// Home's focused card key as a plain value — see PosterCard for why the
    /// focus binding alone cannot drive a re-render.
    var macFocusedCardKey: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var externalFocusValue: String? = nil
    var onFocus: (() -> Void)? = nil
    var layoutMode: String = "Modern"
    var showPosterLabels: Bool = false
    var smoothFocusAnimations: Bool = true
    var focusHighlighterEnabled: Bool = false
    var retainFocusAppearance: Bool = false
    var allowsFocus = true
    let onSelect: () -> Void

    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw

    private var showFocus: Bool {
        #if os(macOS)
        // Home drives focus by hand on the Mac; the card's own `@FocusState`
        // never follows it, so the focus art and outline read the shared key.
        if let macFocusedCardKey, macFocusedCardKey == (externalFocusValue ?? folder.id) { return true }
        #endif
        return isFocused || retainFocusAppearance
    }

    private var cardWidth: CGFloat {
        TVCollectionFolderCardLayout.cardWidth(shape: folder.tileShape, layoutMode: layoutMode)
    }

    private var cardHeight: CGFloat {
        TVCollectionFolderCardLayout.cardHeight(layoutMode: layoutMode)
    }

    private var layoutWidth: CGFloat { cardWidth }

    private var totalCardHeight: CGFloat {
        cardHeight + (showPosterLabels && !folder.hideTitle ? 48 : 0)
    }

    private var displayTitle: String {
        let t = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Folder" : t
    }

    private var subtitle: String {
        let count = folder.sources.count
        return count == 1 ? "1 catalog" : "\(count) catalogs"
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    private var coverImageURL: URL? {
        guard let raw = folder.coverImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private var usesEmojiCover: Bool {
        coverImageURL == nil && folder.coverEmoji != nil
    }

    private var lightensDarkLogoInk: Bool { usesLogoCoverPresentation }

    private var usesLogoCoverPresentation: Bool {
        let style = folder.presentationStyle?.uppercased()
        return style == "STREAMING_SERVICE"
            || style == "STUDIO_FRANCHISE"
            || style == "BRAND_COLLECTION"
    }

    private var emojiText: String? {
        let t = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    private var emojiFontSize: CGFloat {
        min(cardWidth, cardHeight) * 0.28
    }

    private var focusedBorderColor: Color {
        guard showFocus else { return .clear }
        return AppFocusOutline.color
    }

    private var focusedBorderWidth: CGFloat {
        showFocus ? (focusHighlighterEnabled ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width) : 0
    }

    private var shadowOpacity: Double { showFocus ? 0.5 : 0.2 }
    private var shadowRadius: CGFloat { showFocus ? 16 : 6 }

    private var focusGifURLString: String? {
        folder.activeFocusGifURLString
    }

    var body: some View {
        Button(action: onSelect) {
            cardContent
        }
        .buttonStyle(PosterCardButtonStyle())
        .disabled(!allowsFocus)
        .nuvioFocusable()
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? folder.id))
        .focusEffectDisabledIfAvailable()
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus?() }
        }
        .onAppear {
            guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
            didRequestInitialFocus = true
            onInitialFocusRequested?()
            DispatchQueue.main.async {
                isFocused = true
            }
        }
        .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        .zIndex(showFocus ? 1 : 0)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            artTile

            if showPosterLabels && !folder.hideTitle {
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayTitle)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white.opacity(0.86))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
                .frame(width: cardWidth, alignment: .leading)
                .animation(nil, value: showFocus)
            }
        }
        .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private var artTile: some View {
        if let url = coverImageURL {
            imageCover(url: url)
        } else if usesEmojiCover {
            emojiGlassCover
        } else {
            emptyCover
        }
    }

    @ViewBuilder
    private var focusGifOverlay: some View {
        if let gifURL = focusGifURLString {
            AnimatedRemoteGIFView(urlString: gifURL, isActive: showFocus)
                .frame(width: cardWidth, height: cardHeight)
                .clipped()
                .opacity(1)
                .allowsHitTesting(false)
        }
    }

    private func imageCover(url: URL) -> some View {
        ZStack {
            if usesLogoCoverPresentation {
                Color.clear
                    .frame(width: cardWidth, height: cardHeight)
                    .modifier(
                        LiquidGlassSurface(
                            cornerRadius: cardCornerRadius,
                            prominent: showFocus
                        )
                    )
            }
            CachedFolderCover(url: url, lightensDarkInk: lightensDarkLogoInk) { image in
                if usesLogoCoverPresentation {
                    image
                        .resizable()
                        .scaledToFit()
                        .padding(.horizontal, cardWidth * 0.10)
                        .padding(.vertical, cardHeight * 0.10)
                } else {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            } placeholder: {
                emptyCoverFill
            }
            focusGifOverlay
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipped()
        .clipShape(cardShape)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    private var emojiGlassCover: some View {
        ZStack {
            ZStack {
                coverGlyph
            }
            .frame(width: cardWidth, height: cardHeight)
            .modifier(LiquidGlassSurface(cornerRadius: cardCornerRadius, prominent: showFocus))

            focusGifOverlay
                .clipShape(cardShape)
        }
        .frame(width: cardWidth, height: cardHeight)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    private var emptyCover: some View {
        ZStack {
            emptyCoverFill
            coverGlyph
            focusGifOverlay
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(cardShape)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    private var emptyCoverFill: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
    }

    @ViewBuilder
    private var coverGlyph: some View {
        if let emojiText {
            Text(emojiText)
                .font(.system(size: emojiFontSize))
        } else {
            Image(systemName: "folder")
                .font(.system(size: 40))
                .foregroundColor(.white.opacity(0.25))
        }
    }
}

#if os(macOS)
/// Sideways scrolling for a Home row on the Mac.
///
/// The rows are not scroll views: each slides its cards by an index the
/// arrow keys move, so a trackpad swipe or Shift+wheel had nothing to scroll.
/// While the pointer is over the row, a mostly-horizontal scroll steps that
/// index, and is consumed so the page does not also drift. Vertical scrolling
/// is left alone for the page.
struct MacRowSwipe: ViewModifier {
    /// Names the strip in the log.
    var label: String = "row"
    /// A carousel: one slide per swipe. A trackpad swipe arrives as dozens of
    /// events, then momentum, and stepping on every 70pt of them flew through
    /// thirteen slides in one go.
    var onePerSwipe: Bool = false
    let onStep: (Int) -> Void
    /// False while the strip's screen is covered (Home under Details or the
    /// player), so the screen on top gets the swipe.
    @Environment(\.macRowSwipeEnabled) private var isEnabled
    @State private var monitor: Any?
    @State private var accumulated: CGFloat = 0
    @State private var steppedThisSwipe = false
    @State private var lastWheelStep = Date.distantPast
    @State private var lastPreciseEvent = Date.distantPast
    /// Trackpad travel, in points, per card.
    private static let pointsPerCard: CGFloat = 70
    /// Trackpad travel before a carousel turns its one slide.
    private static let pointsPerSlide: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .onHover { inside in inside && isEnabled ? install() : remove() }
            .onChange(of: isEnabled) { _, enabled in if !enabled { remove() } }
            .onDisappear { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        MacDiagnostics.log("swipe.hover \(label)")
        accumulated = 0
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let dx = event.scrollingDeltaX
            guard abs(dx) > abs(event.scrollingDeltaY) else { return event }
            if event.hasPreciseScrollingDeltas {
                // A new swipe: the gesture's own start, or, for a device that
                // reports no phases, a pause since the last event.
                if event.phase == .began || Date().timeIntervalSince(lastPreciseEvent) > 0.5 {
                    accumulated = 0
                    steppedThisSwipe = false
                }
                lastPreciseEvent = Date()
                if onePerSwipe {
                    // Momentum after the fingers lift is the same swipe.
                    guard event.momentumPhase.isEmpty, !steppedThisSwipe else { return nil }
                    accumulated += dx
                    if abs(accumulated) >= Self.pointsPerSlide {
                        step(accumulated > 0 ? -1 : 1)
                        steppedThisSwipe = true
                    }
                    return nil
                }
                // Content follows the fingers: a swipe left (negative) shows
                // the cards to the right.
                accumulated += dx
                while abs(accumulated) >= Self.pointsPerCard {
                    let sign: CGFloat = accumulated > 0 ? 1 : -1
                    step(accumulated > 0 ? -1 : 1)
                    accumulated -= sign * Self.pointsPerCard
                }
            } else if dx != 0 {
                // A wheel turn: one card per notch, but a carousel takes a
                // breath between slides however fast the wheel spins.
                if onePerSwipe {
                    guard Date().timeIntervalSince(lastWheelStep) > 0.35 else { return nil }
                    lastWheelStep = Date()
                }
                step(dx > 0 ? -1 : 1)
            }
            return nil
        }
    }

    private func step(_ delta: Int) {
        MacDiagnostics.log("swipe.step \(label) \(delta)")
        onStep(delta)
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct MacRowSwipeEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether `MacRowSwipe` strips below may take sideways scrolling.
    var macRowSwipeEnabled: Bool {
        get { self[MacRowSwipeEnabledKey.self] }
        set { self[MacRowSwipeEnabledKey.self] = newValue }
    }
}
#endif
