import SwiftUI
import UniformTypeIdentifiers

struct RecommendationKeywordField: View {
  @Binding var keywords: String
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      TextField("推荐屏蔽关键词", text: $keywords)
        .textFieldStyle(.roundedBorder)
      Text("用逗号分隔，匹配推荐视频的标题与 UP 主。")
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}

struct SettingsTransferButtons: View {
  @State private var importing = false
  @State private var exporting = false
  @State private var document: SettingsTransfer?
  @State private var message = ""
  var body: some View {
    HStack {
      Button("导出设置…") { document = SettingsTransfer.snapshot(); exporting = true }
      Button("导入设置…") { importing = true }
    }.buttonStyle(.appGlassButton)
    Text("迁移外观、首页、播放和弹幕偏好。账号请在新设备扫码登录。")
      .font(.caption).foregroundStyle(.secondary)
    if !message.isEmpty { Text(message).font(.caption) }
    Color.clear.frame(height: 0)
      .fileExporter(isPresented: $exporting, document: document, contentType: .json,
        defaultFilename: "Bilibili NEXT Settings") { result in
          switch result {
          case .success: message = "设置已导出"
          case .failure(let error): message = error.localizedDescription
          }
        }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
        do {
          let url = try result.get()
          let accessed = url.startAccessingSecurityScopedResource()
          defer { if accessed { url.stopAccessingSecurityScopedResource() } }
          guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= 65_536 else { throw BiliError(text: "设置文件过大") }
          let imported = try JSONDecoder().decode(SettingsTransfer.self, from: Data(contentsOf: url))
          try imported.apply()
          message = "设置已导入"
        } catch { message = error.localizedDescription }
      }
  }
}

struct SettingsTransfer: FileDocument, Codable {
  static let readableContentTypes: [UTType] = [.json]
  var schema = 1
  var switches: [String: Bool]
  var strings: [String: String]
  private static let switchKeys = ["interfaceAnimations", "autoLoadMore", "refreshHomeOnReturn",
    "autoPlay", "autoPlayParts", "autoPlayNext", "rememberPosition", "showRelatedVideos",
    "danmakuEnabled", "continuePlaybackOnReturn", "automaticPictureInPicture",
    "showNavigationMiniPlayer", "keepAudioWithoutMiniPlayer", "showScrollMiniPlayer",
    "compactDesktopFeed", "showPhoneLibraryTab"]
  private static let stringChoices: [String: Set<String>] = [
    "appearance": ["system", "light", "dark"], "videoCodecPreference": ["auto", "av1", "hevc"],
    "glassStyle": ["clear", "regular"], "appTheme": ["original", "light", "dark", "system"],
  ]
  static func snapshot(_ defaults: UserDefaults = .standard) -> Self {
    let switches = Dictionary(uniqueKeysWithValues: switchKeys.compactMap { key in
      (defaults.object(forKey: key) as? Bool).map { (key, $0) }
    })
    let strings = Dictionary(uniqueKeysWithValues: (Array(stringChoices.keys) + ["recommendationBlockedKeywords"]).compactMap { key in
      defaults.string(forKey: key).map { (key, $0) }
    })
    return Self(switches: switches, strings: strings)
  }
  func apply(_ defaults: UserDefaults = .standard) throws {
    guard schema == 1 else { throw BiliError(text: "不支持此设置文件版本") }
    for (key, value) in switches where Self.switchKeys.contains(key) { defaults.set(value, forKey: key) }
    for (key, value) in strings {
      if Self.stringChoices[key]?.contains(value) == true ||
        (key == "recommendationBlockedKeywords" && value.utf8.count <= 8_192) {
        defaults.set(value, forKey: key)
      }
    }
  }
  init(switches: [String: Bool], strings: [String: String]) {
    self.switches = switches
    self.strings = strings
  }
  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
    self = try JSONDecoder().decode(Self.self, from: data)
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return FileWrapper(regularFileWithContents: try encoder.encode(self))
  }
}

