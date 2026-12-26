import AVKit
import SwiftUI
import os

/// The window is taken from the player view, never from an arbitrary connected scene.
@MainActor @Observable final class MobilePlayerOrientation {
  @ObservationIgnored weak var window: UIWindow?
  @ObservationIgnored private var previous: UIInterfaceOrientation?
  @ObservationIgnored private var requestID = UUID()
  @ObservationIgnored private var pending: (UIInterfaceOrientationMask, Bool)?
  private static let log = Logger(subsystem: "com.wzk112.BilibiliNEXT.iOS", category: "orientation")
  var error: String?
  var interfaceOrientation: UIInterfaceOrientation { window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .unknown }
  func remember() {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    previous = interfaceOrientation
    error = nil
  }
  func landscape() {
    guard previous != nil else { return }
    request(.landscape, reportFailure: true)
  }
  func resumePendingRequest() {
    guard let pending else { return }
    request(pending.0, reportFailure: pending.1)
  }
  @discardableResult func restore() -> UIInterfaceOrientation? {
    guard let previous else { return nil }
    self.previous = nil
    let mask: UIInterfaceOrientationMask
    switch previous {
    case .landscapeLeft: mask = .landscapeLeft
    case .landscapeRight: mask = .landscapeRight
    case .portrait: mask = .portrait
    default: mask = .allButUpsideDown
    }
    request(mask, reportFailure: false)
    return previous
  }
  func waitForRotation(landscape: Bool) async {
    let deadline = ContinuousClock.now + .seconds(1.5)
    while ContinuousClock.now < deadline && error == nil {
      if (landscape ? interfaceOrientation.isLandscape : interfaceOrientation.isPortrait),
        window?.rootViewController?.transitionCoordinator == nil { break }
      do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
    }
  }
  private func request(_ mask: UIInterfaceOrientationMask, reportFailure: Bool) {
    requestID = UUID()
    let token = requestID
    pending = (mask, reportFailure)
    guard UIDevice.current.userInterfaceIdiom == .phone,
      let scene = window?.windowScene, scene.activationState == .foregroundActive,
      scene.session.role == .windowApplication else { return }
    pending = nil
    var controller = window?.rootViewController
    while let current = controller {
      current.setNeedsUpdateOfSupportedInterfaceOrientations()
      controller = current.presentedViewController
    }
    Self.log.info("Request orientation mask \(mask.rawValue) from \(scene.effectiveGeometry.interfaceOrientation.rawValue)")
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak self] failure in
      Task { @MainActor in
        Self.log.error("Orientation request rejected: \(failure.localizedDescription, privacy: .public)")
        guard let self, self.requestID == token, reportFailure else { return }
        self.error = "当前窗口未允许横向旋转，可旋转设备后重试。"
      }
    }
  }
}
struct MobilePlayerWindowReader: UIViewControllerRepresentable {
  let orientation: MobilePlayerOrientation
  var requestLandscape = false
  final class WindowController: UIViewController {
    var connect: ((UIWindow) -> Void)?
    var appeared: (() -> Void)?
    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if let window = view.window { connect?(window) }
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      // Resume geometry requests after the current presentation finishes.
      let complete = { [weak self] in
        guard let self, let window = self.view.window else { return }
        self.connect?(window)
        self.appeared?()
      }
      if let transition = transitionCoordinator {
        let scheduled = transition.animate(alongsideTransition: nil) { _ in
          DispatchQueue.main.async(execute: complete)
        }
        if !scheduled { DispatchQueue.main.async(execute: complete) }
      } else { DispatchQueue.main.async(execute: complete) }
    }
  }
  func makeUIViewController(context: Context) -> WindowController {
    let controller = WindowController()
    updateUIViewController(controller, context: context)
    return controller
  }
  func updateUIViewController(_ controller: WindowController, context: Context) {
    controller.connect = { [weak orientation] window in orientation?.window = window }
    controller.appeared = { [weak orientation] in
      if requestLandscape { orientation?.landscape() }
      else { orientation?.resumePendingRequest() }
    }
    if let window = controller.viewIfLoaded?.window { orientation.window = window }
  }
}

