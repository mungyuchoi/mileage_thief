import UIKit
import Flutter
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif
#if canImport(GoogleMaps)
import GoogleMaps
#endif

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var travelVideo: TravelVideoChannel?
  private var appLinks: FlutterMethodChannel?
  private var pendingLink: String?
  private var linksReady = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = registrar(forPlugin: "TravelVideoChannel") {
      travelVideo = TravelVideoChannel(messenger: registrar.messenger())
      appLinks = FlutterMethodChannel(name: "milecatch/app_links", binaryMessenger: registrar.messenger())
      appLinks?.setMethodCallHandler { [weak self] call, result in
        guard let self = self, call.method == "getInitialLink" else {
          return result(FlutterMethodNotImplemented)
        }
        self.linksReady = true
        let initial = self.pendingLink
        self.pendingLink = nil
        result(initial)
      }
    }
    if let url = launchOptions?[.url] as? URL { _ = captureLink(url) }

    // Google Maps SDK 초기화 (Info.plist의 GMSApiKey 사용)
#if canImport(GoogleMaps)
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String, !apiKey.isEmpty {
      GMSServices.provideAPIKey(apiKey)
    } else {
      print("GMSApiKey not found in Info.plist or is empty.")
    }
#endif

    // Google Sign-In 설정
#if canImport(GoogleSignIn)
    if let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
       let plist = NSDictionary(contentsOfFile: path),
       let clientId = plist["CLIENT_ID"] as? String {
      GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientId)
    } else {
      print("GoogleService-Info.plist 파일을 찾을 수 없거나 CLIENT_ID가 없습니다.")
    }
#endif

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Queue the first link until Flutter has finished the splash screen.
  // Dart validates every route and identifier before navigating.
  private func captureLink(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
          url.user == nil, url.password == nil, url.port == nil else { return false }
    let legacyTrip = scheme == "milecatchoauth" && host == "trip" && url.path.isEmpty
    let shared = (scheme == "https" && host == "milecatch.com") ||
                 (scheme == "milecatch" && host == "open")
    guard legacyTrip || (shared && (url.path == "/trips" || ["/posts/", "/trips/", "/s/"].contains(where: { url.path.hasPrefix($0) })))
      else { return false }
    if linksReady, let channel = appLinks {
      channel.invokeMethod("openLink", arguments: url.absoluteString)
    } else {
      pendingLink = url.absoluteString
    }
    return true
  }

  override func application(_ app: UIApplication,
                            open url: URL,
                            options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    if captureLink(url) { return true }
#if canImport(GoogleSignIn)
    if GIDSignIn.sharedInstance.handle(url) { return true }
#endif
    return super.application(app, open: url, options: options)
  }

  override func application(_ application: UIApplication,
                            continue userActivity: NSUserActivity,
                            restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
    if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
       let url = userActivity.webpageURL, captureLink(url) { return true }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }
}
