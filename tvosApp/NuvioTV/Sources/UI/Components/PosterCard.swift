//
//  PosterCard.swift
//  NuvioTV
//
//  Reusable poster card component for iOS/tvOS
//

import CryptoKit
import ImageIO
import SwiftUI
#if os(tvOS) || os(iOS) || os(macOS)
import AVFoundation
import AVKit
import CoreMedia
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Card corner radius options available in Settings (matching Android TV & Apple TV styling)
enum CardCornerRadiusOption: String, CaseIterable, Identifiable {
    case sharp = "Sharp (0pt)"
    case subtle = "Subtle (8pt)"
    case classic = "Classic (16pt)"
    case rounded = "Rounded (22pt)"
    case pill = "Pill (28pt)"

    var id: String { rawValue }

    var radius: CGFloat {
        switch self {
        case .sharp: return 0
        case .subtle: return 8
        case .classic: return 16
        case .rounded: return 22
        case .pill: return 28
        }
    }

    var scale: CGFloat {
        radius / 16.0
    }

    static func from(rawValue: String?) -> CardCornerRadiusOption {
        guard let rawValue, !rawValue.isEmpty else { return .classic }
        if let match = CardCornerRadiusOption(rawValue: rawValue) {
            return match
        }
        let lower = rawValue.lowercased()
        if lower.contains("sharp") || rawValue == "0" { return .sharp }
        if lower.contains("subtle") || rawValue == "8" { return .subtle }
        if lower.contains("classic") || lower.contains("standard") || rawValue == "16" { return .classic }
        if lower.contains("rounded") || rawValue == "22" { return .rounded }
        if lower.contains("pill") || rawValue == "28" { return .pill }
        return .classic
    }
}

/// Card size options available in Settings (matching Android TV width & size presets)
enum CardSizeOption: String, CaseIterable, Identifiable {
    case compact = "Compact"
    case dense = "Dense"
    case standard = "Standard"
    case balanced = "Balanced"
    case comfort = "Comfort"
    case large = "Large"

    var id: String { rawValue }

    /// Width scaling multiplier (1.0 = standard 210pt on tvOS modern layout)
    var scale: CGFloat {
        switch self {
        case .compact: return 0.85
        case .dense: return 0.92
        case .standard: return 1.00
        case .balanced: return 1.06
        case .comfort: return 1.12
        case .large: return 1.18
        }
    }

    static func from(rawValue: String?) -> CardSizeOption {
        guard let rawValue, !rawValue.isEmpty else { return .standard }
        if let match = CardSizeOption(rawValue: rawValue) {
            return match
        }
        let lower = rawValue.lowercased()
        if lower.contains("compact") { return .compact }
        if lower.contains("dense") { return .dense }
        if lower.contains("standard") { return .standard }
        if lower.contains("balanced") { return .balanced }
        if lower.contains("comfort") { return .comfort }
        if lower.contains("large") { return .large }
        return .standard
    }
}

/// Global card styling resolver
enum AppCardStyle {
    static let defaultCornerRadiusRaw = CardCornerRadiusOption.classic.rawValue
    static let defaultCardSizeRaw = CardSizeOption.standard.rawValue

    static func cornerRadius(for rawValue: String?, fallback: CGFloat = 16) -> CGFloat {
        guard let rawValue, !rawValue.isEmpty else { return fallback }
        return CardCornerRadiusOption.from(rawValue: rawValue).radius
    }

    static func cornerRadiusScale(for rawValue: String?) -> CGFloat {
        CardCornerRadiusOption.from(rawValue: rawValue).scale
    }

    static func cardSizeScale(for rawValue: String?) -> CGFloat {
        CardSizeOption.from(rawValue: rawValue).scale
    }

    static func posterWidth(base: CGFloat = 210, for sizeRawValue: String?) -> CGFloat {
        round(base * cardSizeScale(for: sizeRawValue))
    }

    static func posterHeight(base: CGFloat = 315, for sizeRawValue: String?) -> CGFloat {
        round(base * cardSizeScale(for: sizeRawValue))
    }

    static func episodeCornerRadius(for rawValue: String?) -> CGFloat {
        let opt = CardCornerRadiusOption.from(rawValue: rawValue)
        switch opt {
        case .sharp: return 0
        case .subtle: return 12
        case .classic: return 24
        case .rounded: return 30
        case .pill: return 38
        }
    }

    static func badgeCornerRadius(for rawValue: String?, base: CGFloat = 10) -> CGFloat {
        let opt = CardCornerRadiusOption.from(rawValue: rawValue)
        switch opt {
        case .sharp: return 0
        case .subtle: return max(4, base * 0.6)
        case .classic: return base
        case .rounded: return base * 1.3
        case .pill: return base * 1.8
        }
    }
}

/// Poster card component with focus animation (tvOS) and tap handling (iOS)
struct PosterCard: View {
    let meta: NuvioMeta
    var isLandscape: Bool = false
    /// Renders the whole card as a 16:9 tile rather than a 2:3 poster.
    ///
    /// Distinct from `isLandscape`, which is the focus-expand effect: that draws
    /// oversized art overflowing a portrait layout frame for one focused card.
    /// This changes the card's actual size, so a full row can be landscape —
    /// needed for sport and live TV, whose artwork is channel bugs and fixture
    /// cards that a portrait crop destroys.
    var landscapeTile: Bool = false
    var continueProgress: Double? = nil
    var continueRemainingText: String? = nil
    var continueEpisodeText: String? = nil
    var continueEpisodeTitleText: String? = nil
    /// The episode still is more useful than the series backdrop for an up-next
    /// card: it matches the episode title and the Android Continue Watching row.
    var continueEpisodeArtworkURL: String? = nil
    /// Fresh next-episode suggestion: the badge reads "Next Up" (or "New Episode"
    /// for a genuinely fresh drop) and the progress bar is hidden, since there's
    /// no real playback position yet.
    var continueIsUpNext: Bool = false
    var continueUpNextBadgeText: String? = nil
    /// On the day, the badge counts down to this air time or kick-off.
    var continueBadgeCountdown: BadgeCountdown? = nil
    var showsWatchedBadge: Bool = true
    var shouldRequestInitialFocus: Bool = false
    var onInitialFocusRequested: (() -> Void)? = nil
    var onFocus: ((NuvioMeta) -> Void)? = nil
    var onBlur: ((NuvioMeta) -> Void)? = nil
    /// Mirror of the owning screen's focused card key, as a plain value.
    ///
    /// `.focused(binding, equals:)` is not a render dependency, so a card never
    /// re-evaluates when the shared key moves — it never looks focused and never
    /// reports focus. A stored property does cause the re-render.
    var macFocusedCardKey: String? = nil
    /// Optional shared focus state so a parent can drive `.defaultFocus`
    /// restoration — e.g. returning to the exact card after the menu. Keyed by
    /// `externalFocusValue` (must be unique per card instance, since the same
    /// meta.id can appear in more than one row), falling back to meta.id.
    var externalFocus: FocusState<String?>.Binding? = nil
    var externalFocusValue: String? = nil
    /// Fired when the card is held (Siri Remote select press-and-hold), to raise
    /// the quick-actions menu. Nil disables the long-press.
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    var onOpenDetails: (() -> Void)? = nil
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onMarkWatched: (() -> Void)? = nil
    var onNotInterested: (() -> Void)? = nil
    var layoutMode: String = "Modern"
    var showPosterLabels: Bool = false
    var smoothFocusAnimations: Bool = true
    var focusHighlighterEnabled: Bool = false
    /// Keeps the last-selected card visually outlined while an overlay owns
    /// tvOS focus. The parent supplies this for exactly one saved card.
    var retainFocusAppearance: Bool = false
    /// Lets Home retain off-window artwork without leaving every card in the
    /// tvOS focus graph.
    var allowsFocus: Bool = true
    var isWatched: Bool? = nil
    let onClick: () -> Void

    private let landscapeTransitionDuration: TimeInterval = 0.3

    #if os(tvOS) || os(iOS) || os(macOS)
    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false
    @State private var landscapeArtworkPrepared = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    /// Rapid navigation should not start a separate backdrop/episode-art decode
    /// for every card passed over. Arm that preload only after focus has settled,
    /// matching Home's hero debounce.
    @State private var landscapePreloadArmed = false
    #else
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    #endif