/// Inline and fullscreen use the same controls and gesture surface.
struct MobileVideoPlayer: View {
  @Environment(\.columnNavigation) private var columns
  @Bindable var store: Store
  var inlineVideoWidth: CGFloat? = nil
  @State private var fullscreen = false
  @State private var enteringFullscreen = false
  @State private var exitingFullscreen = false
  @State private var automaticFullscreen = false
  @State private var onScreen = false
  @State private var checkedInitialOrientation = false
  @State private var suppressAutomaticFullscreen = false
  @State private var orientation = MobilePlayerOrientation()
  private var expandedPhoneWindow: Bool {
    guard let size = orientation.window?.bounds.size else { return false }
    return AdaptiveNavigationLayout.isExpandedWindow(size)
  }
  var body: some View {
    ZStack {
      if fullscreen { Color.black }
      else {
        MobileVideoSurface(store: store, fullscreen: false, fittedWidth: inlineVideoWidth) {
          guard !enteringFullscreen else { return }
          automaticFullscreen = false
          if UIDevice.current.userInterfaceIdiom == .phone && !columns && !expandedPhoneWindow {
            orientation.remember()
            enteringFullscreen = true
          } else {
            fullscreen = true
          }
        }
      }
    }
    .background(MobilePlayerWindowReader(orientation: orientation))
    .onAppear { onScreen = true }
    .onDisappear {
      onScreen = false
      if !fullscreen {
        enteringFullscreen = false
        orientation.restore()
      }
    }
    .task(id: enteringFullscreen) {
      guard enteringFullscreen else { return }
      orientation.landscape()
      await orientation.waitForRotation(landscape: true)
      guard !Task.isCancelled, onScreen, store.showPlayer else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        fullscreen = true
        enteringFullscreen = false
      }
    }
    .task {
      guard UIDevice.current.userInterfaceIdiom == .phone, !columns, !expandedPhoneWindow, !checkedInitialOrientation else { return }
      checkedInitialOrientation = true
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      if onScreen && store.showPlayer && !expandedPhoneWindow && !fullscreen && !enteringFullscreen && !suppressAutomaticFullscreen
        && orientation.interfaceOrientation.isLandscape {
        automaticFullscreen = true
        fullscreen = true
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      // iPad rotation and multitasking resize the inline player; fullscreen is explicit.
      guard UIDevice.current.userInterfaceIdiom == .phone, !columns, !expandedPhoneWindow,
        !exitingFullscreen, orientation.window?.windowScene?.activationState == .foregroundActive else { return }
      let device = UIDevice.current.orientation
      store.orientationDiagnostics = ["device": String(device.rawValue), "onScreen": String(onScreen), "showPlayer": String(store.showPlayer)]
      if device.isPortrait {
        suppressAutomaticFullscreen = false
        if automaticFullscreen { fullscreen = false; automaticFullscreen = false }
      } else if device.isLandscape && store.showPlayer && onScreen
        && !fullscreen && !enteringFullscreen && !suppressAutomaticFullscreen {
        automaticFullscreen = true
        fullscreen = true
      }
    }
    .onChange(of: store.showPlayer) {
      if !store.showPlayer {
        enteringFullscreen = false
        exitingFullscreen = false
        fullscreen = false
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      orientation.resumePendingRequest()
    }
    .fullScreenCover(isPresented: $fullscreen, onDismiss: {
      exitingFullscreen = false
      store.playback.endTemporarySpeed()
      orientation.restore()
    }) {
      GeometryReader { geometry in
        MobileVideoSurface(store: store, fullscreen: true) {
          suppressAutomaticFullscreen = true
          automaticFullscreen = false
          exitingFullscreen = true
        }.frame(width: geometry.size.width, height: geometry.size.height)
      }
      .background(MobilePlayerWindowReader(orientation: orientation))
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
        if !exitingFullscreen && !automaticFullscreen && !orientation.interfaceOrientation.isLandscape {
          orientation.landscape()
        }
      }
      .task(id: exitingFullscreen) {
        guard exitingFullscreen else { return }
        // Keep the video covering the page until the original window orientation is back.
        if let previous = orientation.restore(), previous.isPortrait {
          await orientation.waitForRotation(landscape: false)
        }
        guard !Task.isCancelled, exitingFullscreen else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { fullscreen = false }
      }
      .background(Color.black.ignoresSafeArea()).statusBarHidden()
      .alert("无法调整屏幕方向", isPresented: Binding(get: { orientation.error != nil }, set: { if !$0 { orientation.error = nil } })) {
        Button("好") { orientation.error = nil }
      } message: { Text(orientation.error ?? "") }
    }
  }
}

