import SwiftUI

struct AccountHistoryEntry: Identifiable {
  var id: String { "\(video.bvid):\(cid)" }
  let video: Video
  let cid: Int
  let progress: Int
  let viewedAt: Date
  let part: String
  var isLocal = false
  var archiveID: Int?
  var isFavorite = false
  /// A history row describes one episode. A removed episode may fall back to P1.
  func position(for selectedCID: Int, localPosition: @autoclosure () -> Double) -> Double {
    if isLocal && cid == 0 { return localPosition() }
    guard selectedCID > 0, selectedCID == cid, progress > 0 else { return 0 }
    return Double(progress)
  }
  var progressLabel: String {
    if progress < 0 || (video.duration > 0 && progress >= video.duration) { return "已看完" }
    return "看到 " + String(format: "%d:%02d", progress / 60, progress % 60)
  }
  func matches(query: String, unfinishedOnly: Bool) -> Bool {
    if unfinishedOnly && (progress < 0 || (video.duration > 0 && progress >= video.duration)) { return false }
    let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return keyword.isEmpty || [video.title, video.author, video.bvid, part].contains {
      $0.localizedCaseInsensitiveContains(keyword)
    }
  }
  /// The account feed and this device can contain different episodes of one video.
  /// Keep the most recently watched episode, without assigning an unknown legacy CID.
  static func merged(remote: [Self], local: [HistoryEntry], accountID: String?) -> [Self] {
    var newest: [String: Self] = [:]
    for entry in remote.sorted(by: { $0.viewedAt > $1.viewedAt }) {
      if newest[entry.video.bvid] == nil { newest[entry.video.bvid] = entry }
    }
    for entry in local where entry.accountID == nil || entry.accountID == accountID || entry.accountID == "guest" {
      guard newest[entry.video.bvid].map({ $0.viewedAt < entry.date }) ?? true else { continue }
      let cid = entry.lastCID ?? (entry.positions.count == 1 ? Int(entry.positions.keys.first ?? "") : nil) ?? 0
      let seconds = entry.positions["\(cid)"] ?? 0
      let progress = seconds.isFinite && seconds >= 0 && seconds < Double(Int.max) ? Int(seconds) : 0
      let account = newest[entry.video.bvid]
      newest[entry.video.bvid] = Self(video: entry.video, cid: cid, progress: progress,
        viewedAt: entry.date, part: "", isLocal: true,
        archiveID: account?.archiveID, isFavorite: account?.isFavorite ?? false)
    }
    return newest.values.sorted {
      $0.viewedAt == $1.viewedAt ? $0.id < $1.id : $0.viewedAt > $1.viewedAt
    }
  }
  static func parse(_ json: [String: Any]) -> Self? {
    let history = json["history"] as? [String: Any] ?? [:]
    guard history["business"] as? String == "archive",
      let bvid = history["bvid"] as? String, videoID(bvid) == bvid else { return nil }
    return Self(video: Video(bvid: bvid, title: cleanTitle(json["title"] as? String ?? "视频"),
      cover: json["cover"] as? String ?? "", author: json["author_name"] as? String ?? "",
      duration: json["duration"] as? Int ?? 0, views: 0),
      cid: history["cid"] as? Int ?? 0, progress: json["progress"] as? Int ?? 0,
      viewedAt: Date(timeIntervalSince1970: (json["view_at"] as? NSNumber)?.doubleValue ?? 0),
      part: history["part"] as? String ?? "",
      archiveID: (history["oid"] as? Int).flatMap { $0 > 0 ? $0 : nil },
      isFavorite: json["is_fav"] as? Bool == true || json["is_fav"] as? Int == 1)
  }
}