    var body: some View {
        #if os(tvOS) || os(iOS) || os(macOS)
        Button {
            #if os(macOS)
            // A click on macOS activates the card but does not focus it, so
            // arrowing on from where you clicked was impossible. Take focus
            // first, then act.
            externalFocus?.wrappedValue = externalFocusValue ?? meta.id
            #endif
            onClick()
        } label: {
            posterContent
        }
        .buttonStyle(PosterCardButtonStyle())
        .disabled(!allowsFocus)
        .nuvioFocusable()
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? meta.id))
        .nuvioFocusEffectDisabledIfAvailable()
        #if os(macOS)
        .onChange(of: isMacExternallyFocused) { _, focused in
            if focused {
                onFocus?(meta)
            } else {
                onBlur?(meta)
            }
        }
        #endif
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: onOpenDetails ?? onClick,
            continueProgress: continueProgress,
            continueIsUpNext: continueIsUpNext,
            onPlayManually: onPlayManually,
            onStartFromBeginning: onStartFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onMarkWatched: onMarkWatched,
            onNotInterested: onNotInterested,
            macIsFocused: macCaretIsOnCard
        )
            .onChange(of: isFocused) { _, focused in
                if focused {
                    onFocus?(meta)
                } else {
                    landscapePreloadArmed = false
                    onBlur?(meta)
                }
            }
            .task(id: isFocused) {
                guard isFocused else { return }
                do {
                    try await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, isFocused else { return }
                landscapePreloadArmed = true
                TVHomeDebugTrace.log(
                    "card.preload.arm meta=\(meta.id) landscapeURL=\(landscapeArtworkURL != nil) "
                        + "episodeArt=\(continueEpisodeArtworkURL != nil)"
                )
            }
            .onAppear {
                // A match on screen is drawn ahead of the rest of the queue.
                FixtureArtwork.prioritise(meta)
                guard shouldRequestInitialFocus, !didRequestInitialFocus else {
                    return
                }

                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
            // The row cell takes the full (landscape) width so neighbouring
            // cards are pushed aside rather than overlapped, while the focusable
            // surface stays portrait-width — keeping up/down navigation aligned.
            .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
            // Critically damped — no overshoot when expanding to landscape on Home.
            .animation(
                effectiveSmoothFocus
                    ? .spring(response: landscapeTransitionDuration, dampingFraction: 1.0)
                    : nil,
                value: effectiveLandscape
            )
        #else
        Button(action: onClick) {
            posterContent
        }
        .buttonStyle(PosterCardButtonStyle())
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: onOpenDetails ?? onClick,
            continueProgress: continueProgress,
            continueIsUpNext: continueIsUpNext,
            onPlayManually: onPlayManually,
            onStartFromBeginning: onStartFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onMarkWatched: onMarkWatched,
            onNotInterested: onNotInterested
        )
        .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        #endif
    }

    private var posterContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            CachedPosterArtwork(
                urlString: imageUrl,
                preloadURLString: landscapePreloadURL,
                width: cardWidth,
                height: cardHeight,
                maximumWidth: artworkDecodeWidth,
                preloadMaximumWidth: landscapeArtworkDecodeWidth,
                minimumSwapDelay: 0,
                onPreloadFinished: {
                    // Was tvOS-only, with nothing saying why. `effectiveLandscape`
                    // returns this flag, so on macOS it could never be true and
                    // the focused poster never expanded — however correctly the
                    // rest of the chain behaved above it.
                    landscapeArtworkPrepared = true
                }
            ) {
                placeholderView
            }
            .frame(width: cardWidth, height: cardHeight)
            // No trailer of its own: Home plays the focused title's trailer
            // behind the page, and a second copy inside the card played the
            // same film twice at once on tvOS. macOS never had one.
            .overlay(alignment: .bottomLeading) {
                if effectiveLandscape {
                    landscapeOverlay
                }
            }
            .overlay(alignment: .bottomLeading) {
                continueProgressOverlay
            }
            .overlay(alignment: effectiveLandscape ? .topTrailing : .top) {
                continueBadge
            }
            .overlay(alignment: .topTrailing) {
                if showsWatchedBadge {
                    if let isWatched {
                        if isWatched {
                            WatchedCheckmarkIcon()
                        }
                    } else {
                        WatchedCheckmarkBadge(meta: meta)
                    }
                }
            }
            // Mask the complete card interior after composing both the trailer
            // and landscape artwork overlays. The focus border remains outside
            // this mask so its stroke stays crisp.
            .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
            .modifier(
                LiquidGlassCardModifier(
                    cornerRadius: cardCornerRadius,
                    isFocused: showsFocusedAppearance,
                    isEnabled: liquidGlassCards
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                    .stroke(focusedBorderColor, lineWidth: focusedBorderWidth)
            )
            .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)

            if showsPosterTitle {
                Text(meta.name)
                    .font(.system(size: effectiveHomeLayout == "Compact" ? 18 : 20, weight: showsFocusedAppearance ? .semibold : .medium))
                    .foregroundColor(titleColor)
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: .leading)
            }
        }
        .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
    }

    // MARK: - Helper Views

    private var placeholderView: some View {
        ArtworkPlaceholder(
            hasArtworkURL: imageUrl?.isEmpty == false,
            cornerRadius: cardCornerRadius
        )
    }

    @ViewBuilder
    private var landscapeOverlay: some View {
        ZStack(alignment: .bottomLeading) {
            if liquidGlassCards {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black.opacity(0.38), location: 0.35),
                        .init(color: .black.opacity(0.85), location: 0.85),
                        .init(color: .black.opacity(0.95), location: 1.0)
                    ],
                    startPoint: .center,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.78)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }

            if continueEpisodeText != nil {
                continueLandscapeSummary
            } else if let logoURL = landscapeLogoURL {
                AsyncImage(url: FixtureArtwork.displayURL(logoURL)) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                    } else {
                        fallbackTitle
                    }
                }
                .frame(width: landscapeLogoWidth, height: landscapeLogoHeight, alignment: .leading)
                .padding(22)
            } else {
                fallbackTitle
                    .frame(maxWidth: cardWidth * 0.62, alignment: .leading)
                    .padding(22)
            }
        }
    }

    private var continueLandscapeSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let continueEpisodeText {
                Text(continueEpisodeText)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }

            Text(meta.name)
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if let continueEpisodeTitleText, !continueEpisodeTitleText.isEmpty {
                Text(continueEpisodeTitleText)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundColor(.white.opacity(0.66))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
        .frame(maxWidth: cardWidth * 0.70, alignment: .leading)
        .padding(EdgeInsets(top: 22, leading: 22, bottom: 54, trailing: 22))
    }

    private var fallbackTitle: some View {
        Text(meta.name)
            .font(.custom("Inter-Bold", size: 34))
            .foregroundColor(.white)
            .lineLimit(2)
    }

    /// Source title logo trimmed of surrounding whitespace, or nil when blank
    /// or not a valid URL — in which case `landscapeOverlay` shows the title
    /// text fallback.
    private var landscapeLogoURL: URL? {
        guard let raw = meta.logoUrl?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    @ViewBuilder
    private var continueBadge: some View {
        if let continueBadgeDisplayText {
            let badgeRadius = AppCardStyle.badgeCornerRadius(for: cardCornerRadiusSetting, base: 10)
            HStack(spacing: 8) {
                // A match under way.
                if continueIsUpNext, continueBadgeDisplayText.uppercased() == "LIVE" {
                    LivePulseDot(size: 12)
                }
                CountdownBadgeText(
                    countdown: continueIsUpNext ? continueBadgeCountdown : nil,
                    text: continueBadgeDisplayText
                )
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
            }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    if liquidGlassCards {
                        RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                            .fill(continueBadgeFill.opacity(0.75))
                            .modifier(
                                LiquidGlassBadgeModifier(
                                    cornerRadius: badgeRadius,
                                    isFocused: showsFocusedAppearance
                                )
                            )
                    } else {
                        RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                            .fill(continueBadgeFill)
                    }
                }
                .padding(.top, 16)
                .padding(.bottom, 16)
                .padding(.horizontal, effectiveLandscape ? 16 : 8)
        }
    }

    private var continueBadgeFill: Color {
        guard continueIsUpNext else { return Color.black.opacity(0.72) }
        let badge = (continueUpNextBadgeText ?? "Next Up").uppercased()
        if badge == "NEW SEASON" {
            return Color(red: 0xB4 / 255, green: 0x53 / 255, blue: 0x09 / 255)
        } else if badge == "NEW EPISODE" {
            return Color(red: 0x1D / 255, green: 0x4E / 255, blue: 0xD8 / 255)
        } else if badge == "AIRING TODAY" {
            return Color(red: 0x05 / 255, green: 0x96 / 255, blue: 0x69 / 255)
        } else if badge.hasPrefix("AIRS IN") || badge == "COMING SOON" {
            return Color(red: 0x47 / 255, green: 0x55 / 255, blue: 0x69 / 255)
        } else {
            return Color.black.opacity(0.72)
        }
    }

    private var continueBadgeDisplayText: String? {
        if continueIsUpNext { return continueUpNextBadgeText ?? "Next Up" }
        guard let continueRemainingText else { return nil }
        if let continueEpisodeText {
            return "\(continueEpisodeText) • \(continueRemainingText)"
        }
        return continueRemainingText
    }

    @ViewBuilder
    private var continueProgressOverlay: some View {
        if let continueProgress, !continueIsUpNext {
            let progress = CGFloat(min(max(continueProgress, 0), 1))
            let width = max(0, cardWidth - 44)

            VStack {
                Spacer(minLength: 0)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.38))
                        .frame(width: width, height: 8)

                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(8, width * progress), height: 8)
                }
                .padding(.leading, 22)
                .padding(.bottom, 16)
            }
            .frame(width: cardWidth, height: cardHeight, alignment: .bottomLeading)
        }
    }

    // MARK: - Computed Properties

    #if os(tvOS) || os(iOS) || os(macOS)
    private var effectiveHomeLayout: String {
        layoutMode
    }

    private var effectivePosterLabels: Bool {
        showPosterLabels
    }

    private var effectiveSmoothFocus: Bool {
        smoothFocusAnimations
    }

    private var effectiveFocusHighlighter: Bool {
        focusHighlighterEnabled
    }

    private var effectiveLandscape: Bool {
        // The expand effect never applies to a tile that is already landscape.
        guard !landscapeTile else { return false }
        // No real backdrop means nothing to expand *into*: stay a poster rather
        // than stretching one. Previously a nil URL still expanded, which is how
        // the poster-zoom appeared.
        guard isLandscape, landscapeArtworkURL != nil else { return false }
        return landscapeArtworkPrepared
    }

    /// 16:9 tile width for a landscape row.
    ///
    /// Sized so the tile is exactly as tall as a portrait poster (560 * 9/16 =
    /// 315; compact 453 * 9/16 = 255). That keeps every Home row the same
    /// height whatever tile shape it uses, and matches what collection folder
    /// rows already do for landscape cards. `TVCatalogRow.stripHeight` assumes
    /// the portrait height unconditionally, so a shorter tile made the row
    /// reserve space it never filled.
    static let landscapeTileWidth: CGFloat = 560
    static let landscapeTileCompactWidth: CGFloat = 453

    private var landscapeTileWidth: CGFloat {
        effectiveHomeLayout == "Compact"
            ? Self.landscapeTileCompactWidth
            : Self.landscapeTileWidth
    }

    private var cardWidth: CGFloat {
        if landscapeTile { return landscapeTileWidth }
        if effectiveLandscape {
            return 560
        }
        return effectiveHomeLayout == "Compact" ? 170 : 210
    }

    /// Width the card occupies in the row layout — and therefore its focus
    /// frame. Always the portrait width, even while the landscape art is shown,
    /// so a focused landscape card does NOT widen its focus region and bump
    /// vertical navigation onto the neighbouring column. The 560pt landscape art
    /// overflows this frame to the right and is drawn above siblings (zIndex).
    private var layoutWidth: CGFloat {
        // A landscape tile occupies its real width: unlike the expand effect it
        // does not overflow, so the focus frame must match what is drawn.
        if landscapeTile { return landscapeTileWidth }
        return effectiveHomeLayout == "Compact" ? 170 : 210
    }

    private var cardHeight: CGFloat {
        if landscapeTile { return (landscapeTileWidth * 9 / 16).rounded() }
        return effectiveLandscape ? 315 : (effectiveHomeLayout == "Compact" ? 255 : 315)
    }

    private var totalCardHeight: CGFloat {
        cardHeight + (showsPosterTitle ? 36 : 0)
    }

    private var landscapeLogoWidth: CGFloat {
        275
    }

    private var landscapeLogoHeight: CGFloat {
        84
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    /// Genuine 16:9 artwork for the focus expansion — never the poster.
    ///
    /// Falling back to `posterUrl` here meant a card with no backdrop still
    /// expanded to the 560pt landscape frame and stretched its portrait poster
    /// into it, which looks like a crude zoom. Catalogs that ship posters but no
    /// backdrop (Rotten Tomatoes, the streaming-service catalogs) hit this on
    /// every card, and so did any card focused before Cinemeta enrichment had
    /// supplied a backdrop. Returning nil instead lets `effectiveLandscape`
    /// decline to expand at all, so the card simply stays a poster.
    private var landscapeArtworkURL: String? {
        if continueEpisodeText != nil,
           let continueEpisodeArtworkURL, !continueEpisodeArtworkURL.isEmpty {
            return continueEpisodeArtworkURL
        }
        guard let background = meta.backgroundUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !background.isEmpty else {
            return nil
        }
        return background
    }

    private var imageUrl: String? {
        // A landscape *tile* row is always 16:9, so a poster fallback there is
        // better than an empty tile — unlike the focus expansion above.
        if landscapeTile { return meta.backgroundUrl ?? meta.posterUrl }
        return effectiveLandscape ? landscapeArtworkURL : meta.posterUrl
    }

    private var landscapePreloadURL: String? {
        landscapePreloadArmed || isLandscape ? landscapeArtworkURL : nil
    }

    private var artworkDecodeWidth: CGFloat {
        effectiveLandscape ? 560 : cardWidth
    }

    private var landscapeArtworkDecodeWidth: CGFloat {
        560
    }

    private var focusedBorderColor: Color {
        guard showsFocusedAppearance else { return .clear }
        return AppFocusOutline.color
    }

    private var focusedBorderWidth: CGFloat {
        showsFocusedAppearance ? (effectiveFocusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width) : 0
    }

    private var shadowOpacity: Double {
        showsFocusedAppearance ? 0.24 : 0.12
    }

    private var shadowRadius: CGFloat {
        showsFocusedAppearance ? 10 : 4
    }

    private var titleColor: Color {
        showsFocusedAppearance ? .white : .white.opacity(0.55)
    }

    private var showsFocusedAppearance: Bool {
        #if os(macOS)
        return isMacExternallyFocused || isFocused || retainFocusAppearance
        #else
        return isFocused || retainFocusAppearance
        #endif
    }

    #if os(macOS)
    /// True when Home's shared focus key points at this card. The card's own
    /// `@FocusState` does not follow a write to the shared key, so this is what
    /// the appearance and the focus callbacks have to read from.
    private var isMacExternallyFocused: Bool {
        guard let macFocusedCardKey else { return false }
        return macFocusedCardKey == (externalFocusValue ?? meta.id)
    }
    #endif

    /// The Mac's caret is on this card (its ⌥↩ menu); false elsewhere.
    private var macCaretIsOnCard: Bool {
        #if os(macOS)
        return isMacExternallyFocused
        #else
        return false
        #endif
    }

    private var showsPosterTitle: Bool {
        effectivePosterLabels
    }

    private var isContinueOrUpcomingCard: Bool {
        continueProgress != nil || continueIsUpNext || continueRemainingText != nil || continueEpisodeText != nil || continueUpNextBadgeText != nil
    }

    #else
    private var cardWidth: CGFloat {
        150
    }

    private var layoutWidth: CGFloat {
        150
    }

    private var cardHeight: CGFloat {
        225
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 8)
    }

    private var landscapeLogoWidth: CGFloat {
        0
    }

    private var landscapeLogoHeight: CGFloat {
        0
    }

    private var imageUrl: String? {
        meta.posterUrl
    }

    private var landscapePreloadURL: String? {
        nil
    }

    private var artworkDecodeWidth: CGFloat {
        cardWidth
    }

    private var landscapeArtworkDecodeWidth: CGFloat {
        cardWidth
    }

    private var effectiveLandscape: Bool {
        false
    }

    private var focusedBorderColor: Color {
        .clear
    }

    private var focusedBorderWidth: CGFloat {
        0
    }

    private var shadowOpacity: Double {
        0.2
    }

    private var shadowRadius: CGFloat {
        4
    }

    private var titleColor: Color {
        .primary
    }

    private var totalCardHeight: CGFloat {
        cardHeight
    }

    private var showsPosterTitle: Bool {
        false
    }
    #endif
}

