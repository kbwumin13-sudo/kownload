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
    AppLinks.shared.handleLink(link: url.absoluteString)
    return false;
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    guard let first = urls.first else { return }
    // Send Finder's selection as a single draft, including on cold launch.
    // Absolute file URLs keep embedded line breaks and Unicode percent-encoded.
    if urls.count > 1, urls.allSatisfy({ $0.isFileURL && $0.pathExtension.lowercased() == "torrent" }) {
      let lines = urls.map { $0.absoluteString }.joined(separator: "\n")
      let task = ["req": ["url": lines, "protocol": "bt"]]
      if let data = try? JSONSerialization.data(withJSONObject: task) {
        var link = URLComponents()
        link.scheme = AppIdentity.scheme
        link.host = ""
        link.path = "/create"
        link.queryItems = [URLQueryItem(name: "params", value: data.base64EncodedString())]
        if let encoded = link.string {
          AppLinks.shared.handleLink(link: encoded)
          return
        }
      }
    }
    AppLinks.shared.handleLink(link: first.absoluteString)
  }
}