@MainActor @Observable final class AccountHistory {
  var items: [AccountHistoryEntry] = []
  var loading = false
  var hasMore = true
  var error: String?
  private var cursor: [String: String] = [:]
  private var generation = UUID()
  private var owner: String?
  private var updatedAt: Date?
  private var authentication: UUID?
  private(set) var deleting = false
  var deletionError: String?
  func reset() {
    generation = UUID(); items = []; cursor = [:]; owner = nil
    loading = false; hasMore = true; updatedAt = nil; error = nil
    authentication = nil; deleting = false; deletionError = nil
  }
  func remove(_ entry: AccountHistoryEntry, api: API) async {
    guard !deleting, let aid = entry.archiveID, aid > 0, api.signedIn,
      authentication == api.authenticationGeneration,
      items.contains(where: { $0.archiveID == aid && $0.video.bvid == entry.video.bvid }) else { return }
    let auth = api.authenticationGeneration
    deleting = true
    deletionError = nil
    defer { if auth == authentication { deleting = false } }
    do {
      _ = try await api.post("/x/v2/history/delete", ["kid": "archive_\(aid)"])
      guard auth == authentication && auth == api.authenticationGeneration else { return }
      // Ignore pages requested before the server confirmed removal.
      generation = UUID()
      loading = false
      items.removeAll { $0.archiveID == aid }
    } catch {
      if auth == authentication && !(error is CancellationError) { deletionError = error.localizedDescription }
    }
  }
  func load(api: API, refresh: Bool = false, preserveOlderPages: Bool = false) async {
    let currentOwner = api.cookies["DedeUserID"] ?? (api.signedIn ? "signed-in" : "guest")
    if currentOwner != owner || authentication != api.authenticationGeneration {
      reset(); owner = currentOwner; authentication = api.authenticationGeneration
    }
    guard api.signedIn else { error = "登录后查看账号历史"; return }
    if refresh { generation = UUID(); loading = false }
    guard !loading, refresh || hasMore else { return }
    let token = generation
    let requestAuth = api.authenticationGeneration
    let previous = refresh ? [:] : cursor
    var query = previous
    query["type"] = "archive"; query["ps"] = "30"
    loading = true; error = nil
    do {
      let data = try await api.request("/x/web-interface/history/cursor", query)
      try Task.checkCancellation()
      guard token == generation else { return }
      guard requestAuth == api.authenticationGeneration else { throw CancellationError() }
      let list = data["list"] as? [[String: Any]] ?? []
      let parsed = list.compactMap(AccountHistoryEntry.parse)
      var seen = Set(refresh ? [] : items.map(\.id))
      let unique = parsed.filter { seen.insert($0.id).inserted }
      let raw = data["cursor"] as? [String: Any] ?? [:]
      let next = ["max": String((raw["max"] as? NSNumber)?.int64Value ?? 0),
        "view_at": String((raw["view_at"] as? NSNumber)?.int64Value ?? 0),
        "business": raw["business"] as? String ?? ""]
      // A foreground refresh should not throw away pages below the visible row.
      // Only reuse the old cursor when the refreshed window overlaps our list.
      if preserveOlderPages, refresh, next["max"] != "0", let last = unique.last,
        let boundary = items.firstIndex(where: { $0.id == last.id }), boundary + 1 < items.count {
        items = unique + items.dropFirst(boundary + 1).filter { seen.insert($0.id).inserted }
        updatedAt = .now
        loading = false
        return
      }
      items = refresh ? unique : items + unique
      // Even an unrenderable/deleted item advances the server cursor.
      hasMore = !list.isEmpty && next != previous && next["max"] != "0"
      cursor = next; loading = false
      if previous.isEmpty { updatedAt = .now }
    } catch {
      guard token == generation else { return }
      loading = false
      if !(error is CancellationError) { self.error = error.localizedDescription }
    }
  }
  func loadIfNeeded(api: API, now: Date = .now) async {
    let currentOwner = api.cookies["DedeUserID"] ?? (api.signedIn ? "signed-in" : "guest")
    if owner == currentOwner && authentication == api.authenticationGeneration {
      guard !loading else { return }
      if let updatedAt, now.timeIntervalSince(updatedAt) < 15 { return }
    }
    await load(api: api, refresh: true, preserveOlderPages: true)
  }
}

struct AccountHistoryRemoval: ViewModifier {
  @Binding var entry: AccountHistoryEntry?
  @Bindable var history: AccountHistory
  let api: API
  func body(content: Content) -> some View {
    content.confirmationDialog("删除这条账号观看记录？", isPresented: Binding(
      get: { entry != nil }, set: { if !$0 { entry = nil } }), titleVisibility: .visible,
      presenting: entry) { row in
        Button("删除账号记录", role: .destructive) { Task { await history.remove(row, api: api) } }
      } message: { row in
        Text("将从当前账号的观看历史中删除《\(row.video.title)》。本机记录仍会保留。")
      }
      .alert("删除账号记录失败", isPresented: Binding(
        get: { history.deletionError != nil }, set: { if !$0 { history.deletionError = nil } })
      ) { Button("好") { history.deletionError = nil } } message: { Text(history.deletionError ?? "") }
      .onChange(of: api.authenticationGeneration) { entry = nil }
  }
}