// Home's vertical offset animates at the parent level. Without an equality
// boundary, every parent focus update rebuilds the full poster subtree for
// every mounted row, even though almost every card is unchanged. Keep dynamic
// focus bindings inside the retained subtree while invalidating it only when a
// value that affects the card's rendering or focus eligibility changes.
extension PosterCard: Equatable {
    static func == (lhs: PosterCard, rhs: PosterCard) -> Bool {
        #if os(macOS)
        // Focus moves by writing a shared key. Without comparing that here the
        // card is judged unchanged and never redraws as focused — the hero
        // followed focus while the tile highlight stayed put. Comparing the
        // derived flag rather than the key keeps the boundary useful: only the
        // two cards actually swapping focus differ.
        if lhs.isMacExternallyFocused != rhs.isMacExternallyFocused { return false }
        #endif
        return lhs.meta.id == rhs.meta.id
            && lhs.meta.name == rhs.meta.name
            && lhs.meta.posterUrl == rhs.meta.posterUrl
            && lhs.meta.backgroundUrl == rhs.meta.backgroundUrl
            && lhs.meta.logoUrl == rhs.meta.logoUrl
            && lhs.meta.imdbId == rhs.meta.imdbId
            && lhs.meta.tmdbId == rhs.meta.tmdbId
            && lhs.meta.type == rhs.meta.type
            && lhs.meta.trailerYtIds == rhs.meta.trailerYtIds
            && lhs.isLandscape == rhs.isLandscape
            && lhs.landscapeTile == rhs.landscapeTile
            && lhs.continueProgress == rhs.continueProgress
            && lhs.continueRemainingText == rhs.continueRemainingText
            && lhs.continueEpisodeText == rhs.continueEpisodeText
            && lhs.continueEpisodeTitleText == rhs.continueEpisodeTitleText
            && lhs.continueEpisodeArtworkURL == rhs.continueEpisodeArtworkURL
            && lhs.continueIsUpNext == rhs.continueIsUpNext
            && lhs.continueUpNextBadgeText == rhs.continueUpNextBadgeText
            && lhs.continueBadgeCountdown == rhs.continueBadgeCountdown
            && lhs.showsWatchedBadge == rhs.showsWatchedBadge
            && lhs.shouldRequestInitialFocus == rhs.shouldRequestInitialFocus
            && lhs.externalFocusValue == rhs.externalFocusValue
            && (lhs.onLongPress != nil) == (rhs.onLongPress != nil)
            && (lhs.onOpenDetails != nil) == (rhs.onOpenDetails != nil)
            && (lhs.onPlayManually != nil) == (rhs.onPlayManually != nil)
            && (lhs.onStartFromBeginning != nil) == (rhs.onStartFromBeginning != nil)
            && (lhs.onRemoveFromContinueWatching != nil) == (rhs.onRemoveFromContinueWatching != nil)
            && (lhs.onMarkWatched != nil) == (rhs.onMarkWatched != nil)
            && (lhs.onNotInterested != nil) == (rhs.onNotInterested != nil)
            && lhs.layoutMode == rhs.layoutMode
            && lhs.showPosterLabels == rhs.showPosterLabels
            && lhs.smoothFocusAnimations == rhs.smoothFocusAnimations
            && lhs.focusHighlighterEnabled == rhs.focusHighlighterEnabled
            && lhs.retainFocusAppearance == rhs.retainFocusAppearance
            && lhs.allowsFocus == rhs.allowsFocus
            && lhs.isWatched == rhs.isWatched
    }
}

#if os(tvOS) || os(iOS) || os(macOS)
#if os(macOS)
final class TrailerPlayerLayerView: NSView {
    // AppKit has no `layerClass`; a layer-backed view names its backing layer
    // through `makeBackingLayer()` instead.
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    override func makeBackingLayer() -> CALayer {
        playerLayer
    }

    private func commonInit() {
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.clear.cgColor
    }
}
#else
final class TrailerPlayerLayerView: UIView {
    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override static var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        playerLayer.videoGravity = .resizeAspectFill
        backgroundColor = .clear
    }
}
#endif

struct TrailerPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let onReadyForDisplay: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay)
    }

    private func makeSurface(coordinator: Coordinator) -> TrailerPlayerLayerView {
        let view = TrailerPlayerLayerView()
        view.playerLayer.player = player
        coordinator.observe(layer: view.playerLayer, player: player)
        return view
    }

    private func updateSurface(_ view: TrailerPlayerLayerView, coordinator: Coordinator) {
        guard view.playerLayer.player !== player else { return }
        view.playerLayer.player = player
        coordinator.observe(layer: view.playerLayer, player: player)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> TrailerPlayerLayerView {
        makeSurface(coordinator: context.coordinator)
    }

    func updateNSView(_ nsView: TrailerPlayerLayerView, context: Context) {
        updateSurface(nsView, coordinator: context.coordinator)
    }
    #else
    func makeUIView(context: Context) -> TrailerPlayerLayerView {
        makeSurface(coordinator: context.coordinator)
    }

    func updateUIView(_ uiView: TrailerPlayerLayerView, context: Context) {
        updateSurface(uiView, coordinator: context.coordinator)
    }
    #endif

    final class Coordinator {
        private let onReadyForDisplay: () -> Void
        private var readyObserver: NSKeyValueObservation?
        private var timeObserver: Any?
        private weak var observedPlayer: AVPlayer?
        private var didNotify = false

        init(onReadyForDisplay: @escaping () -> Void) {
            self.onReadyForDisplay = onReadyForDisplay
        }

        func observe(layer: AVPlayerLayer, player: AVPlayer) {
            readyObserver?.invalidate()
            if let timeObserver, let observedPlayer {
                observedPlayer.removeTimeObserver(timeObserver)
            }
            self.observedPlayer = player
            self.didNotify = false

            if layer.isReadyForDisplay {
                notifyReady()
                return
            }

            readyObserver = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
                if layer.isReadyForDisplay {
                    self?.notifyReady()
                }
            }

            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 30),
                queue: .main
            ) { [weak self] time in
                if time.seconds > 0 {
                    self?.notifyReady()
                }
            }
        }

        private func notifyReady() {
            guard !didNotify else { return }
            didNotify = true
            DispatchQueue.main.async { [weak self] in
                self?.onReadyForDisplay()
            }
        }

        deinit {
            readyObserver?.invalidate()
            if let timeObserver, let observedPlayer {
                observedPlayer.removeTimeObserver(timeObserver)
            }
        }
    }
}

/// Video preview for a settled, landscape Home card, and for the Home hero
/// backdrop. The player is created only after the configured trailer delay and
/// is released as soon as focus leaves, so scrolling never leaves background
/// trailer audio or decoders.
struct TrailerPreviewPlayer: View {
    let meta: NuvioMeta
    /// Resolution begins as soon as the card gains focus; playback waits for
    /// Home's configured delay to promote the card to landscape.
    let isActive: Bool
    /// Ignores the trailer-sound preference and stays silent.
    var forcesMute = false
    var onPlaybackReady: () -> Void = {}
    var onPlaybackFinished: () -> Void = {}
    /// Which surface this is in the log: the focused card or the Home hero.
    var logLabel = "card"

    @State private var player = AVPlayer()
    @State private var isRenderReady = false
    /// The trailer reached its end: fade back to the still artwork rather
    /// than hold the last frame.
    @State private var didFinish = false
    /// When this preview began resolving, so the log can say how long the
    /// lookup and the first decoded frame each took.
    @State private var previewStartedAt: Date?
    @AppStorage(SettingsKey.trailerPreviewSound) private var trailerPreviewSound = false
    private let resolver = YouTubeTrailerResolver.shared
    #if !os(iOS)
    /// A film in the app's mini window has the screen's sound and motion.
    @ObservedObject private var miniWindow = PlayerMiniWindowState.shared
    #endif

