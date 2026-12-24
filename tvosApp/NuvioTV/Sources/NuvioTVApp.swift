//
//  NuvioTVApp.swift
//  NuvioTV
//
//  Main SwiftUI app entry point with Master view coordinator
//

import SwiftUI
import AetherEngine
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif
import ImageIO
import OSLog

@main
struct NuvioTVApp: App {
    init() {
        // Match art is drawn by the app, behind `omni-fixture` addresses.
        URLProtocol.registerClass(FixtureArtURLProtocol.self)
        #if os(macOS)
        MacDiagnostics.start()
        MacDiagnostics.watchArrowKeys()
        #endif
        let totalRam = ProcessInfo.processInfo.physicalMemory
        let isLegacyDevice = totalRam <= 2_500_000_000 // <= 2.5 GB (Apple TV HD)
        let memCapacity = isLegacyDevice ? (12 * 1024 * 1024) : (32 * 1024 * 1024)
        let diskCapacity = isLegacyDevice ? (60 * 1024 * 1024) : (150 * 1024 * 1024)
        URLCache.shared.memoryCapacity = memCapacity
        URLCache.shared.diskCapacity = diskCapacity
        // Measures the connection so Play can pick a source it can carry.
        ConnectionSpeed.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            #if os(macOS)
            // The tvOS layout draws its own full-bleed backdrop, so the standard
            // title bar leaves a white strip across the top. The window is made
            // full-height in AppKit rather than with `.windowStyle` — see
            // `MacWindowConfigurator` for why. The traffic lights stay and simply
            // float over the artwork, as they do in other media apps.
            ContentView()
                .macTVCanvas()
                .ignoresSafeArea()
                // Every highlight in this app is drawn from a plain value —
                // macOS has no focus engine, so nothing here wants AppKit's
                // own ring. Left on, it draws an accent-coloured hairline
                // around whatever holds focus, which on a full-screen view is
                // a 1px blue border around the entire window.
                .focusEffectDisabledIfAvailable()
                .macFullBleedWindow()
                // A nuvio:// link (an add-on install, a title) goes to the
                // window already open; without this macOS opened a new one
                // in the background for every link.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            #else
            ContentView()
                #if os(iOS)
                // Started at launch, so downloads that finished or broke
                // while Omni was closed are picked up straight away.
                .task { _ = DownloadManager.shared }
                #endif
            #endif
        }
        #if os(macOS)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            MacTabCommands()
            MacPlayerCommands()
        }
        #endif
        #if os(iOS)
        // iOS relaunches Omni in the background when downloads finish;
        // recreating the session is what lets it deliver their results.
        .backgroundTask(.urlSession(DownloadManager.sessionIdentifier)) {
            await MainActor.run { _ = DownloadManager.shared }
        }
        #endif
    }
}

/// Temporary Home performance tracing. Enabled only by DEBUG builds so the
/// release app does not pay for the timestamps or console formatting.
enum TVHomeDebugTrace {
    #if os(tvOS)
    private static var focusObserver: NSObjectProtocol?

    /// Logs every move the focus engine makes and its heading: a direction
    /// for a press, empty when code or a default-focus rule moved it. That
    /// tells a press the app mishandled from focus pulled back programmatically.
    static func observeFocusEngine() {
        guard enabled, focusObserver == nil else { return }
        focusObserver = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            else { return }
            func describe(_ item: UIFocusItem?) -> String {
                guard let view = item as? UIView else { return item.map { "\(type(of: $0))" } ?? "nil" }
                let frame = view.convert(view.bounds, to: nil)
                return "\(type(of: view))@\(Int(frame.minX)),\(Int(frame.minY))"
            }
            log(
                "focusEngine heading=\(context.focusHeading.rawValue) "
                    + "from=\(describe(context.previouslyFocusedItem)) to=\(describe(context.nextFocusedItem))"
            )
        }
    }
    #endif

    /// Off unless the app is launched with `-OmniHomeTrace`, or the
    /// `OmniHomeTrace` default is set — which survives the app being reopened
    /// from the home screen: `xcrun simctl spawn <device> defaults write
    /// <bundle id> OmniHomeTrace -bool YES`. Writes Home's focus and scroll
    /// decisions to the unified log for simulator debugging.
    static let enabled = ProcessInfo.processInfo.arguments.contains("-OmniHomeTrace")
        || UserDefaults.standard.bool(forKey: "OmniHomeTrace")
    private static let logger = Logger(
        subsystem: "com.pyksel.nuviotvos",
        category: "TVTrace"
    )
    static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedMilliseconds(since start: UInt64) -> String {
        String(format: "%.1f", Double(now() - start) / 1_000_000)
    }

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "[TVTrace] \(message())"
        // The unified log, not just stdout: a simulator launch pipes stdout
        // through a block buffer, so lines arrive late or not at all.
        logger.notice("\(line, privacy: .public)")
    }
}

enum TVScreen {
    case login
    case profileSelection
    case main
    case details(id: String, type: String)
    case player(url: URL, meta: NuvioMeta, subtitle: String, httpHeaders: [String: String], externalSubtitles: [NuvioSubtitle], resumeFrom: Double?)
    case cloudLibrary
    /// Browse titles inside one collection folder (catalogs grouped under it).
    case collectionFolder(TVCollectionFolderItem, collectionTitle: String)
    /// All titles from a production company or network.
    case productionBrowse(MetaCompany)
    /// Movies and series associated with a TMDB person.
    case personBrowse(TmdbPersonMetadata)
}

public enum PlaybackOrigin {
    case main
    case details
    case cloudLibrary
}

private enum DetailsReturnDestination {
    case main
    case collectionFolder(TVCollectionFolderItem, collectionTitle: String)
}

enum TVTab: String, CaseIterable, Identifiable {
    case profile = "Profile"
    case home = "Home"
    case search = "Search"
    /// The IPTV programme guide.
    case guide = "Live TV"
    case library = "Library"
    case calendar = "Calendar"
    case settings = "Settings"

    var id: String { rawValue }

    /// Localized tab label (rawValue remains stable for selection identity).
    var title: String {
        switch self {
        case .profile:
            return L10n.string("settings_profiles", fallback: "Profile")
        case .home:
            return L10n.string("nav_home", fallback: "Home")
        case .search:
            return L10n.string("nav_search", fallback: "Search")
        case .guide:
            return L10n.string("nav_live_tv", fallback: "Live TV")
        case .library:
            return L10n.string("nav_library", fallback: "Library")
        case .calendar:
            return L10n.string("nav_calendar", fallback: "Calendar")
        case .settings:
            return L10n.string("nav_settings", fallback: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .profile: return "person.crop.circle"
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .guide: return "tv"
        case .library: return "rectangle.stack"
        case .calendar: return "calendar"
        case .settings: return "gearshape"
        }
    }
}

/// Main content view - entry point for the app with screen routing
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeScreen: TVScreen = .login
    #if os(iOS)
    /// The player while shrunk to the mini bar: its screen, kept so the player
    /// stays mounted (see `PhoneMiniPlayerState`) while `activeScreen` moves on.
    @State private var phoneMiniPlayback: TVScreen?
    /// The bar and its video sliding away together after the bar's X, before
    /// the slot empties.
    @State private var phoneMiniClosing = false
    #else
    /// The player while shrunk into a corner of the app (the PiP button), kept
    /// so it stays mounted and plays on while `activeScreen` moves on.
    @State private var tvMiniPlayback: TVScreen?
    #endif
    @State private var resolvedInitialScreen = false
    /// `nil` until tvOS has actually backgrounded the app, so the initial
    /// `.active` callback is never treated as a resume.
    @State private var backgroundedAt: Date?
    private static let profileSelectionBackgroundGracePeriod: TimeInterval = 10 * 60
    // Holds the who's-watching screen back until the post-sign-in profile pull
    // lands, so freshly imported profile names show instead of local stubs.
    @State private var awaitingPostLoginSync = false
    @State private var enterMainAfterPostLoginSync = false
    /// Covers the switch to a freshly picked profile until its Home is built.
    ///
    /// Home re-points every profile-scoped store, reloads its catalogs and
    /// rebuilds Continue Watching when the profile changes. Rendering through
    /// that shows rows arriving one by one under a moving focus; the Android
    /// client instead holds a full-screen loader and reveals a finished Home,
    /// which is both calmer and easier to reason about.
    @State private var isPreparingProfile = false
    @State private var profileGateTask: Task<Void, Never>?
    @State private var profileGateStartedAt: Date?
    /// Every switch shows the cover for at least this long, even when the new
    /// profile's rows are already cached and come back instantly. A cover that
    /// appears only sometimes reads as a stutter; a switch that always takes the
    /// same short beat reads as the app doing something deliberate — which is
    /// how the Android client behaves, and why its switches feel settled.
    private static let profileGateMinimumDuration: TimeInterval = 1.8
    /// Ceiling on the profile-switch cover, whatever Home ends up publishing.
    /// Long enough for Continue Watching, which Modern's hero waits on and
    /// which a Simkl or Trakt fetch can take several seconds to answer.
    private static let profileGateTimeout: TimeInterval = 10
    @State private var selectedTab: TVTab = Self.debugStartTab ?? .home
    #if os(tvOS)
    /// See the menu drawn over Details.
    @State private var isDetailsMenuParked = true
    #endif
    /// The tab to open on when launched with `-OmniDebugTab <tab>` (a `TVTab`
    /// raw value such as "Search"), so a simulator can be put on a page
    /// without a remote: `xcrun simctl launch <device> <bundle id>
    /// -OmniDebugTab Search`. Read from the arguments alone, so it never
    /// persists into a normal launch.
    private static var debugStartTab: TVTab? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-OmniDebugTab"),
              arguments.indices.contains(flag + 1) else { return nil }
        return TVTab(rawValue: arguments[flag + 1])
    }
    #if os(macOS)
    @ObservedObject private var tabCommands = MacTabCommandBus.shared
    #endif
    /// Series context for the current playback, captured at play time so the
    /// player can offer/auto-play the next episode. Empty for movies/trailers.
    @State private var playbackEpisodes: [NuvioVideo] = []
    /// Fills `playbackEpisodes` for a series resumed from a row that carries no
    /// episode guide. Cancelled when another title starts.
    @State private var loadEpisodeGuideTask: Task<Void, Never>?
    @State private var playbackCurrentEpisode: NuvioVideo?
    @State private var playbackOrigin: PlaybackOrigin = .main
    @State private var playbackDidStart = false
    @State private var reopenStreamPickerOnDetails = false
    @State private var reopenStreamPickerEpisode: NuvioVideo?
    /// Title whose liquid-glass quick-actions menu is showing (long-press on a
    /// card). Presented as an overlay over the tab view, like Details/Player.
    @State private var cardMenuMeta: NuvioMeta?
    /// Where Details opened from the quick-actions menu should return. Collection
    /// cards keep their browser in the navigation chain instead of falling Home.
    @State private var cardMenuReturnDestination: DetailsReturnDestination = .main
    /// Continue Watching entry whose quick-actions menu is showing. Held apart
    /// from `cardMenuMeta` because a resume card offers resume actions (play
    /// manually / restart / remove) rather than the generic title actions.
    @State private var continueWatchingMenuItem: ContinueWatchingItem?
    /// URL-less Continue Watching entries (for example synced progress or Next
    /// Up) resolve their stream in place instead of opening Details first.
    @State private var isResolvingContinueWatchingStream = false
    @State private var resolvingContinueWatchingItem: ContinueWatchingItem?
    @State private var continueWatchingPlaybackTask: Task<Void, Never>?
    @State private var pendingDeepLinkURL: URL?
    /// Details title to restore when leaving a production company browse.
    @State private var productionBrowseReturn: (id: String, type: String)?
    /// Details title to restore when leaving a person browse.
    @State private var personBrowseReturn: (id: String, type: String)?
    /// Titles to walk back through when Details opened Details ("More like
    /// this"). Empty means the current Details is the root of its chain and back
    /// belongs to its recorded return destination.
    @State private var detailsBackStack: [(id: String, type: String)] = []
    /// Where the root Details screen should return. This is normally Home, but
    /// a title opened from a collection must return to that collection.
    @State private var detailsReturnDestination: DetailsReturnDestination = .main
    /// Bumped only after the Details view has actually left the hierarchy.
    /// Home uses this lifecycle signal to request focus at the first moment
    /// tvOS can accept it, instead of guessing with delayed timers.
    @State private var detailsDidDisappearGeneration: UInt = 0
    @StateObject private var authManager = AuthManager()
    @StateObject private var profileViewModel = ProfileViewModel()
    @StateObject private var syncManager = NuvioSyncManager()
    // Both search screens are backed by their own view model. Only the one
    // picked by `SettingsKey.searchStyle` is rendered, but both are held here
    // so switching styles doesn't tear down and refetch the other's state.
    // They share the same recent-search storage key.
    @StateObject private var searchViewModel = SearchViewModel()
    @StateObject private var netflixSearchViewModel = NetflixSearchViewModel()
    @StateObject private var libraryViewModel = LibraryViewModel()
    // Owned here (not inside TVHomeView) so the Home catalog + focused card
    // survive the details/player push, which tears TVHomeView down. Returning
    // then restores the exact card instead of reloading and jumping to the top.
    @StateObject private var homeStore = TVHomeStore()

    private enum OnboardingMode { case full, vault }
    @State private var onboardingMode: OnboardingMode?

    private var isOnMainScreen: Bool {
        if case .main = activeScreen { return true }
        return false
    }

    var body: some View {
        ZStack {
            ProfileScopedRootBackground()

            switch activeScreen {
            case .login:
                // `.login` is also the value this state starts at, before
                // `onAppear` has read the restored session — so it must not put
                // the login screen on screen yet. `LoginView` auto-continues the
                // moment it appears for an already-authenticated user, and that
                // continuation is the *post-login* path: it re-ran the account
                // bootstrap and raised the "Syncing your account" gate on every
                // single relaunch, not just on a real sign-in.
                if resolvedInitialScreen {
                    PlatformLoginView(auth: authManager) {
                        // Successful authentication owns the initial account pull.
                        // Profile selection remains a later, deliberate switch and
                        // is no longer needed to kick-start a missed bootstrap.
                        if authManager.isAuthenticated {
                            syncManager.beginPostLoginSync()
                        }
                        withAnimation(.easeInOut(duration: 0.28)) {
                            awaitingPostLoginSync = syncManager.isPullingAccountProfiles
                            activeScreen = .profileSelection
                        }
                    }
                    .transition(.opacity)
                } else {
                    // One frame at most: `onAppear` resolves the real screen
                    // immediately, and the root background is already drawn
                    // behind this.
                    Color.clear
                }

            case .profileSelection:
                if awaitingPostLoginSync && syncManager.isPullingAccountProfiles {
                    Group {
                        #if os(iOS)
                        PhoneAccountSyncWaitView()
                        #else
                        AccountSyncWaitView()
                        #endif
                    }
                        .transition(.opacity)
                } else {
                    #if os(iOS)
                    PhoneProfilePickerView(
                        viewModel: profileViewModel,
                        accountSyncError: syncManager.profileSyncError,
                        onRetryAccountSync: {
                            syncManager.retryInitialAccountPull()
                            awaitingPostLoginSync = syncManager.isPullingAccountProfiles
                        },
                        onProfileCreated: {
                            syncManager.syncProfilesAfterLocalEdit()
                        },
                        onDeleteProfile: { profile in
                            await syncManager.deleteProfile(profile)
                        }
                    )
                        .transition(.opacity)
                        .onAppear {
                            if syncManager.profileSyncError == nil {
                                syncManager.refreshProfilesForSelectionIfNeeded()
                            }
                        }
                        .onReceive(profileViewModel.profileChosen) { _ in
                            selectedTab = Self.debugStartTab ?? .home
                            withAnimation(.easeInOut(duration: 0.28)) {
                                activeScreen = .main
                            }
                            resumePendingDeepLinkIfPossible()
                        }
                    #else
                    UserProfileView(
                        viewModel: profileViewModel,
                        accountSyncError: syncManager.profileSyncError,
                        onRetryAccountSync: {
                            syncManager.retryInitialAccountPull()
                            awaitingPostLoginSync = syncManager.isPullingAccountProfiles
                        },
                        onProfileCreated: {
                            syncManager.syncProfilesAfterLocalEdit()
                        },
                        onDeleteProfile: { profile in
                            await syncManager.deleteProfile(profile)
                        }
                    )
                        .transition(.opacity)
                        .onAppear {
                            // A failed owned bootstrap is recovered only through
                            // Retry, which re-arms the blocking gate. Do not start
                            // an ungated background pull behind the Guest card.
                            if syncManager.profileSyncError == nil {
                                syncManager.refreshProfilesForSelectionIfNeeded()
                            }
                        }
                        // Navigate only on an explicit pick. Listening to
                        // $activeProfile here would auto-enter a profile the
                        // moment the sync refreshes it mid-selection.
                        .onReceive(profileViewModel.profileChosen) { _ in
                            selectedTab = Self.debugStartTab ?? .home
                            beginProfileGate()
                            withAnimation(.easeInOut(duration: 0.28)) {
                                activeScreen = .main
                            }
                            resumePendingDeepLinkIfPossible()
                        }
                    #endif
                }

            case .main, .details, .player, .cloudLibrary, .collectionFolder, .productionBrowse, .personBrowse:
                // The tab view (Home included) stays mounted for the whole
                // session; Details and Player are presented as overlays on TOP
                // of it rather than replacing it. Returning therefore leaves
                // Home exactly as the user left it -- same scroll, same focused
                // card (tvOS focus memory) -- instead of rebuilding it from
                // scratch and snapping back to the first card.
                appContainer
                    // Out of the focus engine's reach while onboarding is up.
                    .disabled(onboardingMode != nil)
                    .transition(.opacity)
            }

            // First run on this device, or Settings → Sync Passphrase.
            if let mode = onboardingMode {
                OnboardingView(isSignedIn: authManager.isAuthenticated, vaultOnly: mode == .vault) {
                    withAnimation(.easeInOut(duration: 0.28)) { onboardingMode = nil }
                }
                .transition(.opacity)
                .zIndex(100)
            }
        }
        // Once per device, the first time it reaches Home.
        .onChange(of: isOnMainScreen, initial: true) { _, onMain in
            guard onMain, onboardingMode == nil, !OnboardingState.isDone else { return }
            withAnimation(.easeInOut(duration: 0.28)) { onboardingMode = .full }
        }
        #if !os(iOS)
        // Collections picked in Add Profile, else a new kids profile's
        // starter set, the first time that profile reaches Home (the iPhone
        // does this in PhoneMainTabView).
        .task(id: isOnMainScreen ? profileViewModel.activeProfile?.id : nil) {
            guard isOnMainScreen, profileViewModel.activeProfile != nil else { return }
            // Each IPTV subscription's end date, and the reminders before it.
            Task { await IPTVSourceInfoService.refreshAll() }
            CollectionArtPrefetch.start()
            await CommunityCollections.installPendingIfNeeded()
            #if OMNI_X
            guard ProfileSettings.current.bool(forKey: SettingsKey.kidsProfile) else { return }
            await CommunityCollections.seedKidsProfileIfNeeded()
            #else
            // Omni's defaults: always there on a new profile; the viewer can
            // turn them off or remove them like any other collection.
            await CuratedLibrary.installCollectionsIfNeeded()
            #endif
        }
        #endif
        #if os(iOS)
        // A collection's "Add a TMDB Key" and the like: the Settings tab.
        .onReceive(NotificationCenter.default.publisher(for: SettingsDeepLink.notification)) { _ in
            if isNestedPage {
                chooseTabOverNestedPage(.settings)
            } else {
                PhoneTabBarState.shared.tabRequests.send(.settings)
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: OnboardingState.openVaultNotification)) { _ in
            withAnimation(.easeInOut(duration: 0.28)) { onboardingMode = .vault }
        }
        // Resolve every @AppStorage in the app against the active profile's
        // settings suite, so each profile keeps its own theme, layout, playback
        // preferences, etc. Falls back to the shared store before a profile is picked.
        .defaultAppStorage(ProfileSettings.store(for: profileViewModel.activeProfile?.id))
        #if os(macOS)
        // ⌘1/⌘2 arrive on the Scene's commands, which cannot reach this view's
        // state directly, so they are relayed through the shared bus.
        .onChange(of: selectedTab, initial: true) { _, tab in
            MacTabState.shared.current = tab
        }
        .onChange(of: tabCommands.requestedTab) { _, requested in
            guard let requested else { return }
            tabCommands.requestedTab = nil
            // Profile is a row in the menu but not a tab: macOS fences the
            // profile page out of the `TabView`, so selecting it would leave
            // the window on a tag with nothing behind it. It switches profiles
            // instead, which is what the tvOS tab does when chosen.
            if requested == .profile {
                MacDiagnostics.log("tab.request profile screen=\(activeScreen)")
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    profileViewModel.activeProfile = nil
                    activeScreen = .profileSelection
                }
                return
            }
            selectedTab = requested
            MacDiagnostics.log("tab.request \(requested.rawValue) screen=\(activeScreen)")
            // Switching tabs from the menu changed the tab underneath a details
            // screen that was still covering it, so nothing appeared to happen.
            // Picking a tab is a jump rather than a step back, so abandon the
            // whole details chain instead of unwinding it — but leave the
            // player alone, since a tab shortcut should not kill playback.
            guard !isPlayerActive else { return }
            detailsBackStack.removeAll()
            detailsReturnDestination = .main
            if case .main = activeScreen { return }
            withAnimation(.easeInOut(duration: 0.24)) {
                activeScreen = .main
            }
        }
        // A selection carried over from a build that still had Search/Library/
        // Calendar would match no tab at all and render an empty TabView.
        .onAppear {
            if !MacTabCommandBus.availableTabs.contains(selectedTab) {
                selectedTab = .home
            }
        }
        .onChange(of: selectedTab) { _, tab in
            if !MacTabCommandBus.availableTabs.contains(tab) {
                selectedTab = .home
            }
        }
        #endif
        // The last IPTV source removed takes the Live TV tab with it.
        .onReceive(IPTVAvailability.shared.$hasSources) { has in
            if !has, selectedTab == .guide { selectedTab = .home }
        }
        // Apply selected app language (locale + L10n catalog) and refresh UI on change.
        .appliesAppLocale()
        .onChange(of: profileViewModel.activeProfile?.id) { _, _ in
            AppLocaleManager.shared.reloadFromProfileStore()
        }
        // Keep the profile cover up until the progressive catalog stream has
        // finished. Revealing Home when its first row arrived let the user page
        // that row while later catalog updates were still replacing it; if a
        // focused, paged-in card disappeared during the replacement, tvOS moved
        // focus to the row above. `hasLoaded` flips only after the final tree is
        // published, so the first interactive frame is stable.
        .onChange(of: homeStore.hasLoaded) { _, _ in
            guard isPreparingProfile, isHomeReadyToReveal else { return }
            profileGateContentReady()
        }
        // Modern opens on its hero: the cover also waits for the carousel.
        .onChange(of: homeStore.isHeroSettled) { _, _ in
            guard isPreparingProfile, isHomeReadyToReveal else { return }
            profileGateContentReady()
        }
        .onChange(of: homeStore.sections.isEmpty) { _, _ in
            guard isPreparingProfile, isHomeReadyToReveal else { return }
            profileGateContentReady()
        }
        // Backing out of the switch must not leave the cover behind.
        .onChange(of: isOnProfileSelection) { _, isSelecting in
            if isSelecting, isPreparingProfile {
                liftProfileGate()
            }
        }
        .background(Color.black.ignoresSafeArea())
        // Safety net for the Menu button while an overlay is up. During the
        // overlay's insert animation focus is briefly in limbo (the tab view is
        // disabled, the overlay hasn't taken focus yet); a Menu press then finds
        // no `.onExitCommand` handler and tvOS quits the app. This root handler
        // catches those stray presses and dismisses the overlay instead. When
        // focus is settled inside Details/Player their own handler fires first,
        // so this only kicks in for the in-between frames. No handler is attached
        // on Home, so Menu there keeps its normal tab-level behaviour.
        .onExitCommand(perform: isOverlayPresented ? dismissOverlay : nil)
        .onOpenURL(perform: handleDeepLink)
        // Another title picked inside the player (a match from the grid under
        // the iPhone's portrait player): played the way a card is.
        .onReceive(NotificationCenter.default.publisher(for: RelatedMatches.playNotification)) { note in
            guard let meta = note.object as? NuvioMeta else { return }
            resumePlayback(ContinueWatchingItem(
                meta: meta, streamUrl: "", position: 0, duration: 1, lastWatchedAt: Date()
            ))
        }
        #if os(iOS) || os(macOS)
        // Handoff from the other device: what was playing there.
        .onContinueUserActivity(WatchingHandoff.activityType) { activity in
            if let url = WatchingHandoff.deepLink(for: activity) { handleDeepLink(url) }
        }
        #endif
        .onAppear {
            syncManager.attach(authManager: authManager, profileViewModel: profileViewModel)
            ICloudSettingsSyncManager.shared.start()
            #if os(tvOS)
            TVHomeDebugTrace.observeFocusEngine()
            #endif
            setupPictureInPicture()
            CommunityCollections.tokenProvider = { [authManager] in
                await authManager.validSessionForSync()?.accessToken
            }
            #if os(iOS)
            PhoneMiniPlayerState.shared.minimize = { minimizePhonePlayer() }
            PhoneMiniPlayerState.shared.expand = { expandPhoneMiniPlayer() }
            PhoneMiniPlayerState.shared.close = { closePhoneMiniPlayer() }
            #else
            PlayerMiniWindowState.shared.minimize = { minimizeTVPlayer() }
            #endif
            guard !resolvedInitialScreen else { return }
            resolvedInitialScreen = true
            // Skip the login gate if a session was restored or the user has
            // previously chosen to continue without an account.
            if !authManager.shouldShowLoginGate {
                // Auto-select-last-profile (Settings → Profile) skips the
                // who's-watching stop on launch; navigation is otherwise
                // driven only by an explicit pick via `profileChosen`.
                let autoSelectLast = ProfileSettings.current.object(
                    forKey: SettingsKey.profileAutoSelectLast
                ) as? Bool ?? true
                // Signed in with the startup pull still running, so real
                // profiles are expected to land shortly and the local
                // placeholder must not be mistaken for the account.
                let awaitingRealProfiles = authManager.isAuthenticated
                    && AuthConfig.isConfigured
                    && syncManager.isPullingAccountProfiles
                if awaitingRealProfiles, hasOnlyLocalGuestPlaceholder {
                    // Nothing real to show or enter yet — a restored Keychain
                    // session can outlive missing/corrupt local profile data.
                    // Gate that startup pull exactly like a fresh login instead
                    // of auto-entering the local Guest.
                    awaitingPostLoginSync = true
                    enterMainAfterPostLoginSync = autoSelectLast
                    activeScreen = .profileSelection
                } else if autoSelectLast,
                          let activeProfile = profileViewModel.activeProfile,
                          !activeProfile.isPinProtected,
                          !(awaitingRealProfiles && isGuestPlaceholder(activeProfile)) {
                    beginProfileGate()
                    activeScreen = .main
                    resumePendingDeepLinkIfPossible()
                } else {
                    // Profiles are already on disk, so the picker can be shown
                    // right away and refreshes itself when the pull lands. This
                    // is the ordinary cold launch: waiting behind the sync
                    // screen every time taught nothing the picker didn't
                    // already know.
                    activeScreen = .profileSelection
                }
            }
        }
        .onReceive(authManager.$authState) { state in
            syncManager.authStateChanged(state)
            if state == .signedOut, profileViewModel.activeProfile?.id != "guest" {
                profileViewModel.resetForSignedOut()
            }
        }
        .onReceive(syncManager.$isPullingAccountProfiles) { pulling in
            if !pulling, awaitingPostLoginSync {
                let shouldEnterMain: Bool = enterMainAfterPostLoginSync
                    && authManager.isAuthenticated
                    && syncManager.profileSyncError == nil
                    && profileViewModel.activeProfile?.id != "guest"
                    && profileViewModel.activeProfile?.isPinProtected != true
                withAnimation(.easeInOut(duration: 0.28)) {
                    awaitingPostLoginSync = false
                    enterMainAfterPostLoginSync = false
                    if shouldEnterMain {
                        beginProfileGate()
                        activeScreen = .main
                        resumePendingDeepLinkIfPossible()
                    }
                }
            }
        }
        .onReceive(profileViewModel.$activeProfile) { profile in
            syncManager.activeProfileChanged(profile)
            guard profile != nil else { return }
            SMBServerStore.shared.reload()
            JellyfinServerStore.shared.reload()
            Task(priority: .utility) {
                await SMBSessionManager.shared.connectAll()
                await JellyfinSessionManager.shared.connectAll()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                backgroundedAt = Date()
                #if os(iOS) || os(macOS)
                WidgetTheme.publishFromSettings()
                #endif
            case .active:
                syncManager.refreshAccountIfIdle()
                presentProfileSelectionAfterBackgroundIfNeeded()
                #if os(iOS) || os(macOS)
                EpisodeReminders.installDelegate()
                Task { await EpisodeReminders.refresh() }
                // Reminders set on another device, the Apple TV's above all.
                Task { await MatchReminders.shared.sync() }
                #endif
                #if os(iOS)
                DownloadLiveActivity.shared.start()
                #endif
                #if os(iOS) || os(macOS)
                WidgetTheme.publishFromSettings()
                #endif
            default:
                break
            }
        }
    }

    /// Mirrors the cold-start profile decision when returning to the foreground.
    /// Normally, the who's-watching screen appears after a ten-minute background
    /// grace period. When remembering the last profile is disabled, the profile
    /// setting can instead require a choice on every return.
    private func presentProfileSelectionAfterBackgroundIfNeeded() {
        guard let backgroundedAt else { return }
        self.backgroundedAt = nil
        guard resolvedInitialScreen, !isOnProfileSelection else { return }
        if case .login = activeScreen { return }

        let autoSelectLast = ProfileSettings.current.object(
            forKey: SettingsKey.profileAutoSelectLast
        ) as? Bool ?? true
        let requireSelectionOnEveryReturn = ProfileSettings.current.object(
            forKey: SettingsKey.profileRequireSelectionAfterBackground
        ) as? Bool ?? false
        let hasExceededGracePeriod = Date().timeIntervalSince(backgroundedAt)
            >= Self.profileSelectionBackgroundGracePeriod
        let shouldRequireSelection = hasExceededGracePeriod
            || (!autoSelectLast && requireSelectionOnEveryReturn)
        guard shouldRequireSelection else { return }
        guard !(autoSelectLast && profileViewModel.activeProfile?.isPinProtected == false) else {
            return
        }

        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        isResolvingContinueWatchingStream = false
        cardMenuMeta = nil
        continueWatchingMenuItem = nil
        withAnimation(.easeInOut(duration: 0.28)) {
            activeScreen = .profileSelection
        }
    }

    /// Whether Details, Player, or the card quick-actions menu is currently
    /// covering the tab view (drives `.disabled` and the Menu-button safety net).
    /// True when the profile list on disk holds nothing but the fresh-install
    /// placeholder, so there is no real profile to show or enter.
    ///
    /// This deliberately asks about the *list*, not about `activeProfile`. Having
    /// no active profile is the ordinary state on a cold launch — nothing has
    /// been picked yet — and blocking the who's-watching screen behind the
    /// account-sync gate for it made every relaunch wait on a pull whose result
    /// the picker was already showing from disk.
    private var hasOnlyLocalGuestPlaceholder: Bool {
        profileViewModel.profiles.allSatisfy(isGuestPlaceholder)
    }

    /// The placeholder profile a fresh install seeds, which account sync
    /// replaces with the real primary profile.
    private func isGuestPlaceholder(_ profile: Profile) -> Bool {
        if profile.id == "guest" { return true }
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.id == "1" && !profile.isAdmin && profile.avatarId.isEmpty
            && name == "nuvio guest"
    }

    private var isOverlayPresented: Bool {
        if isResolvingContinueWatchingStream { return true }
        return fullScreenOverlayPresented
    }

    /// Full-screen overlays already hide Home with alpha zero. Propagating
    /// `.disabled` through that hidden tree changes `isEnabled` for every
    /// resident card and forces the shelves to lay themselves out again while
    /// Details is entering. Keep the environment lock for visible menus, where
    /// Home still needs to stay on screen but must not receive focus.
    private var shouldDisableHomeContent: Bool {
        isOverlayPresented && !fullScreenOverlayPresented
    }

    /// Details/Player fully replace Home, so the tab view fades to black under
    /// them. The card quick-actions menu is deliberately excluded — it keeps Home
    /// visible behind its glass panel.
    /// The player takes the whole screen and has its own key handling; the
    /// macOS menu stays out of it.
    private var isPlayerActive: Bool {
        if case .player = activeScreen { return true }
        return false
    }

    /// The player's slot: the full-screen player, or on iPhone the one shrunk
    /// to the mini bar. One slot for both, so shrinking and expanding keep the
    /// same player rather than starting it again.
    private var playerSlotScreen: TVScreen? {
        if case .player = activeScreen { return activeScreen }
        #if os(iOS)
        return phoneMiniPlayback
        #else
        return tvMiniPlayback
        #endif
    }

    #if !os(iOS)
    /// The PiP button: the player goes to the corner and the screen it was
    /// opened from comes back, to browse while it plays.
    private func minimizeTVPlayer() {
        guard case let .player(_, meta, subtitle, _, _, _) = activeScreen else { return }
        withAnimation(PlayerMiniWindowState.motion) {
            tvMiniPlayback = activeScreen
            PlayerMiniWindowState.shared.isMini = true
        }
        dismissPlayer(meta: meta, subtitle: subtitle)
    }

    private func expandTVMiniPlayer() {
        guard let playback = tvMiniPlayback else { return }
        withAnimation(PlayerMiniWindowState.motion) {
            activeScreen = playback
            tvMiniPlayback = nil
            PlayerMiniWindowState.shared.isMini = false
        }
    }

    /// Ends playback: the player tears down as it does from its own close.
    private func closeTVMiniPlayer() {
        guard tvMiniPlayback != nil else { return }
        withAnimation(.easeIn(duration: 0.2)) {
            tvMiniPlayback = nil
            PlayerMiniWindowState.shared.isMini = false
        }
    }
    #endif

    /// The player is done with the screen: back to where it was opened from,
    /// or, from the corner, simply gone — the viewer is elsewhere by then.
    private func leavePlayer(meta: NuvioMeta, subtitle: String) {
        #if !os(iOS)
        if tvMiniPlayback != nil {
            closeTVMiniPlayer()
            return
        }
        #endif
        dismissPlayer(meta: meta, subtitle: subtitle)
    }

    #if os(iOS)
    /// Above the tab bar on the tabs; near the bottom edge over other screens.
    private var phoneMiniBarBottomInset: CGFloat {
        if case .main = activeScreen { return 82 }
        return 8
    }

    private func minimizePhonePlayer() {
        guard case let .player(_, meta, subtitle, _, _, _) = activeScreen else { return }
        PhoneOrientation.request(.portrait)
        phoneMiniPlayback = activeScreen
        PhoneMiniPlayerState.shared.isMini = true
        dismissPlayer(meta: meta, subtitle: subtitle)
    }

    private func expandPhoneMiniPlayer() {
        guard let playback = phoneMiniPlayback, !phoneMiniClosing else { return }
        withAnimation(PhoneMiniPlayerState.motion) {
            activeScreen = playback
            phoneMiniPlayback = nil
            PhoneMiniPlayerState.shared.isMini = false
        }
    }

    /// Closing from the bar ends playback: the bar and its video slide off
    /// together as one piece, then the slot empties and the player tears
    /// down as it does from its own X. Emptying it straight away let the bar
    /// slide while the video only faded where it stood.
    private func closePhoneMiniPlayer() {
        guard phoneMiniPlayback != nil, !phoneMiniClosing else { return }
        withAnimation(.easeIn(duration: 0.22)) {
            phoneMiniClosing = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                phoneMiniPlayback = nil
                PhoneMiniPlayerState.shared.isMini = false
                phoneMiniClosing = false
            }
        }
    }

    /// How far the bar and its video drop while closing.
    private var phoneMiniCloseOffset: CGFloat { phoneMiniClosing ? 160 : 0 }
    #endif

    /// A page opened over the tabs, which keeps the menu (Apple TV, Mac) or
    /// the folded tab bar (iPhone) over it; not the player.
    private var isNestedPage: Bool {
        switch activeScreen {
        case .details, .cloudLibrary, .collectionFolder, .productionBrowse, .personBrowse: return true
        default: return false
        }
    }

    private var fullScreenOverlayPresented: Bool {
        if isResolvingContinueWatchingStream { return true }
        switch activeScreen {
        case .details, .player, .cloudLibrary, .collectionFolder, .productionBrowse, .personBrowse: return true
        default: return false
        }
    }

    /// Keep a collection browser mounted beneath the Details chain it opened.
    /// Its loaded rows, horizontal positions, focus memory, and watched badges
    /// then survive the round trip instead of being rebuilt on every Back press.
    private var presentedCollectionFolder: (
        folder: TVCollectionFolderItem,
        collectionTitle: String
    )? {
        if case let .collectionFolder(folder, collectionTitle) = activeScreen {
            return (folder, collectionTitle)
        }

        switch activeScreen {
        case .details, .player, .productionBrowse, .personBrowse:
            if case let .collectionFolder(folder, collectionTitle) = detailsReturnDestination {
                return (folder, collectionTitle)
            }
        default:
            break
        }
        return nil
    }

    private var isCollectionFolderActive: Bool {
        if case .collectionFolder = activeScreen { return true }
        return false
    }

    /// Dismisses the current overlay to the same destination its own back action
    /// would (Player returns to Details for series/trailers, otherwise Home).
    /// Used only by the root Menu-button safety net; changing `activeScreen`
    /// tears the overlay down, so Player's `onDisappear` cleanup still runs.
    #if os(iOS)
    /// Which nested page is up, so its bar starts folded.
    private var nestedPageKey: String {
        switch activeScreen {
        case let .details(id, type): return "details|\(type)|\(id)"
        default: return String(describing: activeScreen).prefix(80).description
        }
    }

    private func chooseTabOverNestedPage(_ tab: TVTab) {
        detailsBackStack.removeAll()
        detailsReturnDestination = .main
        withAnimation(.easeInOut(duration: 0.24)) {
            activeScreen = .main
        }
        PhoneTabBarState.shared.tabRequests.send(tab)
    }
    #endif

    #if os(tvOS)
    /// A tab chosen from the menu over a nested page: a jump, not a step
    /// back, so the whole chain goes, as on the Mac. Profile switches
    /// profiles through the tab view's own handling instead.
    private func chooseTabOverDetails(_ tab: TVTab) {
        selectedTab = tab
        guard tab != .profile else { return }
        detailsBackStack.removeAll()
        detailsReturnDestination = .main
        withAnimation(.easeInOut(duration: 0.24)) {
            activeScreen = .main
        }
    }
    #endif

    private func dismissOverlay() {
        if isResolvingContinueWatchingStream {
            PlaybackStartupTiming.cancel()
            continueWatchingPlaybackTask?.cancel()
            continueWatchingPlaybackTask = nil
            resolvingContinueWatchingItem = nil
            isResolvingContinueWatchingStream = false
            return
        }
        switch activeScreen {
        case .details:
            leaveDetails()
        case let .player(_, meta, subtitle, _, _, _):
            dismissPlayer(meta: meta, subtitle: subtitle)
        case .cloudLibrary, .collectionFolder:
            withAnimation(.easeInOut(duration: 0.24)) {
                activeScreen = .main
            }
        case .productionBrowse:
            withAnimation(.easeInOut(duration: 0.24)) {
                if let ret = productionBrowseReturn {
                    activeScreen = .details(id: ret.id, type: ret.type)
                } else {
                    activeScreen = .main
                }
                productionBrowseReturn = nil
            }
        case .personBrowse:
            withAnimation(.easeInOut(duration: 0.24)) {
                if let ret = personBrowseReturn {
                    activeScreen = .details(id: ret.id, type: ret.type)
                } else {
                    activeScreen = .main
                }
                personBrowseReturn = nil
            }
        default:
            break
        }
    }

    /// Backs out of Details to the title it was opened from (a "More like this"
    /// chain), or to the screen that opened the root Details.
    private func leaveDetails() {
        #if os(iOS)
        // Clear now rather than once the page has faded: the tab's own bar
        // and its back-to-top arrow are live again from this moment.
        if detailsBackStack.isEmpty, case .main = detailsReturnDestination {
            PhoneTabBarState.shared.nestedPageActive = false
            PhoneTabBarState.shared.nestedScrolledFar = false
        }
        #endif
        TVHomeDebugTrace.log(
            "details.leave backStackRemaining=\(detailsBackStack.count) returnDest=\(detailsReturnDestination)"
        )
        withAnimation(.easeInOut(duration: 0.24)) {
            if let previous = detailsBackStack.popLast() {
                activeScreen = .details(id: previous.id, type: previous.type)
            } else {
                switch detailsReturnDestination {
                case .main:
                    activeScreen = .main
                case let .collectionFolder(folder, collectionTitle):
                    activeScreen = .collectionFolder(folder, collectionTitle: collectionTitle)
                }
                detailsReturnDestination = .main
            }
        }
    }

    /// Opens Details as a fresh navigation (Home, search, a card menu, a deep
    /// link). Any "More like this" chain belongs to the flow being left, so the
    /// back stack starts empty and back from here returns to Home.
    private func openDetailsRoot(
        id: String,
        type: String,
        returnDestination: DetailsReturnDestination = .main
    ) {
        TVHomeDebugTrace.log(
            "details.open.root id=\(id) type=\(type) returnDest=\(returnDestination)"
        )
        detailsBackStack.removeAll()
        detailsReturnDestination = returnDestination
        activeScreen = .details(id: id, type: type)
    }

    /// Handles Top Shelf, `nuvio://` / `nuvio-tv://` title open, and
    /// `stremio://` add-on install deep links. Deferred while login/profile gate
    /// is up so Top Shelf cold-launch still works.
    private func handleDeepLink(_ url: URL) {
        let scheme = (url.scheme ?? "").lowercased()

        // stremio://host/path/manifest.json → install add-on
        if scheme == "stremio" {
            handleStremioInstallDeepLink(url)
            return
        }

        // nuvio://meta?type=&id=  |  nuvio-tv://details?…  |  nuvio-tv://continue-watching?…
        // Also accepts com.nuvio.app.tv and path-style /meta/… /details/…
        // Plus this edition's own scheme (its bundle id), which Top Shelf
        // and the widgets use so the right edition opens.
        guard ["nuvio", "nuvio-tv", "com.nuvio.app.tv", omniAppURLScheme].contains(scheme) else { return }

        // Infuse returns here after its player closes. Keep this before the
        // generic id guard: callback URLs intentionally carry only a session
        // UUID, not a title id.
        if let callback = ExternalPlaybackCallback.parse(url) {
            switch activeScreen {
            case .login, .profileSelection:
                pendingDeepLinkURL = url
            default:
                handleExternalPlaybackCallback(callback)
            }
            return
        }

        switch activeScreen {
        case .login, .profileSelection:
            pendingDeepLinkURL = url
            return
        default:
            break
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = (url.host ?? "").lowercased()
        let pathParts = url.path.split(separator: "/").map(String.init)

        // Install: nuvio://addon?url=… or nuvio://install?manifest=…
        if host == "addon" || host == "install" || pathParts.first == "addon" {
            let manifest = components?.queryItems?.first(where: {
                $0.name == "url" || $0.name == "manifest"
            })?.value
            if let manifest, CommunityAddonCatalog.install(manifestURL: manifest) {
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .settings
                }
            }
            return
        }

        let id = components?.queryItems?.first(where: { $0.name == "id" })?.value
            ?? pathParts.dropFirst().first
        guard let id, !id.isEmpty else { return }
        let type = components?.queryItems?.first(where: { $0.name == "type" })?.value
            ?? (pathParts.count >= 3 ? pathParts[1] : nil)
            ?? "movie"

        if host == "continue-watching" || pathParts.first == "continue-watching",
           let item = ContinueWatchingStore.item(for: id) {
            resumePlayback(item)
            return
        }

        withAnimation(.easeInOut(duration: 0.28)) {
            openDetailsRoot(id: id, type: type)
        }
    }

    private func handleExternalPlaybackCallback(_ callback: ExternalPlaybackCallback) {
        let profileID = profileViewModel.activeProfile?.id ?? WatchedStore.activeProfileId
        guard let session = ExternalPlaybackSessionStore.consume(id: callback.id, profileID: profileID) else {
            return
        }
        // An Infuse error callback means the handoff failed. Consuming the
        // session still makes retries/idempotent duplicate callbacks harmless.
        guard !callback.isError else { return }

        let duration = session.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let progress = callback.progress ?? callback.position.flatMap { position in
            guard let duration, position.isFinite, position >= 0 else { return nil }
            return position / duration
        }
        guard let progress, progress.isFinite, (0...1).contains(progress) else { return }

        let isEpisode = session.meta.isSeries && session.season != nil && session.episode != nil
        guard !session.meta.isSeries || isEpisode else { return }

        if RemoteTrackingState.isProgressSourceAuthenticated {
            // Keep the provider-backed path aligned with built-in playback:
            // optimistic local state plus one pause/stop report. A zero
            // fraction is an Infuse close-before-play signal, not playback.
            if progress > 0 {
                let reportDuration = duration ?? 100
                let reportPosition = duration.map { $0 * progress } ?? (100 * progress)
                let action: TraktScrobbleAction = progress >= WatchProgressLedger.completionFraction
                    ? .stop
                    : .pause
                let store = ProfileSettings.current
                if let duration {
                    TraktProgressService.recordLocalPlayback(
                        meta: session.meta,
                        position: reportPosition,
                        duration: duration,
                        season: session.season,
                        episode: session.episode,
                        notify: action == .stop
                    )
                }
                Task {
                    _ = await TraktProgressService.reportPlayback(
                        meta: session.meta,
                        position: reportPosition,
                        duration: reportDuration,
                        season: session.season,
                        episode: session.episode,
                        action: action,
                        store: store
                    )
                }
            }
            if progress >= WatchProgressLedger.completionFraction {
                _ = WatchedStore.markWatched(
                    session.meta,
                    season: session.season,
                    episode: session.episode
                )
            }
            return
        }

        if progress >= WatchProgressLedger.completionFraction {
            if let duration {
                ContinueWatchingStore.markPlaybackCompleted(
                    meta: session.meta,
                    duration: duration,
                    season: session.season,
                    episode: session.episode
                )
            }
            _ = WatchedStore.markWatched(
                session.meta,
                season: session.season,
                episode: session.episode
            )
        } else if let duration, progress > 0 {
            ContinueWatchingStore.save(
                meta: session.meta,
                streamUrl: session.sourceURL,
                position: duration * progress,
                duration: duration,
                season: session.season,
                episode: session.episode
            )
        }
    }

    /// Whether a remembered "stream" is something the player can open.
    ///
    /// A Continue Watching row carries whatever URL was recorded against it,
    /// and that is not always media: a row imported from Stremio can hold
    /// `stremio:///detail/series/tt…`, its own deep link for the title. Handed
    /// to the player that opens a session, fails, and retries across both
    /// engines — six attempts in two seconds, from one press of Play:
    ///
    ///     mpv.error [stream] No protocol handler found to open URL stremio:///detail/series/tt1043813
    ///     phase=error("… Demuxer: open failed (Protocol not found)")
    ///
    /// An app deep link is never a stream, and treating it as "nothing stored"
    /// sends the press down the path that resolves a real one.
    static func isPlayableStreamURL(_ raw: String) -> Bool {
        guard let scheme = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?
            .scheme?.lowercased() else { return false }
        // Named, rather than an allowlist of media schemes: the engines open a
        // long tail of protocols and a list would quietly break one of them.
        return !["stremio", "nuvio", "omni"].contains(scheme)
    }

    /// `stremio://…/manifest.json` installs the add-on (same as pasting the URL).
    private func handleStremioInstallDeepLink(_ url: URL) {
        switch activeScreen {
        case .login, .profileSelection:
            pendingDeepLinkURL = url
            return
        default:
            break
        }
        let raw = url.absoluteString
        let ok = CommunityAddonCatalog.install(manifestURL: raw)
        if ok {
            withAnimation(.easeInOut(duration: 0.28)) {
                selectedTab = .settings
            }
        }
    }

    /// A Top Shelf action can launch the app before authentication/profile
    /// routing has finished. Preserve it through that gate, then consume it on
    /// the next main-actor turn after the active profile has been installed.
    private func resumePendingDeepLinkIfPossible() {
        guard pendingDeepLinkURL != nil else { return }
        Task { @MainActor in
            await Task.yield()
            guard let url = pendingDeepLinkURL else { return }
            pendingDeepLinkURL = nil
            handleDeepLink(url)
        }
    }

    /// Rows loaded and, on the TV and Mac, the hero settled too.
    private var isHomeReadyToReveal: Bool {
        #if os(iOS)
        return homeStore.hasLoaded
        #else
        // A hero that holds focus only needs the first rows under it; the
        // rest fill in below without moving focus.
        guard homeStore.isHeroSettled else { return false }
        return homeStore.hasLoaded || (homeStore.heroHoldsFocus && !homeStore.sections.isEmpty)
        #endif
    }

    private var isOnProfileSelection: Bool {
        if case .profileSelection = activeScreen { return true }
        return false
    }

    /// Covers Home while the picked profile's stores are re-pointed and its rows
    /// rebuilt, so the user waits once instead of watching Home assemble itself.
    ///
    /// The deadline is the important part: the gate lifts on Home's first
    /// sections, but a profile with no catalogs never publishes any, and a cover
    /// that outlives its own condition is worse than no cover at all.
    private func beginProfileGate() {
        profileGateTask?.cancel()
        isPreparingProfile = true
        profileGateStartedAt = Date()
        profileGateTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.profileGateTimeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            liftProfileGate()
        }
    }

    /// Home has rows for the new profile. Hold the cover for the remainder of the
    /// minimum anyway: a cached profile publishes within a frame, and lifting
    /// then would flash the cover rather than show it.
    private func profileGateContentReady() {
        guard isPreparingProfile else { return }
        let elapsed = Date().timeIntervalSince(profileGateStartedAt ?? Date())
        let remaining = max(0, Self.profileGateMinimumDuration - elapsed)
        profileGateTask?.cancel()
        profileGateTask = Task { @MainActor in
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            liftProfileGate()
        }
    }

    /// Unconditional: used by the deadline and by backing out, where the minimum
    /// no longer means anything.
    private func liftProfileGate() {
        profileGateTask?.cancel()
        profileGateTask = nil
        #if os(macOS)
        if isPreparingProfile {
            MacDiagnostics.log(
                "profileGate.lift ms=" + String(Int(Date().timeIntervalSince(profileGateStartedAt ?? Date()) * 1000))
                    + " rows=" + String(homeStore.hasLoaded) + " hero=" + String(homeStore.isHeroSettled)
            )
        }
        #endif
        profileGateStartedAt = nil
        guard isPreparingProfile else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            isPreparingProfile = false
        }
    }

    /// Routes a chosen stream either to an installed external player (per the
    /// External Player setting) or the built-in mpv player. Trailers always use
    /// the built-in player since they are YouTube-resolved. If the external app
    /// isn't installed / declines to open, playback falls back to the built-in
    /// player so the user is never left on a dead end.
    /// Ordered episodes + the currently-resuming one for a Continue Watching /
    /// Next Up item, so Home-launched playback can also auto-advance.
    private static func episodeContext(for item: ContinueWatchingItem) -> (episodes: [NuvioVideo], current: NuvioVideo?) {
        guard item.meta.isSeries, let videos = item.meta.videos, !videos.isEmpty else { return ([], nil) }
        let sorted = videos.sorted {
            (seasonSortKey($0.season), $0.episode) < (seasonSortKey($1.season), $1.episode)
        }
        let numbers = item.episodeNumbers
        let current = sorted.first { $0.season == numbers?.season && $0.episode == numbers?.episode }
        return (sorted, current)
    }

    private static func resumePosition(for item: ContinueWatchingItem) -> Double? {
        let currentItem: ContinueWatchingItem
        if RemoteTrackingState.isProgressSourceAuthenticated,
           let latest = TraktProgressService.currentContinueWatchingItem(for: item.meta) {
            currentItem = latest
        } else {
            currentItem = item
        }

        if currentItem.meta.isSeries {
            // A Trakt card already carries the exact remote episode position.
            // Looking it up in Nuvio Sync's separate episode ledger can return
            // an older checkpoint for the same episode (or no checkpoint at
            // all), so never cross the two progress sources here.
            if RemoteTrackingState.isProgressSourceAuthenticated {
                return currentItem.isUpNextEntry ? nil : currentItem.resumePosition
            }
            guard let numbers = currentItem.episodeNumbers else { return nil }
            let episodeId = currentItem.meta.videos?.first {
                $0.season == numbers.season && $0.episode == numbers.episode
            }?.id
            return ContinueWatchingStore.resumePosition(
                for: currentItem.meta,
                season: numbers.season,
                episode: numbers.episode,
                episodeId: episodeId
            )
        }
        guard !WatchedStore.contains(meta: currentItem.meta) else { return nil }
        return currentItem.resumePosition
    }

    private static func resumePosition(for meta: NuvioMeta, episode: NuvioVideo?) -> Double? {
        if RemoteTrackingState.isProgressSourceAuthenticated {
            guard let item = TraktProgressService.currentContinueWatchingItem(for: meta),
                  !item.isUpNextEntry else { return nil }
            if meta.isSeries {
                guard let episode,
                      item.season == episode.season,
                      item.episode == episode.episode else { return nil }
            }
            return item.resumePosition
        }

        if meta.isSeries {
            guard let episode else { return nil }
            return ContinueWatchingStore.resumePosition(
                for: meta,
                season: episode.season,
                episode: episode.episode,
                episodeId: episode.id
            )
        }
        guard !WatchedStore.contains(meta: meta) else { return nil }
        return ContinueWatchingStore.item(for: meta.id)?.resumePosition
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }

    /// Starts a Continue Watching card immediately. Locally played entries use
    /// their last stream URL; synced and Next Up entries fetch and smart-select
    /// a stream in the background without opening Details first.
    ///
    /// `startFromBeginning` plays the same episode with no resume point, for the
    /// card menu's "Start from beginning".
    private func resumePlayback(_ item: ContinueWatchingItem, startFromBeginning: Bool = false) {
        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        isResolvingContinueWatchingStream = false

        let item = RemoteTrackingState.isProgressSourceAuthenticated
            ? (TraktProgressService.currentContinueWatchingItem(for: item.meta) ?? item)
            : item
        // Not out yet, wherever it was started from (the Top Shelf and widgets
        // too): searching for it can only find mislabelled copies.
        if item.isStillToAir {
            withAnimation(.easeInOut(duration: 0.28)) {
                openDetailsRoot(id: item.meta.id, type: item.meta.type)
            }
            return
        }
        let context = Self.episodeContext(for: item)
        playbackEpisodes = context.episodes
        playbackCurrentEpisode = context.current
        // A Continue Watching row stores the title, not its episode guide, so
        // resuming a series from Home gave the player an empty episode list:
        // the Episodes panel had nothing to show and E did nothing at all.
        // Fetch the guide alongside playback rather than delaying the video for
        // it — the panel fills in when it lands.
        if context.episodes.isEmpty, item.meta.isSeries {
            loadEpisodeGuideTask?.cancel()
            loadEpisodeGuideTask = Task { @MainActor in
                guard let meta = try? await CinemetaCatalogRepository().getMetadata(
                    id: item.meta.id,
                    type: item.meta.type
                ) else { return }
                guard !Task.isCancelled else { return }
                let guide = (meta.videos ?? []).sorted {
                    (Self.seasonSortKey($0.season), $0.episode)
                        < (Self.seasonSortKey($1.season), $1.episode)
                }
                guard !guide.isEmpty else { return }
                let numbers = item.episodeNumbers
                playbackEpisodes = guide
                playbackCurrentEpisode = guide.first {
                    $0.season == numbers?.season && $0.episode == numbers?.episode
                }
            }
        }

        let profileId = profileViewModel.activeProfile?.id
        let storedStream = item.isUpNextEntry
            ? nil
            : LastPlaybackStreamStore.load(
                metaId: item.meta.id,
                season: item.season,
                episode: item.episode,
                profileId: profileId
            )
        let itemStreamURL = item.streamUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedURL = [itemStreamURL, storedStream?.url]
            .compactMap { $0 }
            .first { !$0.isEmpty && Self.isPlayableStreamURL($0) } ?? ""
        // The saved source may be too heavy here (a 4K file played on the
        // TV, resumed on the phone or over cellular): pick afresh for this
        // device and connection.
        let streamURL = Self.savedSourceFitsConnection(url: savedURL, metaId: item.meta.id, profileId: profileId) ? savedURL : ""
        let httpHeaders = streamURL == storedStream?.url ? (storedStream?.httpHeaders ?? [:]) : [:]
        if !streamURL.isEmpty, let url = URL(string: streamURL) {
            presentPlayback(
                url: url,
                meta: item.meta,
                subtitle: item.episodeSubtitle ?? "",
                externalSubtitles: [],
                resumeFrom: startFromBeginning ? nil : Self.resumePosition(for: item),
                httpHeaders: httpHeaders
            )
            return
        }

        resolvingContinueWatchingItem = item
        PlaybackStartupTiming.start(title: item.meta.name)
        isResolvingContinueWatchingStream = true
        continueWatchingPlaybackTask = Task {
            let prepared: PreparedNextStream?
            if let episode = context.current {
                prepared = await Self.resolveNextEpisodeStream(episode: episode, profileId: profileId, meta: item.meta)
            } else if item.meta.isSeries, let numbers = item.episodeNumbers {
                prepared = await Self.resolveStream(
                    contentId: "\(item.meta.id):\(numbers.season):\(numbers.episode)",
                    type: "series",
                    subtitleLine: item.episodeSubtitle ?? "",
                    profileId: profileId,
                    meta: item.meta
                )
            } else {
                prepared = await Self.resolveStream(
                    contentId: item.meta.id,
                    type: item.meta.type,
                    subtitleLine: item.episodeSubtitle ?? "",
                    profileId: profileId,
                    meta: item.meta
                )
            }

            guard !Task.isCancelled else {
                PlaybackStartupTiming.cancel()
                return
            }
            isResolvingContinueWatchingStream = false
            resolvingContinueWatchingItem = nil
            continueWatchingPlaybackTask = nil

            if let prepared {
                presentPlayback(
                    url: prepared.url,
                    meta: item.meta,
                    subtitle: prepared.subtitleLine,
                    externalSubtitles: prepared.subtitles,
                    resumeFrom: startFromBeginning ? nil : Self.resumePosition(for: item),
                    httpHeaders: prepared.httpHeaders
                )
            } else {
                PlaybackStartupTiming.cancel()
                // Keep the manual picker available when no add-on returns a
                // playable stream automatically.
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: item.meta.id, type: item.meta.type)
                }
            }
        }
    }

    /// False when Auto quality is on and the saved source is above the
    /// resolution this device and connection should play, judged by the
    /// quality remembered for the title and by the URL's own text.
    private static func savedSourceFitsConnection(url: String, metaId: String, profileId: String?) -> Bool {
        guard !url.isEmpty else { return true }
        let store = ProfileSettings.store(for: profileId)
        let quality = store.string(forKey: SettingsKey.smartStreamQuality) ?? AutoStreamQuality.preference
        guard quality == AutoStreamQuality.preference else { return true }
        let limit = AutoStreamQuality.plan().maxResolution
        var resolution = LastStreamQualityStore.load(metaId: metaId, profileId: profileId)?.resolution ?? 0
        if resolution == 0 {
            let text = (url.removingPercentEncoding ?? url).lowercased()
            if text.contains("2160p") || text.contains("4k") || text.contains("uhd") { resolution = 2160 }
        }
        return resolution == 0 || resolution <= limit
    }

    /// Opens Details with the stream picker already raised for the episode the
    /// card would resume, so the user chooses the source by hand instead of
    /// taking the smart-selected one that pressing the card plays. The resume
    /// point still applies — Details' play path looks it up per episode.
    private func playContinueWatchingManually(_ item: ContinueWatchingItem) {
        let episode = Self.manualPlaybackEpisode(for: item)
        withAnimation(.easeInOut(duration: 0.28)) {
            continueWatchingMenuItem = nil
            reopenStreamPickerOnDetails = true
            reopenStreamPickerEpisode = episode
            openDetailsRoot(id: item.meta.id, type: item.meta.type)
        }
    }

    /// Episode entry the stream picker should open on, or nil for a movie.
    /// Provider-backed rows often arrive without an episode guide, so fall back
    /// to the same `id:season:episode` video id the resume path already uses.
    private static func manualPlaybackEpisode(for item: ContinueWatchingItem) -> NuvioVideo? {
        guard item.meta.isSeries, let numbers = item.episodeNumbers else { return nil }
        if let current = episodeContext(for: item).current { return current }
        return NuvioVideo(
            id: "\(item.meta.id):\(numbers.season):\(numbers.episode)",
            title: item.episodeDisplayTitle ?? "Episode \(numbers.episode)",
            season: numbers.season,
            episode: numbers.episode,
            thumbnail: item.episodeArtworkURL,
            overview: item.episodeOverview,
            released: item.released,
            rating: nil
        )
    }

    /// Drops a card from Continue Watching for good.
    ///
    /// Local progress is deleted outright and retired on the account, since a
    /// pull would otherwise restore what the user just removed. Trakt/Simkl rows
    /// are owned by the provider and are rebuilt on every refresh, so the
    /// removal is also recorded on this device — that record is what makes the
    /// card stay gone until the title is watched again.
    private func removeFromContinueWatching(_ item: ContinueWatchingItem) {
        var keysToDelete = Set<String>()
        keysToDelete.insert(item.meta.id)
        let itemProgressKey = WatchProgressLedger.progressKey(
            contentId: item.meta.id,
            season: item.episodeNumbers?.season,
            episode: item.episodeNumbers?.episode
        )
        keysToDelete.insert(itemProgressKey)

        let ledgerKeys = WatchProgressLedger.records()
            .filter { $0.contentId == item.meta.id }
            .map(\.progressKey)
        for key in ledgerKeys {
            keysToDelete.insert(key)
        }

        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: item.meta.id)

        _ = WatchProgressLedger.removeContent(id: item.meta.id)
        ContinueWatchingStore.remove(metaId: item.meta.id)
        TraktProgressService.forgetLocalPlayback(meta: item.meta)
        // Simkl owns its paused rows, so the local dismiss only hides the card
        // on this device. Retire the row on the account as well; it no-ops
        // unless Simkl is the selected progress source.
        Task { await SimklProgressService.removePlayback(for: item) }

        let keysArray = Array(keysToDelete)
        if !keysArray.isEmpty {
            Task { await syncManager.deleteRemoteWatchProgress(keys: keysArray) }
        }
    }

    private func presentPlayback(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?,
        httpHeaders: [String: String] = [:],
        origin: PlaybackOrigin = .main,
        customPlayer: ExternalPlayer? = nil
    ) {
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        let store = ProfileSettings.store(for: profileViewModel.activeProfile?.id)
        let defaultPlayer = ExternalPlayer.from(store.string(forKey: SettingsKey.externalPlayer))
        let player = customPlayer ?? defaultPlayer
        let forwardSubtitles = (store.object(forKey: SettingsKey.externalPlayerForwardSubtitles) as? Bool) ?? true
        let subtitleURLs = forwardSubtitles
            ? externalSubtitles.compactMap { URL(string: $0.url) }
            : []

        let externalSession: ExternalPlaybackSession?
        let successCallback: URL?
        let errorCallback: URL?
        if player == .infuse {
            let id = UUID().uuidString
            let numbers: (season: Int, episode: Int)?
            if let current = playbackCurrentEpisode, current.season > 0, current.episode > 0 {
                numbers = (current.season, current.episode)
            } else if let parsed = Self.episodeNumbers(fromSubtitle: subtitle) {
                numbers = parsed
            } else {
                let parsed = Self.seasonEpisode(fromContentId: url.deletingPathExtension().lastPathComponent)
                numbers = parsed.season.flatMap { season in
                    parsed.episode.map { (season: season, episode: $0) }
                }
            }
            let profileID = profileViewModel.activeProfile?.id ?? WatchedStore.activeProfileId
            externalSession = ExternalPlaybackSession(
                id: id,
                meta: meta.persistenceSnapshot,
                sourceURL: url.absoluteString,
                season: meta.isSeries ? numbers?.season : nil,
                episode: meta.isSeries ? numbers?.episode : nil,
                duration: Self.runtimeSeconds(meta.runtime),
                profileID: profileID
            )
            successCallback = URL(string: "nuvio-tv://external-playback/\(id)")
            errorCallback = URL(string: "nuvio-tv://external-playback/error/\(id)")
        } else {
            externalSession = nil
            successCallback = nil
            errorCallback = nil
        }

        // Hand off to the external app only when it is actually installed
        // (`canOpenURL` needs its scheme in LSApplicationQueriesSchemes); if it
        // isn't, fall through to the built-in player instead of a dead launch.
        if !isTrailer,
           url.scheme?.lowercased() != "smb",
           let launchURL = player.launchURL(
               for: url,
               subtitleURLs: subtitleURLs,
               successURL: successCallback,
               errorURL: errorCallback
           ),
           UIApplication.shared.canOpenURL(launchURL) {
            if let externalSession {
                ExternalPlaybackSessionStore.save(externalSession)
            }
            UIApplication.shared.open(launchURL, options: [:], completionHandler: nil)
            return
        }

        presentBuiltInPlayer(
            url: url,
            meta: meta,
            subtitle: subtitle,
            httpHeaders: httpHeaders,
            externalSubtitles: externalSubtitles,
            resumeFrom: resumeFrom,
            origin: origin
        )
    }

    private func presentBuiltInPlayer(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        httpHeaders: [String: String],
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?,
        origin: PlaybackOrigin
    ) {
        if PictureInPictureManager.shared.isPictureInPictureActive,
           PictureInPictureManager.shared.activeContext?.url != url {
            PictureInPictureManager.shared.invalidateSession()
        }
        playbackOrigin = origin
        playbackDidStart = false
        #if os(iOS)
        // Something new to play replaces whatever the mini bar held.
        phoneMiniPlayback = nil
        PhoneMiniPlayerState.shared.isMini = false
        #else
        // And whatever was playing in the corner.
        tvMiniPlayback = nil
        PlayerMiniWindowState.shared.isMini = false
        #endif
        withAnimation(.easeInOut(duration: 0.28)) {
            activeScreen = .player(
                url: url,
                meta: meta,
                subtitle: subtitle,
                httpHeaders: httpHeaders,
                externalSubtitles: externalSubtitles,
                resumeFrom: resumeFrom
            )
        }
    }

    private func setupPictureInPicture() {
        PictureInPictureManager.shared.onRestoreUI = { [self] context, completion in
            withAnimation(.easeInOut(duration: 0.24)) {
                self.playbackOrigin = context.playbackOrigin
                self.playbackEpisodes = context.episodes
                self.playbackCurrentEpisode = context.currentEpisode
                self.activeScreen = .player(
                    url: context.url,
                    meta: context.meta,
                    subtitle: context.subtitle,
                    httpHeaders: context.httpHeaders,
                    externalSubtitles: context.externalSubtitles,
                    resumeFrom: context.resumeFrom
                )
            }
            completion(true)
        }
    }

    /// The persistent tab view plus any Details/Player overlay. Keeping the tab
    /// view here (never swapped out) is what preserves Home's state across the
    /// details push. The tab view is disabled while an overlay is up so focus
    /// can't bleed to the cards behind it; re-enabling on return hands focus
    /// back to the card the user left on.
    @ViewBuilder
    private var appContainer: some View {
        ZStack {
            platformMainTabView
                .disabled(shouldDisableHomeContent)
                // `.disabled` stops the tab *content* from taking focus, but the
                // sidebar/tab bar itself can still attract the focus engine while
                // an overlay is settling; focus landing there un-highlights the
                // overlay's seeded item and makes the next Menu press suspend the
                // app (system behaviour for Menu on a root tab bar). Alpha-0
                // views are unfocusable, so fading the tab view out while it's
                // covered keeps focus inside the overlay. It stays mounted, so
                // Home's state and focus memory survive for the return trip.
                // The card quick-actions menu is the exception: it floats a
                // liquid-glass panel *over* a still-visible Home, so the tab view
                // stays on screen (fading it to black would leave the glass
                // nothing to refract) — it's only `.disabled` so its cards can't
                // steal focus, and the menu re-grabs focus if the engine drifts.
                #if os(iOS)
                // Kept visible under overlays on the phone: the back swipe slides
                // the page aside and should reveal the screen it returns to.
                // There is no focus engine here to keep out of it.
                .opacity(1)
                #else
                .opacity(fullScreenOverlayPresented ? 0 : 1)
                #endif

            if case .details(let contentId, let contentType) = activeScreen {
                #if os(iOS)
                phoneDetailsStack(contentId: contentId, contentType: contentType)
                    .transition(.opacity)
                    .onDisappear {
                        detailsDidDisappearGeneration &+= 1
                    }
                    .zIndex(1)
                #else
                platformDetailsScreen(contentId: contentId, contentType: contentType)
                    .id("\(contentType):\(contentId)")
                    .transition(.opacity)
                    #if os(tvOS)
                    // Left off the left edge of Details opens the menu drawn
                    // over it, as it does on the tabs.
                    .onMoveCommand { direction in TVSideMenuState.shared.handleMove(direction) }
                    #endif
                    .onDisappear {
                        detailsDidDisappearGeneration &+= 1
                    }
                    .zIndex(1)
                #endif
            }

            #if os(iOS)
            // The tab bar over nested pages, folded until tapped open;
            // choosing a section leaves them for it. A fresh one, folded
            // again, for each page.
            Color.clear
                .frame(width: 0, height: 0)
                .onChange(of: isNestedPage, initial: true) { _, nested in
                    PhoneTabBarState.shared.nestedPageActive = nested
                    if !nested { PhoneTabBarState.shared.nestedScrolledFar = false }
                }
            if isNestedPage {
                PhoneNestedTabBar(onSelect: chooseTabOverNestedPage)
                    .id(nestedPageKey)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    // Gone at once on the way back, not faded: it sat over the
                    // tab's own bar for the fade, so a tap on that bar's
                    // back-to-top arrow reached this one instead.
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    .zIndex(10)
            }
            #endif

            #if os(tvOS)
            // The menu over Details and the other nested pages, as the Mac
            // has: a ☰ while closed, and choosing a tab abandons the chain for
            // that tab. The tabs' own menu is faded out with them beneath.
            if isNestedPage {
                TVSideMenu(
                    selectedTab: $selectedTab,
                    isParked: isDetailsMenuParked,
                    isShowingTabPage: false,
                    onChoose: { tab in chooseTabOverDetails(tab) },
                    closesOnBack: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.opacity)
                .zIndex(1.5)
                .onAppear {
                    // Details seeds its own focus; the menu, nearest the
                    // top-left corner, must not take it first.
                    isDetailsMenuParked = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { isDetailsMenuParked = false }
                }
            }
            #endif

            #if os(macOS)
            // Above the overlays rather than beside the tab view: the menu has
            // to be reachable from a show page too, not only from a tab. The
            // player is the one screen it stays out of.
            if !isPlayerActive {
                MacHomeMenu(
                    selectedTab: $selectedTab,
                    isShowingTabPage: !fullScreenOverlayPresented
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
                    .zIndex(1.5)
            }

            // Every dropdown in the app, drawn once here. Inside the canvas so
            // it is scaled with everything else — the reason `sheet` was no use
            // for this — and above the menu, since a dropdown opened from a
            // screen should not be reachable behind it.
            MacOptionPanelHost()
                .zIndex(1.6)
            #endif

            #if os(iOS)
            if phoneMiniPlayback != nil {
                PhoneMiniPlayerBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, phoneMiniBarBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .offset(y: phoneMiniCloseOffset)
                    .opacity(phoneMiniClosing ? 0 : 1)
                    // The bar fades in under the video as it lands, rather
                    // than rising from the bottom on a path of its own.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.18)),
                        removal: .opacity.animation(.easeIn(duration: 0.12))
                    ))
                    .zIndex(1.9)
            }
            #endif

            #if os(iOS)
            // The player's black, fading in place as the picture shrinks to
            // the mini bar or grows back, rather than shrinking with it.
            if playerSlotScreen != nil {
                Color.black
                    .ignoresSafeArea()
                    .opacity(phoneMiniPlayback == nil ? 1 : 0)
                    .animation(PhoneMiniPlayerState.motion, value: phoneMiniPlayback == nil)
                    .allowsHitTesting(false)
                    .zIndex(1.95)
            }
            #endif

            if case .player(let url, let meta, let subtitle, let httpHeaders, let externalSubtitles, let resumeFrom) = playerSlotScreen {
                playerScreen(
                    url: url,
                    meta: meta,
                    subtitle: subtitle,
                    httpHeaders: httpHeaders,
                    externalSubtitles: externalSubtitles,
                    resumeFrom: resumeFrom
                )
                .id(url)
                #if os(iOS)
                .modifier(PhoneMiniPlayerFrame(
                    isMini: phoneMiniPlayback != nil,
                    bottomInset: phoneMiniBarBottomInset,
                    onExpand: expandPhoneMiniPlayer
                ))
                .offset(y: phoneMiniPlayback != nil ? phoneMiniCloseOffset : 0)
                .opacity(phoneMiniPlayback != nil && phoneMiniClosing ? 0 : 1)
                #else
                .modifier(TVMiniPlayerFrame(
                    isMini: tvMiniPlayback != nil,
                    onExpand: expandTVMiniPlayer,
                    onClose: closeTVMiniPlayer
                ))
                #endif
                .transition(.opacity)
                .zIndex(2)
            }

            if case .cloudLibrary = activeScreen {
                cloudLibraryScreen()
                    .transition(.opacity)
                    #if os(iOS)
                    .phoneEdgeSwipeBack(dismissOverlay)
                    #endif
                    .onDisappear {
                        detailsDidDisappearGeneration &+= 1
                    }
                    .zIndex(1)
            }

            if let collectionContext = presentedCollectionFolder {
                let folder = collectionContext.folder
                let collectionTitle = collectionContext.collectionTitle
                CollectionFolderBrowseView(
                    folder: folder,
                    collectionTitle: collectionTitle,
                    repository: CinemetaCatalogRepository(),
                    onSelect: { meta in
                        withAnimation(.easeInOut(duration: 0.28)) {
                            openDetailsRoot(
                                id: meta.id,
                                type: meta.type,
                                returnDestination: .collectionFolder(
                                    folder,
                                    collectionTitle: collectionTitle
                                )
                            )
                        }
                    },
                    onLongPress: { meta in
                        cardMenuReturnDestination = .collectionFolder(
                            folder,
                            collectionTitle: collectionTitle
                        )
                        withAnimation(.easeInOut(duration: 0.2)) {
                            cardMenuMeta = meta
                        }
                    },
                    onBack: {
                        if ["STREAMING_SERVICE", "STUDIO_FRANCHISE"].contains(
                            folder.presentationStyle?.uppercased() ?? ""
                        ) {
                            var transaction = Transaction()
                            transaction.animation = nil
                            withTransaction(transaction) {
                                activeScreen = .main
                            }
                        } else {
                            withAnimation(.easeInOut(duration: 0.24)) {
                                activeScreen = .main
                            }
                        }
                    }
                )
                .disabled(!isCollectionFolderActive || cardMenuMeta != nil)
                #if os(iOS)
                .phoneEdgeSwipeBack(dismissOverlay)
                #endif
                .transition(.opacity)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(isCollectionFolderActive ? 1 : 0)
            }

            if case .productionBrowse(let company) = activeScreen {
                ProductionBrowseView(
                    company: company,
                    onSelect: { title in
                        withAnimation(.easeInOut(duration: 0.28)) {
                            if let ret = productionBrowseReturn {
                                // Keep the originating Details screen in the
                                // same navigation chain. Otherwise backing out
                                // of the selected title falls all the way home.
                                detailsBackStack.append((id: ret.id, type: ret.type))
                                activeScreen = .details(id: title.id, type: title.type)
                            } else {
                                openDetailsRoot(id: title.id, type: title.type)
                            }
                            productionBrowseReturn = nil
                        }
                    },
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            if let ret = productionBrowseReturn {
                                activeScreen = .details(id: ret.id, type: ret.type)
                            } else {
                                activeScreen = .main
                            }
                            productionBrowseReturn = nil
                        }
                    }
                )
                .transition(.opacity)
                #if os(iOS)
                .phoneEdgeSwipeBack(dismissOverlay)
                #endif
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(1)
            }

            if case .personBrowse(let person) = activeScreen {
                PersonBrowseView(
                    person: person,
                    onSelect: { title in
                        withAnimation(.easeInOut(duration: 0.28)) {
                            if let ret = personBrowseReturn {
                                // Keep the originating Details screen in the
                                // same navigation chain. Otherwise backing out
                                // of the selected title falls all the way home.
                                detailsBackStack.append((id: ret.id, type: ret.type))
                                activeScreen = .details(id: title.id, type: title.type)
                            } else {
                                openDetailsRoot(id: title.id, type: title.type)
                            }
                            personBrowseReturn = nil
                        }
                    },
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            if let ret = personBrowseReturn {
                                activeScreen = .details(id: ret.id, type: ret.type)
                            } else {
                                activeScreen = .main
                            }
                            personBrowseReturn = nil
                        }
                    }
                )
                .transition(.opacity)
                #if os(iOS)
                .phoneEdgeSwipeBack(dismissOverlay)
                #endif
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(1)
            }

            if isResolvingContinueWatchingStream, let item = resolvingContinueWatchingItem {
                #if os(iOS)
                // Upright, the same shape as the player's own loader, which
                // takes over once the stream is found, so nothing jumps.
                let upright = !UIDevice.current.orientation.isLandscape
                let topInset = UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.top }
                    .first ?? 0
                ZStack {
                    Color.black.ignoresSafeArea()
                    PlayerLoadingOverlay(
                        backdropUrl: item.meta.backgroundUrl ?? item.meta.posterUrl,
                        logoUrl: item.meta.logoUrl,
                        title: item.meta.name,
                        message: L10n.string("player_status_starting_stream", fallback: "Starting stream"),
                        compact: upright,
                        contentTopInset: topInset
                    )
                    .phonePortraitTopArea(upright, topInset: topInset)
                }
                .transition(.opacity)
                .zIndex(3)
                #else
                PlayerLoadingOverlay(
                    backdropUrl: item.meta.backgroundUrl ?? item.meta.posterUrl,
                    logoUrl: item.meta.logoUrl,
                    title: item.meta.name,
                    message: L10n.string("player_status_starting_stream", fallback: "Starting stream")
                )
                .transition(.opacity)
                .zIndex(3)
                #endif
            }

            // The adaptive tab sidebar is briefly expanded while its first
            // focus pass runs. Keep the full tab container covered while Home
            // loads so its loading/card default focus and native scroll state
            // can settle before the user sees it. This applies equally to an
            // automatic cold launch and a newly selected profile.
            if isPreparingProfile {
                ZStack {
                    ProfileScopedRootBackground()
                    // Same shimmering wordmark Home shows, so splash → profile
                    // prepare → Home is one continuous brand moment instead of
                    // flashing a system spinner in between.
                    TVLoadingView()
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
                .zIndex(4)
            }
        }
        #if os(tvOS)
        // Play/Pause brings the corner player back. Here, round everything,
        // because a command reaches only the focused view and what holds it;
        // Home and Details do not claim it, and the full-size player's own
        // handler sits nearer its focus and wins there.
        .onPlayPauseCommand {
            if tvMiniPlayback != nil { expandTVMiniPlayer() }
        }
        #endif
        #if os(macOS)
        // Pinned to the canvas. The stack takes the height of its tallest
        // child and the player fills it with `maxHeight: .infinity`, so a
        // screen that momentarily measured 1920 tall stretched the video
        // surface to 1920x1920 — and mpv, which had already opened its output
        // at that size, stayed square after the layout recovered a moment
        // later. Nothing outside this rectangle was ever visible anyway:
        // `MacTVCanvas` draws and clips to exactly it.
        .frame(
            width: MacTVCanvas<EmptyView>.canvasSize.width,
            height: MacTVCanvas<EmptyView>.canvasSize.height
        )
        #endif
    }

    @ViewBuilder
    private var platformMainTabView: some View {
        #if os(iOS)
        PhoneMainTabView(
            activeProfile: profileViewModel.activeProfile,
            libraryViewModel: libraryViewModel,
            authManager: authManager,
            homeCatalogRevision: syncManager.homeCatalogRevision,
            onOpenDetails: { contentId, contentType in
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: contentId, type: contentType)
                }
            },
            onResume: { resumePlayback($0) },
            onStartOver: { resumePlayback($0, startFromBeginning: true) },
            onRemoveContinueWatching: { removeFromContinueWatching($0) },
            onSwitchProfile: {
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    profileViewModel.activeProfile = nil
                    activeScreen = .profileSelection
                }
            },
            onSignIn: {
                authManager.requireLogin()
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onSignOut: {
                authManager.signOut()
                profileViewModel.resetForSignedOut()
                homeStore.reset()
                searchViewModel.clear()
                searchViewModel.clearRecent()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onChangeProfileName: { profileId, name in
                profileViewModel.updateProfileName(id: profileId, name: name)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfileAvatar: { profileId, avatarId in
                profileViewModel.updateProfileAvatar(id: profileId, avatarId: avatarId)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfilePin: { profileId, pin, currentPin in
                if authManager.isAuthenticated {
                    return await syncManager.updateProfilePin(
                        profileId: profileId,
                        pin: pin,
                        currentPin: currentPin
                    )
                }
                return profileViewModel.updateProfilePin(id: profileId, pin: pin)
            },
            onVerifyProfilePin: { profileId, pin in
                if authManager.isAuthenticated {
                    return await syncManager.verifyProfilePin(profileId: profileId, pin: pin)
                }
                return profileViewModel.verifyProfilePin(id: profileId, pin: pin)
            },
            onPlayDownload: { playDownload($0) }
        )
        #if OMNI_DEBUG_TOOLS
        .task {
            // After launch has settled on a screen, or it lands back on Home.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            playDebugLaunchURLIfRequested()
        }
        #endif
        #else
        mainTabView
            // `-OmniDebugPlayURL <url>`, in a build made with OMNI_MAC_DEBUG_PLAY
            // (OMNI_TV_DEBUG_PLAY on Apple TV).
            #if (os(macOS) && OMNI_MAC_DEBUG_PLAY) || (os(tvOS) && OMNI_TV_DEBUG_PLAY)
            .task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                playDebugLaunchURLIfRequested()
            }
            #endif
        #endif
    }

    #if (os(iOS) && OMNI_DEBUG_TOOLS) || (os(macOS) && OMNI_MAC_DEBUG_PLAY) || (os(tvOS) && OMNI_TV_DEBUG_PLAY)
    /// `-OmniDebugPlayURL <url>` on launch opens the player on that URL once
    /// Home is up, so the player can be exercised in the simulator without a
    /// stream add-on installed.
    private func playDebugLaunchURLIfRequested() {
        #if os(iOS)
        // `-OmniDebugLandscape YES` turns the app sideways, since the
        // simulator cannot be rotated from the command line.
        if UserDefaults.standard.bool(forKey: "OmniDebugLandscape") {
            PhoneOrientation.request(.landscapeRight)
        }
        // `-OmniDebugPortrait YES` turns it back upright.
        if UserDefaults.standard.bool(forKey: "OmniDebugPortrait") {
            PhoneOrientation.request(.portrait)
        }
        downloadDebugLaunchURLIfRequested()
        #endif
        // `-OmniDebugForceSoftware YES`: decode in software whatever the codec, so a plain H.264
        // test file exercises the sample-buffer path (Picture in Picture on the Mac, the
        // portrait reflection on the iPhone).
        if UserDefaults.standard.bool(forKey: "OmniDebugForceSoftware") {
            AetherEngine.setForceSoftwarePathForTesting(true)
        }
        guard let raw = UserDefaults.standard.string(forKey: "OmniDebugPlayURL"),
              let url = URL(string: raw) else { return }
        UserDefaults.standard.removeObject(forKey: "OmniDebugPlayURL")
        // `-OmniDebugPlayIMDB tt…` plays it as that film, so the post-play
        // card has something to recommend; `-OmniDebugPlayFrom <seconds>`
        // starts it there, to reach the end card without waiting.
        let imdbId = UserDefaults.standard.string(forKey: "OmniDebugPlayIMDB")
        let startAt = UserDefaults.standard.double(forKey: "OmniDebugPlayFrom")
        let meta = NuvioMeta(
            id: imdbId ?? "debug-playback", name: "Debug Playback", description: nil,
            posterUrl: nil, backgroundUrl: nil, logoUrl: nil, imdbId: imdbId, tmdbId: nil,
            type: "movie", year: nil, genres: nil, rating: nil, releaseInfo: nil,
            runtime: nil, cast: nil, director: nil, writer: nil, certification: nil,
            country: nil, released: nil
        )
        presentPlayback(url: url, meta: meta, subtitle: "", externalSubtitles: [], resumeFrom: startAt > 0 ? startAt : nil)
        #if !os(iOS)
        // `-OmniDebugMiniAfter <seconds>` sends it to the corner, as the PiP
        // button does, without driving the controls.
        let miniAfter = UserDefaults.standard.double(forKey: "OmniDebugMiniAfter")
        if miniAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + miniAfter) { minimizeTVPlayer() }
        }
        #endif
    }
    #endif

    #if os(iOS) || os(macOS)
    /// Plays a finished download from the device, as the title page would
    /// play a stream: resume point, progress and the episode's own line.
    private func playDownload(_ record: DownloadRecord) {
        guard let file = DownloadManager.shared.localFileURL(for: record) else { return }
        let episode = record.meta.videos?.first { $0.id == record.contentId }
        // The whole show, so the next episode follows — from the phone when
        // it is downloaded too (see `resolveNextEpisodeStream`).
        playbackEpisodes = episode == nil ? [] : (record.meta.videos ?? []).sorted {
            ($0.season <= 0 ? Int.max : $0.season, $0.episode) < ($1.season <= 0 ? Int.max : $1.season, $1.episode)
        }
        playbackCurrentEpisode = episode
        presentPlayback(
            url: file,
            meta: record.meta,
            subtitle: episode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? "",
            externalSubtitles: record.playbackSubtitles,
            resumeFrom: Self.resumePosition(for: record.meta, episode: episode)
        )
    }
    #endif

    #if os(iOS) && OMNI_DEBUG_TOOLS
    /// `-OmniDebugDownloadURL <url>` downloads that file through the download
    /// manager, then plays the saved copy — the engine and offline playback,
    /// tested without a stream add-on.
    private func downloadDebugLaunchURLIfRequested() {
        guard let raw = UserDefaults.standard.string(forKey: "OmniDebugDownloadURL") else { return }
        UserDefaults.standard.removeObject(forKey: "OmniDebugDownloadURL")
        let meta = NuvioMeta(
            id: "debug-download", name: "Debug Download", description: nil,
            posterUrl: nil, backgroundUrl: nil, logoUrl: nil, imdbId: nil, tmdbId: nil,
            type: "movie", year: nil, genres: nil, rating: nil, releaseInfo: nil,
            runtime: nil, cast: nil, director: nil, writer: nil, certification: nil,
            country: nil, released: nil
        )
        let downloads = DownloadManager.shared
        downloads.delete(meta.id)
        downloads.start(
            meta: meta,
            // `-OmniDebugDownloadSubtitle <url>` adds an English subtitle,
            // to exercise saving subtitles beside the download.
            stream: NuvioStream(
                url: raw, name: "Debug", description: nil, addonName: "Debug",
                subtitles: UserDefaults.standard.string(forKey: "OmniDebugDownloadSubtitle").map {
                    [NuvioSubtitle(url: $0, language: "eng", label: "English")]
                } ?? []
            ),
            contentId: meta.id
        )
        Task { @MainActor in
            for _ in 0..<600 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let record = downloads.record(for: meta.id) else { return }
                if record.state == .failed { return }
                if let file = downloads.localFileURL(for: record) {
                    DownloadManager.log("download.debug playing \(file.lastPathComponent)")
                    // Waits for the saved subtitles, which follow the video.
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    let subtitles = downloads.record(for: meta.id)?.playbackSubtitles ?? []
                    presentPlayback(url: file, meta: meta, subtitle: "", externalSubtitles: subtitles, resumeFrom: nil)
                    return
                }
            }
        }
    }
    #endif

    #if os(iOS)
    private struct PhoneDetailsPage: Identifiable {
        let id: String
        let contentId: String
        let contentType: String
        let isTop: Bool
    }

    /// Details with the page it was opened from kept underneath, so the back
    /// swipe slides the top one aside onto that page, already loaded, as a
    /// navigation stack would. Only Home showed under the swipe, and the page
    /// being returned to then loaded from scratch. Keyed by depth, so a page
    /// keeps its identity — and its loaded state — as it moves between top
    /// and underneath.
    @ViewBuilder
    private func phoneDetailsStack(contentId: String, contentType: String) -> some View {
        let depth = detailsBackStack.count
        let below = detailsBackStack.last.map {
            PhoneDetailsPage(id: "\(depth - 1)|\($0.type):\($0.id)", contentId: $0.id, contentType: $0.type, isTop: false)
        }
        let top = PhoneDetailsPage(id: "\(depth)|\(contentType):\(contentId)", contentId: contentId, contentType: contentType, isTop: true)
        ZStack {
            ForEach([below, top].compactMap { $0 }) { page in
                platformDetailsScreen(contentId: page.contentId, contentType: page.contentType, isCovered: !page.isTop)
                    .allowsHitTesting(page.isTop)
                    .accessibilityHidden(!page.isTop)
                    .transition(.opacity)
                    .phoneEdgeSwipeBack(dismissOverlay, isEnabled: page.isTop)
            }
        }
    }
    #endif

    @ViewBuilder
    private func platformDetailsScreen(contentId: String, contentType: String, isCovered: Bool = false) -> some View {
        #if os(iOS)
        PhoneDetailsView(
            id: contentId,
            type: contentType,
            onPlayClick: { streamUrlString, httpHeaders, meta, subtitle, externalSubtitles, currentEpisode, episodes, player in
                guard let url = URL(string: streamUrlString) else { return }
                playbackEpisodes = episodes
                playbackCurrentEpisode = currentEpisode
                presentPlayback(
                    url: url,
                    meta: meta,
                    subtitle: subtitle,
                    externalSubtitles: externalSubtitles,
                    resumeFrom: Self.resumePosition(for: meta, episode: currentEpisode),
                    httpHeaders: httpHeaders,
                    origin: .details,
                    customPlayer: player
                )
            },
            onBack: { leaveDetails() },
            onOpenTitle: { nextId, nextType in
                detailsBackStack.append((id: contentId, type: contentType))
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .details(id: nextId, type: nextType)
                }
            },
            isCovered: isCovered
        )
        #else
        detailsScreen(contentId: contentId, contentType: contentType)
        #endif
    }

    private var mainTabView: some View {
        TVMainTabView(
            selectedTab: $selectedTab,
            activeProfile: profileViewModel.activeProfile,
            searchViewModel: searchViewModel,
            netflixSearchViewModel: netflixSearchViewModel,
            libraryViewModel: libraryViewModel,
            homeStore: homeStore,
            homeCatalogRevision: syncManager.homeCatalogRevision,
            homeCollectionsRevision: syncManager.homeCollectionsRevision,
            isFullScreenOverlayPresented: fullScreenOverlayPresented,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            accountEmail: authManager.currentEmail,
            isAuthenticated: authManager.isAuthenticated,
            sessionNeedsReauthentication: authManager.sessionNeedsReauthentication,
            isProfileSwitching: isPreparingProfile,
            authManager: authManager,
            syncManager: syncManager,
            onSwitchProfile: {
                // A fresh profile should get a fresh Home (different Continue
                // Watching, etc.), so drop the cached catalog.
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    profileViewModel.activeProfile = nil
                    activeScreen = .profileSelection
                }
            },
            onChangeProfileAvatar: { profileId, avatarId in
                profileViewModel.updateProfileAvatar(id: profileId, avatarId: avatarId)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfileName: { profileId, name in
                profileViewModel.updateProfileName(id: profileId, name: name)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfilePin: { profileId, pin, currentPin in
                if authManager.isAuthenticated {
                    return await syncManager.updateProfilePin(
                        profileId: profileId,
                        pin: pin,
                        currentPin: currentPin
                    )
                }
                return profileViewModel.updateProfilePin(id: profileId, pin: pin)
            },
            onVerifyProfilePin: { profileId, pin in
                if authManager.isAuthenticated {
                    return await syncManager.verifyProfilePin(profileId: profileId, pin: pin)
                }
                return profileViewModel.verifyProfilePin(id: profileId, pin: pin)
            },
            onSignIn: {
                authManager.requireLogin()
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onSignOut: {
                // Order matters: signOut() flips auth state first so the sync
                // manager stops pushing before the local wipe below fires
                // store-changed notifications.
                authManager.signOut()
                profileViewModel.resetForSignedOut()
                homeStore.reset()
                searchViewModel.clear()
                searchViewModel.clearRecent()
                netflixSearchViewModel.clear()
                netflixSearchViewModel.clearRecent()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onNavigateToDetails: { contentId, contentType in
                // Home defers its focus-restoration render until Details closes,
                // so every tab can now use the same presentation transaction.
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: contentId, type: contentType)
                }
            },
            onRequestAccountRefresh: {
                syncManager.refreshAccountIfIdle()
            },
            onOpenCollectionFolder: { folder, collectionTitle in
                if ["STREAMING_SERVICE", "STUDIO_FRANCHISE"].contains(
                    folder.presentationStyle?.uppercased() ?? ""
                ) {
                    // This template owns a full-bleed backdrop and several
                    // poster rails. Cross-fading it with the equally heavy Home
                    // tree makes entry hitch, so hand off in one transaction.
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        activeScreen = .collectionFolder(folder, collectionTitle: collectionTitle)
                    }
                } else {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        activeScreen = .collectionFolder(folder, collectionTitle: collectionTitle)
                    }
                }
            },
            onResumePlayback: { item in
                resumePlayback(item)
            },
            onPlayContinueWatchingManually: { item in
                playContinueWatchingManually(item)
            },
            onStartContinueWatchingFromBeginning: { item in
                resumePlayback(item, startFromBeginning: true)
            },
            onRemoveFromContinueWatching: { item in
                removeFromContinueWatching(item)
            },
            onLongPressCard: { meta in
                cardMenuReturnDestination = .main
                withAnimation(.easeInOut(duration: 0.2)) {
                    cardMenuMeta = meta
                }
            },
            onLongPressContinueWatching: { item in
                withAnimation(.easeInOut(duration: 0.2)) {
                    continueWatchingMenuItem = item
                }
            },
            onOpenCloudLibrary: {
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .cloudLibrary
                }
            },
            onPlayCloudFile: { url, meta in
                playbackEpisodes = []
                playbackCurrentEpisode = nil
                presentPlayback(
                    url: url,
                    meta: meta,
                    subtitle: "",
                    externalSubtitles: [],
                    resumeFrom: nil,
                    origin: .cloudLibrary
                )
            }
        )
        #if os(macOS)
        .modifier(MacPlayDownloadModifier(play: { playDownload($0) }))
        #endif
    }

    private func detailsScreen(contentId: String, contentType: String) -> some View {
        DetailsScreen(
            id: contentId,
            type: contentType,
            repository: CinemetaCatalogRepository(),
            initiallyPresentStreamPicker: reopenStreamPickerOnDetails,
            initialStreamPickerEpisode: reopenStreamPickerEpisode,
            onInitialStreamPickerPresented: {
                reopenStreamPickerOnDetails = false
                reopenStreamPickerEpisode = nil
            },
            onPlayClick: { streamUrlString, httpHeaders, meta, subtitle, externalSubtitles, currentEpisode, episodes, player in
                if let url = URL(string: streamUrlString) {
                    let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
                    reopenStreamPickerOnDetails = false
                    reopenStreamPickerEpisode = nil
                    playbackEpisodes = episodes
                    playbackCurrentEpisode = currentEpisode
                    presentPlayback(
                        url: url,
                        meta: meta,
                        subtitle: subtitle,
                        externalSubtitles: externalSubtitles,
                        resumeFrom: isTrailer ? nil : Self.resumePosition(for: meta, episode: currentEpisode),
                        httpHeaders: httpHeaders,
                        origin: .details,
                        customPlayer: player
                    )
                }
            },
            onBack: { leaveDetails() },
            onOpenTitle: { nextId, nextType in
                detailsBackStack.append((id: contentId, type: contentType))
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .details(id: nextId, type: nextType)
                }
            },
            onOpenProduction: { company in
                productionBrowseReturn = (contentId, contentType)
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .productionBrowse(company)
                }
            },
            onOpenPerson: { person in
                personBrowseReturn = (contentId, contentType)
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .personBrowse(person)
                }
            }
        )
    }

    private func cloudLibraryScreen() -> some View {
        CloudLibraryView(
            store: ProfileSettings.store(for: profileViewModel.activeProfile?.id),
            onPlay: { url, meta in
                playbackEpisodes = []
                playbackCurrentEpisode = nil
                presentPlayback(
                    url: url,
                    meta: meta,
                    subtitle: "",
                    externalSubtitles: [],
                    resumeFrom: nil,
                    origin: .cloudLibrary
                )
            },
            onBack: {
                withAnimation(.easeInOut(duration: 0.24)) {
                    activeScreen = .main
                }
            }
        )
    }

    /// Resolves a next episode into a ready-to-play stream for the player's
    /// seamless auto-advance: fetches the episode's streams (concurrently) and
    /// applies the same smart selection the details screen uses. Returns nil when
    /// nothing real is available, so the player falls back to a normal end.
    private static func resolveNextEpisodeStream(episode: NuvioVideo, profileId: String?, meta: NuvioMeta? = nil) async -> PreparedNextStream? {
        let subtitleLine = "S\(episode.season) · E\(episode.episode) · \(episode.title)"
        #if os(iOS) || os(macOS)
        // Downloaded: plays from the device, connection or not.
        if let local = await MainActor.run(body: { DownloadManager.shared.completedDownload(episode.id) }) {
            return PreparedNextStream(
                url: local.file,
                subtitleLine: subtitleLine,
                subtitles: local.record.playbackSubtitles
            )
        }
        #endif
        return await resolveStream(
            contentId: episode.id,
            type: "series",
            subtitleLine: "S\(episode.season) · E\(episode.episode) · \(episode.title)",
            profileId: profileId,
            meta: meta
        )
    }

    /// Fetches a content id's streams (concurrently) and applies smart selection,
    /// returning a ready-to-play stream. Used both to advance to the next episode
    /// and to reload a fresh link for the current title when one expires or fails.
    /// `excludingURLs` skips sources already tried this session (failover);
    /// `requireCached` keeps to cached ones whatever the setting says.
    private static func resolveStream(
        contentId: String,
        type: String,
        subtitleLine: String,
        profileId: String?,
        excludingURLs: Set<String> = [],
        meta: NuvioMeta? = nil,
        allowCinemaCopy: Bool = false,
        requireCached: Bool = false
    ) async -> PreparedNextStream? {
        var streams = await StreamsRepository.shared.collectStreams(type: type, videoId: contentId)
        if requireCached {
            streams = streams.filter { $0.isLikelyCached && !$0.isLabelledDebridDownload }
        }
        guard !streams.isEmpty else { return nil }

        let store = ProfileSettings.store(for: profileId)
        SmartPlayDefaults.applyIfNeeded(store: store)
        let quality = store.string(forKey: SettingsKey.smartStreamQuality) ?? AutoStreamQuality.preference
        let matchSubtitles = store.object(forKey: SettingsKey.smartSubtitleMatching) as? Bool ?? true
        let languages = SubtitleLanguagePreferences.orderedFromDefaults(defaults: store)
        let cachedOnly = (store.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        // Prefer the series meta id for quality memory when content id is an episode.
        let metaIdForTags = contentId.split(separator: ":").first.map(String.init) ?? contentId
        let preferredTags = LastStreamQualityStore.load(metaId: metaIdForTags, profileId: profileId)
            ?? LastStreamQualityStore.load(metaId: contentId, profileId: profileId)

        let debrid = DebridResolver(store: store)
        let useTopResult = (store.object(forKey: SettingsKey.smartStreamUseTopResult) as? Bool) ?? false
        let sortRaw = store.string(forKey: SettingsKey.streamSortOption)
        let sortOption = sortRaw.flatMap(StreamSortOption.init(rawValueOrSync:)) ?? .quality

        // Which title this is, so a namesake's release is never started.
        let numbers = Self.seasonEpisode(fromContentId: contentId)
        let identity = meta.flatMap {
            StreamAvailability.request(meta: $0, season: numbers.season, episode: numbers.episode)
        }
        if let identity { _ = await TitleAmbiguity.answer(for: identity) }

        let ranked: [NuvioStream]
        if useTopResult {
            let playable = SmartPlaybackSelector.playableStreams(
                from: streams,
                includeDebrid: debrid.isEnabled,
                cachedOnly: cachedOnly
            )
            ranked = SmartPlaybackSelector.identityFiltered(
                StreamPickerListBuilder.sorted(playable, by: sortOption),
                identity: identity
            )
        } else {
            ranked = Self.rankedPlayableStreams(
                from: streams,
                qualityPreference: quality,
                subtitleLanguages: languages,
                shouldMatchSubtitles: matchSubtitles,
                includeDebrid: debrid.isEnabled,
                preferredTags: preferredTags,
                cachedOnly: cachedOnly,
                runtimeMinutes: AutoStreamQuality.runtimeMinutes(meta?.runtime),
                title: meta?.name,
                identity: identity
            )
        }
        guard !ranked.isEmpty else { return nil }
        // Started on the viewer's behalf (resume, next episode, a
        // recommendation): never a cinema copy. When that's all there is,
        // nil sends them to the source list instead. A failing stream being
        // replaced may be one they chose, so that path allows them.
        if !allowCinemaCopy, let first = ranked.first, SmartPlaybackSelector.isCinemaCopy(first) {
            return nil
        }
        #if OMNI_DEBUG_TOOLS
        NSLog("SmartPlay(resolve): %@ -> %@", meta?.name ?? contentId, (ranked.first?.description ?? ranked.first?.filename ?? "-").replacingOccurrences(of: "\n", with: " "))
        #endif

        let (season, episode) = Self.seasonEpisode(fromContentId: contentId)
        for candidate in ranked {
            // Direct URL already known-bad this session.
            if let urlString = candidate.url?.trimmingCharacters(in: .whitespacesAndNewlines),
               !urlString.isEmpty,
               excludingURLs.contains(urlString) {
                continue
            }

            if candidate.isDebridResolvable {
                guard case let .success(url, _, _)? = await debrid.resolvedURL(
                    for: candidate,
                    season: season,
                    episode: episode
                ) else { continue }
                if excludingURLs.contains(url.absoluteString) { continue }
                LastStreamQualityStore.save(
                    metaId: metaIdForTags,
                    stream: candidate,
                    profileId: profileId
                )
                return PreparedNextStream(
                    url: url,
                    httpHeaders: candidate.httpHeaders ?? [:],
                    subtitleLine: subtitleLine,
                    subtitles: candidate.subtitles,
                    streamName: candidate.name,
                    streamDescription: candidate.description,
                    filename: candidate.filename,
                    addonName: candidate.addonName,
                    videoSize: candidate.videoSize,
                    provider: debrid.selectedKind.rawValue
                )
            }

            guard let urlString = candidate.url, let url = URL(string: urlString) else { continue }
            LastStreamQualityStore.save(
                metaId: metaIdForTags,
                stream: candidate,
                profileId: profileId
            )
            return PreparedNextStream(
                url: url,
                httpHeaders: candidate.httpHeaders ?? [:],
                subtitleLine: subtitleLine,
                subtitles: candidate.subtitles,
                streamName: candidate.name,
                streamDescription: candidate.description,
                filename: candidate.filename,
                addonName: candidate.addonName,
                videoSize: candidate.videoSize,
                provider: "Direct"
            )
        }
        return nil
    }

    /// All playable sources for the Sources side panel, in the same order the
    /// Details stream picker lists them. `collectStreams` already returns the
    /// add-on groups flattened in configured order, so running the picker's own
    /// derivation (playable filter + Default sort) reproduces that list exactly
    /// — smart-best-first ranking here would have shown a different order for
    /// the same content.
    private static func fetchSources(
        contentId: String,
        type: String,
        profileId: String?,
        runtime: String? = nil
    ) async -> [NuvioStream] {
        // Temporary: opening the player's Sources panel blocks the main thread
        // for ~10s. This says which half — the collect (network plus whatever
        // parsing rides on the main actor with it) or the list build.
        let collectStart = CFAbsoluteTimeGetCurrent()
        let streams = await StreamsRepository.shared.collectStreams(type: type, videoId: contentId)
        let collectMs = (CFAbsoluteTimeGetCurrent() - collectStart) * 1000
        let buildStart = CFAbsoluteTimeGetCurrent()
        defer {
            #if os(macOS)
            MacDiagnostics.log(String(
                format: "sources.fetch collect=%.0fms build=%.0fms streams=%d",
                collectMs, (CFAbsoluteTimeGetCurrent() - buildStart) * 1000, streams.count))
            #endif
        }
        let store = ProfileSettings.store(for: profileId)
        let debrid = DebridResolver(store: store)
        let cachedOnly = (store.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        let sortRaw = store.string(forKey: SettingsKey.streamSortOption)
        let sortOption = sortRaw.flatMap(StreamSortOption.init(rawValueOrSync:)) ?? .quality
        return StreamPickerListBuilder.displayedStreams(
            streams: streams,
            groups: [],
            selectedAddonId: nil,
            sortOption: sortOption,
            includeDebrid: debrid.isEnabled,
            cachedOnly: cachedOnly,
            runtime: runtime
        )
    }

    /// Resolves one user-picked source (direct URL or debrid) for mid-playback switch.
    private static func resolveChosenStream(
        _ stream: NuvioStream,
        contentId: String,
        subtitleLine: String,
        profileId: String?
    ) async -> PreparedNextStream? {
        guard !SmartPlaybackSelector.isPaywallPlaceholderStream(stream) else { return nil }
        let store = ProfileSettings.store(for: profileId)
        let debrid = DebridResolver(store: store)
        let (season, episode) = seasonEpisode(fromContentId: contentId)
        let metaIdForTags = contentId.split(separator: ":").first.map(String.init) ?? contentId

        if stream.isDebridResolvable {
            guard case let .success(url, _, _)? = await debrid.resolvedURL(
                for: stream,
                season: season,
                episode: episode
            ) else { return nil }
            LastStreamQualityStore.save(
                metaId: metaIdForTags,
                stream: stream,
                profileId: profileId
            )
            return PreparedNextStream(
                url: url,
                httpHeaders: stream.httpHeaders ?? [:],
                subtitleLine: subtitleLine,
                subtitles: stream.subtitles,
                streamName: stream.name,
                streamDescription: stream.description,
                filename: stream.filename,
                addonName: stream.addonName,
                videoSize: stream.videoSize,
                provider: debrid.selectedKind.rawValue
            )
        }

        guard let urlString = stream.url, let url = URL(string: urlString) else { return nil }
        LastStreamQualityStore.save(
            metaId: metaIdForTags,
            stream: stream,
            profileId: profileId
        )
        return PreparedNextStream(
            url: url,
            httpHeaders: stream.httpHeaders ?? [:],
            subtitleLine: subtitleLine,
            subtitles: stream.subtitles,
            streamName: stream.name,
            streamDescription: stream.description,
            filename: stream.filename,
            addonName: stream.addonName,
            videoSize: stream.videoSize,
            provider: "Direct"
        )
    }

    /// Ordered candidates for playback / failover: smart-best first (including
    /// last-watched DV/HDR/Atmos match), then remaining playable streams.
    private static func rankedPlayableStreams(
        from streams: [NuvioStream],
        qualityPreference: String,
        subtitleLanguages: [String],
        shouldMatchSubtitles: Bool,
        includeDebrid: Bool,
        preferredTags: StreamQualityTags? = nil,
        cachedOnly: Bool = false,
        runtimeMinutes: Int? = nil,
        title: String? = nil,
        identity: StreamAvailability.Request? = nil
    ) -> [NuvioStream] {
        SmartPlaybackSelector.rankedStreams(
            from: streams,
            qualityPreference: qualityPreference,
            subtitleLanguages: subtitleLanguages,
            shouldMatchSubtitles: shouldMatchSubtitles,
            includeDebrid: includeDebrid,
            preferredTags: preferredTags,
            cachedOnly: cachedOnly,
            runtimeMinutes: runtimeMinutes,
            title: title,
            identity: identity
        )
    }

    /// Parses the season/episode out of a Stremio series content id of the form
    /// `tt1234567:2:5` (imdb-id : season : episode). Returns `(nil, nil)` for
    /// movies or ids without the trailing numbers.
    private static func seasonEpisode(fromContentId contentId: String) -> (season: Int?, episode: Int?) {
        let parts = contentId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let season = Int(parts[parts.count - 2]), let episode = Int(parts[parts.count - 1]) else {
            return (nil, nil)
        }
        return (season, episode)
    }

    private static func episodeNumbers(fromSubtitle subtitle: String) -> (season: Int, episode: Int)? {
        let pattern = #"S(\d+)\s*[·.\-–—]?\s*E(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(
                  in: subtitle,
                  range: NSRange(subtitle.startIndex..., in: subtitle)
              ),
              let seasonRange = Range(match.range(at: 1), in: subtitle),
              let episodeRange = Range(match.range(at: 2), in: subtitle),
              let season = Int(subtitle[seasonRange]),
              let episode = Int(subtitle[episodeRange]) else { return nil }
        return (season, episode)
    }

    private static func runtimeSeconds(_ runtime: String?) -> Double? {
        if let clock = NuvioClockRuntime.seconds(runtime) { return clock }
        guard let runtime = runtime?.lowercased(), !runtime.isEmpty else { return nil }
        let hours = firstRuntimeNumber(runtime, pattern: #"(\d+)\s*h"#) ?? 0
        let minutes = firstRuntimeNumber(runtime, pattern: #"(\d+)\s*m(?:in)?"#)
            ?? (hours == 0 ? firstRuntimeNumber(runtime, pattern: #"^\s*(\d+)\s*$"#) : 0)
        let seconds = (hours * 60 + (minutes ?? 0)) * 60
        return seconds > 0 ? Double(seconds) : nil
    }

    private static func firstRuntimeNumber(_ value: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return Int(value[range])
    }

    @ViewBuilder
    private func playerScreen(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        httpHeaders: [String: String],
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?
    ) -> some View {
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        let store = ProfileSettings.store(for: profileViewModel.activeProfile?.id)
        let autoPlayNext = store.object(forKey: SettingsKey.autoPlayNext) as? Bool ?? true
        let autoPlayNextCountdown = store.object(forKey: SettingsKey.autoPlayNextCountdown) as? Int ?? 10
        PlayerView(
            url: url,
            meta: meta,
            subtitle: subtitle,
            httpHeaders: httpHeaders,
            externalSubtitles: externalSubtitles,
            resumeFrom: resumeFrom,
            playbackOrigin: playbackOrigin,
            episodes: isTrailer ? [] : playbackEpisodes,
            currentEpisode: isTrailer ? nil : playbackCurrentEpisode,
            autoPlayNextEnabled: autoPlayNext,
            autoPlayNextCountdownSeconds: autoPlayNextCountdown,
            resolveNextStream: (isTrailer || !meta.isSeries) ? nil : { episode in
                await Self.resolveNextEpisodeStream(episode: episode, profileId: profileViewModel.activeProfile?.id, meta: meta)
            },
            reloadCurrentStream: isTrailer ? nil : { excludedURLs, cachedOnly in
                let profileId = profileViewModel.activeProfile?.id
                let excluded = Set(excludedURLs)
                if let episode = playbackCurrentEpisode {
                    return await Self.resolveStream(
                        contentId: episode.id,
                        type: "series",
                        subtitleLine: "S\(episode.season) · E\(episode.episode) · \(episode.title)",
                        profileId: profileId,
                        excludingURLs: excluded,
                        meta: meta,
                        allowCinemaCopy: true,
                        requireCached: cachedOnly
                    )
                }
                return await Self.resolveStream(
                    contentId: meta.id,
                    type: meta.type,
                    subtitleLine: subtitle,
                    profileId: profileId,
                    excludingURLs: excluded,
                    meta: meta,
                    allowCinemaCopy: true,
                    requireCached: cachedOnly
                )
            },
            fetchPlaybackSources: isTrailer ? nil : { contentId, type in
                await Self.fetchSources(
                    contentId: contentId,
                    type: type,
                    profileId: profileViewModel.activeProfile?.id,
                    runtime: meta.runtime
                )
            },
            resolvePlaybackStream: isTrailer ? nil : { stream, contentId, subtitleLine in
                await Self.resolveChosenStream(
                    stream,
                    contentId: contentId,
                    subtitleLine: subtitleLine,
                    profileId: profileViewModel.activeProfile?.id
                )
            },
            onFinished: isTrailer ? {
                #if !os(iOS)
                if tvMiniPlayback != nil {
                    closeTVMiniPlayer()
                    return
                }
                #endif
                withAnimation(.easeInOut(duration: 0.24)) {
                    activeScreen = .details(id: meta.id, type: meta.type)
                }
            } : nil,
            onPlaybackStarted: {
                playbackDidStart = true
            },
            onPlayRecommendation: { recMeta, playManually in
                leavePlayer(meta: meta, subtitle: subtitle)
                playRecommendedTitle(meta: recMeta, playManually: playManually)
            },
            onOpenRecommendationDetails: { recMeta in
                leavePlayer(meta: meta, subtitle: subtitle)
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: recMeta.id, type: recMeta.type)
                }
            }
        ) {
            leavePlayer(meta: meta, subtitle: subtitle)
        }
        .onAppear {
            Task {
                await PosterArtworkCache.shared.purge()
                await BackdropImageCache.shared.purge()
            }
        }
    }

    private func playRecommendedTitle(meta: NuvioMeta, playManually: Bool) {
        if playManually || meta.isSeries {
            withAnimation(.easeInOut(duration: 0.28)) {
                openDetailsRoot(id: meta.id, type: meta.type)
            }
            return
        }

        let profileId = profileViewModel.activeProfile?.id
        Task {
            let prepared = await Self.resolveStream(
                contentId: meta.id,
                type: meta.type,
                subtitleLine: "",
                profileId: profileId,
                meta: meta
            )
            guard !Task.isCancelled else { return }
            if let prepared {
                presentPlayback(
                    url: prepared.url,
                    meta: meta,
                    subtitle: prepared.subtitleLine,
                    externalSubtitles: prepared.subtitles,
                    resumeFrom: nil,
                    httpHeaders: prepared.httpHeaders
                )
            } else {
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: meta.id, type: meta.type)
                }
            }
        }
    }

    private func dismissPlayer(meta: NuvioMeta, subtitle: String) {
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        withAnimation(.easeInOut(duration: 0.24)) {
            switch playbackOrigin {
            case .details:
                // A stream that never reached playback should return to the
                // exact decision point so another source is one click away.
                reopenStreamPickerOnDetails = !playbackDidStart && !isTrailer
                reopenStreamPickerEpisode = reopenStreamPickerOnDetails ? playbackCurrentEpisode : nil
                activeScreen = .details(id: meta.id, type: meta.type)
            case .cloudLibrary:
                activeScreen = .main
            case .main:
                activeScreen = (isTrailer || meta.isSeries)
                    ? .details(id: meta.id, type: meta.type)
                    : .main
            }
        }
    }
}


private struct SimklHomeLoadingDebugReport: View {
    let report: String

    var body: some View {
        VStack(spacing: 12) {
            Text("SIMKL DEBUG REPORT")
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundColor(.yellow)

            ScrollView {
                Text(report)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 250)
            .padding(16)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))

            Text("Read or screenshot this report and send it to the developer.")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.66))
        }
        .padding(22)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.yellow.opacity(0.45), lineWidth: 1)
        }
    }
}

/// Shown between login and who's-watching while the first account pull is in
/// flight, so profile names arrive before the selection grid renders.
private struct AccountSyncWaitView: View {
    var body: some View {
        VStack(spacing: 26) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(1.6)

            Text("Syncing your account")
                .font(.custom("Inter-Bold", size: 44))
                .foregroundColor(.white)

            Text("Hang tight while we import your profiles and watch history.")
                .font(.custom("Inter-Regular", size: 28))
                .foregroundColor(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Give the focus engine somewhere to land; with no focusable view on
        // screen a Menu press would quit the app.
        .focusable()
    }
}

/// Root background that reads the appearance settings from the active profile's
/// store (through the inherited `.defaultAppStorage`), so the theme color follows
/// the selected profile rather than being shared across all profiles.
private struct ProfileScopedRootBackground: View {
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue

    var body: some View {
        Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
    }
}

/// Full-screen backdrop that crossfades between images without flashing the
/// placeholder colour. `AsyncImage(url:).id(url)` tears the current image down
/// the instant the URL changes and shows its placeholder until the next image
/// decodes — which is the "blink" seen when focus moves slowly poster-by-poster.
/// This keeps the current image on screen, decodes the next one in the
/// background, and only then fades it in. Rapid URL changes (fast scrolling)
/// cancel the in-flight load via `.task(id:)`, so the visible image never
/// changes mid-scroll.
///
/// `alignment` controls which edge of a taller/wider image stays visible when
/// aspect-filled (Android Modern Home uses top-trailing for hero art so faces
/// and subjects aren't cropped off the top).
/// Shared by Home and the Calendar hero — internal (not private) so
/// `CalendarView` can present the same crossfading backdrop.
struct CrossfadingBackdrop: View {
    let url: String?
    let placeholder: Color
    /// Crop anchor for `.fill`. Collection folder heroes use `.topTrailing`
    /// (Android `Alignment.TopEnd`); title posters keep center.
    var alignment: Alignment = .center
    /// Row (y) and column (x) of the title this art belongs to. Moving
    /// along a row slides the new art in from that side while the old
    /// drifts the other way more slowly, as a parallax; other changes
    /// just crossfade.
    var gridPosition: CGPoint? = nil
    /// Slide between titles (Home). Elsewhere the art only crossfades and
    /// isn't overscanned.
    var parallax = false
    /// The `gridPosition` row that is a carousel. Moving along it pages the
    /// art as the iPhone's hero does — each slide's art travels the full
    /// width while the picture inside moves at half that — instead of the
    /// short nudge and crossfade the rows get.
    var pagedRow: CGFloat? = nil
    /// Slides in that carousel, so stepping from the last to the first
    /// carries on forward rather than sweeping back.
    var pageCount = 0

    @State private var image: UIImage?
    @State private var loadedURL: String?
    @State private var outgoingImage: UIImage?
    @State private var outgoingOpacity = 0.0
    @State private var imageOpacity = 1.0
    @State private var imageShift: CGFloat = 0
    @State private var outgoingShift: CGFloat = 0
    @State private var lastGridPosition: CGPoint?
    /// Whether each picture is moving as a carousel page rather than a nudge.
    /// Kept per picture: one shared flag let a later change switch the
    /// outgoing picture's layout halfway through its slide, and it jumped to
    /// the window's full speed instead of half of it.
    @State private var isPaging = false
    @State private var outgoingIsPaging = false
    /// How far the art travels, as a fraction of the width.
    private static let slideDistance: CGFloat = 0.04
    /// With `parallax`, the art is overscanned (see `backdropImage`) and the
    /// whole overscan hangs below the screen, this fraction of its height.
    /// Home's scroll drift (`TVHomeParallaxScroll`) lifts the art by at most
    /// this much, so its bottom edge never comes into view.
    static let parallaxBleed: CGFloat = slideDistance * 2
    /// How far a paged picture moves inside its travelling window.
    private static let pageDepth: CGFloat = 0.5
    private static var pageDuration: Double { HeroPageEdge.duration }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                placeholder
                if let outgoingImage {
                    pane(outgoingImage, shift: outgoingShift, paging: outgoingIsPaging, size: proxy.size)
                        .opacity(outgoingOpacity)
                }
                if let image {
                    pane(image, shift: imageShift, paging: isPaging, size: proxy.size)
                        .opacity(imageOpacity)
                        .id(loadedURL)
                }
            }
            // Portrait poster fallbacks must be cropped inside the screen, not
            // enlarge the root Home layout and let tvOS pan the hero offscreen.
            // The parallax overscan below the screen stays, for the drift.
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(BleedBelowRect(bleed: parallax ? Self.parallaxBleed : 0))
        }
        .task(id: url) {
            guard let url, url != loadedURL, let imageURL = URL(string: url) else {
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            let position = gridPosition
            // Where the caret was, read before the download. Recorded after it,
            // a quick second step was measured from a position two steps back
            // and could slide the wrong way.
            let previousPosition = lastGridPosition
            lastGridPosition = position
            guard let loaded = await BackdropImageCache.shared.image(for: imageURL) else { return }
            // Some catalog add-ons (including BetterPosters) only provide a
            // poster URL. PosterCard uses that same image for its landscape
            // state, so allow the full-screen aspect-fill to use it as well.
            // `.task(id:)` cancels when `url` changes, so reaching here means this
            // URL is still the focused one. Cancellation leaves the old image up.
            guard !Task.isCancelled else { return }
            let previousImage = image
            if previousImage != nil {
                outgoingImage = previousImage
                outgoingOpacity = 1
            }
            var slideDirection: CGFloat = 0
            var paging = false
            if let position, let last = previousPosition, position.y == last.y, position.x != last.x {
                slideDirection = position.x > last.x ? 1 : -1
                if let pagedRow, position.y == pagedRow {
                    paging = true
                    let lastIndex = CGFloat(pageCount - 1)
                    if pageCount > 2, last.x == lastIndex, position.x == 0 { slideDirection = 1 }
                    if pageCount > 2, last.x == 0, position.x == lastIndex { slideDirection = -1 }
                }
            }
            if !parallax { slideDirection = 0 }
            paging = paging && slideDirection != 0 && previousImage != nil
            // The picture leaving keeps the layout it was moving in.
            outgoingIsPaging = isPaging || paging
            image = loaded
            loadedURL = url
            isPaging = paging

            if paging {
                // Both opaque: the new slide's art pushes the old one off.
                outgoingOpacity = 1
                imageOpacity = 1
                imageShift = slideDirection
                outgoingShift = 0
                withAnimation(HeroPageEdge.animation) {
                    imageShift = 0
                    outgoingShift = -slideDirection
                }
                try? await Task.sleep(nanoseconds: UInt64(Self.pageDuration * 1_000_000_000))
                guard !Task.isCancelled, loadedURL == url else { return }
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }

            imageOpacity = previousImage == nil ? 1 : 0
            // Overscaled slightly in `backdropImage`, so the shifted art
            // never shows its edge.
            imageShift = previousImage == nil ? 0 : slideDirection * Self.slideDistance
            outgoingShift = 0

            withAnimation(.easeOut(duration: 0.45)) {
                imageOpacity = 1
                outgoingOpacity = 0
                imageShift = 0
                outgoingShift = -slideDirection * Self.slideDistance * 0.5
            }

            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, loadedURL == url else { return }
            outgoingImage = nil
            outgoingOpacity = 0
        }
    }

    /// One picture at `shift` widths from its place. Paging moves a window by
    /// the whole shift and the picture inside it back by half, as the
    /// iPhone's carousel does; otherwise the picture itself nudges.
    @ViewBuilder
    private func pane(_ uiImage: UIImage, shift: CGFloat, paging: Bool, size: CGSize) -> some View {
        if paging {
            backdropImage(uiImage, size: size)
                .offset(x: -shift * size.width * Self.pageDepth)
                .frame(width: size.width, height: size.height)
                .clipShape(BleedBelowRect(bleed: Self.parallaxBleed))
                .offset(x: shift * size.width)
        } else {
            backdropImage(uiImage, size: size)
                .offset(x: shift * size.width)
        }
    }

    @ViewBuilder
    private func backdropImage(_ uiImage: UIImage, size: CGSize) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .aspectRatio(contentMode: .fill)
            // Alignment anchors the crop when the filled image overflows the
            // screen — critical for tall hero art (collection folder backdrops).
            .frame(width: size.width, height: size.height, alignment: alignment)
            // Just enough overscan that the sliding art never shows its edge.
            // Grown from the top, so the top of the picture stays on screen
            // and the extra height hangs below it for the scroll drift.
            .scaleEffect(parallax ? 1 + Self.parallaxBleed : 1, anchor: .top)
            .clipShape(BleedBelowRect(bleed: parallax ? Self.parallaxBleed : 0))
    }
}

/// A rectangle clip extended below its frame by `bleed` of its height.
struct BleedBelowRect: Shape {
    var bleed: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * (1 + bleed)))
    }
}

extension CrossfadingBackdrop: Equatable {
    static func == (lhs: CrossfadingBackdrop, rhs: CrossfadingBackdrop) -> Bool {
        lhs.url == rhs.url
            && lhs.placeholder == rhs.placeholder
            && lhs.alignment == rhs.alignment
            && lhs.gridPosition == rhs.gridPosition
            && lhs.parallax == rhs.parallax
            && lhs.pagedRow == rhs.pagedRow
            && lhs.pageCount == rhs.pageCount
    }
}

/// Which side a hero carousel's next slide comes in from, as on the iPhone:
/// forward from the trailing edge, back from the leading, and the step from
/// the last slide to the first still forward.
enum HeroPageEdge {
    /// One clock for a page: the text's push and the art's slide both run on
    /// it, so they arrive together as the iPhone's swipe moves both at once.
    static let duration: Double = 0.45
    static var animation: Animation { .easeInOut(duration: duration) }

    /// Loads the art of the slides beside `index`, so paging to one starts its
    /// slide at once instead of after a download.
    ///
    /// `logos`: these are title logos, which `CachedHeroLogo` shows only once
    /// their dark ink is lightened (`DarkLogoInk`). That is done here too, or
    /// the first time a slide comes in its logo appears afterwards, in place.
    static func prefetch(_ urls: [String?], around index: Int, logos: Bool = false) {
        guard urls.count > 1 else { return }
        let neighbours = [index + 1, index - 1].map { ($0 + urls.count) % urls.count }
        for i in Set(neighbours) {
            guard let raw = urls[i], let url = URL(string: raw) else { continue }
            Task.detached(priority: .utility) {
                guard let image = await BackdropImageCache.shared.image(for: url), logos else { return }
                _ = await DarkLogoInk.lightened(image, url: url)
            }
        }
    }

    static func edge(from old: Int, to new: Int, count: Int) -> Edge {
        if count > 2, old == count - 1, new == 0 { return .trailing }
        if count > 2, old == 0, new == count - 1 { return .leading }
        return new >= old ? .trailing : .leading
    }
}

/// A hero carousel's text, paged like the iPhone's: the next slide comes in
/// from one side as the current one leaves by the other, on the art's clock.
///
/// Driven by hand rather than by a transition. A transition is fixed when
/// its view is drawn, so a slide shown after paging right still left to the
/// left when the next press went back.
struct HeroPager<Content: View>: View {
    let index: Int
    let count: Int
    var alignment: Alignment = .bottomLeading
    @ViewBuilder let content: (Int) -> Content

    /// Slides on screen, back to front: the leaving one, then the current.
    @State private var order: [Int] = []
    /// Each slide's offset, in widths.
    @State private var shifts: [Int: CGFloat] = [:]
    @State private var width: CGFloat = 0

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(order.isEmpty ? [index] : order, id: \.self) { slide in
                content(slide)
                    .offset(x: (shifts[slide] ?? 0) * width)
            }
        }
        // The hero's whole width, so a slide travels fully off and on screen
        // rather than by the width of its text.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { if order.isEmpty { order = [index] } }
        .onChange(of: index) { old, new in
            guard old != new else { return }
            let direction: CGFloat = HeroPageEdge.edge(from: old, to: new, count: count) == .trailing ? 1 : -1
            var placing = Transaction()
            placing.disablesAnimations = true
            withTransaction(placing) {
                order = [old, new]
                shifts = [old: 0, new: direction]
            }
            DispatchQueue.main.async {
                withAnimation(HeroPageEdge.animation) {
                    shifts[new] = 0
                    shifts[old] = -direction
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + HeroPageEdge.duration) {
                    guard order.last == new else { return }
                    withTransaction(placing) {
                        order = [new]
                        shifts = [new: 0]
                    }
                }
            }
        }
    }
}

extension TVHomeSection {
    /// One Home row per synced collection, its folders as cards. Shared by
    /// tvOS, macOS and the iPhone so each shows the same collections.
    static func collectionRows() -> [TVHomeSection] {
        let disabledCollectionIds = TVHomeCatalogOrder.disabledCollectionIds()
        let stored = CollectionsStore.collections()
        var sections: [TVHomeSection] = []
        for collection in stored {
            if disabledCollectionIds.contains(collection.id) {
                continue
            }
            // Keep every folder card — including empty / TMDB / Trakt-only.
            // Previously those were dropped, so a collection with no add-on
            // catalogs never appeared on Home even though sync had it.
            let folders: [TVCollectionFolderItem] = collection.folders.map { folder in
                TVCollectionFolderItem(
                    collectionId: collection.id,
                    folder: folder,
                    sources: folder.resolvedSources,
                    viewMode: collection.viewMode,
                    showAllTab: collection.showAllTab
                )
            }
            if folders.isEmpty {
                continue
            }
            sections.append(
                TVHomeSection(
                    id: "\(TVHomeSection.collectionIdPrefix)\(collection.id)",
                    title: collection.title,
                    items: [],
                    isPinnedCollection: collection.pinToTop,
                    collectionFolders: folders
                )
            )
        }
        return sections
    }
}

/// How far Home's rows have scrolled, for the backdrop's parallax.
@Observable
final class TVHomeParallax {
    var offset: CGFloat = 0
}

/// Reports Home's scroll position to the parallax. tvOS 17 has no scroll
/// geometry, so there the backdrop simply stays put.
struct TVHomeScrollTracker: ViewModifier {
    let parallax: TVHomeParallax

    func body(content: Content) -> some View {
        if #available(tvOS 18.0, macOS 15.0, iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                parallax.offset = offset
            }
        } else {
            content
        }
    }
}

/// Grid View's hero art, which scrolls with the page, held back to a fraction
/// of that scroll so the rows slide over it. Unanimated: it follows the
/// scroll view frame by frame.
struct TVGridHeroParallaxScroll: ViewModifier {
    let parallax: TVHomeParallax?
    private static let rate: CGFloat = 0.45
    /// The hero's height; past it the art is off screen anyway.
    private static let maxScroll: CGFloat = 820

    func body(content: Content) -> some View {
        let scrolled = min(max(parallax?.offset ?? 0, 0), Self.maxScroll)
        content.offset(y: scrolled * Self.rate)
    }
}

/// Home's backdrop drifting up behind the rows at a fraction of their
/// scroll, eased so the focus engine's row-by-row jumps glide.
struct TVHomeParallaxScroll: ViewModifier {
    let parallax: TVHomeParallax
    /// The backdrop's height. The drift stops at the overscan hanging below
    /// it (`CrossfadingBackdrop.parallaxBleed`): any further and the art's
    /// bottom edge showed above the rows, with as much cut off the top.
    let height: CGFloat
    private static let rate: CGFloat = 0.3

    func body(content: Content) -> some View {
        let maxDrift = height * CrossfadingBackdrop.parallaxBleed
        let drift = min(max(parallax.offset, 0) * Self.rate, maxDrift)
        content
            .offset(y: -drift)
            .animation(.easeOut(duration: 0.35), value: drift)
    }
}

/// Plays the focused title's trailer in the Home backdrop, with sound when
/// Trailer Preview Sound is on.
///
/// The hero art changes with every card focus passes over, so nothing starts
/// until focus settles: `.task(id:)` cancels the wait the moment the hero
/// moves on. Once it has settled briefly the player is mounted paused, so the
/// trailer is resolved and buffered while the rest of the delay runs, and is
/// revealed when the delay ends rather than a lookup and a buffer after it.
/// Titles without one simply never become visible and the artwork stays.
private struct HomeHeroTrailer: View {
    let meta: NuvioMeta?
    /// True while a trailer is drawing, false once it ends or is torn down —
    /// Grid View's slideshow holds its slide for the length of the trailer.
    var onPlayingChange: (Bool) -> Void = { _ in }

    @AppStorage(SettingsKey.trailersEnabled) private var trailersEnabled = true
    /// The Trailer Delay setting, in Layout and Playback.
    @AppStorage(SettingsKey.trailerDelay) private var trailerDelay = 7
    /// Titles rather than bare flags: they are what stop a stale timer from
    /// starting a trailer for a title the backdrop has already moved past.
    @State private var preparedMetaID: String?
    @State private var shownMetaID: String?
    #if os(macOS)
    /// Whether Omni is the active app. With sound on, a trailer that kept
    /// playing while another app is in front would talk over whatever is
    /// being done there, so it stops and restarts on return.
    @State private var appIsActive = NSApp?.isActive ?? true
    #endif

    /// How long focus must rest before a trailer is resolved at all. Passing
    /// across a row should not resolve one per title.
    private static let settleDelay = 1.5

    /// Crops the black bars a scope trailer carries inside its own frame.
    ///
    /// The layer is already `resizeAspectFill`, so a 16:9 trailer fills the
    /// 16:9 backdrop exactly — but most trailers are 2.39:1 letterboxed into a
    /// 16:9 file, and those bars are pixels in the video, not layout. Aspect
    /// rules cannot remove them; only a zoom can. 16:9 over 2.39:1 is 1.34, so
    /// this is the factor that makes a scope trailer's *image* fill the
    /// backdrop. It costs the same 25% crop on a trailer that was genuinely
    /// 16:9, which is the trade: this is ambient art behind the hero text,
    /// where a slightly tighter framing reads as intent and a black band
    /// across the top does not.
    /// 2.39 ÷ (16/9) = 1.34.
    private static let letterboxCrop: CGFloat = 2.39 / (16.0 / 9.0)

    var body: some View {
        ZStack {
            if let meta, preparedMetaID == meta.id {
                TrailerPreviewPlayer(
                    meta: meta,
                    isActive: shownMetaID == meta.id,
                    onPlaybackReady: { onPlayingChange(true) },
                    onPlaybackFinished: { onPlayingChange(false) },
                    logLabel: "hero"
                )
                .id(meta.id)
                .scaleEffect(Self.letterboxCrop)
                .onDisappear { onPlayingChange(false) }
            }
        }
        .allowsHitTesting(false)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appIsActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appIsActive = true
        }
        #endif
        .task(id: trailerIdentity) {
            preparedMetaID = nil
            shownMetaID = nil
            guard trailersEnabled, appIsFrontmost, let id = meta?.id else { return }
            let delay = Double(max(0, trailerDelay))
            let settle = min(delay, Self.settleDelay)
            try? await Task.sleep(for: .seconds(settle))
            guard !Task.isCancelled else { return }
            preparedMetaID = id
            try? await Task.sleep(for: .seconds(delay - settle))
            guard !Task.isCancelled else { return }
            shownMetaID = id
        }
    }

    /// Restarts the wait when the hero changes title, when the delay changes,
    /// and when trailers are switched off mid-view so a playing one is torn
    /// down.
    private var appIsFrontmost: Bool {
        #if os(macOS)
        appIsActive
        #else
        true
        #endif
    }

    private var trailerIdentity: String {
        "\(meta?.id ?? "none")\u{1f}\(trailersEnabled)\u{1f}\(trailerDelay)\u{1f}\(appIsFrontmost)"
    }
}

/// Small in-memory cache + loader for backdrop images so revisiting a poster is
/// instant (no decode flicker) and repeated focus changes don't refetch.
actor BackdropImageCache {
    static let shared = BackdropImageCache()

    /// NSCache is thread-safe, which lets a view read it while it is built.
    nonisolated(unsafe) private let cache = NSCache<NSString, UIImage>()

    /// The image if it is already decoded, without waiting. A hero slide made
    /// for paging reads this so its logo slides in with it, not after.
    nonisolated func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    init() {
        // Backdrops are shown at screen size. Retaining a bounded decoded-byte
        // budget avoids keeping dozens of full-resolution source images alive
        // after rapid focus changes.
        cache.totalCostLimit = 96 * 1024 * 1024
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await BackdropImageCache.shared.purge()
            }
        }
        #endif
    }

    func purge() {
        cache.removeAllObjects()
    }

    func image(for url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let decoded = downsampleBackdropImage(data: data) else { return nil }
        cache.setObject(decoded, forKey: key, cost: decoded.backdropDecodedByteCost)
        return decoded
    }
}

private func downsampleBackdropImage(data: Data) -> UIImage? {
    let maxPixelSize = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        * UIScreen.main.scale
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
    }
    let thumbnailOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelSize))
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(
        source,
        0,
        thumbnailOptions as CFDictionary
    ) else {
        return nil
    }
    return UIImage(cgImage: image)
}

private extension UIImage {
    var backdropDecodedByteCost: Int {
        #if os(macOS)
        guard let cgImage = shimCGImage else { return 0 }
        #else
        guard let cgImage else { return 0 }
        #endif
        return cgImage.bytesPerRow * cgImage.height
    }
}

/// Composites the active profile's avatar (catalog face or custom web image
/// over its accent circle)
/// into a static, circular bitmap for use as the profile tab's icon.
///
/// tvOS tab items can only display a still image, not a live `AsyncImage`/SwiftUI
/// view, so `ProfileAvatarView` can't be dropped into a `.tabItem` directly. We
/// draw the same composition off-screen once per avatar and hand the finished
/// bitmap to the tab bar; until it's ready (or when no avatar is set) the tab
/// falls back to the generic person symbol.
@MainActor
final class ProfileTabAvatarRenderer: ObservableObject {
    @Published private(set) var image: UIImage?
    /// The avatar id the current `image` (or in-flight render) belongs to, so we
    /// skip redundant work and ignore renders that finish after a profile swap.
    private var renderedAvatarId: String?

    /// Point size of the composited icon. tvOS scales tab images down to fit, so
    /// a generous size keeps the avatar crisp in the sidebar.
    private let diameter: CGFloat = 50

    func refresh(avatarId: String?) {
        guard let avatarId, !avatarId.isEmpty,
              let url = AvatarCatalogStore.shared.imageURL(for: avatarId) else {
            // No avatar chosen, or the catalog/custom URL is not available:
            // show the symbol. Clearing `renderedAvatarId` lets a later
            // refresh (once the catalog arrives) re-attempt the render.
            renderedAvatarId = nil
            image = nil
            return
        }
        guard avatarId != renderedAvatarId else { return }
        renderedAvatarId = avatarId
        image = nil
        let background = UIColor(
            AvatarCatalogStore.shared.item(for: avatarId)?.backgroundColor
                ?? Color(red: 0.12, green: 0.30, blue: 0.55)
        )
        Task { await render(avatarId: avatarId, url: url, background: background) }
    }

    private func render(avatarId: String, url: URL, background: UIColor) async {
        guard let face = await BackdropImageCache.shared.image(for: url) else { return }
        let size = CGSize(width: diameter, height: diameter)
        let composed = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            ctx.cgContext.addEllipse(in: rect)
            ctx.cgContext.clip()
            background.setFill()
            ctx.fill(rect)

            // Aspect-fill the (transparent-PNG) face inside the circle.
            let faceSize = face.size
            guard faceSize.width > 0, faceSize.height > 0 else { return }
            let scale = max(rect.width / faceSize.width, rect.height / faceSize.height)
            let drawSize = CGSize(width: faceSize.width * scale, height: faceSize.height * scale)
            let origin = CGPoint(x: (rect.width - drawSize.width) / 2,
                                 y: (rect.height - drawSize.height) / 2)
            face.draw(in: CGRect(origin: origin, size: drawSize))
        }.withRenderingMode(.alwaysOriginal)

        // Bail if the active profile changed while the face was downloading.
        guard renderedAvatarId == avatarId else { return }
        image = composed
    }
}

private struct TVMainTabView: View {
    @Binding var selectedTab: TVTab
    let activeProfile: Profile?
    @ObservedObject var searchViewModel: SearchViewModel
    @ObservedObject var netflixSearchViewModel: NetflixSearchViewModel
    @ObservedObject var libraryViewModel: LibraryViewModel
    @ObservedObject var homeStore: TVHomeStore
    let homeCatalogRevision: UInt
    let homeCollectionsRevision: UInt
    let isFullScreenOverlayPresented: Bool
    let detailsDidDisappearGeneration: UInt
    let accountEmail: String?
    let isAuthenticated: Bool
    let sessionNeedsReauthentication: Bool
    let isProfileSwitching: Bool
    let authManager: AuthManager
    let syncManager: NuvioSyncManager
    let onSwitchProfile: () -> Void
    let onChangeProfileAvatar: (String, String) -> Void
    let onChangeProfileName: (String, String) -> Void
    let onChangeProfilePin: (String, String?, String?) async -> Bool
    let onVerifyProfilePin: (String, String) async -> Bool
    let onSignIn: () -> Void
    let onSignOut: () -> Void
    let onNavigateToDetails: (String, String) -> Void
    let onRequestAccountRefresh: () -> Void
    let onOpenCollectionFolder: (TVCollectionFolderItem, String) -> Void
    let onResumePlayback: (ContinueWatchingItem) -> Void
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    let onLongPressCard: (NuvioMeta) -> Void
    /// Long press on a Continue Watching card, which gets its own resume-centric
    /// menu instead of the generic title actions.
    let onLongPressContinueWatching: (ContinueWatchingItem) -> Void
    let onOpenCloudLibrary: () -> Void
    let onPlayCloudFile: (URL, NuvioMeta) -> Void
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.discoverLocation) private var discoverLocation = "Search"
    @AppStorage(SettingsKey.searchStyle) private var searchStyle = SettingsDefault.searchStyle
    @AppStorage(SettingsKey.profileName) private var settingsProfileName = "Omni User"
    @StateObject private var profileTabAvatar = ProfileTabAvatarRenderer()
    @State private var showingReauthSheet = false
    #if os(tvOS)
    @ObservedObject private var sideMenu = TVSideMenuState.shared
    /// Tabs opened at least once. A tab is built the first time it is chosen
    /// and then kept, as `TabView` did, rather than every tab loading at launch.
    @State private var visitedTabs: Set<TVTab> = []
    /// True from launch until Home has its rows. While the menu is the only
    /// thing on screen that can take focus it would keep it, and the app
    /// would open with the menu out instead of on Home.
    @State private var isSideMenuParked = true
    /// True while Details or the player covers the tabs and for a moment
    /// after. Screens hand focus back to the card that was opened by leaving
    /// it the only thing focusable; the menu, being closest to the top-left
    /// corner, took focus first instead, and Search was left with every
    /// control disabled and no way back in.
    @State private var isSideMenuHeldForOverlay = false
    @State private var overlayHoldGeneration = 0
    #endif

    private var displayedProfile: Profile? {
        if isAuthenticated { return activeProfile }
        return activeProfile?.id == "guest" ? activeProfile : nil
    }

    /// Name shown on the profile tab, mirroring the sidebar header's
    /// display-name logic.
    private var profileTabTitle: String {
        guard let displayedProfile else { return "Omni Guest" }
        return ProfileDisplayName.resolve(profile: displayedProfile, settingsName: settingsProfileName)
    }

    var body: some View {
        #if os(macOS)
        // `.sidebarAdaptable` turns the tab bar into a real NSSplitView sidebar
        // with its own window toolbar. That chrome lives outside the scaled tvOS
        // canvas, so it cannot be sized with the rest of the UI — and the split
        // view was in the stack of the fullscreen-transition crash. Keep the
        // app's own tab bar, scaled with everything else. The menu column that
        // keyboard focus reaches is mounted above the whole container instead,
        // so it survives Details and the other overlays.
        //
        // And no `TabView` either. Its bar is not a window toolbar — the window
        // has none, and its title bar is transparent and zero-height — but a
        // strip inside the content, so hiding the bar's items and background
        // still left a grey band across the top of the canvas. The tabs are
        // stacked by hand instead, all mounted as `TabView` kept them, with the
        // selected one in front.
        withTabChrome(macTabs)
        #elseif os(tvOS)
        withTabChrome(tvTabs)
        #else
        if #available(tvOS 18.0, macOS 15.0, *) {
            withTabChrome(tabs.tabViewStyle(.sidebarAdaptable))
        } else {
            withTabChrome(tabs)
        }
        #endif
    }

    /// Everything that hung off the `TabView` and belongs to the tab container
    /// rather than to the tabs: the backdrop, the re-auth sheet, and the
    /// profile bookkeeping.
    ///
    /// It has to sit outside, because macOS no longer has a `TabView` to hang
    /// it on — and when this moved, the modifiers went with it and stopped
    /// running there at all.
    @ViewBuilder
    private func withTabChrome<Content: View>(_ content: Content) -> some View {
        content
        .background(Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea())
        .sheet(isPresented: $showingReauthSheet) {
            ReauthSheet(auth: authManager) {
                syncManager.beginPostLoginSync()
            }
        }
        .onAppear {
            AvatarCatalogStore.shared.loadIfNeeded()
            profileTabAvatar.refresh(avatarId: displayedProfile?.avatarId)
            #if os(macOS)
            MacMenuState.shared.profileAvatarId = displayedProfile?.avatarId
            MacMenuState.shared.profileName = profileTabTitle
            #endif
            if sessionNeedsReauthentication {
                showingReauthSheet = true
            }
        }
        .onChange(of: sessionNeedsReauthentication) { _, needsReauth in
            if needsReauth {
                showingReauthSheet = true
            }
        }
        .onChange(of: displayedProfile?.avatarId) { _, newValue in
            profileTabAvatar.refresh(avatarId: newValue)
            #if os(macOS)
            MacMenuState.shared.profileAvatarId = newValue
            #endif
        }
        #if os(macOS)
        // The name and avatar arrive after the profile does, and again on a
        // switch, so the menu row follows both rather than the first value it
        // happened to see.
        .onChange(of: displayedProfile?.id) { _, _ in
            MacMenuState.shared.profileAvatarId = displayedProfile?.avatarId
            MacMenuState.shared.profileName = profileTabTitle
        }
        .onChange(of: profileTabTitle) { _, name in
            MacMenuState.shared.profileName = name
        }
        #endif
        .onChange(of: selectedTab) { _, tab in
            if tab == .profile {
                onSwitchProfile()
            }
        }
        // Re-attempt once the catalog finishes loading, since the first refresh
        // can't resolve the avatar image before then.
        .onReceive(AvatarCatalogStore.shared.$items) { _ in
            profileTabAvatar.refresh(avatarId: displayedProfile?.avatarId)
        }
    }

    /// Search screen chosen in Settings → Layout & Discovery → Search Style.
    @ViewBuilder
    private var searchTab: some View {
        #if os(macOS)
        // Classic on the Mac whatever the style setting says. Netflix-style
        // is built around an on-screen A-Z grid driven by a remote and never
        // got keyboard support here — it claims no keys, so Search went dead
        // when the setting (synced across devices through iCloud) arrived as
        // "Netflix" from the Apple TV. A real keyboard types into the field.
        SearchView(
            viewModel: searchViewModel,
            showDiscover: discoverLocation == "Search",
            onContentClick: onNavigateToDetails,
            onLongPress: onLongPressCard
        )
        #else
        if searchStyle == "System" {
            // tvOS's own search UI: system keyboard and dictation, no inline
            // A-Z row of our own.
            SystemSearchView(
                viewModel: searchViewModel,
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        } else if searchStyle == "Classic" {
            SearchView(
                viewModel: searchViewModel,
                showDiscover: discoverLocation == "Search",
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        } else {
            NetflixSearchView(
                viewModel: netflixSearchViewModel,
                showDiscover: discoverLocation == "Search",
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        }
        #endif
    }

    /// The Home tab's content, shared by the tvOS `TabView` and the
    /// macOS stack below.
    @ViewBuilder
    private var homeTabContent: some View {
        TVHomeView(
            store: homeStore,
            repository: CinemetaCatalogRepository(),
            isActive: selectedTab == .home,
            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            isProfileSwitching: isProfileSwitching,
            contentIdentity: TVHomeContentIdentity(
                profileId: activeProfile?.id ?? "none",
                catalogRevision: homeCatalogRevision
            ),
            collectionsRevision: homeCollectionsRevision,
            sessionNeedsReauthentication: sessionNeedsReauthentication,
            onNavigateToDetails: onNavigateToDetails,
            onOpenCollectionFolder: onOpenCollectionFolder,
            onResumePlayback: onResumePlayback,
            onPlayContinueWatchingManually: onPlayContinueWatchingManually,
            onStartContinueWatchingFromBeginning: onStartContinueWatchingFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onLongPressCard: onLongPressCard,
            onLongPressContinueWatching: onLongPressContinueWatching,
            onRequestAccountRefresh: onRequestAccountRefresh,
            onRequestReauth: { showingReauthSheet = true }
        )
            .id(activeProfile?.id ?? "none")
    }

    /// The Search tab's content, shared by the tvOS `TabView` and the
    /// macOS stack below.
    @ViewBuilder
    private var searchTabContent: some View {
        searchTab
    }

    /// The Library tab's content, shared by the tvOS `TabView` and the
    /// macOS stack below.
    @ViewBuilder
    private var libraryTabContent: some View {
        LibraryView(
            viewModel: libraryViewModel,
            store: ProfileSettings.store(for: activeProfile?.id),
            onContentClick: onNavigateToDetails,
            onLongPress: onLongPressCard,
            onOpenCloudLibrary: onOpenCloudLibrary,
            onPlayCloudFile: onPlayCloudFile,
            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration
        )
            .id(activeProfile?.id ?? "none")
    }

    /// The Calendar tab's content, shared by the tvOS `TabView` and the
    /// macOS stack below.
    @ViewBuilder
    private var guideTabContent: some View {
        IPTVGuideView(isActive: selectedTab == .guide, onOpenChannel: onNavigateToDetails)
            .id(activeProfile?.id ?? "none")
    }

    private var calendarTabContent: some View {
        CalendarView(onContentClick: onNavigateToDetails, isActive: selectedTab == .calendar)
            .id(activeProfile?.id ?? "none")
    }

    /// The Settings tab's content, shared by the tvOS `TabView` and the
    /// macOS stack below.
    @ViewBuilder
    private var settingsTabContent: some View {
        SettingsView(
            activeProfile: displayedProfile,
            accountEmail: accountEmail,
            isAuthenticated: isAuthenticated,
            sessionNeedsReauthentication: sessionNeedsReauthentication,
            onChangeProfileName: onChangeProfileName,
            onChangeProfileAvatar: onChangeProfileAvatar,
            onChangeProfilePin: onChangeProfilePin,
            onVerifyProfilePin: onVerifyProfilePin,
            onSignIn: {
                if sessionNeedsReauthentication {
                    showingReauthSheet = true
                } else {
                    onSignIn()
                }
            },
            onSignOut: onSignOut
        )
    }
    #if os(macOS)
    /// The tabs without a `TabView`: this app draws its own menu, and SwiftUI's
    /// bar only took a strip off the top of the canvas.
    ///
    /// Every tab stays mounted, as it did inside the `TabView`, so switching
    /// back to one does not rebuild it — Home's shelves, the Library grid and
    /// the Calendar's month all survive the round trip.
    @ViewBuilder
    private var macTabs: some View {
        ZStack {
            macTab(.home) { homeTabContent }
            macTab(.search) { searchTabContent }
            macTab(.guide) { guideTabContent }
            macTab(.library) { libraryTabContent }
            macTab(.calendar) { calendarTabContent }
            macTab(.settings) { settingsTabContent }
        }
    }

    @ViewBuilder
    private func macTab<Content: View>(
        _ tab: TVTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isCurrent = selectedTab == tab
        content()
            // Every tab stays mounted in one stack, so a tab that measured
            // taller than the screen grew the stack for all of them, and it
            // was re-centred: every screen, the menu and the player's title
            // rose off the top. Each tab takes exactly the space offered.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .opacity(isCurrent ? 1 : 0)
            .allowsHitTesting(isCurrent)
            .accessibilityHidden(!isCurrent)
            .zIndex(isCurrent ? 1 : 0)
    }
    #endif

    #if os(tvOS)
    /// The tabs without the system sidebar `TabView`, under the app's own menu.
    ///
    /// The system sidebar collapses to a pill carrying the tab's name as well
    /// as its icon, and has no option to show the icon alone, which is how
    /// the menu reads on the Mac. So the Apple TV draws its own, as the Mac
    /// does. Hidden tabs are faded out, which also takes them out of the focus
    /// engine, and are kept mounted once visited so switching back to one
    /// does not rebuild it.
    @ViewBuilder
    private var tvTabs: some View {
        ZStack(alignment: .topLeading) {
            tvTab(.home) { homeTabContent }
            tvTab(.search) { searchTabContent }
            tvTab(.guide) { guideTabContent }
            tvTab(.library) { libraryTabContent }
            tvTab(.calendar) { calendarTabContent }
            tvTab(.settings) { settingsTabContent }

            TVSideMenu(
                selectedTab: $selectedTab,
                isParked: isSideMenuParked || isSideMenuHeldForOverlay
            )
            .zIndex(2)
        }
        .task {
            // Until Home has loaded and taken focus, or six seconds at most so
            // a launch on another tab is not left without a menu.
            for _ in 0..<60 where !homeStore.hasLoaded {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            isSideMenuParked = false
        }
        // Back from a screen that does not handle it opens the menu, as it did
        // with the system sidebar; Back on the menu itself is left unhandled,
        // so it leaves the app the same way.
        .onExitCommand(perform: sideMenu.isFocused ? nil : { sideMenu.requestFocus() })
        .onMoveCommand { direction in sideMenu.handleMove(direction) }
        .onChange(of: selectedTab, initial: true) { _, tab in
            visitedTabs.insert(tab)
        }
        .onChange(of: profileTabTitle, initial: true) { _, name in sideMenu.profileName = name }
        .onChange(of: profileTabAvatar.image, initial: true) { _, image in sideMenu.profileAvatar = image }
        .onChange(of: sideMenuSymbols, initial: true) { _, symbols in
            sideMenu.profileSymbol = symbols[0]
            sideMenu.settingsSymbol = symbols[1]
        }
        .onChange(of: isFullScreenOverlayPresented, initial: true) { _, presented in
            overlayHoldGeneration &+= 1
            if presented {
                isSideMenuHeldForOverlay = true
            } else {
                // Long enough for the screen's focus restore to land; a newer
                // overlay in the meantime keeps the hold.
                let generation = overlayHoldGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if overlayHoldGeneration == generation { isSideMenuHeldForOverlay = false }
                }
            }
        }
    }

    /// The profile and Settings icons, which show a warning while the
    /// session needs signing in again.
    private var sideMenuSymbols: [String] {
        [
            sessionNeedsReauthentication
                ? "person.crop.circle.badge.exclamationmark"
                : ProfileAvatarCatalog.symbolName(for: displayedProfile?.avatarId),
            sessionNeedsReauthentication ? "exclamationmark.circle" : TVTab.settings.symbol,
        ]
    }

    @ViewBuilder
    private func tvTab<Content: View>(
        _ tab: TVTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if visitedTabs.contains(tab) || selectedTab == tab {
            let isCurrent = selectedTab == tab
            content()
                .opacity(isCurrent ? 1 : 0)
                .accessibilityHidden(!isCurrent)
                .zIndex(isCurrent ? 1 : 0)
        }
    }
    #endif

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            // Keep profile switching as a regular tab on every supported tvOS
            // version. This compiles with the tvOS 26.5 SDK and remains visible
            // when the app is sideloaded onto tvOS 27.
            // The tab label carries the profile name + avatar icon so the menu
            // shows who's signed in instead of a generic "Profile" entry. Its
            // content stays empty: selecting it goes straight to profile
            // switching, while editing now lives in Settings.
            #if !os(macOS)
            Color.clear
                .tabItem {
                    Label {
                        // Mac shows the avatar alone: the sidebar row is narrow
                        // and the name adds nothing next to the picture.
                        #if os(macOS)
                        EmptyView()
                        #else
                        Text(profileTabTitle)
                        #endif
                    } icon: {
                        if sessionNeedsReauthentication {
                            Image(systemName: "person.crop.circle.badge.exclamationmark")
                        } else if let avatar = profileTabAvatar.image {
                            Image(uiImage: avatar).renderingMode(.original)
                        } else {
                            Image(systemName: ProfileAvatarCatalog.symbolName(for: displayedProfile?.avatarId))
                        }
                    }
                }
                .tag(TVTab.profile)
            #endif

            homeTabContent
                .tabItem {
                    Label(TVTab.home.title, systemImage: TVTab.home.symbol)
                }
                .tag(TVTab.home)

            searchTabContent
                .tabItem {
                    Label(TVTab.search.title, systemImage: TVTab.search.symbol)
                }
                .tag(TVTab.search)

            libraryTabContent
                .tabItem {
                    Label(TVTab.library.title, systemImage: TVTab.library.symbol)
                }
                .tag(TVTab.library)

            calendarTabContent
                .tabItem {
                    Label(TVTab.calendar.title, systemImage: TVTab.calendar.symbol)
                }
                .tag(TVTab.calendar)

            settingsTabContent
                .tabItem {
                    Label(
                        TVTab.settings.title,
                        systemImage: sessionNeedsReauthentication ? "exclamationmark.circle" : TVTab.settings.symbol
                    )
                }
                .tag(TVTab.settings)
        }
    }
}

#if os(tvOS)
/// Lets a screen hand focus to the menu — Back does, as the system sidebar
/// did — and lets the screens tell whether the menu holds it.
@MainActor
final class TVSideMenuState: ObservableObject {
    static let shared = TVSideMenuState()

    /// True while a menu row has focus, which is also when it is open.
    @Published fileprivate(set) var isFocused = false
    /// Bumped to ask the menu to take focus.
    @Published fileprivate(set) var focusRequest = 0
    /// Set by Home while its carousel is past the first slide: Left there
    /// pages back, so the menu must not be the thing to its left.
    @Published var carouselOwnsLeft = false
    /// The profile row and the Settings icon, published by `TVMainTabView`,
    /// which owns the profile. Held here so the menu drawn over Details shows
    /// the same rows as the one on the tabs.
    @Published var profileName = ""
    @Published var profileAvatar: UIImage?
    @Published var profileSymbol = TVTab.profile.symbol
    @Published var settingsSymbol = TVTab.settings.symbol
    /// When the focus engine last moved focus leftward, for telling a Left
    /// press that went somewhere from one that ran into the edge of the screen.
    private var lastLeftFocusMove = Date.distantPast
    /// Where the focused item sits on screen, from the last focus update.
    private var focusedFrame: CGRect?
    private var focusObserver: NSObjectProtocol?
    /// When focus last left the menu for the screen beside it.
    fileprivate var lastClose = Date.distantPast

    /// Focus left the menu a moment ago, so the screen can tell an arrival
    /// from the menu from one of its own moves.
    var justClosed: Bool { Date().timeIntervalSince(lastClose) < 0.5 }

    private init() {
        focusObserver = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let heading = context?.focusHeading ?? []
            let view = context?.nextFocusedItem as? UIView
            let frame = view.map { $0.convert($0.bounds, to: nil) }
            MainActor.assumeIsolated {
                guard let self else { return }
                if heading.contains(.left) { self.lastLeftFocusMove = Date() }
                self.focusedFrame = frame
            }
        }
    }

    func requestFocus() {
        focusRequest &+= 1
    }

    /// Left that found nothing to move to opens the menu, from any row and at
    /// any height. The menu's focus section only catches Left from about the
    /// height of its icon, so off a lower row the press was simply dropped.
    ///
    /// `onMoveCommand` also hears presses the focus engine did act on. With the
    /// keyboard the two arrive together, but on the Siri Remote the focus move
    /// can come well before or after the command, and a narrow timing window
    /// opened the menu on most ordinary Left presses. So a press only counts as
    /// hitting the edge when no leftward move happened anywhere near it *and*
    /// what is focused is already at the left edge of the screen.
    func handleMove(_ direction: MoveCommandDirection) {
        guard direction == .left, !isFocused else { return }
        let pressed = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.isFocused else { return }
            let movedLeft = self.lastLeftFocusMove > pressed.addingTimeInterval(-0.6)
            let atEdge = (self.focusedFrame?.minX ?? .infinity) < Self.leftEdgeLimit
            TVHomeDebugTrace.log(
                "sideMenu.leftPress movedLeft=\(movedLeft) focusedMinX=\(Int(self.focusedFrame?.minX ?? -1))"
            )
            guard !movedLeft, atEdge else { return }
            TVHomeDebugTrace.log("sideMenu.edgeLeft")
            self.requestFocus()
        }
    }

    /// The first card of a row starts at 128pt and the carousel's content at
    /// about the same; anything further right has more screen to its left.
    private static let leftEdgeLimit: CGFloat = 260
}

/// The Apple TV menu, drawn by the app as the Mac's is: the current tab's
/// icon alone in the top-left corner while closed, and a glass column of
/// every tab, icons and names, while it has focus.
///
/// It sits in a full-height focus section along the left edge, so Left off
/// the edge of any screen reaches it from whatever height it was pressed at.
/// Up and Down move along it, Select switches tab, Right goes back to the
/// screen.
private struct TVSideMenu: View {
    @Binding var selectedTab: TVTab
    /// Out of the focus engine's reach entirely; see
    /// `TVMainTabView.isSideMenuParked`.
    var isParked = false
    /// False over a page that is not a tab — Details — where the closed menu
    /// is a ☰ rather than the tab's icon, as on the Mac.
    var isShowingTabPage = true
    /// Replaces the plain tab switch, for the menu over Details, which also
    /// has to close Details to show the tab.
    var onChoose: ((TVTab) -> Void)? = nil
    /// Back closes the menu instead of being left to the screen. Over Details,
    /// Back unhandled here would close Details from under the open menu.
    var closesOnBack = false

    @ObservedObject private var state = TVSideMenuState.shared
    @FocusState private var focusedTab: TVTab?
    /// Set for a moment after a tab is chosen, so the rows give up focus and
    /// the focus engine places it on the new screen, as the system sidebar
    /// did. Cleared once focus has gone.
    @State private var isHandingOff = false
    /// Set while Back is bringing the menu up, so a carousel that is holding
    /// Left does not keep it out of reach.
    @State private var isSummoned = false

    @ObservedObject private var iptv = IPTVAvailability.shared

    /// Live TV only while the profile has an IPTV source.
    private var tabs: [TVTab] {
        let all: [TVTab] = [.profile, .home, .search, .guide, .library, .calendar, .settings]
        return iptv.hasSources ? all : all.filter { $0 != .guide }
    }

    private var isOpen: Bool { focusedTab != nil }

    /// Out of reach while the carousel owns Left — never while the menu itself
    /// has focus, which would throw focus out of it.
    private var yieldsToCarousel: Bool {
        state.carouselOwnsLeft && focusedTab == nil && !isSummoned
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 30, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            column
                .fixedSize()
                .background { panel }
                // Gone for a moment after a tab is chosen. Disabled alone, the
                // row kept focus and the new screen never got it; a view the
                // eye cannot see the focus engine cannot keep either.
                .opacity(isHandingOff ? 0 : 1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 40)
        .padding(.top, 44)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .focusSection()
        .ignoresSafeArea()
        .disabled(isHandingOff || isParked || yieldsToCarousel)
        .animation(.easeOut(duration: 0.2), value: isOpen)
        .onChange(of: focusedTab) { _, tab in
            TVHomeDebugTrace.log("sideMenu.focus \(tab?.rawValue ?? "nil") selected=\(selectedTab.rawValue)")
            state.isFocused = tab != nil
            if tab == nil, isHandingOff { isHandingOff = false }
            if tab == nil, !isHandingOff { state.lastClose = Date() }
            if tab != nil { isSummoned = false }
        }
        .onExitCommand(perform: closesOnBack && isOpen ? { handOff() } : nil)
        // The menu over Details goes with Details, possibly while it has
        // focus; left set, the tabs would think the menu still had it and
        // stop Back from opening it.
        .onDisappear { if focusedTab != nil { state.isFocused = false } }
        .onChange(of: state.focusRequest) { _, _ in
            TVHomeDebugTrace.log("sideMenu.request parked=\(isParked) yields=\(state.carouselOwnsLeft)")
            isSummoned = true
            // A beat later, once the menu is back in the focus engine's reach.
            DispatchQueue.main.async { focusedTab = selectedTab }
        }
    }

    @ViewBuilder
    private var column: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(tabs) { tab in
                // Closed, only the current tab's row is drawn, icon alone.
                // The same row stays when the menu opens, so focus is not
                // moved off it as the others appear.
                if isOpen || tab == selectedTab {
                    row(for: tab)
                }
            }
        }
        .padding(isOpen ? 14 : 0)
    }

    @ViewBuilder
    private var panel: some View {
        if isOpen {
            if #available(tvOS 26.0, *) {
                panelShape
                    .fill(Color.black.opacity(0.22))
                    .glassEffect(.regular, in: panelShape)
            } else {
                panelShape.fill(.ultraThinMaterial)
            }
        }
    }

    private func row(for tab: TVTab) -> some View {
        let isFocused = focusedTab == tab
        let isCurrent = selectedTab == tab
        return Button {
            choose(tab)
        } label: {
            HStack(spacing: 18) {
                icon(for: tab)
                    .frame(width: 38, height: 38)
                if isOpen {
                    Text(tab == .profile ? state.profileName : tab.title)
                        .font(.system(size: 28, weight: isCurrent ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundColor(isFocused ? .black : (isCurrent || !isOpen ? .white : .white.opacity(0.6)))
            .padding(.vertical, 14)
            .padding(.horizontal, 18)
            .frame(maxWidth: isOpen ? .infinity : nil, alignment: .leading)
            .background {
                Capsule(style: .continuous)
                    .fill(isFocused ? Color.white : (isOpen ? Color.clear : Color.black.opacity(0.35)))
            }
            .scaleEffect(isFocused ? 1.04 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
        }
        .buttonStyle(TVSideMenuRowStyle())
        .focused($focusedTab, equals: tab)
        .focusEffectDisabledIfAvailable()
    }

    @ViewBuilder
    private func icon(for tab: TVTab) -> some View {
        if !isOpen, !isShowingTabPage {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 28, weight: .medium))
        } else if tab == .profile, let profileAvatar = state.profileAvatar {
            Image(uiImage: profileAvatar)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .clipShape(Circle())
        } else {
            Image(systemName: tab == .profile ? state.profileSymbol : (tab == .settings ? state.settingsSymbol : tab.symbol))
                .font(.system(size: 28, weight: .medium))
        }
    }

    private func choose(_ tab: TVTab) {
        TVHomeDebugTrace.log("sideMenu.choose \(tab.rawValue)")
        if let onChoose {
            onChoose(tab)
        } else {
            selectedTab = tab
        }
        handOff()
    }

    /// Hand focus to the screen: with the rows briefly gone the focus engine
    /// has to look for it there.
    private func handOff() {
        isHandingOff = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { isHandingOff = false }
    }
}

/// No system lift or highlight: the row draws its own focus.
private struct TVSideMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}
#endif

@available(tvOS 27.0, *)
private struct TVSidebarProfileHeader: View {
    let profile: Profile?
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.profileName) private var settingsProfileName = "Omni User"

    var body: some View {
        #if os(macOS)
        // Mac shows the avatar alone, centred: the name and clock are already
        // in the menu bar and the window is narrower than a TV sidebar.
        TVSidebarAvatar(profile: profile, isFocused: isFocused)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .focusable(true)
            .focused($isFocused)
            .focusEffectDisabled()
            .onTapGesture(perform: action)
            .animation(.easeInOut(duration: 0.2), value: isFocused)
        #else
        HStack(spacing: 12) {
            TVSidebarAvatar(profile: profile, isFocused: isFocused)

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .layoutPriority(1)

                if isFocused {
                    Text("Change Profile")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white.opacity(0.72))
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            if !isFocused {
                TimelineView(.periodic(from: Date(), by: 30)) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 23, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .focusable(true)
        .focused($isFocused)
        .focusEffectDisabled()
        .onTapGesture(perform: action)
        .animation(.easeInOut(duration: 0.2), value: isFocused)
        #endif
    }

    private var displayName: String {
        ProfileDisplayName.resolve(profile: profile, settingsName: settingsProfileName)
    }
}

private struct TVSidebarAvatar: View {
    let profile: Profile?
    let isFocused: Bool

    var body: some View {
        ProfileAvatarView(
            avatarId: profile?.avatarId ?? ProfileAvatarCatalog.defaultId,
            size: 44,
            isFocused: isFocused,
            profileId: profile?.id
        )
        .scaleEffect(isFocused ? 1.12 : 1)
        .offset(y: isFocused ? -3 : 0)
        .shadow(color: .black.opacity(isFocused ? 0.32 : 0), radius: 12, x: 0, y: 8)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isFocused)
    }
}

enum ProfileDisplayName {
    static func resolve(profile: Profile?, settingsName: String) -> String {
        if let profileName = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !profileName.isEmpty {
            return profileName
        }
        let trimmed = settingsName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Omni User" : trimmed
    }
}

private final class TVHomeFocusWork {
    struct CachedVisibleSections {
        let signature: String
        let sections: [TVHomeSection]
    }
    var cachedVisibleSections: CachedVisibleSections?
    var defersOverlayPreparation = false
    var pendingOverlayRestoreCardID: String?
    /// Remains set until the restored card's actual focus callback runs. The
    /// shared FocusState can be updated before that callback, so it cannot be
    /// used as the restore-in-progress marker by itself.
    var restoringOverlayCardID: String?
    var restoreReleaseTask: Task<Void, Never>?
    var pendingFocusedMeta: NuvioMeta?
    var pendingFocusedFolder: TVCollectionFolderItem?
    var pendingSectionId: String?
    var focusSettleTask: Task<Void, Never>?
    var enrichedHeroMetadata: [String: NuvioMeta] = [:]
    /// Cards whose hero enrichment has been attempted, successful or not.
    var attemptedHeroEnrichmentKeys: Set<String> = []
    /// Rows whose artwork has already been pre-fetched, so entering a row
    /// repeatedly does not re-issue the same metadata requests.
    var artworkPrefetchedSectionIds: Set<String> = []
    /// Card whose row has already had its one corrective scroll pin. Re-pinning
    /// on every repeated focus report scrolls the row above across the lazy
    /// mount boundary, which relayouts and re-reports focus — an endless loop.
    var correctivelyPinnedCardKey: String?
    #if os(macOS)
    /// Re-entrancy guard: page filling is driven off the change notification,
    /// and refreshing the row posts more of them.
    var isFillingMacPages = false
    #endif
    /// Last card an `onFocus` actually ran to completion for. Repeat reports are
    /// detected against this, NOT against the `focusedCardID` FocusState: SwiftUI
    /// writes the new card into that binding before the callback fires, so a
    /// genuine sideways move already looks "current" and would be skipped —
    /// which stops the hero updating past the first tile in a row.
    var lastProcessedFocusCardKey: String?
    var pendingLandscapeFocusedId: String?
    var landscapeFocusTask: Task<Void, Never>?

    func cancelAll() {
        cachedVisibleSections = nil
        restoreReleaseTask?.cancel()
        focusSettleTask?.cancel()
        landscapeFocusTask?.cancel()
        restoreReleaseTask = nil
        focusSettleTask = nil
        landscapeFocusTask = nil
        pendingFocusedMeta = nil
        pendingFocusedFolder = nil
        pendingSectionId = nil
        pendingLandscapeFocusedId = nil
        defersOverlayPreparation = false
        pendingOverlayRestoreCardID = nil
        restoringOverlayCardID = nil
    }
}

/// Keeps each row's horizontal position even when that row is outside the
/// materialized vertical window. This deliberately is not observable: the row
/// owns the live `@State`, and the cache is only read when a row is remounted.
private final class TVHomeRowScrollStore {
    private var indices: [String: Int] = [:]

    func index(for sectionId: String) -> Int {
        indices[sectionId] ?? 0
    }

    func setIndex(_ index: Int, for sectionId: String) {
        indices[sectionId] = index
    }

    func removeAll() {
        indices.removeAll()
    }
}


struct TVReauthBannerView: View {
    let onSignIn: () -> Void
    var onDismiss: (() -> Void)? = nil
    @FocusState private var isButtonFocused: Bool
    @FocusState private var isDismissFocused: Bool

    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.22))
                    .frame(width: 46, height: 46)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.2))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("reauth_banner_title", fallback: "Account Sync Paused"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)

                Text(L10n.string(
                    "reauth_banner_subtitle",
                    fallback: "Your Nuvio session expired. Sign in to resume syncing your library, add-ons, and watch progress."
                ))
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(2)
            }

            Spacer(minLength: 16)

            Button(action: onSignIn) {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode")
                    Text(L10n.string("tvos_account_sign_in", fallback: "Sign In"))
                }
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(isButtonFocused ? .black : .white)
                .padding(.horizontal, 22)
                .frame(height: 48)
                .loginGlassCapsule(highlighted: isButtonFocused, prominent: true)
            }
            .buttonStyle(PosterCardButtonStyle())
            .nuvioFocusable()
            .focused($isButtonFocused)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(isButtonFocused ? 1.04 : 1)
            .animation(.easeOut(duration: 0.12), value: isButtonFocused)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(isDismissFocused ? .black : .white.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .loginGlassCapsule(highlighted: isDismissFocused)
                }
                .buttonStyle(PosterCardButtonStyle())
                .nuvioFocusable()
                .focused($isDismissFocused)
                .focusEffectDisabledIfAvailable()
                .scaleEffect(isDismissFocused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.12), value: isDismissFocused)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.32), lineWidth: 1.2)
                )
        )
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

struct TVHomeView: View {
    /// Failure sets a retry already ran against without improving them, keyed by
    /// the signature itself (which encodes the add-on set, so two profiles never
    /// share a verdict). Static because Home is torn down on every profile
    /// switch, and a per-view copy would forget the verdict exactly when the
    /// next entry needs it. A relaunch clears it, giving a genuinely transient
    /// outage a fresh try.
    @MainActor private static var unimprovedHomeFailures: Set<String> = []

    @ObservedObject var store: TVHomeStore
    let repository: CatalogRepository
    let isActive: Bool
    let isFullScreenOverlayPresented: Bool
    let detailsDidDisappearGeneration: UInt
    /// True while a freshly picked profile is being prepared. Keeps Home's own
    /// loader on screen for that whole beat, so the switch shows one screen
    /// instead of a cover handing over to a spinner.
    var isProfileSwitching: Bool = false
    let contentIdentity: TVHomeContentIdentity
    let collectionsRevision: UInt
    var sessionNeedsReauthentication: Bool = false
    let onNavigateToDetails: (String, String) -> Void
    let onOpenCollectionFolder: (TVCollectionFolderItem, String) -> Void
    let onResumePlayback: (ContinueWatchingItem) -> Void
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    var onLongPressCard: ((NuvioMeta) -> Void)? = nil
    /// Raised instead of `onLongPressCard` for cards in the Continue Watching
    /// row, which carry resume actions the generic title menu has no use for.
    var onLongPressContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    /// Asks the account for fresh data when Nuvio Sync owns Continue Watching.
    /// That row is read from the local ledger, so nothing else here would ever
    /// notice a title deleted on another device.
    var onRequestAccountRefresh: () -> Void = {}
    var onRequestReauth: () -> Void = {}

    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.heroEnabled) private var heroEnabled = true
    @AppStorage(SettingsKey.homeFeature) private var homeFeature = true
    /// Page shown by the featured carousel.
    @State private var featureIndex = 0
    /// A trailer is drawing behind Home. The featured carousel holds its slide
    /// for the length of it when auto-scroll is on.
    @State private var isHeroTrailerPlaying = false
    /// True while the featured block itself holds focus, which is what switches
    /// it between carousel mode and ordinary focus-following hero mode.
    @State private var isFeatureFocused = false
    @AppStorage(SettingsKey.fullscreenHeroBackdrop) private var fullscreenHeroBackdrop = true
    @AppStorage(SettingsKey.homeFrostedGlass) private var homeFrostedGlass = true
    @AppStorage(SettingsKey.homeFrostedGlassLiquid) private var homeFrostedGlassLiquid = false
    @AppStorage(SettingsKey.focusedPosterBackdropEnabled) private var focusedPosterBackdropEnabled = true
    @AppStorage(SettingsKey.focusedPosterBackdropDelay) private var focusedPosterBackdropDelay = 3
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @AppStorage(SettingsKey.hideUnreleased) private var hideUnreleased = false
    @AppStorage(SettingsKey.continueWatchingSort) private var continueWatchingSort = "Default"
    @AppStorage(SettingsKey.upNextFromFurthestEpisode) private var upNextFromFurthestEpisode = true
    @AppStorage(SettingsKey.showUnairedNextUp) private var showUnairedNextUp = true
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout
    @AppStorage(SettingsKey.heroCatalogs) private var heroCatalogsData = Data()
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.tmdbEnabled) private var tmdbEnabled = false
    @AppStorage(SettingsKey.tmdbLanguage) private var tmdbLanguage = "en"
    @AppStorage(SettingsKey.tmdbUseArtwork) private var tmdbUseArtwork = true
    @AppStorage(SettingsKey.tmdbUseBasicInfo) private var tmdbUseBasicInfo = true
    @AppStorage(SettingsKey.tmdbApplyToHome) private var tmdbApplyToHome = false
    @AppStorage(SettingsKey.smbLocalRowEnabled) private var smbLocalRowEnabled = true
    @AppStorage(SettingsKey.jellyfinLocalRowEnabled) private var jellyfinLocalRowEnabled = true

    @State private var isBannerDismissed = false

    @State private var localTitlesSection: TVHomeSection?
    @State private var jellyfinSection: TVHomeSection?
    @State private var isLoading = true
    @State private var focusedMeta: NuvioMeta?
    /// How far the rows have scrolled, read only by the backdrop's parallax
    /// so a scroll redraws the art, not Home.
    @State private var homeParallax = TVHomeParallax()
    /// Grid View's scroll position, for its hero art. Kept apart from
    /// `homeParallax`, whose changes drive the Modern layout's carousel handoff.
    @State private var gridParallax = TVHomeParallax()
    /// Collection folder currently focused on Home. When set, the hero shows
    /// emoji + folder title instead of title poster meta/description.
    @State private var focusedCollectionFolder: TVCollectionFolderItem?
    /// Row the settled focus lives in; the hero only shows Continue Watching
    /// context (episode line, time left) for cards focused in that row.
    @State private var focusedSectionId: String?
    @State private var landscapeFocusedId: String?
    @State private var focusWork = TVHomeFocusWork()
    @State private var rowScrollStore = TVHomeRowScrollStore()
    @State private var homeReloadTask: Task<Void, Never>?
    /// Add-on/catalog settings the last completed load actually read.
    @State private var lastLoadedInputSignature: String?
    @State private var rawContinueWatchingItems: [ContinueWatchingItem] = []
    @State private var continueWatching: [ContinueWatchingItem] = []
    @State private var upcomingItems: [ContinueWatchingItem] = []
    /// Derived once when Continue Watching changes. Recomputing these from the
    /// entire history inside `body` made every focus update scale with the
    /// number of loaded progress items.
    @State private var continueWatchingMetas: [NuvioMeta] = []
    @State private var upcomingMetas: [NuvioMeta] = []
    @State private var continueWatchingByMetaId: [String: ContinueWatchingItem] = [:]
    @State private var continueWatchingIndexByMetaId: [String: Int] = [:]
    @State private var continueWatchingIDs: [String] = []
    @State private var displayedProgressSource: TraktWatchProgressSource?
    @State private var continueWatchingRefreshGeneration = 0
    @State private var continueWatchingRefreshTask: Task<Void, Never>?
    @State private var simklLoadingDebugInfo: String?
    @State private var simklLoadingTimeoutTask: Task<Void, Never>?
    @State private var simklLoadingStartedAt: Date?
    @State private var isLoadingMoreContinueWatching = false
    /// Rows the current load still owes, rendered as spinner skeletons until
    /// their catalog answers. Empty whenever no load is in flight.
    @State private var homeLoadingPlaceholders: [TVHomeSection] = []
    @State private var watchedTitleKeys: Set<String> = []
    @State private var errorMessage: String?
    @State private var didRequestInitialCardFocus = false
    @State private var didPrepareInitialFocusViewport = false
    @State private var pendingInitialFocusCardKey: String?
    @State private var shouldRestoreHomeFocus = false
    /// Keeps the one externally bound card structurally unchanged while focus
    /// crosses between Home and the adaptive sidebar. This does not request
    /// focus; it only prevents removing/re-adding `.focused` around the artwork.
    @State private var retainedFocusBindingCardID: String?
    /// Card to actively re-focus once the Details/Player overlay dismisses.
    /// Captured when the tab view gets disabled (overlay up), consumed when it
    /// is re-enabled. See `restoreOverlayFocus`.
    @State private var overlayRestoreCardID: String?
    /// Increments for every overlay presentation. Delayed focus callbacks from
    /// an older Details/Player return must never clear the next return's focus
    /// lock when the user opens the same card twice in quick succession.
    @State private var overlayRestoreGeneration = 0
    /// Row order as of the last render, so a card that leaves Continue Watching
    /// can be traced back to the slot it occupied. See the retarget below.
    @State private var continueWatchingCardIDs: [String] = []
    @Environment(\.isEnabled) private var isEnabled
    @State private var focusedRowIndex = 0
    @State private var browsingSection: TVHomeSection?
    @State private var gridHeroIndex = 0
    @State private var didRequestInitialGridHeroFocus = false
    /// The Grid hero owns its own focus state, so `focusedCardID` goes nil while
    /// it is focused. Home still holds focus then, and arming the focus restore
    /// there would let `defaultFocus` reclaim focus the moment Menu tries to
    /// hand it to the sidebar.
    @State private var isGridHeroFocused = false
    /// Suppress the one focus/layout animation caused by returning to Home from
    /// another tab. Normal left/right focus animations remain enabled.
    @State private var suppressReturnFocusAnimations = false
    @State private var returnFocusAnimationGeneration = 0

    private var tmdbHomeSettingsKey: String {
        "\(tmdbEnabled)|\(tmdbLanguage)|\(tmdbUseArtwork)|\(tmdbUseBasicInfo)|\(tmdbApplyToHome)"
    }
    @FocusState private var isLoadingFocusActive: Bool
    @FocusState private var focusedCardID: String?

    /// The card the highlight is on. macOS keeps its own; on tvOS the focus
    /// engine owns `focusedCardID` and is authoritative.
    private var macFocusKey: String? {
        #if os(macOS)
        return macFocusedCardID
        #else
        return focusedCardID
        #endif
    }

    #if os(macOS)
    /// The macOS highlight, as a plain value.
    ///
    /// `focusedCardID` is a `@FocusState`, and SwiftUI drops a write to one
    /// when no view holds the matching focus. That used to be masked: keys
    /// arrived through `onMoveCommand`, which only fires while something *is*
    /// focused. Now that `MacKeyRouter` delivers them regardless, the rejection
    /// is constant — the log showed the same `from=` card on every press while
    /// the computed target changed correctly.
    @State private var macFocusedCardID: String?
    #endif
    #if os(macOS)
    /// Where each row was last left, so moving back into one resumes it rather
    /// than restarting at its first card.
    @State private var macLastCardBySection: [String: String] = [:]
    /// The rows' scroll offset when the featured carousel last took focus, so
    /// scrolling past it with the mouse can be told from where it started.
    @State private var macFeatureScrollBaseline: CGFloat = 0
    /// True while the rows move under the viewer's own wheel or trackpad, as
    /// against a scroll Home starts itself (a key move, the launch viewport).
    @State private var macUserScrolling = false
    /// Captured from the rows' ScrollViewReader so the move handler can scroll
    /// an off-screen row in before focusing it.
    @State private var macScrollProxy: ScrollViewProxy?
    private let keyRouter = MacKeyRouter.shared
    /// This screen's place in the router's stack.
    @State private var macKeyToken: UUID?
    #endif

    /// A material whose own opacity ramps in down the screen.
    ///
    /// `.ultraThinMaterial` cannot be faded directly — a mask is what varies it,
    /// so the blur itself is what thins out rather than a tint drawn over it.
    /// Clear across the hero and most of the first row, then easing to full
    /// toward the bottom edge, where a second pass makes the blur deepest.
    ///
    /// It blurs whatever is drawn beneath it, so it has to sit directly on the
    /// artwork: placed above the readability gradients, all it had to blur was
    /// their near-opaque page colour, and it read as a flat black panel.
    @ViewBuilder
    private var homeFrostedPane: some View {
        if homeFrostedGlassLiquid, #available(tvOS 26.0, macOS 26.0, *) {
            homeLiquidGlassPane
        } else {
            homeBlurPane
        }
    }

    /// The menu's Liquid Glass stretched across the bottom of the screen.
    ///
    /// Unlike a material this is a sheet with an edge: it lenses the artwork
    /// near its rim and catches a highlight along it. That edge runs through
    /// the gap between the focused row's title and its cards — the row
    /// settles at the same height wherever Home is scrolled — so the cards sit
    /// inside the sheet with their title just above it.
    @available(tvOS 26.0, macOS 26.0, *)
    private var homeLiquidGlassPane: some View {
        GeometryReader { proxy in
            // Follows the rows when they are lowered, so it keeps running
            // between the focused row's title and its cards.
            let top = proxy.size.height * 0.543 + liquidGlassRowsDrop
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.70), location: 0),
                            .init(color: .black, location: 0.25),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: proxy.size.width, height: proxy.size.height - top)
                .offset(y: top)
        }
        .ignoresSafeArea()
    }

    private var homeBlurPane: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        // Clear through the hero and most of the first row,
                        // full from a little above the bottom edge.
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: 0.70),
                            .init(color: .black.opacity(0.55), location: 0.84),
                            .init(color: .black, location: 0.94),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            // A material's blur radius is fixed by its kind, and the thicker
            // kinds get there by adding tint rather than blur. A second pass
            // blurs the already blurred artwork again, so stacking one along
            // the bottom deepens the blur there without clouding the rows.
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: 0.82),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        // Follows the system appearance, as the menu's glass does: smoked in
        // dark mode, frosted white in light.
        .ignoresSafeArea()
    }

    /// Home's view and the first half of its handlers. Split from `body`,
    /// which as one expression had grown past what the compiler would
    /// type-check.
    @ViewBuilder
    private var homeCore: some View {
        let _ = TVHomeDebugTrace.log("home.body.render active=\(isActive) isEnabled=\(isEnabled)")
        ZStack(alignment: .topLeading) {
            // Match Android's AppTabHost ownership: only the selected tab owns
            // a Home render tree. TVHomeStore and this view's @State preserve
            // data/position, while image, focus, and row subtrees are released
            if isActive {
            // 1. Bottom Layer: Crossfading Backdrop
            // When fullscreenHeroBackdrop is true: full bleed backdrop across entire screen.
            // When fullscreenHeroBackdrop is false: contained top-right hero art with soft dissolve masks.
            let backdropColor = Color.nuvioBackground(amoled: amoled, body: bodyColor)
            GeometryReader { proxy in
                if fullscreenHeroBackdrop {
                    CrossfadingBackdrop(
                        url: showsLoading || homeLayout == "Grid View" ? nil : homeBackdropURL,
                        placeholder: backdropColor,
                        alignment: focusedCollectionFolder != nil ? .topTrailing : .center,
                        gridPosition: backdropGridPosition,
                        parallax: true,
                        pagedRow: -1,
                        pageCount: featureSlides.count
                    )
                    .equatable()
                    // The slides either side, so paging starts its slide at once.
                    .task(id: featureIndex) {
                        HeroPageEdge.prefetch(featureItems.map { preferredBackdropURL(for: $0.meta) }, around: featureIndex)
                        HeroPageEdge.prefetch(featureItems.map(\.meta.logoUrl), around: featureIndex, logos: true)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .overlay {
                        // Grid View's backdrop is empty, but the focused title
                        // still reached here and played its trailer behind the
                        // grids. And Home stays mounted, only hidden, under
                        // Details and the player: with sound, a trailer left
                        // running there would play over them.
                        HomeHeroTrailer(
                            meta: heroTrailerMeta,
                            onPlayingChange: { isHeroTrailerPlaying = $0 }
                        )
                    }
                    .modifier(TVHomeParallaxScroll(parallax: homeParallax, height: proxy.size.height))
                    .clipped()
                } else {
                    let backdropWidth = proxy.size.width * 0.65
                    let backdropHeight: CGFloat = homeLayout == "Compact" ? 440 : 560
                    ZStack(alignment: .topTrailing) {
                        backdropColor
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        CrossfadingBackdrop(
                            url: showsLoading || homeLayout == "Grid View" ? nil : homeBackdropURL,
                            placeholder: backdropColor,
                            alignment: .topTrailing,
                            gridPosition: backdropGridPosition,
                            parallax: true,
                            pagedRow: -1,
                            pageCount: featureSlides.count
                        )
                        .equatable()
                        // The slides either side, so paging starts its slide at once.
                        .task(id: featureIndex) {
                            HeroPageEdge.prefetch(featureItems.map { preferredBackdropURL(for: $0.meta) }, around: featureIndex)
                            HeroPageEdge.prefetch(featureItems.map(\.meta.logoUrl), around: featureIndex, logos: true)
                        }
                        .frame(width: backdropWidth, height: backdropHeight, alignment: .topTrailing)
                        .modifier(TVHomeParallaxScroll(parallax: homeParallax, height: backdropHeight))
                        // Inside the masks, so the trailer dissolves into the
                        // page on exactly the same edges the artwork does.
                        .overlay {
                            HomeHeroTrailer(
                                meta: heroTrailerMeta,
                                onPlayingChange: { isHeroTrailerPlaying = $0 }
                            )
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.30), location: 0.28),
                                    .init(color: .black, location: 0.65)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.48),
                                    .init(color: .black.opacity(0.40), location: 0.78),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .clipped()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 1b. Frosted glass over the artwork, beneath the rows.
            //
            // Absent over the hero and thickening toward the rows, so the
            // artwork still reads at the top while the rows sit on a blurred
            // copy of it rather than on the raw image or a black page.
            // Grid View draws its own hero and has no backdrop behind the
            // grids, so there is nothing here for the glass to frost.
            let frosted = homeFrostedGlass && fullscreenHeroBackdrop && homeLayout != "Grid View"
            if frosted {
                homeFrostedPane
                    // The Liquid Glass sheet's edge is placed for a focused
                    // catalog row. The featured carousel sits lower and taller,
                    // so the edge would cut through its text and button: step
                    // the sheet aside while the carousel has focus.
                    .opacity(homeFrostedGlassLiquid && featureFocused ? 0 : 1)
                    .animation(.easeInOut(duration: 0.35), value: featureFocused)
                    .animation(.easeInOut(duration: 0.3), value: liquidGlassRowsDrop)
                    .allowsHitTesting(false)
            }

            // 2. Gradients overlay for backdrop blending and readability (Fullscreen mode)
            //
            // With frosted glass on, the blur carries the rows' legibility, so
            // both scrims ease off below the hero: at full strength they paint
            // the page colour over the very artwork the glass is meant to show.
            if fullscreenHeroBackdrop {
                GeometryReader { proxy in
                    LinearGradient(
                        stops: [
                            .init(color: backdropColor.opacity(0.96), location: 0),
                            .init(color: backdropColor.opacity(0.85), location: 0.22),
                            .init(color: backdropColor.opacity(0.52), location: 0.46),
                            .init(color: backdropColor.opacity(0.14), location: 0.76),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .mask(
                        LinearGradient(
                            stops: frosted
                                ? [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.70),
                                    .init(color: .black.opacity(0.30), location: 0.92),
                                    .init(color: .black.opacity(0.30), location: 1)
                                ]
                                : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: proxy.size.width * 0.58, height: proxy.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .ignoresSafeArea()

                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: backdropColor.opacity(frosted ? 0.10 : 0.20), location: 0.42),
                                .init(color: backdropColor.opacity(frosted ? 0.28 : 0.58), location: 0.78),
                                .init(color: backdropColor.opacity(frosted ? 0.50 : 1), location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: proxy.size.height * 0.40)
                    }
                }
                .ignoresSafeArea()
            }

            // 3. Scrollable catalog rows overlay, with pinned Hero at the top
            VStack(alignment: .leading, spacing: 0) {
                if showsLoading {
                    TVLoadingView()
                        .overlay {
                            Color.clear
                                .frame(width: 1, height: 1)
                                .focusable(true)
                                .focused($isLoadingFocusActive)
                        }
                        // Match Settings: make the content a focus section with
                        // an explicit default target during the initial focus
                        // pass. The async write below remains a fallback.
                        .focusSection()
                        .defaultFocusIfAvailable($isLoadingFocusActive, true)
                        .onAppear {
                            requestLoadingFocus()
                        }
                } else if let errorMessage, store.sections.isEmpty && continueWatching.isEmpty {
                    TVErrorView(message: errorMessage) {
                        homeReloadTask?.cancel()
                        homeReloadTask = Task { @MainActor in
                            await loadWithAutomaticRetry(for: contentIdentity)
                        }
                    }
                } else {
                    // Header Hero Meta block (static, outside the rows). Folder
                    // focus swaps poster meta for emoji + folder title (browse-style).
                    if heroEnabled && homeLayout != "Grid View" {
                        if featureHeroActive {
                            // One always-mounted block owning every hero mode:
                            // carousel while it holds focus, folder hero or
                            // focus-following hero while a row does. Unmounting
                            // it for any mode leaves nothing above the first row
                            // for Up to reach, and the press hits the sidebar.
                            let folderOverride = featureFocused ? nil : focusedCollectionFolder
                            let metaOverride = (featureFocused || folderOverride != nil)
                                ? nil
                                : (visibleFocusedMeta ?? visibleHero)
                            TVFeatureHeroView(
                                items: featureSlides,
                                selectedIndex: $featureIndex,
                                overrideMeta: metaOverride,
                                overrideContinueItem: metaOverride.flatMap { heroContinueItem(for: $0) },
                                overrideFolder: folderOverride,
                                macIsFocused: featureFocused,
                                isTrailerPlaying: isHeroTrailerPlaying,
                                // Only latches on. Clearing it when the block
                                // merely loses focus would flip to row-hero mode
                                // the moment the sidebar opens, which reads as
                                // Continue Watching vanishing. A row card taking
                                // focus is what clears it.
                                onFocusChange: { focused in
                                    TVHomeDebugTrace.log(
                                        "home.hero.focusChange focused=\(focused) "
                                            + "wasFeatureFocused=\(isFeatureFocused) "
                                            + "mode=\(metaOverride == nil && folderOverride == nil ? "carousel" : "override")"
                                    )
                                    #if os(tvOS)
                                    // Right out of the menu lands on the carousel, the
                                    // nearest thing to the menu row, wherever the menu
                                    // was opened from. Opened from a row, focus goes
                                    // back to that row's card instead.
                                    if focused, !isFeatureFocused,
                                       TVSideMenuState.shared.justClosed,
                                       let saved = store.lastFocusedCardID {
                                        TVHomeDebugTrace.log("sideMenu.return card=\(saved)")
                                        DispatchQueue.main.async { focusedCardID = saved }
                                        return
                                    }
                                    #endif
                                    if focused { isFeatureFocused = true }
                                },
                                shouldRequestInitialFocus: featureRequestsInitialFocus,
                                onInitialFocusRequested: markInitialCardFocusRequested,
                                onSelect: { item in
                                    if item.cardKind == NSFWVisibility.toggleCardID {
                                        NSFWVisibility.shared.showsInContinueWatching.toggle()
                                    } else if item.isStillToAir {
                                        navigateToDetailsFromHome(id: item.meta.id, type: item.meta.type)
                                    } else {
                                        onResumePlayback(item)
                                    }
                                },
                                onSelectOverride: { meta in
                                    navigateToDetailsFromHome(id: meta.id, type: meta.type)
                                },
                                onStartFromBeginning: { item in
                                    onStartContinueWatchingFromBeginning?(item)
                                },
                                onRemove: { item in
                                    onRemoveFromContinueWatching?(item)
                                },
                                onOpenDetails: { meta in
                                    navigateToDetailsFromHome(id: meta.id, type: meta.type)
                                }
                            )
                            // Zero while the carousel itself has focus.
                            .offset(y: liquidGlassRowsDrop)
                            #if os(macOS)
                            .modifier(MacRowSwipe(label: "feature", onePerSwipe: true) { delta in
                                macSwipeSlides(&featureIndex, count: featureSlides.count, by: delta)
                            })
                            #endif
                        } else if let folder = focusedCollectionFolder {
                            TVCollectionFolderHeroView(folder: folder)
                                .offset(y: liquidGlassRowsDrop)
                        } else if let heroMeta = visibleFocusedMeta ?? visibleHero {
                            TVHeroView(meta: heroMeta, continueItem: heroContinueItem(for: heroMeta)) {
                                navigateToDetailsFromHome(id: heroMeta.id, type: heroMeta.type)
                            }
                            .equatable()
                            // Follows the rows down, so the title and details
                            // keep their place just above the focused row.
                            .offset(y: liquidGlassRowsDrop)
                        }
                    }
                    
                    // Android uses a LazyColumn of LazyRows: only viewport rows
                    // and cards own render work. Keep the vertical Home strip
                    // lazy as well; rows retain their horizontal position in
                    // `rowScrollStore` while focused-row shells preserve focus.
                    GeometryReader { proxy in
                        // The feature carousel is the Continue Watching
                        // surface while it is on, so the row would repeat the
                        // same titles directly beneath it.
                        let sections = visibleSections.filter(\.hasContent).filter {
                            !(continueWatchingInHero && $0.id == TVHomeSection.continueWatchingId)
                        }
                        let horizontalEdgeInset = max(
                            0,
                            (UIScreen.main.bounds.width - proxy.size.width) / 2
                        )
                        if homeLayout == "Grid View" {
                            // Grid Home has no row strip to hold open, so a
                            // skeleton there would just be an empty heading.
                            // This proxy is laid out inside the horizontal safe
                            // area, so hand the grid the inset it has to cancel
                            // out for a hero that reaches the screen edges.
                            homeGrid(
                                sections: sections.filter { !$0.isLoadingPlaceholder },
                                heroBleed: horizontalEdgeInset
                            )
                        } else {
                            // Native lazy vertical scrolling for the rows. The
                            // focused row ±2 window controls real card/artwork
                            // materialization; lazy mounting limits row work
                            // outside the viewport without changing row geometry.
                            ScrollViewReader { verticalScrollProxy in
                                #if os(macOS)
                                // Held so the move handler — which has to live on the focus
                                // section below, the only place it actually receives commands —
                                // can still scroll a row into view before focusing it.
                                let _ = DispatchQueue.main.async { macScrollProxy = verticalScrollProxy }
                                #endif
                                ScrollView(.vertical, showsIndicators: false) {
                                    // Spacing is 0 here because each row carries its own top gap;
                                    // see the ForEach below.
                                    LazyVStack(alignment: .leading, spacing: 0) {
                                        #if os(macOS)
                                        // The top inset as the stack's first view rather than
                                        // padding: mouse scrolling settles on the stack's views,
                                        // and as padding the top of the page, where the hero
                                        // shows whole, was not one of them, so it could never
                                        // be scrolled back to.
                                        Color.clear
                                            .frame(height: heroEnabled ? TVHomeLayout.rowsTopPadding : TVHomeLayout.noHeroTopPadding)
                                            .accessibilityHidden(true)
                                        #endif
                                        if sessionNeedsReauthentication && !isBannerDismissed {
                                            TVReauthBannerView(
                                                onSignIn: onRequestReauth,
                                                onDismiss: {
                                                    withAnimation(.easeInOut(duration: 0.2)) {
                                                        isBannerDismissed = true
                                                    }
                                                }
                                            )
                                            .padding(.horizontal, horizontalEdgeInset)
                                            .padding(.bottom, TVHomeLayout.sectionSpacing)
                                        }

                                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                        // The gap above a row belongs to the row itself, not to the
                                        // stack between them. `scrollTo(anchor: .top)` pins the top of
                                        // *this* view, so owning the gap guarantees the previous row is
                                        // pushed fully out of the viewport; with the gap living in the
                                        // LazyVStack instead, any small shortfall in the pin left the
                                        // row above showing as a sliver. The scroll id has to sit on
                                        // this wrapper for the same reason.
                                        Group {
                                        if section.isLoadingPlaceholder {
                                            TVLoadingCatalogRow(
                                                title: section.title,
                                                addonName: section.addonName
                                            )
                                                .frame(
                                                    height: estimatedHeight(for: section),
                                                    alignment: .topLeading
                                                )
                                        } else if !section.collectionFolders.isEmpty {
                                            TVCollectionFolderRow(
                                                id: section.id,
                                                title: section.title,
                                                horizontalEdgeInset: horizontalEdgeInset,
                                                folders: section.collectionFolders,
                                                initialScrollIndex: rowScrollStore.index(for: section.id),
                                                onScrollIndexChange: { newIndex in
                                                    rowScrollStore.setIndex(newIndex, for: section.id)
                                                },
                                                initialFocusCardKey: initialFocusCardKey,
                                                macFocusedCardKey: macFocusKey,
                                                externalFocus: $focusedCardID,
                                                restrictFocusToCardKey: overlayRestoreCardID,
                                                retainFocusAppearanceForCardKey: overlayRestoreCardID,
                                                suppressFocusAnimations: suppressReturnFocusAnimations
                                                    && focusedRowIndex == index,
                                                isRowFocused: focusedRowIndex == index && !featureHoldsTVFocus,
                                                onInitialFocusRequested: {
                                                    didRequestInitialCardFocus = true
                                                },
                                                onFocus: { folder in
                                                    if isFeatureFocused { isFeatureFocused = false }
                                                    let cardKey = "\(section.id)\u{1}\(folder.id)"
                                                    let changedRow = focusedRowIndex != index
                                                    TVHomeDebugTrace.log(
                                                        "home.folderFocus.begin section=\(section.id) folder=\(folder.id) "
                                                            + "changedRow=\(changedRow) fromRow=\(focusedRowIndex) toRow=\(index)"
                                                    )
                                                    if focusWork.restoringOverlayCardID == cardKey {
                                                        completeOverlayFocusRestore(for: cardKey)
                                                    } else if !changedRow,
                                                              focusWork.lastProcessedFocusCardKey == cardKey {
                                                        // See the catalog row above: a repeated report on
                                                        // the same card must not write state, but it does
                                                        // get one corrective scroll pin — without it the
                                                        // row's post-animation height settle leaves the
                                                        // row above showing as a sliver.
                                                        // The first row's "row above" is the hero itself, which has to
                                                        // stay on screen: pinning row 0 to the top scrolls the
                                                        // hero out of the viewport entirely, and tvOS will not
                                                        // move focus to a view that is not visible. That is what
                                                        // left Up from the first row unable to return to
                                                        // Continue Watching. Rows below still get the pin, which
                                                        // is where the sliver actually appears.
                                                        let pinWouldHideHero = index == 0 && featureHeroActive
                                                        // macOS places the viewport once, from the key
                                                        // handler. This corrects for the focus engine
                                                        // reporting mid-layout, which is a tvOS problem.
                                                        #if !os(macOS)
                                                        if focusWork.correctivelyPinnedCardKey != cardKey, !pinWouldHideHero {
                                                            focusWork.correctivelyPinnedCardKey = cardKey
                                                            TVHomeDebugTrace.log(
                                                                "home.correctivePin section=\(section.id) anchor=top"
                                                            )
                                                            var transaction = Transaction()
                                                            transaction.animation = nil
                                                            withTransaction(transaction) {
                                                                verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                            }
                                                        }
                                                        #endif
                                                        return
                                                    }
                                                    if changedRow {
                                                        focusedRowIndex = index
                                                        // tvOS only: on macOS the key handler has already placed the viewport,
                                                        // and a second animated scroll to the same row fights it.
                                                        #if !os(macOS)
                                                        withAnimation(TVHomeLayout.verticalScrollAnimation) {
                                                            verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                        }
                                                        #endif
                                                    } else {
                                                        // macOS keeps its viewport from the key handler.
                                                        #if !os(macOS)
                                                        var transaction = Transaction()
                                                        transaction.animation = nil
                                                        withTransaction(transaction) {
                                                            verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                        }
                                                        #endif
                                                    }
                                                    focusWork.lastProcessedFocusCardKey = cardKey
                                                    focusedCardID = cardKey
                                                    settleFolderFocus(folder, in: section.id)
                                                },
                                                onSelect: { folder in
                                                    openCollectionFolderFromHome(
                                                        folder: folder,
                                                        sectionTitle: section.title,
                                                        restoreCardID: "\(section.id)\u{1}\(folder.id)"
                                                    )
                                                }
                                            )
                                            .equatable()
                                         } else {
                                            TVCatalogRow(
                                                id: section.id,
                                                title: section.title,
                                                addonName: section.addonName,
                                                horizontalEdgeInset: horizontalEdgeInset,
                                                items: section.items,
                                                progressByItemId: (section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId)
                                                    ? continueWatchingByMetaId : [:],
                                                watchedTitleKeys: watchedTitleKeys,
                                                initialScrollIndex: rowScrollStore.index(for: section.id),
                                                onScrollIndexChange: { newIndex in
                                                    rowScrollStore.setIndex(newIndex, for: section.id)
                                                },
                                                initialFocusCardKey: initialFocusCardKey,
                                                landscapeFocusedId: landscapeFocusedId(for: section.id),
                                                macFocusedCardKey: macFocusKey,
                                                externalFocus: $focusedCardID,
                                                restrictFocusToCardKey: overlayRestoreCardID,
                                                retainFocusAppearanceForCardKey: overlayRestoreCardID,
                                                suppressFocusAnimations: suppressReturnFocusAnimations
                                                    && focusedRowIndex == index,
                                                isRowFocused: focusedRowIndex == index && !featureHoldsTVFocus,
                                                onInitialFocusRequested: {
                                                    didRequestInitialCardFocus = true
                                                },
                                                onFocus: { meta in
                                                    let focusStarted = TVHomeDebugTrace.now()
                                                    // A row card taking focus is what ends carousel mode.
                                                    if isFeatureFocused { isFeatureFocused = false }
                                                    let cardKey = "\(section.id)\u{1}\(meta.id)"
                                                    let changedRow = focusedRowIndex != index
                                                    TVHomeDebugTrace.log(
                                                        "home.focus.begin section=\(section.id) meta=\(meta.id) "
                                                            + "changedRow=\(changedRow) fromRow=\(focusedRowIndex) toRow=\(index) "
                                                            + "sections=\(sections.count) isLast=\(index == sections.count - 1) "
                                                            + "below=\(sections.indices.contains(index + 1) ? sections[index + 1].id : "none")"
                                                    )
                                                    if focusWork.restoringOverlayCardID == cardKey {
                                                        completeOverlayFocusRestore(for: cardKey)
                                                    } else if !changedRow,
                                                              focusWork.lastProcessedFocusCardKey == cardKey {
                                                        // The engine re-reports focus on the card we are
                                                        // already on whenever the row remounts. Writing
                                                        // state here would re-render the body and provoke
                                                        // another report, which swallows D-pad presses.
                                                        // Re-assert the scroll pin once: the row's height
                                                        // settles after the landing animation (artwork
                                                        // loading, landscape tiles), which leaves the row
                                                        // above bleeding into the viewport. One corrective
                                                        // scroll fixes that; pinning on every report
                                                        // oscillates the row above across the lazy mount
                                                        // boundary and loops forever.
                                                        TVHomeDebugTrace.log(
                                                            "home.focus.dedupe section=\(section.id) meta=\(meta.id) "
                                                                + "pin=\(focusWork.correctivelyPinnedCardKey != cardKey)"
                                                        )
                                                        // The first row's "row above" is the hero itself, which has to
                                                        // stay on screen: pinning row 0 to the top scrolls the
                                                        // hero out of the viewport entirely, and tvOS will not
                                                        // move focus to a view that is not visible. That is what
                                                        // left Up from the first row unable to return to
                                                        // Continue Watching. Rows below still get the pin, which
                                                        // is where the sliver actually appears.
                                                        let pinWouldHideHero = index == 0 && featureHeroActive
                                                        // macOS places the viewport once, from the key
                                                        // handler. This corrects for the focus engine
                                                        // reporting mid-layout, which is a tvOS problem.
                                                        #if !os(macOS)
                                                        if focusWork.correctivelyPinnedCardKey != cardKey, !pinWouldHideHero {
                                                            focusWork.correctivelyPinnedCardKey = cardKey
                                                            TVHomeDebugTrace.log(
                                                                "home.correctivePin section=\(section.id) anchor=top"
                                                            )
                                                            var transaction = Transaction()
                                                            transaction.animation = nil
                                                            withTransaction(transaction) {
                                                                verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                            }
                                                        }
                                                        #endif
                                                        return
                                                    }
                                                    if changedRow {
                                                        focusedRowIndex = index
                                                        // Warm the row's artwork so every card expands
                                                        // consistently on focus, rather than only the
                                                        // ones already passed over.
                                                        Task(priority: .utility) {
                                                            await prefetchSectionArtwork(sectionId: section.id)
                                                        }
                                                        TVHomeDebugTrace.log(
                                                            "home.scrollTo section=\(section.id) anchor=top"
                                                        )
                                                        // Only tvOS scrolls from here. On macOS the key handler has already
                                                        // placed the viewport, and this second, animated scroll to the same
                                                        // row ran against it — an instant jump followed by a 0.22s slide,
                                                        // which is the judder felt when changing rows. Worst going down,
                                                        // where the two disagree by most.
                                                        #if !os(macOS)
                                                        withAnimation(TVHomeLayout.verticalScrollAnimation) {
                                                            verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                        }
                                                        #endif
                                                    } else {
                                                        // macOS keeps its viewport from the key handler; this re-pin on every
                                                        // card along a row is the focus engine's need, not ours.
                                                        #if !os(macOS)
                                                        // Keeps the row pinned while moving along it.
                                                        var transaction = Transaction()
                                                        transaction.animation = nil
                                                        withTransaction(transaction) {
                                                            verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                                        }
                                                        #endif
                                                    }
                                                    focusWork.lastProcessedFocusCardKey = cardKey
                                                    focusedCardID = cardKey
                                                    settleCatalogFocus(on: meta, in: section.id)
                                                    scheduleLandscapeFocus(cardKey: cardKey)
                                                    TVHomeDebugTrace.log(
                                                        "home.focus.end section=\(section.id) meta=\(meta.id) "
                                                            + "ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: focusStarted))"
                                                    )
                                                },
                                                onBlur: { meta in
                                                    clearLandscapeFocus(cardKey: "\(section.id)\u{1}\(meta.id)")
                                                },
                                                onApproachEnd: { meta in
                                                    loadMoreSectionIfNeeded(
                                                        sectionId: section.id, currentItem: meta)
                                                },
                                                onSelect: { meta in
                                                    if meta.id == NSFWVisibility.toggleCardID {
                                                        NSFWVisibility.shared.showsInContinueWatching.toggle()
                                                    } else if (section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId),
                                                        let item = continueWatchingByMetaId[meta.id]
                                                    {
                                                        if item.isStillToAir {
                                                            let cardKey = "\(section.id)\u{1}\(meta.id)"
                                                            navigateToDetailsFromHome(
                                                                id: meta.id,
                                                                type: meta.type,
                                                                restoreCardID: cardKey
                                                            )
                                                        } else {
                                                            onResumePlayback(item)
                                                        }
                                                    } else {
                                                        let cardKey = "\(section.id)\u{1}\(meta.id)"
                                                        navigateToDetailsFromHome(
                                                            id: meta.id,
                                                            type: meta.type,
                                                            restoreCardID: cardKey
                                                        )
                                                    }
                                                },
                                                onLongPress: longPressHandler(for: section.id),
                                                onOpenDetails: { meta in
                                                    let cardKey = "\(section.id)\u{1}\(meta.id)"
                                                    navigateToDetailsFromHome(
                                                        id: meta.id,
                                                        type: meta.type,
                                                        restoreCardID: cardKey
                                                    )
                                                },
                                                onPlayContinueWatchingManually: onPlayContinueWatchingManually,
                                                onStartContinueWatchingFromBeginning: onStartContinueWatchingFromBeginning,
                                                onRemoveFromContinueWatching: onRemoveFromContinueWatching
                                            )
                                            .equatable()
                                            .onAppear {
                                                TVHomeDebugTrace.log(
                                                    "row.mount index=\(index) section=\(section.id) "
                                                        + "items=\(section.items.count)"
                                                )
                                            }
                                            .onDisappear {
                                                TVHomeDebugTrace.log(
                                                    "row.unmount index=\(index) section=\(section.id)"
                                                )
                                            }
                                        }  // end catalog vs collection branch
                                        }
                                        // Every row, the first included. The gap belongs to
                                        // the row that the caret pins, so a first row without
                                        // it sat 28 pt higher than every other focused row —
                                        // its title and cards off the line the rest share, and
                                        // the Liquid Glass edge cutting into its tiles.
                                        .padding(.top, TVHomeLayout.sectionSpacing)
                                        .id(section.id)
                                        }
                                    }
                                    #if os(macOS)
                                    .scrollTargetLayout()
                                    #endif
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    #if !os(macOS)
                                    .padding(
                                        .top,
                                        heroEnabled ? TVHomeLayout.rowsTopPadding : TVHomeLayout.noHeroTopPadding
                                    )
                                    #endif
                                    .padding(.bottom, 80)
                                    .onAppear {
                                        prepareInitialFocusViewport(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }
                                    .onChange(of: initialFocusContentSignature) { _, _ in
                                        prepareInitialFocusViewport(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }

                                    // The final row otherwise hits the
                                    // ScrollView's bottom limit before it can
                                    // reach the same fixed position as the
                                    // preceding rows. Keep a full viewport of
                                    // non-focusable runway, plus the 24pt
                                    // design inset, after the last catalog.
                                    Color.clear
                                        .frame(height: proxy.size.height + TVHomeLayout.finalRowScrollRunway)
                                        .accessibilityHidden(true)
                                }
                                .modifier(TVHomeScrollTracker(parallax: homeParallax))
                                #if os(macOS)
                                // The rows scroll under the hero, which does not
                                // move, so a wheel or trackpad stopping mid-row
                                // left that row's top sliced off at the hero's edge.
                                // Keys always pin a row's top there; let a mouse
                                // scroll come to rest the same way.
                                .scrollTargetBehavior(.viewAligned)
                                .onScrollPhaseChange { _, phase in
                                    macUserScrolling = phase == .interacting || phase == .decelerating
                                }
                                #endif
                                #if os(tvOS)
                                // Liquid Glass lowers the rows as focus comes down
                                // from the featured carousel, and the focus engine
                                // scrolls the first row into view while that drop is
                                // still animating. It overshoots, and the corrective
                                // pin skips the first row, so every trip up to the
                                // carousel and back left the rows a little higher.
                                // Pin the first row once the drop has landed.
                                .onChange(of: liquidGlassRowsDrop) { _, drop in
                                    guard drop > 0, let first = sections.first else { return }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        guard focusedRowIndex == 0 else { return }
                                        var transaction = Transaction()
                                        transaction.animation = nil
                                        withTransaction(transaction) {
                                            verticalScrollProxy.scrollTo(first.id, anchor: .top)
                                        }
                                    }
                                }
                                #endif
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // Lowered under Liquid Glass so the focused row shows whole
                    // and the next one's title is pushed off the screen.
                    #if os(tvOS)
                    // Moved, not padded: padding shrank the scroll view, so the
                    // next row fell outside it, was never built, and the focus
                    // engine had nothing below the first row to move Down to.
                    .offset(y: liquidGlassRowsDrop)
                    #else
                    .padding(.top, liquidGlassRowsDrop)
                    #endif
                    .animation(.easeInOut(duration: 0.3), value: liquidGlassRowsDrop)
                    // Treat the rows as a focus section so focus can jump in/out
                    // cleanly. The default focus is only armed after Home loses
                    // focus, so the first Menu press can still reach the sidebar,
                    // while returning from the sidebar restores the saved card.
                    #if !os(macOS)
                    // On macOS a focus section swallows the arrow press at its
                    // own boundary, so `onMoveCommand` never fires for a left
                    // press on the first card — which is the gesture that opens
                    // the menu. Focus is driven explicitly here, so the section
                    // buys nothing.
                    .focusSection()
                    #endif
                    .defaultFocusIfAvailable($focusedCardID, store.lastFocusedCardID ?? focusWork.pendingOverlayRestoreCardID)
                    #if os(macOS)
                    // macOS has no focus engine, so Home moves its own focus.
                    // The keys arrive from `MacKeyRouter` rather than
                    // `onMoveCommand`, which only fires while something holds
                    // SwiftUI focus — and nothing reliably does.
                    .onReceive(keyRouter.presses.map(Optional.some)) { press in
                        guard let press, keyRouter.isFront(macKeyToken) else { return }
                        // Escape is not a direction, and must not fall through
                        // to the activate branch — that opened whatever the
                        // caret was on. Home is the root, so there is nowhere
                        // to go back to: swallow it.
                        guard press.key != .back else { return }
                        if let direction = MoveCommandDirection(press.key) {
                            handleMacHomeMove(direction, scrollProxy: macScrollProxy)
                        } else {
                            macActivateFocusedCard()
                        }
                    }
                    .onAppear {
                        keyRouter.release(macKeyToken)
                        macKeyToken = isFullScreenOverlayPresented ? nil : keyRouter.claim(owner: "home")
                    }
                    .onDisappear {
                        keyRouter.release(macKeyToken)
                        macKeyToken = nil
                    }
                    // Right-click / ⌥↩ menus of Home's cards answer only to Home.
                    .environment(\.macScreenOwner, "home")
                    // Home is the root and never disappears, so opening the
                    // player over it used to leave Home holding the front of
                    // the key router. It then swallowed every arrow and Escape
                    // — its own handlers ignore them while an overlay is up —
                    // and the player, whose keys arrive through its own monitor
                    // behind the router, never saw them. Entering from Details
                    // hid the fault: that screen leaves the tree, so its claim
                    // was released on the way in.
                    .onChange(of: isFullScreenOverlayPresented) { _, presented in
                        if presented {
                            keyRouter.release(macKeyToken)
                            macKeyToken = nil
                        } else if macKeyToken == nil {
                            macKeyToken = keyRouter.claim(owner: "home")
                        }
                    }
                    // Nothing on macOS focuses a card by itself — a click
                    // activates one instead — and `onMoveCommand` is only
                    // routed to the focused view and its ancestors. With focus
                    // nowhere, the arrow keys reach nothing at all, so give
                    // them somewhere to start.
                    .onAppear { seedMacHomeFocusIfNeeded() }
                    .onChange(of: store.sections.count) { _, _ in
                        seedMacHomeFocusIfNeeded()
                    }
                    // Down from the carousel hands focus to the first row, and
                    // that is what swaps Continue Watching out of the hero for the
                    // card below. Scrolling with a mouse or trackpad moved the rows
                    // but left focus, and so the carousel, where they were.
                    .onChange(of: macFocusedCardID) { _, key in
                        if key == MacHomeFocus.featureCardKey {
                            macFeatureScrollBaseline = homeParallax.offset
                        }
                    }
                    .onChange(of: homeParallax.offset) { _, offset in
                        macLeaveFeatureOnScrollIfNeeded(offset: offset)
                    }
                    // R drops the caret's title out of Continue Watching. tvOS
                    // offers this by holding Select, which raises the block's
                    // `.contextMenu`; macOS binds that to right-click, and a
                    // right-click never reaches it inside the scaled canvas.
                    .macHotKey("r", isEnabled: { macRemovableContinueWatchingItem() != nil }) {
                        guard let item = macRemovableContinueWatchingItem() else { return }
                        onRemoveFromContinueWatching?(item)
                    }
                    #endif
                }
            }
            // Ignore the bottom safe-area inset too, so the scrolling rows window
            // runs to the screen's bottom edge instead of stopping short and
            // leaving a black bar below the lowest visible row.
            .ignoresSafeArea(.container, edges: [.top, .bottom])

            }

            if let report = simklLoadingDebugInfo, !report.isEmpty {
                SimklHomeLoadingDebugReport(report: report)
                    .frame(maxWidth: 920)
                    .padding(.horizontal, 48)
                    .padding(.top, 48)
                    .zIndex(20)
                    .allowsHitTesting(false)
            }
        }
        #if os(macOS)
        // Home stays mounted under Details and the player and its rows still
        // get the pointer's hover through them, so they took the swipes meant
        // for the page on top: no row on a show page could be scrolled.
        .environment(\.macRowSwipeEnabled, isActive && !isFullScreenOverlayPresented)
        #endif
        .environment(\.homeIsUncovered, isActive && !isFullScreenOverlayPresented)
        .task(id: catalogsTaskID) {
            #if os(macOS)
            // Continue Watching renders from the persisted first page until the
            // builder runs, and the rebuild below only happens after every
            // catalog has loaded over the network. On the Apple TV that store is
            // full from actually watching things, so the gap never shows; on a
            // Mac it is a thin copy of the account list and the row sat at two
            // titles until the catalogs finished. Prime it up front, off the
            // critical path so the catalog load is not delayed.
            Task { @MainActor in
                await ContinueWatchingBuilder.rebuild(reason: "home appear")
                await macFillContinueWatchingPages()
            }
            #endif
            await loadWithAutomaticRetry(for: contentIdentity, forceReload: true)
            // Add-on metadata providers are configured by the time Home has
            // loaded, so this is the pass that recovers titles an earlier sync
            // could not resolve. Mirrors the phone's
            // `retryMetadataResolutionWhenAddonMetaProvidersReady`.
            await ContinueWatchingBuilder.rebuild(reason: "home loaded")
            #if os(macOS)
            await macFillContinueWatchingPages()
            #endif
            await ContinueWatchingStore.refreshMissingEpisodeDetails()
        }
        .task(id: collectionsTaskID) {
            await refreshCollectionSections(for: contentIdentity)
        }
        .task(id: smbTitlesTaskID) {
            await loadLocalTitlesSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: SMBLibraryIndex.changedNotification)) { _ in
            guard isActive else { return }
            Task { await loadLocalTitlesSection() }
        }
        .task(id: jellyfinTitlesTaskID) {
            await loadJellyfinSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: JellyfinLibraryIndex.changedNotification)) { _ in
            guard isActive else { return }
            Task { await loadJellyfinSection() }
        }
        .onAppear(perform: handleHomeAppear)
        // Home stays mounted behind Details/Player, so `onAppear` no longer
        // fires on return. Refresh the Continue Watching row whenever the store
        // changes (progress saved during playback, item finished/removed).
        .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingStore.changedNotification).receive(on: RunLoop.main)) { _ in
            handleContinueWatchingStoreChange()
        }
        // A removal has to leave the row immediately, including under Trakt/Simkl
        // where the displayed list belongs to the provider and only changes on
        // the next fetch.
        .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingDismissStore.changedNotification).receive(on: RunLoop.main)) { _ in
            handleContinueWatchingDismissal()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive else { return }
            scheduleContinueWatchingRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.continueWatchingChangedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive else { return }
            scheduleContinueWatchingRefresh()
        }
        #if os(tvOS)
        .onChange(of: carouselOwnsLeft, initial: true) { _, owns in
            TVSideMenuState.shared.carouselOwnsLeft = owns
        }
        #endif
    }

    var body: some View {
        homeCore
        // TabView can keep Home mounted while Settings is selected, so returning
        // to Home does not reliably produce another onAppear.
        .onChange(of: isActive) { _, active in
            if active {
                // A tab switch can also toggle the environment's `isEnabled`.
                // That is not an overlay dismissal, so discard any focus lock
                // accidentally captured while Home was becoming inactive.
                if overlayRestoreCardID != nil {
                    overlayRestoreGeneration &+= 1
                    overlayRestoreCardID = nil
                }
                // Usually armed while leaving Home. Re-arm here as a fallback
                // for TabView implementations that recreate the selected tab.
                if !suppressReturnFocusAnimations {
                    armReturnFocusAnimationSuppression()
                }
                if focusedCardID != nil {
                    releaseReturnFocusAnimationSuppression()
                }
                if !rawContinueWatchingItems.isEmpty {
                    setContinueWatching(rawContinueWatchingItems)
                }
                if usesRemoteProgress {
                    scheduleContinueWatchingRefresh()
                } else {
                    refreshContinueWatching()
                }
                #if DEBUG
                logRowWindow("home became active")
                #endif
            } else {
                // Details and Player leave Home selected; a real tab change
                // must never carry their one-card restoration lock back Home.
                overlayRestoreGeneration &+= 1
                overlayRestoreCardID = nil
                // Android disposes Home's composition on a tab switch, which
                // cancels screen-scoped work. Mirror that cancellation while
                // keeping the shared Home store warm for the next entry.
                continueWatchingRefreshTask?.cancel()
                continueWatchingRefreshTask = nil
                continueWatchingRefreshGeneration &+= 1
                // A real tab switch can destroy the conditional Home tree
                // before LazyVStack gets another appearance callback. Keep
                // the saved target and let the next activation seed its
                // distant row/scroll position again.
                pendingInitialFocusCardKey = store.lastFocusedCardID
                didRequestInitialCardFocus = false
                didPrepareInitialFocusViewport = false
                // Arm before tvOS removes card focus. Waiting until Home becomes
                // active again is too late: focus restoration has already begun.
                armReturnFocusAnimationSuppression()
            }
        }
        // A next episode's source turning up, a favourite team's match coming
        // into its window, new recommendations or an episode's air time: the
        // same progress, composed again.
        .onReceive(
            NotificationCenter.default.publisher(for: StreamAvailability.changedNotification)
                .merge(with: NotificationCenter.default.publisher(for: ContinueWatchingExtras.changedNotification))
                .merge(with: NotificationCenter.default.publisher(for: NSFWVisibility.continueWatchingChanged))
                .merge(with: NotificationCenter.default.publisher(for: EpisodeAirTimes.changedNotification))
                .receive(on: RunLoop.main)
        ) { _ in
            setContinueWatching(rawContinueWatchingItems)
        }
        .onChange(of: continueWatchingSort) { _, _ in
            if !rawContinueWatchingItems.isEmpty {
                setContinueWatching(rawContinueWatchingItems)
            }
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                refreshContinueWatching()
            }
        }
        .onChange(of: hideUnreleased) { _, _ in
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                refreshContinueWatching()
            }
        }
        .onChange(of: showUnairedNextUp) { _, _ in
            // Local Next Up cards are derived from the episode guide, so the
            // preference must rebuild that row rather than merely re-sort the
            // already materialized cards. Remote rows need a fresh fetch because
            // previously hidden upcoming cards are no longer in view state.
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                Task { @MainActor in
                    await ContinueWatchingBuilder.rebuild(reason: "unaired preference changed")
                    refreshContinueWatching()
                }
            }
        }
        .onChange(of: upNextFromFurthestEpisode) { _, _ in
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                Task { @MainActor in
                    await ContinueWatchingBuilder.rebuild(reason: "up next episode preference changed")
                    refreshContinueWatching()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification)) { _ in
            guard isActive else { return }
            refreshWatchedTitles()
            // A watched mark can be the only history left for a completed
            // series. Rebuild the local row so a newly aired episode can seed a
            // fresh "Airs Today" card even after the old row was retired.
            if !usesRemoteProgress {
                ContinueWatchingBuilder.scheduleRebuild(reason: "watched state changed")
            }
        }
        // Settings → Home Catalogs reorder applies to the mounted Home live.
        .onReceive(NotificationCenter.default.publisher(for: TVHomeCatalogOrder.changedNotification)) { _ in
            guard isActive else { return }
            let reordered = homeOrderedSections(store.sections)
            if reordered.map(\.id) != store.sections.map(\.id) {
                store.sections = reordered
            }
        }
        // Individual revision changes can arrive while the initial physical-
        // device load is still in flight. Once account sync confirms that all
        // Home inputs have landed, queue one replacement load from that final
        // add-on and catalog-settings snapshot.
        .onReceive(NotificationCenter.default.publisher(for: NuvioSyncManager.homeContentSyncedNotification)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            homeReloadTask?.cancel()
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in
                await reloadHomeAfterSyncedInputs(for: identity)
            }
        }
        .onDisappear {
            focusWork.cancelAll()
            homeReloadTask?.cancel()
            continueWatchingRefreshTask?.cancel()
            continueWatchingRefreshTask = nil
            finishSimklHomeLoadingDiagnostic()
            continueWatchingRefreshGeneration &+= 1
        }
        .onChange(of: isLoading) { _, loading in
            if loading {
                requestLoadingFocus()
            }
        }
        .onChange(of: focusedPosterBackdropEnabled) { _, enabled in
            guard !enabled else { return }
            focusWork.pendingLandscapeFocusedId = nil
            focusWork.landscapeFocusTask?.cancel()
            landscapeFocusedId = nil
        }
        #if os(macOS)
        // A click focuses a card the normal way; mirror that into the plain
        // value so mouse and keyboard agree on where the highlight is. Only
        // non-nil: a focus state that goes nil is SwiftUI losing focus, which
        // must not clear the highlight.
        .onChange(of: focusedCardID) { _, newValue in
            guard let newValue, newValue != macFocusedCardID else { return }
            macFocusedCardID = newValue
        }
        // Expand Focused Poster to Backdrop, which had never run here. Its only
        // caller sits inside the row's `onFocus` closure — the focus engine's
        // callback, which macOS never fires: `home.focus.end` has not been
        // logged once, against 2364 `homeFocus.move`. The caret is the macOS
        // equivalent of landing on a card, so it schedules the expansion.
        // Grid View draws neither the expanded poster nor the backdrop hero,
        // but both still ran on every move, and each is a state change that
        // redraws the whole grid — one mid-scroll (clearing the old landscape
        // card), one when the delay fired. That was the stutter.
        .onChange(of: macFocusedCardID) { _, newValue in
            guard let newValue, homeLayout != "Grid View" else { return }
            scheduleLandscapeFocus(cardKey: newValue)
        }
        .onChange(of: macFocusedCardID) { oldValue, newValue in
            MacDiagnostics.log("homeFocus.state \(oldValue ?? "none") -> \(newValue ?? "none")")
            guard let newValue else { return }
            if homeLayout != "Grid View" { macPublishHero(for: newValue) }
            guard isActive else { return }
            // The tvOS path persists this from the focus state's own observer,
            // which no longer fires here — but the seed on the next appearance
            // still reads it.
            store.lastFocusedCardID = newValue
        }
        #endif
        .onChange(of: focusedCardID) { _, newValue in
            if let newValue {
                if let pendingInitialFocusCardKey {
                    guard pendingInitialFocusCardKey == newValue else { return }
                    self.pendingInitialFocusCardKey = nil
                } else if !didPrepareInitialFocusViewport,
                          let saved = store.lastFocusedCardID,
                          saved != newValue
                {
                    pendingInitialFocusCardKey = saved
                    return
                }
                store.lastFocusedCardID = newValue
                shouldRestoreHomeFocus = false
                if isActive {
                    releaseReturnFocusAnimationSuppression()
                }
                if isEnabled,
                   newValue == overlayRestoreCardID {
                    completeOverlayFocusRestore(for: newValue)
                }
            } else if !focusWork.defersOverlayPreparation,
                      store.lastFocusedCardID != nil,
                      !isGridHeroFocused {
                shouldRestoreHomeFocus = true
            }
        }
        // Leaving the Grid hero for the sidebar has to arm the restore too — it
        // is the only way out of Home that never passes through a card.
        .onChange(of: isGridHeroFocused) { _, focused in
            if focused {
                shouldRestoreHomeFocus = false
            } else if !focusWork.defersOverlayPreparation,
                      focusedCardID == nil,
                      store.lastFocusedCardID != nil {
                shouldRestoreHomeFocus = true
            }
        }
        // Visible menus still toggle Home's disabled environment. Full-screen
        // overlays do not: their opacity-zero Home tree is already unfocusable,
        // and handling the overlay transition directly avoids invalidating all
        // resident shelves on Details entry.
        .onChange(of: isEnabled) { _, enabled in
            TVHomeDebugTrace.log(
                "home.overlay.isEnabled changed to \(enabled) active=\(isActive) defersPrep=\(focusWork.defersOverlayPreparation)"
            )
            // Full-screen transitions have their own handler below. This one
            // remains for the visible card-menu path and inactive TabView tabs.
            guard !isFullScreenOverlayPresented else { return }
            handleHomeOverlayStateChange(isPresented: !enabled)
        }
        .onChange(of: isFullScreenOverlayPresented) { _, presented in
            TVHomeDebugTrace.log(
                "home.overlay.fullScreen changed to \(presented) active=\(isActive) defersPrep=\(focusWork.defersOverlayPreparation)"
            )
            handleHomeOverlayStateChange(isPresented: presented)
        }
        .onChange(of: detailsDidDisappearGeneration) { _, generation in
            guard !isFullScreenOverlayPresented else { return }
            guard let target = overlayRestoreCardID,
                  focusWork.restoringOverlayCardID == target else { return }
            TVHomeDebugTrace.log(
                "home.details.disappeared generation=\(generation) restoring target=\(target)"
            )
            // Details is now out of the hierarchy, so this is the first focus
            // request that tvOS can actually commit. The card's focus callback
            // will release the one-card lock on the next run-loop turn.
            focusedCardID = target
        }
        // Removing a card takes the focus capture with it: the restore target
        // still names the card that just left, and because every other card is
        // unfocusable while a capture stands, focus lands nowhere at all. Hand
        // the slot to whatever moved into it instead.
        .onChange(of: continueWatchingIDs) { _, ids in
            let previous = continueWatchingCardIDs
            continueWatchingCardIDs = ids
            guard let target = overlayRestoreCardID,
                  let removedID = continueWatchingMetaID(inCardKey: target),
                  !ids.contains(removedID),
                  let removedIndex = previous.firstIndex(of: removedID) else { return }

            // Invalidates the in-flight restores aimed at the removed card:
            // they only write focus while their own generation is current.
            overlayRestoreGeneration &+= 1
            guard !ids.isEmpty else {
                // Row is gone entirely. Drop the capture so the engine can place
                // focus itself rather than leaving every card disabled behind a
                // target that will never exist.
                overlayRestoreCardID = nil
                return
            }
            // The card that shifted into the slot, or the new last card when the
            // removed one was at the end.
            let successorID = ids[min(removedIndex, ids.count - 1)]
            let sectionPrefix = target.hasPrefix("\(TVHomeSection.upcomingId)\u{1}")
                ? TVHomeSection.upcomingId
                : TVHomeSection.continueWatchingId
            let successorKey = "\(sectionPrefix)\u{1}\(successorID)"
            overlayRestoreCardID = successorKey
            store.lastFocusedCardID = successorKey
            restoreOverlayFocus(to: successorKey, generation: overlayRestoreGeneration)
        }
        .modalCover(item: $browsingSection) { section in
            TVHomeCatalogBrowseView(
                section: section,
                repository: repository,
                watchedTitleKeys: watchedTitleKeys,
                onDismiss: { browsingSection = nil },
                onSelect: { meta in
                    browsingSection = nil
                    DispatchQueue.main.async {
                        navigateToDetailsFromHome(id: meta.id, type: meta.type)
                    }
                },
                onLongPress: onLongPressCard
            )
        }
    }

    /// - Parameter heroBleed: Horizontal safe-area inset this grid sits inside.
    ///   The scroll view gives it back so the hero backdrop runs to the physical
    ///   screen edges; every row below re-applies it so the posters keep the
    ///   gutter the rest of Home uses.
    @ViewBuilder
    private func homeGrid(sections: [TVHomeSection], heroBleed: CGFloat) -> some View {
        ScrollViewReader { gridScrollProxy in
        #if os(macOS)
        // The move handler scrolls through whichever proxy is held, and only
        // the row layout used to hand one over — so the grid never moved.
        let _ = DispatchQueue.main.async { macScrollProxy = gridScrollProxy }
        #endif
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: TVHomeGridLayout.sectionSpacing) {
                if sessionNeedsReauthentication && !isBannerDismissed {
                    TVReauthBannerView(
                        onSignIn: onRequestReauth,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isBannerDismissed = true
                            }
                        }
                    )
                    .padding(.horizontal, heroBleed)
                }

                if heroEnabled && !gridHeroItems.isEmpty {
                    TVGridHeroSlideshowView(
                        items: gridHeroItems,
                        selectedIndex: $gridHeroIndex,
                        shouldRequestInitialFocus: store.lastFocusedCardID == nil
                            && !didRequestInitialCardFocus
                            && !didRequestInitialGridHeroFocus,
                        onInitialFocusRequested: {
                            didRequestInitialGridHeroFocus = true
                            didRequestInitialCardFocus = true
                        },
                        backdropBleed: heroBleed,
                        scrollParallax: gridParallax,
                        episodeLines: gridHeroEpisodeLines,
                        macIsFocused: macGridHeroFocused,
                        // Only while the hero holds the caret: it is the only
                        // time it is on screen, and scroll clipping is off in
                        // the grid, so a trailer left playing kept decoding
                        // and compositing behind every row scrolled past —
                        // 9 to 17 late frames a keypress from the moment it
                        // started.
                        allowsTrailer: !isFullScreenOverlayPresented
                            && (macGridHeroFocused || isGridHeroFocused),
                        onFocusChange: { isGridHeroFocused = $0 }
                    ) { selectedMeta in
                        activateGridHeroSlide(selectedMeta)
                    }
                    #if os(macOS)
                    .modifier(MacRowSwipe(label: "gridHero", onePerSwipe: true) { delta in
                        macSwipeSlides(&gridHeroIndex, count: gridHeroItems.count, by: delta)
                    })
                    #endif
                    .id(gridHeroScrollID)
                }

                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    Group {
                    if !section.collectionFolders.isEmpty {
                        TVCollectionFolderRow(
                            id: section.id,
                            title: section.title,
                            horizontalEdgeInset: heroBleed,
                            folders: section.collectionFolders,
                            initialScrollIndex: rowScrollStore.index(for: section.id),
                            onScrollIndexChange: { rowScrollStore.setIndex($0, for: section.id) },
                            initialFocusCardKey: initialFocusCardKey,
                            macFocusedCardKey: macFocusKey,
                            externalFocus: $focusedCardID,
                            restrictFocusToCardKey: overlayRestoreCardID,
                            retainFocusAppearanceForCardKey: overlayRestoreCardID,
                            suppressFocusAnimations: suppressReturnFocusAnimations
                                && focusedRowIndex == index,
                            isRowFocused: focusedRowIndex == index,
                            onInitialFocusRequested: { didRequestInitialCardFocus = true },
                            onFocus: { folder in
                                let cardKey = "\(section.id)\u{1}\(folder.id)"
                                if focusWork.restoringOverlayCardID == cardKey {
                                    completeOverlayFocusRestore(for: cardKey)
                                }
                                focusedRowIndex = index
                                focusedCardID = cardKey
                                settleFolderFocus(folder, in: section.id)
                            },
                            onSelect: { folder in
                                openCollectionFolderFromHome(
                                    folder: folder,
                                    sectionTitle: section.title,
                                    restoreCardID: "\(section.id)\u{1}\(folder.id)"
                                )
                            }
                        )
                    } else if section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId {
                        TVCatalogRow(
                            id: section.id,
                            title: section.title,
                            addonName: section.addonName,
                            horizontalEdgeInset: heroBleed,
                            items: section.items,
                            progressByItemId: continueWatchingByMetaId,
                            watchedTitleKeys: watchedTitleKeys,
                            initialScrollIndex: rowScrollStore.index(for: section.id),
                            onScrollIndexChange: { rowScrollStore.setIndex($0, for: section.id) },
                            initialFocusCardKey: initialFocusCardKey,
                            landscapeFocusedId: nil,
                            macFocusedCardKey: macFocusKey,
                            externalFocus: $focusedCardID,
                            restrictFocusToCardKey: overlayRestoreCardID,
                            retainFocusAppearanceForCardKey: overlayRestoreCardID,
                            suppressFocusAnimations: suppressReturnFocusAnimations
                                && focusedRowIndex == index,
                            isRowFocused: focusedRowIndex == index,
                            onInitialFocusRequested: { didRequestInitialCardFocus = true },
                            onFocus: { meta in
                                focusedRowIndex = index
                                focusedCardID = "\(section.id)\u{1}\(meta.id)"
                                settleCatalogFocus(on: meta, in: section.id)
                            },
                            onBlur: { _ in },
                            onApproachEnd: { _ in },
                            onSelect: { meta in
                                if meta.id == NSFWVisibility.toggleCardID {
                                    NSFWVisibility.shared.showsInContinueWatching.toggle()
                                } else if let item = continueWatchingByMetaId[meta.id] {
                                    if item.isStillToAir {
                                        let cardKey = "\(section.id)\u{1}\(meta.id)"
                                        navigateToDetailsFromHome(
                                            id: meta.id,
                                            type: meta.type,
                                            restoreCardID: cardKey
                                        )
                                    } else {
                                        onResumePlayback(item)
                                    }
                                }
                            },
                            onLongPress: longPressHandler(for: section.id),
                            onOpenDetails: { meta in
                                let cardKey = "\(section.id)\u{1}\(meta.id)"
                                navigateToDetailsFromHome(
                                    id: meta.id,
                                    type: meta.type,
                                    restoreCardID: cardKey
                                )
                            },
                            onPlayContinueWatchingManually: onPlayContinueWatchingManually,
                            onStartContinueWatchingFromBeginning: onStartContinueWatchingFromBeginning,
                            onRemoveFromContinueWatching: onRemoveFromContinueWatching
                        )
                    } else {
                        TVHomeCatalogGridSection(
                            section: section,
                            watchedTitleKeys: watchedTitleKeys,
                            initialFocusCardKey: initialFocusCardKey,
                            macFocusedCardKey: macFocusKey,
                            externalFocus: $focusedCardID,
                            restrictFocusToCardKey: overlayRestoreCardID,
                            onInitialFocusRequested: { didRequestInitialCardFocus = true },
                            onFocus: { meta in
                                focusedRowIndex = index
                                focusedCardID = "\(section.id)\u{1}\(meta.id)"
                                settleCatalogFocus(on: meta, in: section.id)
                            },
                            onSelect: { meta in
                                navigateToDetailsFromHome(
                                    id: meta.id,
                                    type: meta.type,
                                    restoreCardID: "\(section.id)\u{1}\(meta.id)"
                                )
                            },
                            onLongPress: onLongPressCard,
                            onSeeAllFocus: {
                                focusedRowIndex = index
                                focusedSectionId = section.id
                                focusedCardID = "\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"
                            },
                            onSeeAll: { browsingSection = section }
                        )
                    }
                    }
                    .id(section.id)
                }
            }
            // The poster grids have a narrower intrinsic width than the screen.
            // Without this, LazyVStack proposes that width to the hero too,
            // leaving an empty strip along the trailing edge.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(
                .top,
                heroEnabled && !gridHeroItems.isEmpty ? 0 : TVHomeLayout.noHeroTopPadding
            )
            .padding(.bottom, 80)
        }
        .scrollIndicators(.hidden)
        .modifier(TVHomeScrollTracker(parallax: gridParallax))
        // Lets the hero's backdrop paint past this scroll view's bounds. Only
        // clipping is relaxed — widening the scroll view itself would push its
        // leading edge under the collapsed sidebar, and the focus engine reads
        // that geometry when deciding where a left press should land.
        .scrollClipDisabledIfAvailable()
        #if os(macOS)
        .onAppear { macRestoreGridViewport(using: gridScrollProxy) }
        #endif
        }
    }

    #if os(macOS)
    /// Brings the caret's card back into view when the grid is rebuilt.
    ///
    /// Only the selected tab keeps a Home tree, so leaving Home discards the
    /// grid's scroll view and returning builds a new one at the top — while
    /// the caret, which is plain state, stays on the card it was left on,
    /// scrolled out of sight. Positioned the way a move would place it, with
    /// no animation, so Home simply reopens where it was.
    private func macRestoreGridViewport(using proxy: ScrollViewProxy) {
        guard let key = macFocusedCardID,
              key != MacHomeFocus.gridHeroCardKey,
              let section = MacHomeFocus.sectionId(of: key) else { return }
        let isGridSection = macGridSectionIds.contains(section)
        // The section first. A card inside a section the lazy stack has not
        // built yet is not a scroll target at all — asking for it straight
        // away did nothing, and Home stayed at the top — while a section is
        // one of the stack's own children and is always known. Once that has
        // brought the section in, its cards exist and the card can be centred;
        // two tries, because the first can still land on estimated heights.
        func scroll(_ id: String, _ anchor: UnitPoint, after delay: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
            }
        }
        scroll(section, .top, after: 0)
        if isGridSection {
            scroll(key, .center, after: 0.25)
            scroll(key, .center, after: 0.6)
        } else {
            scroll(section, Self.gridRowAnchor, after: 0.25)
        }
        MacDiagnostics.log("homeGrid.restore key=" + key)
    }
    #endif

    /// Where a row (Continue Watching, a collection) stops in Grid View.
    ///
    /// Pinned to the very top, its title sat under the menu icon. An anchor
    /// of y lines up the point y down the row with the point y down the
    /// viewport, which leaves the row's top at y × (viewport − row). Rows are
    /// a uniform ~465 pt in a 1,080 pt canvas, so 0.15 puts the top about
    /// 90 pt down — clear of the icon, as with no hero in the row layouts.
    static let gridRowAnchor = UnitPoint(x: 0, y: 0.15)

    /// Scroll target for the grid hero; matches the stand-in section id the
    /// macOS caret uses for it, so the move handler scrolls to it by name.
    private var gridHeroScrollID: String {
        #if os(macOS)
        MacHomeFocus.gridHeroSectionId
        #else
        "grid.hero"
        #endif
    }

    /// How far the rows drop in Modern with Liquid Glass on: enough that the
    /// focused row — title and posters — is the only one on screen, the
    /// glass beneath it reading as a single shelf. Not while the featured
    /// carousel has focus, where the glass steps aside and the rows under the
    /// carousel would be pushed off the screen.
    static let liquidGlassRowsDropAmount: CGFloat = 100

    #if os(tvOS)
    /// The featured carousel is past its first slide, so Left belongs to it:
    /// it pages back. The menu stays out of the focus engine's reach until
    /// then, or Left would open the menu from any slide.
    private var carouselOwnsLeft: Bool {
        isActive && featureHeroActive && featureFocused && featureIndex > 0
    }
    #endif

    /// tvOS: while the featured carousel holds focus no row counts as the
    /// focused one, so the first row offers only its remembered card. Down
    /// from the carousel then lands there, not on whichever card sits under
    /// the carousel's centre — the third tile, or the fifth once the row had
    /// been scrolled.
    private var featureHoldsTVFocus: Bool {
        #if os(tvOS)
        isFeatureFocused && featureHeroActive
        #else
        false
        #endif
    }

    private var liquidGlassRowsDrop: CGFloat {
        guard homeLayout == "Modern",
              homeFrostedGlass,
              homeFrostedGlassLiquid,
              fullscreenHeroBackdrop,
              !featureFocused else { return 0 }
        return Self.liquidGlassRowsDropAmount
    }

    /// The title whose trailer plays behind Home, or nil for none: not while
    /// loading, not in Grid View (no backdrop), and not while anything covers
    /// Home, which stays mounted beneath Details and the player.
    private var heroTrailerMeta: NuvioMeta? {
        guard !showsLoading, homeLayout != "Grid View", !isFullScreenOverlayPresented else { return nil }
        return homeBackdropMeta
    }

    private var macGridHeroFocused: Bool {
        #if os(macOS)
        macFocusedCardID == MacHomeFocus.gridHeroCardKey
        #else
        false
        #endif
    }

    /// Nudges focus back to `target` after an overlay dismissal, in case the
    /// engine parked focus outside the rows (hero, sidebar) while the tab view
    /// was still fading in. Two attempts because cards are unfocusable at
    /// near-zero opacity; the trailing clear lifts the card restriction even
    /// if the saved card no longer exists (e.g. Continue Watching reordered),
    /// so the rows can never be left permanently unfocusable.
    /// The meta id inside a Continue Watching or Upcoming card key, or nil for any other row.
    private func continueWatchingMetaID(inCardKey key: String) -> String? {
        let cwPrefix = "\(TVHomeSection.continueWatchingId)\u{1}"
        if key.hasPrefix(cwPrefix) {
            return String(key.dropFirst(cwPrefix.count))
        }
        let upPrefix = "\(TVHomeSection.upcomingId)\u{1}"
        if key.hasPrefix(upPrefix) {
            return String(key.dropFirst(upPrefix.count))
        }
        return nil
    }

    /// Handles focus capture for both visible menus and full-screen overlays.
    /// Full-screen presentation intentionally does not toggle Home's disabled
    /// environment, so this transition hook replaces the old Details-specific
    /// `isEnabled` callback without rebuilding every resident shelf.
    private func handleHomeOverlayStateChange(isPresented: Bool) {
        // TabView may disable an unselected Home tab. Only overlay restoration
        // while Home remains selected should touch the saved focus target.
        guard isActive else {
            overlayRestoreGeneration &+= 1
            overlayRestoreCardID = nil
            return
        }

        if isPresented {
            // Direct Home → Details navigation already captured the target in
            // reference storage. Avoid publishing the one-card lock now; doing
            // so would rebuild every resident shelf before Details can draw.
            if focusWork.defersOverlayPreparation {
                TVHomeDebugTrace.log("home.overlay.presentation deferring preparation")
                focusWork.landscapeFocusTask?.cancel()
                focusWork.pendingLandscapeFocusedId = nil
                focusWork.focusSettleTask?.cancel()
                return
            }

            // For visible menus and non-Home overlay entry, capture the target
            // before focus is removed so the return path cannot jump to the
            // first card.
            armReturnFocusAnimationSuppression()
            overlayRestoreGeneration &+= 1
            let target = focusedCardID ?? store.lastFocusedCardID
            TVHomeDebugTrace.log("home.overlay.presentation setting target=\(target ?? "nil")")
            overlayRestoreCardID = target
        } else if focusWork.defersOverlayPreparation {
            let target = focusWork.pendingOverlayRestoreCardID
            focusWork.defersOverlayPreparation = false
            focusWork.pendingOverlayRestoreCardID = nil
            guard let target else {
                TVHomeDebugTrace.log("home.overlay.dismissal defersPrep with nil target")
                return
            }

            // Build the restriction only on return. Details is no longer
            // competing with this Home render, and delayed focus writes run
            // after the target modifier is mounted.
            armReturnFocusAnimationSuppression()
            overlayRestoreGeneration &+= 1
            TVHomeDebugTrace.log("home.overlay.dismissal restoring to target=\(target) gen=\(overlayRestoreGeneration)")
            overlayRestoreCardID = target
            restoreOverlayFocus(
                to: target,
                generation: overlayRestoreGeneration,
                waitForDetailsDisappearance: true
            )
        } else if let target = overlayRestoreCardID {
            TVHomeDebugTrace.log("home.overlay.dismissal fallback restoring to target=\(target) gen=\(overlayRestoreGeneration)")
            restoreOverlayFocus(to: target, generation: overlayRestoreGeneration)
        }
    }

    private func restoreOverlayFocus(
        to target: String,
        generation: Int,
        waitForDetailsDisappearance: Bool = false
    ) {
        TVHomeDebugTrace.log(
            "home.restoreOverlayFocus begin target=\(target) gen=\(generation) "
                + "waitForDetailsDisappearance=\(waitForDetailsDisappearance)"
        )
        focusWork.restoringOverlayCardID = target

        if waitForDetailsDisappearance {
            // The Details view is still mounted at this point. Its actual
            // onDisappear callback will issue the first focus request that
            // tvOS can commit; timer writes here only create a visible delay.
            TVHomeDebugTrace.log("home.restoreOverlayFocus waiting for details.disappear")
        } else {
            focusedCardID = target
            // Visible menus do not have a Details transition to wait for, so
            // retain their short retry window.
            for delay in [0.04, 0.12, 0.25, 0.45] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if overlayRestoreGeneration == generation, overlayRestoreCardID == target {
                        TVHomeDebugTrace.log("home.restoreOverlayFocus fire target=\(target) delay=\(delay)")
                        focusedCardID = target
                    }
                }
            }
        }

        // Fast fallback completion to ensure all cards are unlocked even if focus callback was missed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if overlayRestoreGeneration == generation, overlayRestoreCardID == target {
                completeOverlayFocusRestore(for: target)
            }
        }

        // Safety fallback if the lifecycle callback is lost. Normally the
        // target card's focus callback clears the lock much earlier.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if overlayRestoreGeneration == generation, overlayRestoreCardID == target {
                TVHomeDebugTrace.log("home.restoreOverlayFocus safety cleanup target=\(target)")
                if waitForDetailsDisappearance {
                    focusedCardID = target
                }
                overlayRestoreCardID = nil
                if focusWork.restoringOverlayCardID == target {
                    focusWork.restoringOverlayCardID = nil
                }
            }
        }
    }

    /// Release the one-card focus lock as soon as the intended card's real
    /// focus callback confirms restoration. Defer the unlock by one run-loop
    /// turn so the current focus transaction finishes with only that card
    /// eligible; unlocking inside the callback let tvOS jump to the first row
    /// in the six-row focus window (two rows above).
    private func completeOverlayFocusRestore(for cardKey: String) {
        guard focusWork.restoringOverlayCardID == cardKey || overlayRestoreCardID == cardKey else { return }
        let generation = overlayRestoreGeneration
        TVHomeDebugTrace.log("home.completeOverlayFocusRestore start cardKey=\(cardKey) gen=\(generation)")
        DispatchQueue.main.async {
            guard overlayRestoreGeneration == generation,
                  overlayRestoreCardID == cardKey else { return }

            TVHomeDebugTrace.log("home.completeOverlayFocusRestore done cardKey=\(cardKey)")
            focusWork.restoringOverlayCardID = nil
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                overlayRestoreCardID = nil
                focusedCardID = cardKey
            }
        }
    }

    /// The loading spinner should only replace the catalog on a genuine first
    /// load. When returning from a card the sections are already cached in the
    /// store, so we render them straight away instead of flashing the spinner.
    private var showsLoading: Bool {
        // A profile switch holds this on regardless of what is cached: the rows
        // underneath belong to the profile being left, and swapping them in
        // place is what made a switch look like Home assembling itself.
        if isProfileSwitching { return true }
        // Account progress is available before the add-on catalog requests
        // finish. Do not cover a ready Continue Watching row with the global
        // spinner while BetterPosters (or another large add-on) is loading.
        return isLoading && store.sections.isEmpty && continueWatching.isEmpty
    }

    private var firstFocusableSectionId: String? {
        visibleSections.first { $0.hasContent && !$0.isLoadingPlaceholder }?.id
    }

    /// Composite key of the card that should grab focus when the rows appear.
    /// On a fresh load that's the first card; when returning from details it's
    /// the card the user left on (persisted in the store), so focus lands back
    /// exactly where it was — the same behaviour as coming out of the menu.
    /// The carousel takes Home's first focus: nothing remembered, nothing
    /// requested yet.
    private var featureRequestsInitialFocus: Bool {
        featureHeroActive && store.lastFocusedCardID == nil && !didRequestInitialCardFocus
    }

    private func markInitialCardFocusRequested() {
        didRequestInitialCardFocus = true
    }

    // The bodies of Home's lifecycle handlers, kept out of `body`: inline,
    // their closures were type-checked with the whole modifier chain, which
    // grew past what the compiler would finish.
    private func handleHomeAppear() {
        // A TabView may recreate Home instead of keeping it mounted. Arm
        // before its saved focus is restored so the first layout pass is
        // already non-animated.
        if isActive, store.lastFocusedCardID != nil {
            armReturnFocusAnimationSuppression()
        }
        // Classic was never a distinct layout; collapse legacy values to Modern.
        if homeLayout == "Classic" { homeLayout = SettingsDefault.homeLayout }
        refreshContinueWatching()
        refreshWatchedTitles()
        // Only a Featured Carousel (Modern, or Grid's hero) waits on
        // Continue Watching — unless the saved list is already up.
        settleHeroIfNothingToWaitFor()
        scheduleContinueWatchingRefresh()
    }

    private func handleContinueWatchingStoreChange() {
        guard isActive else { return }
        refreshContinueWatching()
        #if os(macOS)
        // Every rebuild resets paging to page one, and rebuilds fire for
        // more reasons than launch — a watched-state change alone knocked
        // the row back to two titles. Refill from here so it does not
        // matter which trigger ran.
        Task { @MainActor in await macFillContinueWatchingPages() }
        #endif
    }

    private func handleContinueWatchingDismissal() {
        guard isActive else { return }
        let all = continueWatching + upcomingItems
        let remaining = all.filter { !ContinueWatchingDismissStore.isDismissed($0) }
        if remaining.count != all.count {
            setContinueWatching(remaining)
        }
    }

    /// Marks the hero settled straight away when Home has no Featured
    /// Carousel to wait for, or already shows the saved list.
    private func settleHeroIfNothingToWaitFor() {
        if !homeFeature || !continueWatching.isEmpty { store.markHeroSettled(holdsFocus: heroTakesInitialFocus) }
    }

    // Task ids for Home's loaders, named here: interpolated inline they left
    // the body's modifier chain too long for the type checker.
    private var catalogsTaskID: String {
        "\(contentIdentity.profileId):\(contentIdentity.catalogRevision):\(tmdbHomeSettingsKey)"
    }
    private var collectionsTaskID: String { "\(contentIdentity.profileId):\(collectionsRevision)" }
    private var smbTitlesTaskID: String { "\(contentIdentity.profileId):smbLocalTitles:\(smbLocalRowEnabled)" }
    private var jellyfinTitlesTaskID: String {
        "\(contentIdentity.profileId):jellyfinTitles:\(jellyfinLocalRowEnabled)"
    }

    /// A focusable hero is on screen: the Continue Watching carousel, or
    /// Grid View's hero.
    private var heroTakesInitialFocus: Bool {
        featureHeroActive || (homeLayout == "Grid View" && heroEnabled && !gridHeroItems.isEmpty)
    }

    private var initialFocusCardKey: String? {
        guard !didRequestInitialCardFocus else { return nil }
        if let pendingInitialFocusCardKey {
            return pendingInitialFocusCardKey
        }
        if let saved = store.lastFocusedCardID {
            return saved
        }
        // Home opens on its hero: the rows leave the first focus to it.
        if heroTakesInitialFocus { return nil }
        guard let section = visibleSections.first(where: {
            $0.hasContent && !$0.isLoadingPlaceholder
        }) else { return nil }
        if let folder = section.collectionFolders.first {
            return "\(section.id)\u{1}\(folder.id)"
        }
        guard let first = section.items.first else { return nil }
        return "\(section.id)\u{1}\(first.id)"
    }

    /// Stable, small signature for progressive row publication. It lets the
    /// lazy viewport retry saved-focus preparation without comparing metadata
    /// arrays or rebuilding work for every card.
    private var initialFocusContentSignature: String {
        let sectionSignature = visibleSections.map { section in
            "\(section.id)\u{1}\(section.isLoadingPlaceholder ? 1 : 0)"
                + "\u{1}\(section.items.count)\u{1}\(section.collectionFolders.count)"
        }
        .joined(separator: "\u{1e}")
        return "\(store.hasLoaded)\u{1e}\(sectionSignature)"
    }

    /// Finds the saved card without assuming that section or card IDs contain
    /// no separators. The lazy vertical stack must know the distant section
    /// before its card can run the existing initial-focus callback.
    private func initialFocusLocation(
        in sections: [TVHomeSection]
    ) -> (sectionIndex: Int, sectionID: String, cardIndex: Int)? {
        guard let focusKey = initialFocusCardKey else { return nil }

        for (sectionIndex, section) in sections.enumerated() {
            let prefix = "\(section.id)\u{1}"
            guard focusKey.hasPrefix(prefix) else { continue }
            let cardID = String(focusKey.dropFirst(prefix.count))

            if let cardIndex = section.collectionFolders.firstIndex(where: { $0.id == cardID }) {
                return (sectionIndex, section.id, cardIndex)
            }
            if let cardIndex = section.items.firstIndex(where: { $0.id == cardID }) {
                return (sectionIndex, section.id, cardIndex)
            }
        }
        return nil
    }

    /// Seeds both vertical and horizontal restoration state before a distant
    /// saved card can request focus from a lazily mounted row.
    private func prepareInitialFocusViewport(
        for sections: [TVHomeSection],
        using proxy: ScrollViewProxy
    ) {
        guard !didPrepareInitialFocusViewport else { return }
        #if os(macOS)
        // Opening on the carousel (see `seedMacHomeFocusIfNeeded`): stay at
        // the top instead of scrolling to the remembered row.
        if featureHeroActive {
            didPrepareInitialFocusViewport = true
            return
        }
        #endif
        guard let location = initialFocusLocation(in: sections) else {
            // Keep a saved target alive while progressive loading has not yet
            // published its section. Once the final tree is known, fall back
            // safely to normal first-row focus if that card truly disappeared.
            if !store.hasLoaded {
                if pendingInitialFocusCardKey == nil {
                    pendingInitialFocusCardKey = store.lastFocusedCardID
                }
                return
            }
            pendingInitialFocusCardKey = nil
            didPrepareInitialFocusViewport = true
            store.lastFocusedCardID = nil
            return
        }

        didPrepareInitialFocusViewport = true
        focusedRowIndex = location.sectionIndex
        rowScrollStore.setIndex(location.cardIndex, for: location.sectionID)

        // Fresh first-row focus already has the correct viewport. Preserve its
        // existing first-load behavior and only move the lazy stack for a
        // distant saved section.
        guard location.sectionIndex > 0 else { return }
        DispatchQueue.main.async {
            guard !self.didRequestInitialCardFocus else { return }
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                proxy.scrollTo(location.sectionID, anchor: .top)
            }
        }
    }

    /// Catalog poster row estimate (title + strip + labels padding).
    private var estimatedCatalogRowHeight: CGFloat {
        let imageHeight: CGFloat = homeLayout == "Compact" ? 255 : 315
        let stripHeight = imageHeight + (posterLabels ? 48 : 0) + TVHomeLayout.stripVerticalPadding * 2
        // One 30pt Inter title line plus the row's 10pt internal spacing.
        return stripHeight + TVHomeLayout.rowTitleBlock
    }

    /// Collection folder row estimate. Curated templates may hide every folder
    /// label even when poster labels are enabled globally.
    /// A collection row is exactly as tall as a catalog row now — it keeps the
    /// label space even when its folders hide their titles — so the estimate
    /// is the same.
    private func estimatedCollectionRowHeight(for section: TVHomeSection) -> CGFloat {
        estimatedCatalogRowHeight
    }

    private func estimatedHeight(for section: TVHomeSection) -> CGFloat {
        return section.collectionFolders.isEmpty
            ? estimatedCatalogRowHeight
            : estimatedCollectionRowHeight(for: section)
    }

    /// Captures return identity without publishing SwiftUI state. Publishing
    /// `overlayRestoreCardID` here invalidates the entire Home tree on the same
    /// frame that Details is trying to mount, which is why Search felt faster.
    private func navigateToDetailsFromHome(
        id: String,
        type: String,
        restoreCardID: String? = nil
    ) {
        focusWork.defersOverlayPreparation = true
        focusWork.pendingOverlayRestoreCardID = restoreCardID
            ?? focusedCardID
            ?? store.lastFocusedCardID
        onNavigateToDetails(id, type)
    }

    private func openCollectionFolderFromHome(
        folder: TVCollectionFolderItem,
        sectionTitle: String,
        restoreCardID: String? = nil
    ) {
        focusWork.defersOverlayPreparation = true
        focusWork.pendingOverlayRestoreCardID = restoreCardID
            ?? focusedCardID
            ?? store.lastFocusedCardID
        onOpenCollectionFolder(folder, sectionTitle)
    }

    private var visibleSections: [TVHomeSection] {
        let cwFirstId = continueWatchingMetas.first?.id ?? ""
        let upFirstId = upcomingMetas.first?.id ?? ""
        let localCount = localTitlesSection?.items.count ?? -1
        let jellyfinCount = jellyfinSection?.items.count ?? -1
        let storeSectionsSignature = store.sections.map { "\($0.id):\($0.items.count)" }.joined(separator: "|")
        let signature = "\(continueWatchingMetas.count)_\(cwFirstId)_\(upcomingMetas.count)_\(upFirstId)_\(continueWatching.isEmpty)_\(localCount)_\(jellyfinCount)_\(storeSectionsSignature)_\(hideUnreleased)"

        if let cached = focusWork.cachedVisibleSections, cached.signature == signature {
            return cached.sections
        }

        let resumeSection = TVHomeSection(
            id: TVHomeSection.continueWatchingId,
            title: L10n.string("home_continue_watching", fallback: "Continue Watching"),
            items: continueWatchingMetas
        )
        let upcomingSection = TVHomeSection(
            id: TVHomeSection.upcomingId,
            title: L10n.string("tvos_home_upcoming", fallback: "Upcoming"),
            items: upcomingMetas
        )
        let pinnedSections = (continueWatchingMetas.isEmpty ? [] : [resumeSection])
            + (upcomingMetas.isEmpty ? [] : [upcomingSection])
            + [localTitlesSection, jellyfinSection].compactMap { $0 }
        let allSections = pinnedSections + store.sections

        let result: [TVHomeSection]
        if !hideUnreleased {
            result = allSections
        } else {
            let today = ContentReleasePolicy.todayIsoDay()
            result = allSections.map { section in
                // Collection folder rows don't carry title posters; leave them intact.
                if !section.collectionFolders.isEmpty
                    || section.id == TVHomeSection.localTitlesId
                    || section.id == TVHomeSection.jellyfinId {
                    return section
                }
                var copy = section
                copy.items = section.items.filter {
                    !ContentReleasePolicy.isUnreleased($0, today: today)
                }
                return copy
            }
        }

        focusWork.cachedVisibleSections = TVHomeFocusWork.CachedVisibleSections(
            signature: signature,
            sections: result
        )
        return result
    }

    /// Held cards in the Continue Watching / Upcoming row open the resume menu; every other
    /// row keeps the generic title menu. A Continue Watching card whose entry has
    /// since gone (the row refreshed mid-press) falls back rather than doing
    /// nothing.
    private func longPressHandler(for sectionId: String) -> ((NuvioMeta) -> Void)? {
        guard (sectionId == TVHomeSection.continueWatchingId || sectionId == TVHomeSection.upcomingId),
              let onLongPressContinueWatching else {
            return onLongPressCard
        }
        return { meta in
            if meta.id == NSFWVisibility.toggleCardID { return }
            if let item = continueWatchingByMetaId[meta.id] {
                onLongPressContinueWatching(item)
            } else {
                onLongPressCard?(meta)
            }
        }
    }

    /// Continue Watching context for the hero — only when the focused card is
    /// actually in the Continue Watching / Upcoming row. The same title can also appear in
    /// catalog rows (Popular etc.), where the hero should stay generic.
    private func heroContinueItem(for meta: NuvioMeta) -> ContinueWatchingItem? {
        guard visibleFocusedMeta != nil,
              (focusedSectionId == TVHomeSection.continueWatchingId || focusedSectionId == TVHomeSection.upcomingId) else { return nil }
        return continueWatchingByMetaId[meta.id]
    }

    /// Titles the featured carousel cycles.
    private var featureItems: [ContinueWatchingItem] {
        Array(continueWatching.prefix(20))
    }

    /// What the carousel pages through: its titles, then the NSFW toggle
    /// while Continue Watching holds 18+ titles. The row is hidden while the
    /// carousel shows Continue Watching, so the toggle has to be here.
    private var featureSlides: [ContinueWatchingItem] {
        NSFWVisibility.shared.continueWatchingAdultCount > 0
            ? featureItems + [NSFWVisibility.shared.toggleSlide]
            : featureItems
    }

    /// The feature only stands in for the hero when it has something to show —
    /// a new profile with no history keeps the ordinary hero.
    private var featureHeroActive: Bool {
        homeFeature && homeLayout != "Grid View" && !featureItems.isEmpty
    }

    #if os(macOS)
    /// The Continue Watching entry the caret is on, from either the featured
    /// carousel or the Continue Watching row — or nil anywhere else, which is
    /// what keeps R inert on the rest of Home.
    private func macRemovableContinueWatchingItem() -> ContinueWatchingItem? {
        if featureHeroActive, featureFocused, featureItems.indices.contains(featureIndex) {
            return featureItems[featureIndex]
        }
        guard let key = macFocusedCardID,
              MacHomeFocus.sectionId(of: key) == TVHomeSection.continueWatchingId,
              let separator = key.firstIndex(of: "\u{1}")
        else { return nil }
        let metaId = String(key[key.index(after: separator)...])
        return continueWatchingByMetaId[metaId]
    }
    #endif

    /// Whether the featured block is the focused element, and so in carousel
    /// mode rather than standing in as the focus-following hero.
    ///
    /// tvOS has the focus engine set `isFeatureFocused`; macOS has no focus
    /// engine, so the highlight is the plain `macFocusedCardID` and the
    /// carousel is simply the card it names.
    private var featureFocused: Bool {
        #if os(macOS)
        return macFocusedCardID == MacHomeFocus.featureCardKey
        #else
        return isFeatureFocused
        #endif
    }

    private var visibleHero: NuvioMeta? {
        guard let hero = store.hero, isVisible(hero) else { return visibleSections.first?.items.first }
        return hero
    }

    private var visibleFocusedMeta: NuvioMeta? {
        guard let focusedMeta, isVisible(focusedMeta) else { return nil }
        return focusedMeta
    }

    /// Featured titles for Grid View's automatic hero. Start with one item from
    /// each catalog for variety, then fill any remaining carousel slots from
    /// the catalog order without duplicates.
    /// Grid View's hero shows Continue Watching when Featured Carousel is on
    /// and there is something to continue; otherwise titles from the catalogs.
    private var gridHeroUsesContinueWatching: Bool {
        homeFeature && homeLayout == "Grid View" && !featureItems.isEmpty
    }

    /// Continue Watching is showing as the hero — Modern's carousel, or Grid
    /// View's hero with Featured Carousel on — so the row would only repeat it.
    private var continueWatchingInHero: Bool {
        featureHeroActive || (gridHeroUsesContinueWatching && heroEnabled)
    }

    /// "S2 E8 · Title" for each Continue Watching slide in Grid's hero.
    private var gridHeroEpisodeLines: [String: String] {
        guard gridHeroUsesContinueWatching else { return [:] }
        return Dictionary(
            featureItems.compactMap { item in item.episodeDisplayLine.map { (item.meta.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Opens a Grid hero slide: a Continue Watching slide resumes, as the
    /// Modern carousel does (an unaired Up Next opens its page instead).
    private func activateGridHeroSlide(_ meta: NuvioMeta) {
        if gridHeroUsesContinueWatching,
           let item = featureItems.first(where: { $0.meta.id == meta.id }) {
            if item.isStillToAir {
                navigateToDetailsFromHome(id: item.meta.id, type: item.meta.type)
            } else {
                onResumePlayback(item)
            }
            return
        }
        navigateToDetailsFromHome(id: meta.id, type: meta.type)
    }

    private var gridHeroItems: [NuvioMeta] {
        if gridHeroUsesContinueWatching { return featureItems.map(\.meta) }
        let catalogSections = visibleSections.filter {
            $0.id != TVHomeSection.continueWatchingId && $0.id != TVHomeSection.upcomingId && $0.collectionFolders.isEmpty
        }
        let selectedIDs = (try? JSONDecoder().decode([String].self, from: heroCatalogsData)) ?? []
        let selectedSet = Set(selectedIDs)
        let selectedSections = catalogSections.filter { selectedSet.contains($0.id) }
        // Empty is the default "all catalogs" state. If saved catalogs are no
        // longer available, also fall back to all rows instead of losing Hero.
        let heroSections = selectedSet.isEmpty || selectedSections.isEmpty
            ? catalogSections
            : selectedSections
        var seen: Set<String> = []
        var result: [NuvioMeta] = []

        func appendIfNeeded(_ item: NuvioMeta) {
            let key = "\(item.type.lowercased())\u{1f}\(item.id)"
            guard seen.insert(key).inserted else { return }
            result.append(item)
        }

        for section in heroSections {
            if let first = section.items.first { appendIfNeeded(first) }
            if result.count == TVHomeGridLayout.heroPageLimit { return result }
        }
        for section in heroSections {
            for item in section.items {
                appendIfNeeded(item)
                if result.count == TVHomeGridLayout.heroPageLimit { return result }
            }
        }
        return result
    }

    private func landscapeFocusedId(for sectionId: String) -> String? {
        guard let landscapeFocusedId,
              landscapeFocusedId.hasPrefix("\(sectionId)\u{1}") else {
            return nil
        }
        return landscapeFocusedId
    }

    private var homeBackdropURL: String? {
        // Featured carousel owns the backdrop while it holds focus, so the art
        // tracks the slide rather than whatever card was focused last.
        if featureHeroActive, featureFocused, featureItems.indices.contains(featureIndex) {
            return preferredBackdropURL(for: featureItems[featureIndex].meta)
        }
        // Collection folder focus uses its own hero backdrop (Android Modern
        // Home parity). Fall back to the focused/hero title poster otherwise.
        if let folder = focusedCollectionFolder {
            return folder.preferredHeroBackdropURLString
                ?? preferredBackdropURL(for: visibleHero)
        }
        return preferredBackdropURL(for: visibleFocusedMeta) ?? preferredBackdropURL(for: visibleHero)
    }

    /// Row and column of the title whose art the backdrop shows, so the
    /// backdrop can slide the way focus moved. The featured carousel is
    /// row -1.
    private var backdropGridPosition: CGPoint? {
        if featureHeroActive, featureFocused, featureItems.indices.contains(featureIndex) {
            return CGPoint(x: featureIndex, y: -1)
        }
        guard let id = homeBackdropMeta?.id else { return nil }
        for (row, section) in visibleSections.enumerated() {
            if let column = section.items.firstIndex(where: { $0.id == id }) {
                return CGPoint(x: column, y: row)
            }
        }
        return nil
    }

    /// The title whose art the backdrop is currently showing, so the hero
    /// trailer plays for whatever is actually on screen. Mirrors
    /// `homeBackdropURL`'s choice exactly — a focused collection folder shows
    /// the folder's own hero art, which belongs to no single title, so that
    /// case deliberately yields nothing to play.
    private var homeBackdropMeta: NuvioMeta? {
        if featureHeroActive, featureFocused, featureItems.indices.contains(featureIndex) {
            return featureItems[featureIndex].meta
        }
        if focusedCollectionFolder != nil { return nil }
        return visibleFocusedMeta ?? visibleHero
    }

    private func preferredBackdropURL(for meta: NuvioMeta?) -> String? {
        guard let meta else { return nil }

        // Match PosterCard's landscape artwork selection. BetterPosters catalog
        // entries intentionally contain `poster` without `background`; falling
        // back here keeps the focused card and the Home backdrop in sync.
        for candidate in [meta.backgroundUrl, meta.posterUrl] {
            let url = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !url.isEmpty { return url }
        }
        return nil
    }

    private func isVisible(_ meta: NuvioMeta) -> Bool {
        guard hideUnreleased else { return true }
        return !ContentReleasePolicy.isUnreleased(meta)
    }

    private func shouldDisplayContinueWatchingItem(_ item: ContinueWatchingItem) -> Bool {
        (!item.isUpNextEntry || ContinueWatchingFeatureFlags.nextUpCardsEnabled)
            && isVisible(item.meta)
            && (showUnairedNextUp || !item.isUpNextEntry || item.hasAired || item.isAiringToday)
            && !ContinueWatchingDismissStore.isDismissed(item)
    }

    private func requestLoadingFocus() {
        DispatchQueue.main.async {
            isLoadingFocusActive = true
        }
    }

    @MainActor
    private func loadWithAutomaticRetry(
        for identity: TVHomeContentIdentity,
        forceReload: Bool = false
    ) async {
        guard identity.profileId != "none" && !identity.profileId.isEmpty else {
            isLoading = false
            return
        }
        let maximumAttempts = 3
        for attempt in 0..<maximumAttempts {
            await load(for: identity, forceReload: forceReload || attempt > 0)
            guard !Task.isCancelled else { return }
            if store.isLoaded(for: identity) {
                // Add-on rows are best-effort, so a partial response is still
                // useful. Keep it visible, wait briefly, then replace the tree
                // once instead of caching the omission for the whole session.
                guard repository.homeCatalogLoadWasPartial else { return }
                let failure = repository.homeCatalogFailureSignature
                // This recovery is for a transient outage. A failure set an
                // earlier retry already failed to change is permanent -- a dead
                // add-on URL, or a catalog its host always rejects -- and
                // retrying it re-fetches every row from every add-on to recover
                // nothing, on every profile entry for the rest of the session.
                if let failure, Self.unimprovedHomeFailures.contains(failure) { return }
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    return
                }
                await load(for: identity, forceReload: true)
                if let failure, repository.homeCatalogFailureSignature == failure {
                    Self.unimprovedHomeFailures.insert(failure)
                }
                return
            }
            guard attempt < maximumAttempts - 1 else { return }

            do {
                try await Task.sleep(
                    nanoseconds: UInt64(attempt + 1) * 1_000_000_000
                )
            } catch {
                return
            }
        }
    }

    @MainActor
    private func load(
        for identity: TVHomeContentIdentity,
        forceReload: Bool = false
    ) async {
        guard identity.profileId != "none" && !identity.profileId.isEmpty else {
            isLoading = false
            return
        }
        // Auto stream quality from the first Home, so Settings shows it.
        SmartPlayDefaults.applyIfNeeded()
        // Progress is local/account-synced state and does not depend on the
        // catalog network request below. Publish it first so Home is useful
        // even while a large add-on is still resolving its rows.
        refreshContinueWatching()
        refreshWatchedTitles()

        // Returning from a card: the catalog is still cached in the store, so
        // skip the network round-trip. The saved card re-focuses itself via
        // `initialFocusCardKey`, which restores the row/scroll position too.
        if !forceReload, store.isLoaded(for: identity) {
            isLoading = false
            refreshContinueWatching()
            refreshWatchedTitles()
            return
        }

        let generation = store.beginLoad(for: identity)
        // Captured before the first request so it describes what this load read,
        // not what a settings change mid-flight left behind.
        let inputSignature = repository.homeCatalogInputSignature
        isLoading = true
        errorMessage = nil

        // Collections are already local once account sync applies them. Publish
        // their folder rows before starting provider requests so a slow catalog
        // host cannot hold the user's collections off Home.
        let collectionSections = await loadCollectionSections()
        guard store.isCurrentLoad(generation, for: identity) else { return }
        let previouslyLoadedCatalogSections = store.sections.filter {
            !$0.isCollectionRow
                && !$0.isLoadingPlaceholder
                && isHomeCatalogSectionFromEnabledSource($0)
        }
        // Seeded before the first publish so a cold Home shows its rows'
        // titles and spinning cards immediately, rather than assembling itself
        // row by row under the user.
        homeLoadingPlaceholders = homeSkeletonSections(
            excluding: Set(previouslyLoadedCatalogSections.map(\.id))
                .union(collectionSections.map(\.id))
        )
        publishHomeSections(
            catalogSections: previouslyLoadedCatalogSections,
            collectionSections: collectionSections,
            resetFocusIfEmpty: true
        )

        var receivedCatalogUpdate = false
        do {
            var latestCatalogSections: [TVHomeSection] = []
            for try await catalogs in repository.homeCatalogsProgressively() {
                try Task.checkCancellation()
                guard store.isCurrentLoad(generation, for: identity) else { return }
                let catalogSections = await makeHomeCatalogSections(from: catalogs)
                try Task.checkCancellation()
                guard store.isCurrentLoad(generation, for: identity) else { return }
                latestCatalogSections = catalogSections
                receivedCatalogUpdate = receivedCatalogUpdate || !catalogSections.isEmpty
                let loadedIds = Set(catalogSections.map(\.id))
                let retainedPrevious = previouslyLoadedCatalogSections.filter {
                    !loadedIds.contains($0.id)
                }
                publishHomeSections(
                    // Keep the previous successful tree while this replacement
                    // is still arriving, then publish the exact final result
                    // below. Late rows append without making earlier rows flash.
                    catalogSections: catalogSections + retainedPrevious,
                    collectionSections: collectionSections,
                    resetFocusIfEmpty: true
                )
            }
            guard receivedCatalogUpdate || !collectionSections.isEmpty else {
                throw URLError(.cannotLoadFromNetwork)
            }
            guard store.isCurrentLoad(generation, for: identity) else { return }
            // Every row this load was going to produce has arrived; whatever is
            // still a skeleton is never coming.
            clearHomeLoadingPlaceholders()
            publishHomeSections(
                catalogSections: receivedCatalogUpdate
                    ? latestCatalogSections
                    : previouslyLoadedCatalogSections,
                collectionSections: collectionSections,
                resetFocusIfEmpty: true
            )
            store.finishLoad(generation, for: identity)
            lastLoadedInputSignature = inputSignature
            refreshContinueWatching()
            refreshWatchedTitles()
            isLoading = false
        } catch is CancellationError {
            guard store.isCurrentLoad(generation, for: identity) else { return }
            store.cancelLoad(generation, for: identity)
            clearHomeLoadingPlaceholders()
            isLoading = false
        } catch {
            guard store.isCurrentLoad(generation, for: identity) else { return }
            clearHomeLoadingPlaceholders()
            errorMessage = error.localizedDescription
            // Synced collections or progressively loaded catalogs remain useful
            // even if another provider failed after they were published.
            if receivedCatalogUpdate || !collectionSections.isEmpty {
                store.finishLoad(generation, for: identity)
                lastLoadedInputSignature = inputSignature
            } else {
                store.cancelLoad(generation, for: identity)
            }
            isLoading = false
        }
    }

    @MainActor
    private func reloadHomeAfterSyncedInputs(for identity: TVHomeContentIdentity) async {
        guard identity.profileId != "none" && !identity.profileId.isEmpty else { return }
        // Do not overlap the revision-owned load. Waiting preserves its useful
        // rows, then forceReload replaces them using the complete synced inputs.
        while store.isLoading(for: identity) {
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
        }
        guard !Task.isCancelled, identity == contentIdentity else { return }
        // The notification means sync finished, not that it changed anything
        // Home reads. When the add-on and catalog settings are byte-identical
        // to the ones the completed load already used, this reload re-fetches
        // every catalog from every add-on to rebuild the same tree.
        guard repository.homeCatalogInputSignature != lastLoadedInputSignature else { return }
        await load(for: identity, forceReload: true)
    }

    @MainActor
    private func makeHomeCatalogSections(from catalogs: [NuvioCatalog]) async -> [TVHomeSection] {
        var loadedSections: [TVHomeSection] = []
        loadedSections.reserveCapacity(catalogs.count)

        for catalog in catalogs {
            guard !Task.isCancelled else { return loadedSections }
            var items: [NuvioMeta]
            let pendingItems: [NuvioMeta]
            let nextSkip: Int
            if let catalogItems = catalog.items {
                let initialCount = min(18, catalogItems.count)
                let initialItems = Array(catalogItems.prefix(initialCount))
                items = await TmdbDetailsService.localizedMetadata(for: initialItems)
                let remainingItems = Array(catalogItems.dropFirst(initialCount))
                items.append(contentsOf: remainingItems)
                pendingItems = []
                nextSkip = catalogItems.count
            } else {
                var resolvedItems: [NuvioMeta] = []
                for id in catalog.itemIds {
                    if let meta = try? await repository.getMetadata(
                        id: id,
                        type: catalog.contentType ?? "movie"
                    ) {
                        resolvedItems.append(meta)
                    }
                }
                items = resolvedItems
                pendingItems = []
                nextSkip = items.count
            }

            let canRequestMore = catalog.contentType != nil && catalog.catalogId != nil
            loadedSections.append(
                TVHomeSection(
                    id: catalog.id,
                    title: catalog.name,
                    items: items,
                    contentType: catalog.contentType,
                    catalogId: catalog.catalogId,
                    addonId: catalog.addonId,
                    addonName: catalog.addonName,
                    catalogGenre: catalog.catalogGenre,
                    pendingItems: pendingItems,
                    nextSkip: nextSkip,
                    hasMore: !items.isEmpty && (!pendingItems.isEmpty || canRequestMore)
                )
            )
        }
        return loadedSections
    }

    /// Pinning is an invariant above the user/catalog order: saved cross-device
    /// row positions may arrange the remainder, but can never push a pinned
    /// collection below a catalog.
    #if os(macOS)
    /// Arrow-key focus movement for Home.
    ///
    /// macOS has no focus engine, so this writes the same `focusedCardID` the
    /// cards bind to. Kept out of the view builder deliberately — inline it was
    /// enough to push the enclosing expression past the type-checker's budget.
    /// Updates the hero/backdrop for a focused card key.
    ///
    /// On tvOS the card itself reports focus and Home reacts. That callback never
    /// arrives here, because moving focus means writing a shared key and the card
    /// does not re-render for it — so Home resolves the meta itself.
    private func macPublishHero(for cardKey: String) {
        // The carousel draws its own slide and owns the backdrop while it is
        // focused; publishing a row hero here would flip it out of carousel
        // mode the moment it took the highlight.
        guard cardKey != MacHomeFocus.featureCardKey,
              cardKey != MacHomeFocus.gridHeroCardKey else { return }
        guard let sectionId = MacHomeFocus.sectionId(of: cardKey) else { return }
        let itemId = String(cardKey.dropFirst(sectionId.count + 1))
        guard let section = macNavigableSections.first(where: { $0.id == sectionId }) else { return }
        if let meta = section.items.first(where: { $0.id == itemId }) {
            settleCatalogFocus(on: meta, in: sectionId)
        } else if let folder = section.collectionFolders.first(where: { $0.id == itemId }) {
            settleFolderFocus(folder, in: sectionId)
        }
    }

    /// Puts focus on a card when nothing holds it, so arrow keys are routed to
    /// Home at all. Prefers the card the user was last on.
    private func seedMacHomeFocusIfNeeded() {
        guard macFocusedCardID == nil else { return }
        // With the Continue Watching carousel on, Home opens on it, at the top,
        // rather than on the card last left in a row further down.
        if featureHeroActive {
            MacDiagnostics.log("homeFocus.seed feature")
            macFocusedCardID = MacHomeFocus.featureCardKey
            return
        }
        let sections = macNavigableSections
        let gridIds = macGridSectionIds
        let remembered = store.lastFocusedCardID
        let seed = remembered.flatMap { key in
            sections.contains {
                (gridIds.contains($0.id) ? MacHomeFocus.gridCardKeys(for: $0) : MacHomeFocus.cardKeys(for: $0))
                    .contains(key)
            } ? key : nil
        } ?? MacHomeFocus.firstCardKey(sections: sections, gridSectionIds: gridIds)
        guard let seed else { return }
        MacDiagnostics.log("homeFocus.seed \(seed)")
        macFocusedCardID = seed
    }

    /// Opens whatever the focused card points at, mirroring a row's `onSelect`:
    /// Continue Watching resumes (unless it is an unaired Up Next entry), and
    /// everything else opens details.
    private func macActivateFocusedCard() {
        // Home stays mounted behind the overlays; the same guard the move
        // handler uses keeps it from acting while one is up.
        guard isActive, !isFullScreenOverlayPresented else { return }
        if MacMenuState.shared.handleReturn() { return }
        guard let cardKey = macFocusedCardID else { return }
        if cardKey == MacHomeFocus.featureCardKey {
            let slides = featureSlides
            guard slides.indices.contains(featureIndex) else { return }
            let item = slides[featureIndex]
            MacDiagnostics.log("homeFocus.activate feature slide=\(featureIndex)")
            if item.cardKind == NSFWVisibility.toggleCardID {
                NSFWVisibility.shared.showsInContinueWatching.toggle()
                return
            }
            if item.isStillToAir {
                navigateToDetailsFromHome(id: item.meta.id, type: item.meta.type)
            } else {
                onResumePlayback(item)
            }
            return
        }
        if cardKey == MacHomeFocus.gridHeroCardKey {
            let slides = gridHeroItems
            guard slides.indices.contains(gridHeroIndex) else { return }
            activateGridHeroSlide(slides[gridHeroIndex])
            return
        }
        guard let sectionId = MacHomeFocus.sectionId(of: cardKey) else { return }
        let itemId = String(cardKey.dropFirst(sectionId.count + 1))
        guard let section = macNavigableSections.first(where: { $0.id == sectionId }) else { return }
        if itemId == TVHomeGridLayout.seeAllID {
            browsingSection = section
            return
        }

        if let folder = section.collectionFolders.first(where: { $0.id == itemId }) {
            openCollectionFolderFromHome(
                folder: folder,
                sectionTitle: section.title,
                restoreCardID: cardKey
            )
            return
        }

        guard let meta = section.items.first(where: { $0.id == itemId }) else { return }
        MacDiagnostics.log("homeFocus.activate " + cardKey)
        if meta.id == NSFWVisibility.toggleCardID {
            NSFWVisibility.shared.showsInContinueWatching.toggle()
            return
        }

        let isResumeRow = sectionId == TVHomeSection.continueWatchingId
            || sectionId == TVHomeSection.upcomingId
        if isResumeRow, let item = continueWatchingByMetaId[meta.id] {
            if item.isStillToAir {
                navigateToDetailsFromHome(id: meta.id, type: meta.type, restoreCardID: cardKey)
            } else {
                onResumePlayback(item)
            }
            return
        }
        navigateToDetailsFromHome(id: meta.id, type: meta.type, restoreCardID: cardKey)
    }

    #if os(macOS)
    /// Materialises the rest of the Continue Watching plan.
    ///
    /// The builder renders one ~20-entry slice per page and filters most of it
    /// out as already watched, so page one yields a couple of rows from a plan
    /// of seventy-odd. On tvOS the rest arrive as focus nears the end of the
    /// row; with a pointer and a wide window that just reads as a truncated
    /// list. Bounded so a long history cannot spin here.
    @MainActor
    private func macFillContinueWatchingPages() async {
        guard !focusWork.isFillingMacPages else { return }
        focusWork.isFillingMacPages = true
        defer { focusWork.isFillingMacPages = false }
        var pages = 0
        while ContinueWatchingBuilder.canLoadMore, pages < 8 {
            _ = await ContinueWatchingBuilder.loadNextPage()
            pages += 1
        }
        refreshContinueWatching()
    }
    #endif

    /// Exactly the rows the view lays out, including the pinned ones that
    /// `store.sections` does not carry.
    ///
    /// The featured carousel is the Continue Watching surface while it is on,
    /// so it takes that row's place here exactly as it does on screen — as a
    /// stand-in row holding one card (see `MacHomeFocus.cardKeys`).
    private var macNavigableSections: [TVHomeSection] {
        let rows = visibleSections.filter(\.hasContent).filter {
            !(continueWatchingInHero && $0.id == TVHomeSection.continueWatchingId)
        }
        if homeLayout == "Grid View" {
            // The grid drops loading placeholders and puts its own hero
            // slideshow above the rows.
            let gridRows = rows.filter { !$0.isLoadingPlaceholder }
            guard heroEnabled && !gridHeroItems.isEmpty else { return gridRows }
            return [TVHomeSection(id: MacHomeFocus.gridHeroSectionId, title: "", items: [])] + gridRows
        }
        guard featureHeroActive else { return rows }
        return [TVHomeSection(id: MacHomeFocus.featureSectionId, title: "", items: [])] + rows
    }

    /// The sections Grid View draws as poster grids rather than rows: every
    /// catalog, but not Continue Watching, Upcoming, or collection folders.
    private var macGridSectionIds: Set<String> {
        guard homeLayout == "Grid View" else { return [] }
        return Set(macNavigableSections.filter {
            $0.id != MacHomeFocus.gridHeroSectionId
                && $0.id != TVHomeSection.continueWatchingId
                && $0.id != TVHomeSection.upcomingId
                && $0.collectionFolders.isEmpty
        }.map(\.id))
    }

    /// Scrolled well past the carousel: focus goes to the first row, as Down
    /// would take it, but without Down's scroll, since the viewer is scrolling.
    private func macLeaveFeatureOnScrollIfNeeded(offset: CGFloat) {
        // Only the viewer's own scrolling: the launch viewport and Snapping
        // moved the rows too, and handing focus over then hid the carousel
        // the moment Home opened.
        guard macUserScrolling, isActive, !isFullScreenOverlayPresented else { return }
        // Back at the top from the first row: the carousel again.
        if offset <= 4, featureHeroActive,
           let section = macFocusedCardID.flatMap(MacHomeFocus.sectionId(of:)),
           section == macNavigableSections.dropFirst().first?.id {
            MacDiagnostics.log("homeFocus.scrollBackToFeature")
            macFocusedCardID = MacHomeFocus.featureCardKey
            return
        }
        guard macFocusedCardID == MacHomeFocus.featureCardKey,
              offset - macFeatureScrollBaseline > 60,
              let next = MacHomeFocus.nextCardKey(
                from: MacHomeFocus.featureCardKey,
                direction: .down,
                sections: macNavigableSections,
                lastCardBySection: macLastCardBySection,
                gridSectionIds: macGridSectionIds
              ) else { return }
        MacDiagnostics.log("homeFocus.scrollPastFeature offset=\(Int(offset)) to=\(next)")
        macFocusedCardID = next
        if let section = MacHomeFocus.sectionId(of: next) {
            macLastCardBySection[section] = next
        }
    }

    private func handleMacHomeMove(_ direction: MoveCommandDirection, scrollProxy: ScrollViewProxy?) {
        // Home stays mounted behind Details and the player, and kept handling
        // arrows there — so those screens received nothing while focus moved
        // invisibly down here.
        guard isActive, !isFullScreenOverlayPresented else { return }
        let menu = MacMenuState.shared
        if menu.handleMove(direction) { return }

        let current = macFocusedCardID
        if current == MacHomeFocus.featureCardKey, direction == .left || direction == .right {
            macPageFeature(direction)
            return
        }
        if current == MacHomeFocus.gridHeroCardKey, direction == .left || direction == .right {
            macPageGridHero(direction)
            return
        }
        let gridIds = macGridSectionIds
        let next = MacHomeFocus.nextCardKey(
            from: current,
            direction: direction,
            sections: macNavigableSections,
            lastCardBySection: macLastCardBySection,
            gridSectionIds: gridIds
        )
        MacDiagnostics.log(
            "homeFocus.move dir=\(direction) from=\(current ?? "none") to=\(next ?? "none")"
        )
        MacDiagnostics.measureFrames("home.\(homeLayout == "Grid View" ? "grid" : "rows") \(direction)")
        guard let next else {
            if direction == .left { menu.open() }
            return
        }

        macFocusedCardID = next
        if let section = MacHomeFocus.sectionId(of: next) {
            macLastCardBySection[section] = next
        }

        // The rows are a LazyVStack, so a row outside the viewport is not
        // mounted. The highlight is a plain value now and lands either way, but
        // the row still has to be brought in to be seen. Scroll minimally, so
        // the hero above is not pushed off screen the way an anchored pin would.
        let toSection = MacHomeFocus.sectionId(of: next)
        if homeLayout == "Grid View" {
            // A grid is taller than one step of scrolling, so it follows the
            // card rather than the section: each line of posters is brought to
            // the middle as the caret reaches it. Rows and the hero still pin
            // their top, as they do outside the grid.
            guard direction == .up || direction == .down else { return }
            withAnimation(TVHomeLayout.verticalScrollAnimation) {
                if let toSection, gridIds.contains(toSection) {
                    scrollProxy?.scrollTo(next, anchor: .center)
                } else if toSection == MacHomeFocus.gridHeroSectionId {
                    scrollProxy?.scrollTo(MacHomeFocus.gridHeroSectionId, anchor: .top)
                } else if let toSection {
                    scrollProxy?.scrollTo(toSection, anchor: Self.gridRowAnchor)
                }
            }
            return
        }
        if let toSection,
           toSection != MacHomeFocus.featureSectionId,
           toSection != MacHomeFocus.sectionId(of: current) {
            // The one scroll a row change gets, so it reads as a single glide
            // rather than a jump corrected by a slide.
            withAnimation(TVHomeLayout.verticalScrollAnimation) {
                scrollProxy?.scrollTo(toSection, anchor: .top)
            }
        }
    }

    /// Pages Grid View's hero slideshow, the same way as the carousel: Right
    /// carries on from the last slide to the first, and Left at the first
    /// opens the menu.
    private func macPageGridHero(_ direction: MoveCommandDirection) {
        let count = gridHeroItems.count
        let slide = min(max(gridHeroIndex, 0), max(count - 1, 0))
        if direction == .right, count > 1 {
            withAnimation(HeroPageEdge.animation) { gridHeroIndex = (slide + 1) % count }
        } else if direction == .left, slide > 0 {
            withAnimation(HeroPageEdge.animation) { gridHeroIndex = slide - 1 }
        } else if direction == .left {
            MacMenuState.shared.open()
        }
    }

    /// Pages the carousel, which is what Left/Right mean while it holds the
    /// highlight. Right wraps, matching the auto-advance; Left at the first
    /// slide is the way out to the menu, as it is at the start of any row.
    /// A swipe over a hero carousel pages it, stopping at either end: unlike
    /// the arrow keys it never wraps round or opens the menu.
    /// A swipe pages round the carousel without end, as the iPhone's does:
    /// past the last slide is the first, before the first the last.
    private func macSwipeSlides(_ index: inout Int, count: Int, by delta: Int) {
        guard count > 1 else { return }
        let next = ((index + delta) % count + count) % count
        guard next != index else { return }
        withAnimation(HeroPageEdge.animation) { index = next }
    }

    private func macPageFeature(_ direction: MoveCommandDirection) {
        let count = featureSlides.count
        let slide = min(max(featureIndex, 0), max(count - 1, 0))
        MacDiagnostics.log("homeFocus.feature dir=\(direction) slide=\(slide) of=\(count)")
        guard count > 1 else {
            if direction == .left { MacMenuState.shared.open() }
            return
        }
        if direction == .right {
            withAnimation(HeroPageEdge.animation) { featureIndex = (slide + 1) % count }
        } else if slide > 0 {
            withAnimation(HeroPageEdge.animation) { featureIndex = slide - 1 }
        } else {
            MacMenuState.shared.open()
        }
    }
    #endif

    private func homeOrderedSections(_ sections: [TVHomeSection]) -> [TVHomeSection] {
        let ordered = TVHomeCatalogOrder.homeOrder(sections)
        // Home renders these in a ForEach keyed by section id, and `.id(section.id)`
        // is also the scroll target. A repeated id therefore collapses to a single
        // view: the extra entry occupies a row index with nothing focusable in it,
        // so a D-pad press aimed at that index is silently swallowed and vertical
        // navigation stalls. Keep the first occurrence of each id.
        var seenIds: Set<String> = []
        let deduped = ordered.filter { seenIds.insert($0.id).inserted }
        if deduped.count != ordered.count {
            let dropped = ordered.count - deduped.count
            TVHomeDebugTrace.log(
                "home.sections.dedupe dropped=\(dropped) total=\(ordered.count)"
            )
        }
        return deduped
    }

    @MainActor
    private func publishHomeSections(
        catalogSections: [TVHomeSection],
        collectionSections: [TVHomeSection],
        resetFocusIfEmpty: Bool
    ) {
        let pinned = collectionSections.filter(\.isPinnedCollection)
        let unpinned = collectionSections.filter { !$0.isPinnedCollection }
        let composed = homeOrderedSections(pinned + catalogSections + unpinned)

        // Rows this load still owes, drawn as skeletons in their saved position.
        let published = Set(composed.map(\.id))
        let skeletons = homeLoadingPlaceholders.filter { !published.contains($0.id) }
        guard !composed.isEmpty || !skeletons.isEmpty else {
            store.sections = []
            store.hero = nil
            return
        }
        let visible = skeletons.isEmpty
            ? composed
            : homeOrderedSections(composed + skeletons)

        // "Empty" means nothing real was on screen yet — skeletons must not
        // count, or the focus seeding below would be skipped once the first
        // genuine row lands.
        let wasEmpty = store.sections.allSatisfy(\.isLoadingPlaceholder)
        // The snapshot is what the next launch seeds skeletons *from*, so only
        // rows that actually resolved belong in it.
        TVHomeCatalogOrder.writeSnapshot(composed)
        store.sections = visible
        store.hero = composed.lazy.compactMap { $0.items.first }.first

        guard wasEmpty && resetFocusIfEmpty else { return }
        store.lastFocusedCardID = nil
        focusedMeta = store.hero
        focusedSectionId = nil
        focusedCollectionFolder = nil
        focusWork.pendingFocusedMeta = focusedMeta
        // Keep folder-hero state clear until a folder card is focused.
        landscapeFocusedId = nil
        focusWork.pendingLandscapeFocusedId = nil
        didRequestInitialCardFocus = false
        didPrepareInitialFocusViewport = false
        pendingInitialFocusCardKey = nil
        shouldRestoreHomeFocus = false
        retainedFocusBindingCardID = nil
    }

    /// Skeleton rows for catalogs this load has not returned yet, taken from the
    /// last Home's snapshot so each one lands in its saved position.
    ///
    /// Hidden rows survive in that snapshot on purpose — Settings needs them to
    /// offer them back — so they are filtered out here; a row the user removed
    /// must not reappear as a spinner. Collection rows are excluded too: they
    /// come from the local store and are already on screen before the first
    /// catalog request goes out.
    private func homeSkeletonSections(excluding published: Set<String>) -> [TVHomeSection] {
        let hiddenCatalogs = TVHomeCatalogOrder.disabledCatalogKeys()
        let hiddenCollections = TVHomeCatalogOrder.disabledCollectionIds()

        return TVHomeCatalogOrder.snapshotRows().compactMap { row in
            guard !published.contains(row.id),
                  !row.id.hasPrefix(TVHomeSection.collectionIdPrefix),
                  row.id != TVHomeSection.continueWatchingId,
                  row.id != TVHomeSection.upcomingId,
                  !hiddenCollections.contains(row.id),
                  isHomeCatalogSnapshotRowFromEnabledSource(row) else {
                return nil
            }
            if let settingsKey = row.settingsKey, hiddenCatalogs.contains(settingsKey) {
                return nil
            }
            return TVHomeSection(
                id: row.id,
                title: row.title,
                items: [],
                addonName: row.addonName,
                isLoadingPlaceholder: true
            )
        }
    }

    /// A disabled provider must not leave its previous rows or loading
    /// placeholders visible while the replacement Home tree is being built.
    /// Built-in rows have no `addonId`, but their persisted settings key still
    /// carries Cinemeta's manifest id.
    private func isHomeCatalogSectionFromEnabledSource(_ section: TVHomeSection) -> Bool {
        guard section.contentType != nil, section.catalogId != nil else { return true }
        guard section.addonId == nil else { return true }
        return CinemetaCatalogRepository.isCinemetaEnabled
    }

    private func isHomeCatalogSnapshotRowFromEnabledSource(
        _ row: TVHomeCatalogOrder.SnapshotRow
    ) -> Bool {
        guard !CinemetaCatalogRepository.isCinemetaEnabled else { return true }
        return !(row.settingsKey?.hasPrefix("\(CinemetaCatalogRepository.cinemetaAddonId)_") ?? false)
    }

    /// Drops every skeleton, from the pending list and from what is on screen.
    /// A row that failed has to stop spinning, not spin until the next load.
    private func clearHomeLoadingPlaceholders() {
        homeLoadingPlaceholders = []
        guard store.sections.contains(where: \.isLoadingPlaceholder) else { return }
        store.sections = store.sections.filter { !$0.isLoadingPlaceholder }
    }

    /// Builds one Home row per synced collection with emoji/folder cards.
    /// Uses the same vertical paging / spacing rhythm as catalog rows
    /// (`TVHomeLayout`, measured heights, neighbor materialization) so the
    /// next section (e.g. Popular) peeks under a focused collection the same
    /// way catalog rows do — without flattening folders into title posters.
    private func loadCollectionSections() async -> [TVHomeSection] {
        TVHomeSection.collectionRows()
    }

    /// Re-resolves collection rows in place after a sync pull / local edit
    /// lands while Home is already loaded, without disturbing catalog rows.
    private func refreshCollectionSections(for identity: TVHomeContentIdentity) async {
        guard identity.profileId != "none" && !identity.profileId.isEmpty else { return }
        // The revision is retained even if it changes during the initial catalog
        // request. Wait for that identity to finish, then apply the latest store
        // snapshot instead of dropping an early collection update.
        while store.isLoading(for: identity) {
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return
            }
        }
        guard store.isLoaded(for: identity) else { return }
        let fresh = await loadCollectionSections()
        guard store.isLoaded(for: identity) else { return }
        let catalogRows = store.sections.filter { !$0.isCollectionRow }
        let pinned = fresh.filter(\.isPinnedCollection)
        let unpinned = fresh.filter { !$0.isPinnedCollection }
        let merged = homeOrderedSections(pinned + catalogRows + unpinned)
        TVHomeCatalogOrder.writeSnapshot(merged)
        // Compare ids *and* folder tile shapes / titles so edits like switching
        // Poster ↔ Landscape actually re-render Home (id-only checks skip them).
        let currentSignature = collectionSectionsSignature(store.sections)
        let nextSignature = collectionSectionsSignature(merged)
        if currentSignature != nextSignature {
            store.sections = merged
        }
    }

    private func collectionSectionsSignature(_ sections: [TVHomeSection]) -> String {
        sections.map { section in
            let folders = section.collectionFolders
                .map {
                    "\($0.id):\($0.tileShape.rawValue):\($0.title):\($0.focusGifEnabled):\($0.focusGifUrl ?? ""):\($0.heroBackdropUrl ?? ""):\($0.titleLogoUrl ?? ""):\($0.viewMode.rawValue):\($0.showAllTab)"
                }
                .joined(separator: ",")
            return "\(section.id)|\(section.title)|\(section.isPinnedCollection)|\(folders)"
        }.joined(separator: ";")
    }

    /// Idle delay before hero text + full-screen backdrop swap. Short enough to
    /// feel responsive when parked, long enough that continuous left/right/up/down
    /// focus does not kick off decode/crossfade every step.
    private var heroSettleNanoseconds: UInt64 {
        fastNavigation ? 120_000_000 : 300_000_000
    }

    /// Catalog title focus: card strip + row offset are immediate; hero/backdrop
    /// publish only after the settle delay (and cancel if focus moves again).
    private func settleCatalogFocus(on meta: NuvioMeta, in sectionId: String) {
        #if os(macOS)
        MacDiagnostics.log("hero.settleRequested meta=" + meta.id + " section=" + sectionId)
        #endif
        focusWork.pendingFocusedMeta = meta
        focusWork.pendingFocusedFolder = nil
        focusWork.pendingSectionId = sectionId
        scheduleHeroSettle()
    }

    /// Collection folder focus: same freeze as catalog — keep previous hero art
    /// until the user rests on a folder card.
    private func settleFolderFocus(_ folder: TVCollectionFolderItem, in sectionId: String) {
        focusWork.pendingFocusedMeta = nil
        focusWork.pendingFocusedFolder = folder
        focusWork.pendingSectionId = sectionId
        scheduleHeroSettle()
    }

    private func scheduleHeroSettle() {
        focusWork.focusSettleTask?.cancel()
        // Grid View draws its own hero and no backdrop, so publishing one
        // only redrew the whole grid a moment after each move. The rows reach
        // this through their own focus callbacks, not just the macOS caret,
        // which is why gating the caret's path alone left the stutter in.
        guard homeLayout != "Grid View" else { return }

        let targetMetaId = focusWork.pendingFocusedMeta?.id
        let targetFolderId = focusWork.pendingFocusedFolder?.id
        let targetSectionId = focusWork.pendingSectionId
        let hasFolderPending = targetFolderId != nil
        let delay = heroSettleNanoseconds
        TVHomeDebugTrace.log(
            "hero.schedule section=\(targetSectionId ?? "nil") meta=\(targetMetaId ?? "nil") "
                + "folder=\(targetFolderId ?? "nil") delayMs=\(delay / 1_000_000)"
        )

        focusWork.focusSettleTask = Task { @MainActor in
            let started = TVHomeDebugTrace.now()
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }

            if hasFolderPending {
                guard let folder = focusWork.pendingFocusedFolder,
                      folder.id == targetFolderId,
                      let targetSectionId,
                      focusWork.pendingSectionId == targetSectionId else { return }
                // The section is part of the hero state: Continue Watching can
                // change the episode line and description for the same title.
                // Publish it with the settled card, not with the first focus
                // callback during a rapid move.
                focusedSectionId = targetSectionId
                // Publish folder hero only when it actually changes.
                if focusedCollectionFolder?.id != folder.id {
                    focusedCollectionFolder = folder
                }
                if focusedMeta != nil {
                    focusedMeta = nil
                }
                TVHomeDebugTrace.log(
                    "hero.publish folder=\(folder.id) elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
                return
            }

            guard let settledMeta = focusWork.pendingFocusedMeta,
                  settledMeta.id == targetMetaId,
                  let targetSectionId,
                  focusWork.pendingSectionId == targetSectionId else {
                #if os(macOS)
                let pending: String = focusWork.pendingFocusedMeta?.id ?? "none"
                let wanted: String = targetMetaId ?? "none"
                MacDiagnostics.log("hero.settleBailed pending=" + pending + " wanted=" + wanted)
                #endif
                return
            }

            // Leaving a folder hero: clear only after settle so backdrop stays frozen.
            focusedSectionId = targetSectionId
            if focusedCollectionFolder != nil {
                focusedCollectionFolder = nil
            }
            if focusedMeta?.id != settledMeta.id {
                focusedMeta = settledMeta
            }
            #if os(macOS)
            // Pulled into locals: inline, the interpolation was enough to push
            // this expression past the type-checker's budget.
            let heroBackdrop: String = settledMeta.backgroundUrl ?? "none"
            let heroPoster: String = settledMeta.posterUrl ?? "none"
            let heroNeedsEnrich: Bool = settledMeta.needsHeroMetadataEnrichment
            MacDiagnostics.log(
                "hero.publish meta=" + settledMeta.id
                    + " backdrop=" + heroBackdrop
                    + " poster=" + heroPoster
                    + " needsEnrich=" + String(heroNeedsEnrich)
            )
            #endif

            TVHomeDebugTrace.log(
                "hero.publish section=\(targetSectionId) meta=\(settledMeta.id) "
                    + "enrich=\(settledMeta.needsHeroMetadataEnrichment) "
                    + "elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )

            // Third-party catalog responses are often intentionally compact
            // and omit runtime/status and shelf artwork. Once focus settles,
            // ask for the full metadata record and fill the missing fields.
            guard settledMeta.needsHeroMetadataEnrichment else { return }
            await enrichSettledCatalogMeta(settledMeta, in: targetSectionId)
        }
    }

    /// Fetches (or reuses the cached) full `/meta` record for a catalog card
    /// focus has rested on and merges the missing fields into it. Debounced by
    /// `scheduleHeroSettle`, so rapid navigation never generates a request per
    /// card passed over. The merged record replaces `focusedMeta` (hero), the
    /// pending focus target, and the exact item inside
    /// `store.sections[sectionId].items` — the latter being what `PosterCard`
    /// renders, so the landscape overlay gains the title logo/backdrop.
    /// Fetches Cinemeta artwork for a row's cards up front, rather than waiting
    /// for each to be focused.
    ///
    /// Catalogs that ship posters but no backdrop (Rotten Tomatoes, the
    /// streaming-service catalogs) otherwise gain their backdrop only as the
    /// viewer lands on each card, so the row expands on focus for some cards
    /// and not others — visibly inconsistent. Pre-fetching makes the row behave
    /// uniformly, and warms the poster cache at the same time.
    @MainActor
    private func prefetchSectionArtwork(sectionId: String) async {
        guard focusWork.artworkPrefetchedSectionIds.insert(sectionId).inserted else { return }
        guard let sectionIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }

        // Only the front of the row: enough to cover what the viewer can reach
        // before the per-card enrichment catches up, without fetching metadata
        // for a 50-item catalog nobody scrolled through.
        let candidates = store.sections[sectionIndex].items.prefix(14).filter { item in
            let hasBackdrop = !(item.backgroundUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
            let hasImdb = !(item.imdbId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
            return !hasBackdrop && hasImdb
        }
        guard !candidates.isEmpty else { return }

        var fetched: [String: NuvioMeta] = [:]
        await withTaskGroup(of: (String, NuvioMeta?).self) { group in
            var running = 0
            var iterator = candidates.makeIterator()

            func addNext() {
                guard let item = iterator.next() else { return }
                let key = "\(item.type.lowercased())\u{1f}\(item.id)"
                if let cached = focusWork.enrichedHeroMetadata[key] {
                    fetched[item.id] = cached
                    addNext()
                    return
                }
                running += 1
                group.addTask { [repository] in
                    let meta = try? await repository.getMetadata(id: item.id, type: item.type)
                    return (item.id, meta)
                }
            }

            // Four at a time: enough to fill a row quickly without a burst of
            // requests competing with whatever the viewer is actually doing.
            for _ in 0..<min(4, candidates.count) { addNext() }

            for await (id, meta) in group {
                running -= 1
                if let meta { fetched[id] = meta }
                addNext()
            }
            _ = running
        }

        guard !fetched.isEmpty,
              let liveIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }

        // One pass over the row, so the whole batch costs a single re-render
        // rather than one per card.
        var items = store.sections[liveIndex].items
        var changed = false
        for (offset, item) in items.enumerated() {
            guard let full = fetched[item.id] else { continue }
            focusWork.enrichedHeroMetadata["\(item.type.lowercased())\u{1f}\(item.id)"] = full
            let merged = item.fillingMissingHeroMetadata(from: full)
            if merged != item {
                items[offset] = merged
                changed = true
            }
        }
        if changed {
            store.sections[liveIndex].items = items
        }
    }

    @MainActor
    private func enrichSettledCatalogMeta(_ settledMeta: NuvioMeta, in sectionId: String) async {
        let enrichmentKey = "\(settledMeta.type.lowercased())\u{1f}\(settledMeta.id)"

        // The *fetch* happens once per card; re-applying a cached result is
        // always allowed.
        //
        // Enrichment writes the merged record back into the section item that
        // `PosterCard` renders, which re-renders the row and re-fires `onFocus`.
        // When the merge cannot satisfy `needsHeroMetadataEnrichment` — routine
        // for live sport and TV, whose `/meta` carries no runtime or status —
        // that scheduled another enrich, giving a ~300ms
        // publish → render → focus → publish loop.
        //
        // Blocking the whole function on a second visit fixed that loop but
        // broke artwork: when the store re-publishes a row it reverts the item
        // to the catalog's own record, and the enrichment could never be
        // re-applied, so a card that had loaded a good backdrop dropped back to
        // the low-quality one for good. Re-applying is cheap and idempotent —
        // the equality check below means an unchanged value writes nothing, so
        // it cannot restart the loop.
        let fullMeta: NuvioMeta
        if let cached = focusWork.enrichedHeroMetadata[enrichmentKey] {
            fullMeta = cached
        } else {
            guard focusWork.attemptedHeroEnrichmentKeys.insert(enrichmentKey).inserted else {
                // Fetched before and it failed; do not hammer it on every pass.
                return
            }
            guard let fetched = try? await repository.getMetadata(
                id: settledMeta.id,
                type: settledMeta.type
            ) else {
                return
            }
            // Cache even when focus has already moved on, so the next visit to
            // this card reuses the fetch instead of repeating it.
            focusWork.enrichedHeroMetadata[enrichmentKey] = fetched
            fullMeta = fetched
        }

        let merged = settledMeta.fillingMissingHeroMetadata(from: fullMeta)
        // Publish only while this card is still the settled focus target: a
        // stale record must never overwrite the hero mid-navigation.
        guard !Task.isCancelled,
              focusWork.pendingFocusedMeta?.id == settledMeta.id,
              focusWork.pendingSectionId == sectionId,
              focusWork.pendingFocusedFolder == nil else {
            return
        }
        focusedMeta = merged
        focusWork.pendingFocusedMeta = merged
        guard let sectionIndex = store.sections.firstIndex(where: { $0.id == sectionId }),
              let itemIndex = store.sections[sectionIndex].items.firstIndex(where: { $0.id == settledMeta.id }) else {
            return
        }
        if store.sections[sectionIndex].items[itemIndex] != merged {
            store.sections[sectionIndex].items[itemIndex] = merged
        }
    }

    @MainActor
    private func loadMoreSectionIfNeeded(sectionId: String, currentItem: NuvioMeta) {
        // The resume row is built locally from the ledger rather than fetched
        // from an add-on catalog, so it pages through its own path.
        if sectionId == TVHomeSection.continueWatchingId {
            loadMoreContinueWatchingIfNeeded(currentItem: currentItem)
            return
        }
        if sectionId == TVHomeSection.upcomingId {
            return
        }
        guard let sectionIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
        let section = store.sections[sectionIndex]
        guard section.hasMore,
              !section.isLoadingMore,
              let contentType = section.contentType,
              let catalogId = section.catalogId,
              let itemIndex = section.items.firstIndex(where: { $0.id == currentItem.id }),
              itemIndex >= max(section.items.count - TVHomeRowPrefetchThreshold, 0) else {
            return
        }

        let requestedSkip = section.nextSkip ?? section.items.count

        // Some add-ons return hundreds of items in their first response. Home
        // mounts them in small batches to keep the horizontal row responsive;
        // reveal those before making another network request. These records
        // skipped the TMDB enrichment the first 18 items went through, so pass
        // the batch through the same preparation so post-18 cards show the
        // same shelf artwork (logo/backdrop) as the head of the row.
        if !section.pendingItems.isEmpty {
            let batchCount = min(50, section.pendingItems.count)
            let batch = Array(section.pendingItems.prefix(batchCount))
            store.sections[sectionIndex].pendingItems.removeFirst(batchCount)
            let existingIds = Set(store.sections[sectionIndex].items.map(\.id))
            store.sections[sectionIndex].items.append(contentsOf: batch.filter { !existingIds.contains($0.id) })
            store.sections[sectionIndex].hasMore =
                !store.sections[sectionIndex].pendingItems.isEmpty
                || (store.sections[sectionIndex].contentType != nil && store.sections[sectionIndex].catalogId != nil)
            store.sections[sectionIndex].isLoadingMore = true
            Task { @MainActor in
                defer {
                    if let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) {
                        store.sections[latestIndex].isLoadingMore = false
                    }
                }
                let enrichedBatch = await TmdbDetailsService.localizedMetadata(for: batch)
                guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else {
                    return
                }
                let enrichedById = Dictionary(uniqueKeysWithValues: enrichedBatch.map { ($0.id, $0) })
                store.sections[latestIndex].items = store.sections[latestIndex].items.map { item in
                    enrichedById[item.id] ?? item
                }
            }
            return
        }

        store.sections[sectionIndex].isLoadingMore = true

        Task { @MainActor in
            do {
                let page = try await repository.browseCatalog(
                    addonId: section.addonId,
                    contentType: contentType,
                    catalogId: catalogId,
                    skip: requestedSkip,
                    genre: section.catalogGenre
                )

                guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
                let existingIds = Set(store.sections[latestIndex].items.map(\.id))
                let newItems = page.items.filter { !existingIds.contains($0.id) }

                store.sections[latestIndex].items.append(contentsOf: newItems)
                store.sections[latestIndex].nextSkip = page.nextSkip ?? (requestedSkip + page.items.count)
                store.sections[latestIndex].hasMore = page.hasMore && !newItems.isEmpty
                store.sections[latestIndex].isLoadingMore = false
            } catch {
                guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
                store.sections[latestIndex].isLoadingMore = false
            }
        }
    }

    private func scheduleLandscapeFocus(cardKey: String) {
        // Grid cards never expand to landscape.
        guard homeLayout != "Grid View" else { return }
        // TVHomeDebugTrace is compiled out (`enabled = false`) and prints to
        // stdout even when it is not, so it says nothing about this path. This
        // goes to the app log, where it can actually be read.
        #if os(macOS)
        MacDiagnostics.log(
            "backdrop.schedule card=\(cardKey) enabled=\(focusedPosterBackdropEnabled) "
                + "suppressed=\(suppressReturnFocusAnimations) delay=\(focusedPosterBackdropDelay)"
        )
        #endif
        guard !suppressReturnFocusAnimations, focusedPosterBackdropEnabled else {
            focusWork.pendingLandscapeFocusedId = nil
            landscapeFocusedId = nil
            focusWork.landscapeFocusTask?.cancel()
            return
        }

        if focusWork.pendingLandscapeFocusedId == cardKey && landscapeFocusedId == nil { return }
        if landscapeFocusedId == cardKey { return }

        focusWork.pendingLandscapeFocusedId = cardKey
        if landscapeFocusedId != nil {
            landscapeFocusedId = nil
        }
        focusWork.landscapeFocusTask?.cancel()

        let targetKey = cardKey
        let delaySeconds = max(0, focusedPosterBackdropDelay)
        TVHomeDebugTrace.log(
            "backdrop.schedule card=\(cardKey) delayMs=\(delaySeconds * 1_000)"
        )
        focusWork.landscapeFocusTask = Task { @MainActor in
            let started = TVHomeDebugTrace.now()
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            guard !Task.isCancelled,
                  focusWork.pendingLandscapeFocusedId == targetKey else {
                return
            }

            landscapeFocusedId = targetKey
            #if os(macOS)
            MacDiagnostics.log("backdrop.publish card=\(targetKey)")
            #endif
            TVHomeDebugTrace.log(
                "backdrop.publish card=\(targetKey) elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
        }
    }

    private func armReturnFocusAnimationSuppression() {
        returnFocusAnimationGeneration &+= 1
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            suppressReturnFocusAnimations = true
            landscapeFocusedId = nil
        }
        focusWork.pendingLandscapeFocusedId = nil
        focusWork.landscapeFocusTask?.cancel()
    }

    private func releaseReturnFocusAnimationSuppression() {
        guard suppressReturnFocusAnimations else { return }
        let generation = returnFocusAnimationGeneration

        // Let the restored card and row settle for a couple of frames while
        // animations are disabled, then restore normal navigation motion.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard isActive, returnFocusAnimationGeneration == generation else { return }
            suppressReturnFocusAnimations = false

            // Switching tabs leaves `focusedCardID` intact, so coming back
            // from Settings does not emit PosterCard's normal onFocus callback.
            // Restart the landscape settle timer for that retained card once
            // the no-animation restoration window has finished.
            if let focusedCardID {
                scheduleLandscapeFocus(cardKey: focusedCardID)
            }
        }
    }

    private func clearLandscapeFocus(cardKey: String) {
        if focusWork.pendingLandscapeFocusedId == cardKey {
            focusWork.pendingLandscapeFocusedId = nil
            focusWork.landscapeFocusTask?.cancel()
        }

        if !focusWork.defersOverlayPreparation, landscapeFocusedId == cardKey {
            landscapeFocusedId = nil
        }
    }

    /// Publishes Continue Watching and its derived lookup data together. The
    /// row is updated from notifications and source refreshes, while Home can
    /// re-evaluate its body dozens of times during focus movement; keeping the
    /// metadata array and progress index out of those body computations is the
    /// important part of this helper.
    private func setContinueWatching(_ rawItems: [ContinueWatchingItem]) {
        rawContinueWatchingItems = rawItems
        // Next episodes without a real source yet are held back; fixtures and
        // recommendations join. See `ContinueWatchingExtras`.
        let composed = ContinueWatchingExtras.shared.compose(rawItems)
        let (items, upcoming): ([ContinueWatchingItem], [ContinueWatchingItem]) = {
            if continueWatchingSort == "Separate Upcoming Row" {
                let released = ContinueWatchingSortPolicy.sorted(composed, preference: continueWatchingSort)
                let unreleased = ContinueWatchingSortPolicy.upcomingItems(composed)
                return (released, unreleased)
            } else {
                return (ContinueWatchingSortPolicy.sorted(composed, preference: continueWatchingSort), [])
            }
        }()

        TVHomeDebugTrace.log(
            "cw.set incoming=\(rawItems.count) showing=\(items.count) upcoming=\(upcoming.count) "
                + "upNext=\(rawItems.filter(\.isUpNextEntry).count)"
        )
        let all = items + upcoming
        var byMetaId = Dictionary<String, ContinueWatchingItem>(
            minimumCapacity: all.count
        )
        var indexByMetaId = Dictionary<String, Int>(minimumCapacity: items.count)
        for (index, item) in items.enumerated() {
            if let existing = byMetaId[item.meta.id], existing.lastWatchedAt >= item.lastWatchedAt {
                continue
            }
            byMetaId[item.meta.id] = item
            indexByMetaId[item.meta.id] = index
        }
        for item in upcoming {
            if byMetaId[item.meta.id] == nil {
                byMetaId[item.meta.id] = item
            }
        }

        continueWatching = items
        // The Apple TV's Top Shelf, and the Mac's Continue Watching widget.
        ContinueWatchingStore.publishHomeRowToTopShelf(items.filter { $0.cardKind == nil })
        #if os(macOS)
        WidgetTheme.publishFromSettings()
        #endif
        // The full series episode guide remains on the source item for resume,
        // episode lookup, and playback. The row cards only need presentation
        // metadata; keeping hundreds of `videos` entries in every SwiftUI card
        // value makes repeated focus/layout passes carry unnecessary payload.
        // The NSFW toggle ends the row while it holds 18+ titles, shown or not.
        continueWatchingMetas = items.map { $0.meta.persistenceSnapshot }
            + (NSFWVisibility.shared.continueWatchingAdultCount > 0 ? [NSFWVisibility.shared.toggleCardMeta] : [])
        upcomingItems = upcoming
        upcomingMetas = upcoming.map { $0.meta.persistenceSnapshot }
        continueWatchingByMetaId = byMetaId
        continueWatchingIndexByMetaId = indexByMetaId
        continueWatchingIDs = items.map(\.meta.id)
    }

    private func refreshContinueWatching() {
        guard !usesRemoteProgress else {
            if displayedProgressSource != selectedProgressSource {
                // The list this source gave last time, until it answers again.
                let cached = ContinueWatchingLaunchCache.load(
                    profileId: ContinueWatchingStore.activeProfileId ?? "default",
                    source: selectedProgressSource.rawValue
                )?.filter(shouldDisplayContinueWatchingItem) ?? []
                setContinueWatching(cached)
                displayedProgressSource = selectedProgressSource
                if !cached.isEmpty { store.markHeroSettled(holdsFocus: heroTakesInitialFocus) }
            }
            #if DEBUG
            logRowWindow("remote progress source (\(selectedProgressSource.rawValue))")
            #endif
            return
        }
        // The store holds the persisted first page and is authoritative — a save
        // during playback lands there immediately. Pages scrolled in beyond it
        // live only in the builder, so merge them back, letting the store win on
        // any title present in both.
        var byId: [String: ContinueWatchingItem] = [:]
        for item in ContinueWatchingBuilder.pagedItems {
            byId[item.meta.id] = item
        }
        for item in ContinueWatchingStore.items() {
            byId[item.meta.id] = item
        }
        // `recencySortDate`, not `lastWatchedAt`: this pass is what the "Default"
        // sort preference ends up being, and a new drop belongs at the top of it
        // on the day it airs rather than wherever the seeding episode's age puts
        // it. They are the same value for every other card.
        let visibleItems = byId.values
            .sorted { $0.recencySortDate > $1.recencySortDate }
            .filter(shouldDisplayContinueWatchingItem)
        setContinueWatching(visibleItems)
        displayedProgressSource = .nuvioSync
        #if DEBUG
        logRowWindow("after CW refresh (\(continueWatching.count) item(s), \(upcomingItems.count) upcoming)")
        #endif
    }

    #if DEBUG
    /// Reports which rows are focusable versus placeholders, and what the row
    /// window is centred on. Vertical navigation dying on Home means the centre
    /// disagrees with where focus actually is, and that is invisible otherwise.
    private func logRowWindow(_ reason: String) {
        let sections = visibleSections.filter(\.hasContent)
    }
    #endif

    /// Pages in more of the account's history as focus nears the end of the
    /// Continue Watching row, the same way a catalog row loads its next page.
    /// Everything is already in the local ledger, so this only costs metadata
    /// lookups for titles this device has not rendered before.
    private func loadMoreContinueWatchingIfNeeded(currentItem: NuvioMeta) {
        let continueIndex = continueWatchingIndexByMetaId[currentItem.id]
        TVHomeDebugTrace.log(
            "cw.approach id=\(currentItem.id) index=\(continueIndex.map(String.init) ?? "nil") "
                + "count=\(continueWatching.count) canMore=\(ContinueWatchingBuilder.canLoadMore) "
                + "loading=\(isLoadingMoreContinueWatching)"
        )
        guard !usesRemoteProgress,
              ContinueWatchingBuilder.canLoadMore,
              !isLoadingMoreContinueWatching,
              let index = continueIndex,
              index >= max(continueWatching.count - TVHomeRowPrefetchThreshold, 0) else {
            return
        }
        isLoadingMoreContinueWatching = true
        TVHomeDebugTrace.log("cw.approach loadNextPage start count=\(continueWatching.count)")
        Task { @MainActor in
            defer { isLoadingMoreContinueWatching = false }
            _ = await ContinueWatchingBuilder.loadNextPage()
            guard !usesRemoteProgress else { return }
            refreshContinueWatching()
            TVHomeDebugTrace.log("cw.approach loadNextPage end count=\(continueWatching.count)")
        }
    }

    private func scheduleContinueWatchingRefresh() {
        continueWatchingRefreshTask?.cancel()
        continueWatchingRefreshTask = Task {
            await refreshContinueWatchingFromSelectedSource()
        }
    }

    @MainActor
    private func refreshContinueWatchingFromSelectedSource() async {
        continueWatchingRefreshGeneration &+= 1
        let generation = continueWatchingRefreshGeneration
        // However it ends — rows, none, or a failure — the hero is now what it
        // will be. A superseded refresh leaves this to the one that replaced it.
        defer {
            if generation == continueWatchingRefreshGeneration { store.markHeroSettled(holdsFocus: heroTakesInitialFocus) }
        }
        let profileID = ContinueWatchingStore.activeProfileId
        let source = selectedProgressSource
        let isSimklRefresh = source == .simkl

        if isSimklRefresh {
            beginSimklHomeLoadingDiagnostic(generation: generation)
        } else {
            finishSimklHomeLoadingDiagnostic()
        }
        defer {
            if isSimklRefresh, generation == continueWatchingRefreshGeneration {
                finishSimklHomeLoadingDiagnostic()
            }
        }

        refreshContinueWatching()
        guard usesRemoteProgress else {
            // The ledger this just read is only as fresh as the last account
            // pull. Ask for a new one; it lands via the store's change
            // notification, which already refreshes the row.
            onRequestAccountRefresh()
            return
        }

        #if os(macOS)
        let fetchStarted = Date()
        func outcome(_ result: String) {
            MacDiagnostics.log(
                "home.cw.remote gen=" + String(generation) + " source=" + source.rawValue
                    + " ms=" + String(Int(Date().timeIntervalSince(fetchStarted) * 1000))
                    + " " + result
            )
        }
        #else
        func outcome(_ result: String) {}
        #endif
        let items = await TraktProgressService.fetchContinueWatching(
            repository: repository,
            source: source
        )
        guard !Task.isCancelled else {
            outcome("dropped=cancelled")
            return
        }
        guard generation == continueWatchingRefreshGeneration else {
            outcome("dropped=superseded current=" + String(continueWatchingRefreshGeneration))
            return
        }
        guard profileID == ContinueWatchingStore.activeProfileId else {
            outcome("dropped=profile-changed")
            return
        }
        guard source == selectedProgressSource, usesRemoteProgress else {
            outcome("dropped=source-changed")
            return
        }
        guard let items else {
            outcome("dropped=nil")
            return
        }
        outcome("shown=" + String(items.count))
        // The row shows one card per title, but a remote provider can return a
        // paused playback per episode — two rows for one series otherwise, and
        // a duplicate-key trap downstream. The provider already sorts newest
        // first, so keeping the first occurrence keeps both the order and the
        // episode the user would resume. The local path dedupes the same way.
        var seenMetaIds = Set<String>()
        let visibleItems = items.filter {
            shouldDisplayContinueWatchingItem($0)
                && seenMetaIds.insert($0.meta.id).inserted
        }
        setContinueWatching(visibleItems)
        displayedProgressSource = source
        ContinueWatchingLaunchCache.save(visibleItems, profileId: profileID ?? "default", source: source.rawValue)

        // Continue Watching is visible now. Refresh watched checkmarks afterward
        // so a full history sync never blocks the row during a source switch.
        switch source {
        case .nuvioSync:
            break
        case .trakt:
            _ = await TraktHistoryService.syncWatchedHistory()
        case .simkl:
            _ = await SimklHistoryService.syncWatchedHistory()
        }
    }

    private var selectedProgressSource: TraktWatchProgressSource {
        TraktSettingsStore.watchProgressSource
    }

    private var usesRemoteProgress: Bool {
        RemoteTrackingState.isProgressSourceAuthenticated
    }

    private func beginSimklHomeLoadingDiagnostic(generation: Int) {
        simklLoadingTimeoutTask?.cancel()
        simklLoadingStartedAt = Date()
        simklLoadingDebugInfo = nil
        simklLoadingTimeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  generation == continueWatchingRefreshGeneration,
                  selectedProgressSource == .simkl else { return }
            simklLoadingDebugInfo = makeSimklHomeLoadingDebugInfo()
        }
    }

    private func finishSimklHomeLoadingDiagnostic() {
        simklLoadingTimeoutTask?.cancel()
        simklLoadingTimeoutTask = nil
        simklLoadingStartedAt = nil
        simklLoadingDebugInfo = nil
    }

    private func makeSimklHomeLoadingDebugInfo() -> String {
        let profileStore = ProfileSettings.store(for: contentIdentity.profileId)
        let scope = contentIdentity.profileId.trimmingCharacters(in: .whitespacesAndNewlines)
        let authenticated = SimklRuntimeSession.authenticatedState(
            store: profileStore,
            profileScope: scope.isEmpty ? "default" : scope
        ) != nil
        let elapsed = simklLoadingStartedAt.map { Int(Date().timeIntervalSince($0)) } ?? 60

        return [
            "SIMKL DEBUG REPORT",
            "reason=Home Continue Watching did not finish after \(elapsed) seconds",
            "stage=Home Simkl progress refresh",
            "source=\(selectedProgressSource.rawValue)",
            "client_id_configured=\(SimklConfig.isConfigured(in: profileStore))",
            "authenticated=\(authenticated)",
            "home_catalog_loading=\(isLoading)",
            "home_sections=\(store.sections.count)",
            "profile_id=\(contentIdentity.profileId)",
            "app_version=\(SimklConfig.appVersion)",
            "os=\(ProcessInfo.processInfo.operatingSystemVersionString)",
            "next=possible Simkl/network timeout, expired credentials, or Home waiting on a provider response"
        ].joined(separator: "\n")
    }

    private func refreshWatchedTitles() {
        watchedTitleKeys = WatchedStore.visibleWholeTitleIdentityKeys()
    }

    @MainActor
    private func loadLocalTitlesSection() async {
        guard contentIdentity.profileId != "none" && !contentIdentity.profileId.isEmpty else {
            localTitlesSection = nil
            return
        }
        guard smbLocalRowEnabled else {
            localTitlesSection = nil
            return
        }
        let indexed = SMBLibraryIndex.shared.titles()
        guard !indexed.isEmpty else {
            localTitlesSection = nil
            return
        }
        var metasByContentId: [String: NuvioMeta] = [:]
        var iterator = indexed.makeIterator()
        let repository = self.repository
        await withTaskGroup(of: (String, NuvioMeta?).self) { group in
            func startNext() {
                guard let title = iterator.next() else { return }
                group.addTask { @MainActor in
                    (title.contentId, try? await repository.getMetadata(id: title.contentId, type: title.type))
                }
            }
            for _ in 0..<6 { startNext() }
            while let (contentId, meta) = await group.next() {
                if let meta { metasByContentId[contentId] = meta }
                startNext()
            }
        }
        let metas = indexed.compactMap { metasByContentId[$0.contentId] }
        localTitlesSection = metas.isEmpty ? nil : TVHomeSection(
            id: TVHomeSection.localTitlesId,
            title: L10n.string("home_local_titles", fallback: "Local titles"),
            items: metas
        )
    }

    @MainActor
    private func loadJellyfinSection() async {
        guard contentIdentity.profileId != "none" && !contentIdentity.profileId.isEmpty else {
            jellyfinSection = nil
            return
        }
        guard jellyfinLocalRowEnabled else {
            jellyfinSection = nil
            return
        }
        let metas = JellyfinLibraryIndex.shared.titles().compactMap {
            JellyfinLibraryIndex.shared.meta(forContentId: $0.contentId)
        }
        jellyfinSection = metas.isEmpty ? nil : TVHomeSection(
            id: TVHomeSection.jellyfinId,
            title: L10n.string("home_jellyfin_titles", fallback: "Jellyfin"),
            items: metas
        )
    }
}

extension TVHomeSection {
    /// The sections with any newly drawn match art swapped in, or nil when
    /// nothing changed (so an unchanged Home is not republished).
    static func withDrawnMatchArt(_ sections: [TVHomeSection]) -> [TVHomeSection]? {
        var changed = false
        var updated = sections
        for index in updated.indices {
            let items = updated[index].items.map(FixtureArtwork.decorated)
            if items.map(\.posterUrl) != updated[index].items.map(\.posterUrl) {
                updated[index].items = items
                changed = true
            }
        }
        return changed ? updated : nil
    }
}

struct TVHomeSection: Identifiable {
    static let continueWatchingId = "continue_watching"
    static let upcomingId = "upcoming"
    static let localTitlesId = "local_titles"
    static let jellyfinId = "jellyfin_titles"
    /// Id prefix for rows built from account-synced collections.
    static let collectionIdPrefix = "collection_"

    let id: String
    let title: String
    var items: [NuvioMeta]
    var contentType: String? = nil
    var catalogId: String? = nil
    var addonId: String? = nil
    /// Display name of the add-on this row came from, for the Settings list.
    var addonName: String? = nil
    var catalogGenre: String? = nil
    /// Items already returned by the first add-on response but not mounted yet.
    var pendingItems: [NuvioMeta] = []
    var nextSkip: Int? = nil
    var hasMore: Bool = false
    var isLoadingMore: Bool = false
    /// A row the last Home had, whose catalog request has not answered yet. It
    /// holds the row's place with spinner cards instead of letting the row pop
    /// in underneath the user later. Mirrors the Android app, which seeds the
    /// same skeleton from placeholder items (it shimmers where this spins).
    var isLoadingPlaceholder: Bool = false
    /// Pinned collections render above the standard catalog rows.
    var isPinnedCollection: Bool = false
    /// Folder cards for a collection row (emoji / cover tiles). When non-empty,
    /// Home renders `TVCollectionFolderRow` with the same paging rhythm as
    /// catalog rows; catalogs stay grouped inside folders.
    var collectionFolders: [TVCollectionFolderItem] = []

    var isCollectionRow: Bool { id.hasPrefix(Self.collectionIdPrefix) }
    /// Skeletons count as content so every consumer — row rendering, the
    /// materialization window, paging offsets — sees one list with one set of
    /// indices. The few places that need a *real* row (hero, initial focus)
    /// filter on `isLoadingPlaceholder` instead.
    var hasContent: Bool { !items.isEmpty || !collectionFolders.isEmpty || isLoadingPlaceholder }

    /// The key this row is hidden/shown by, in the account's format. Collections
    /// use `collection_<id>`; catalogs use `<addonId>_<type>_<catalogId>`, with
    /// the built-in rows attributed to Cinemeta since they have no manifest of
    /// their own. Nil for rows that are not a catalog at all (Continue
    /// Watching), which therefore cannot be toggled.
    var catalogSettingsKey: String? {
        if isCollectionRow { return id }
        guard let contentType, let catalogId else { return nil }
        return TVHomeCatalogOrder.catalogSettingsKey(
            addonId: addonId ?? CinemetaCatalogRepository.cinemetaAddonId,
            contentType: contentType,
            catalogId: catalogId
        )
    }
}

/// User-controlled ordering of Home rows (Settings → Layout → Home Catalogs).
/// The saved order lives in the active profile's settings; Home records a
/// titles snapshot on every load so the Settings list can render row names
/// without refetching catalogs.
enum TVHomeCatalogOrder {
    static let changedNotification = Notification.Name("nuvio.tv.homeCatalogOrder.changed")
    static let snapshotChangedNotification = Notification.Name("nuvio.tv.homeCatalogSnapshot.changed")

    static func catalogDisplayTitle(_ name: String, contentType: String, showType: Bool) -> String {
        guard showType else { return name }
        let normalized = contentType.lowercased().replacingOccurrences(of: "_", with: "-")
        let suffix: String
        switch normalized {
        case "movie": suffix = "Movies"
        case "series", "show", "tvshow", "tv-show", "tv": suffix = "Series"
        case "anime": suffix = "Anime"
        case "channel", "live", "livetv", "live-tv", "iptv", "radio": suffix = "Channels"
        default: suffix = contentType.prefix(1).uppercased() + contentType.dropFirst()
        }
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.hasSuffix(suffix.lowercased()),
              !(suffix == "Series" && (lower.hasSuffix("tv shows") || lower.hasSuffix("tv show") || lower.hasSuffix("shows") || lower.hasSuffix("series"))) else { return name }
        return "\(name) - \(suffix)"
    }

    static func savedOrder() -> [String] {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return normalizedOrder(keys)
    }

    static func save(_ keys: [String]) {
        let keys = normalizedOrder(keys)
        guard let data = try? JSONEncoder().encode(keys) else { return }
        ProfileSettings.current.set(data, forKey: SettingsKey.homeCatalogOrder)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Home sections use `addon_<catalog-key>` ids while the account layout
    /// uses the catalog key without that UI prefix. Store the canonical form
    /// locally too, so a locally saved reorder survives the next catalog load.
    private static func normalizedOrder(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.compactMap { rawKey in
            let key = sectionOrderKey(rawKey)
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            return key
        }
    }

    private static func sectionOrderKey(_ id: String) -> String {
        if id.hasPrefix("addon_") {
            return String(id.dropFirst("addon_".count))
        }
        return id
    }

    /// Account catalog keys (`<addonId>_<type>_<catalogId>`) the user has hidden
    /// from Home on another device, pulled from the account. The repository
    /// consults this to drop hidden catalog rows before building Home.
    ///
    /// Removed rows are included: a removed row is hidden everywhere a disabled
    /// one is — Home, its loading placeholders, and the account — and differs
    /// only in leaving the Settings list.
    static func disabledCatalogKeys() -> Set<String> {
        storedDisabledCatalogKeys().union(
            removedKeys().filter { !$0.hasPrefix(TVHomeSection.collectionIdPrefix) }
        )
    }

    private static func storedDisabledCatalogKeys() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabled),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    // MARK: Removed rows

    /// Settings keys of rows removed from Home.
    static func removedKeys() -> Set<String> {
        migrateDisabledToRemovedIfNeeded()
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogRemoved),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    static func isRowRemoved(_ row: SnapshotRow) -> Bool {
        guard let key = row.settingsKey else { return false }
        return removedKeys().contains(key)
    }

    /// Takes a row off Home and out of the Settings list, or puts it back.
    /// Adding a row back also shows it: it returns to Home, not to the list as
    /// a disabled row.
    static func setRowRemoved(_ row: SnapshotRow, isRemoved: Bool) {
        guard let key = row.settingsKey else { return }
        var keys = removedKeys()
        if isRemoved { keys.insert(key) } else { keys.remove(key) }
        persist(keys, forKey: SettingsKey.homeCatalogRemoved)
        if isRemoved {
            // Recorded as disabled as well, so the account — which knows
            // nothing of removal — stops showing it on other devices too.
            setRowEnabled(row, isEnabled: false)
        } else {
            setRowEnabled(row, isEnabled: true)
        }
    }

    // MARK: New catalogs

    private static let holdBackLock = NSLock()

    /// Holds back catalogs an add-on has only just started offering.
    ///
    /// Home used to show every catalog it had not been told to hide, so a new
    /// one went straight onto Home. An add-on with a large, shifting catalog
    /// list kept surfacing rows the user had never seen — which read as
    /// deleted rows coming back. Any key not seen before is now recorded as
    /// removed, so it waits in Add Catalogs instead.
    ///
    /// The first call records everything already known — Home's rows and
    /// everything deleted or disabled — so nothing currently on Home moves.
    /// - Returns: the keys held back by this call.
    /// Until this time (seconds since 1970, in the profile's settings) every
    /// catalog counts as already seen: a new profile's add-ons often arrive
    /// after its Home first loads, and would otherwise all be held back.
    static let acceptNewCatalogsUntilKey = "omni.home.acceptNewCatalogsUntil"

    /// A profile's first day: nothing it is offered is held back.
    static func acceptNewCatalogs(in store: UserDefaults, for seconds: TimeInterval = 86_400) {
        store.set(Date().addingTimeInterval(seconds).timeIntervalSince1970, forKey: acceptNewCatalogsUntilKey)
    }

    /// Starts the current profile's Home rows afresh: nothing held back or
    /// removed, and its first day of catalogs accepted as they arrive.
    static func resetHeldBackCatalogs() {
        holdBackLock.lock()
        let store = ProfileSettings.current
        [SettingsKey.homeCatalogRemoved, SettingsKey.homeCatalogKnown, SettingsKey.homeCatalogRemovedMigrated]
            .forEach(store.removeObject(forKey:))
        acceptNewCatalogs(in: store)
        holdBackLock.unlock()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    @discardableResult
    static func holdBackNewCatalogs(_ keys: [String]) -> Set<String> {
        // Omni's catalogs are fixed and all on Home; nothing waits to be added.
        guard AppEdition.isOmniX else { return [] }
        // Home's load and the Settings list both call this at launch, and each
        // reads, extends and writes two lists: unserialised, one call's
        // additions were lost to the other's write.
        holdBackLock.lock()
        defer { holdBackLock.unlock() }
        let store = ProfileSettings.current
        var known: Set<String>
        if let data = store.data(forKey: SettingsKey.homeCatalogKnown),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            known = Set(stored)
        } else {
            // Everything offered now counts as seen, not only Home's recorded
            // rows: a device whose Home kept no record (the iPhone's didn't)
            // otherwise took every add-on catalog for new and held them all
            // back. Only catalogs that appear after this are new.
            known = Set(snapshotRows().compactMap(\.settingsKey))
                .union(removedKeys())
                .union(storedDisabledCatalogKeys())
                .union(keys)
            persist(known, forKey: SettingsKey.homeCatalogKnown)
        }
        let fresh = Set(keys).subtracting(known).subtracting(shownOnHomeKeys())
        guard !fresh.isEmpty else { return [] }
        if Date().timeIntervalSince1970 < store.double(forKey: acceptNewCatalogsUntilKey) {
            persist(known.union(fresh), forKey: SettingsKey.homeCatalogKnown)
            return []
        }
        // Removed first: a key recorded as known but not removed is a catalog
        // that goes straight onto Home next launch, which is the one outcome
        // this exists to prevent.
        persist(removedKeys().union(fresh), forKey: SettingsKey.homeCatalogRemoved)
        persist(known.union(fresh), forKey: SettingsKey.homeCatalogKnown)
        #if os(macOS)
        MacDiagnostics.log("catalogs.new heldBack=" + String(fresh.count))
        #endif
        return fresh
    }

    /// One-time repair for profiles whose iPhone held back every add-on
    /// catalog as new (its Home kept no record of its rows, so the first
    /// hold-back saw an empty Home). Puts back each removed catalog the
    /// account still has enabled. A row the user removed is recorded as
    /// disabled, locally and in the account, so it stays removed; a catalog
    /// that is genuinely new isn't in the account's list, so it stays held.
    /// Waits for the account's layout to have been pulled.
    static func repairWronglyHeldBackCatalogsIfNeeded() {
        let store = ProfileSettings.current
        let flag = "omni.home.heldBackRepair.v1"
        guard !store.bool(forKey: flag) else { return }
        let accountKeys = Set(syncedCatalogOrderIndex().keys)
        guard !accountKeys.isEmpty else { return }
        store.set(true, forKey: flag)
        holdBackLock.lock()
        let removed = removedKeys()
        let restore = removed
            .intersection(accountKeys)
            .subtracting(storedDisabledCatalogKeys())
            .filter { !$0.hasPrefix(TVHomeSection.collectionIdPrefix) }
        if !restore.isEmpty {
            persist(removed.subtracting(restore), forKey: SettingsKey.homeCatalogRemoved)
        }
        holdBackLock.unlock()
        guard !restore.isEmpty else { return }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Catalogs put on Home before their add-on first loaded (Omni's default
    /// rows), which the hold-back above must let through.
    private static let shownOnHomeKey = "omni.home.shownOnHome"

    private static func shownOnHomeKeys() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: shownOnHomeKey),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    /// Puts catalogs on Home: never held back as new, and taken out of the
    /// removed and disabled lists.
    static func showOnHome(_ keys: [String]) {
        holdBackLock.lock()
        defer { holdBackLock.unlock() }
        let store = ProfileSettings.current
        persist(shownOnHomeKeys().union(keys), forKey: shownOnHomeKey)
        if let data = store.data(forKey: SettingsKey.homeCatalogKnown),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            persist(Set(stored).union(keys), forKey: SettingsKey.homeCatalogKnown)
        }
        persist(removedKeys().subtracting(keys), forKey: SettingsKey.homeCatalogRemoved)
        persist(storedDisabledCatalogKeys().subtracting(keys), forKey: SettingsKey.homeCatalogDisabled)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// One-time move of every row that was disabled when removal arrived into
    /// the removed list, so a long list of switched-off rows stops cluttering
    /// Settings and can be added back individually.
    private static func migrateDisabledToRemovedIfNeeded() {
        let store = ProfileSettings.current
        guard !store.bool(forKey: SettingsKey.homeCatalogRemovedMigrated) else { return }
        store.set(true, forKey: SettingsKey.homeCatalogRemovedMigrated)
        let collections = storedDisabledCollectionIds().map { TVHomeSection.collectionIdPrefix + $0 }
        let moved = storedDisabledCatalogKeys().union(collections)
        guard !moved.isEmpty else { return }
        persist(moved, forKey: SettingsKey.homeCatalogRemoved)
        #if os(macOS)
        MacDiagnostics.log("catalogs.removed.migrated count=" + String(moved.count))
        #endif
    }

    static func disabledAddonIDs() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonIDs),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func disabledAddonNames() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonNames),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names)
    }

    static func normalizedAddonSourceName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func setDisabledAddonSources(ids: Set<String>, names: Set<String>) {
        persist(ids, forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        persist(
            Set(names.map(Self.normalizedAddonSourceName)),
            forKey: SettingsKey.homeCatalogDisabledAddonNames
        )
    }

    /// Collection ids the user has hidden from Home on another device.
    static func disabledCollectionIds() -> Set<String> {
        let prefix = TVHomeSection.collectionIdPrefix
        let removed = removedKeys()
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        return storedDisabledCollectionIds().union(removed)
    }

    private static func storedDisabledCollectionIds() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCollectionDisabled),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    /// Account catalog keys in the account's Home order → position, used by the
    /// repository to order the add-on catalog rows. Empty when nothing synced.
    static func syncedCatalogOrderIndex() -> [String: Int] {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogSyncedOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [:] }
        var index: [String: Int] = [:]
        for (position, key) in keys.enumerated() where index[key] == nil {
            index[key] = position
        }
        return index
    }

    /// The order Home follows: the local Settings reorder, otherwise the
    /// account layout (including `collection_<id>` slots among catalogs).
    private static func effectiveOrder() -> [String] {
        let localOrder = savedOrder()
        guard localOrder.isEmpty else { return localOrder }
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogSyncedOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return normalizedOrder(keys)
    }

    /// Catalog rows from addons use `addon_<key>` ids; order keys omit the
    /// prefix. Collection rows already use `collection_<id>`.
    private static func orderKey(for section: TVHomeSection) -> String {
        if section.isCollectionRow { return section.id }
        return sectionOrderKey(section.id)
    }

    /// Every Home row, collections included, in the Layout list's order.
    ///
    /// Pinned collections used to be lifted above everything whatever the
    /// list said, and Home then wrote that back as the list's order — so a
    /// collection moved in Settings jumped straight back. Now a move in the
    /// list decides for every row it has placed; a pinned collection it has
    /// not placed (one just added, or every one before the first move here)
    /// still starts at the top. Only this device's moves count: the account's
    /// order mixes collections in among catalogs where Home never showed them,
    /// and following it would rearrange Home unasked.
    static func homeOrder(_ sections: [TVHomeSection]) -> [TVHomeSection] {
        let placed = Set(savedOrder())
        let leading = sections.filter {
            $0.isCollectionRow && $0.isPinnedCollection && !placed.contains(orderKey(for: $0))
        }
        let leadingIds = Set(leading.map(\.id))
        return leading + apply(to: sections.filter { !leadingIds.contains($0.id) })
    }

    /// Saved order first (rows the user has placed), then any new rows in
    /// their natural position order — mirrors Android's orderedKeys behavior.
    /// Falls back to the account-synced order when no local reorder exists.
    static func apply(to sections: [TVHomeSection]) -> [TVHomeSection] {
        let order = effectiveOrder()
        guard !order.isEmpty else { return sections }
        var indexByKey: [String: Int] = [:]
        for (index, key) in order.enumerated() where indexByKey[key] == nil {
            indexByKey[key] = index
        }
        let known = sections
            .filter { indexByKey[orderKey(for: $0)] != nil }
            .sorted {
                (indexByKey[orderKey(for: $0)] ?? 0) < (indexByKey[orderKey(for: $1)] ?? 0)
        }
        let unknown = sections.filter { indexByKey[orderKey(for: $0)] == nil }
        return known + unknown
    }

    /// One row as the Settings list needs it: what to call it, which add-on it
    /// came from, and the key that hides it.
    struct SnapshotRow: Equatable {
        let id: String
        let title: String
        let addonName: String?
        let addonId: String?
        let contentType: String?
        let catalogId: String?
        /// Nil for a row that cannot be hidden (Continue Watching).
        let settingsKey: String?
    }

    /// The account's key for a catalog row. Kept here so the repository, Home
    /// and Settings cannot drift into two spellings of the same key.
    static func catalogSettingsKey(addonId: String, contentType: String, catalogId: String) -> String {
        "\(addonId)_\(contentType)_\(catalogId)"
    }

    /// Records the effective rows after a Home load.
    ///
    /// Rows the user has hidden are absent from `sections` — Home never built
    /// them — so they are carried over from the previous snapshot at the index
    /// they last held. Without that, hiding a row also removed it from the
    /// Settings list and there was no way left to bring it back.
    static func writeSnapshot(_ sections: [TVHomeSection]) {
        let hiddenCatalogs = disabledCatalogKeys()
        let hiddenCollections = disabledCollectionIds()
        let disabledAddons = disabledAddonIDs()
        let disabledAddonNames = disabledAddonNames()
        var rows = sections.map {
            SnapshotRow(
                id: $0.id,
                title: $0.title,
                addonName: $0.addonName,
                addonId: $0.addonId,
                contentType: $0.contentType,
                catalogId: $0.catalogId,
                settingsKey: $0.catalogSettingsKey
            )
        }

        let live = Set(rows.map(\.id))
        for (index, previous) in snapshotRows().enumerated() {
            guard !live.contains(previous.id) else { continue }
            let isHiddenByLayout = previous.settingsKey.map { key in
                key.hasPrefix(TVHomeSection.collectionIdPrefix)
                    ? hiddenCollections.contains(
                        String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
                      )
                    : hiddenCatalogs.contains(key)
            } ?? false
            let isHiddenByAddon = previous.addonId.map(disabledAddons.contains) ?? false
                || previous.addonName.map {
                    disabledAddonNames.contains(normalizedAddonSourceName($0))
                } ?? false
            guard isHiddenByLayout || isHiddenByAddon else { continue }
            rows.insert(previous, at: min(index, rows.count))
        }

        writeSnapshotRows(rows)
    }

    /// Replaces one add-on's rows with the catalogs that actually returned
    /// content. Dynamic manifests rotate candidates, so merging would retain
    /// stale recommendations that no longer exist on Home.
    static func replaceSnapshotRows(
        forAddonID addonID: String,
        addonName: String,
        with additions: [SnapshotRow]
    ) {
        let current = snapshotRows()
        let normalizedName = normalizedAddonSourceName(addonName)
        func belongsToSource(_ row: SnapshotRow) -> Bool {
            if row.addonId == addonID { return true }
            guard row.addonId == nil, let rowName = row.addonName else { return false }
            return normalizedAddonSourceName(rowName) == normalizedName
        }

        let insertionIndex = current.firstIndex(where: belongsToSource) ?? current.count
        var rows = current.filter { !belongsToSource($0) }
        var seen = Set<String>()
        let uniqueAdditions = additions.filter { seen.insert($0.id).inserted }
        rows.insert(contentsOf: uniqueAdditions, at: min(insertionIndex, rows.count))
        guard rows != current else { return }
        writeSnapshotRows(rows)
    }

    /// Keeps the Settings list's snapshot aligned after an in-list move so
    /// re-entering the pane shows the new order even before Home reloads.
    static func writeSnapshotRows(_ rows: [SnapshotRow]) {
        let payload = rows.map { row -> [String: String] in
            var entry = ["id": row.id, "title": row.title]
            if let addonName = row.addonName { entry["addon"] = addonName }
            if let addonId = row.addonId { entry["addonId"] = addonId }
            if let contentType = row.contentType { entry["type"] = contentType }
            if let catalogId = row.catalogId { entry["catalogId"] = catalogId }
            if let settingsKey = row.settingsKey { entry["key"] = settingsKey }
            return entry
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        ProfileSettings.current.set(data, forKey: SettingsKey.homeCatalogTitles)
        NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
    }

    /// Rows for the Settings reorder list, from the last Home snapshot.
    static func snapshotRows() -> [SnapshotRow] {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogTitles),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] else {
            return []
        }
        return rows.compactMap { row in
            guard let id = row["id"], let title = row["title"] else { return nil }
            return SnapshotRow(
                id: id,
                title: title,
                addonName: row["addon"],
                addonId: row["addonId"],
                contentType: row["type"],
                catalogId: row["catalogId"],
                settingsKey: row["key"]
            )
        }
    }

    /// Builds the account payload for the current Home catalog snapshot.
    /// Home's `addon_...` ids are UI-only; sync receives the source add-on id,
    /// media type, catalog id, enabled state, and saved row order.
    static func syncItems() -> [[String: Any]] {
        var items: [[String: Any]] = []
        for row in snapshotRows() {
            guard let settingsKey = row.settingsKey else { continue }

            if settingsKey.hasPrefix(TVHomeSection.collectionIdPrefix) {
                let collectionId = String(settingsKey.dropFirst(TVHomeSection.collectionIdPrefix.count))
                guard !collectionId.isEmpty else { continue }
                items.append([
                    "addon_id": "",
                    "type": "",
                    "catalog_id": "",
                    "enabled": isRowEnabledForAccount(row),
                    "order": items.count,
                    "custom_title": "",
                    "is_collection": true,
                    "collection_id": collectionId
                ])
                continue
            }

            let source = catalogSyncSource(for: row)
            guard !source.addonId.isEmpty,
                  !source.contentType.isEmpty,
                  !source.catalogId.isEmpty else { continue }
            items.append([
                "addon_id": source.addonId,
                "type": source.contentType,
                "catalog_id": source.catalogId,
                "enabled": isRowEnabledForAccount(row),
                "order": items.count,
                "custom_title": "",
                "is_collection": false,
                "collection_id": ""
            ])
        }
        return items
    }

    private static func catalogSyncSource(
        for row: SnapshotRow
    ) -> (addonId: String, contentType: String, catalogId: String) {
        if let addonId = row.addonId,
           let contentType = row.contentType,
           let catalogId = row.catalogId {
            return (addonId, contentType, catalogId)
        }

        switch row.id {
        case "movie_top": return (CinemetaCatalogRepository.cinemetaAddonId, "movie", "top")
        case "series_top": return (CinemetaCatalogRepository.cinemetaAddonId, "series", "top")
        case "movie_rating": return (CinemetaCatalogRepository.cinemetaAddonId, "movie", "imdbRating")
        case "series_rating": return (CinemetaCatalogRepository.cinemetaAddonId, "series", "imdbRating")
        default: return ("", "", "")
        }
    }

    /// True when the row is currently shown on Home.
    static func isRowEnabled(_ row: SnapshotRow) -> Bool {
        guard let key = row.settingsKey else { return true }
        if key.hasPrefix(TVHomeSection.collectionIdPrefix) {
            let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
            return !disabledCollectionIds().contains(id)
        }
        return !disabledCatalogKeys().contains(key)
    }

    /// The row's state as the account should hear it: hidden only when the
    /// user hid or removed it (both record it as disabled). A catalog held
    /// back as new is local to this device; sent as disabled, it vanished
    /// from Home on every other device at their next pull.
    private static func isRowEnabledForAccount(_ row: SnapshotRow) -> Bool {
        guard let key = row.settingsKey else { return true }
        if key.hasPrefix(TVHomeSection.collectionIdPrefix) {
            let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
            return !storedDisabledCollectionIds().contains(id)
        }
        return !storedDisabledCatalogKeys().contains(key)
    }

    /// Hides or restores one Home row. Writes the same profile settings the
    /// account pull writes, so the repository drops the row on Home's next load
    /// exactly as it would for a catalog hidden on another device.
    static func setRowEnabled(_ row: SnapshotRow, isEnabled: Bool) {
        guard let key = row.settingsKey else { return }
        // The stored sets, not the readers above: those fold removed rows in,
        // and writing that back would copy every removed row into the
        // disabled list on each toggle.
        if key.hasPrefix(TVHomeSection.collectionIdPrefix) {
            let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
            var ids = storedDisabledCollectionIds()
            if isEnabled { ids.remove(id) } else { ids.insert(id) }
            persist(ids, forKey: SettingsKey.homeCollectionDisabled)
        } else {
            var keys = storedDisabledCatalogKeys()
            if isEnabled { keys.remove(key) } else { keys.insert(key) }
            persist(keys, forKey: SettingsKey.homeCatalogDisabled)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    private static func persist(_ keys: Set<String>, forKey key: String) {
        guard let data = try? JSONEncoder().encode(Array(keys).sorted()) else { return }
        ProfileSettings.current.set(data, forKey: key)
    }
}

/// Keeps catalogs used only inside synced collection folders out of top-level
/// Home rows. Inputs are explicit so the matching rule remains deterministic.
enum CatalogHomeVisibilityResolver {
    struct Source {
        let addonIdentifier: String
        let contentType: String
        let catalogID: String
        let collectionID: String

        init(addonIdentifier: String, contentType: String, catalogID: String, collectionID: String = "") {
            self.addonIdentifier = addonIdentifier
            self.contentType = contentType
            self.catalogID = catalogID
            self.collectionID = collectionID
        }
    }

    static func shouldInclude(
        addonID: String,
        contentType: String,
        catalogID: String,
        collectionSources: [Source],
        manifestURL: URL,
        explicitHomeKeys: Set<String>
    ) -> Bool {
        let key = TVHomeCatalogOrder.catalogSettingsKey(
            addonId: addonID, contentType: contentType, catalogId: catalogID
        )
        let matchingSources = collectionSources.filter {
            matches($0.addonIdentifier, addonID: addonID, manifestURL: manifestURL)
        }
        guard !matchingSources.isEmpty else { return true }

        // An explicitly represented catalog remains eligible (the existing
        // disabled-key filter decides whether Home actually shows it).
        if explicitHomeKeys.contains(key) { return true }

        // A synced collection row makes the layout authoritative for that
        // collection-backed add-on only. Other add-ons' synced rows must not
        // suppress manually installed catalogs here.
        let hasMatchingCollectionKey = matchingSources.contains {
            !($0.collectionID.isEmpty)
                && explicitHomeKeys.contains("collection_\($0.collectionID)")
        }
        if hasMatchingCollectionKey { return false }
        // Without a matching synced row, retain manual-install behavior while
        // hiding catalogs used exactly as collection sources.
        return !matchingSources.contains {
            $0.contentType == contentType && $0.catalogID == catalogID
        }
    }

    private static func matches(_ raw: String, addonID: String, manifestURL: URL) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.caseInsensitiveCompare(addonID) == .orderedSame { return true }
        var candidates = [value]
        if value.lowercased().hasPrefix("addon:"),
           let separator = value.dropFirst("addon:".count).firstIndex(of: ":") {
            candidates.append(String(value[value.index(after: separator)...]))
            let embeddedID = String(value[value.index(value.startIndex, offsetBy: "addon:".count)..<separator])
            if embeddedID.caseInsensitiveCompare(addonID) == .orderedSame { return true }
        }
        let canonical = canonicalURL(manifestURL)
        return candidates.compactMap(URL.init(string:)).contains {
            canonicalURL($0) == canonical
        }
    }

    private static func canonicalURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        var path = components.percentEncodedPath
        if path.split(separator: "/").last?.lowercased() == "manifest.json" {
            path = droppingTrailingSlash(String(path.dropLast("manifest.json".count)))
        } else {
            path = droppingTrailingSlash(path)
        }
        components.percentEncodedPath = path
        return components.string ?? url.absoluteString
    }

    private static func droppingTrailingSlash(_ input: String) -> String {
        var value = input
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value == "/" ? "" : value
    }
}

/// Cache key for the profile-scoped inputs that build Home's catalog tree.
/// The sync revision is retained by `NuvioSyncManager`, so Home sees the latest
/// identity even when account sync finishes before this view is mounted.
struct TVHomeContentIdentity: Hashable {
    let profileId: String
    let catalogRevision: UInt
}

/// Holds the Home screen's browsing state outside `TVHomeView` so it survives
/// the details/player push (which tears the view down). Owned by `ContentView`;
/// lets returning from a card restore the cached catalog + the focused card
/// instead of reloading and jumping back to the top.
final class TVHomeStore: ObservableObject {
    @Published var sections: [TVHomeSection] = []
    @Published var hero: NuvioMeta?
    private var matchArtObserver: NSObjectProtocol?

    init() {
        // A match shows its add-on's image until the app's art is drawn;
        // swap it in as soon as it is.
        matchArtObserver = NotificationCenter.default.addObserver(
            forName: FixtureArtwork.artDrawnNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let updated = TVHomeSection.withDrawnMatchArt(self.sections) { self.sections = updated }
                if let hero = self.hero {
                    let art = FixtureArtwork.decorated(hero)
                    if art.posterUrl != hero.posterUrl { self.hero = art }
                }
            }
        }
    }
    /// True when any last-known-good tree is available. Cache reuse additionally
    /// requires `loadedContentIdentity` to match the requested profile/revision.
    @Published private(set) var hasLoaded = false
    /// Modern's hero is the Continue Watching carousel, which arrives after
    /// the rows. False until that load has answered (or the layout has no
    /// carousel), so the profile cover can hold Home until its hero is there.
    @Published private(set) var isHeroSettled = false
    /// The settled hero takes Home's first focus. The rows' later updates
    /// then cannot pull focus about, so Home can show before they finish.
    @Published private(set) var heroHoldsFocus = false
    /// Composite "<sectionId>\u{1}<metaId>" key of the last focused card.
    var lastFocusedCardID: String?
    private var loadedContentIdentity: TVHomeContentIdentity?
    private var loadingContentIdentity: TVHomeContentIdentity?
    private var loadGeneration: UInt = 0

    func isLoaded(for identity: TVHomeContentIdentity) -> Bool {
        hasLoaded && loadedContentIdentity == identity
    }

    func isLoading(for identity: TVHomeContentIdentity) -> Bool {
        loadingContentIdentity == identity
    }

    @discardableResult
    func beginLoad(for identity: TVHomeContentIdentity) -> UInt {
        let previousProfileId = loadedContentIdentity?.profileId
            ?? loadingContentIdentity?.profileId
        if let previousProfileId, previousProfileId != identity.profileId {
            sections = []
            hero = nil
            lastFocusedCardID = nil
            loadedContentIdentity = nil
            isHeroSettled = false
            heroHoldsFocus = false
        }

        loadGeneration &+= 1
        loadingContentIdentity = identity
        hasLoaded = false
        return loadGeneration
    }

    func isCurrentLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity
    ) -> Bool {
        loadGeneration == generation && loadingContentIdentity == identity
    }

    func finishLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity
    ) {
        guard isCurrentLoad(generation, for: identity) else { return }
        loadedContentIdentity = identity
        loadingContentIdentity = nil
        hasLoaded = true
    }

    func cancelLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity
    ) {
        guard isCurrentLoad(generation, for: identity) else { return }
        loadingContentIdentity = nil
        hasLoaded = loadedContentIdentity != nil
    }

    func markHeroSettled(holdsFocus: Bool) {
        if !isHeroSettled { isHeroSettled = true }
        if heroHoldsFocus != holdsFocus { heroHoldsFocus = holdsFocus }
    }

    func reset() {
        loadGeneration &+= 1
        sections = []
        hero = nil
        hasLoaded = false
        isHeroSettled = false
        heroHoldsFocus = false
        lastFocusedCardID = nil
        loadedContentIdentity = nil
        loadingContentIdentity = nil
    }
}

/// The last Continue Watching list a remote source (Simkl, Trakt) gave, per
/// profile and source, so Home opens on it at launch — the fetch behind it
/// takes several seconds — and the newer list replaces it when it lands.
enum ContinueWatchingLaunchCache {
    private static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ContinueWatchingLaunch", isDirectory: true)
    }

    private static func file(profileId: String, source: String) -> URL {
        let safe = (profileId + "-" + source).replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(safe + ".json")
    }

    static func load(profileId: String, source: String) -> [ContinueWatchingItem]? {
        guard let data = try? Data(contentsOf: file(profileId: profileId, source: source)) else { return nil }
        return try? JSONDecoder().decode([ContinueWatchingItem].self, from: data)
    }

    static func save(_ items: [ContinueWatchingItem], profileId: String, source: String) {
        let url = file(profileId: profileId, source: source)
        let dir = directory
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

// Android triggers pagination from the last visible card, six cards from the
// end. tvOS triggers from the focused card instead, so include the roughly six
// cards already visible ahead of focus to give network requests the same runway.
let TVHomeRowPrefetchThreshold = 18

/// Hero header while a collection folder card is focused.
/// Full-screen backdrop is driven by `homeBackdropURL` (folder hero backdrop).
/// This view only draws the title area: optional title logo, else emoji + name.
///
/// Unlike `TVHeroView` (title + meta + multi-line description that fills the
/// block), folder heroes are a single short line. They must sit at the bottom
/// of the hero frame — where a poster description's last line ends — matching
/// Android Modern Home. A large top padding (copied from poster heroes) was
/// making this line sit too high.
struct TVCollectionFolderHeroView: View {
    let folder: TVCollectionFolderItem
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout

    private var emoji: String? {
        let raw = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    private var displayTitle: String {
        folder.title.isEmpty ? "Folder" : folder.title
    }

    private var heroHeight: CGFloat {
        homeLayout == "Compact" ? 390 : 500
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Push the title line to the bottom of the fixed hero frame.
            Spacer(minLength: 0)

            Group {
                if let logoURL = folder.preferredTitleLogoURLString {
                    CachedHeroLogo(url: logoURL, title: displayTitle)
                } else {
                    HStack(alignment: .center, spacing: 18) {
                        if let emoji {
                            Text(emoji)
                                .font(.system(size: 52))
                        } else {
                            Image(systemName: "movieclapper")
                                .font(.system(size: 44, weight: .semibold))
                                .foregroundColor(.white.opacity(0.92))
                        }

                        Text(displayTitle)
                            .font(.custom("Inter-Bold", size: 48))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            .padding(.leading, TVLayout.rowLeading)
            // Match the gap under poster-hero descriptions so the first catalog
            // title sits the same distance below (Android-style).
            .padding(.bottom, TVHomeLayout.heroBottomPadding)
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: heroHeight, alignment: .bottomLeading)
    }
}

struct TVHeroView: View {
    let meta: NuvioMeta
    /// Continue Watching entry for this title, when one exists. Lets the hero
    /// say which episode is in progress, how much is left, and show the
    /// episode's own overview instead of the series blurb.
    var continueItem: ContinueWatchingItem? = nil
    let onSelect: () -> Void
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout

    var body: some View {
        let _ = TVHomeDebugTrace.log("hero.render meta=\(meta.id)")
        VStack(alignment: .leading, spacing: 18) {
            if let logoUrl = meta.logoUrl {
                CachedHeroLogo(url: logoUrl, title: meta.name)
            } else {
                Text(meta.name)
                    .font(.custom("Inter-Bold", size: 54))
                    .lineLimit(2)
                    .foregroundColor(.white)
            }

            TVHeroMetaLine(meta: meta, episodeLine: episodeLine)

            if let continueItem {
                ContinueBadgeLine(item: continueItem, size: 22, opacity: 0.66)
            }

            if let description = heroDescription {
                Text(description.wrappedEveryNWords(9))
                    .font(.custom("Inter-Regular", size: 24))
                    .foregroundColor(.white)
                    .lineSpacing(3)
                    .lineLimit(4)
                    .frame(maxWidth: 900, alignment: .leading)
                    .padding(.top, 4)
            }
        }
        .foregroundColor(.white)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.top, homeLayout == "Compact" ? 82 : 140)
        .padding(.bottom, TVHomeLayout.heroBottomPadding)
        .frame(height: homeLayout == "Compact" ? 390 : 500, alignment: .bottomLeading)
    }

    /// "S1 E3 · Title" for the episode in progress; nil for movies or when the
    /// entry predates episode tracking.
    private var episodeLine: String? {
        continueItem?.episodeDisplayLine
    }

    /// Prefer the in-progress episode's overview; fall back to the series/movie
    /// description.
    private var heroDescription: String? {
        if let overview = continueItem?.episodeOverview, !overview.isEmpty {
            return overview
        }
        return meta.description
    }
}

extension TVHeroView: Equatable {
    static func == (lhs: TVHeroView, rhs: TVHeroView) -> Bool {
        lhs.meta.id == rhs.meta.id
            && lhs.meta.name == rhs.meta.name
            && lhs.meta.logoUrl == rhs.meta.logoUrl
            && lhs.meta.description == rhs.meta.description
            && lhs.meta.year == rhs.meta.year
            && lhs.meta.rating == rhs.meta.rating
            && lhs.meta.runtime == rhs.meta.runtime
            && lhs.meta.genres == rhs.meta.genres
            && lhs.continueItem?.meta.id == rhs.continueItem?.meta.id
            && lhs.continueItem?.episodeLabel == rhs.continueItem?.episodeLabel
            && lhs.continueItem?.remainingText == rhs.continueItem?.remainingText
    }
}

/// Grid View's featured carousel, matching Android TV's `HeroCarousel`: a
/// large near-full-screen banner, local backdrop/gradients, remote paging, Select to
/// open details, and auto-advance only while the hero is not focused.
/// Prime-style featured carousel for the Home hero slot, cycling Continue
/// Watching.
///
/// One focus target for the whole card rather than separate Watch / Info
/// buttons: the hero sits directly above the rows, and extra focusable
/// controls up there fight the row focus engine. Select resumes, left/right
/// pages, and the pill is drawn as an affordance rather than being focusable
/// in its own right.
private struct HomeIsUncoveredKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False while Home is mounted but hidden: another tab, or Details or the
    /// player over it. Timers that only matter on screen stop then.
    var homeIsUncovered: Bool {
        get { self[HomeIsUncoveredKey.self] }
        set { self[HomeIsUncoveredKey.self] = newValue }
    }
}

private struct TVFeatureHeroView: View {
    @Environment(\.homeIsUncovered) private var homeIsUncovered
    let items: [ContinueWatchingItem]
    @Binding var selectedIndex: Int
    /// Title focused in the rows below. While this is set the block stops being
    /// a carousel and behaves as the ordinary focus-following hero, so browsing
    /// a catalog row still gets its own artwork. The block itself stays mounted
    /// and focusable throughout — otherwise there is nothing above the first row
    /// for Up to reach, and the press escapes to the sidebar.
    var overrideMeta: NuvioMeta? = nil
    var overrideContinueItem: ContinueWatchingItem? = nil
    /// Focused collection folder, which has its own hero treatment.
    var overrideFolder: TVCollectionFolderItem? = nil
    /// The highlight, on macOS. There is no focus engine there, so Home owns
    /// the highlight as a plain value and `isFocused` below is never set.
    var macIsFocused: Bool = false
    /// The Home backdrop is playing this slide's trailer; auto-scroll waits.
    var isTrailerPlaying: Bool = false
    var backdropBleed: CGFloat = 0
    var onFocusChange: ((Bool) -> Void)? = nil
    var shouldRequestInitialFocus = false
    var onInitialFocusRequested: () -> Void = {}
    let onSelect: (ContinueWatchingItem) -> Void
    var onSelectOverride: ((NuvioMeta) -> Void)? = nil
    /// Hold-Select actions for the slide on screen. The Continue Watching row
    /// used to carry these on its cards; hiding that row in favour of this
    /// carousel took them with it, so they live here now.
    var onStartFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemove: ((ContinueWatchingItem) -> Void)? = nil
    var onOpenDetails: ((NuvioMeta) -> Void)? = nil

    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = SettingsDefault.homeLayout
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @AppStorage(SettingsKey.heroAutoScroll) private var autoScroll = false
    @AppStorage(SettingsKey.trailersEnabled) private var trailersEnabled = true
    @AppStorage(SettingsKey.trailerDelay) private var trailerDelay = 7
    @FocusState private var isFocused: Bool
    /// See `leftPagingGuard`.
    @FocusState private var isLeftGuardFocused: Bool
    /// Latches while focus is handed back after a left page. Without it the
    /// guard re-acquires focus before the hero has taken it and pages again,
    /// walking straight to the first slide on a single press.
    ///
    /// A reference type, not a `@State` Bool: SwiftUI captures state values into
    /// the closure, so the latch would always read its pre-press value and never
    /// block anything. `selectedIndex` is a Binding and does read live, which is
    /// why every re-fire decremented and the press ran to the first slide.
    private final class PagingGate {
        var isPaging = false
    }
    @State private var pagingGate = PagingGate()
    /// When the viewer last interacted with the block — paging by hand, or
    /// moving focus onto it. Auto-advance waits for this to go quiet.
    @State private var lastInteraction = Date.distantPast
    /// Set while the timer is the one moving the carousel, so the watcher below
    /// can tell its own advance from the viewer's.
    @State private var isAutoAdvancing = false

    private var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var index: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), items.count - 1)
    }

    private var activeItem: ContinueWatchingItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    /// The focus engine resolves a left press before `onMoveCommand` sees it, so
    /// with nothing focusable to our left it exits to the sidebar and the menu
    /// opens instead of paging. An invisible button absorbs that press and hands
    /// focus straight back, having paged. It only exists past the first slide,
    /// so a left press there still opens the menu, which is the way out.
    @ViewBuilder
    private var leftPagingGuard: some View {
        // macOS routes Left through `handleMacHomeMove`, so there is no focus
        // press to absorb here — only a stray focusable button to leave behind.
        if !isMac, isCarouselMode, index > 0 {
            Button(action: {}) {
                Color.white.opacity(0.001)
                    .frame(width: 24, height: heroHeight * 0.5)
            }
            .buttonStyle(PosterCardButtonStyle())
            .nuvioFocusable()
            .focused($isLeftGuardFocused)
            .focusEffectDisabledIfAvailable()
            .offset(x: -18)
            .accessibilityHidden(true)
        }
    }

    private var isCarouselMode: Bool { overrideMeta == nil && overrideFolder == nil }

    /// The slide's hold-Select menu as data, for the Mac's panel.
    private var macSlideActions: [ContextAction] {
        guard isCarouselMode, let activeItem, activeItem.cardKind != NSFWVisibility.toggleCardID else { return [] }
        // An episode still to air has nothing to play: More Info opens its page.
        var actions: [ContextAction] = []
        if !activeItem.isStillToAir {
            actions.append(ContextAction(label: L10n.string("action_resume", fallback: "Resume")) { onSelect(activeItem) })
        }
        if let onStartFromBeginning, !activeItem.isStillToAir {
            actions.append(ContextAction(label: L10n.string("action_start_from_beginning", fallback: "Start from Beginning")) {
                onStartFromBeginning(activeItem)
            })
        }
        if let onOpenDetails {
            actions.append(ContextAction(label: L10n.string("action_more_info", fallback: "More Info")) {
                onOpenDetails(activeItem.meta)
            })
        }
        if let onRemove {
            actions.append(ContextAction(label: L10n.string("action_mark_watched", fallback: "Mark as Watched")) {
                ContinueWatchingActions.markWatched(activeItem)
            })
            if activeItem.isRecommendation {
                actions.append(ContextAction(label: L10n.string("action_not_interested", fallback: "Not Interested")) {
                    ContinueWatchingActions.notInterested(activeItem)
                })
            }
            actions.append(ContextAction(
                label: L10n.string("action_remove_from_continue", fallback: "Remove from Continue Watching"),
                isDestructive: true
            ) { onRemove(activeItem) })
        }
        return actions
    }

    /// What the block draws its focus treatment from.
    private var isHighlighted: Bool {
        #if os(macOS)
        return macIsFocused
        #else
        return isFocused
        #endif
    }

    /// Tall like the Grid View carousel while featuring Continue Watching, but
    /// back to the ordinary hero height as soon as a row is focused — a
    /// permanently tall block cuts the rows off.
    private var heroHeight: CGFloat {
        if isCarouselMode { return homeLayout == "Compact" ? 720 : 820 }
        return homeLayout == "Compact" ? 390 : 500
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let overrideFolder {
                TVCollectionFolderHeroView(folder: overrideFolder)
                    .id(overrideFolder.id)
            } else if let overrideMeta {
                overrideContent(overrideMeta)
                    .id(overrideMeta.id)
                    .transition(.opacity)
            } else if activeItem != nil {
                HeroPager(index: index, count: items.count) { slide in
                    if items.indices.contains(slide) {
                        content(items[slide])
                    }
                }
            }

            if isCarouselMode, items.count > 1 {
                // Tightens as the list grows so twenty slides still read as a
                // row of dots rather than a ruler across the screen.
                let dense = items.count > 10
                HStack(spacing: dense ? 7 : 12) {
                    ForEach(items.indices, id: \.self) { dot in
                        Capsule()
                            .fill(
                                dot == index
                                    ? Color.white.opacity(0.95)
                                    : Color.white.opacity(0.30)
                            )
                            .frame(
                                width: dot == index
                                    ? (isHighlighted ? (dense ? 34 : 48) : (dense ? 26 : 36))
                                    : (dense ? 10 : 18),
                                height: isHighlighted && dot == index ? 6 : 4
                            )
                    }
                }
                .animation(.easeInOut(duration: 0.30), value: index)
                .padding(.leading, TVLayout.rowLeading)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: heroHeight)
        .clipped()
        // No backdrop of its own: this block sits inside the safe area, so
        // artwork drawn here stops short of the screen edges. The page-level
        // CrossfadingBackdrop is full-bleed and follows `homeBackdropURL`.
        .contentShape(Rectangle())
        #if !os(macOS)
        .focusable(true)
        .focusEffectDisabledIfAvailable()
        .focused($isFocused)
        // Home opens on the carousel: it takes the first focus, which the
        // rows leave to it (see `heroTakesInitialFocus`).
        .onAppear {
            guard shouldRequestInitialFocus else { return }
            onInitialFocusRequested()
            DispatchQueue.main.async { isFocused = true }
        }
        #endif
        .onTapGesture {
            if let overrideMeta {
                onSelectOverride?(overrideMeta)
            } else if let activeItem {
                onSelect(activeItem)
            }
        }
        .onMoveCommand { direction in
            // Paging belongs to carousel mode only.
            // Left is deliberately absent: `leftPagingGuard` owns it. Handling
            // it here as well meant one press paged twice, running from the
            // third slide to the first.
            guard isCarouselMode else { return }
            switch direction {
            case .right:
                // Wraps: the last slide rolls round to the first, matching the
                // unattended auto-advance rather than dead-ending.
                pageManually(to: (index + 1) % max(items.count, 1))
            default:
                break
            }
        }
        .overlay(alignment: .leading) { leftPagingGuard }
        .contextMenu {
            if isCarouselMode, let activeItem, activeItem.cardKind != NSFWVisibility.toggleCardID {
                if !activeItem.isStillToAir {
                    Button {
                        onSelect(activeItem)
                    } label: {
                        Label(
                            L10n.string("action_resume", fallback: "Resume"),
                            systemImage: "play.fill"
                        )
                    }
                }

                if let onStartFromBeginning, !activeItem.isStillToAir {
                    Button {
                        onStartFromBeginning(activeItem)
                    } label: {
                        Label(
                            L10n.string("action_start_from_beginning", fallback: "Start from Beginning"),
                            systemImage: "gobackward"
                        )
                    }
                }

                if let onOpenDetails {
                    Button {
                        onOpenDetails(activeItem.meta)
                    } label: {
                        Label(
                            L10n.string("action_more_info", fallback: "More Info"),
                            systemImage: "info.circle"
                        )
                    }
                }

                if onRemove != nil {
                    Button {
                        ContinueWatchingActions.markWatched(activeItem)
                    } label: {
                        Label(
                            L10n.string("action_mark_watched", fallback: "Mark as Watched"),
                            systemImage: "checkmark.circle"
                        )
                    }
                }

                if onRemove != nil, activeItem.isRecommendation {
                    Button {
                        ContinueWatchingActions.notInterested(activeItem)
                    } label: {
                        Label(
                            L10n.string("action_not_interested", fallback: "Not Interested"),
                            systemImage: "hand.thumbsdown"
                        )
                    }
                }

                if let onRemove {
                    Button(role: .destructive) {
                        onRemove(activeItem)
                    } label: {
                        Label(
                            L10n.string("action_remove_from_continue", fallback: "Remove from Continue Watching"),
                            systemImage: "trash"
                        )
                    }
                }
            }
        }
        // The same menu for right-click and ⌥↩ on the Mac.
        .macContextMenu(title: activeItem?.meta.name ?? "", isFocused: macIsFocused) { macSlideActions }
        .focusSection()
        .onChange(of: isLeftGuardFocused) { _, focused in
            guard focused, !pagingGate.isPaging else { return }
            pagingGate.isPaging = true
            pageManually(to: max(0, index - 1))
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: isFocused) { _, focused in
            // Focus is back on the hero, so the press is finished with.
            if focused {
                pagingGate.isPaging = false
                // Arriving here is navigation too: do not advance the instant
                // the viewer lands on the block.
                lastInteraction = Date()
            }
            onFocusChange?(focused)
        }
        .task(id: autoAdvanceIdentity) {
            // Off unless Auto-Scroll Carousel is on, and never under a trailer:
            // the task restarts when one ends, so the slide moves on then.
            // Nor behind the player: it went on paging an hour-long episode
            // through, every few seconds.
            guard autoScroll, homeIsUncovered, !isTrailerPlaying, items.count > 1, isCarouselMode else { return }
            // Advances whether or not the block holds focus, the way Prime's
            // feature row does — but hand paging pauses it, and it resumes once
            // navigation has been idle for the same interval. Ticking every
            // second rather than every five keeps that resumption prompt; a
            // five-second tick could leave it idle for nearly ten.
            //
            // A slide has to outlast the Trailer Delay, with room for the
            // trailer to load, or no trailer would ever get to start.
            let interval: TimeInterval = trailersEnabled ? max(5, Double(trailerDelay) + 4) : 5
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, isCarouselMode else { return }
                guard Date().timeIntervalSince(lastInteraction) >= interval else { continue }
                isAutoAdvancing = true
                let next = (index + 1) % items.count
                #if os(macOS)
                MacDiagnostics.log("home.feature autoAdvance slide=\(next) of=\(items.count)")
                #endif
                setIndex(next)
                isAutoAdvancing = false
                // Counts as the new baseline, so the next slide is a full
                // interval away rather than one second later.
                lastInteraction = Date()
            }
        }
        .onChange(of: items.count) { _, count in
            if count == 0 { selectedIndex = 0 }
            else if selectedIndex >= count { selectedIndex = count - 1 }
        }
        #if os(macOS)
        // Paging the carousel has to hold the timer off, and on macOS it never
        // did. `lastInteraction` was only bumped by `pageManually` and by the
        // @FocusState arriving — neither of which happens here, because the
        // caret moves the shared `selectedIndex` binding from the parent and
        // @FocusState does not move on macOS at all. So the slide kept changing
        // under the viewer while they were trying to land on one.
        .onChange(of: selectedIndex) { _, _ in
            guard !isAutoAdvancing else { return }
            lastInteraction = Date()
        }
        // Arriving on the block counts too, so it holds still while it is read.
        .onChange(of: macIsFocused) { _, focused in
            if focused { lastInteraction = Date() }
        }
        #endif
    }

    private func setIndex(_ next: Int) {
        withAnimation(HeroPageEdge.animation) { selectedIndex = next }
    }

    /// Everything the auto-advance loop reads that is not live state, so a
    /// change to any of it restarts the loop rather than running on stale.
    ///
    /// Carousel mode itself, not just the focused title: arriving from a
    /// collection folder changes the mode without changing `overrideMeta`,
    /// and keyed on the title alone the loop stayed ended.
    private var autoAdvanceIdentity: String {
        "\(items.map(\.meta.id).joined(separator: "|"))|\(isCarouselMode)"
            + "|\(autoScroll)|\(isTrailerPlaying)|\(trailersEnabled)|\(trailerDelay)|\(homeIsUncovered)"
    }

    /// Paging driven by the remote, which also holds off the timer.
    private func pageManually(to next: Int) {
        lastInteraction = Date()
        setIndex(next)
    }

    @ViewBuilder
    private func content(_ item: ContinueWatchingItem) -> some View {
        if item.cardKind == NSFWVisibility.toggleCardID {
            nsfwToggleContent(item)
        } else {
            titleContent(item)
        }
    }

    /// The last slide: shows or hides Continue Watching's 18+ titles.
    private func nsfwToggleContent(_ item: ContinueWatchingItem) -> some View {
        let showing = NSFWVisibility.shared.showsInContinueWatching
        let accent = SettingsAccent.color(for: theme)
        return VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("nsfw_cw_title", fallback: "18+ titles"))
                .font(.custom("Inter-Bold", size: 52))
                .foregroundColor(.white)
            Text(
                showing
                    ? L10n.string("nsfw_cw_showing", fallback: "Shown until you hide them or quit Omni.")
                    : L10n.format(
                        "nsfw_cw_hidden",
                        fallback: "%d hidden from Continue Watching. They stay hidden each time Omni opens.",
                        NSFWVisibility.shared.continueWatchingAdultCount
                    )
            )
            .font(.custom("Inter-Regular", size: 22))
            .foregroundColor(.white.opacity(0.80))
            .frame(maxWidth: 860, alignment: .leading)
            HStack(spacing: 12) {
                Image(systemName: showing ? "eye.slash" : "eye")
                    .font(.system(size: 21, weight: .bold))
                Text(item.meta.name)
                    .font(.system(size: 23, weight: .semibold))
            }
            .foregroundColor(isHighlighted ? .black : .white)
            .padding(.horizontal, 30)
            .frame(height: 58)
            .background(Capsule().fill(isHighlighted ? Color.white : Color.white.opacity(0.16)))
            .overlay(
                Capsule().strokeBorder(
                    isHighlighted ? accent : .clear,
                    lineWidth: isHighlighted ? AppFocusOutline.width : 0
                )
            )
            .scaleEffect(isHighlighted ? 1.04 : 1)
            .animation(.easeOut(duration: 0.16), value: isHighlighted)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.trailing, TVLayout.rowLeading)
        .padding(.bottom, items.count > 1 ? 54 : 28)
    }

    @ViewBuilder
    private func titleContent(_ item: ContinueWatchingItem) -> some View {
        let meta = item.meta
        VStack(alignment: .leading, spacing: 14) {
            if let logoUrl = meta.logoUrl, !logoUrl.isEmpty {
                CachedHeroLogo(url: logoUrl, title: meta.name)
                    .frame(maxHeight: 96, alignment: .leading)
            } else {
                Text(meta.name)
                    .font(.custom("Inter-Bold", size: 52))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }

            TVHeroMetaLine(meta: meta, episodeLine: item.episodeDisplayLine)

            ContinueBadgeLine(item: item, size: 21)

            if let description = item.episodeOverview?.isEmpty == false
                ? item.episodeOverview
                : meta.description,
               !description.isEmpty {
                Text(description)
                    .font(.custom("Inter-Regular", size: 22))
                    .foregroundColor(.white.opacity(0.80))
                    .lineLimit(3)
                    .lineSpacing(2)
                    .frame(maxWidth: 860, alignment: .leading)
            }

            watchPill(item)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.trailing, TVLayout.rowLeading)
        .padding(.bottom, items.count > 1 ? 54 : 28)
    }

    /// Focus-following hero content, matching `TVHeroView`, shown while a row
    /// card below is focused.
    @ViewBuilder
    private func overrideContent(_ meta: NuvioMeta) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let logoUrl = meta.logoUrl, !logoUrl.isEmpty {
                CachedHeroLogo(url: logoUrl, title: meta.name)
                    .frame(maxHeight: 96, alignment: .leading)
            } else {
                Text(meta.name)
                    .font(.custom("Inter-Bold", size: 52))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }

            TVHeroMetaLine(meta: meta, episodeLine: overrideContinueItem?.episodeDisplayLine)

            if let item = overrideContinueItem {
                ContinueBadgeLine(item: item, size: 21)
            }

            if let description = overrideContinueItem?.episodeOverview?.isEmpty == false
                ? overrideContinueItem?.episodeOverview
                : meta.description,
               !description.isEmpty {
                Text(description)
                    .font(.custom("Inter-Regular", size: 22))
                    .foregroundColor(.white.opacity(0.80))
                    .lineLimit(3)
                    .lineSpacing(2)
                    .frame(maxWidth: 860, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.trailing, TVLayout.rowLeading)
        .padding(.bottom, 28)
    }

    /// Drawn, not focusable — see the note on the type.
    private func watchPill(_ item: ContinueWatchingItem) -> some View {
        let accent = SettingsAccent.color(for: theme)
        return HStack(spacing: 12) {
            // A match: Watch Live once it is on, its page before. An episode
            // still to air has only its page too.
            let opensPage = (item.isFixture && !item.isFixtureLive) || item.isStillToAir
            Image(systemName: opensPage ? "info.circle" : "play.fill")
                .font(.system(size: 21, weight: .bold))
            Text(
                item.isFixtureLive
                    ? L10n.string("feature_watch_live", fallback: "Watch Live")
                    : opensPage
                    ? L10n.string("feature_details", fallback: "Details")
                    : item.isUpNextEntry
                    ? L10n.string("feature_watch_now", fallback: "Watch Now")
                    : L10n.string("feature_resume", fallback: "Resume")
            )
            .font(.system(size: 23, weight: .semibold))
        }
        .foregroundColor(isHighlighted ? .black : .white)
        .padding(.horizontal, 30)
        .frame(height: 58)
        .background(
            Capsule().fill(isHighlighted ? Color.white : Color.white.opacity(0.16))
        )
        .overlay(
            Capsule().strokeBorder(
                isHighlighted ? accent : .clear,
                lineWidth: isHighlighted ? AppFocusOutline.width : 0
            )
        )
        .scaleEffect(isHighlighted ? 1.04 : 1)
        .animation(.easeOut(duration: 0.16), value: isHighlighted)
    }

    /// Backdrop + scrims, drawn as a background so the art can bleed past the
    /// hero's own frame without moving the focus geometry.
    @ViewBuilder
    private func artLayer(_ meta: NuvioMeta) -> some View {
        let background = Color.nuvioBackground(amoled: amoled, body: bodyColor)
        ZStack {
            CrossfadingBackdrop(
                url: meta.backgroundUrl ?? meta.posterUrl,
                placeholder: background,
                alignment: .top
            )

            LinearGradient(
                stops: [
                    .init(color: background.opacity(0.97), location: 0),
                    .init(color: background.opacity(0.85), location: 0.18),
                    .init(color: background.opacity(0.50), location: 0.38),
                    .init(color: background.opacity(0.16), location: 0.60),
                    .init(color: .clear, location: 0.76)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.32),
                    .init(color: background.opacity(0.48), location: 0.62),
                    .init(color: background.opacity(0.86), location: 0.82),
                    .init(color: background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .padding(.horizontal, -backdropBleed)
    }
}

private struct TVGridHeroSlideshowView: View {
    /// Where the bottom fade starts, reaches half and nearly full.
    #if os(macOS)
    static let bottomFade: [CGFloat] = [0.80, 0.90, 0.96]
    #else
    static let bottomFade: [CGFloat] = [0.30, 0.60, 0.80]
    #endif
    let items: [NuvioMeta]
    @Binding var selectedIndex: Int
    let shouldRequestInitialFocus: Bool
    let onInitialFocusRequested: () -> Void
    /// Safe-area inset the artwork bleeds past on each side. Only the backdrop
    /// widens — the hero's frame, its text, and the focus geometry stay inside
    /// the safe area.
    var backdropBleed: CGFloat = 0
    /// The page's scroll, which the art lags behind as the rows pass over it.
    var scrollParallax: TVHomeParallax? = nil
    /// Episode lines by title id, for Continue Watching slides.
    var episodeLines: [String: String] = [:]
    /// Home's macOS caret is on the hero. There is no focus engine there to
    /// set `focusState`, so this stands in for it.
    var macIsFocused = false
    /// False while something full-screen covers Home, which stays mounted
    /// beneath it: the trailer must not play on under Details or the player.
    var allowsTrailer = true
    var onFocusChange: ((Bool) -> Void)? = nil
    let onSelect: (NuvioMeta) -> Void

    /// A trailer is playing for the current slide; auto-advance waits for it.
    @State private var isTrailerPlaying = false
    @AppStorage(SettingsKey.heroAutoScroll) private var autoScroll = false

    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @FocusState private var focusState: Bool

    private var isFocused: Bool { focusState || macIsFocused }

    private var index: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), items.count - 1)
    }

    private var activeItem: NuvioMeta? { items.indices.contains(index) ? items[index] : nil }

    /// Backdrop + scrims. Drawn as a `background` so it can be widened past the
    /// hero without changing the hero's own frame — the focus engine routes a
    /// left press off that frame, and a hero reaching x=0 sits under the
    /// collapsed sidebar.
    @ViewBuilder
    private func artLayer(_ item: NuvioMeta) -> some View {
        let background = Color.nuvioBackground(amoled: amoled, body: bodyColor)

        ZStack {
            CrossfadingBackdrop(
                url: item.backgroundUrl ?? item.posterUrl,
                placeholder: background,
                alignment: .top,
                // Pages like the iPhone carousel: the new slide pushes in.
                gridPosition: CGPoint(x: CGFloat(index), y: 0),
                parallax: true,
                pagedRow: 0,
                pageCount: items.count
            )
            .equatable()
            .overlay {
                // The same trailer, rules and settings as the background one in
                // the other layouts; nil stops it (Home covered, or off).
                HomeHeroTrailer(
                    meta: allowsTrailer ? item : nil,
                    onPlayingChange: { isTrailerPlaying = $0 }
                )
            }
            .clipped()

            LinearGradient(
                stops: [
                    .init(color: background.opacity(0.98), location: 0),
                    .init(color: background.opacity(0.88), location: 0.16),
                    .init(color: background.opacity(0.56), location: 0.34),
                    .init(color: background.opacity(0.20), location: 0.56),
                    .init(color: .clear, location: 0.72)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            LinearGradient(
                stops: [
                    // Mac: low, as Modern's, so the art and trailer show
                    // down to the text; it began a third of the way down and
                    // darkened the lower half.
                    .init(color: .clear, location: Self.bottomFade[0]),
                    .init(color: background.opacity(0.50), location: Self.bottomFade[1]),
                    .init(color: background.opacity(0.85), location: Self.bottomFade[2]),
                    .init(color: background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .padding(.horizontal, -backdropBleed)
        // The scrims move with the art, or its lower edge would show below
        // their fade as it lags behind the page.
        .modifier(TVGridHeroParallaxScroll(parallax: scrollParallax))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if activeItem != nil {
                HeroPager(index: index, count: items.count, alignment: .bottom) { slide in
                    if items.indices.contains(slide) {
                        gridHeroContent(items[slide])
                    }
                }
            }

            if items.count > 1 {
                HStack(spacing: 12) {
                    ForEach(items.indices, id: \.self) { dotIndex in
                        Capsule()
                            .fill(indicatorColor(for: dotIndex))
                            .frame(
                                width: dotIndex == index ? (isFocused ? 48 : 36) : 18,
                                height: isFocused && dotIndex == index ? 6 : 4
                            )
                    }
                }
                .animation(.easeInOut(duration: 0.30), value: index)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity)
        // Match the tall Android Grid hero. Besides giving the design the same
        // visual weight, this keeps 16:9 artwork from being vertically cropped
        // into an ultra-wide 5:1 strip where the subject disappears.
        .frame(height: 820)
        .clipped()
        // After `clipped()`, so the widened artwork isn't trimmed back to the
        // hero's frame.
        .background {
            if let activeItem { artLayer(activeItem) }
        }
        .contentShape(Rectangle())
        .focusable(true)
        .focusEffectDisabledIfAvailable()
        .focused($focusState)
        .onAppear {
            guard shouldRequestInitialFocus else { return }
            onInitialFocusRequested()
            DispatchQueue.main.async { focusState = true }
        }
        .onTapGesture {
            if let activeItem { onSelect(activeItem) }
        }
        .onMoveCommand { direction in
            switch direction {
            case .left where index > 0:
                setIndex(index - 1)
                // The sidebar sits to our left and the focus engine acts on this
                // same press, so paging back would also open the menu. Claim
                // focus again to keep the press here. At index 0 it is left
                // alone, so the first slide still exits to the menu.
                focusState = true
                DispatchQueue.main.async { focusState = true }
            case .right where items.count > 1:
                // On from the last slide to the first, as Modern's carousel does.
                setIndex((index + 1) % items.count)
            default:
                break
            }
        }
        .onChange(of: isFocused) { _, focused in
            onFocusChange?(focused)
        }
        .task(id: "\(items.map(\.id).joined(separator: "|"))|\(isFocused)|\(autoScroll)") {
            guard autoScroll, items.count > 1 else { return }
            // Android lets the initial GPU/image work settle for 20 seconds,
            // then checks for the next unfocused advance every 10 seconds.
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { return }
                if !isFocused, !isTrailerPlaying { setIndex((index + 1) % items.count) }
            }
        }
        .task(id: index) {
            HeroPageEdge.prefetch(items.map { $0.backgroundUrl ?? $0.posterUrl }, around: index)
            HeroPageEdge.prefetch(items.map(\.logoUrl), around: index, logos: true)
        }
        .onChange(of: items.count) { _, count in
            if count == 0 { selectedIndex = 0 }
            else if selectedIndex >= count { selectedIndex = count - 1 }
        }
    }

    @ViewBuilder
    private func gridHeroContent(_ item: NuvioMeta) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let logoURL = item.logoUrl, !logoURL.isEmpty {
                CachedHeroLogo(url: logoURL, title: item.name)
                    .frame(maxHeight: 88, alignment: .leading)
            } else {
                Text(item.name)
                    .font(.custom("Inter-Bold", size: 46))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }

            if let episodeLine = episodeLines[item.id] {
                Text(episodeLine)
                    .font(.custom("Inter-SemiBold", size: 22))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }

            HStack(spacing: 18) {
                if let rating = item.rating {
                    Text(String(format: "IMDb %.1f", rating))
                }
                if let year = item.year {
                    Text(String(year))
                }
            }
            .font(.custom("Inter-SemiBold", size: 21))
            .foregroundColor(.white.opacity(0.80))

            if let genres = item.genres, !genres.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(genres.prefix(3)), id: \.self) { genre in
                        Text(genre)
                            .font(.custom("Inter-Medium", size: 18))
                            .foregroundColor(.white.opacity(0.72))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            if let description = item.description, !description.isEmpty {
                Text(description)
                    .font(.custom("Inter-Regular", size: 21))
                    .foregroundColor(.white.opacity(0.72))
                    .lineLimit(2)
                    .lineSpacing(2)
            }
        }
        .frame(maxWidth: 860, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.trailing, TVLayout.rowLeading)
        .padding(.bottom, 58)
    }

    private func indicatorColor(for dotIndex: Int) -> Color {
        if dotIndex == index { return AppFocusOutline.color }
        return isFocused ? AppFocusOutline.color.opacity(0.40) : Color.white.opacity(0.30)
    }

    private func setIndex(_ newIndex: Int) {
        withAnimation(HeroPageEdge.animation) {
            selectedIndex = newIndex
        }
    }
}

private struct CachedHeroLogo: View {
    let url: String
    let title: String

    @State private var image: UIImage?
    @State private var loadedURL: String?

    init(url: String, title: String) {
        self.url = url
        self.title = title
        // Already loaded (the carousel fetches its neighbours' logos ahead):
        // drawn at once, so the logo moves with the rest of the slide.
        var cached = URL(string: url).flatMap { BackdropImageCache.shared.cachedImage(for: $0) }
        if Self.lightensDarkInk, let original = cached, let imageURL = URL(string: url) {
            // Not yet lightened: wait for the task rather than flash black.
            cached = DarkLogoInk.cachedResult(for: imageURL, original: original)
        }
        _image = State(initialValue: cached)
        _loadedURL = State(initialValue: cached == nil ? nil : url)
    }
    @State private var outgoingImage: UIImage?
    @State private var outgoingOpacity = 0.0
    @State private var imageOpacity = 1.0

    /// Black logo ink vanishes on the dark hero (`DarkLogoInk`).
    private static let lightensDarkInk = true

    private var showsLogoImage: Bool {
        image != nil || outgoingImage != nil
    }

    var body: some View {
        // Size to the logo's intrinsic aspect (capped at 520×136) instead of a
        // fixed 114pt slot. A short/wide wordmark centered in a tall frame left
        // a dead band under the title before the first catalog row; text
        // fallback must not reserve that slot either.
        Group {
            if showsLogoImage {
                ZStack(alignment: .bottomLeading) {
                    if let outgoingImage {
                        Image(uiImage: outgoingImage)
                            .resizable()
                            .scaledToFit()
                            .opacity(outgoingOpacity)
                    }
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .opacity(imageOpacity)
                            .id(loadedURL)
                    }
                }
                .frame(maxWidth: 520, maxHeight: 136, alignment: .bottomLeading)
            } else {
                Text(title)
                    .font(.custom("Inter-Bold", size: 54))
                    .lineLimit(2)
                    .foregroundColor(.white)
            }
        }
        .task(id: url) {
            guard url != loadedURL, let imageURL = URL(string: url) else {
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            guard var loaded = await BackdropImageCache.shared.image(for: imageURL) else {
                guard !Task.isCancelled else { return }
                image = nil
                loadedURL = nil
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            if Self.lightensDarkInk, let lightened = await DarkLogoInk.lightened(loaded, url: imageURL) {
                loaded = lightened
            }
            guard !Task.isCancelled else { return }
            let previousImage = image
            if previousImage != nil {
                outgoingImage = previousImage
                outgoingOpacity = 1
            }
            image = loaded
            loadedURL = url
            imageOpacity = previousImage == nil ? 1 : 0

            withAnimation(.easeInOut(duration: 0.14)) {
                imageOpacity = 1
                outgoingOpacity = 0
            }

            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, loadedURL == url else { return }
            outgoingImage = nil
            outgoingOpacity = 0
        }
    }
}

private struct TVHeroMetaLine: View {
    let meta: NuvioMeta
    /// "S1 E3 · Title" for a series in progress; replaces the type/runtime
    /// items so the line reads "S1 E3 · Title • Crime • 2026–".
    var episodeLine: String? = nil
    @AppStorage(SettingsKey.showFullDates) private var showFullDates = true

    var body: some View {
        let values = [
            episodeLine ?? meta.type.capitalized,
            meta.genres?.first,
            episodeLine == nil ? formattedRuntime : nil,
            episodeLine == nil ? releaseDate : (meta.releaseInfo ?? meta.year.map(String.init))
        ].compactMap { $0 }.filter { !$0.isEmpty }

        let badge = meta.statusBadgeLabel
        let rating = meta.rating.map { String(format: "IMDb %.1f", $0) }
        // Movies have no status badge, so their rating would sit alone on the
        // second line; ride it on the primary line right after the date instead.
        let isMovie = !meta.isSeries
        let primaryValues = isMovie ? values + [rating].compactMap { $0 } : values
        let showSecondLine = !isMovie && (badge != nil || rating != nil)
        // An empty `Text("")` still consumes a full line height and, with the
        // hero VStack spacing, opens a dead gap between the title and the first
        // catalog row (e.g. "The Chi" → "gg"). Collapse entirely when blank.
        let hasPrimary = !primaryValues.isEmpty

        if hasPrimary || showSecondLine {
            VStack(alignment: .leading, spacing: 10) {
                if hasPrimary {
                    Text(primaryValues.joined(separator: "  •  "))
                        .font(.custom("Inter-SemiBold", size: 22))
                        .foregroundColor(.white.opacity(0.66))
                        .lineLimit(1)
                }

                // Second line, like the Android hero: "[ONGOING] • IMDb 7.4".
                if showSecondLine {
                    HStack(spacing: 14) {
                        if let badge {
                            Text(badge)
                                .font(.custom("Inter-SemiBold", size: 17))
                                .foregroundColor(.white.opacity(0.88))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                                )
                        }

                        if let rating {
                            Text(badge != nil ? "•  \(rating)" : rating)
                                .font(.custom("Inter-SemiBold", size: 22))
                                .foregroundColor(.white.opacity(0.66))
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var formattedRuntime: String? {
        NuvioRuntimeDisplay.formatted(meta.runtime)
    }

    private var releaseDate: String? {
        if showFullDates, let released = meta.released, !released.isEmpty {
            return NuvioDateDisplay.formattedDate(released)
        }
        return meta.year.map(String.init)
    }
}


/// Branded loading state: the launch screen's wordmark, lit by a soft band
/// sweeping left to right on a loop.
///
/// The motion *is* the progress indicator. Home publishes rows as soon as any
/// arrive rather than waiting for a complete set, so there is no total to
/// measure against here — a climbing percentage would be invented. A sweep says
/// "working" honestly without claiming to know how far along it is.
/// The brand wordmark with a light sweep travelling across it — the app's one
/// loading animation. Splash, profile prepare and page loads all use it so a
/// cold launch is a single continuous brand moment rather than a sequence of
/// unrelated spinners.
struct BrandLoadingView: View {
    /// The splash sits alone on a full screen and needs a large mark; a page
    /// loader inside a populated layout wants a smaller one.
    var wordmarkWidth: CGFloat = 600

    /// Callers pass TV sizes (360-600pt on a 1920pt screen); a phone gets
    /// the same proportion of its own width instead of running off the edge.
    private var displayWidth: CGFloat {
        SettingsPhoneMetrics.isPhone ? min(wordmarkWidth * 0.3, 170) : wordmarkWidth
    }
    /// -1 parks the band fully left of the mark, +1 fully right.
    @State private var phase: CGFloat = -1

    var body: some View {
        wordmark
            .opacity(0.22)
            .overlay(wordmark.mask(sweepBand))
            .onAppear {
                withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }

    private var wordmark: some View {
        Image("BrandWordmark")
            .resizable()
            .scaledToFit()
            .frame(width: displayWidth)
    }

    /// Soft-edged band: the mark fades up and back down as it passes, so the
    /// brightening reads as partial rather than a hard wipe.
    private var sweepBand: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.00),
                .init(color: .white.opacity(0.35), location: 0.32),
                .init(color: .white, location: 0.50),
                .init(color: .white.opacity(0.35), location: 0.68),
                .init(color: .clear, location: 1.00),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: displayWidth)
        .offset(x: phase * displayWidth)
    }
}

/// Full-screen loading state. `focusable` keeps the tvOS focus engine from
/// looking past it to whatever is mounting underneath.
private struct TVLoadingView: View {
    var body: some View {
        BrandLoadingView(wordmarkWidth: 600)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusable(true)
    }
}

private struct TVErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Catalog failed")
                .font(.largeTitle.bold())
            Text(message)
                .font(.title3)
                .foregroundColor(.white.opacity(0.68))
            Button("Retry", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .foregroundColor(.white)
        .padding(.leading, TVLayout.contentLeading)
        .frame(maxWidth: .infinity, minHeight: 560, alignment: .leading)
        .focusable(true)
    }
}

extension Color {
    static let tvBackground = Color(red: 0.015, green: 0.015, blue: 0.018)
    static let tvCard = Color(red: 0.105, green: 0.108, blue: 0.115)
    static let tvAccent = Color(red: 0.94, green: 0.13, blue: 0.13)

    /// App body background. AMOLED forces pure black; otherwise the selected
    /// background tint (Settings → Appearance → App Background) is used.
    static func nuvioBackground(amoled: Bool, body: String = SettingsBackground.charcoal.rawValue) -> Color {
        amoled ? .black : SettingsBackground.color(for: body)
    }

    /// Builds a color from a `#RRGGBB` (or `RRGGBB`) hex string. Falls back to
    /// white for malformed input. Used by the subtitle styling swatches/preview.
    init(hex: String) {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        var value: UInt64 = 0xFFFFFF
        Scanner(string: String(raw.prefix(6))).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

extension String {
    /// Inserts a hard line break after every `n` whitespace-separated words, so
    /// long descriptions wrap at a fixed word count (hero + details on tvOS).
    func wrappedEveryNWords(_ n: Int) -> String {
        guard n > 0 else { return self }
        let words = split(whereSeparator: { $0.isWhitespace })
        guard words.count > n else { return self }

        var lines: [String] = []
        var index = 0
        while index < words.count {
            let end = Swift.min(index + n, words.count)
            lines.append(words[index..<end].joined(separator: " "))
            index += n
        }
        return lines.joined(separator: "\n")
    }
}

#if os(iOS)
/// The player's slot while shrunk: the real player at the mini bar's leading
/// end, tapping it expands. Frame changes only, so the player view and its
/// video surface stay the same throughout.
private struct PhoneMiniPlayerFrame: ViewModifier {
    let isMini: Bool
    let bottomInset: CGFloat
    let onExpand: () -> Void

    func body(content: Content) -> some View {
        let size = PhoneMiniPlayerState.videoSize
        content
            // While mini, the player takes no touches: its views still span the
            // whole slot, so they swallowed every tap meant for the app and
            // for the bar's close button. The expand overlay below stays live.
            .allowsHitTesting(!isMini)
            .frame(width: isMini ? size.width : nil, height: isMini ? size.height : nil)
            // Rounded only while mini. Full screen it must not clip at all:
            // the player draws past its frame into the safe areas.
            .clipShape(PhoneMiniPlayerClip(isMini: isMini))
            .overlay {
                if isMini {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onExpand)
                }
            }
            .padding(.leading, isMini ? 18 : 0)
            .padding(.bottom, isMini ? bottomInset + (PhoneMiniPlayerState.barHeight - size.height) / 2 : 0)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: isMini ? .bottomLeading : .center
            )
            .animation(PhoneMiniPlayerState.motion, value: isMini)
    }
}

private struct PhoneMiniPlayerClip: Shape {
    var isMini: Bool

    func path(in rect: CGRect) -> Path {
        isMini
            ? Path(roundedRect: rect, cornerRadius: 12, style: .continuous)
            : Path(rect.insetBy(dx: -4000, dy: -4000))
    }
}
#endif

#if !os(iOS)
/// The player in the corner of the app on Apple TV and the Mac.
///
/// Drawn smaller rather than laid out smaller: the player keeps its full-screen
/// size underneath, so neither engine's video surface is resized — mpv keeps
/// the size its output opened at, and would come back from a small frame
/// blurred. While small it takes no input, and on Apple TV no focus, so the
/// screen behind is browsed as usual; Play/Pause brings it back (Apple TV), as
/// does a click (Mac).
private struct TVMiniPlayerFrame: ViewModifier {
    let isMini: Bool
    let onExpand: () -> Void
    let onClose: () -> Void

    /// The player's frame and the safe area round it. On Apple TV the frame
    /// is the screen less its safe area, and the picture draws past it to the
    /// screen's edges; the corner window is the whole picture, so both count.
    @State private var layout = Layout()

    private struct Layout: Equatable {
        var size = CGSize(width: 1920, height: 1080)
        var insets = EdgeInsets()
        var pictureSize: CGSize {
            CGSize(width: size.width + insets.leading + insets.trailing,
                   height: size.height + insets.top + insets.bottom)
        }
    }

    #if os(tvOS)
    /// Top right, inside the safe area, where the system puts its own
    /// picture in picture.
    private static let anchor = UnitPoint.topTrailing
    private static let alignment = Alignment.topTrailing
    private static let inset = CGSize.zero
    #else
    private static let anchor = UnitPoint.bottomTrailing
    private static let alignment = Alignment.bottomTrailing
    private static let inset = CGSize(width: -40, height: -40)
    #endif

    /// How far past the frame the picture draws: to the screen's edges on
    /// Apple TV; nowhere on the Mac, whose player fills the canvas.
    private static func pictureOutset(of frame: CGRect) -> EdgeInsets {
        #if os(tvOS)
        let screen = UIScreen.main.bounds
        return EdgeInsets(
            top: max(0, frame.minY),
            leading: max(0, frame.minX),
            bottom: max(0, screen.height - frame.maxY),
            trailing: max(0, screen.width - frame.maxX)
        )
        #else
        return EdgeInsets()
        #endif
    }

    func body(content: Content) -> some View {
        let picture = layout.pictureSize
        let scale = PlayerMiniWindowState.size.width / max(picture.width, 1)
        // The picture's corner, outside the frame by the safe area, brought
        // back onto the frame's corner once drawn small.
        #if os(tvOS)
        let corner = CGSize(width: -layout.insets.trailing * scale, height: layout.insets.top * scale)
        #else
        let corner = CGSize(width: -layout.insets.trailing * scale, height: -layout.insets.bottom * scale)
        #endif
        let offset = CGSize(width: Self.inset.width + corner.width, height: Self.inset.height + corner.height)
        content
            .allowsHitTesting(!isMini)
            .disabled(isMini)
            // Read full size only: drawn small, the frame reads transformed.
            // The Mac's global space is its window's, scaled from the canvas,
            // so the size is the frame's own; the screen-relative frame is only
            // for the Apple TV outset.
            .onGeometryChange(for: [CGRect].self) {
                [CGRect(origin: .zero, size: $0.size), $0.frame(in: .global)]
            } action: { frames in
                guard !isMini, frames[0].width > 0, frames[0].height > 0 else { return }
                layout = Layout(size: frames[0].size, insets: Self.pictureOutset(of: frames[1]))
            }
            .clipShape(TVMiniPlayerClip(isMini: isMini, cornerRadius: 14 / scale, outset: layout.insets))
            .scaleEffect(isMini ? scale : 1, anchor: Self.anchor)
            .offset(isMini ? offset : .zero)
            .overlay(alignment: Self.alignment) {
                if isMini {
                    TVMiniPlayerChrome(onExpand: onExpand, onClose: onClose)
                        .frame(width: layout.size.width * scale, height: layout.size.height * scale)
                        .offset(offset)
                        .transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(isMini ? 0.55 : 0), radius: 24, y: 8)
    }
}

private struct TVMiniPlayerClip: Shape {
    var isMini: Bool
    var cornerRadius: CGFloat
    /// How far the picture draws past the frame (the safe area).
    var outset: EdgeInsets

    func path(in rect: CGRect) -> Path {
        // Full screen it must not clip at all: the player draws past its
        // frame, and even a square clip antialiases a hairline round it.
        guard isMini else { return Path(rect.insetBy(dx: -4000, dy: -4000)) }
        let picture = CGRect(
            x: rect.minX - outset.leading,
            y: rect.minY - outset.top,
            width: rect.width + outset.leading + outset.trailing,
            height: rect.height + outset.top + outset.bottom
        )
        return Path(roundedRect: picture, cornerRadius: cornerRadius, style: .continuous)
    }
}

/// What the corner player shows over its picture: on the Mac, a click target
/// with expand and close on hover; on Apple TV, which has no pointer, a hint.
private struct TVMiniPlayerChrome: View {
    let onExpand: () -> Void
    let onClose: () -> Void
    #if os(macOS)
    @State private var isHovering = false
    #endif

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1.5)
            #if os(macOS)
            Color.black.opacity(isHovering ? 0.28 : 0)
                .contentShape(Rectangle())
                .onTapGesture(perform: onExpand)
            if isHovering {
                HStack {
                    miniButton("arrow.up.left.and.arrow.down.right", help: "Back to full screen", action: onExpand)
                    Spacer()
                    miniButton("xmark", help: "Stop playing", action: onClose)
                }
                .padding(14)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            }
            #else
            Text(L10n.string("player_mini_hint", fallback: "Play/Pause for full screen"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.6), in: Capsule())
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            #endif
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        #if os(macOS)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        #endif
    }

    #if os(macOS)
    private func miniButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color.black.opacity(0.55)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
    #endif
}
#endif