extension Array where Element == Video {
  func excludingRecommendationKeywords(_ raw: String) -> [Video] {
    let terms = raw.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }.prefix(100)
    guard !terms.isEmpty else { return self }
    return filter { video in
      !terms.contains { term in
        video.title.localizedCaseInsensitiveContains(term) || video.author.localizedCaseInsensitiveContains(term)
      }
    }
  }
}

enum StartPage: String, CaseIterable, Identifiable {
  case recommend, popular, regions, live, bangumi, cinema, dynamic, messages, history, favorites, later, downloads, profile, web
  var id: String { rawValue }
  var title: String {
    switch self {
    case .recommend: "推荐"
    case .popular: "热门"
    case .regions: "分区"
    case .live: "直播"
    case .bangumi: "追番"
    case .cinema: "影视"
    case .dynamic: "关注动态"
    case .messages: "消息"
    case .history: "观看记录"
    case .favorites: "收藏"
    case .later: "稍后再看"
    case .downloads: "下载"
    case .profile: "我的主页"
    case .web: "更多"
    }
  }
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
    case .web: "ellipsis.circle"
    }
  }
  var phoneTab: Int {
    if [.live, .bangumi, .cinema].contains(self) { return 0 }
    if isHome { return 0 }
    if self == .dynamic { return 1 }
    if self == .messages { return 2 }
    if isLibrary { return 3 }
    return 4
  }
  var isHome: Bool { [.recommend, .popular, .regions].contains(self) }
  var isLibrary: Bool { [.history, .favorites, .later, .downloads].contains(self) }
  var isBrowse: Bool { isHome || [.live, .bangumi, .cinema, .dynamic, .messages].contains(self) }
  static var supported: [Self] { allCases.filter { $0 != .web } }
  #if os(macOS)
  var isSidebarPage: Bool { [.recommend, .popular, .regions, .live, .bangumi, .cinema, .dynamic].contains(self) }
  #endif
}

struct BrowsePreferences: Equatable {
  var showPhoneLibraryTab: Bool
  var showRecommended: Bool
  var showPopular: Bool
  var start: StartPage
  var hidden: Set<StartPage>
  var order: [StartPage]
  init(defaults: UserDefaults = .standard) {
    self.init(recommended: defaults.object(forKey: "showRecommended") == nil || defaults.bool(forKey: "showRecommended"),
      popular: defaults.object(forKey: "showPopular") == nil || defaults.bool(forKey: "showPopular"),
      start: defaults.string(forKey: "startPage") ?? "recommend",
      hidden: defaults.string(forKey: "hiddenNavigationItems") ?? "",
      order: defaults.string(forKey: "navigationItemOrder") ?? "",
      showPhoneLibraryTab: defaults.object(forKey: "showPhoneLibraryTab") == nil || defaults.bool(forKey: "showPhoneLibraryTab"))
  }
  init(recommended: Bool, popular: Bool, start: String, hidden: String, order: String, showPhoneLibraryTab: Bool = true) {
    self.showPhoneLibraryTab = showPhoneLibraryTab
    showRecommended = recommended; showPopular = popular
    self.start = StartPage(rawValue: start) ?? .recommend
    self.hidden = Set(hidden.split(separator: ",").compactMap { StartPage(rawValue: String($0)) })
    var seen = Set<StartPage>()
    self.order = (order.split(separator: ",").compactMap { StartPage(rawValue: String($0)) } + StartPage.supported)
      .filter { StartPage.supported.contains($0) && seen.insert($0).inserted }
  }
  func allows(_ page: StartPage) -> Bool {
    StartPage.supported.contains(page) && !hidden.contains(page)
      && (page != .recommend || showRecommended) && (page != .popular || showPopular)
  }
  var visible: [StartPage] { order.filter { allows($0) } }
  #if os(macOS)
  var sidebarPages: [StartPage] { visible.filter(\.isSidebarPage) }
  func movingSidebarPage(_ page: StartPage, by delta: Int) -> [StartPage] {
    var items = order
    let indices = items.indices.filter { items[$0].isSidebarPage }
    guard let position = indices.firstIndex(where: { items[$0] == page }),
      indices.indices.contains(position + delta) else { return items }
    items.swapAt(indices[position], indices[position + delta])
    return items
  }
  #endif
  // Keep library links reachable when the account tab only shows Settings.
  var usesLibraryTab: Bool { showPhoneLibraryTab || !allows(.profile) }
  func phoneTab(for page: StartPage) -> Int {
    page.isLibrary && !usesLibraryTab ? StartPage.profile.phoneTab : page.phoneTab
  }
  var phoneStartTab: Int { phoneTab(for: resolvedStart) }
  var phoneTabs: [Int] {
    var seen = Set<Int>()
    return (visible.map(\.phoneTab) + [4]).filter { ($0 != 3 || usesLibraryTab) && seen.insert($0).inserted }
  }
  // Corrupt/imported preferences must still leave a reachable page.
  var resolvedStart: StartPage { allows(start) ? start : allows(.history) ? .history : visible.first ?? .profile }
}