struct MobileVideoSurface: View {
  @Bindable var store: Store
  let fullscreen: Bool
  var fittedWidth: CGFloat? = nil
  var toggleFullscreen: () -> Void
  private var pip: MobilePiPSession { store.mobilePiP }
  @State private var visible = true
  @State private var sliderPosition: Double?
  @State private var gesturePosition: Double?
  @State private var settings = false
  @State private var interaction = UUID()
  @AppStorage("danmakuEnabled") private var danmaku = true
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  private var seeking: Bool { sliderPosition != nil || gesturePosition != nil }
  private var idleKey: String {
    "\(interaction):\(visible):\(store.playback.isPlaying):\(store.playback.loading):\(store.playback.buffering):\(store.playback.isBoosting):\(seeking):\(settings):\(scenePhase):\(voiceOver)"
  }
  private func wakeControls() { visible = true; interaction = UUID() }
  private func toggleControls() { visible.toggle(); interaction = UUID() }
  private var duration: Double {
    store.playback.durationSeconds.isFinite ? max(0, store.playback.durationSeconds) : 0
  }
  private var displayedPosition: Double {
    let seconds = sliderPosition ?? gesturePosition ?? store.playback.seekTargetSeconds
      ?? store.playback.positionSeconds
    return seconds.isFinite ? min(max(0, seconds), duration) : 0
  }
  var body: some View {
    ZStack {
      MobileNativePlayer(store: store, pip: pip, fullscreen: fullscreen, onSwipeDown: {
        if fullscreen { toggleFullscreen() } else { store.returnFromPlayer() }
      }, onSwipeUp: fullscreen ? nil : toggleFullscreen,
        onSingleTap: toggleControls, onSeekPreview: { gesturePosition = $0 })
        .frame(width: fittedWidth)
        .ignoresSafeArea(edges: fullscreen ? .all : [])

      Group {
        VStack(spacing: 0) {
          LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: fullscreen ? 100 : 64)
          Spacer(minLength: 0)
          LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            .frame(height: fullscreen ? 130 : 64)
        }.ignoresSafeArea(edges: fullscreen ? .all : []).allowsHitTesting(false)
        VStack(spacing: 0) {
          HStack(spacing: fullscreen ? 24 : 16) {
            if fullscreen {
              Button(action: toggleFullscreen) {
                Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(.rect)
              }.accessibilityLabel("返回播放页").accessibilityIdentifier("player-fullscreen-back")
            }
            Menu {
              if let streams = store.playback.streams {
                ForEach(Array(Set(streams.videos.map(\.id))).sorted(by: >), id: \.self) { quality in
                  Button(streams.names[quality] ?? String(quality)) { store.playback.selectQuality(quality, api: store.api) }
                }
              } else { Text("播放地址准备中") }
            } label: {
              Text(store.playback.streams?.names[store.playback.selectedQuality] ?? "清晰度").lineLimit(1)
            }.accessibilityLabel("清晰度")
            Button { danmaku.toggle() } label: {
              Image(systemName: danmaku ? "text.bubble.fill" : "text.bubble").frame(width: 44, height: 44).contentShape(.rect)
            }.accessibilityLabel(danmaku ? "关闭弹幕" : "开启弹幕")
            Menu {
              ForEach([0.5, 0.75, 1, 1.25, 1.5, 2, 3], id: \.self) { speed in
                Button("\(speed.formatted())×") { store.playback.setSpeed(Float(speed)) }
              }
            } label: { Text("\(Double(store.playback.speed).formatted())×") }.accessibilityLabel("倍速")
            Spacer(minLength: 0)
            Menu {
              Button("关闭字幕") { Task { await store.extras.selectSubtitle("", api: store.api) } }
              ForEach(store.extras.subtitles) { track in
                Button(track.title) { Task { await store.extras.selectSubtitle(track.id, api: store.api) } }
              }
              ForEach(store.extras.chapters) { chapter in
                Button(chapter.title) { store.playback.seek(to: chapter.start) }
              }
              Button("弹幕设置") { settings = true }
              Button("画中画") { pip.toggle() }.disabled(pip.controller?.isPictureInPicturePossible != true)
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect) }.accessibilityLabel("播放器设置")
          }.frame(minHeight: 44).padding(.horizontal, 12)
            .simultaneousGesture(TapGesture().onEnded { wakeControls() })
          Spacer(minLength: 0)
          if fullscreen {
            HStack {
              Text(store.playback.detail?.video.title ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
              Spacer()
            }.padding(.horizontal, 16).padding(.bottom, 4)
          }
          HStack(spacing: 12) {
            Button { store.togglePlayback() } label: {
              Image(systemName: store.playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 44, height: 44).contentShape(.rect)
            }.accessibilityLabel("播放或暂停")
              .accessibilityValue(store.playback.isPlaying ? "正在播放" : "已暂停")
              .accessibilityIdentifier("player-play-pause")
            Text(clock(displayedPosition)).font(.caption.monospacedDigit())
            MobileProgressSlider(value: displayedPosition, duration: duration) { position in
              sliderPosition = position
            } onFinish: { target in
              if let target, duration > 0 { store.playback.seek(to: target) }
              sliderPosition = nil
            }.frame(maxWidth: .infinity, minHeight: 44)
            Text(clock(store.playback.durationSeconds)).font(.caption.monospacedDigit())
            Button(action: toggleFullscreen) {
              Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44).contentShape(.rect)
            }.accessibilityLabel(fullscreen ? "退出全屏" : "全屏")
              .accessibilityIdentifier("player-fullscreen-toggle")
          }.frame(minHeight: 44).padding(.horizontal, 12)
            .simultaneousGesture(TapGesture().onEnded { wakeControls() })
        }.padding(.horizontal, fullscreen ? 16 : 0).padding(.vertical, fullscreen ? 8 : 0)
          // Keep transport controls usable in narrow windows at accessibility text sizes.
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .font(.subheadline.weight(.medium)).buttonStyle(.plain).foregroundStyle(.white).tint(.white)
      // Keep menus mounted, but leave the space between the two rows to the video gestures.
      }.opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
      if store.playback.loading || store.playback.buffering {
        ProgressView(store.playback.loading ? store.playback.loadingMessage : "正在缓冲…")
          .font(.caption).tint(.white).foregroundStyle(.white).allowsHitTesting(false)
      }
      if let error = store.playback.error {
        VStack(spacing: 8) {
          Text(error).font(.caption).lineLimit(3)
          Button("重试播放") { store.playback.retry(api: store.api) }
        }.padding(12).foregroundStyle(.white).background(.black.opacity(0.8), in: .rect(cornerRadius: 8))
          .padding(.horizontal, 24).padding(.vertical, 50)
      }
    }.background {
      if fittedWidth != nil {
        Color.black.onTapGesture(perform: toggleControls).accessibilityHidden(true)
      } else {
        Color.black
      }
    }
      .onChange(of: scenePhase) {
        if scenePhase != .active {
          sliderPosition = nil
          gesturePosition = nil
          store.playback.endTemporarySpeed()
        }
      }
      .onChange(of: store.playback.isPlaying) { if !store.playback.isPlaying { visible = true } }
      .onChange(of: seeking) { wakeControls() }
      .onChange(of: settings) { wakeControls() }
      .onChange(of: store.playback.generation) {
        sliderPosition = nil
        gesturePosition = nil
        wakeControls()
      }
      .onChange(of: store.playerControlsRevision) { wakeControls() }
      .task(id: idleKey) {
        guard visible, store.playback.isPlaying, !store.playback.loading, !store.playback.buffering, !store.playback.isBoosting,
          !seeking, !settings, scenePhase == .active, !voiceOver else { return }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        visible = false
      }
      .sheet(isPresented: $settings) { MobileDanmakuSettings() }
  }
}