#if os(macOS)
struct HistoryPage: View {
  @Bindable var store: Store
  @Environment(\.scenePhase) private var phase
  @AppStorage("historySource") private var source = "account"
  @AppStorage("syncWatchHistory") private var syncWatchHistory = true
  @State private var query = ""
  @State private var unfinishedOnly = false
  @State private var removal: AccountHistoryEntry?
  @State private var accountRemoval: AccountHistoryEntry?
  private var combined: [AccountHistoryEntry] {
    AccountHistoryEntry.merged(remote: source == "local" ? [] : store.accountHistory.items,
      local: store.history, accountID: store.api.cookies["DedeUserID"])
      .filter { $0.matches(query: query, unfinishedOnly: unfinishedOnly) }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text("观看记录").font(AppLayout.pageTitle)
          Spacer()
          Picker("记录来源", selection: $source) {
            Text("账号历史").tag("account")
            Text("本机记录").tag("local")
          }.pickerStyle(.segmented).frame(width: 220)
          if source == "local" && !store.history.isEmpty {
            Button("清空本机记录") { store.history = []; store.persistHistory() }
          }
        }
        HStack {
          TextField("搜索标题、UP 主或 BV 号", text: $query).textFieldStyle(.roundedBorder)
          Toggle("只看未看完", isOn: $unfinishedOnly)
        }
        if source == "account" {
          if !store.api.signedIn {
            ContentUnavailableView {
              Label("登录后查看账号历史", systemImage: "clock.badge.person.crop")
            } actions: { Button("登录") { store.login() } }
          } else {
            Text("账号与本机记录，按最近观看合并").font(.callout).foregroundStyle(.secondary)
            if !syncWatchHistory {
              Text("观看进度同步已关闭，新记录仅保存在本机。").font(.caption).foregroundStyle(.secondary)
            } else if let error = store.historySync.error {
              Text(error + "。本机记录已保留。").font(.caption).foregroundStyle(.secondary)
            }
            AppGlassContainer(spacing: 0) {
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 390), spacing: 18)], spacing: 20) {
                ForEach(combined) { entry in
                  Button { store.openHistory(entry) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                      VideoCard(video: entry.video, showsViews: false)
                      HStack {
                        Text(entry.viewedAt.formatted(AppDateFormat.timestamp))
                        if entry.isLocal { Text("本机").font(.caption2) }
                        if entry.isFavorite {
                          Image(systemName: "star.fill").foregroundStyle(.orange)
                            .help("已收藏").accessibilityLabel("已收藏")
                        }
                        Spacer()
                        Text(entry.progressLabel)
                      }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                    }.contentShape(.rect(cornerRadius: 22))
                  }.buttonStyle(.plain)
                    .contextMenu {
                      if entry.archiveID != nil {
                        Button("删除账号记录…", systemImage: "trash", role: .destructive) { accountRemoval = entry }
                          .disabled(store.accountHistory.deleting)
                      }
                    }
                }
              }
            }
            if combined.isEmpty && !store.accountHistory.loading && store.accountHistory.error == nil {
              ContentUnavailableView("暂无视频观看记录", systemImage: "clock")
            }
            LoadMoreFooter(loading: store.accountHistory.loading, hasMore: store.accountHistory.hasMore,
              error: store.accountHistory.error, count: store.accountHistory.items.count) {
                Task { await store.accountHistory.load(api: store.api) }
              }
          }
        } else {
          Text("仅保存在这台 Mac 上的播放记录").font(.callout).foregroundStyle(.secondary)
          if store.history.isEmpty { ContentUnavailableView("还没有本机记录", systemImage: "clock") }
          AppGlassContainer(spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 390), spacing: 18)], spacing: 20) {
              ForEach(combined) { entry in
                VStack(alignment: .leading, spacing: 4) {
                  Button { store.openHistory(entry) } label: { VideoCard(video: entry.video) }.buttonStyle(.plain)
                  HStack {
                    Text(entry.progressLabel).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { removal = entry } label: { Image(systemName: "trash") }
                      .accessibilityLabel("移除本机记录")
                  }.padding(.horizontal, 12)
                }
              }
            }
          }
        }
      }.padding(AppLayout.pageInset)
    }.modifier(AccountHistoryRemoval(entry: $accountRemoval, history: store.accountHistory, api: store.api))
      .confirmationDialog("移除这条本机观看记录？", isPresented: Binding(
      get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { entry in
        Button("移除本机记录", role: .destructive) {
          store.history.removeAll { $0.video.bvid == entry.video.bvid &&
            ($0.accountID == nil || $0.accountID == "guest" || $0.accountID == store.api.cookies["DedeUserID"]) }
          store.persistHistory()
        }
      }.task(id: "\(source):\(store.account?.mid ?? 0):\(phase):\(store.showPlayer)") {
      if source == "account", phase == .active, !store.showPlayer, store.api.signedIn {
        await store.accountHistory.loadIfNeeded(api: store.api)
      }
    }
  }
}

#endif
