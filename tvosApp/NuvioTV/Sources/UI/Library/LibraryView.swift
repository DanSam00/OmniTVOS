import SwiftUI

/// Same poster geometry as the See All catalog, Grid Home, and Search. Seven
/// columns fit only because of `pageInset` — the old 80pt inset left room for six.
/// Band identifiers for the macOS keyboard model.
enum LibraryFocusBand {
    static let source = "source"
    static let controls = "controls"
    /// The Mac's downloads list: each row, then its delete button.
    static let downloads = "downloads"
    /// Folders: the back chip, then the current level's tiles.
    static let folderBack = "folders.back"
    static let folders = "folders"
    static let controlItems = ["sort", "group", "content", "watched", "genre"]
}

enum LibraryGridMetrics {
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let posterGap: CGFloat = 28
    /// Leading/trailing inset for the whole screen. With the grid's own 12pt
    /// (which keeps a focused card's 1.06 scale from clipping) this is the 48pt
    /// gutter Grid Home uses, so posters line up across the two screens.
    static let pageInset: CGFloat = 36
}

enum LibrarySourceMode: String, CaseIterable, Identifiable {
    case saved
    case cloud
    /// An IPTV provider's or Jellyfin server's own folders. Offered only
    /// when one is set up, so `LibraryView.sourceModes` adds it, not `allCases`.
    case folders
    #if os(macOS)
    /// Offline downloads. Mac only: the iPhone has its own Library, and the
    /// Apple TV keeps no storage to download into.
    case downloads
    #endif

    /// Omni (the public app) has no cloud-provider library.
    static var allCases: [LibrarySourceMode] {
        var modes: [LibrarySourceMode] = [.saved]
        #if OMNI_X
        modes.append(.cloud)
        #endif
        #if os(macOS)
        modes.append(.downloads)
        #endif
        return modes
    }

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .saved:
            return L10n.string("library_source_saved", fallback: "Saved")
        case .cloud:
            return L10n.string("library_source_cloud", fallback: "Cloud")
        case .folders:
            return L10n.string("library_source_folders", fallback: "Folders")
        #if os(macOS)
        case .downloads:
            return L10n.string("nav_downloads", fallback: "Downloads")
        #endif
        }
    }
}

public struct LibraryView: View {
    @StateObject private var viewModel: LibraryViewModel
    @StateObject private var cloudViewModel: CloudLibraryViewModel
    let onContentClick: (String, String) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    /// Opens the debrid Cloud Library screen; kept for external callers.
    var onOpenCloudLibrary: (() -> Void)? = nil
    var onPlayCloudFile: ((URL, NuvioMeta) -> Void)? = nil
    /// A title's page or the player is over the tabs. They hide the tabs
    /// rather than disable them, so this is how Folders knows.
    var isFullScreenOverlayPresented = false
    /// Bumped once a title's page has left the screen, when focus can return.
    var detailsDidDisappearGeneration: UInt = 0

    @State private var sourceMode: LibrarySourceMode = .saved
    @StateObject private var foldersModel = LibraryFoldersModel()
    @State private var foldersAvailable = LibraryFoldersModel.isAvailable
    @State private var openCloudItem: CloudItem? = nil
    @FocusState private var cloudFocusedKey: String?
    @State private var lastFocusedCloudItemID: String?
    @State private var shouldRestoreCloudFocus = false
    @State private var restoreCloudArmTask: Task<Void, Never>?
    @State private var overlayRestoreCloudItemID: String?

    #if os(macOS)
    /// macOS has no focus engine: each group is a band of items. See
    /// `MacScreenFocus`.
    @StateObject private var macFocus = MacScreenFocus("library")
    private let keyRouter = MacKeyRouter.shared
    @ObservedObject private var macTabState = MacTabState.shared
    #endif
    /// Raised to open a filter menu from the keyboard; each is consumed by the
    /// menu it belongs to. Unfenced because the menus themselves are shared.
    @State private var macOpenSort = false
    @State private var macOpenGroup = false
    @State private var macOpenContent = false
    @State private var macOpenWatched = false
    @State private var macOpenGenre = false
    @State private var macOpenFolderCountry = false
    @State private var macOpenFolderSort = false