    /// Active, and nothing playing in the mini window.
    private var playsNow: Bool {
        #if os(iOS)
        isActive
        #else
        isActive && !miniWindow.isMini
        #endif
    }

    var body: some View {
        TrailerPlayerSurface(player: player) {
            guard !isRenderReady else { return }
            isRenderReady = true
            logTrailer("firstFrame")
            if playsNow {
                onPlaybackReady()
            }
        }
        // Keep the landscape artwork visible while the trailer URL is
        // resolving and buffering, only revealing the video when decoded & ready.
        .opacity(isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.32), value: isVisible)
        .allowsHitTesting(false)
        .task(id: previewIdentity) {
            await startPreview()
        }
        .onChange(of: playsNow) { _, active in
            if active {
                logTrailer("activate", "ready=" + String(isRenderReady))
                // Shown again after it ended: start over rather than sit on
                // the final frame.
                if didFinish {
                    didFinish = false
                    player.seek(to: .zero)
                }
                player.play()
                if isRenderReady { onPlaybackReady() }
            } else {
                player.pause()
            }
        }
        .onChange(of: trailerPreviewSound) { _, soundEnabled in
            applySoundPreference(soundEnabled)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
        ) { notification in
            guard let item = notification.object as? AVPlayerItem,
                  item == player.currentItem else {
                return
            }
            didFinish = true
            logTrailer("finished")
            onPlaybackFinished()
        }
        .onDisappear {
            isRenderReady = false
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private var previewIdentity: String {
        "\(meta.id)\u{1f}\(meta.trailerYtIds?.joined(separator: ",") ?? "")"
    }

    private var isVisible: Bool {
        playsNow && isRenderReady && !didFinish
    }

    private func logTrailer(_ event: String, _ detail: String = "") {
        #if os(macOS)
        let ms = previewStartedAt.map { String(Int(Date().timeIntervalSince($0) * 1000)) } ?? "?"
        MacDiagnostics.log(
            "trailer." + event + " surface=" + logLabel + " meta=" + meta.id
                + " ms=" + ms + " active=" + String(isActive)
                + (detail.isEmpty ? "" : " " + detail)
        )
        #endif
    }

    private func startPreview() async {
        isRenderReady = false
        didFinish = false
        previewStartedAt = Date()
        logTrailer("resolve.begin")

        guard let playbackSource = await resolver.resolvePreview(for: meta),
              let url = URL(string: playbackSource.videoUrl),
              !Task.isCancelled else {
            logTrailer("resolve.none", "cancelled=" + String(Task.isCancelled))
            return
        }
        logTrailer("resolve.end", "host=" + (URL(string: playbackSource.videoUrl)?.host ?? "?"))

        let asset: AVURLAsset
        if let userAgent = playbackSource.requestHeaders["User-Agent"], !userAgent.isEmpty {
            asset = AVURLAsset(
                url: url,
                options: [AVURLAssetHTTPUserAgentKey: userAgent]
            )
        } else {
            asset = AVURLAsset(url: url)
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2.0
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        player.replaceCurrentItem(with: item)
        applySoundPreference(trailerPreviewSound)
        if playsNow {
            player.play()
        }
    }

    private func applySoundPreference(_ preference: Bool) {
        let soundEnabled = preference && !forcesMute
        player.isMuted = !soundEnabled
        player.volume = soundEnabled ? 1 : 0
        guard soundEnabled else { return }

        // Home previews do not pass through PlayerView, which normally
        // activates the movie-playback audio session for full-screen video.
        PlaybackAudioSession.activateMoviePlayback()
    }
}

/// Poster tile for the full-width grids — Search results and the Grid Home
/// previews — so both read as one card: art that lifts and outlines on focus,
/// plus the two-line title/subtitle pair when poster labels are on.
///
/// Distinct from `PosterCard`, which is the row-strip card: that one also has to
/// expand to landscape artwork, carry Continue Watching progress, and stay
/// cheap while a whole strip of it is mounted, so it deliberately stays flatter.
struct PosterGridCard: View {
    let meta: NuvioMeta
    var width: CGFloat = 210
    var height: CGFloat = 315
    var externalFocus: FocusState<String?>.Binding? = nil
    /// Defaults to `meta.id`. Home passes a section-scoped key, since the same
    /// title can appear in more than one catalog.
    var focusValue: String? = nil
    var retainFocusAppearance = false
    /// Pre-resolved watched state; `nil` lets the badge look it up itself.
    var isWatched: Bool? = nil
    var shouldRequestInitialFocus = false
    var onInitialFocusRequested: (() -> Void)? = nil
    var onFocus: ((NuvioMeta) -> Void)? = nil
    var onLongPress: (() -> Void)? = nil
    /// Forces the title/subtitle caption to render regardless of the user's
    /// global poster-labels setting (used by Search's Netflix-style grid).
    var forceShowLabels = false
    /// Optional directional-command hook installed on the focusable Button
    /// itself. Container-level handlers can miss commands consumed by tvOS's
    /// focus engine before they bubble out of a poster.
    var onMove: ((MoveCommandDirection) -> Void)? = nil
    /// Driven by `MacGridFocus`; see `LibraryItemButton` for the same note.
    var macIsFocused = false
    let action: () -> Void

    @FocusState private var focused: Bool
    @State private var didRequestInitialFocus = false
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true

    private var showsFocusedAppearance: Bool {
        #if os(macOS)
        return macIsFocused || retainFocusAppearance
        #else
        return focused || retainFocusAppearance
        #endif
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        let cardContent = VStack(alignment: .leading, spacing: 12) {
            CachedPosterArtwork(
                urlString: meta.posterUrl,
                preloadURLString: nil,
                width: width,
                height: height,
                maximumWidth: width,
                minimumSwapDelay: 0,
                onPreloadFinished: {}
            ) {
                placeholder
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .modifier(
                LiquidGlassCardModifier(
                    cornerRadius: cardCornerRadius,
                    isFocused: showsFocusedAppearance,
                    isEnabled: liquidGlassCards
                )
            )
            .overlay(alignment: .topTrailing) {
                if let isWatched {
                    if isWatched { WatchedCheckmarkIcon() }
                } else {
                    WatchedCheckmarkBadge(meta: meta)
                }
            }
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

            if posterLabels || forceShowLabels {
                VStack(alignment: .leading, spacing: 3) {
                    Text(meta.name)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(showsFocusedAppearance ? .white : .white.opacity(0.78))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
        }
        Button(action: action) {
            cardContent
                .scaleEffect(showsFocusedAppearance ? 1.06 : 1.0)
        }
        .buttonStyle(PosterCardButtonStyle())
        .nuvioFocusable()
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusValue ?? meta.id))
        .focusEffectDisabledIfAvailable()
        .modifier(OptionalMoveCommandHandler(handler: onMove))
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: action,
            macIsFocused: macIsFocused
        )
        .onChange(of: focused) { _, isFocused in
            if isFocused { onFocus?(meta) }
        }
        .onAppear {
            guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
            didRequestInitialFocus = true
            onInitialFocusRequested?()
            DispatchQueue.main.async { focused = true }
        }
        .animation(
            smoothFocus ? .spring(response: 0.28, dampingFraction: 0.75) : nil,
            value: showsFocusedAppearance
        )
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.07))
            Image(systemName: meta.type == "series" ? "tv" : "film")
                .font(.system(size: 40))
                .foregroundColor(.white.opacity(0.25))
        }
    }

    private var subtitle: String {
        let typeLabel = meta.type == "series"
            ? L10n.string("type_series", fallback: "Series")
            : L10n.string("type_movie", fallback: "Movie")
        var parts: [String] = [typeLabel]
        if let year = meta.year { parts.append(String(year)) }
        if let rating = meta.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: "  ·  ")
    }
}

private struct OptionalMoveCommandHandler: ViewModifier {
    let handler: ((MoveCommandDirection) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let handler {
            content.onMoveCommand(perform: handler)
        } else {
            content
        }
    }
}
#endif

#if canImport(UIKit) || os(macOS)
/// Liquid Glass surface shared by collection folder covers and loading cards, so
/// the two cannot drift apart. tvOS 26+ uses real `glassEffect`; older systems
/// get frosted material.
struct LiquidGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    var prominent: Bool = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    func body(content: Content) -> some View {
        glassBody(content).liquidGlassPressSurface(shape)
    }

    @ViewBuilder
    private func glassBody(_ content: Content) -> some View {
        #if os(tvOS) || os(iOS) || os(macOS)
        if #available(tvOS 26.0, macOS 26.0, *) {
            content
                .background(
                    Color.white.opacity(prominent ? 0.16 : 0.08),
                    in: shape
                )
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(
                    Color.white.opacity(prominent ? 0.16 : 0.08),
                    in: shape
                )
        }
        #else
        content
            .background(.ultraThinMaterial, in: shape)
            .background(Color.white.opacity(prominent ? 0.16 : 0.08), in: shape)
        #endif
    }
}

/// Liquid Glass surface modifier for card shapes (posters, landscape cards, episode tiles).
/// Uses native frosted glass only while focused; unfocused cards retain the
/// specular highlight with a lightweight translucent fill.
struct LiquidGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    var isFocused: Bool = false
    var isEnabled: Bool = true

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .background {
                    #if os(tvOS) || os(iOS)
                    if isFocused {
                        if #available(tvOS 26.0, macOS 26.0, *) {
                            shape
                                .fill(Color.white.opacity(0.16))
                                .glassEffect(.regular, in: shape)
                        } else {
                            shape
                                .fill(.ultraThinMaterial)
                                .overlay(shape.fill(Color.white.opacity(0.14)))
                        }
                    } else {
                        shape
                            .fill(Color.white.opacity(0.07))
                    }
                    #else
                    if isFocused {
                        shape
                            .fill(.ultraThinMaterial)
                            .overlay(shape.fill(Color.white.opacity(0.14)))
                    } else {
                        shape.fill(Color.white.opacity(0.07))
                    }
                    #endif
                }
                .overlay {
                    #if os(macOS)
                    // One colour, not the gradient tvOS uses. On macOS a
                    // gradient-stroked shape is painted by CoreGraphics into
                    // a 16-bit backing store the size of the whole card, on
                    // the main thread: a sample of Grid View scrolling found
                    // that shading was the single largest cost, repeated for
                    // every card a scroll step brought in. At 1 pt the
                    // gradient was all but invisible anyway.
                    shape
                        .strokeBorder(
                            Color.white.opacity(isFocused ? 0.40 : 0.16),
                            lineWidth: isFocused ? 1.5 : 1.0
                        )
                    #else
                    // Apple TV liquid glass specular reflection border
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isFocused ? 0.55 : 0.28),
                                    Color.white.opacity(isFocused ? 0.20 : 0.08),
                                    Color.white.opacity(isFocused ? 0.35 : 0.12)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: isFocused ? 1.5 : 1.0
                        )
                    #endif
                }
        } else {
            content
        }
    }
}

