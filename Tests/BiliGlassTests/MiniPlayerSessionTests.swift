import AVFoundation
import Testing
@testable import BiliGlass

@MainActor struct MiniPlayerSessionTests {
  @Test func disabledMiniPlayerStopsOnReturnAndNavigationUnlessAudioWasRequested() throws {
    let suite = "navigation-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "showNavigationMiniPlayer")
    let store = Store(navigationDefaults: defaults)
    for keepAudio in [false, true] {
      defaults.set(keepAudio, forKey: "keepAudioWithoutMiniPlayer")
      for directReturn in [false, true] {
        store.playback.player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        store.isPlaybackOpen = true; store.showPlayer = true
        if directReturn { store.leavePlayer() } else { store.navigate(.messages) }
        #expect(!store.showPlayer && !store.showsMiniPlayer)
        #expect(store.isPlaybackOpen == keepAudio)
        #expect((store.playback.player.currentItem != nil) == keepAudio)
        store.closeMiniPlayer()
      }
    }
  }
  @Test func relatedVideoBackRestoresPreviousQueueAndASeparateRootClearsTheStack() {
    let store = Store()
    defer { store.closeMiniPlayer() }
    let video = Video(bvid: "previous", title: "A", cover: "", author: "", duration: 100, views: 0)
    store.isPlaybackOpen = true; store.showPlayer = true
    store.playback.detail = Detail(video: video, description: "", pages: [])
    store.playback.selectedCID = 55
    store.playQueue = [PlaybackQueueItem(bvid: "previous", cid: 55, title: "P2")]
    store.queueTitle = "收藏"
    store.openRelated("next")
    #expect(store.canReturnToVideo && store.playQueue.isEmpty)
    store.goBackFromVideo()
    #expect(store.showPlayer && !store.canReturnToVideo)
    #expect(store.playback.requestedBVID == "previous" && store.playQueue.first?.cid == 55)
    #expect(store.queueTitle == "收藏")
    store.playback.detail = Detail(video: video, description: "", pages: [])
    store.openRelated("next")
    store.open("another")
    #expect(!store.canReturnToVideo)
  }
  @Test func navigationAndReturnKeepTheSamePlaybackItem() {
    let store = Store()
    let item = AVPlayerItem(asset: AVMutableComposition())
    store.playback.player.replaceCurrentItem(with: item)
    store.isPlaybackOpen = true; store.showPlayer = true
    let generation = store.playback.generation
    #expect(!store.showsMiniPlayer)
    store.leavePlayer()
    #expect(store.showsMiniPlayer)
    #expect(store.playback.player.currentItem === item)
    store.returnToPlayer()
    store.navigate(.web)
    #expect(store.showsMiniPlayer)
    #expect(store.playback.player.currentItem === item)
    #expect(store.playback.generation == generation)
    store.navigate(.messages)
    #expect(store.showsMiniPlayer)
    #expect(store.playback.player.currentItem === item)
    store.returnToPlayer()
    #expect(store.showPlayer); #expect(!store.showsMiniPlayer)
    #expect(store.playback.player.currentItem === item)
    #expect(store.playback.generation == generation)
    store.closeMiniPlayer()
    #expect(!store.showsMiniPlayer); #expect(!store.showPlayer)
    #expect(store.playback.player.currentItem == nil)
    #expect(store.playback.generation != generation)
  }

  @Test func returningWithoutAnOpenSessionDoesNotOpenAnEmptyPlayer() {
    let store = Store()
    store.returnToPlayer()
    #expect(!store.showPlayer); #expect(!store.showsMiniPlayer)
  }

  @Test func websiteCanReadCSRFButNotTheSessionCookie() throws {
    let csrf = try #require(WebSession.cookie(name: "bili_jct", value: "fixture-csrf"))
    let session = try #require(WebSession.cookie(name: "SESSDATA", value: "fixture-session"))
    #expect(!csrf.isHTTPOnly); #expect(session.isHTTPOnly)
    #expect(csrf.isSecure); #expect(session.isSecure)
    #expect(csrf.domain == ".bilibili.com"); #expect(csrf.path == "/")
  }
}