/// Shared observable preferences keep every navigation surface in sync immediately.
struct NavigationCustomization: DynamicProperty {
  @AppStorage("showPhoneLibraryTab") var showPhoneLibraryTab = true
  @AppStorage("showRecommended") var recommended = true
  @AppStorage("showPopular") var popular = true
  @AppStorage("startPage") var start = StartPage.recommend.rawValue
  @AppStorage("hiddenNavigationItems") var hidden = ""
  @AppStorage("navigationItemOrder") var order = ""
  var preferences: BrowsePreferences {
    BrowsePreferences(recommended: recommended, popular: popular, start: start, hidden: hidden, order: order,
      showPhoneLibraryTab: showPhoneLibraryTab)
  }
  func setVisible(_ page: StartPage, _ visible: Bool) {
    var items = preferences.hidden
    if visible { items.remove(page) } else { items.insert(page) }
    if page == .recommend { recommended = visible }
    if page == .popular { popular = visible }
    hidden = StartPage.supported.filter { items.contains($0) }.map(\.rawValue).joined(separator: ",")
    start = preferences.resolvedStart.rawValue
  }
  func move(_ page: StartPage, by delta: Int) {
    #if os(macOS)
    let items = preferences.movingSidebarPage(page, by: delta)
    #else
    var items = preferences.order
    guard let index = items.firstIndex(of: page), items.indices.contains(index + delta) else { return }
    items.swapAt(index, index + delta)
    #endif
    order = items.map(\.rawValue).joined(separator: ",")
  }
  func reset() {
    recommended = true; popular = true; hidden = ""; order = ""; start = "recommend"
    showPhoneLibraryTab = true
  }
}