/// Frosted liquid glass pill/badge modifier for metadata tags, episode chips, and progress overlays.
struct LiquidGlassBadgeModifier: ViewModifier {
    let cornerRadius: CGFloat
    var isFocused: Bool = true

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isFocused {
            #if os(tvOS) || os(iOS)
            if #available(tvOS 26.0, macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: shape)
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.40), Color.white.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                    )
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(
                        shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                    )
            }
            #else
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                )
            #endif
        } else {
            content.overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
        }
    }
}

extension View {
    func liquidGlassCard(cornerRadius: CGFloat, isFocused: Bool = false, isEnabled: Bool = true) -> some View {
        self.modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, isFocused: isFocused, isEnabled: isEnabled))
    }

    func liquidGlassBadge(cornerRadius: CGFloat, isFocused: Bool = true) -> some View {
        self.modifier(LiquidGlassBadgeModifier(cornerRadius: cornerRadius, isFocused: isFocused))
    }
}

/// A card standing in for one whose row has no data yet.
///
/// This is the one place a spinner still belongs: the row's catalog request is
/// genuinely outstanding and will either answer or fail, unlike a single poster
/// URL that can hang forever with nothing left to report. Uses the same
/// lightweight card modifier as loaded posters so loading rows remain cheap.
struct LoadingPosterCard: View {
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 16
    var isLiquidGlassEnabled: Bool = true

    var body: some View {
        ZStack {
            Color.clear

            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white.opacity(0.55))
        }
        .frame(width: width, height: height)
        .modifier(LiquidGlassCardModifier(
            cornerRadius: cornerRadius,
            isEnabled: isLiquidGlassEnabled
        ))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// What a card shows when it has no artwork on screen.
///
/// Matches the Android app, where `AsyncImage` is given the same flat card
/// painter for `placeholder`, `error` and `fallback`: loading and failed look
/// identical, so a poster that never arrives is a quiet empty card rather than
/// a spinner with no exit. An add-on that generates art on demand answers some
/// titles in milliseconds and others never, and only the card knows which — a
/// progress indicator promises an arrival nothing can guarantee.
///
/// A title with no artwork URL at all keeps the glyph, the same distinction
/// Android draws with `MonochromePosterPlaceholder`.
struct ArtworkPlaceholder: View {
    let hasArtworkURL: Bool
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            Color.clear

            if !hasArtworkURL {
                Image(systemName: "photo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 42)
                    .foregroundColor(.white.opacity(0.38))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
    }
}

struct CachedPosterArtwork<Placeholder: View>: View {
    let urlString: String?
    var preloadURLString: String? = nil
    let width: CGFloat
    let height: CGFloat
    var maximumWidth: CGFloat? = nil
    var preloadMaximumWidth: CGFloat? = nil
    var minimumSwapDelay: TimeInterval = 0
    var onPreloadFinished: () -> Void = {}
    @ViewBuilder let placeholder: Placeholder

    init(
        urlString: String?,
        preloadURLString: String? = nil,
        width: CGFloat,
        height: CGFloat,
        maximumWidth: CGFloat? = nil,
        preloadMaximumWidth: CGFloat? = nil,
        minimumSwapDelay: TimeInterval = 0,
        onPreloadFinished: @escaping () -> Void = {},
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.urlString = urlString
        self.preloadURLString = preloadURLString
        self.width = width
        self.height = height
        self.maximumWidth = maximumWidth
        self.preloadMaximumWidth = preloadMaximumWidth
        self.minimumSwapDelay = minimumSwapDelay
        self.onPreloadFinished = onPreloadFinished
        self.placeholder = placeholder()
    }

    private struct CardArtworkState {
        var image: UIImage?
        var loadedKey: String?
        var previousImage: UIImage?
        var previousLoadedKey: String?
        var preloadedImage: UIImage?
        var preloadedKey: String?
    }

    @State private var state = CardArtworkState()

    private var maxPixelSize: Int {
        let displayScale = UIScreen.main.scale
        let targetMaxWidth = maximumWidth ?? width
        return max(160, Int(ceil(max(targetMaxWidth, height) * displayScale)))
    }

    private var preloadMaxPixelSize: Int {
        let displayScale = UIScreen.main.scale
        let targetMaxWidth = preloadMaximumWidth ?? maximumWidth ?? width
        return max(160, Int(ceil(max(targetMaxWidth, height) * displayScale)))
    }

    private var cacheKey: String {
        "\(urlString ?? "")#\(maxPixelSize)"
    }

    private var preloadCacheKey: String {
        "\(preloadURLString ?? "")#\(preloadMaxPixelSize)"
    }

    var body: some View {
        ZStack(alignment: .center) {
            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .center)
                    .clipped()
            } else {
                placeholder
            }
        }
        .task(id: cacheKey) {
            await load()
        }
        .task(id: preloadCacheKey) {
            await preload()
        }
    }

    private var displayedImage: UIImage? {
        if state.loadedKey == cacheKey { return state.image }
        if state.preloadedKey == cacheKey { return state.preloadedImage }
        if state.previousLoadedKey == cacheKey { return state.previousImage }

        // While a brand-new variant is loading, keep real artwork on screen.
        // For landscape expansion this naturally starts with a zoomed poster;
        // for collapse the matching portrait is normally `previousImage`.
        return state.image ?? state.previousImage
    }

    @MainActor
    private func load() async {
        guard let urlString,
              let url = URL(string: urlString) else {
            state.image = nil
            state.loadedKey = nil
            state.previousImage = nil
            state.previousLoadedKey = nil
            return
        }

        let key = cacheKey
        let traceLoad = preloadURLString != nil
        let started = TVHomeDebugTrace.now()
        if traceLoad {
            TVHomeDebugTrace.log("art.load.begin host=\(url.host ?? "unknown") key=\(key)")
        }
        let loadStartedAt = Date()
        if state.loadedKey == key { return }

        if state.preloadedKey == key, let preloadedImage = state.preloadedImage {
            state.previousImage = state.image
            state.previousLoadedKey = state.loadedKey
            state.image = preloadedImage
            state.loadedKey = key
            if traceLoad {
                TVHomeDebugTrace.log(
                    "art.load.end source=preloaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
            }
            return
        }

        // Moving back from landscape to portrait should be synchronous. The
        // portrait was retained when the landscape artwork replaced it, so
        // promote it without waiting for even an in-memory actor lookup.
        if state.previousLoadedKey == key, let previousImage = state.previousImage {
            state.image = previousImage
            state.loadedKey = key
            state.previousImage = nil
            state.previousLoadedKey = nil
            if traceLoad {
                TVHomeDebugTrace.log(
                    "art.load.end source=previous ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
            }
            return
        }

        if let cached = await PosterArtworkCache.shared.image(for: url, maxPixelSize: maxPixelSize) {
            let remainingDelay = minimumSwapDelay - Date().timeIntervalSince(loadStartedAt)
            if remainingDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, key == cacheKey else { return }
            state.previousImage = state.image
            state.previousLoadedKey = state.loadedKey
            state.image = cached
            state.loadedKey = key
        }
        if traceLoad {
            TVHomeDebugTrace.log(
                "art.load.end source=cache ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
        }
    }

    @MainActor
    private func preload() async {
        guard let preloadURLString,
              let url = URL(string: preloadURLString) else {
            return
        }

        let key = preloadCacheKey
        let started = TVHomeDebugTrace.now()
        TVHomeDebugTrace.log(
            "art.preload.begin host=\(url.host ?? "unknown") key=\(key)"
        )
        if state.loadedKey == key, let image = state.image {
            state.preloadedImage = image
            state.preloadedKey = key
            onPreloadFinished()
            TVHomeDebugTrace.log(
                "art.preload.end source=loaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
            return
        }
        if state.preloadedKey == key {
            onPreloadFinished()
            TVHomeDebugTrace.log(
                "art.preload.end source=preloaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
            return
        }

        let cached = await PosterArtworkCache.shared.image(
            for: url,
            maxPixelSize: preloadMaxPixelSize
        )
        if let cached {
            guard !Task.isCancelled, key == preloadCacheKey else { return }
            state.preloadedImage = cached
            state.preloadedKey = key
        }
        onPreloadFinished()
        TVHomeDebugTrace.log(
            "art.preload.end source=cache hit=\(cached != nil) "
                + "ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
        )
    }
}

actor PosterArtworkCache {
    static let shared = PosterArtworkCache()

    /// NSCache is thread-safe, which lets a view read it while it is built.
    nonisolated(unsafe) private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    /// The image if it is already decoded at this size, without waiting, so
    /// a card that has been seen before draws on its first frame.
    nonisolated func cachedImage(for url: URL, maxPixelSize: Int) -> UIImage? {
        guard !PosterArtworkCachePolicy.isVolatile(url) else { return nil }
        let bounded = min(max(maxPixelSize, 160), 1400)
        return cache.object(forKey: "\(url.absoluteString)#\(bounded)" as NSString)
    }

    /// Fetches collection covers ahead of need, a few at a time. The first
    /// `decoded` are made ready to draw; the rest only go to disk. Decoding
    /// them all would push the covers on screen out of memory.
    func prefetchCovers(_ urls: [URL], maxPixelSize: Int, decoded: Int) async {
        var iterator = urls.enumerated().makeIterator()
        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard !Task.isCancelled, let (index, url) = iterator.next() else { return }
                group.addTask {
                    if index < decoded {
                        _ = await self.image(for: url, maxPixelSize: maxPixelSize, isCover: true)
                    } else if await !PosterDiskCache.covers.contains(url) {
                        _ = await self.coverData(for: url)
                    }
                }
            }
            for _ in 0..<6 { addNext() }
            while await group.next() != nil { addNext() }
        }
    }

    private var coverDownloads: [URL: Task<Data?, Never>] = [:]

    /// A cover's bytes: from disk, however old, else one shared download, so
    /// a tile coming on screen joins the prefetch rather than repeating it.
    /// An old copy is shown at once and refreshed for next time.
    private func coverData(for url: URL) async -> Data? {
        guard !PosterArtworkCachePolicy.isVolatile(url) else {
            return await downloadPosterData(url: url, revalidate: true)
        }
        if let stored = await PosterDiskCache.covers.stored(for: url) {
            if !stored.isFresh { _ = coverDownload(url) }
            return stored.data
        }
        return await coverDownload(url).value
    }

    private func coverDownload(_ url: URL) -> Task<Data?, Never> {
        if let running = coverDownloads[url] { return running }
        let task = Task.detached(priority: .utility) { () -> Data? in
            let data = await downloadPosterData(url: url)
            if let data { await PosterDiskCache.covers.store(data, for: url) }
            await self.coverDownloadEnded(url)
            return data
        }
        coverDownloads[url] = task
        return task
    }

    private func coverDownloadEnded(_ url: URL) { coverDownloads[url] = nil }

    init() {
        cache.countLimit = 220
        cache.totalCostLimit = 140 * 1024 * 1024
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await PosterArtworkCache.shared.purge()
            }
        }
        #endif
    }

    func purge() {
        cache.removeAllObjects()
    }

    /// `isCover`: a collection folder's cover, kept in its own disk cache.
    func image(for url: URL, maxPixelSize: Int, isCover: Bool = false) async -> UIImage? {
        let boundedPixelSize = min(max(maxPixelSize, 160), 1400)
        let key = "\(url.absoluteString)#\(boundedPixelSize)" as NSString
        let volatile = PosterArtworkCachePolicy.isVolatile(url)

        if !volatile, let cached = cache.object(forKey: key) {
            return cached
        }

        if let task = inFlight[key as String] {
            return await task.value
        }

        let task = Task.detached(priority: .utility) { () -> UIImage? in
            if isCover {
                guard let data = await self.coverData(for: url) else { return nil }
                return await PosterDecodeLimiter.shared.image(from: data, maxPixelSize: boundedPixelSize)
            }
            // Disk before network, like Coil. The bytes are keyed by URL alone,
            // so one stored poster serves every size a card asks for.
            if !volatile, let stored = await PosterDiskCache.shared.data(for: url),
               let image = await PosterDecodeLimiter.shared.image(
                   from: stored,
                   maxPixelSize: boundedPixelSize
               ) {
                return image
            }

            guard let data = await downloadPosterData(url: url, revalidate: volatile) else { return nil }
            if !volatile { await PosterDiskCache.shared.store(data, for: url) }
            return await PosterDecodeLimiter.shared.image(
                from: data,
                maxPixelSize: boundedPixelSize
            )
        }

        inFlight[key as String] = task
        let image = await task.value
        inFlight[key as String] = nil

        if let image, !volatile {
            cache.setObject(image, forKey: key, cost: image.decodedByteCost)
        }
        return image
    }
}

/// Coil naturally keeps decode work bounded. Match that behavior so mounting a
/// newly visible Home shelf cannot fan out into a burst of AppleJPEG workers.
private actor PosterDecodeLimiter {
    static let shared = PosterDecodeLimiter(
        maxConcurrentDecodes: max(3, ProcessInfo.processInfo.activeProcessorCount - 3)
    )

    private let maxConcurrentDecodes: Int
    private var activeDecodes = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrentDecodes: Int) {
        self.maxConcurrentDecodes = max(1, maxConcurrentDecodes)
    }

