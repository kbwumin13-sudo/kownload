import Cocoa
import FlutterMacOS
import app_links

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    // LSUIElement launches without a Dock icon; the stored choice applies
    // before any window shows.
    NSApp.setActivationPolicy(DockPreference.launchPolicy())
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    NSApp.setActivationPolicy(DockPreference.launchPolicy())
    (mainFlutterWindow as? MainFlutterWindow)?.configureMenus()
  }

  override func applicationWillTerminate(_ notification: Notification) {
    (mainFlutterWindow as? MainFlutterWindow)?.unregisterHotKey()
    super.applicationWillTerminate(notification)
  }

  public override func application(_ application: NSApplication,
                                  continue userActivity: NSUserActivity,
                                  restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {

    guard let url = AppLinks.shared.getUniversalLink(userActivity) else {
      return false
    }
    
    AppLinks.shared.handleLink(link: url.absoluteString)
    
    return false // Returning true will stop the propagation to other packages
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    (mainFlutterWindow as? MainFlutterWindow)?.openPanel()
    return true
  }

  override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
    let url = URL(fileURLWithPath: filename)
    if url.pathExtension.lowercased() == "torrent" {
      receiveTorrents([url])
      return true
    }
    AppLinks.shared.handleLink(link: url.absoluteString)
    return false
  }

  // app_links only retains the first cold URL. Queue every Finder selection
  // until the create form is listening, keeping encoded paths intact.
  private func receiveTorrents(_ urls: [URL]) {
    MainFlutterWindow.pendingTorrentFiles.append(contentsOf: urls.map(\.absoluteString))
    (mainFlutterWindow as? MainFlutterWindow)?.sendPanelEvent?("torrentFiles", nil)
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let torrents = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "torrent" }
    if !torrents.isEmpty { receiveTorrents(torrents) }
    for url in urls where !url.isFileURL || url.pathExtension.lowercased() != "torrent" {
      AppLinks.shared.handleLink(link: url.absoluteString)
    }
  }
}