    @FocusState private var focusedItemID: String?
    /// Last card focused in the grid, kept so returning from details (which
    /// steals focus and nils `focusedItemID`) restores that card instead of
    /// snapping back to the top of the grid.
    @State private var lastFocusedItemID: String?
    @State private var shouldRestoreFocus = false
    /// Debounced arming of the restore flag: a rapid vertical move blips
    /// `focusedItemID` to nil while the next lazy cell materializes, and
    /// arming instantly on that blip bounces focus back to the previous card.
    @State private var restoreArmTask: Task<Void, Never>?
    /// Card to actively re-focus once the Details overlay dismisses; captured
    /// when the tab view gets disabled (overlay up), consumed on re-enable.
    @State private var overlayRestoreItemID: String?
    @State private var overlayRestoreGeneration = 0
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.debridProvider) private var debridProvider = "None"
    @AppStorage(SettingsKey.debridApiKey) private var debridApiKey = ""
    @AppStorage(SettingsKey.torboxAccessToken) private var torboxAccessToken = ""
    @AppStorage(SettingsKey.premiumizeAccessToken) private var premiumizeAccessToken = ""

    init(
        viewModel: LibraryViewModel,
        store: UserDefaults = ProfileSettings.current,
        onContentClick: @escaping (String, String) -> Void,
        onLongPress: ((NuvioMeta) -> Void)? = nil,
        onOpenCloudLibrary: (() -> Void)? = nil,
        onPlayCloudFile: ((URL, NuvioMeta) -> Void)? = nil,
        isFullScreenOverlayPresented: Bool = false,
        detailsDidDisappearGeneration: UInt = 0
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        _cloudViewModel = StateObject(wrappedValue: CloudLibraryViewModel(store: store))
        self.onContentClick = onContentClick
        self.onLongPress = onLongPress
        self.onOpenCloudLibrary = onOpenCloudLibrary
        self.onPlayCloudFile = onPlayCloudFile
        self.isFullScreenOverlayPresented = isFullScreenOverlayPresented
        self.detailsDidDisappearGeneration = detailsDidDisappearGeneration
    }

    private var showsDownloads: Bool {
        #if os(macOS)
        return sourceMode == .downloads
        #else
        return false
        #endif
    }

    /// The source switch: Folders sits before Downloads, and only when there
    /// is an IPTV login or a Jellyfin server to browse.
    private var sourceModes: [LibrarySourceMode] {
        var modes = LibrarySourceMode.allCases
        if foldersAvailable {
            modes.insert(.folders, at: modes.firstIndex(where: { $0.rawValue == "downloads" }) ?? modes.endIndex)
        }
        return modes
    }

    /// Cloud Library is only reachable for the providers that expose one.
    private var cloudLibraryAvailable: Bool {
        cloudViewModel.isAvailable
    }
    
    public var body: some View {
        ZStack(alignment: .top) {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                Text(L10n.string("library_title", fallback: "Library"))
                    .font(.system(size: 46, weight: .bold))
                    .foregroundColor(.white)
                    #if os(macOS)
                    .macMenuAlignedHeader(containerLeading: LibraryGridMetrics.pageInset)
                    #endif

                // Source switch: Saved | Cloud
                HStack(spacing: 16) {
                    ForEach(sourceModes) { mode in
                        SourceModeChip(
                            title: mode.localizedTitle,
                            isSelected: sourceMode == mode,
                            macIsFocused: macIsFocused(LibraryFocusBand.source, mode.rawValue)
                        ) {
                            if sourceMode != mode {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    sourceMode = mode
                                }
                                if mode == .cloud {
                                    Task { await cloudViewModel.load() }
                                }
                            }
                        }
                    }
                }
                .disabled(overlayRestoreItemID != nil || overlayRestoreCloudItemID != nil || foldersModel.restoringID != nil)

                // Controls row (Dynamic based on Saved vs Cloud; none for Folders or Downloads)
                if sourceMode == .saved || sourceMode == .cloud {
                HStack(spacing: 16) {
                    if sourceMode == .saved {
                        FilterMenu(
                            label: "\(L10n.string("library_filter_sort", fallback: "Sort")): \(viewModel.sortOption.localizedTitle)",
                            options: LibraryViewModel.SortOption.allCases.map { option in
                                FilterOption(option.localizedTitle, isSelected: viewModel.sortOption == option) {
                                    viewModel.sortOption = option
                                }
                            },
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "sort"),
                            macOpen: $macOpenSort
                        )

                        FilterMenu(
                            label: "\(L10n.string("tvos_library_group", fallback: "Group")): \(viewModel.groupOption.localizedTitle)",
                            options: LibraryViewModel.GroupOption.allCases.map { option in
                                FilterOption(option.localizedTitle, isSelected: viewModel.groupOption == option) {
                                    viewModel.groupOption = option
                                }
                            },
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "group"),
                            macOpen: $macOpenGroup
                        )

                        FilterMenu(
                            label: "\(L10n.string("tvos_library_content", fallback: "Content")): \(selectedTypeLabel)",
                            options: contentTypeOptions,
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "content"),
                            macOpen: $macOpenContent
                        )

                        FilterMenu(
                            label: "\(L10n.string("library_filter_watched_label", fallback: "Watched")): \(viewModel.watchedFilter.localizedTitle)",
                            options: LibraryViewModel.WatchedFilter.allCases.map { option in
                                FilterOption(option.localizedTitle, isSelected: viewModel.watchedFilter == option) {
                                    viewModel.watchedFilter = option
                                }
                            },
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "watched"),
                            macOpen: $macOpenWatched
                        )

                        FilterMenu(
                            label: "\(L10n.string("library_filter_genre", fallback: "Genre")): \(viewModel.genreFilter ?? L10n.string("library_type_all", fallback: "All"))",
                            options: genreOptions,
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "genre"),
                            macOpen: $macOpenGenre
                        )
                    } else {
                        // Cloud filters: Select provider & Select type
                        FilterMenu(
                            label: "\(L10n.string("cloud_library_select_provider", fallback: "Select provider")): \(cloudSelectedProviderLabel)",
                            options: cloudProviderOptions
                        )

                        FilterMenu(
                            label: "\(L10n.string("cloud_library_select_type", fallback: "Select type")): \(cloudSelectedTypeLabel)",
                            options: cloudTypeOptions
                        )
                    }
                }
                .disabled(overlayRestoreItemID != nil || overlayRestoreCloudItemID != nil)
                .zIndex(1)
                }

                if sourceMode == .folders {
                    // Folders: cards or a list, the order inside, and the
                    // country when the folders name more than one.
                    HStack(spacing: 16) {
                        FolderViewSwitch(
                            mode: $foldersModel.viewMode,
                            macFocusedItem: macFocusedControl
                        )
                        FilterMenu(
                            label: "\(L10n.string("library_filter_sort", fallback: "Sort")): \(foldersModel.sort.title)",
                            options: FolderSortOrder.allCases.map { order in
                                FilterOption(order.title, isSelected: foldersModel.sort == order) {
                                    foldersModel.sort = order
                                }
                            },
                            macIsFocused: macIsFocused(LibraryFocusBand.controls, "folderSort"),
                            macOpen: $macOpenFolderSort
                        )
                        if let regions = foldersModel.regionChoices {
                            FilterMenu(
                                label: "Country: \(foldersModel.activeRegion ?? "All")",
                                options: [FilterOption("All Countries", isSelected: foldersModel.activeRegion == nil) {
                                    foldersModel.region = nil
                                }] + regions.map { region in
                                    FilterOption(region, isSelected: foldersModel.activeRegion == region) {
                                        foldersModel.region = region
                                    }
                                },
                                macIsFocused: macIsFocused(LibraryFocusBand.controls, "folderCountry"),
                                macOpen: $macOpenFolderCountry
                            )
                        }
                    }
                    .disabled(foldersModel.restoringID != nil)
                    .zIndex(1)
                }

                if sourceMode == .saved {
                    savedContent
                } else if sourceMode == .folders {
                    LibraryFoldersView(
                        model: foldersModel,
                        gridColumns: gridColumns,
                        macFocusedID: macFoldersFocusedID,
                        isOverlayPresented: isFullScreenOverlayPresented,
                        overlayClosedGeneration: detailsDidDisappearGeneration,
                        onOpen: onContentClick
                    )
                } else if showsDownloads {
                    #if os(macOS)
                    MacDownloadsList(
                        focusedRowID: macDownloadFocus?.rowID,
                        focusOnDelete: macDownloadFocus?.onDelete ?? false,
                        onOpen: onContentClick
                    )
                    #endif
                } else {
                    cloudContent
                }
            }
            .padding(.horizontal, LibraryGridMetrics.pageInset)
            #if os(macOS)
            // Matches the menu's own top inset, so the title's centred frame
            // lines the two up exactly.
            .padding(.top, MacMenuMetrics.edgeTop)
            #else
            .padding(.top, 56)
            #endif
            .ignoresSafeArea(edges: .bottom)
        }
        .onExitCommand {
            if openCloudItem != nil {
                closeCloudItem()
            }
        }
        // An IPTV login or Jellyfin server added or removed: Folders appears,
        // goes, or starts again from the top.
        .onReceive(NotificationCenter.default.publisher(for: IPTVSourceStore.changedNotification)) { _ in
            refreshFolders()
        }
        .onReceive(NotificationCenter.default.publisher(for: JellyfinServerStore.changedNotification)) { _ in
            refreshFolders()
        }
        .onChange(of: focusedItemID) { _, newValue in
            if let newValue {
                restoreArmTask?.cancel()
                lastFocusedItemID = newValue
                shouldRestoreFocus = false
                // Restoration complete -- lift the focus restriction.
                if isEnabled, newValue == overlayRestoreItemID { overlayRestoreItemID = nil }
            } else if lastFocusedItemID != nil {
                scheduleRestoreArm()
            }
        }
        .onChange(of: cloudFocusedKey) { _, newValue in
            if let newValue {
                restoreCloudArmTask?.cancel()
                lastFocusedCloudItemID = newValue
                shouldRestoreCloudFocus = false
                if isEnabled, newValue == overlayRestoreCloudItemID { overlayRestoreCloudItemID = nil }
            } else if lastFocusedCloudItemID != nil {
                scheduleRestoreCloudArm()
            }
        }
        // Overlay dismissal re-places focus geometrically without consulting
        // `defaultFocus`. While `overlayRestoreItemID` / `overlayRestoreCloudItemID`
        // is set every other card is unfocusable, so the engine can only land back
        // on the saved item -- no scroll-to-top flash.
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                overlayRestoreGeneration &+= 1
                overlayRestoreItemID = focusedItemID ?? lastFocusedItemID
                overlayRestoreCloudItemID = cloudFocusedKey ?? lastFocusedCloudItemID
            } else {
                if let target = overlayRestoreItemID {
                    restoreOverlayFocus(to: target, generation: overlayRestoreGeneration)
                }
                if let cloudTarget = overlayRestoreCloudItemID {
                    restoreCloudOverlayFocus(to: cloudTarget, generation: overlayRestoreGeneration)
                }
            }
        }
        .task {
            await viewModel.refreshSelectedLibrary()
            if cloudViewModel.isAvailable {
                await cloudViewModel.load()
            }
        }
        #if os(macOS)
        .onAppear {
            macFocus.update(macBands)
            macFocus.syncClaim(isCurrent: macTabState.current == .library)
        }
        .onDisappear { macFocus.release() }
        .environment(\.macScreenOwner, "library")
        .onChange(of: macTabState.current, initial: true) { _, tab in
            macFocus.update(macBands)
            macFocus.syncClaim(isCurrent: tab == .library)
        }
        // The titles themselves, not just the groups: Content, Watched and Genre
        // narrow a group without renaming it, and the caret then walked the
        // hidden titles. Covers sorting, grouping and removals as well.
        .onChange(of: viewModel.sortedAndGroupedItems.mapValues { $0.map(\.id) }) { _, _ in
            macFocus.update(macBands)
        }
        // The Saved/Cloud switch swaps the whole list out from under the caret.
        .onChange(of: sourceMode) { _, _ in macFocus.update(macBands) }
        // Downloads added, finished or deleted: the list's rows change. Only
        // the set of rows matters here, not every progress tick.
        .onReceive(DownloadManager.shared.$records.map { Set($0.keys) }.removeDuplicates()) { _ in
            macFocus.update(macBands)
        }
        .onReceive(keyRouter.presses.map(Optional.some)) { press in
            guard let press else { return }
            // Escape steps back up the folders; the caret model leaves it to us.
            if press.key == .back, sourceMode == .folders, !foldersModel.isRoot, macFocus.isFront {
                foldersModel.pop()
                return
            }
            macFocus.handle(press.key, activate: macActivate)
        }
        .onChange(of: foldersModel.tiles?.map(\.id)) { _, _ in macFocus.update(macBands) }
        .onChange(of: foldersModel.path) { _, _ in macFocus.update(macBands) }
        .onChange(of: foldersModel.regionChoices) { _, _ in macFocus.update(macBands) }
        // Tiles and List lay the same folders out differently: the caret's
        // columns have to change with them, or Left/Right kept moving as a
        // list (or Up/Down as a grid) after a switch.
        .onChange(of: foldersModel.viewMode) { _, _ in macFocus.update(macBands) }
        .onChange(of: foldersAvailable) { _, _ in macFocus.update(macBands) }
        .onChange(of: foldersModel.focusRequest) { _, request in
            guard let request, sourceMode == .folders else { return }
            macFocus.update(macBands)
            macFocus.focus(band: LibraryFocusBand.folders, item: request.tileID)
        }
        #endif
    }

    private func refreshFolders() {
        foldersAvailable = LibraryFoldersModel.isAvailable
        foldersModel.reset()
        if !foldersAvailable, sourceMode == .folders {
            sourceMode = .saved
        } else if sourceMode == .folders {
            Task { await foldersModel.loadIfNeeded() }
        }
    }

    /// Where the Mac's caret is among the folders; nil on tvOS.
    private var macFoldersFocusedID: String? {
        #if os(macOS)
        guard macFocus.bandID == LibraryFocusBand.folderBack || macFocus.bandID == LibraryFocusBand.folders else { return nil }
        return macFocus.itemID
        #else
        return nil
        #endif
    }

    private var cloudSelectedProviderLabel: String {
        if let id = cloudViewModel.selectedProviderId,
           let prov = cloudViewModel.availableProviders.first(where: { $0.id == id }) {
            return prov.displayName
        }
        return L10n.string("cloud_library_provider_all", fallback: L10n.string("library_type_all", fallback: "All"))
    }

    private var cloudSelectedTypeLabel: String {
        if let type = cloudViewModel.selectedType {
            return type.localizedTitle
        }
        return L10n.string("cloud_library_type_all", fallback: L10n.string("library_type_all", fallback: "All"))
    }

    private var savedContent: some View {
        #if os(macOS)
        // The highlight is a plain value, so it lands on cards below the fold
        // that the viewport never follows.
        ScrollViewReader { proxy in
            savedScrollView
                .onChange(of: macFocus.itemID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
        }
        #else
        savedScrollView
        #endif
    }

    private var savedScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(viewModel.sortedAndGroupedItems.keys.sorted(), id: \.self) { group in
                    if viewModel.groupOption != .none {
                        Text(group.capitalized)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    LazyVGrid(columns: gridColumns, alignment: .leading, spacing: LibraryGridMetrics.posterGap) {
                        ForEach(viewModel.sortedAndGroupedItems[group] ?? [], id: \.id) { item in
                            LibraryItemButton(
                                item: item,
                                externalFocus: $focusedItemID,
                                retainFocusAppearance: overlayRestoreItemID == item.id,
                                macIsFocused: macIsFocused(group, item.id),
                                onLongPress: onLongPress.map { cb in { cb(item.asNuvioMeta) } }
                            ) {
                                overlayRestoreItemID = item.id
                                lastFocusedItemID = item.id
                                onContentClick(item.id, item.contentType)
                            }
                            .disabled(overlayRestoreItemID != nil && overlayRestoreItemID != item.id)
                            .id(item.id)
                        }
                    }
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 12)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
        .defaultFocusIfAvailable($focusedItemID, shouldRestoreFocus ? lastFocusedItemID : nil)
    }

    @ViewBuilder
    private var cloudContent: some View {
        if cloudViewModel.isLoading && cloudViewModel.items.isEmpty {
            centeredMessage {
                BrandLoadingView(wordmarkWidth: 360)
            }
        } else if let openItem = openCloudItem {
            cloudFileList(for: openItem)
        } else if !cloudViewModel.isAvailable {
            centeredMessage {
                VStack(spacing: 16) {
                    Image(systemName: "cloud.slash")
                        .font(.system(size: 56))
                        .foregroundColor(.white.opacity(0.4))
                    Text(L10n.string("cloud_library_connect_title", fallback: "No cloud account connected"))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                    Text(L10n.string("cloud_library_connect_message", fallback: "Connect an account in Connected Services settings to browse playable files from your cloud library."))
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 600)
                }
            }
        } else if let error = cloudViewModel.errorMessage, cloudViewModel.items.isEmpty {
            centeredMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 56))
                        .foregroundColor(.white.opacity(0.4))
                    Text(error)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 600)
                }
            }
        } else if cloudViewModel.filteredItems.isEmpty {
            centeredMessage {
                VStack(spacing: 16) {
                    Image(systemName: "tray")
                        .font(.system(size: 56))
                        .foregroundColor(.white.opacity(0.4))
                    Text(cloudViewModel.errorMessage ?? L10n.string("cloud_library_empty_title", fallback: "Nothing here yet"))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                    Text(L10n.string("cloud_library_empty_message", fallback: "No playable cloud files match the current filters."))
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 600)
                }
            }
        } else {
            cloudItemList
        }
    }

    private var cloudItemList: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(cloudViewModel.filteredItems, id: \.stableKey) { item in
                    CloudRow(
                        title: item.name,
                        subtitle: cloudItemSubtitle(for: item),
                        externalFocus: $cloudFocusedKey,
                        focusId: item.stableKey,
                        retainFocusAppearance: overlayRestoreCloudItemID == item.stableKey,
                        isBusy: false
                    ) {
                        overlayRestoreCloudItemID = item.stableKey
                        lastFocusedCloudItemID = item.stableKey
                        openCloudItemEntry(item)
                    }
                    .disabled(overlayRestoreCloudItemID != nil && overlayRestoreCloudItemID != item.stableKey)
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 24)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
        .defaultFocusIfAvailable($cloudFocusedKey, lastFocusedCloudItemID ?? cloudViewModel.filteredItems.first?.stableKey)
    }

    private func cloudFileList(for item: CloudItem) -> some View {
        let defaultFileKey = item.playableFiles.first.map { "\(item.stableKey):\($0.id)" }
        return ScrollView {
            LazyVStack(spacing: 16) {
                HStack {
                    Button {
                        closeCloudItem()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 20, weight: .semibold))
                            Text(item.name)
                                .font(.system(size: 24, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .frame(height: 52)
                        .modifier(GlassChipBackground(filled: false))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focusEffectDisabledIfAvailable()
                    Spacer()
                }
                .padding(.bottom, 8)

                ForEach(item.playableFiles) { file in
                    let key = "\(item.stableKey):\(file.id)"
                    CloudRow(
                        title: file.name,
                        subtitle: CloudLibraryView.sizeText(file.sizeBytes),
                        externalFocus: $cloudFocusedKey,
                        focusId: key,
                        retainFocusAppearance: overlayRestoreCloudItemID == key,
                        isBusy: cloudViewModel.resolvingKey == key
                    ) {
                        overlayRestoreCloudItemID = key
                        lastFocusedCloudItemID = key
                        cloudViewModel.play(item: item, file: file) { url, meta in
                            onPlayCloudFile?(url, meta)
                        }
                    }
                    .disabled(overlayRestoreCloudItemID != nil && overlayRestoreCloudItemID != key)
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 24)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
        .defaultFocusIfAvailable($cloudFocusedKey, lastFocusedCloudItemID ?? defaultFileKey)
    }

    private func cloudItemSubtitle(for item: CloudItem) -> String {
        var parts: [String] = []
        let count = item.playableFiles.count
        if count > 1 { parts.append("\(count) files") }
        if let size = CloudLibraryView.sizeText(item.sizeBytes) { parts.append(size) }
        if let status = item.status, !status.isEmpty { parts.append(status.capitalized) }
        return parts.joined(separator: "  ·  ")
    }

    private func centeredMessage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openCloudItemEntry(_ item: CloudItem) {
        let playable = item.playableFiles
        if playable.count == 1 {
            cloudViewModel.play(item: item, file: playable[0]) { url, meta in
                onPlayCloudFile?(url, meta)
            }
        } else if !playable.isEmpty {
            openCloudItem = item
            let firstKey = "\(item.stableKey):\(playable[0].id)"
            overlayRestoreCloudItemID = firstKey
            lastFocusedCloudItemID = firstKey
            shouldRestoreCloudFocus = true
            cloudFocusedKey = firstKey
            for delay in [0.05, 0.15, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if openCloudItem?.stableKey == item.stableKey {
                        cloudFocusedKey = firstKey
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if overlayRestoreCloudItemID == firstKey {
                    overlayRestoreCloudItemID = nil
                }
            }
        }
    }

    private func closeCloudItem() {
        let key = openCloudItem?.stableKey
        openCloudItem = nil
        if let key {
            overlayRestoreCloudItemID = key
            lastFocusedCloudItemID = key
            shouldRestoreCloudFocus = true
            cloudFocusedKey = key
            for delay in [0.05, 0.15, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if openCloudItem == nil {
                        cloudFocusedKey = key
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if overlayRestoreCloudItemID == key {
                    overlayRestoreCloudItemID = nil
                }
            }
        }
    }

    /// Arms the restore flag only after focus has stayed off the cards long
    /// enough that the nil is a real departure (menu/tab) instead of the
    /// one-frame blip of a rapid vertical move between lazy cells.
    private func scheduleRestoreArm() {
        guard lastFocusedItemID != nil, focusedItemID == nil else { return }
        restoreArmTask?.cancel()
        restoreArmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, focusedItemID == nil else { return }
            shouldRestoreFocus = true
        }
    }

    private func scheduleRestoreCloudArm() {
        guard lastFocusedCloudItemID != nil, cloudFocusedKey == nil else { return }
        restoreCloudArmTask?.cancel()
        restoreCloudArmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, cloudFocusedKey == nil else { return }
            shouldRestoreCloudFocus = true
        }
    }

    private func restoreOverlayFocus(to target: String, generation: Int) {
        for delay in [0.12, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if overlayRestoreGeneration == generation, overlayRestoreItemID == target {
                    focusedItemID = target
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if overlayRestoreGeneration == generation, overlayRestoreItemID == target {
                overlayRestoreItemID = nil
            }
        }
    }

    private func restoreCloudOverlayFocus(to target: String, generation: Int) {
        for delay in [0.12, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if overlayRestoreGeneration == generation, overlayRestoreCloudItemID == target {
                    cloudFocusedKey = target
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if overlayRestoreGeneration == generation, overlayRestoreCloudItemID == target {
                overlayRestoreCloudItemID = nil
            }
        }
    }

    /// The three filter lists that carry an "All" entry ahead of the values.

    private var contentTypeOptions: [FilterOption] {
        let all = FilterOption(
            L10n.string("library_type_all", fallback: "All"),
            isSelected: viewModel.contentTypeFilter == nil
        ) {
            viewModel.contentTypeFilter = nil
        }
        return [all] + viewModel.availableContentTypes.map { type in
            FilterOption(viewModel.typeLabel(type), isSelected: viewModel.contentTypeFilter == type) {
                viewModel.contentTypeFilter = type
            }
        }
    }

    private var genreOptions: [FilterOption] {
        let all = FilterOption(
            L10n.string("library_type_all", fallback: "All"),
            isSelected: viewModel.genreFilter == nil
        ) {
            viewModel.genreFilter = nil
        }
        return [all] + viewModel.availableGenres.map { genre in
            FilterOption(genre, isSelected: viewModel.genreFilter == genre) {
                viewModel.genreFilter = genre
            }
        }
    }

    private var cloudProviderOptions: [FilterOption] {
        let all = FilterOption(
            L10n.string("cloud_library_provider_all", fallback: L10n.string("library_type_all", fallback: "All")),
            isSelected: cloudViewModel.selectedProviderId == nil
        ) {
            cloudViewModel.selectedProviderId = nil
        }
        return [all] + cloudViewModel.availableProviders.map { provider in
            FilterOption(provider.displayName, isSelected: cloudViewModel.selectedProviderId == provider.id) {
                cloudViewModel.selectedProviderId = provider.id
            }
        }
    }

    private var cloudTypeOptions: [FilterOption] {
        let all = FilterOption(
            L10n.string("cloud_library_type_all", fallback: L10n.string("library_type_all", fallback: "All")),
            isSelected: cloudViewModel.selectedType == nil
        ) {
            cloudViewModel.selectedType = nil
        }
        return [all] + cloudViewModel.availableTypes.map { type in
            FilterOption(type.localizedTitle, isSelected: cloudViewModel.selectedType == type) {
                cloudViewModel.selectedType = type
            }
        }
    }

    /// True when the macOS highlight is on this item; always false on tvOS,
    /// where the focus engine drives the same appearance.
    /// The control the Mac's caret is on in the controls row, if any.
    private var macFocusedControl: String? {
        #if os(macOS)
        return macFocus.bandID == LibraryFocusBand.controls ? macFocus.itemID : nil
        #else
        return nil
        #endif
    }

    private func macIsFocused(_ group: String, _ item: String) -> Bool {
        #if os(macOS)
        return macFocus.isFocused(group, item)
        #else
        return false
        #endif
    }

    #if os(macOS)
    /// One band per group. The groups are separate grids on screen, so a flat
    /// index would step across a short final row into the wrong place.
    private var macBands: [MacFocusBand] {
        var bands = [MacFocusBand(
            id: LibraryFocusBand.source,
            items: sourceModes.map(\.rawValue)
        )]
        if sourceMode == .folders {
            bands.append(MacFocusBand(
                id: LibraryFocusBand.controls,
                items: FolderViewMode.allCases.map(FolderViewSwitch.macItemID(for:)) + ["folderSort"]
                    + (foldersModel.regionChoices == nil ? [] : ["folderCountry"])
            ))
            if !foldersModel.isRoot {
                bands.append(MacFocusBand(id: LibraryFocusBand.folderBack, items: [LibraryFoldersModel.backID]))
            }
            bands.append(MacFocusBand(
                id: LibraryFocusBand.folders,
                items: (foldersModel.tiles ?? []).map(\.id),
                columns: foldersModel.usesGrid
                    ? (foldersModel.holdsTitles ? macFolderTitleColumns : LibraryFoldersModel.folderTileColumns)
                    : 1
            ))
            return bands
        }
        if sourceMode == .downloads {
            bands.append(MacFocusBand(
                id: LibraryFocusBand.downloads,
                items: MacDownloadsList.rows.flatMap { [$0.id, $0.id + MacDownloadsList.deleteSuffix] },
                columns: 2
            ))
            return bands
        }
        guard sourceMode == .saved else { return bands }
        bands.append(MacFocusBand(
            id: LibraryFocusBand.controls,
            items: LibraryFocusBand.controlItems
        ))
        bands += viewModel.sortedAndGroupedItems.keys.sorted().map { group in
            MacFocusBand(
                id: group,
                items: (viewModel.sortedAndGroupedItems[group] ?? []).map(\.id),
                columns: macGridColumns
            )
        }
        return bands
    }

    /// A folder's titles are sized by Settings' card size, so their grid
    /// has its own column count.
    private var macFolderTitleColumns: Int {
        let available = MacTVCanvas<EmptyView>.canvasSize.width - LibraryGridMetrics.pageInset * 2 - 24
        let step = LibraryFoldersModel.titleCardSize.width + LibraryGridMetrics.posterGap
        return max(Int((available + LibraryGridMetrics.posterGap) / step), 1)
    }

    /// The grid is `.adaptive`, so the column count follows the width the
    /// canvas actually gives it rather than a constant.
    private var macGridColumns: Int {
        // `MacTVCanvas` is generic over its content, so the static needs a
        // concrete parameter to name the canvas the app actually renders on.
        let available = MacTVCanvas<EmptyView>.canvasSize.width
            - LibraryGridMetrics.pageInset * 2
            - 24
        let step = LibraryGridMetrics.posterWidth + LibraryGridMetrics.posterGap
        return max(Int((available + LibraryGridMetrics.posterGap) / step), 1)
    }

    /// Where the caret is in the downloads list, if it is there.
    private var macDownloadFocus: (rowID: String, onDelete: Bool)? {
        guard macFocus.bandID == LibraryFocusBand.downloads, let item = macFocus.itemID else { return nil }
        if item.hasSuffix(MacDownloadsList.deleteSuffix) {
            return (String(item.dropLast(MacDownloadsList.deleteSuffix.count)), true)
        }
        return (item, false)
    }

    private func macActivate(group: String, item: String) {
        switch group {
        case LibraryFocusBand.downloads:
            let onDelete = item.hasSuffix(MacDownloadsList.deleteSuffix)
            let id = onDelete ? String(item.dropLast(MacDownloadsList.deleteSuffix.count)) : item
            guard let record = MacDownloadsList.rows.first(where: { $0.id == id }) else { return }
            if onDelete {
                DownloadManager.shared.delete(record.contentId)
            } else {
                MacDownloadsList.activate(record, onOpen: onContentClick)
            }
            return
        case LibraryFocusBand.folderBack:
            foldersModel.pop()
            return
        case LibraryFocusBand.folders:
            if let open = foldersModel.activate(item) {
                onContentClick(open.contentID, open.type)
            }
            return
        case LibraryFocusBand.source:
            guard let mode = LibrarySourceMode(rawValue: item) else { return }
            withAnimation(.easeInOut(duration: 0.2)) { sourceMode = mode }
            if mode == .cloud { Task { await cloudViewModel.load() } }
            return
        case LibraryFocusBand.controls:
            // Each menu watches its own flag and clears it once opened.
            switch item {
            case "sort": macOpenSort = true
            case "group": macOpenGroup = true
            case "content": macOpenContent = true
            case "watched": macOpenWatched = true
            case "folderSort": macOpenFolderSort = true
            case "folderCountry": macOpenFolderCountry = true
            case let id where id.hasPrefix("folderView."):
                if let mode = FolderViewMode.allCases.first(where: { FolderViewSwitch.macItemID(for: $0) == id }) {
                    foldersModel.viewMode = mode
                }
            default: macOpenGenre = true
            }
            return
        default:
            break
        }
        guard let match = (viewModel.sortedAndGroupedItems[group] ?? [])
            .first(where: { $0.id == item })
        else { return }
        overlayRestoreItemID = match.id
        lastFocusedItemID = match.id
        onContentClick(match.id, match.contentType)
    }
    #endif

    private var gridColumns: [GridItem] {
        [GridItem(
            .adaptive(minimum: LibraryGridMetrics.posterWidth, maximum: LibraryGridMetrics.posterWidth),
            spacing: LibraryGridMetrics.posterGap,
            alignment: .top
        )]
    }

    private var selectedTypeLabel: String {
        guard let type = viewModel.contentTypeFilter else {
            return L10n.string("library_type_all", fallback: "All")
        }
        return viewModel.typeLabel(type)
    }
}

struct LibraryItemButton: View {
    let item: StremioMeta
    var externalFocus: FocusState<String?>.Binding? = nil
    var retainFocusAppearance = false
    /// Driven by `MacGridFocus`, since macOS has no focus engine to set
    /// `isFocused` and a focus binding is not a render dependency.
    var macIsFocused = false
    var onLongPress: (() -> Void)? = nil
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                CachedPosterArtwork(
                    urlString: item.poster,
                    width: LibraryGridMetrics.posterWidth,
                    height: LibraryGridMetrics.posterHeight,
                    maximumWidth: LibraryGridMetrics.posterWidth
                ) {
                    ZStack {
                        Rectangle()
                            .fill(Color.white.opacity(0.07))
                        Image(systemName: item.contentType == "series" ? "tv" : "film")
                            .font(.system(size: 40))
                            .foregroundColor(.white.opacity(0.25))
                    }
                }
                .frame(width: LibraryGridMetrics.posterWidth, height: LibraryGridMetrics.posterHeight)
                .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
                .modifier(
                    LiquidGlassCardModifier(
                        cornerRadius: cardCornerRadius,
                        isFocused: showsFocusedAppearance,
                        isEnabled: liquidGlassCards
                    )
                )
                .overlay(alignment: .topTrailing) {
                    WatchedCheckmarkBadge(metaId: item.id, type: item.contentType)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                        .stroke(showsFocusedAppearance ? focusBorderColor : Color.clear, lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width)
                )
                .shadow(color: .black.opacity(showsFocusedAppearance ? 0.5 : 0.2), radius: showsFocusedAppearance ? 16 : 6)
                
                if posterLabels {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(showsFocusedAppearance ? .white : .white.opacity(0.78))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                    .frame(width: LibraryGridMetrics.posterWidth, alignment: .leading)
                }
            }
            .scaleEffect(showsFocusedAppearance ? 1.06 : 1.0)
        }
        .buttonStyle(PosterCardButtonStyle())
        .nuvioFocusable()
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: item.id))
        .focusEffectDisabledIfAvailable()
        .titleActionsContextMenu(
            meta: item.asNuvioMeta,
            onOpenDetails: action,
            macIsFocused: macIsFocused
        )
        .animation(smoothFocus ? .spring(response: 0.28, dampingFraction: 0.75) : nil, value: showsFocusedAppearance)
        .zIndex(showsFocusedAppearance ? 1 : 0)
    }

    private var subtitle: String {
        let typeLabel = item.contentType == "series"
            ? L10n.string("type_series", fallback: "Series")
            : L10n.string("type_movie", fallback: "Movie")
        var parts = [typeLabel]
        if let year = item.year { parts.append(String(year)) }
        if let rating = item.imdbRating.flatMap(Double.init), rating > 0 {
            parts.append(String(format: "★ %.1f", rating))
        }
        return parts.joined(separator: "  ·  ")
    }

    private var focusBorderColor: Color {
        AppFocusOutline.color
    }

    private var showsFocusedAppearance: Bool {
        #if os(macOS)
        return macIsFocused || retainFocusAppearance
        #else
        return isFocused || retainFocusAppearance
        #endif
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }
}

extension StremioMeta {
    /// Minimal NuvioMeta for the quick-actions menu (title + library/watched
    /// toggles key off id/type/name; the richer fields aren't needed here).
    var asNuvioMeta: NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: poster,
            backgroundUrl: background,
            logoUrl: logo,
            imdbId: id.hasPrefix("tt") ? id : nil,
            tmdbId: nil,
            type: contentType,
            year: year.map(Int.init),
            genres: genres,
            rating: imdbRating.flatMap(Double.init),
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }
}

struct SourceModeChip: View {
    let title: String
    let isSelected: Bool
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
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(isSelected || showsFocus ? .black : .white.opacity(0.9))
                .padding(.horizontal, 32)
                .frame(height: 60)
                .modifier(GlassChipBackground(filled: isSelected || showsFocus))
                .overlay(
                    Capsule()
                        .strokeBorder(showsFocus ? AppFocusOutline.color : .clear, lineWidth: showsFocus ? AppFocusOutline.width : 0)
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .nuvioFocusable()
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(focused ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}