    func image(from data: Data, maxPixelSize: Int) async -> UIImage? {
        await acquire()
        defer { release() }

        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .utility) {
            downsamplePosterImage(data: data, maxPixelSize: maxPixelSize)
        }.value
    }

    private func acquire() async {
        if activeDecodes < maxConcurrentDecodes {
            activeDecodes += 1
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            activeDecodes -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Poster bytes that survive relaunch, mirroring the Android image loader's
/// 200 MB Coil disk cache.
///
/// tvOS gives `URLCache` no disk store, so without this every cold start
/// re-requests every poster. Against an add-on that renders art on demand that
/// also re-triggers every slow generation, which is why the same Home looks
/// worse on Apple TV than on Android for identical add-ons. Stored raw and
/// keyed by URL alone — decoding happens per card, at that card's size.
private actor PosterDiskCache {
    static let shared = PosterDiskCache(name: "poster_artwork", megabytes: 200)
    /// Collection folders' covers, apart from posters: a Home with hundreds
    /// of folders has more cover art than the poster limit, and each launch
    /// pushed out what the last one saved, so all of it was fetched again.
    static let covers = PosterDiskCache(name: "collection_covers", megabytes: 600)

    private let directory: URL
    private let maximumBytes: Int
    private let fileManager = FileManager.default
    /// Walking the directory on every write would cost more than the eviction
    /// saves, so the sweep runs once per batch of new artwork.
    private var bytesWrittenSinceTrim = 0
    private let trimInterval = 20 * 1024 * 1024
    /// Posters and backdrops effectively never change once published, so a
    /// short TTL only meant re-fetching identical bytes daily — and against an
    /// add-on that renders art on demand, re-triggering a slow generation. Two
    /// weeks keeps repeat loads instant; the 200 MB size cap still evicts.
    static let freshnessTTL: TimeInterval = 14 * 24 * 60 * 60
    /// Refresh artwork cached by releases that treated generated poster bytes
    /// as immutable. Future freshness is governed by `freshnessTTL`.
    private static let storageVersion = "v2"

    init(name: String, megabytes: Int) {
        maximumBytes = megabytes * 1024 * 1024
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent(name, isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func data(for url: URL) -> Data? {
        guard let stored = stored(for: url), stored.isFresh else { return nil }
        return stored.data
    }

    /// The saved bytes whatever their age, and whether they are still fresh.
    func stored(for url: URL) -> (data: Data, isFresh: Bool)? {
        let file = fileURL(for: url)
        guard let attributes = try? fileManager.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return (data, PosterDiskCacheFreshness.isFresh(modified: modified, now: Date(), ttl: Self.freshnessTTL))
    }

    func contains(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: fileURL(for: url).path)
    }

    func store(_ data: Data, for url: URL) {
        try? data.write(to: fileURL(for: url), options: .atomic)

        bytesWrittenSinceTrim += data.count
        guard bytesWrittenSinceTrim >= trimInterval else { return }
        bytesWrittenSinceTrim = 0
        trim()
    }

    private func fileURL(for url: URL) -> URL {
        // A poster URL can carry query parameters and characters a file name
        // cannot, so hash it rather than sanitising it.
        let digest = SHA256.hash(data: Data("\(Self.storageVersion):\(url.absoluteString)".utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        ) else {
            return
        }

        var entries: [(url: URL, modified: Date, size: Int)] = []
        var total = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { continue }
            entries.append((file, values.contentModificationDate ?? .distantPast, size))
            total += size
        }

        guard total > maximumBytes else { return }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > maximumBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

/// Pure freshness rule for deterministic boundary tests.
enum PosterDiskCacheFreshness {
    static func isFresh(modified: Date, now: Date, ttl: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(modified)
        return age >= 0 && age <= ttl
    }
}

private let posterURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    // Match art is drawn by the app (`FixtureArtwork`), not downloaded.
    config.protocolClasses = [FixtureArtURLProtocol.self] + (config.protocolClasses ?? [])
    config.timeoutIntervalForRequest = 10
    config.timeoutIntervalForResource = 20
    config.httpMaximumConnectionsPerHost = 10
    config.urlCache = URLCache(
        memoryCapacity: 20 * 1024 * 1024,
        diskCapacity: 100 * 1024 * 1024,
        diskPath: "nuvio_poster_urlcache"
    )
    return URLSession(configuration: config)
}()

/// Matches what the Android loader gets from OkHttp's defaults: a 10s ceiling
/// instead of `URLSession`'s 60s, and a non-2xx response treated as a failure
/// instead of being handed to the decoder as if it were image bytes.
enum PosterArtworkCachePolicy {
    private static let volatileHosts = [
        "xperience-app.com", "btttr.cc", "ratingposterdb.com", "top-posters.com",
        "easyratingsdb.com", "extendedratings.com", "postersplus.elfhosted.com"
    ]

    static func isVolatile(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return volatileHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }
}

private func downloadPosterData(url: URL, revalidate: Bool = false) async -> Data? {
    var request = URLRequest(url: url)
    request.timeoutInterval = 10
    if revalidate { request.cachePolicy = .reloadIgnoringLocalCacheData }

    guard let (data, response) = try? await posterURLSession.data(for: request) else {
        return nil
    }
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        return nil
    }
    return data.isEmpty ? nil : data
}

private func downsamplePosterImage(data: Data, maxPixelSize: Int) -> UIImage? {
    let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return UIImage(data: data)
    }

    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]

    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return UIImage(data: data)
    }
    return UIImage(cgImage: cgImage)
}

private extension UIImage {
    var decodedByteCost: Int {
        #if os(macOS)
        guard let cgImage = shimCGImage else { return 0 }
        #else
        guard let cgImage else { return 0 }
        #endif
        return cgImage.bytesPerRow * cgImage.height
    }
}
#endif

/// Deduplicates full-series metadata requests made by catalog badges. Catalog
/// previews usually omit `videos`, so completion cannot be decided until the
/// episode guide is available. Only series with watched episode rows reach this
/// cache, avoiding a request for every untouched poster on screen.
@MainActor
private final class CatalogWatchedMetadataCache {
    static let shared = CatalogWatchedMetadataCache()

    private let repository = CinemetaCatalogRepository()
    private var metadataByKey: [String: NuvioMeta] = [:]
    private var inFlightByKey: [String: Task<NuvioMeta?, Never>] = [:]
    private var decisionsByKey: [String: Bool] = [:]

    init() {
        NotificationCenter.default.addObserver(
            forName: WatchedStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.decisionsByKey.removeAll()
            }
        }
    }

    func cachedDecision(for key: String) -> Bool? {
        decisionsByKey[key]
    }

    func setDecision(_ isWatched: Bool, for key: String) {
        decisionsByKey[key] = isWatched
    }

    func fullMetadata(metaId: String, type: String, preview: NuvioMeta?) async -> NuvioMeta? {
        let profile = WatchedStore.activeProfileId ?? "default"
        let key = "\(profile)\u{1f}\(type.lowercased())\u{1f}\(metaId.lowercased())"
        if let cached = metadataByKey[key] { return cached }
        if let inFlight = inFlightByKey[key] { return await inFlight.value }

        let task: Task<NuvioMeta?, Never> = Task(priority: .utility) {
            // Reuses memory/disk cached metadata instead of forcing full network downloads
            if let cached = try? await repository.getMetadata(id: metaId, type: type) {
                return cached
            }
            // Keep an already supplied guide as a useful offline fallback.
            return preview
        }
        inFlightByKey[key] = task
        let resolved = await task.value
        inFlightByKey[key] = nil
        if let resolved { metadataByKey[key] = resolved }
        return resolved
    }
}

struct WatchedCheckmarkIcon: View {
    var size: CGFloat = 38

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.48, weight: .bold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(Color(red: 0.10, green: 0.68, blue: 0.34))
            )
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(0.45), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .padding(12)
    }
}

struct WatchedCheckmarkBadge: View {
    let metaId: String
    let type: String
    let meta: NuvioMeta?
    var size: CGFloat = 38

    @State private var isWatched = false
    @State private var refreshVersion = 0
    @Environment(\.isEnabled) private var isEnabled

    init(metaId: String, type: String, size: CGFloat = 38) {
        self.metaId = metaId
        self.type = type
        self.meta = nil
        self.size = size
    }

    init(meta: NuvioMeta, size: CGFloat = 38) {
        self.metaId = meta.id
        self.type = meta.type
        self.meta = meta
        self.size = size
    }

