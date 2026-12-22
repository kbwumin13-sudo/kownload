import Cocoa
import Quartz
import Carbon
import FlutterMacOS
import UniformTypeIdentifiers
import window_manager

enum GlassEffectCompatibility {
  // This public setter is available at runtime on macOS 27, even when the app
  // was compiled with an earlier SDK that cannot name the Swift property.
  @discardableResult
  static func enableInteraction(on view: NSObject) -> Bool {
    guard view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) else { return false }
    view.setValue(true, forKey: "effectIsInteractive")
    return true
  }
}

@available(macOS 26.0, *)
private final class PanelGlassEffectView: NSGlassEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    // NSGlassEffectView's default hit test can consume the event at the glass
    // itself. Route into its actual content, including desktop_drop's receiver.
    // hitTest takes coordinates in the receiver's superview, not its bounds.
    let local = convert(point, from: superview)
    guard bounds.contains(local) else { return nil }
    if let content = contentView, let parent = content.superview,
       let hit = content.hitTest(parent.convert(local, from: self)) { return hit }
    return super.hitTest(point)
  }
}

/// kownload lives in the menu bar. Info.plist's LSUIElement keeps every launch
/// free of a Dock icon; a stored "show in Dock" choice, read before any window
/// shows, makes it a regular app with a Dock icon and a ⌘Tab entry.
enum DockPreference {
  static let key = "ShowInDock"

  static func showInDock(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }

  static func store(_ show: Bool, in defaults: UserDefaults = .standard) {
    defaults.set(show, forKey: key)
  }

  static func policy(showInDock: Bool) -> NSApplication.ActivationPolicy {
    showInDock ? .regular : .accessory
  }

  static func launchPolicy(_ defaults: UserDefaults = .standard) -> NSApplication.ActivationPolicy {
    policy(showInDock: showInDock(defaults))
  }
}

/// Owns one Carbon registration. Register the replacement first so a conflict
/// never removes the user's working shortcut.
final class PanelHotKey {
  private static let signature: OSType = 0x6B776C64 // kwld
  private var reference: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var key: (code: UInt32, modifiers: UInt32)?
  private var identifier: UInt32 = 0
  var onPressed: (() -> Void)?

  func register(keyCode: UInt32, modifiers: UInt32) -> OSStatus {
    if let key = key, reference != nil, key.code == keyCode, key.modifiers == modifiers { return noErr }
    if handler == nil {
      var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
        guard let event = event, let context = context else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<PanelHotKey>.fromOpaque(context).takeUnretainedValue()
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
        guard status == noErr, hotKeyID.signature == PanelHotKey.signature,
              hotKeyID.id == owner.identifier else { return OSStatus(eventNotHandledErr) }
        owner.onPressed?()
        return noErr
      }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
      guard status == noErr else { return status }
    }
    let nextID = identifier &+ 1
    var replacement: EventHotKeyRef?
    let status = RegisterEventHotKey(keyCode, modifiers,
      EventHotKeyID(signature: Self.signature, id: nextID), GetApplicationEventTarget(), 0, &replacement)
    guard status == noErr, let replacement = replacement else { return status == noErr ? OSStatus(paramErr) : status }
    let previous = reference
    reference = replacement
    identifier = nextID
    key = (keyCode, modifiers)
    if let previous = previous { UnregisterEventHotKey(previous) }
    return status
  }

  func unregister() {
    if let reference = reference { UnregisterEventHotKey(reference) }
    if let handler = handler { RemoveEventHandler(handler) }
    reference = nil
    handler = nil
    key = nil
  }

  deinit { unregister() }
}

class MainFlutterWindow: NSWindow, NSToolbarDelegate {
  enum Presentation: String { case panel, settings }
  private struct PresentationTransition {
    let start: NSRect
    let end: NSRect
    let startTime: TimeInterval
    let duration: TimeInterval
  }
  private enum ManagementToolbar {
    static let back = NSToolbarItem.Identifier("kownload.back")
    static let sections = NSToolbarItem.Identifier("kownload.sections")
    static let inspector = NSToolbarItem.Identifier("kownload.inspector")
    static let newTask = NSToolbarItem.Identifier("kownload.newTask")
    static let destinations = ["tasks", "general", "download"]
    static let labels = ["下载列表", "通用", "下载"]
  }
  private(set) var presentation: Presentation = .panel
  private var panelSize = NSSize(width: 620, height: 260)
  private var settingsSize = NSSize(width: 1100, height: 720)
  private var settingsOrigin: NSPoint?
  private var changingPresentation = false
  private var presentationTransition: PresentationTransition?
  private var presentationTimer: Timer?
  private var transientActive = false
  private var trackingMenus = Set<ObjectIdentifier>()
  private var lastVisibility: Bool?
  private var toolbarSection = "general"
  private var toolbarModal = false
  private weak var sectionControl: NavigationLens?
  private var inspectorVisible = false
  private var inspectorEnabled = false
  private let pointerRouter = MouseEventRouter()
  private weak var pointerController: NSViewController?
  private var containerController: NSViewController?
  private var appearanceChannel: FlutterMethodChannel?
  static var pendingTorrentFiles = [String]()
  private var panelChannel: FlutterMethodChannel?
  private var downloadStatus: DownloadStatusItem?
  private var browserProfileChannel: FlutterMethodChannel?
  private var identityChannel: FlutterMethodChannel?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private let hotKey = PanelHotKey()
  // Also used by the native harness without starting a Flutter engine.
  var sendPanelEvent: ((String, Any?) -> Void)?
  // Replaced in the native harness, which must never move the user's focus.
  var menuBarOwner: () -> pid_t? = { NSWorkspace.shared.menuBarOwningApplication?.processIdentifier }
  lazy var menuBarHandoff: () -> Void = { [weak self] in self?.reactivateThroughDock() }
  // Shows a folder or file chooser and reports the chosen URLs, nil when
  // cancelled. The settings window hosts it as a sheet; the borderless
  // floating panel cannot, so the chooser runs modally above it.
  lazy var presentOpenPanel: (NSOpenPanel, @escaping ([URL]?) -> Void) -> Void = { [weak self] picker, done in
    let finish = { (response: NSApplication.ModalResponse) in done(response == .OK ? picker.urls : nil) }
    if let self = self, self.presentation == .settings, self.isVisible {
      picker.beginSheetModal(for: self, completionHandler: finish)
    } else {
      finish(picker.runModal())
    }
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { presentation == .settings }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Escape must reach Flutter's text input/IME before any panel dismissal.
    if event.keyCode == 53 { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if presentation == .settings, event.charactersIgnoringModifiers?.lowercased() == "f",
       flags.contains([.command, .control]), !flags.contains(.option), !flags.contains(.shift) {
      toggleFullScreen(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  fileprivate var acceptsLinkDrop: Bool { presentation == .panel && !transientActive }

  override func resignKey() {
    pointerRouter.reset()
    super.resignKey()
    dismissPanelAfterFocusChange()
  }

  private func dismissPanelAfterFocusChange() {
    // Let AppKit attach sheets or begin menu tracking in this same event turn.
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.presentation == .panel, !self.changingPresentation,
            self.isVisible, !self.isKeyWindow, self.attachedSheet == nil,
            !self.transientActive, self.trackingMenus.isEmpty else { return }
      self.hidePanel()
    }
  }

  override func sendEvent(_ event: NSEvent) {
    let pointerTypes: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
      .rightMouseDown, .rightMouseUp, .rightMouseDragged,
      .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
    if pointerTypes.contains(event.type), let content = contentView {
      // The DropTarget stays a descendant of the same Flutter view when that
      // view moves into glass.contentView; never route through a sibling layer.
      let hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
      if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
        appearanceChannel?.invokeMethod("pointerModifiers", arguments: [
          "shift": event.modifierFlags.contains(.shift), "meta": event.modifierFlags.contains(.command)])
      }
      if pointerRouter.forward(event, hitView: hit, to: pointerController, window: self) {
        focusFlutter()
        return
      }
    }
    super.sendEvent(event)
  }

  override func awakeFromNib() {
    super.awakeFromNib()
    let flutter = FlutterViewController()
    flutter.backgroundColor = .clear
    installContentController(flutter)
    // Plugins discover the existing Flutter controller through this child tree.
    RegisterGeneratedPlugins(registry: flutter)
    isReleasedWhenClosed = false
    hiddenWindowAtLaunch() // Consume window_manager's one-time launch hiding now.
    setPresentation(.panel)
    orderOut(nil)

    let messenger = flutter.engine.binaryMessenger
    let identity = FlutterMethodChannel(name: "kownload/identity", binaryMessenger: messenger)
    identityChannel = identity
    identity.setMethodCallHandler { call, result in
      switch call.method {
      case "legacyRunning":
        result(!NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.legacyBundleId).isEmpty)
      case "migratePreferences":
        // Preview must never import from a live user's preference domain.
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleId else { result(nil); return }
        IdentityPreferences.importAllowedKeys()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    let panel = FlutterMethodChannel(name: "gopeed/macos_panel", binaryMessenger: messenger)
    panelChannel = panel
    sendPanelEvent = { [weak panel] method, arguments in panel?.invokeMethod(method, arguments: arguments) }
    panel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      self.handlePanelCall(call, result: result)
    }
    hotKey.onPressed = { [weak self] in self?.sendPanelEvent?("command", "togglePanel") }

    let profiles = FlutterMethodChannel(name: "gopeed/browser_profiles", binaryMessenger: messenger)
    browserProfileChannel = profiles
    profiles.setMethodCallHandler { [weak self] call, result in
      self?.handleBrowserProfileCall(call, result: result)
    }

    let appearance = FlutterMethodChannel(name: "gopeed/macos_appearance", binaryMessenger: messenger)
    appearanceChannel = appearance
    appearance.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      self.handleAppearanceCall(call, result: result)
    }
    observe(NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] _ in
      self?.rebuildSurface()
      if let self = self { self.appearanceChannel?.invokeMethod("appearanceChanged", arguments: self.appearanceValues()) }
    }
    observePresentationEvents()
    DispatchQueue.main.async { [weak self] in self?.configureMenus() }
  }