struct BrowsePreferenceFields: View {
  #if os(macOS)
  @AppStorage("macSidebarCollapseMode") private var sidebarMode = MacSidebarCollapseMode.icons
  #endif
  private var navigation = NavigationCustomization()
  @AppStorage("refreshHomeOnReturn") private var refresh = false
  private var customizablePages: [StartPage] {
    #if os(macOS)
    navigation.preferences.order.filter(\.isSidebarPage)
    #else
    navigation.preferences.order
    #endif
  }
  var body: some View {
    #if os(macOS)
    Picker("收起侧栏时", selection: $sidebarMode) {
      Text("仅保留图标").tag(MacSidebarCollapseMode.icons)
      Text("完全隐藏").tag(MacSidebarCollapseMode.hidden)
    }.pickerStyle(.segmented).accessibilityIdentifier("sidebar-collapse-mode")
    Text("收起为图标时保留个人中心和设置；完全隐藏时，两者进入导航菜单。")
      .font(.caption).foregroundStyle(.secondary)
    #endif
    Picker("启动时打开", selection: navigation.$start) {
      ForEach(navigation.preferences.visible) { Text($0.title).tag($0.rawValue) }
    }.accessibilityIdentifier("start-page")
    Toggle("返回首页时自动刷新", isOn: $refresh).accessibilityIdentifier("refresh-home-on-return")
    Text("关闭时保留推荐列表和浏览位置；开启后返回推荐首页会刷新并回到顶部。热门和分区不受影响。")
      .font(.caption).foregroundStyle(.secondary)
    #if os(iOS)
    if UIDevice.current.userInterfaceIdiom == .phone {
      Toggle("底栏显示资料库", isOn: navigation.$showPhoneLibraryTab)
        .disabled(!navigation.preferences.allows(.profile))
        .accessibilityIdentifier("show-phone-library-tab")
      Text(navigation.preferences.allows(.profile)
        ? "隐藏后仍可从「我的」进入观看记录、收藏、稍后再看和下载。"
        : "已隐藏「我的」，底栏会保留资料库入口。")
        .font(.caption).foregroundStyle(.secondary)
    }
    #endif
    DisclosureGroup("自定义导航项目") {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(customizablePages) { page in
          HStack(spacing: 8) {
            Toggle(page.title, isOn: Binding(get: { navigation.preferences.allows(page) },
              set: { navigation.setVisible(page, $0) }))
              .frame(maxWidth: .infinity, alignment: .leading)
              .disabled(navigation.preferences.visible.count == 1 && navigation.preferences.allows(page))
              .accessibilityIdentifier("show-\(page == .recommend ? "recommended" : page.rawValue)")
            Button { navigation.move(page, by: -1) } label: { Image(systemName: "chevron.up").frame(width: 36, height: 36).contentShape(.rect) }
              .disabled(customizablePages.first == page)
              .accessibilityLabel("上移\(page.title)").accessibilityIdentifier("move-up-\(page.rawValue)")
            Button { navigation.move(page, by: 1) } label: { Image(systemName: "chevron.down").frame(width: 36, height: 36).contentShape(.rect) }
              .disabled(customizablePages.last == page)
              .accessibilityLabel("下移\(page.title)").accessibilityIdentifier("move-down-\(page.rawValue)")
          }.buttonStyle(.borderless)
        }
      }.padding(.vertical, 8).interfaceAnimation(navigation.preferences.order)
    }
    #if os(macOS)
    Text("可隐藏和调整内容导航顺序。消息、观看记录、收藏、稍后再看和下载统一从个人中心进入；设置入口始终保留。")
      .font(.caption).foregroundStyle(.secondary)
    #else
    Text("可隐藏或调整每组内的顺序；手机底栏按各组第一个项目的位置排序。设置与登录入口始终保留，隐藏启动页后优先打开观看记录。")
      .font(.caption).foregroundStyle(.secondary)
    #endif
    Button("恢复首页与导航默认设置") {
      navigation.reset(); refresh = false
      #if os(macOS)
      sidebarMode = .icons
      #endif
    }
  }
}

/// Only the saved offset belongs to the session. Two transitioning scroll
/// views must not share a live ScrollPosition binding and overwrite each other.
@MainActor @Observable final class BrowsePosition {
  var offset: CGFloat = 0
  var resetRevision = 0
  func reset() { offset = 0; resetRevision += 1 }
}

struct RememberedScroll: ViewModifier {
  @Bindable var memory: BrowsePosition
  var tracking = true
  var scrollingChanged: ((Bool) -> Void)? = nil
  @State private var position = ScrollPosition(y: 0)
  @State private var userScrolling = false
  func body(content: Content) -> some View {
    content.scrollPosition($position)
      .onScrollPhaseChange { _, phase in
        userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        scrollingChanged?(phase != .idle)
      }
      .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y + $0.contentInsets.top) } action: { _, y in
        if tracking && userScrolling { memory.offset = y }
      }
      .onAppear { restore() }
      .onChange(of: memory.resetRevision) { restore() }
  }
  private func restore() {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { position.scrollTo(y: memory.offset) }
  }
}

/// Keep the phone navigation on both folded and expanded phone displays.
/// Only iPad uses the sidebar layout.
enum AdaptiveNavigationLayout {
  static func usesColumns(width: CGFloat, height: CGFloat, isTablet: Bool) -> Bool {
    isTablet
  }

  /// An unfolded phone can rotate without leaving the split player or forcing fullscreen.
  static func isExpandedWindow(_ size: CGSize) -> Bool {
    min(size.width, size.height) >= 480 && max(size.width, size.height) >= 700
  }
}