    var body: some View {
        // Keep the badge mounted while unwatched. Search remains alive behind
        // the Details overlay, and an EmptyView branch can miss the store
        // notification that should reveal the checkmark when Details closes.
        WatchedCheckmarkIcon(size: size)
            .opacity(isWatched ? 1 : 0)
            .accessibilityHidden(!isWatched)
            .task(id: refreshTaskIdentity) {
                await refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification)) { _ in
                // Re-key the SwiftUI task instead of starting an untracked Task.
                // Store sync and view recreation can otherwise overlap refreshes,
                // allowing an older result to overwrite a newer watched state.
                refreshVersion &+= 1
            }
    }

    /// Re-runs the lookup whenever the card's identity changes. Search results
    /// arrive IMDb-only and gain TMDB aliases when their background `/meta`
    /// enrichment lands — without those aliases in the identity, the badge
    /// would never recalculate and would miss a TMDB-first watched record.
    private var refreshIdentity: String {
        let imdb = meta?.imdbId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let tmdb = meta?.tmdbId.map(String.init) ?? ""
        return "\(WatchedStore.activeProfileId ?? "default")\u{1f}\(type.lowercased())\u{1f}\(metaId)\u{1f}\(imdb)\u{1f}\(tmdb)"
    }

    private var refreshTaskIdentity: String {
        "\(refreshIdentity)\u{1f}\(refreshVersion)\u{1f}\(isEnabled)"
    }

    @MainActor
    private func refresh() async {
        if let cached = CatalogWatchedMetadataCache.shared.cachedDecision(for: refreshIdentity) {
            isWatched = cached
            return
        }

        let snapshot = WatchedStore.currentSnapshot()
        let isSeries = ["series", "tv", "show", "tvshow"].contains(type.lowercased())
        guard isSeries else {
            let result = meta.map { snapshot.contains(meta: $0) }
                ?? snapshot.contains(metaId: metaId, type: type)
            isWatched = result
            CatalogWatchedMetadataCache.shared.setDecision(result, for: refreshIdentity)
            return
        }

        if meta.map({ snapshot.containsCatalogTitle(meta: $0) })
            ?? snapshot.contains(metaId: metaId, type: type) {
            isWatched = true
            CatalogWatchedMetadataCache.shared.setDecision(true, for: refreshIdentity)
            return
        }

        // No watched episodes means this cannot be a completed series, and it
        // also lets untouched catalog cards avoid a metadata network request.
        let previewWatchedKeys = meta.map { snapshot.catalogWatchedEpisodeKeys(meta: $0) }
            ?? snapshot.watchedEpisodeKeys(metaId: metaId)
        guard !previewWatchedKeys.isEmpty else {
            isWatched = false
            CatalogWatchedMetadataCache.shared.setDecision(false, for: refreshIdentity)
            return
        }

        // Search enrichment can carry the complete episode guide on the card.
        // Resolve it synchronously from that already-loaded data instead of
        // starting a second /meta request for every search result.
        if let videos = meta?.videos,
           CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
               videos: videos,
               watchedEpisodeKeys: previewWatchedKeys
           ) {
            isWatched = true
            CatalogWatchedMetadataCache.shared.setDecision(true, for: refreshIdentity)
            return
        }

        guard let fullMeta = await CatalogWatchedMetadataCache.shared.fullMetadata(
            metaId: metaId,
            type: type,
            preview: meta
        ), !Task.isCancelled else { return }

        let freshSnapshot = WatchedStore.currentSnapshot()
        let resolved = freshSnapshot.containsCatalogTitle(meta: fullMeta)
            || CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
                videos: fullMeta.videos,
                watchedEpisodeKeys: freshSnapshot.catalogWatchedEpisodeKeys(meta: fullMeta)
            )
        isWatched = resolved
        CatalogWatchedMetadataCache.shared.setDecision(resolved, for: refreshIdentity)
    }
}

/// Custom button style for poster cards
/// The app's button style. A button whose label carries a glass surface
/// (`liquidGlassPressSurface`) presses like Liquid Glass — it swells, lights
/// and springs back — and every other button (a poster) gives slightly, as
/// before.
struct PosterCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiquidGlassAwareButtonBody(configuration: configuration, alwaysGlass: false, systemSwells: false)
    }
}

// MARK: - Liquid Glass press

/// How a glass button answers a press, the way Apple's Liquid Glass does: the
/// glass swells a few points and catches the light while held, its glyph sinks
/// and dims under it, and on release everything springs back with a little
/// bounce. On iOS 26 the system's interactive glass also lenses the picture
/// beneath; elsewhere the swell and the light stand in for it.
enum LiquidGlassPress {
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.58)
    /// Points the glass grows by across its width, whatever its size: a 70pt
    /// circle swells by about an eighth, a full-width row barely.
    static let growth: CGFloat = 9
}

private struct LiquidGlassPressedKey: EnvironmentKey {
    static let defaultValue = false
}

/// Set by the button styles while the button is held (or pulsed).
private struct LiquidGlassSystemSwellsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the enclosing glass button is pressed.
    var liquidGlassPressed: Bool {
        get { self[LiquidGlassPressedKey.self] }
        set { self[LiquidGlassPressedKey.self] = newValue }
    }

    /// The system's interactive glass already swells this button.
    fileprivate var liquidGlassSystemSwells: Bool {
        get { self[LiquidGlassSystemSwellsKey.self] }
        set { self[LiquidGlassSystemSwellsKey.self] = newValue }
    }
}

/// Raised by a glass surface inside a button's label, so the button presses
/// as glass rather than as a poster.
struct LiquidGlassButtonPreferenceKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// For buttons whose label is all glass but drawn by the system (the
/// iPhone's interactive glass), or that use no shared glass modifier.
struct LiquidGlassButtonStyle: ButtonStyle {
    /// True where `.glassEffect(.regular.interactive())` already swells the
    /// glass on touch (iOS 26): only the glyph and the light are added.
    var systemSwells = false

    func makeBody(configuration: Configuration) -> some View {
        LiquidGlassAwareButtonBody(configuration: configuration, alwaysGlass: true, systemSwells: systemSwells)
    }
}

private struct LiquidGlassAwareButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let alwaysGlass: Bool
    let systemSwells: Bool
    @State private var labelIsGlass = false

    private var isGlass: Bool { alwaysGlass || labelIsGlass }

    var body: some View {
        configuration.label
            .environment(\.liquidGlassPressed, configuration.isPressed)
            .environment(\.liquidGlassSystemSwells, systemSwells)
            .onPreferenceChange(LiquidGlassButtonPreferenceKey.self) { labelIsGlass = $0 }
            .scaleEffect(isGlass ? 1 : (configuration.isPressed ? Self.posterPress : 1))
            .animation(
                isGlass ? LiquidGlassPress.spring : .easeInOut(duration: 0.2),
                value: configuration.isPressed
            )
    }

    #if os(tvOS)
    private static let posterPress: CGFloat = 0.985
    #else
    private static let posterPress: CGFloat = 0.95
    #endif
}

extension View {
    /// Marks this view as a glass button's surface in `shape`: while the button
    /// is pressed it swells and catches the light. No effect outside a button.
    func liquidGlassPressSurface<S: Shape>(_ shape: S) -> some View {
        modifier(LiquidGlassPressSurface(shape: shape))
    }

    /// A glass button's glyph: sinks and dims while the button is pressed.
    func liquidGlassGlyph() -> some View {
        modifier(LiquidGlassGlyph())
    }

    /// Plays the press once more (a key or remote activation, which the
    /// system does not report as a press), on top of a real press.
    func liquidGlassPulse(_ active: Bool) -> some View {
        modifier(LiquidGlassPulseModifier(active: active))
    }
}

private struct LiquidGlassPressSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.liquidGlassPressed) private var pressed
    @Environment(\.liquidGlassSystemSwells) private var systemSwells

    func body(content: Content) -> some View {
        content
            .overlay {
                // The light the glass catches as it is pushed.
                shape
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.28), Color.white.opacity(0.06), .clear],
                            center: UnitPoint(x: 0.5, y: 0.3),
                            startRadius: 0,
                            endRadius: 120
                        )
                    )
                    .opacity(pressed ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .modifier(LiquidGlassSwell(pressed: pressed && !systemSwells))
            .animation(LiquidGlassPress.spring, value: pressed)
            .preference(key: LiquidGlassButtonPreferenceKey.self, value: true)
    }
}

private struct LiquidGlassSwell: ViewModifier {
    let pressed: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, tvOS 17.0, macOS 14.0, *) {
            let pressed = pressed
            content.visualEffect { view, proxy in
                view.scaleEffect(pressed ? 1 + LiquidGlassPress.growth / max(proxy.size.width, 1) : 1)
            }
        } else {
            content.scaleEffect(pressed ? 1.06 : 1)
        }
    }
}

private struct LiquidGlassGlyph: ViewModifier {
    @Environment(\.liquidGlassPressed) private var pressed

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.8 : 1)
            .opacity(pressed ? 0.4 : 1)
            .animation(LiquidGlassPress.spring, value: pressed)
    }
}

private struct LiquidGlassPulseModifier: ViewModifier {
    let active: Bool
    @Environment(\.liquidGlassPressed) private var pressed

    func body(content: Content) -> some View {
        content.environment(\.liquidGlassPressed, pressed || active)
    }
}

#if os(tvOS) || os(iOS) || os(macOS)
private extension View {
    @ViewBuilder
    func nuvioFocusEffectDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, macOS 14.0, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }
}

/// Binds a view's focus to a shared `FocusState<String?>` (no-op when nil),
/// so a parent can track/restore which card is focused.
struct ExternalFocusBinding: ViewModifier {
    let binding: FocusState<String?>.Binding?
    let id: String

    func body(content: Content) -> some View {
        if let binding {
            content.nuvioFocusable().focused(binding, equals: id)
        } else {
            content
        }
    }
}

struct DefaultFocusBindingModifier<V: Hashable>: ViewModifier {
    let binding: FocusState<V?>.Binding?
    let value: V?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        // One shape whatever the value: a row's default card comes and goes
        // as focus enters and leaves it, and branching on that swapped the
        // row's view identity, rebuilding it under the card that had just
        // taken focus. Down from Sports then lost its target and the engine
        // put focus back in the row above. A nil value simply states no
        // preference.
        if let binding {
            content.defaultFocus(binding, value)
        } else {
            content
        }
        #else
        if let binding, let value {
            if #available(tvOS 17.0, macOS 14.0, *) {
                content.defaultFocus(binding, value)
            } else {
                content
            }
        } else {
            content
        }
        #endif
    }
}

extension View {
    /// `.defaultFocus` guarded for tvOS 17+ (no-op below). Lets a focus scope
    /// restore to a specific value when it regains focus (e.g. from the menu,
    /// or returning to a sidebar's selected item).
    @ViewBuilder
    func defaultFocusIfAvailable<V: Hashable>(_ binding: FocusState<V>.Binding, _ value: V) -> some View {
        if #available(tvOS 17.0, macOS 14.0, *) {
            self.defaultFocus(binding, value)
        } else {
            self
        }
    }

    @ViewBuilder
    func defaultFocusIfAvailable<V: Hashable>(_ binding: FocusState<V?>.Binding?, _ value: V?) -> some View {
        self.modifier(DefaultFocusBindingModifier(binding: binding, value: value))
    }
}
#endif

