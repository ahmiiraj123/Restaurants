import UIKit
import WebKit
import VisionKit
import AVFoundation

// Adopt the scene lifecycle for iOS 27 and earlier supported releases.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        configuration.sceneClass = UIWindowScene.self
        configuration.delegateClass = RestaurantSceneDelegate.self
        return configuration
    }
}

final class RestaurantSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = RestaurantController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

final class RestaurantController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, DataScannerViewControllerDelegate {
    private let base = URL(string: "https://ahmiiraj123.github.io/Restaurants/")!
    private let staff = Bundle.main.object(forInfoDictionaryKey: "RestaurantStaff") as? Bool ?? false
    private var web: WKWebView!
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var observation: NSKeyValueObservation?
    private var scanner: DataScannerViewController?
    private var downloadFiles: [ObjectIdentifier: URL] = [:]
    private var initialURL: URL { staff ? base.appendingPathComponent("admin.html") : base }
    private let staffPages: Set<String> = ["admin.html","management.html","settings.html","history.html","kitchen.html","waiter.html","qr-codes.html","screen.html","404.html"]
    private let customerPages: Set<String> = ["","index.html","order-status.html","session-ended.html","404.html"]
    private func permitted(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host == base.host, url.port == nil, url.user == nil, url.password == nil, url.path.hasPrefix("/Restaurants/") || url.path == "/Restaurants" else { return false }
        let page = url.path == "/Restaurants" ? "" : String(url.path.dropFirst("/Restaurants/".count))
        return (staff ? staffPages : customerPages).contains(page)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = staff ? UIColor(red: 0.09, green: 0.14, blue: 0.24, alpha: 1) : UIColor(red: 0.24, green: 0.13, blue: 0.19, alpha: 1)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.userContentController.add(self, name: "restaurantScan")
        let js = """
        document.addEventListener('click', function(e) {
          const b=e.target.closest && e.target.closest('#ttScanStart');
          if(!b || document.body.dataset.ttTableNavigation!=='available') return;
          e.preventDefault(); e.stopImmediatePropagation();
          window.webkit.messageHandlers.restaurantScan.postMessage('scan');
        }, true);
        """
        config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.translatesAutoresizingMaskIntoConstraints = false
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.progressTintColor = staff ? .systemBlue : .systemOrange
        progress.trackTintColor = .clear
        view.addSubview(web)
        view.addSubview(progress)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            progress.topAnchor.constraint(equalTo: web.topAnchor),
            progress.leadingAnchor.constraint(equalTo: web.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: web.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 4)
        ])
        observation = web.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
            DispatchQueue.main.async {
                self?.progress.setProgress(Float(web.estimatedProgress), animated: true)
                self?.progress.isHidden = web.estimatedProgress >= 1
            }
        }
        web.load(URLRequest(url: initialURL))
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if action.shouldPerformDownload, permitted(url) || (url.scheme == "blob" && url.absoluteString.hasPrefix("blob:https://ahmiiraj123.github.io/")) {
            decisionHandler(.download); return
        }
        if permitted(url) { decisionHandler(.allow); return }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated && ["https","mailto","tel"].contains(url.scheme ?? "") {
            if url.host == base.host { return }
            UIApplication.shared.open(url)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.response.mimeType == "application/pdf" || !response.canShowMIMEType { decisionHandler(.download) }
        else { decisionHandler(.allow) }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, permitted(url) { webView.load(action.request) }
        return nil
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = URL(fileURLWithPath: suggestedFilename).lastPathComponent
            let file = folder.appendingPathComponent(name.isEmpty ? "Receipt.pdf" : name)
            downloadFiles[ObjectIdentifier(download)] = file
            completionHandler(file)
        } catch { completionHandler(nil) }
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadFiles.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = view
        share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        present(share, animated: true)
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloadFiles.removeValue(forKey: ObjectIdentifier(download)) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        showMessage("Download failed", "Please try downloading the receipt again.")
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        progress.isHidden = true
        let alert = UIAlertController(title: "Connection unavailable", message: "Connect to the internet and try again.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Retry", style: .default) { [weak self] _ in
            guard let self = self else { return }
            if self.web.url != nil { self.web.reload() } else { self.web.load(URLRequest(url: self.initialURL)) }
        })
        alert.addAction(UIAlertAction(title: "Close", style: .cancel))
        if presentedViewController == nil { present(alert, animated: true) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !staff, message.name == "restaurantScan", message.frameInfo.isMainFrame, let url = web.url, permitted(url), scanner == nil else { return }
        web.evaluateJavaScript("document.body.dataset.ttTableNavigation === 'available'") { [weak self] value, _ in
            if value as? Bool == true { self?.openScanner() }
        }
    }
    private func openScanner() {
        guard scanner == nil, presentedViewController == nil else { return }
        guard DataScannerViewController.isSupported else { showMessage("Camera unavailable", "Paste the table link instead."); return }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard allowed, DataScannerViewController.isAvailable else { self.showMessage("Camera unavailable", "Allow camera access in Settings or paste the table link."); return }
                let scan = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
                scan.delegate = self
                self.scanner = scan
                scan.navigationItem.title = "Scan table QR"
                scan.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(self.closeScanner))
                let nav = UINavigationController(rootViewController: scan)
                nav.modalPresentationStyle = .fullScreen
                self.present(nav, animated: true) {
                    do { try scan.startScanning() } catch { self.closeScanner() }
                }
            }
        }
    }
    @objc private func closeScanner() {
        scanner?.stopScanning()
        scanner = nil
        dismiss(animated: true)
    }
    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        guard scanner === dataScanner else { return }
        for item in addedItems {
            guard case .barcode(let code) = item, let raw = code.payloadStringValue, let url = URL(string: raw), permitted(url) else { continue }
            dataScanner.stopScanning()
            scanner = nil
            dismiss(animated: true) { [weak self] in
                guard let self = self else { return }
                // Submit via the existing scanner form so session locks and QR validation remain authoritative.
                let encoded = (try? JSONSerialization.data(withJSONObject: [raw])) ?? Data("[]".utf8)
                let literal = String(decoding: encoded, as: UTF8.self)
                self.web.evaluateJavaScript("if(document.body.dataset.ttTableNavigation==='available'){document.getElementById('ttScanLink').value=("+literal+")[0];document.getElementById('ttScanForm').requestSubmit();}")
            }
            break
        }
    }
    private func showMessage(_ title: String, _ message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
        present(alert, animated: true)
    }
}