private struct MobileProgressSlider: UIViewRepresentable {
  let value: Double
  let duration: Double
  var onPreview: (Double) -> Void
  var onFinish: (Double?) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(slider: self) }

  func makeUIView(context: Context) -> UISlider {
    let control = UISlider()
    control.accessibilityLabel = "播放进度"
    control.accessibilityIdentifier = "player-progress"
    control.minimumTrackTintColor = .white
    control.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.35)
    control.setThumbImage(thumb(size: 14, color: .white), for: .normal)
    control.setThumbImage(thumb(size: 18, color: .white), for: .highlighted)
    control.setThumbImage(thumb(size: 14, color: UIColor.white.withAlphaComponent(0.45)), for: .disabled)
    let coordinator = context.coordinator
    control.addTarget(coordinator, action: #selector(Coordinator.started(_:)), for: .touchDown)
    control.addTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
    control.addTarget(coordinator, action: #selector(Coordinator.finished(_:)), for: [.touchUpInside, .touchUpOutside])
    control.addTarget(coordinator, action: #selector(Coordinator.cancelled), for: .touchCancel)
    return control
  }

  func updateUIView(_ control: UISlider, context: Context) {
    context.coordinator.slider = self
    control.isEnabled = duration > 0
    let maximum = Float(max(1, duration))
    if control.maximumValue != maximum { control.maximumValue = maximum }
    if !control.isTracking && !context.coordinator.dragging { control.value = Float(value) }
    control.accessibilityValue = clock(value)
  }

  private func thumb(size: CGFloat, color: UIColor) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
      color.setFill()
      context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
    }
  }

  @MainActor final class Coordinator: NSObject {
    var slider: MobileProgressSlider
    private(set) var dragging = false
    init(slider: MobileProgressSlider) { self.slider = slider }

    @objc func started(_ control: UISlider) {
      dragging = true
      slider.onPreview(Double(control.value))
    }
    @objc func changed(_ control: UISlider) {
      if dragging || control.isTracking { slider.onPreview(Double(control.value)) }
      else { slider.onFinish(Double(control.value)) }
    }
    @objc func finished(_ control: UISlider) {
      dragging = false
      slider.onFinish(Double(control.value))
    }
    @objc func cancelled() {
      dragging = false
      slider.onFinish(nil)
    }
  }
}
