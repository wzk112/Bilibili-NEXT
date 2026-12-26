import SwiftUI

/// Read this view's window, not the keyboard-reduced SwiftUI proposal or another scene.
struct MobileWindowSizeReader: UIViewRepresentable {
  var changed: (CGSize) -> Void
  func makeUIView(context: Context) -> SizeView {
    let view = SizeView()
    view.changed = changed
    view.isUserInteractionEnabled = false
    return view
  }
  func updateUIView(_ view: SizeView, context: Context) { view.changed = changed }
  final class SizeView: UIView {
    var changed: ((CGSize) -> Void)?
    private var reported = CGSize.zero
    override func didMoveToWindow() { super.didMoveToWindow(); report() }
    override func layoutSubviews() { super.layoutSubviews(); report() }
    private func report() {
      guard let size = window?.bounds.size, size != reported else { return }
      reported = size
      DispatchQueue.main.async { [weak self] in self?.changed?(size) }
    }
  }
}

private struct ColumnNavigationKey: EnvironmentKey {
  static let defaultValue = false
}
extension EnvironmentValues {
  var columnNavigation: Bool {
    get { self[ColumnNavigationKey.self] }
    set { self[ColumnNavigationKey.self] = newValue }
  }
}

struct TabletSearchField: View {
  @Binding var text: String
  @FocusState.Binding var focused: Bool
  let submit: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("搜索视频或粘贴 BV 号", text: $text)
        .focused($focused)
        .submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
        .onSubmit(submit).accessibilityIdentifier("tablet-search")
    }.padding(.horizontal, 14).frame(minHeight: 44)
      .background(.thinMaterial, in: .capsule).frame(maxWidth: 520)
  }
}

/// Keep the browser actions in the player's own bar instead of stacking two bars.
struct TabletPlayerToolbar: ToolbarContent {
  let search: TabletSearchField
  let width: CGFloat
  let showSidebar: () -> Void
  let showSettings: () -> Void
  @State private var showSearch = false
  var body: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Button(action: showSidebar) { Image(systemName: "sidebar.left") }
        .accessibilityLabel("显示侧栏").accessibilityIdentifier("tablet-sidebar-toggle")
    }
    if width >= 560 {
      ToolbarItem(placement: .principal) {
        search.frame(width: min(520, width - 360))
      }
    } else {
      // A narrow system bar can discard the principal item when the
      // window controls and the player's navigation buttons compete for space.
      ToolbarItem(placement: .topBarTrailing) {
        Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
          .accessibilityLabel("搜索").accessibilityIdentifier("tablet-player-search")
          .popover(isPresented: $showSearch) {
            search.frame(width: 280).padding()
              .onAppear { search.focused = true }
              .onSubmit { showSearch = false }
              .presentationCompactAdaptation(.popover)
          }
      }
    }
    ToolbarItem(placement: .topBarTrailing) {
      Button(action: showSettings) { Image(systemName: "gearshape") }
        .accessibilityLabel("设置").accessibilityIdentifier("tablet-settings")
    }
  }
}

private enum TabletDestination: String, CaseIterable, Identifiable {
  case recommend = "推荐"
  case popular = "热门"
  case regions = "分区"
  case live = "直播", bangumi = "追番", cinema = "影视"
  case dynamic = "关注动态"
  case messages = "消息"
  case history = "观看记录"
  case favorites = "收藏"
  case later = "稍后再看"
  case downloads = "下载"
  case profile = "我的主页"
  case search = "搜索"
  case settings = "设置"
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .recommend: "house"
    case .popular: "flame"
    case .regions: "square.grid.2x2"
    case .live: "dot.radiowaves.left.and.right"
    case .bangumi: "sparkles.tv"
    case .cinema: "film"
    case .dynamic: "person.2"
    case .messages: "bubble.left.and.bubble.right"
    case .history: "clock"
    case .favorites: "star"
    case .later: "text.badge.plus"
    case .downloads: "arrow.down.circle"
    case .profile: "person.crop.circle"
    case .search: "magnifyingglass"
    case .settings: "gearshape"
    }
  }
}

