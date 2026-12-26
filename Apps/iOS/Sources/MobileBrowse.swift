import ImageIO
import SwiftUI

let biliPink = Color(red: 0.86, green: 0.24, blue: 0.43)
struct MobileGlassPreference: DynamicProperty {
  @AppStorage("glassStyle") private var style = "regular"
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  var surface: AppGlass { style == "clear" && !reduceTransparency ? .clear : .regular }
}
extension View {
  func appGlass(_ radius: CGFloat = AppMetrics.panelRadius) -> some View {
    padding(12).background(.regularMaterial, in: .rect(cornerRadius: radius))
  }
}
struct Thumbnail: View {
  let url: String
  var mode: ContentMode = .fill
  var placeholder = "play.rectangle"
  @State private var loaded: (url: String, pixels: Int, image: CGImage)?
  @Environment(\.displayScale) private var scale
  var body: some View {
    GeometryReader { geometry in
      let pixels = ThumbnailCache.displayPixels(geometry.size, scale: scale)
      Group {
        if let loaded, loaded.url == url {
          Image(decorative: loaded.image, scale: 1).resizable().aspectRatio(contentMode: mode)
        } else {
          Rectangle().fill(.quaternary).overlay {
            Image(systemName: placeholder).foregroundStyle(.secondary)
          }
        }
      }.frame(width: geometry.size.width, height: geometry.size.height).clipped().contentShape(.rect)
        .task(id: "\(url)|\(pixels)") {
          guard pixels > 0 else { return }
          if let loaded, loaded.url == url, loaded.pixels >= pixels { return }
          guard let target = BiliImageURL.parse(url),
            let result = try? await ThumbnailCache.shared.thumbnail(target, maxPixelSize: pixels),
            !Task.isCancelled else { return }
          loaded = (url, pixels, result)
        }
    }.onDisappear { loaded = nil }
  }
}
struct MobileVideoCard: View {
  let video: Video
  var hasActions = false
  @Environment(\.dynamicTypeSize) private var textSize
  private var tablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Thumbnail(url: video.cover).aspectRatio(16 / 9, contentMode: .fit)
        .overlay(alignment: .bottom) {
          HStack(spacing: 4) {
            Label(compactCount(video.views), systemImage: "play.fill")
              .accessibilityLabel("\(compactCount(video.views)) 次播放")
            Spacer(minLength: 2)
            Text(clock(Double(video.duration))).monospacedDigit()
          }.font(.caption2.weight(.medium)).lineLimit(1).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.bottom, 7).padding(.top, 16)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.76)], startPoint: .top, endPoint: .bottom))
        }.clipShape(.rect(cornerRadius: AppMetrics.mediaRadius))
      Text(video.title).font(.subheadline.weight(.medium))
        .lineLimit(textSize.isAccessibilitySize ? 4 : 2, reservesSpace: true)
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.top, 8)
      let layout = textSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 5))
      layout {
        Text(video.author).lineLimit(1)
        if let date = video.publishedAt {
          Text(date, format: .dateTime.year(.twoDigits).month(.twoDigits).day(.twoDigits))
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("投稿日期 " + date.formatted(.dateTime.year().month().day()))
        }
      }.font(.caption).foregroundStyle(.secondary)
        .padding(.trailing, hasActions ? 32 : 0)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }.padding(tablet ? 8 : 0)
      .background {
        if tablet {
          RoundedRectangle(cornerRadius: AppMetrics.panelRadius).fill(.regularMaterial)
        }
      }.contentShape(.rect)
  }
}
func clock(_ raw: Double) -> String {
  let s = raw.isFinite ? Int(max(0, raw)) : 0
  return s >= 3600
    ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    : String(format: "%d:%02d", s / 60, s % 60)
}
struct MobileError: View {
  let text: String
  var retry: (() -> Void)? = nil
  var body: some View {
    VStack(spacing: 12) {
      Label(text, systemImage: "exclamationmark.circle").font(.callout).textSelection(.enabled)
      if let retry { Button("重试", action: retry).buttonStyle(.appGlassButton) }
    }.frame(maxWidth: .infinity).padding(20).background(
      .regularMaterial, in: .rect(cornerRadius: AppMetrics.panelRadius))
  }
}
@MainActor @Observable final class VideoListModel {
  let scroll = BrowsePosition()
  var returnRevision = 0
  var items: [Video] = []
  var loading = false
  var hasMore = true
  var error: String?
  private var page = 0
  private var generation = UUID()
  private(set) var loadedAt: Date?
  func load(reset: Bool = false, loader: @MainActor (Int) async throws -> [Video]) async {
    if reset {
      generation = UUID()
      loading = false
      hasMore = true
    }
    guard !loading, hasMore else { return }
    let token = generation
    let next = reset ? 1 : page + 1
    loading = true
    error = nil
    defer { if token == generation { loading = false } }
    do {
      let rows = try await loader(next)
      try Task.checkCancellation()
      guard token == generation else { return }
      let unique = Video.deduplicated(rows, excluding: reset ? [] : Set(items.map(\.bvid)))
      if !reset && unique.isEmpty && !rows.isEmpty {
        error = "本页没有新内容，可重新刷新"
        hasMore = false
        return
      }
      items = reset ? unique : items + unique
      if reset { loadedAt = Date(); scroll.reset() }
      page = next
      hasMore = !rows.isEmpty
    } catch {
      if token == generation && !(error is CancellationError) {
        self.error = error.localizedDescription
      }
    }
  }
}
struct MobileVideoGrid: View {
  let videos: [Video]
  @Bindable var store: Store
  var onRecommendationFeedback: ((Video, Int) -> Void)? = nil
  @Environment(\.dynamicTypeSize) private var textSize
  @Environment(\.horizontalSizeClass) private var sizeClass
  @AppStorage("mobileHomeColumns") private var homeColumns = 0
  private var columns: [GridItem] {
    let spacing: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 16 : 12
    if textSize.isAccessibilitySize || homeColumns == 1 { return [GridItem(.flexible(), spacing: spacing)] }
    if homeColumns == 2 { return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 2) }
    return [GridItem(.adaptive(minimum: sizeClass == .regular ? 240 : 154, maximum: 400), spacing: spacing)]
  }
  var body: some View {
    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
      ForEach(videos) { video in
        ZStack(alignment: .bottomTrailing) {
          Button { store.open(video.bvid) } label: {
            MobileVideoCard(video: video, hasActions: true)
          }.buttonStyle(InterfacePressStyle())
            .accessibilityIdentifier("video-card-" + video.bvid)
            .contextMenu { actions(video) }
          Menu { actions(video) } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold))
              .foregroundStyle(.secondary).frame(width: 44, height: 44)
              .contentShape(.rect)
          }.buttonStyle(.plain)
            .offset(y: UIDevice.current.userInterfaceIdiom == .pad ? 0 : 6)
            .accessibilityLabel("更多操作，\(video.title)")
            .accessibilityIdentifier("video-menu-" + video.bvid)
        }
      }
    }
  }
  @ViewBuilder private func actions(_ video: Video) -> some View {
    Button("播放", systemImage: "play") { store.open(video.bvid) }
    Button("稍后再看", systemImage: "text.badge.plus") {
      Task { await addLater(video, store: store) }
    }
    if let url = URL(string: "https://www.bilibili.com/video/" + video.bvid) {
      ShareLink(item: url, subject: Text(video.title)) { Label("分享", systemImage: "square.and.arrow.up") }
      Button("复制链接", systemImage: "link") { UIPasteboard.general.string = url.absoluteString }
      Link("在官网打开", destination: url)
    }
    if let onRecommendationFeedback {
      Divider()
      Button("不感兴趣", systemImage: "hand.thumbsdown") { onRecommendationFeedback(video, 1) }
      Button("不想看此 UP 主", systemImage: "person.slash") { onRecommendationFeedback(video, 4) }
    }
  }
}
@MainActor func addLater(_ video: Video, store: Store) async {
  guard store.account != nil else {
    store.login()
    return
  }
  do {
    let aid: Int
    if let known = video.aid {
      aid = known
    } else {
      aid = try await store.api.detail(video.bvid).aid
    }
    _ = try await store.api.post("/x/v2/history/toview/add", ["aid": String(aid)])
    store.message = "已加入稍后再看"
  } catch { store.message = error.localizedDescription }
}
struct MobileVideoList: View {
  let title: String
  var refreshOnReturn: Bool
  var showsNavigationTitle: Bool
  @Bindable var store: Store
  let loader: @MainActor (Int) async throws -> [Video]
  @State private var model: VideoListModel
  @AppStorage("autoLoadMore") private var autoLoadMore = true
  @AppStorage("recommendationBlockedKeywords") private var blockedKeywords = ""
  init(
    title: String, store: Store, model: VideoListModel? = nil, refreshOnReturn: Bool = false,
    showsNavigationTitle: Bool = true,
    loader: @escaping @MainActor (Int) async throws -> [Video]
  ) {
    self.title = title
    self.refreshOnReturn = refreshOnReturn
    self.showsNavigationTitle = showsNavigationTitle
    self.store = store
    self.loader = loader
    _model = State(initialValue: model ?? VideoListModel())
  }
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 20) {
        MobileVideoGrid(videos: refreshOnReturn ? model.items.excludingRecommendationKeywords(blockedKeywords) : model.items, store: store,
          onRecommendationFeedback: refreshOnReturn ? { video, reason in
            Task { await recommendationFeedback(video, reason: reason) }
          } : nil)
        if model.loading { ProgressView("正在加载").padding() }
        if let error = model.error {
          MobileError(text: error) {
            Task { await model.load(reset: model.items.isEmpty || !model.hasMore, loader: loader) }
          }
        }
        if model.items.isEmpty && !model.loading && model.error == nil {
          ContentUnavailableView("暂无内容", systemImage: "play.rectangle")
        }
        if !model.items.isEmpty && model.hasMore && !model.loading {
          Button("加载更多") { Task { await model.load(loader: loader) } }.buttonStyle(.appGlassButton).padding()
            .onAppear { if autoLoadMore { Task { await model.load(loader: loader) } } }
        }
      }.padding(16).background {
        MobileRefreshControl { await model.load(reset: true, loader: loader) }
      }
    }.scrollBounceBehavior(.always, axes: .vertical)
      .modifier(RememberedScroll(memory: model.scroll, tracking: !store.showPlayer && !model.loading))
      .accessibilityIdentifier("browse-list")
      .modifier(BrowseNavigationTitle(title: title, enabled: showsNavigationTitle))
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button { Task { await model.load(reset: true, loader: loader) } } label: {
            Image(systemName: "arrow.clockwise")
              .frame(width: AppMetrics.controlHeight, height: AppMetrics.controlHeight)
              .contentShape(.rect)
          }.buttonStyle(.plain)
            .disabled(model.loading).accessibilityLabel("刷新列表")
        }
      }
      .task(id: store.homeReturnRevision) {
        let refresh = refreshOnReturn && store.isRecommendedVisible && !store.showPlayer
          && UserDefaults.standard.bool(forKey: "refreshHomeOnReturn")
          && model.returnRevision != store.homeReturnRevision
        model.returnRevision = store.homeReturnRevision
        if model.loadedAt == nil || refresh { await model.load(reset: true, loader: loader) }
      }
  }
  private func recommendationFeedback(_ video: Video, reason: Int) async {
    guard store.account != nil else { store.login(); return }
    let auth = store.api.authenticationGeneration
    do {
      let aid: Int
      if let known = video.aid, known > 0 { aid = known }
      else { aid = try await store.api.detail(video.bvid).aid }
      var owner = video.ownerID ?? 0
      if reason == 4 && owner <= 0 { owner = try await store.api.detail(video.bvid).ownerID }
      try await store.api.prepareVideoInteraction()
      _ = try await store.api.post("/x/web-interface/feedback/dislike", [
        "app_id": "100", "platform": "5", "from_spmid": "", "spmid": "333.1007.0.0",
        "goto": "av", "id": String(aid), "mid": String(owner),
        "track_id": video.recommendationTrackID ?? "", "feedback_page": "1", "reason_id": String(reason),
      ])
      guard auth == store.api.authenticationGeneration, !Task.isCancelled else { return }
      model.items.removeAll { $0.bvid == video.bvid || (reason == 4 && owner > 0 && $0.ownerID == owner) }
      store.message = "已提交推荐反馈"
    } catch {
      if auth == store.api.authenticationGeneration && !Task.isCancelled { store.message = error.localizedDescription }
    }
  }
}
/// Keep the native refresh control attached to the actual scroll view, including
/// the tablet layout where the navigation bar is hidden.
@MainActor private struct MobileRefreshControl: UIViewRepresentable {
  var refresh: @MainActor () async -> Void
  func makeCoordinator() -> Coordinator { Coordinator(refresh: refresh) }
  func makeUIView(context: Context) -> Probe {
    let view = Probe()
    view.isUserInteractionEnabled = false
    view.coordinator = context.coordinator
    return view
  }
  func updateUIView(_ view: Probe, context: Context) {
    context.coordinator.refresh = refresh
    context.coordinator.attach(to: view)
  }
  static func dismantleUIView(_ view: Probe, coordinator: Coordinator) { coordinator.detach() }
  final class Probe: UIView {
    weak var coordinator: Coordinator?
    override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.attach(to: self) }
    override func didMoveToSuperview() { super.didMoveToSuperview(); coordinator?.attach(to: self) }
  }
  @MainActor final class Coordinator: NSObject {
    var refresh: @MainActor () async -> Void
    private weak var scroll: UIScrollView?
    private let control = UIRefreshControl()
    private var task: Task<Void, Never>?
    init(refresh: @escaping @MainActor () async -> Void) {
      self.refresh = refresh
      super.init()
      control.addTarget(self, action: #selector(pulled), for: .valueChanged)
    }
    func attach(to view: UIView) {
      var ancestor = view.superview
      while let current = ancestor {
        if let target = current as? UIScrollView {
          if scroll !== target {
            detach()
            scroll = target
            target.alwaysBounceVertical = true
            target.refreshControl = control
            target.panGestureRecognizer.addTarget(self, action: #selector(dragged(_:)))
          }
          return
        }
        ancestor = current.superview
      }
    }
    func detach() {
      task?.cancel(); task = nil
      control.endRefreshing()
      scroll?.panGestureRecognizer.removeTarget(self, action: #selector(dragged(_:)))
      if scroll?.refreshControl === control { scroll?.refreshControl = nil }
      scroll = nil
    }
    // Hidden-navigation layouts can bounce without sending valueChanged on
    // current iPadOS. Observe the existing pan without replacing its delegate.
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
      guard gesture.state == .ended, let scroll,
        -(scroll.contentOffset.y + scroll.adjustedContentInset.top) >= 90 else { return }
      if !control.isRefreshing { control.beginRefreshing() }
      pulled()
    }
    @objc private func pulled() {
      guard task == nil else { return }
      task = Task { [weak self] in
        guard let self else { return }
        await refresh()
        control.endRefreshing()
        task = nil
      }
    }
  }
}
private struct BrowseNavigationTitle: ViewModifier {
  let title: String
  let enabled: Bool
  func body(content: Content) -> some View {
    if enabled { content.navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
    else { content }
  }
}
@MainActor final class MobileHomeFeeds {
  private var models: [String: VideoListModel] = [:]
  private var order: [String] = []
  func model(for key: String) -> VideoListModel {
    order.removeAll { $0 == key }
    order.append(key)
    if let model = models[key] { return model }
    let model = VideoListModel()
    models[key] = model
    while order.count > 8 { models.removeValue(forKey: order.removeFirst()) }
    return model
  }
}
struct MobileRoot: View {
  @Bindable var store: Store
  @State private var windowSize = CGSize.zero
  @State private var selectedTab = BrowsePreferences().phoneStartTab
  @State private var initialLibraryPage: StartPage? = BrowsePreferences().resolvedStart.isLibrary ? BrowsePreferences().resolvedStart : nil
  private var navigation = NavigationCustomization()
  @AppStorage("appearance") private var appearance = "system"
  var body: some View {
    GeometryReader { geometry in
      let tablet = UIDevice.current.userInterfaceIdiom == .pad
      let size = windowSize == .zero ? geometry.size : windowSize
      let columns = AdaptiveNavigationLayout.usesColumns(width: size.width, height: size.height, isTablet: tablet)
      Group {
        if !store.credentialsRestored {
          ProgressView("恢复登录中").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if columns {
          MobileTabletRoot(store: store)
        } else {
          phoneTabs.modifier(MobilePlayerAccessory(store: store))
        }
      }
      .modifier(MobileRootPresentation(store: store, columns: columns))
      .environment(\.columnNavigation, columns)
      .onChange(of: columns) { _, value in
        if !value {
          selectedTab = navigation.preferences.phoneTab(for: store.browseDestination)
          initialLibraryPage = store.browseDestination.isLibrary ? store.browseDestination : nil
        }
      }
    }
    .background(MobileWindowSizeReader { windowSize = $0 })
    .tint(biliPink).preferredColorScheme(
      appearance == "system" ? nil : appearance == "dark" ? .dark : .light
    )
  }
  private func tabTitle(_ tab: Int) -> String {
    switch tab {
    case 0: "首页"
    case 1: "动态"
    case 2: "消息"
    case 3: "资料库"
    default: navigation.preferences.allows(.profile) ? "我的" : "设置"
    }
  }
  private func tabSymbol(_ tab: Int) -> String {
    switch tab {
    case 0: "house"
    case 1: "rectangle.stack"
    case 2: "bubble.left.and.bubble.right"
    case 3: "square.stack"
    default: navigation.preferences.allows(.profile) ? "person.crop.circle" : "gearshape"
    }
  }
  private var phoneTabs: some View {
    TabView(selection: $selectedTab) {
      ForEach(navigation.preferences.phoneTabs, id: \.self) { tab in
        Tab(tabTitle(tab), systemImage: tabSymbol(tab), value: tab) {
          NavigationStack {
            switch tab {
            case 0:
              if navigation.preferences.visible.contains(where: \.isHome) { MobileHome(store: store) }
              else { CatalogHub(store: store) }
            case 1: MobileDynamics(store: store)
            case 2: MobileInbox(store: store).toolbarBackground(.visible, for: .tabBar)
            case 3:
              MobileLibrary(store: store)
                .toolbarBackground(.visible, for: .tabBar)
                .navigationDestination(item: $initialLibraryPage) { MobileLibraryDestination(store: store, page: $0) }
            default:
              if !navigation.preferences.allows(.profile) { MobileSettings(store: store) }
              else if navigation.preferences.usesLibraryTab { MobileAccount(store: store) }
              else {
                MobileAccount(store: store)
                  .navigationDestination(item: $initialLibraryPage) { MobileLibraryDestination(store: store, page: $0) }
              }
            }
          }
        }.badge(tab == 2 ? store.messageUnread.counts.total : 0)
      }
    }
    .onChange(of: navigation.preferences) {
      if !navigation.preferences.phoneTabs.contains(selectedTab) { selectedTab = navigation.preferences.phoneStartTab }
      if let page = initialLibraryPage, !navigation.preferences.allows(page) { initialLibraryPage = nil }
      store.isRecommendedVisible = selectedTab == 0 && store.phoneHomeTab == 0
    }
    .onChange(of: selectedTab) { old, value in
      store.isRecommendedVisible = value == 0 && store.phoneHomeTab == 0
      store.browseDestination = value == 0 ? (store.phoneHomeTab == 0 ? .recommend : store.phoneHomeTab == 1 ? .popular : .regions) : value == 1 ? .dynamic : value == 2 ? .messages : value == 3 ? .history : .profile
      if old != 0 && value == 0 { store.homeReturnRevision += 1 }
    }
    .onAppear {
      store.isRecommendedVisible = selectedTab == 0 && store.phoneHomeTab == 0
      #if DEBUG
        if MobileUIFixture.enabled && ProcessInfo.processInfo.arguments.contains("--qa-inbox") {
          selectedTab = 2
        }
      #endif
    }

  }
}
private struct MobileRootPresentation: ViewModifier {
  @Bindable var store: Store
  let columns: Bool
  func body(content: Content) -> some View {
    content
      .fullScreenCover(item: Binding(get: { store.liveRoom }, set: { value in
        if value == nil { store.liveRoom?.stop() }
        store.liveRoom = value
      })) { model in CatalogLivePlayer(store: store, model: model) }
      .fullScreenCover(
        isPresented: Binding(
          get: {
            !columns && store.showPlayer
              && !store.conversationPresented
          },
          set: { if !columns && !store.conversationPresented && !$0 { store.returnFromPlayer() } }),
        onDismiss: { store.playback.saveCurrentProgress() }
      ) {
        MobilePlayerPage(store: store)
      }
      .sheet(
        isPresented: Binding(
          get: { store.showLogin && !store.showPlayer && !store.conversationPresented },
          set: { store.showLogin = $0 }),
        onDismiss: { store.closeLogin() }
      ) { MobileLogin(store: store) }
      .sheet(
        item: Binding(
          get: { store.showPlayer || store.conversationPresented ? nil : store.webTarget },
          set: { store.webTarget = $0 })
      ) { target in MobileWebPage(store: store, target: target) }
      .alert(
        "提示",
        isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })
      ) {
        Button("好", role: .cancel) { store.message = nil }
      } message: {
        Text(store.message ?? "")
      }
  }
}
struct MobileHome: View {
  @Bindable var store: Store
  private var glass = MobileGlassPreference()
  @State private var selectedCatalog: CatalogKind?
  var destination: Int? = nil
  @State private var tab: Int
  init(store: Store, destination: Int? = nil) {
    self.store = store
    self.destination = destination
    _tab = State(initialValue: store.phoneHomeTab)
    _selectedCatalog = State(initialValue: CatalogKind.allCases.first { $0.page == store.browseDestination })
  }
  private var navigation = NavigationCustomization()
  var body: some View {
    let tab = destination ?? tab
    let region = store.homeRegion
    let title = tab == 0 ? "推荐" : tab == 1 ? "热门" : "分区"
    let feed = store.homeFeeds.model(for: "\(tab):\(tab == 2 ? region : 0):\(store.account?.mid ?? 0)")
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        if destination != nil {
          HStack(spacing: 8) {
            Text(title).font(.title.bold())
              .accessibilityAddTraits(.isHeader).accessibilityIdentifier("tablet-page-heading")
            Spacer()
            layoutMenu
            refreshButton(feed, tab: tab, region: region)
          }.padding(.horizontal, 16).padding(.top, 12)
        } else {
          VStack(spacing: 4) {
            HStack(spacing: 4) {
              if navigation.preferences.allows(.profile) {
                NavigationLink {
                  MobileAccount(store: store)
                } label: {
                  MobileAvatar(url: store.account?.face ?? "").frame(width: 34, height: 34)
                    .frame(width: 44, height: 44).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel("个人中心").accessibilityIdentifier("home-account")
              }
              NavigationLink {
                MobileSearch(store: store)
              } label: {
                Label("搜索视频、用户或 BV 号", systemImage: "magnifyingglass")
                  .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                  .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                  .padding(.horizontal, 14).appGlassEffect(glass.surface, in: .capsule)
                  .frame(minHeight: 44).contentShape(.rect)
              }.buttonStyle(.plain).accessibilityLabel("搜索").accessibilityIdentifier("home-search")
              if store.isPlaybackOpen && !store.showPlayer {
                Button { store.showPlayer = true } label: {
                  Image(systemName: "play.rectangle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("返回正在播放").accessibilityIdentifier("home-resume-player")
              } else if navigation.preferences.allows(.history) {
                NavigationLink {
                  MobileHistory(store: store)
                } label: {
                  Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 44)
                }.accessibilityLabel("观看记录").accessibilityIdentifier("home-history")
              }
              refreshButton(feed, tab: tab, region: region)
            }.buttonStyle(.plain)
            HStack(spacing: 4) {
              channels
              layoutMenu
            }
          }.frame(maxWidth: 740).padding(.horizontal, 12).padding(.top, 4).frame(maxWidth: .infinity)
            .background {
              LinearGradient(colors: [biliPink.opacity(0.09), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
            }
        }
        if tab == 2 {
          Picker("分区", selection: $store.homeRegion) { ForEach(VideoRegion.all) { Text($0.title).tag($0.id) } }
            .pickerStyle(.menu).padding(.horizontal)
        }
      }
      .background(.regularMaterial, ignoresSafeAreaEdges: .top)
      .zIndex(1)
      // Let cards draw behind the glass without extending their touch targets into the header.
      ZStack {
        MobileVideoList(
          title: title, store: store,
          model: feed,
          refreshOnReturn: tab == 0, showsNavigationTitle: false
        ) { page in
          try await homeVideos(page: page, tab: tab, region: region)
        }.id("\(tab):\(region):\(store.account?.mid ?? 0)").interfaceTransition()
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollClipDisabled()
        .interfaceAnimation(tab).interfaceAnimation(region)
    }.navigationTitle(destination == nil ? "Bilibili NEXT" : title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .navigationBar)
    .onChange(of: store.account?.mid) { _, _ in store.homeFeeds = MobileHomeFeeds() }
    .onChange(of: navigation.preferences) { normalizeTab() }
    .onChange(of: self.tab) { old, value in
      store.phoneHomeTab = value
      store.browseDestination = value == 0 ? .recommend : value == 1 ? .popular : .regions
      store.isRecommendedVisible = value == 0
      if old != 0 && value == 0 { store.homeReturnRevision += 1 }
    }
    .onAppear { normalizeTab(); store.phoneHomeTab = destination ?? self.tab }
    .navigationDestination(item: $selectedCatalog) { kind in
      CatalogHub(store: store, initialKind: kind) { store.open($0) }
    }
  }
  @AppStorage("mobileHomeColumns") private var homeColumns = 0
  private var layoutMenu: some View {
    Menu {
      Picker("视频列表布局", selection: $homeColumns) {
        Label("自动", systemImage: "rectangle.grid.2x2").tag(0)
        Label("单列", systemImage: "rectangle.grid.1x2").tag(1)
        Label("双列", systemImage: "square.grid.2x2").tag(2)
      }
    } label: {
      Image(systemName: homeColumns == 1 ? "rectangle.grid.1x2" : "square.grid.2x2")
        .frame(width: 44, height: 44).contentShape(.rect)
    }.buttonStyle(.plain).accessibilityLabel("视频列表布局")
      .accessibilityIdentifier("home-layout")
  }
  private func refreshButton(_ feed: VideoListModel, tab: Int, region: Int) -> some View {
    Button {
      Task { await feed.load(reset: true) { try await homeVideos(page: $0, tab: tab, region: region) } }
    } label: {
      Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(.rect)
    }.buttonStyle(.plain).disabled(feed.loading).accessibilityLabel("刷新列表")
      .accessibilityIdentifier(destination == nil ? "home-refresh-list" : "tablet-refresh-list")
  }
  private var channels: some View {
    let pages = navigation.preferences.visible.filter { $0.phoneTab == 0 }
    return ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach(pages) { page in
          let index = page == .recommend ? 0 : page == .popular ? 1 : 2
          let current = page.isHome && tab == index
          Button {
            if page.isHome { tab = index }
            else { selectedCatalog = CatalogKind.allCases.first { $0.page == page } }
          } label: {
            Text(page.title).font(.body.weight(current ? .bold : .medium))
              .foregroundStyle(current ? biliPink : Color.primary).lineLimit(1)
              .frame(minWidth: 44, minHeight: 44)
              .overlay(alignment: .bottom) {
                if current { Capsule().fill(biliPink).frame(width: 22, height: 3) }
              }.contentShape(.rect)
          }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
          .id(page)
        }
      }
    }.scrollIndicators(.hidden)
      .defaultScrollAnchor(.center, for: .alignment)
      .accessibilityIdentifier("home-channels")
  }
  private func normalizeTab() {
    guard destination == nil else { return }
    let page: StartPage = tab == 0 ? .recommend : tab == 1 ? .popular : .regions
    if !navigation.preferences.allows(page), let first = navigation.preferences.visible.first(where: \.isHome) {
      tab = first == .recommend ? 0 : first == .popular ? 1 : 2
    }
  }
  private func homeVideos(page: Int, tab: Int, region: Int) async throws -> [Video] {
    if tab == 0 { return try await store.api.recommendations(page: page) }
    if tab == 1 { return try await store.api.popular(page: page) }
    return try await store.api.regionVideos(region, page: page)
  }
}
private struct MobileSearchField: ViewModifier {
  @Binding var text: String
  var enabled: Bool
  func body(content: Content) -> some View {
    if enabled {
      content.searchable(
        text: $text, placement: .navigationBarDrawer(displayMode: .always),
        prompt: "关键词、BV 号或视频链接")
    } else {
      content
    }
  }
}
struct MobileSearch: View {
  @Bindable var store: Store
  var initialQuery = ""
  var showsSearchField = true
  @State private var text = ""
  @State private var query = ""
  @State private var options = SearchOptions()
  @State private var history = UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []
  @State private var suggestions: [String] = []
  @State private var filters = false
  @State private var users: [SearchUser] = []
  @State private var userPage = 0
  @State private var userBusy = false
  @State private var userMore = true
  @State private var userError: String?
  @State private var userGeneration = UUID()
  var body: some View {
    Group {
      if query.isEmpty {
        List {
          if !suggestions.isEmpty {
            Section("搜索联想") {
              ForEach(suggestions, id: \.self) { term in
                Button(term) { submit(term) }.foregroundStyle(.primary)
              }
            }
          }
          if !history.isEmpty {
            Section {
              ForEach(history, id: \.self) { term in
                Button(term) { submit(term) }.foregroundStyle(.primary)
              }
              Button("清空历史", role: .destructive) {
                history = []
                UserDefaults.standard.removeObject(forKey: "searchHistory")
              }
            } header: {
              Text("搜索历史")
            }
          }
          Section { Text("输入关键词、BV 号或视频链接").foregroundStyle(.secondary) }
        }
      } else if options.users {
        List {
          ForEach(users) { user in
            NavigationLink {
              MobileProfile(store: store, mid: user.id)
            } label: {
              HStack(spacing: 12) {
                MobileAvatar(url: user.face).frame(width: 50, height: 50).clipShape(.circle)
                VStack(alignment: .leading) {
                  Text(user.name)
                  Text(user.bio).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                  Text("\(user.fans) 位粉丝").font(.caption)
                }
              }
            }
          }
          if userBusy { ProgressView("正在搜索用户") }
          if users.isEmpty && !userBusy && userError == nil {
            ContentUnavailableView.search(text: query)
          }
          if let userError {
            MobileError(text: userError) { Task { await loadUsers(reset: users.isEmpty) } }
          }
          if userMore && !userBusy { Button("加载更多用户") { Task { await loadUsers() } } }
        }.task(id: "\(query):\(options)") { await loadUsers(reset: true) }
      } else {
        MobileVideoList(title: query, store: store) { page in
          try await store.api.search(query, page: page, options: options)
        }.id("\(query):\(options)")
      }
    }.task { if query.isEmpty && !initialQuery.isEmpty { submit(initialQuery) } }
      .navigationTitle("搜索")
      .modifier(MobileSearchField(text: $text, enabled: showsSearchField))
      .onSubmit(of: .search) { submit(text) }
      .onChange(of: text) { _, value in
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query = "" }
      }
      .task(id: text) {
        suggestions = []
        guard !text.isEmpty else { return }
        do {
          try await Task.sleep(for: .milliseconds(250))
          let result = try await store.api.suggestions(text)
          try Task.checkCancellation()
          suggestions = result
        } catch {}
      }
      .toolbar {
        Button {
          filters = true
        } label: {
          Image(systemName: "line.3.horizontal.decrease")
        }.accessibilityLabel("搜索筛选")
      }
      .sheet(isPresented: $filters) {
        NavigationStack {
          Form {
            Picker("搜索类型", selection: $options.users) {
              Text("视频").tag(false)
              Text("用户").tag(true)
            }
            Picker("排序", selection: $options.order) {
              Text("综合").tag("totalrank")
              Text("最多播放").tag("click")
              Text("最新").tag("pubdate")
              Text("最多弹幕").tag("dm")
              Text("最多收藏").tag("stow")
            }
            Picker("时长", selection: $options.duration) {
              Text("全部").tag(0)
              Text("10分钟以下").tag(1)
              Text("10–30分钟").tag(2)
              Text("30–60分钟").tag(3)
              Text("60分钟以上").tag(4)
            }
            Picker("发布", selection: $options.days) {
              Text("全部").tag(0)
              Text("最近一天").tag(1)
              Text("最近一周").tag(7)
              Text("最近半年").tag(180)
            }
          }.navigationTitle("搜索筛选").toolbar { Button("完成") { filters = false } }
        }.presentationDetents([.medium, .large])
      }
  }
  private func submit(_ term: String) {
    let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return }
    if let bvid = videoID(term) {
      text = term
      store.open(bvid)
      return
    }
    text = term
    query = term
    history.removeAll { $0 == term }
    history.insert(term, at: 0)
    history = Array(history.prefix(30))
    UserDefaults.standard.set(history, forKey: "searchHistory")
  }
  private func loadUsers(reset: Bool = false) async {
    if reset {
      userGeneration = UUID()
      userBusy = false
      userPage = 0
      users = []
      userMore = true
    }
    guard !userBusy, userMore else { return }
    let token = userGeneration
    userBusy = true
    userError = nil
    let requested = query
    defer { if token == userGeneration { userBusy = false } }
    do {
      let rows = try await store.api.searchUsers(requested, page: userPage + 1)
      try Task.checkCancellation()
      guard requested == query, token == userGeneration else { return }
      var ids = Set(reset ? [] : users.map(\.id))
      let additions = rows.filter { ids.insert($0.id).inserted }
      users = reset ? additions : users + additions
      userPage += 1
      userMore = !rows.isEmpty
    } catch {
      if token == userGeneration && !(error is CancellationError) {
        userError = error.localizedDescription
      }
    }
  }
}

extension NavigationLink where Label == SwiftUI.Label<Text, Image> {
  init(_ title: String, systemImage: String, @ViewBuilder destination: () -> Destination) {
    self.init(destination: destination) { SwiftUI.Label(title, systemImage: systemImage) }
  }
}

func compactCount(_ count: Int) -> String {
  if count >= 100_000_000 { return String(format: "%.1f亿", Double(count) / 100_000_000) }
  if count >= 10_000 { return String(format: "%.1f万", Double(count) / 10_000) }
  return String(max(0, count))
}

private struct MobilePlayerAccessory: ViewModifier {
  @Bindable var store: Store
  func body(content: Content) -> some View {
    // Keep the native accessory mounted underneath presented sheets. Dismissing
    // a video no longer removes/reinserts the tab bar's glass material.
    if #available(iOS 26.1, *) {
      content.tabViewBottomAccessory(isEnabled: store.isPlaybackOpen) {
        MobileMiniPlayer(store: store)
      }
    } else {
      content.tabViewBottomAccessory { if store.isPlaybackOpen { MobileMiniPlayer(store: store) } }
    }
  }
}