// MARK: - Preview

#if DEBUG
struct PosterCard_Previews: PreviewProvider {
    static var previews: some View {
        let sampleMeta = NuvioMeta(
            id: "1",
            name: "Sample Movie",
            description: "A sample movie description",
            posterUrl: "https://via.placeholder.com/300x450",
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt1234567",
            tmdbId: nil,
            type: "movie",
            year: 2024,
            genres: ["Action", "Drama"],
            rating: 8.5,
            releaseInfo: nil,
            runtime: "120 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )

        PosterCard(meta: sampleMeta) {
            print("Tapped!")
        }
        .previewLayout(.sizeThatFits)
        .padding()
        .background(Color.black)
    }
}
#endif

// MARK: - Title actions native context menu

/// Native tvOS/iOS context menu for titles (Go to details / Add to library / Mark as watched / Continue watching actions)
struct TitleActionsMenuContent: View {
    let meta: NuvioMeta
    var onOpenDetails: (() -> Void)? = nil
    var continueProgress: Double? = nil
    var continueIsUpNext: Bool = false
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onMarkWatched: (() -> Void)? = nil
    var onNotInterested: (() -> Void)? = nil
    var body: some View {
        contextMenuContent
    }

    @ViewBuilder
    private var contextMenuContent: some View {
        if continueProgress != nil || continueIsUpNext {
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    onOpenDetails?()
                }
            } label: {
                Label(L10n.string("action_go_to_details", fallback: "Go to details"), systemImage: "info.circle")
            }

            if let onPlayManually {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onPlayManually()
                    }
                } label: {
                    Label(L10n.string("action_play_manually", fallback: "Play manually"), systemImage: "play.fill")
                }
            }

            if let onStartFromBeginning, !continueIsUpNext {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onStartFromBeginning()
                    }
                } label: {
                    Label(L10n.string("action_start_from_beginning", fallback: "Start from beginning"), systemImage: "arrow.counterclockwise")
                }
            }

            if let onMarkWatched {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onMarkWatched()
                    }
                } label: {
                    Label(L10n.string("action_mark_watched", fallback: "Mark as Watched"), systemImage: "checkmark.circle")
                }
            }

            if let onNotInterested {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onNotInterested()
                    }
                } label: {
                    Label(L10n.string("action_not_interested", fallback: "Not Interested"), systemImage: "hand.thumbsdown")
                }
            }

            if let onRemoveFromContinueWatching {
                Button(role: .destructive) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onRemoveFromContinueWatching()
                    }
                } label: {
                    Label(L10n.string("action_remove", fallback: "Remove"), systemImage: "trash")
                }
            }
        } else {
            let inLibrary = LibraryStore.contains(metaId: meta.id, type: meta.type)
            let isItemWatched = WatchedStore.contains(meta: meta)

            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    onOpenDetails?()
                }
            } label: {
                Label(L10n.string("action_go_to_details", fallback: "Go to details"), systemImage: "info.circle")
            }

            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    toggleLibrary(currentlyInLibrary: inLibrary)
                }
            } label: {
                Label(
                    inLibrary
                        ? L10n.string("action_remove_from_library", fallback: "Remove from library")
                        : L10n.string("action_add_to_library", fallback: "Add to library"),
                    systemImage: inLibrary ? "checkmark" : "plus"
                )
            }

            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    toggleWatched()
                }
            } label: {
                Label(
                    isItemWatched
                        ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                        : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
                    systemImage: isItemWatched ? "eye.slash" : "eye"
                )
            }
        }
    }

    /// The same menu as data, for the Mac's right-click / ⌥↩ panel.
    var actions: [ContextAction] {
        var actions: [ContextAction] = []
        if continueProgress != nil || continueIsUpNext {
            if let onOpenDetails {
                actions.append(ContextAction(label: L10n.string("action_go_to_details", fallback: "Go to details"), perform: onOpenDetails))
            }
            if let onPlayManually {
                actions.append(ContextAction(label: L10n.string("action_play_manually", fallback: "Play manually"), perform: onPlayManually))
            }
            if let onStartFromBeginning, !continueIsUpNext {
                actions.append(ContextAction(label: L10n.string("action_start_from_beginning", fallback: "Start from beginning"), perform: onStartFromBeginning))
            }
            if let onMarkWatched {
                actions.append(ContextAction(label: L10n.string("action_mark_watched", fallback: "Mark as Watched"), perform: onMarkWatched))
            }
            if let onNotInterested {
                actions.append(ContextAction(label: L10n.string("action_not_interested", fallback: "Not Interested"), perform: onNotInterested))
            }
            if let onRemoveFromContinueWatching {
                actions.append(ContextAction(label: L10n.string("action_remove", fallback: "Remove"), isDestructive: true, perform: onRemoveFromContinueWatching))
            }
        } else {
            let inLibrary = LibraryStore.contains(metaId: meta.id, type: meta.type)
            let isItemWatched = WatchedStore.contains(meta: meta)
            if let onOpenDetails {
                actions.append(ContextAction(label: L10n.string("action_go_to_details", fallback: "Go to details"), perform: onOpenDetails))
            }
            actions.append(ContextAction(
                label: inLibrary
                    ? L10n.string("action_remove_from_library", fallback: "Remove from library")
                    : L10n.string("action_add_to_library", fallback: "Add to library"),
                perform: { toggleLibrary(currentlyInLibrary: inLibrary) }
            ))
            actions.append(ContextAction(
                label: isItemWatched
                    ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                    : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
                perform: { toggleWatched() }
            ))
        }
        return actions
    }

    private func toggleLibrary(currentlyInLibrary: Bool) {
        guard TraktSettingsStore.librarySourceMode != .local else {
            _ = LibraryStore.toggle(meta: meta)
            return
        }

        guard SelectedLibraryService.isSelectedAndAuthenticated else { return }

        let desiredMembership = !currentlyInLibrary
        Task {
            _ = await SelectedLibraryService.setWatchlist(
                meta,
                isInWatchlist: desiredMembership
            )
        }
    }

    private func toggleWatched() {
        let isSeries = ["series", "tv", "show", "tvshow"].contains(meta.type.lowercased())
        guard isSeries else {
            _ = WatchedStore.toggle(meta: meta)
            return
        }

        Task {
            let fullMeta = await CatalogWatchedMetadataCache.shared.fullMetadata(
                metaId: meta.id,
                type: meta.type,
                preview: meta
            ) ?? meta
            guard !Task.isCancelled else { return }
            _ = WatchedStore.toggle(meta: fullMeta)
        }
    }
}

struct TitleActionsContextMenu: ViewModifier {
    let meta: NuvioMeta
    var onOpenDetails: (() -> Void)? = nil
    var continueProgress: Double? = nil
    var continueIsUpNext: Bool = false
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onMarkWatched: (() -> Void)? = nil
    var onNotInterested: (() -> Void)? = nil
    /// The Mac's caret is on this title: ⌥↩ opens the menu.
    var macIsFocused = false

    private var menu: TitleActionsMenuContent {
        TitleActionsMenuContent(
            meta: meta,
            onOpenDetails: onOpenDetails,
            continueProgress: continueProgress,
            continueIsUpNext: continueIsUpNext,
            onPlayManually: onPlayManually,
            onStartFromBeginning: onStartFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onMarkWatched: onMarkWatched,
            onNotInterested: onNotInterested
        )
    }

    func body(content: Content) -> some View {
        content
            .contextMenu { menu }
            .macContextMenu(title: meta.name, isFocused: macIsFocused) { menu.actions }
    }
}

/// One item of a right-click or long-press menu, as data, so the Mac can
/// draw the menu in its own panel and open it from the keyboard (⌥↩).
struct ContextAction {
    let label: String
    var isDestructive = false
    let perform: () -> Void
}

extension View {
    /// A menu that right-click and ⌥↩ open on the Mac (`MacContextMenu`).
    /// Nothing on other platforms, which keep their `.contextMenu`.
    @ViewBuilder
    func macContextMenu(
        title: String,
        isFocused: Bool,
        tracksPointer: Bool = true,
        actions: @escaping () -> [ContextAction]
    ) -> some View {
        #if os(macOS)
        macContextMenuRegistration(title: title, isFocused: isFocused, tracksPointer: tracksPointer, actions: actions)
        #else
        self
        #endif
    }
}

extension View {
    func titleActionsContextMenu(
        meta: NuvioMeta,
        onOpenDetails: (() -> Void)? = nil,
        continueProgress: Double? = nil,
        continueIsUpNext: Bool = false,
        onPlayManually: (() -> Void)? = nil,
        onStartFromBeginning: (() -> Void)? = nil,
        onRemoveFromContinueWatching: (() -> Void)? = nil,
        onMarkWatched: (() -> Void)? = nil,
        onNotInterested: (() -> Void)? = nil,
        macIsFocused: Bool = false
    ) -> some View {
        modifier(
            TitleActionsContextMenu(
                meta: meta,
                onOpenDetails: onOpenDetails,
                continueProgress: continueProgress,
                continueIsUpNext: continueIsUpNext,
                onPlayManually: onPlayManually,
                onStartFromBeginning: onStartFromBeginning,
                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                onMarkWatched: onMarkWatched,
                onNotInterested: onNotInterested,
                macIsFocused: macIsFocused
            )
        )
    }
}

/// A red dot that glows and breathes, in front of "LIVE", so what is on now
/// stands out on Apple TV and the Mac (`PhoneLiveBadge` on iPhone).
struct LivePulseDot: View {
    var size: CGFloat = 12
    @State private var glowing = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: size, height: size)
            .shadow(color: .red.opacity(glowing ? 0.95 : 0.35), radius: glowing ? size * 0.7 : size * 0.2)
            .scaleEffect(glowing ? 1.15 : 0.9)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { glowing = true }
            }
    }
}

/// The Continue Watching line under a title: what is left, the next-up badge,
/// or "● LIVE" for a match under way.
struct ContinueBadgeLine: View {
    let item: ContinueWatchingItem
    let size: CGFloat
    var opacity: Double = 0.7

    var body: some View {
        if item.isFixtureLive {
            HStack(spacing: size * 0.45) {
                LivePulseDot(size: size * 0.55)
                Text(item.upNextBadgeText)
                    .font(.custom("Inter-SemiBold", size: size))
                    .foregroundColor(.white)
            }
        } else {
            CountdownBadgeText(
                countdown: item.badgeCountdown,
                text: item.isUpNextEntry ? item.upNextBadgeText : item.remainingText.uppercased()
            )
                .font(.custom("Inter-SemiBold", size: size))
                .foregroundColor(.white.opacity(opacity))
        }
    }
}