/// The iPad uses the same grouped sidebar and persistent search bar as the Mac app.
/// The content column stays mounted when the sidebar is hidden by window resizing.
struct MobileTabletRoot: View {
  @Bindable var store: Store
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var textSize
  @State private var selection: TabletDestination
  init(store: Store) {
    self.store = store
    _selection = State(initialValue: TabletDestination(rawValue: store.browseDestination.title) ?? .recommend)
  }
  private var navigation = NavigationCustomization()
  private var glass = MobileGlassPreference()
  @State private var search = ""
  @State private var submittedSearch = ""
  @State private var showingSidebar = false
  @AppStorage("tabletSidebarCollapsed") private var sidebarCollapsed = false
  @State private var loginAfterSidebar = false
  @State private var navigationRevision = 0
  @State private var miniPlayerHeight: CGFloat = 0
  @FocusState private var searchFocused: Bool
  private var playing: Bool { store.showPlayer && !store.conversationPresented }
  private var showingMiniPlayer: Bool { store.isPlaybackOpen && !store.showPlayer }

  var body: some View {
    GeometryReader { geometry in
      let expanded = geometry.size.width >= 900 && !textSize.isAccessibilitySize
      let margin: CGFloat = expanded ? 20 : 12
      let sidebarWidth: CGFloat = 224
      let gap: CGFloat = 20
      let usesSidebar = expanded && !sidebarCollapsed
      let sidebarVisible = usesSidebar && !playing
      let browseWidth = geometry.size.width - margin * 2 - (usesSidebar ? sidebarWidth + gap : 0)
      HStack(alignment: .top, spacing: sidebarVisible ? gap : 0) {
        if sidebarVisible { sidebar.frame(width: sidebarWidth) }
        VStack(spacing: 16) {
          if !playing { topbar(expanded: expanded) }
          ZStack {
            // Destination-based links keep an implicit stack that an empty
            // NavigationPath cannot clear. A sidebar action replaces the whole
            // stack, including reselecting the currently active destination.
            NavigationStack {
              // The stack consumes an outer bottom inset. Pass the floating player's
              // measured footprint to the scrollable page inside the stack.
              destination.safeAreaPadding(.bottom, showingMiniPlayer ? miniPlayerHeight : 0)
            }
              // Don't reflow the hidden feed twice when the player takes over the sidebar.
              .frame(width: max(0, browseWidth))
              .id(navigationRevision).interfaceTransition()
              .opacity(playing ? 0 : 1).allowsHitTesting(!playing).accessibilityHidden(playing)
            if playing {
              MobilePlayerPage(store: store, tabletToolbar: TabletPlayerToolbar(
                search: searchField, width: geometry.size.width - 2 * margin,
                showSidebar: {
                  searchFocused = false
                  showingSidebar = true
                },
                showSettings: { select(.settings) })
              ).transition(.opacity)
            }
          }
          .interfaceAnimation(playing).interfaceAnimation(navigationRevision)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .bottomTrailing) {
            if showingMiniPlayer {
              MobileMiniPlayer(store: store)
                .frame(maxWidth: expanded ? 420 : .infinity)
                .appGlassEffect(.regular, in: .rect(cornerRadius: AppMetrics.panelRadius))
                .padding(12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { miniPlayerHeight = $0 }
                .interfaceTransition(mini: true)
            }
          }
          .clipShape(.rect(cornerRadius: AppMetrics.panelRadius))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }.padding(.horizontal, margin).padding(.vertical, playing ? 6 : margin)
        .background(backdrop.ignoresSafeArea())
        .sheet(
          isPresented: $showingSidebar,
          onDismiss: {
            if loginAfterSidebar {
              loginAfterSidebar = false
              store.login()
            }
          }
        ) {
          NavigationStack {
            sidebar.padding(20).background(backdrop.ignoresSafeArea())
              .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showingSidebar = false } }
              }
          }.presentationDetents([.large])
        }
    }
    .onChange(of: playing) { _, visible in
      if !visible { store.playback.saveCurrentProgress() }
    }
    .onChange(of: navigation.preferences) { normalizeSelection() }
    .onAppear {
      store.isRecommendedVisible = selection == .recommend
      #if DEBUG
        if MobileUIFixture.enabled && ProcessInfo.processInfo.arguments.contains("--qa-inbox") {
          select(.messages)
        }
      #endif
    }
  }

  private var backdrop: some View {
    LinearGradient(
      colors: scheme == .dark
        ? [Color(red: 0.025, green: 0.05, blue: 0.09), Color(red: 0.13, green: 0.20, blue: 0.28)]
        : [Color(red: 0.94, green: 0.96, blue: 0.99), Color(red: 0.79, green: 0.85, blue: 0.92)],
      startPoint: .topLeading, endPoint: .bottomTrailing
    )
    .overlay(alignment: .bottomLeading) {
      RadialGradient(
        colors: [.cyan.opacity(0.13), .clear], center: .bottomLeading,
        startRadius: 0, endRadius: 600)
    }
  }

  private var sidebar: some View {
    VStack(spacing: 16) {
      HStack(spacing: 10) {
        Image(systemName: "play.rectangle.fill").foregroundStyle(biliPink)
        Text("Bilibili NEXT").font(.headline)
        Spacer(minLength: 0)
      }.padding(.horizontal, 18).frame(height: 68)
        .appGlassEffect(glass.surface, in: .rect(cornerRadius: AppMetrics.panelRadius)).padding(.horizontal, 8)
      // Glass backgrounds remain outside every scroll viewport, so their
      // shadows are never flattened/cropped into a rectangular tint.
      ViewThatFits(in: .vertical) {
        navigationGroups(scrolling: false).fixedSize(horizontal: false, vertical: true)
        navigationGroups(scrolling: true)
      }.frame(maxHeight: .infinity, alignment: .top)
      Button {
        if store.account == nil {
          if showingSidebar {
            loginAfterSidebar = true
            showingSidebar = false
          } else {
            store.login()
          }
        } else {
          select(.profile)
        }
      } label: {
        HStack(spacing: 10) {
          MobileAvatar(url: store.account?.face ?? "").frame(width: 32, height: 32).clipShape(
            .circle)
          Text(store.account?.name ?? (store.restoring ? "恢复登录中" : "登录哔哩哔哩"))
            .font(.subheadline).lineLimit(1)
          Spacer(minLength: 0)
        }.padding(.horizontal, 14).frame(minHeight: 58)
      }.buttonStyle(.plain).appGlassEffect(.regular.interactive(), in: .rect(cornerRadius: AppMetrics.panelRadius))
        .padding(.horizontal, 8)
        .disabled(store.restoring && store.account == nil)
        .accessibilityIdentifier("tablet-account")
    }
  }

  private func navigationGroups(scrolling: Bool) -> some View {
    let pages = navigation.preferences.visible
    let browse = pages.filter(\.isBrowse).compactMap { TabletDestination(rawValue: $0.title) }
    let library = pages.filter { !$0.isBrowse }.compactMap { TabletDestination(rawValue: $0.title) }
    return AppGlassContainer(spacing: 16) {
      VStack(spacing: 16) {
        if !browse.isEmpty { group("浏览", key: "browse", items: browse, scrolling: scrolling) }
        if !library.isEmpty { group("资料库", key: "library", items: library, scrolling: scrolling) }
      }.padding(8)
    }
  }

  private func group(_ title: String, key: String, items: [TabletDestination], scrolling: Bool) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6)
      if scrolling {
        ScrollView {
          VStack(spacing: 3) { navigationRows(items) }
        }.scrollIndicators(.hidden).scrollEdgeEffectHidden()
          .accessibilityIdentifier("tablet-navigation-scroll-" + key)
      } else { navigationRows(items) }
    }.padding(12).appGlassEffect(glass.surface, in: .rect(cornerRadius: AppMetrics.panelRadius))
  }

  private func navigationRows(_ items: [TabletDestination]) -> some View {
      ForEach(items) { item in
        Button {
          select(item)
        } label: {
          HStack(spacing: 10) {
            Image(systemName: item.symbol).frame(width: 20)
            Text(item.rawValue).fontWeight(selection == item ? .semibold : .regular)
            if item == .messages { MessageUnreadBadge(count: store.messageUnread.counts.total) }
            Spacer(minLength: 0)
          }.font(.subheadline).padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
              selection == item ? biliPink.opacity(0.19) : .clear,
              in: .rect(cornerRadius: 12)
            )
            .contentShape(.rect)
        }.buttonStyle(InterfacePressStyle()).interfaceAnimation(selection).accessibilityIdentifier("tablet-nav-\(item)")
          .accessibilityAddTraits(selection == item ? .isSelected : [])
      }
  }

  private var searchField: TabletSearchField {
    TabletSearchField(text: $search, focused: $searchFocused, submit: submitSearch)
  }
  private func topbar(expanded: Bool) -> some View {
    HStack(spacing: 12) {
      Button {
        searchFocused = false
        if expanded && !playing { sidebarCollapsed.toggle() }
        else { showingSidebar = true }
      } label: {
        Image(systemName: "sidebar.left").frame(width: 44, height: 44)
      }
      .accessibilityLabel(expanded && !sidebarCollapsed && !playing ? "收起侧栏" : "显示侧栏")
      .accessibilityIdentifier("tablet-sidebar-toggle")
      searchField
      Spacer(minLength: 0)
      Button {
        select(.settings)
      } label: {
        Image(systemName: "gearshape").frame(width: 44, height: 44)
      }.accessibilityLabel("设置").accessibilityIdentifier("tablet-settings")
    }.padding(.horizontal, 12).frame(minHeight: 68)
      .appGlassEffect(glass.surface, in: .rect(cornerRadius: AppMetrics.panelRadius))
  }

  @ViewBuilder private var destination: some View {
    switch selection {
    case .recommend: MobileHome(store: store, destination: 0)
    case .popular: MobileHome(store: store, destination: 1)
    case .regions: MobileHome(store: store, destination: 2)
    case .live: CatalogPage(store: store, kind: .live)
    case .bangumi: CatalogPage(store: store, kind: .bangumi)
    case .cinema: CatalogPage(store: store, kind: .cinema)
    case .dynamic: MobileDynamics(store: store)
    case .messages: MobileInbox(store: store)
    case .history: MobileHistory(store: store)
    case .favorites: MobileFavorites(store: store)
    case .later:
      MobileVideoList(title: "稍后再看", store: store) { page in
        page == 1 ? try await store.api.later() : []
      }
    case .downloads: MobileDownloadsPage(store: store)
    case .profile: MobileAccount(store: store)
    case .settings: MobileSettings(store: store)
    case .search: MobileSearch(store: store, initialQuery: submittedSearch, showsSearchField: false)
    }
  }

  private func normalizeSelection() {
    if let page = StartPage.allCases.first(where: { $0.title == selection.rawValue }),
       !navigation.preferences.allows(page) {
      select(TabletDestination(rawValue: navigation.preferences.resolvedStart.title) ?? .profile)
    }
  }
  private func select(_ item: TabletDestination) {
    store.playback.saveCurrentProgress()
    let returning = selection != .recommend && item == .recommend
    store.isRecommendedVisible = item == .recommend
    let wasShowingPlayer = store.showPlayer
    if store.showPlayer { store.returnFromPlayer() }
    if returning && !wasShowingPlayer { store.homeReturnRevision += 1 }
    selection = item
    if let page = StartPage.allCases.first(where: { $0.title == item.rawValue }) { store.browseDestination = page }
    navigationRevision += 1
    showingSidebar = false
  }

  private func submitSearch() {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return }
    searchFocused = false
    if let bvid = videoID(term) {
      store.open(bvid)
    } else {
      submittedSearch = term
      select(.search)
    }
  }
}