  func observePresentationEvents() {
    observe(.default, NSMenu.didBeginTrackingNotification) { [weak self] notification in
      if let menu = notification.object as? NSMenu { self?.trackingMenus.insert(ObjectIdentifier(menu)) }
    }
    observe(.default, NSMenu.didEndTrackingNotification) { [weak self] notification in
      if let menu = notification.object as? NSMenu { self?.trackingMenus.remove(ObjectIdentifier(menu)) }
      self?.dismissPanelAfterFocusChange()
    }
    observe(.default, NSWindow.didEndSheetNotification, object: self) { [weak self] _ in self?.dismissPanelAfterFocusChange() }
    for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                 NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
      observe(.default, name) { [weak self] _ in self?.publishVisibility() }
    }
  }

  private func observe(_ center: NotificationCenter, _ name: Notification.Name, object: AnyObject? = nil,
                       using block: @escaping (Notification) -> Void) {
    observers.append((center, center.addObserver(forName: name, object: object, queue: .main, using: block)))
  }

  /// Preserve this controller (and its engine, responders and drop receiver)
  /// across both presentations and accessibility changes.
  func installContentController(_ controller: NSViewController) {
    let container = NSViewController()
    let drop = LinkDropView(frame: NSRect(origin: .zero, size: contentView?.bounds.size ?? panelSize))
    drop.registerForDraggedTypes([.URL, .string])
    container.view = drop
    container.addChild(controller)
    containerController = container
    pointerController = controller
    contentViewController = container
    rebuildSurface()
  }

  func rebuildSurface(reduceTransparency: Bool? = nil, supportsGlass: Bool? = nil) {
    guard let container = containerController, let flutterView = pointerController?.view else { return }
    let hadFocus = firstResponder === flutterView || (firstResponder as? NSView)?.isDescendant(of: flutterView) == true
    if #available(macOS 26.0, *) {
      for case let glass as NSGlassEffectView in container.view.subviews where glass.contentView === flutterView {
        glass.contentView = nil
      }
    }
    flutterView.removeFromSuperview()
    // NSGlassEffectView disables this flag when it constrains its contentView.
    // Restore frame/autoresizing layout before reparenting into a plain/effect
    // surface; otherwise the next Auto Layout pass collapses the Flutter wrapper.
    // A new glass surface takes ownership of its content constraints again.
    flutterView.translatesAutoresizingMaskIntoConstraints = true
    container.view.subviews.forEach { $0.removeFromSuperview() }
    let reduced = reduceTransparency ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let surface: NSView
    if !reduced {
      if #available(macOS 26.0, *), supportsGlass != false, presentation == .panel {
        let glass = PanelGlassEffectView(frame: container.view.bounds)
        glass.style = .regular
        glass.cornerRadius = 24
        if #available(macOS 27.0, *) { GlassEffectCompatibility.enableInteraction(on: glass) }
        glass.contentView = flutterView
        surface = glass
      } else {
        let effect = NSVisualEffectView(frame: container.view.bounds)
        effect.material = presentation == .panel ? .popover : .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.addSubview(flutterView)
        surface = effect
      }
    } else {
      surface = NSView(frame: container.view.bounds)
      surface.wantsLayer = true
      effectiveAppearance.performAsCurrentDrawingAppearance {
        surface.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      }
      surface.addSubview(flutterView)
    }
    surface.autoresizingMask = [.width, .height]
    // Clip Flutter and fallback materials at the same natural window outline.
    surface.wantsLayer = true
    surface.layer?.cornerRadius = presentation == .panel ? 24 : 0
    surface.layer?.masksToBounds = true
    container.view.addSubview(surface)
    flutterView.frame = surface.bounds
    flutterView.autoresizingMask = [.width, .height]
    if let transition = presentationTransition {
      layoutPresentationContent(transition)
    }
    if hadFocus { makeFirstResponder(flutterView) }
    invalidateShadow()
  }

  func setPresentation(_ mode: Presentation, width: CGFloat? = nil, height: CGFloat? = nil, show: Bool? = nil) {
    if mode == .settings, presentation == .settings, toolbar != nil,
       width == nil, height == nil {
      if show == true && (!isVisible || !isKeyWindow) { showPanel() }
      if show == false { hidePanel() }
      return
    }
    let previousMode = presentation
    let startFrame = frame
    let animate = mode != previousMode && show == true && visibleToUser && isKeyWindow &&
      attachedSheet == nil && !styleMask.contains(.fullScreen) && shouldAnimateWindow
    let settledFrame = presentationTransition?.end ?? startFrame
    if previousMode == .settings, !styleMask.contains(.fullScreen) {
      settingsSize = presentationTransition.map { contentRect(forFrameRect: $0.end).size }
        ?? contentView?.bounds.size ?? settingsSize
      settingsOrigin = settledFrame.origin
    }
    stopPresentationTransition()
    changingPresentation = true
    defer { changingPresentation = false }
    presentation = mode
    pointerRouter.reset()
    // Reset every layout constraint before changing style: settings' minimum
    // must not clamp the compact panel, including repeated calls in one mode.
    contentMinSize = .zero
    minSize = .zero
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    contentMaxSize = maxSize
    if mode == .panel {
      toolbar = nil
      sectionControl = nil
      toolbarModal = false
    }
    toolbarStyle = mode == .settings ? .unified : .automatic
    titlebarAppearsTransparent = mode == .settings
    titleVisibility = .hidden
    title = mode == .panel ? "kownload" : "kownload — 设置"
    isMovableByWindowBackground = false
    isOpaque = false
    hasShadow = true
    backgroundColor = .clear
    hidesOnDeactivate = false
    isExcludedFromWindowsMenu = mode == .panel
    animationBehavior = .none
    if mode == .panel {
      styleMask = [.borderless]
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
      if #available(macOS 13.0, *) { collectionBehavior.insert(.canJoinAllApplications) }
      panelSize = NSSize(width: width ?? panelSize.width, height: height ?? panelSize.height)
      if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
        panelSize.height = min(panelSize.height, max(180, screen.visibleFrame.height - 80))
        panelSize.width = min(panelSize.width, screen.visibleFrame.width - 32)
      }
      setContentSize(panelSize)
      positionPanel()
    } else {
      styleMask = [.titled, .closable, .miniaturizable, .resizable]
      level = .normal
      collectionBehavior = [.managed, .moveToActiveSpace, .fullScreenPrimary, .participatesInCycle]
      if toolbar == nil { installManagementToolbar() }
      settingsSize = NSSize(width: max(800, width ?? settingsSize.width), height: max(560, height ?? settingsSize.height))
      if !animate { contentMinSize = NSSize(width: 800, height: 560) }
      setContentSize(settingsSize)
      if let origin = settingsOrigin { setFrameOrigin(origin) } else { center() }
    }
    let destination = frame
    if animate { setFrame(startFrame, display: false) }
    rebuildSurface()
    focusFlutter()
    if show == true {
      if animate {
        startPresentationTransition(to: destination, duration: mode == .settings ? 0.26 : 0.22)
        showPanel(reposition: false)
      } else {
        showPanel()
      }
    }
    if show == false { hidePanel() }
  }

  private func startPresentationTransition(to destination: NSRect, duration: TimeInterval) {
    presentationTimer?.invalidate()
    let transition = PresentationTransition(start: frame, end: destination,
      startTime: ProcessInfo.processInfo.systemUptime, duration: duration)
    let entering = presentationTransition == nil
    presentationTransition = transition
    if entering { pointerController?.view.alphaValue = 0.48 }
    layoutPresentationContent(transition)
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      self.advancePresentationTransition()
    }
    presentationTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func advancePresentationTransition() {
    guard let transition = presentationTransition else { return }
    let time = (ProcessInfo.processInfo.systemUptime - transition.startTime) / transition.duration
    if time >= 1 || prefersReducedWindowMotion {
      stopPresentationTransition(settle: true)
      return
    }
    // Critically damped response, normalized to settle on the last frame.
    let t = 2 * Double.pi * time
    let progress = (1 - (1 + t) * exp(-t)) / (1 - (1 + 2 * Double.pi) * exp(-2 * Double.pi))
    func blend(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * progress }
    let start = transition.start
    let end = transition.end
    setFrame(NSRect(x: blend(start.minX, end.minX), y: blend(start.minY, end.minY),
                    width: blend(start.width, end.width), height: blend(start.height, end.height)),
             display: true)
    layoutPresentationContent(transition)
    if let view = pointerController?.view { view.alphaValue = max(view.alphaValue, 0.48 + 0.52 * progress) }
  }

  private func layoutPresentationContent(_ transition: PresentationTransition) {
    guard presentation == .settings, let view = pointerController?.view,
          let bounds = view.superview?.bounds else { return }
    // Clip the settled management layout while the window grows. Flutter never
    // has to lay out the toolbar's page inside a 194-point-high panel.
    let size = contentRect(forFrameRect: transition.end).size
    view.autoresizingMask = []
    view.frame = NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height,
                        width: size.width, height: size.height)
  }

  private func stopPresentationTransition(settle: Bool = false) {
    guard let transition = presentationTransition else { return }
    presentationTimer?.invalidate()
    presentationTimer = nil
    presentationTransition = nil
    if settle { setFrame(transition.end, display: true) }
    if let view = pointerController?.view, let surface = view.superview {
      view.autoresizingMask = [.width, .height]
      view.frame = surface.bounds
      view.alphaValue = 1
    }
    if settle {
      if presentation == .settings { contentMinSize = NSSize(width: 800, height: 560) }
      invalidateShadow()
    }
  }

  private func installManagementToolbar() {
    let navigation = NSToolbar(identifier: "kownload.management")
    navigation.delegate = self
    navigation.displayMode = .iconOnly
    if #available(macOS 13.0, *) {
      navigation.centeredItemIdentifiers = [ManagementToolbar.sections]
    } else {
      navigation.centeredItemIdentifier = ManagementToolbar.sections
    }
    toolbar = navigation
    updateManagementToolbar()
  }

  private func updateManagementToolbar() {
    guard presentation == .settings, let toolbar else { return }
    sectionControl?.select(ManagementToolbar.destinations.firstIndex(of: toolbarSection) ?? 1)
    let taskItems = [ManagementToolbar.inspector, ManagementToolbar.newTask]
    if toolbarSection == "tasks" {
      for id in taskItems where !toolbar.items.contains(where: { $0.itemIdentifier == id }) {
        toolbar.insertItem(withItemIdentifier: id, at: toolbar.items.count)
      }
    } else {
      for (index, item) in toolbar.items.enumerated().reversed()
          where taskItems.contains(item.itemIdentifier) {
        toolbar.removeItem(at: index)
      }
    }
    sectionControl?.isEnabled = !toolbarModal
    for item in toolbar.items where item.itemIdentifier != .flexibleSpace {
      item.autovalidates = false
      item.isEnabled = !toolbarModal && (item.itemIdentifier != ManagementToolbar.inspector || inspectorEnabled)
      if item.itemIdentifier == ManagementToolbar.inspector {
        item.image = NSImage(systemSymbolName: inspectorVisible ? "sidebar.right.fill" : "sidebar.right", accessibilityDescription: "检查器")
      }
    }
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [ManagementToolbar.back, .flexibleSpace, ManagementToolbar.sections,
     ManagementToolbar.inspector, ManagementToolbar.newTask]
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [ManagementToolbar.back, .flexibleSpace, ManagementToolbar.sections, .flexibleSpace]
  }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
               willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    switch id {
    case ManagementToolbar.back, ManagementToolbar.newTask:
      let isBack = id == ManagementToolbar.back
      let label = isBack ? "返回轻面板" : "新建下载"
      let item = NSToolbarItem(itemIdentifier: id)
      item.label = label
      item.toolTip = label
      item.image = NSImage(systemSymbolName: isBack ? "chevron.backward" : "plus",
                           accessibilityDescription: label)
      item.target = self
      item.action = isBack ? #selector(returnToPanel) : #selector(newTask)
      if isBack {
        let button = NSButton(title: "轻面板", image: item.image ?? NSImage(), target: self, action: #selector(returnToPanel))
        button.bezelStyle = .texturedRounded
        button.imagePosition = .imageLeading
        button.sizeToFit()
        item.view = button
      }
      return item
    case ManagementToolbar.sections:
      let control = NavigationLens(labels: ManagementToolbar.labels, trackingMode: .selectOne,
                                       target: self, action: #selector(selectToolbarSection(_:)))
      control.setAccessibilityLabel("主导航")
      for i in ManagementToolbar.labels.indices { control.setWidth(82, forSegment: i) }
      control.select(ManagementToolbar.destinations.firstIndex(of: toolbarSection) ?? 1)
      let item = NSToolbarItem(itemIdentifier: id)
      item.label = "主导航"
      item.view = control
      sectionControl = control
      return item
    case ManagementToolbar.inspector:
      let item = NSToolbarItem(itemIdentifier: id)
      item.label = "检查器"
      item.toolTip = "显示／隐藏检查器 (⌥⌘I)"
      item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: item.label)
      item.target = self
      item.action = #selector(toggleInspector)
      return item
    default:
      return nil
    }
  }

  @objc private func returnToPanel() { openPanel() }

  @objc private func selectToolbarSection(_ control: NSSegmentedControl) {
    let index = control.selectedSegment
    guard !toolbarModal, ManagementToolbar.destinations.indices.contains(index) else { return }
    appearanceChannel?.invokeMethod("command", arguments: "section:" + ManagementToolbar.destinations[index])
  }

  private func positionPanel() {
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
    let area = screen.visibleFrame
    setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.maxY - frame.height - 64))
  }

  var prefersReducedWindowMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var shouldAnimateWindow: Bool {
    alphaValue > 0.01 && !prefersReducedWindowMotion
  }

  func showPanel() { showPanel(reposition: presentationTransition == nil) }

  private func showPanel(reposition: Bool) {
    if isMiniaturized { deminiaturize(nil) }
    if presentation == .panel && reposition { positionPanel() }
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
    focusFlutter()
    publishVisibility()
    if presentation == .panel { sendPanelEvent?("focusInput", nil) }
  }

  func hidePanel() { orderOut(nil) }

  /// Return only display metadata. Local State also contains encryption and
  /// account fields, which must never cross this channel or be persisted here.
  static func browserProfileMetadata(_ data: Data) throws -> String {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let profile = root["profile"] as? [String: Any],
          let cache = profile["info_cache"] as? [String: Any] else {
      throw NSError(domain: "kownload.profile", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "浏览器资料文件格式无效"])
    }
    var names: [String: [String: String]] = [:]
    for (directory, raw) in cache {
      guard directory == "Default" || directory.range(of: "^Profile [0-9]+$", options: .regularExpression) != nil else { continue }
      let info = raw as? [String: Any]
      let name = (info?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? directory
      names[directory] = ["name": name]
    }
    let result = try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": names]])
    return String(decoding: result, as: UTF8.self)
  }

  func handleBrowserProfileCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String,
          path.hasPrefix("/"), URL(fileURLWithPath: path).lastPathComponent == "Local State" else {
      result(FlutterError(code: "invalid_profile", message: "请选择浏览器的 Local State 文件", details: nil)); return
    }
    let defaults = UserDefaults.standard
    let key = "netdiskProfileFileBookmarks"
    if call.method == "choose" {
      let picker = NSOpenPanel()
      picker.title = args["title"] as? String ?? "允许读取浏览器个人资料名称"
      picker.message = "请选择 Local State。仅读取个人资料名称，不读取 Cookie 或密码。"
      picker.prompt = "允许读取"
      picker.canChooseDirectories = false
      picker.allowsMultipleSelection = false
      picker.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
      choose(with: picker) { urls in
        guard let url = urls?.first else { result(nil); return }
        guard url.lastPathComponent == "Local State" else {
          result(FlutterError(code: "invalid_profile", message: "请选择名为 Local State 的文件", details: nil)); return
        }
        if let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                               includingResourceValuesForKeys: nil, relativeTo: nil) {
          var bookmarks = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
          bookmarks[url.path] = bookmark
          defaults.set(bookmarks, forKey: key)
        }
        // A bookmark is a convenience for later runs, not a prerequisite for
        // reading the file the user just selected through this app's panel.
        result(url.path)
      }
      return
    }
    guard call.method == "read" else { result(FlutterMethodNotImplemented); return }
    do {
      let currentURL = URL(fileURLWithPath: path)
      var scopeURL = currentURL
      var stale = false
      if let bookmark = (defaults.dictionary(forKey: key) as? [String: Data])?[path] {
        if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                   relativeTo: nil, bookmarkDataIsStale: &stale),
           !stale, resolved.standardizedFileURL == currentURL.standardizedFileURL {
          scopeURL = resolved
        } else {
          // A failed read must not erase the user's stored authorization data.
          // Only an explicit selection above replaces it; the failed bookmark
          // still grants no access and is reported for the user to renew.
          result(FlutterError(code: "profile_permission_denied",
            message: "原资料文件授权已失效，请点“选择资料文件”重新允许读取。", details: nil))
          return
        }
      }
      let scoped = scopeURL.startAccessingSecurityScopedResource()
      defer { if scoped { scopeURL.stopAccessingSecurityScopedResource() } }
      let metadata = try Self.browserProfileMetadata(Data(contentsOf: currentURL))
      result(metadata)
    } catch {
      let ns = error as NSError
      let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
      let denied = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError)
        || (underlying?.domain == NSPOSIXErrorDomain && [1, 13].contains(underlying?.code ?? 0))
      result(FlutterError(code: denied ? "profile_permission_denied" : "profile_read_failed",
        message: denied ? "没有权限读取浏览器个人资料：\(path)。请点“选择资料文件”允许读取。"
          : "无法读取浏览器个人资料：\(path)。\(error.localizedDescription)", details: nil))
    }
  }
  func openPanel() { sendPanelEvent?("command", "openPanel") }
  func unregisterHotKey() { hotKey.unregister() }

  private var visibleToUser: Bool { isVisible && !isMiniaturized && !NSApp.isHidden }
  private func publishVisibility() {
    let visible = visibleToUser
    guard lastVisibility != visible else { return }
    lastVisibility = visible
    sendPanelEvent?("visibility", ["visible": visible])
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    publishVisibility()
  }
  override func orderOut(_ sender: Any?) {
    super.orderOut(sender)
    stopPresentationTransition(settle: true)
    pointerRouter.reset()
    publishVisibility()
  }
  // No close path may destroy the retained Flutter content/controller.
  override func close() { hidePanel() }
  override func performClose(_ sender: Any?) { hidePanel() }

  func handlePanelCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    func invalid(_ message: String) { result(FlutterError(code: "invalid_arguments", message: message, details: nil)) }
    func boolean(_ key: String) -> Bool? {
      guard let value = args[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
      return value.boolValue
    }
    func dimension(_ key: String) -> CGFloat? {
      guard let number = args[key] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite, number.doubleValue > 0 else { return nil }
      return CGFloat(number.doubleValue)
    }
    switch call.method {
    case "setPresentation":
      guard let value = args["mode"] as? String, let mode = Presentation(rawValue: value) else { invalid("mode must be panel or settings"); return }
      for key in ["width", "height"] where args[key] != nil && dimension(key) == nil { invalid("\(key) must be a positive finite number"); return }
      if args["show"] != nil && boolean("show") == nil { invalid("show must be a bool"); return }
      setPresentation(mode, width: dimension("width"), height: dimension("height"), show: boolean("show"))
      result(nil)
    case "resizePanel":
      guard let height = dimension("height") else { invalid("height must be a positive finite number"); return }
      let availableHeight = (screen ?? NSScreen.main)?.visibleFrame.height ?? (height + 80)
      panelSize.height = min(height, max(180, availableHeight - 80))
      if presentation == .panel {
        let anchor = presentationTransition?.end ?? frame
        let top = anchor.maxY
        let targetFrame = frameRect(forContentRect: NSRect(origin: .zero, size: panelSize))
        let anchored = NSRect(x: anchor.minX, y: top - targetFrame.height,
                              width: targetFrame.width, height: targetFrame.height)
        if presentationTransition != nil {
          if abs(anchor.height - anchored.height) > 1 {
            startPresentationTransition(to: anchored, duration: 0.16)
          }
        } else if isVisible && shouldAnimateWindow && abs(frame.height - anchored.height) > 1 {
          NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            self.animator().setFrame(anchored, display: true)
          }, completionHandler: { [weak self] in
            self?.invalidateShadow()
          })
        } else {
          setContentSize(panelSize)
          setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
          invalidateShadow()
        }
      }
      result(nil)
    case "haptic":
      if alphaValue > 0.01 {
        let style = args["style"] as? String ?? "alignment"
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch style {
        case "generic": pattern = .generic
        case "levelChange": pattern = .levelChange
        default: pattern = .alignment
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
      }
      result(nil)
    case "show": showPanel(); result(nil)
    case "hide": hidePanel(); result(nil)
    case "setTransient":
      guard let active = boolean("active") else { invalid("active must be a bool"); return }
      transientActive = active
      if !active { dismissPanelAfterFocusChange() }
      result(nil)
    case "registerHotKey":
      func uint32(_ key: String) -> UInt32? {
        guard let value = args[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return UInt32(exactly: value.doubleValue)
      }
      guard let code = uint32("keyCode"), let modifiers = uint32("modifiers") else { invalid("keyCode and modifiers must be UInt32 integers"); return }
      let status = hotKey.register(keyCode: code, modifiers: modifiers)
      result(["registered": status == noErr, "status": Int(status)])
    case "getState":
      let size = presentationTransition.map { contentRect(forFrameRect: $0.end).size }
        ?? contentView?.bounds.size ?? .zero
      result(["visible": visibleToUser, "mode": presentation.rawValue,
              "width": size.width, "height": size.height])
    case "takeTorrentFiles":
      let files = Self.pendingTorrentFiles
      Self.pendingTorrentFiles.removeAll()
      result(files)
    case "previewDownload", "tagDownload":
      guard let path = args["path"] as? String else { invalid("invalid file path"); return }
      showPublishedItem(path, addTag: call.method == "tagDownload", result: result)
    case "driveFileKind":
      guard let path = args["path"] as? String, path.hasPrefix("/"), !path.utf8.contains(0) else {
        invalid("invalid file path")
        return
      }
      // Inspect the directory entry without opening or materializing a cloud file.
      DispatchQueue.global(qos: .utility).async {
        var info = stat()
        let kind: String
        if lstat(path, &info) != 0 {
          kind = errno == ENOENT ? "missing" : "unavailable"
        } else if info.st_flags & UInt32(SF_DATALESS) != 0 {
          kind = "placeholder"
        } else {
          switch info.st_mode & S_IFMT {
          case S_IFREG: kind = "file"
          case S_IFDIR: kind = "directory"
          default: kind = "unsupported"
          }
        }
        DispatchQueue.main.async { result(kind) }
      }
    case "chooseDirectory", "chooseFiles":
      let directories = call.method == "chooseDirectory"
      for key in ["title", "initialDirectory"] where args[key] != nil && !(args[key] is String) {
        invalid("\(key) must be a string"); return
      }
      if args["multiple"] != nil && boolean("multiple") == nil { invalid("multiple must be a bool"); return }
      var extensions: [String] = []
      if let raw = args["extensions"] {
        guard let list = raw as? [String], list.allSatisfy({ !$0.isEmpty && !$0.contains("/") }) else {
          invalid("extensions must be file name extensions"); return
        }
        extensions = list
      }
      let picker = NSOpenPanel()
      picker.canChooseDirectories = directories
      picker.canChooseFiles = !directories
      picker.canCreateDirectories = directories
      picker.allowsMultipleSelection = !directories && boolean("multiple") == true
      if let title = args["title"] as? String, !title.isEmpty { picker.message = title }
      if directories { picker.prompt = "选择" }
      if !extensions.isEmpty {
        if #available(macOS 11.0, *) {
          picker.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        } else {
          picker.allowedFileTypes = extensions
        }
      }
      if let initial = args["initialDirectory"] as? String, initial.hasPrefix("/") {
        picker.directoryURL = URL(fileURLWithPath: initial, isDirectory: true)
      }
      choose(with: picker) { urls in
        guard let urls = urls, !urls.isEmpty else { result(nil); return }
        if directories {
          let selectedPath: String = urls[0].path
          result(selectedPath)
        } else {
          let selectedPaths: [String] = urls.map { $0.path }
          result(selectedPaths)
        }
      }
    case "installMenu":
      guard let items = args["items"] as? [[String: Any]] else { invalid("Missing menu items"); return }
      if downloadStatus == nil {
        downloadStatus = DownloadStatusItem { [weak self] event, value in self?.sendPanelEvent?(event, value) }
      }
      downloadStatus?.install(items)
      result(true)
    case "downloadStatus":
      downloadStatus?.update(args)
      result(nil)
    case "getShowInDock": result(DockPreference.showInDock())
    case "setShowInDock":
      guard let show = boolean("show") else { invalid("show must be a bool"); return }
      // Store what is actually in effect, so the next launch matches the UI.
      let shown = applyDockPolicy(show)
      DockPreference.store(shown)
      result(shown)
    default: result(FlutterMethodNotImplemented)
    }
  }

  /// Choosers belong to this process, so macOS grants kownload access to what
  /// the user picks. A menu-bar-only app must be active for its chooser to come
  /// forward with focus; the floating panel stays while the chooser has focus
  /// and gets focus back when it closes, chosen or cancelled.
  private func choose(with picker: NSOpenPanel, done: @escaping ([URL]?) -> Void) {
    let wasTransient = transientActive
    transientActive = true
    NSApp.activate(ignoringOtherApps: true)
    presentOpenPanel(picker) { [weak self] urls in
      if let self = self {
        self.transientActive = wasTransient
        if self.isVisible {
          NSApp.activate(ignoringOtherApps: true)
          self.makeKeyAndOrderFront(nil)
          self.focusFlutter()
        }
      }
      done(urls)
    }
  }

  /// Applies the Dock choice immediately. Returns whether the Dock icon is now
  /// shown.
  @discardableResult
  func applyDockPolicy(_ show: Bool) -> Bool {
    let target = DockPreference.policy(showInDock: show)
    if NSApp.activationPolicy() != target, NSApp.setActivationPolicy(target), NSApp.isActive {
      // An app that changes policy while active keeps the previous menu bar
      // (another app's menus after joining the Dock, kownload's after leaving
      // it) until it is activated again. Check once the change has settled.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.refreshMenuBar() }
    }
    return NSApp.activationPolicy() == .regular
  }

  /// Hands activation off and back when the menu bar does not match the
  /// activation policy. Returns whether a handoff started.
  @discardableResult
  func refreshMenuBar() -> Bool {
    guard isVisible, NSApp.isActive else { return false }
    let ownsMenuBar = menuBarOwner() == ProcessInfo.processInfo.processIdentifier
    guard ownsMenuBar != (NSApp.activationPolicy() == .regular) else { return false }
    menuBarHandoff()
    return true
  }

  /// The Dock has no windows to bring forward, so activating it and then
  /// kownload again leaves the window order unchanged.
  private func reactivateThroughDock() {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
          dock.activate(options: []) else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      NSApp.activate(ignoringOtherApps: true)
      self?.makeKeyAndOrderFront(nil)
    }
  }

  func handleAppearanceCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "appearance": result(appearanceValues())
    case "toolbar":
      let name: NSAppearance.Name = args["dark"] as? Bool == true ? .darkAqua : .aqua
      if appearance?.name != name {
        appearance = NSAppearance(named: name)
        rebuildSurface()
      }
      if let section = args["section"] as? String, ManagementToolbar.destinations.contains(section) {
        toolbarSection = section
      }
      toolbarModal = args["modal"] as? Bool == true
      updateManagementToolbar()
      result(nil)
    case "focusToolbarSearch":
      searchTasks()
      result(nil)
    case "inspector":
      inspectorEnabled = args["enabled"] as? Bool == true
      inspectorVisible = args["visible"] as? Bool == true
      updateManagementToolbar()
      result(nil)
    // The panel channel exclusively owns presentation. Legacy Dart layout
    // messages cannot recreate old overlapping materials or constraints.
    case "windowMinimum", "sidebar", "glassRegions", "windowTint": result(nil)
    case "symbol":
      let name = args["name"] as? String ?? ""
      let size = (args["size"] as? NSNumber)?.doubleValue ?? 36
      let weightName = args["weight"] as? String ?? "regular"
      let weight: NSFont.Weight
      switch weightName {
      case "light": weight = .light
      case "medium": weight = .medium
      case "semibold": weight = .semibold
      case "bold": weight = .bold
      default: weight = .regular
      }
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil),
            let styled = image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: CGFloat(size), weight: weight)),
            let data = styled.tiffRepresentation, let rep = NSBitmapImageRep(data: data),
            let png = rep.representation(using: .png, properties: [:]) else { result(nil); return }
      result(FlutterStandardTypedData(bytes: png))
    case "fileIcon":
      let ext = (args["ext"] as? String ?? "").lowercased()
      let folder = args["folder"] as? Bool == true
      let px = max(16, min(128, Int(((args["size"] as? NSNumber)?.doubleValue ?? 64).rounded())))
      let icon: NSImage
      if #available(macOS 11.0, *) {
        let type: UTType = folder ? .folder : (ext.isEmpty ? .data : (UTType(filenameExtension: ext) ?? .data))
        let video = type.conforms(to: .movie) || ["mp4", "mov", "mkv", "webm", "avi", "m4v", "flv", "wmv", "ts"].contains(ext)
        icon = NSWorkspace.shared.icon(for: !folder && video ? .movie : type)
      } else {
        icon = NSWorkspace.shared.icon(forFileType: folder ? NSFileTypeForHFSTypeCode(OSType(kGenericFolderIcon)) : ext)
      }
      guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ) else { result(nil); return }
      rep.size = NSSize(width: px, height: px)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      NSGraphicsContext.current?.imageInterpolation = .high
      icon.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .sourceOver, fraction: 1.0)
      NSGraphicsContext.restoreGraphicsState()
      guard let png = rep.representation(using: .png, properties: [:]) else { result(nil); return }
      result(FlutterStandardTypedData(bytes: png))
    default: result(FlutterMethodNotImplemented)
    }
  }

  func configureMenus() {
    title = presentation == .panel ? "kownload" : "kownload — 设置"
    guard let menu = NSApp.mainMenu else { return }
    menu.items.first?.title = "kownload"
    if let appMenu = menu.items.first?.submenu {
      appMenu.title = "kownload"
      for item in appMenu.items {
        if item.keyEquivalent == "q" { item.title = "退出 kownload" }
        if item.keyEquivalent == "h" { item.title = item.keyEquivalentModifierMask.contains(.option) ? "隐藏其他" : "隐藏 kownload" }
        if item.title.hasPrefix("About") { item.title = "关于 kownload" }
        if item.title == "Services" { item.title = "服务" }
        if item.title == "Show All" { item.title = "显示全部" }
      }
      let settings = appMenu.items.first(where: { $0.keyEquivalent == "," }) ?? NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
      settings.title = "设置…"; settings.action = #selector(openSettings); settings.target = self
      if settings.menu == nil { appMenu.insertItem(settings, at: min(2, appMenu.items.count)) }
    }
    // Reuse the NIB menus so Cocoa's responder-chain commands remain intact.
    func existing(_ titles: [String], localized: String) -> NSMenu {
      if let item = menu.items.first(where: { titles.contains($0.title) }), let submenu = item.submenu {
        item.title = localized; submenu.title = localized; return submenu
      }
      let item = NSMenuItem(title: localized, action: nil, keyEquivalent: "")
      let submenu = NSMenu(title: localized); item.submenu = submenu
      menu.insertItem(item, at: min(1, menu.items.count)); return submenu
    }
    let file = existing(["File", "文件"], localized: "文件")
    let create = NSMenuItem(title: "新建下载…", action: #selector(newTask), keyEquivalent: "n"); create.target = self
    file.insertItem(create, at: 0)
    let close = NSMenuItem(title: "关闭窗口", action: #selector(hideMainWindow), keyEquivalent: "w"); close.target = self
    file.addItem(close)
    let edit = existing(["Edit", "编辑"], localized: "编辑")
    let names = ["Undo":"撤销", "Redo":"重做", "Cut":"剪切", "Copy":"复制", "Paste":"粘贴", "Select All":"全选", "Find":"查找", "Start Dictation…":"开始听写…", "Emoji & Symbols":"表情与符号", "Paste and Match Style":"粘贴并匹配样式", "Delete":"删除", "Find…":"查找…", "Find and Replace…":"查找并替换…", "Find Next":"查找下一个", "Find Previous":"查找上一个", "Use Selection for Find":"使用所选内容查找", "Jump to Selection":"跳到所选内容", "Spelling and Grammar":"拼写和语法", "Substitutions":"替换", "Transformations":"转换", "Speech":"语音"]
    func localize(_ menu: NSMenu) {
      for item in menu.items {
        if let name = names[item.title] { item.title = name }
        if item.keyEquivalentModifierMask == [.command] {
          if item.keyEquivalent == "f" { item.target = self; item.action = #selector(searchTasks) }
          if item.keyEquivalent == "a" { item.target = self; item.action = #selector(selectAllItems) }
        }
        if let submenu = item.submenu { localize(submenu) }
      }
    }
    localize(edit)
    let view = existing(["View", "显示"], localized: "显示")
    let inspector = NSMenuItem(title: "显示／隐藏详情", action: #selector(toggleInspector), keyEquivalent: "i")
    inspector.keyEquivalentModifierMask = [.command, .option]; inspector.target = self; view.insertItem(inspector, at: 0)
    for item in view.items {
      if item.title == "Enter Full Screen" { item.title = "进入全屏" }
      if item.title == "Show Toolbar" { item.title = "显示工具栏" }
      if item.title == "Hide Toolbar" { item.title = "隐藏工具栏" }
    }
    let window = existing(["Window", "窗口"], localized: "窗口")
    for item in window.items {
      if item.title == "Minimize" { item.title = "最小化" }
      if item.title == "Minimize All" { item.title = "全部最小化" }
      if item.title == "Zoom All" { item.title = "全部缩放" }
      if item.title == "Move & Resize" { item.title = "移动与调整大小" }
      if item.title == "Zoom" { item.title = "缩放" }
      if item.title == "Bring All to Front" { item.title = "前置全部窗口" }
    }
    if let help = menu.items.first(where: { $0.title == "Help" }) { help.title = "帮助"; help.submenu?.title = "帮助" }
  }

  @objc private func toggleInspector() { appearanceChannel?.invokeMethod("command", arguments: "inspector") }
  @objc private func hideMainWindow() { hidePanel() }
  private func focusFlutter() { if let view = pointerController?.view { makeFirstResponder(view) } }
  @objc private func newTask() { sendPanelEvent?("command", "newTask") }
  @objc private func openSettings() { sendPanelEvent?("command", "settings") }
  @objc private func toggleSidebar() { appearanceChannel?.invokeMethod("command", arguments: "sidebar") }
  @objc private func searchTasks() { focusFlutter(); appearanceChannel?.invokeMethod("command", arguments: "search") }
  @objc private func selectAllItems() {
    appearanceChannel?.invokeMethod("command", arguments: "selectAll")
  }

  private func appearanceValues() -> [String: Bool] {
    let supportsGlass: Bool
    if #available(macOS 26.0, *) { supportsGlass = true } else { supportsGlass = false }
    return ["reduceTransparency": NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "supportsGlass": supportsGlass,
            "nativeToolbar": true]
  }

  deinit {
    presentationTimer?.invalidate()
    hotKey.unregister()
    for (center, observer) in observers { center.removeObserver(observer) }
  }
}

// File actions only run on explicit requests for a local, published result.
// Capture the inode before displaying a sheet and reject replacements.
private struct PublishedItem {
  let url: URL
  let device: dev_t
  let inode: ino_t

  init?(_ path: String) {
    guard path.hasPrefix("/"), !path.utf8.contains(0),
          !path.split(separator: "/").contains("..") else { return nil }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
    url = URL(fileURLWithPath: path)
    device = info.st_dev
    inode = info.st_ino
  }

  func tags() throws -> [String] {
    try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  }

  func addTag(_ name: String) throws {
    let tag = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty, tag.utf8.count <= 255, !tag.contains("/"),
          tag.rangeOfCharacter(from: .controlCharacters) == nil,
          let current = PublishedItem(url.path), device == current.device, inode == current.inode else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    var tags = try current.tags()
    if tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return }
    tags.append(tag)
    var destination = current.url
    // URLResourceValues.tagNames is writable only on macOS 26+.
    try (destination as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    destination.removeAllCachedResourceValues()
    guard try destination.resourceValues(forKeys: [.tagNamesKey]).tagNames?.contains(tag) == true else {
      throw CocoaError(.fileWriteUnknown)
    }
  }
}

extension MainFlutterWindow {
  fileprivate func showPublishedItem(_ path: String, addTag: Bool, result: @escaping FlutterResult) {
    guard attachedSheet == nil else { result("busy"); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let item = PublishedItem(path)
      let tags = addTag ? try? item?.tags() : nil
      DispatchQueue.main.async {
        guard let item, self.attachedSheet == nil, self.isVisible else { result("unavailable"); return }
        let alert = NSAlert()
        alert.messageText = item.url.lastPathComponent
        if addTag {
          guard let tags else { result("unavailable"); return }
          let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
          input.placeholderString = "输入一个新标签"
          alert.informativeText = tags.isEmpty ? "添加访达标签" : "已有标签  " + tags.joined(separator: "、")
          alert.accessoryView = input
          alert.window.initialFirstResponder = input
          alert.addButton(withTitle: "添加标签")
          alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
          alert.beginSheetModal(for: self) { response in
            let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { result("cancel"); return }
            DispatchQueue.global(qos: .userInitiated).async {
              let added = (try? item.addTag(name)) != nil
              DispatchQueue.main.async { result(added ? "ok" : "failed") }
            }
          }
        } else {
          let frame = NSRect(x: 0, y: 0, width: min(580, max(300, self.frame.width - 120)),
                             height: min(400, max(200, self.frame.height - 225)))
          guard let preview = QLPreviewView(frame: frame, style: .normal) else { result("unavailable"); return }
          preview.autostarts = false
          preview.previewItem = item.url as NSURL
          alert.accessoryView = preview
          alert.addButton(withTitle: "关闭").keyEquivalent = "\u{1b}"
          alert.beginSheetModal(for: self) { _ in
            preview.close()
            result("ok")
          }
        }
      }
    }
  }
}


/// Let AppKit keep menu focus, hit testing and accessibility. Paint the same
/// equal-width spring lens used by the Flutter filter over the native track.
private final class NavigationLens: NSSegmentedControl {
  private var x: CGFloat = 0, velocity: CGFloat = 0, destination: CGFloat = -1
  private var timer: Timer?
  private var last = 0.0
  override var intrinsicContentSize: NSSize { NSSize(width: 252, height: 32) }

  func select(_ index: Int) {
    selectedSegment = index
    let target = CGFloat(index) * 82
    let initial = destination < 0
    destination = target
    if initial || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      settle()
    } else if x != target && timer == nil {
      last = ProcessInfo.processInfo.systemUptime
      let clock = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] clock in
        guard let self else { clock.invalidate(); return }
        self.step()
      }
      timer = clock
      RunLoop.main.add(clock, forMode: .common)
    }
  }

  private func settle() {
    timer?.invalidate()
    timer = nil
    x = destination
    velocity = 0
    needsDisplay = true
  }

  private func step() {
    let now = ProcessInfo.processInfo.systemUptime
    let dt = min(now - last, 0.032) / 2
    last = now
    let omega = 2 * CGFloat.pi / 0.28
    for _ in 0..<2 {
      velocity += (omega * omega * (destination - x) - 1.8 * omega * velocity) * dt
      x += velocity * dt
    }
    if window == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ||
      (abs(x - destination) < 0.04 && abs(velocity) < 0.08) { settle() }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let speed = min(1, abs(velocity) / 1400)
    let unit = (bounds.width - 6) / 3
    (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.06).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: bounds.midY, yRadius: bounds.midY).fill()
    let rect = NSRect(x: 3 + x / 82 * unit, y: 3, width: unit, height: bounds.height - 6)
      .insetBy(dx: -unit * speed * 0.024, dy: bounds.height * speed * 0.014)
    let lens = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
    NSColor.white.withAlphaComponent(dark ? 0.165 : 0.90).setFill()
    lens.fill()
    NSColor.white.withAlphaComponent(dark ? 0.24 : 0.96).setStroke()
    lens.lineWidth = 0.5
    lens.stroke()
    for i in 0..<segmentCount {
      let text = (label(forSegment: i) ?? "") as NSString
      let style: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: isEnabled ? (selectedSegment == i ? NSColor.labelColor : NSColor.secondaryLabelColor) : NSColor.disabledControlTextColor]
      let size = text.size(withAttributes: style)
      text.draw(at: NSPoint(x: 3 + CGFloat(i) * unit + (unit - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: style)
    }
  }
}

private final class LinkDropView: NSView {
  private func draggedLink(_ sender: NSDraggingInfo) -> String? {
    let board = sender.draggingPasteboard
    guard let owner = window as? MainFlutterWindow, owner.acceptsLinkDrop, board.types?.contains(.fileURL) != true,
          let raw = (board.string(forType: .URL) ?? board.string(forType: .string))?.trimmingCharacters(in: .whitespacesAndNewlines),
          let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
          ["https", "http", "magnet", "ed2k"].contains(scheme) else { return nil }
    return raw
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard draggedLink(sender) != nil else { return [] }
    (window as? MainFlutterWindow)?.sendPanelEvent?("dragLink", true)
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { (window as? MainFlutterWindow)?.sendPanelEvent?("dragLink", false) }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    (window as? MainFlutterWindow)?.sendPanelEvent?("dragLink", false)
    guard let link = draggedLink(sender) else { return false }
    (window as? MainFlutterWindow)?.sendPanelEvent?("dropLink", link)
    return true
  }

}


/// Single AppKit status item. Samples come from the existing task snapshots.
final class DownloadStatusItem: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: 30)
  private let menu = NSMenu()
  private let send: (String, Any?) -> Void
  private var samples = [Double]()
  private var speed = ""
  private var progress: CGFloat = 0
  private var complete = false
  private var reset: Timer?
  private var animation: Timer?
  private var shown: CGFloat = 0
  private var extent: CGFloat = 30

  init(send: @escaping (String, Any?) -> Void) {
    self.send = send
    super.init()
    guard let button = item.button else { return }
    button.target = self
    button.action = #selector(click)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    button.toolTip = "kownload"
    button.imagePosition = .imageOnly
    draw()
  }

  deinit {
    reset?.invalidate()
    animation?.invalidate()
    NSStatusBar.system.removeStatusItem(item)
  }

  func install(_ commands: [[String: Any]]) {
    menu.removeAllItems()
    for command in commands {
      if command["separator"] as? Bool == true { menu.addItem(.separator()); continue }
      guard let id = command["id"] as? Int, let label = command["label"] as? String else { continue }
      let entry = NSMenuItem(title: label, action: #selector(invoke(_:)), keyEquivalent: "")
      entry.target = self
      entry.isEnabled = command["enabled"] as? Bool == true
      entry.tag = id
      menu.addItem(entry)
    }
    menu.autoenablesItems = false
  }

  @objc private func invoke(_ sender: NSMenuItem) { send("menuCommand", sender.tag) }
  @objc private func click() {
    if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
      guard let button = item.button else { return }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 3), in: button)
    } else { send("command", "togglePanel") }
  }

  func update(_ data: [String: Any]) {
    if let live = data["live"] as? Bool {
      speed = live ? (data["speed"] as? String ?? "") : ""
      progress = min(1, max(0, (data["progress"] as? NSNumber)?.doubleValue ?? 0))
      if live {
        samples.append((data["bytesPerSecond"] as? NSNumber)?.doubleValue ?? 0)
        samples = Array(samples.suffix(4))
      } else { samples.removeAll() }
    }
    if data["completed"] as? Bool == true {
      complete = true
      reset?.invalidate()
      reset = Timer.scheduledTimer(withTimeInterval: 1.45, repeats: false) { [weak self] _ in
        self?.complete = false
        self?.draw()
      }
    }
    animation?.invalidate()
    let start = ProcessInfo.processInfo.systemUptime
    let initial = shown, oldWidth = extent
    let goal: CGFloat = speed.isEmpty ? 30 : 132
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || (shown == progress && extent == goal) {
      shown = progress
      extent = goal
      draw()
      return
    }
    animation = Timer.scheduledTimer(withTimeInterval: 1.0/60, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      let t = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.0 : min(1, (ProcessInfo.processInfo.systemUptime-start)/0.42)
      let p = 1 - pow(1-t,3)
      self.shown = initial + (self.progress - initial) * p
      self.extent = oldWidth + (goal-oldWidth) * p
      self.draw()
      if t >= 1 { timer.invalidate() }
    }
  }

  private func draw() {
    guard let button = item.button else { return }
    item.length = extent
    button.image = Self.image(speed: speed, progress: shown, samples: samples, complete: complete, width: extent-12)
    button.setAccessibilityLabel(speed.isEmpty ? "kownload" : "kownload " + speed)
  }

  static func image(speed: String, progress: CGFloat, samples: [Double], complete: Bool, width: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: width, height: 18), flipped: true) { _ in
      let ink: NSColor = complete ? .labelColor : .black
      let tint = complete ? NSColor(srgbRed: 0.15, green: 0.714, blue: 0.486, alpha: 1) : ink
      tint.setStroke()
      let arrow = NSBezierPath()
      arrow.lineWidth = 2
      arrow.lineCapStyle = .round
      arrow.lineJoinStyle = .round
      if complete {
        arrow.move(to: NSPoint(x:5.4,y:7.6))
        arrow.line(to:NSPoint(x:7.8,y:10.1))
        arrow.line(to:NSPoint(x:12.6,y:5))
      } else {
        arrow.move(to:NSPoint(x:9,y:2.8))
        arrow.line(to:NSPoint(x:9,y:10.4))
        arrow.move(to:NSPoint(x:5.7,y:7.3))
        arrow.line(to:NSPoint(x:9,y:10.7))
        arrow.line(to:NSPoint(x:12.3,y:7.3))
      }
      arrow.stroke()
      let groove = NSRect(x:2.2,y:13.4,width:13.6,height:2.2)
      ink.withAlphaComponent(0.24).setFill()
      NSBezierPath(roundedRect:groove,xRadius:1.1,yRadius:1.1).fill()
      tint.setFill()
      var fill = groove
      fill.size.width *= complete ? 1 : progress
      if fill.width > 0 { NSBezierPath(roundedRect:fill,xRadius:1.1,yRadius:1.1).fill() }
      if !speed.isEmpty {
        (speed as NSString).draw(at:NSPoint(x:23,y:2),withAttributes:[
          .foregroundColor:ink,.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium)])
        let peak = max(1,samples.max() ?? 1)
        for i in 0..<4 {
          let index = i - (4 - samples.count)
          let h = index < 0 ? 2 : 2 + 10 * samples[index] / peak
          ink.withAlphaComponent(index < 0 ? 0.24 : 0.82).setFill()
          NSBezierPath(roundedRect:NSRect(x:CGFloat(104+i*4),y:15-h,width:2.3,height:h),xRadius:1.1,yRadius:1.1).fill()
        }
      }
      return true
    }
    image.isTemplate = !complete
    return image
  }
}
