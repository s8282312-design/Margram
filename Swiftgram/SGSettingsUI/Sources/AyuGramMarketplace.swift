import Foundation
import UIKit
import AVFoundation
import AVKit
import PhotosUI
import CryptoKit
import UniformTypeIdentifiers
import Display
import AsyncDisplayKit
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import ItemListUI
import ComponentFlow
import GlassBackgroundComponent
import SGSimpleSettings
import SGStrings

struct AyuGramMarketFinding: Equatable {
    let level: String
    let text: String
}

struct AyuGramMarketScan: Equatable {
    let verdict: String
    let findings: [AyuGramMarketFinding]
    let ai: String

    static func from(_ object: Any?) -> AyuGramMarketScan? {
        guard let object = object as? [String: Any], let verdict = object["verdict"] as? String else {
            return nil
        }
        let findings = (object["findings"] as? [[String: Any]] ?? []).compactMap { item -> AyuGramMarketFinding? in
            guard let level = item["level"] as? String, let text = item["text"] as? String else {
                return nil
            }
            return AyuGramMarketFinding(level: level, text: text)
        }
        let ai = ((object["ai"] as? [String: Any])?["summary"] as? String) ?? ""
        return AyuGramMarketScan(verdict: verdict, findings: findings, ai: ai)
    }
}

struct AyuGramMarketMedia: Equatable {
    let url: URL
    let isVideo: Bool
}

struct AyuGramMarketPlugin: Equatable {
    let slug: String
    let name: String
    let description: String
    let version: String
    let authorId: Int64
    let authorName: String
    let authorUsername: String
    let permissions: [String]
    let domains: [String]
    let downloads: Int
    let media: [AyuGramMarketMedia]
    let fileExt: String
    let fileSize: Int
    let sha256: String
    let downloadURL: URL?
    let pageURL: URL?
    let scan: AyuGramMarketScan?
    let about: String
    let changelog: String
    let status: String
    let pending: Bool
    let updatedAt: Double

    static func from(_ object: Any?) -> AyuGramMarketPlugin? {
        guard let object = object as? [String: Any], let slug = object["slug"] as? String, let name = object["name"] as? String else {
            return nil
        }
        let author = object["author"] as? [String: Any] ?? [:]
        let file = object["file"] as? [String: Any] ?? [:]
        let media = (object["media"] as? [[String: Any]] ?? []).compactMap { item -> AyuGramMarketMedia? in
            guard let raw = item["url"] as? String, let url = URL(string: raw) else {
                return nil
            }
            return AyuGramMarketMedia(url: url, isVideo: (item["kind"] as? String) == "video")
        }
        return AyuGramMarketPlugin(
            slug: slug,
            name: name,
            description: object["description"] as? String ?? "",
            version: object["version"] as? String ?? "",
            authorId: Int64(author["id"] as? String ?? "") ?? 0,
            authorName: author["name"] as? String ?? "",
            authorUsername: author["username"] as? String ?? "",
            permissions: object["permissions"] as? [String] ?? [],
            domains: object["domains"] as? [String] ?? [],
            downloads: (object["downloads"] as? NSNumber)?.intValue ?? 0,
            media: media,
            fileExt: file["ext"] as? String ?? "js",
            fileSize: (file["size"] as? NSNumber)?.intValue ?? 0,
            sha256: file["sha256"] as? String ?? "",
            downloadURL: (object["downloadUrl"] as? String).flatMap(URL.init(string:)),
            pageURL: (object["pageUrl"] as? String).flatMap(URL.init(string:)),
            scan: AyuGramMarketScan.from(object["scan"]),
            about: object["about"] as? String ?? "",
            changelog: object["changelog"] as? String ?? "",
            status: object["status"] as? String ?? "live",
            pending: object["pending"] as? Bool ?? false,
            updatedAt: (object["updatedAt"] as? NSNumber)?.doubleValue ?? (object["updated_at"] as? NSNumber)?.doubleValue ?? 0.0
        )
    }

    var authorTitle: String {
        if !self.authorName.isEmpty {
            return self.authorName
        }
        if !self.authorUsername.isEmpty {
            return "@" + self.authorUsername
        }
        return "ID \(self.authorId)"
    }
}

struct AyuGramMarketSubmission: Equatable {
    let sid: String
    let slug: String
    let name: String
    let version: String
    let status: String
    let reason: String
    let createdAt: Double

    static func from(_ object: Any?, locale: String) -> AyuGramMarketSubmission? {
        guard let object = object as? [String: Any], let sid = object["sid"] as? String else {
            return nil
        }
        let russian = ["ru", "uk", "be", "kk"].contains(locale)
        let reason = (russian ? object["reason"] as? String : object["reasonEn"] as? String) ?? ""
        return AyuGramMarketSubmission(sid: sid, slug: object["slug"] as? String ?? "", name: object["name"] as? String ?? "", version: object["version"] as? String ?? "", status: object["status"] as? String ?? "", reason: reason, createdAt: (object["createdAt"] as? NSNumber)?.doubleValue ?? 0.0)
    }
}

enum AyuGramMarketInstalls {
    private static let key = "ayugram.market.installs"

    static func record(pluginId: String, slug: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        all[pluginId] = slug
        UserDefaults.standard.set(all, forKey: key)
    }

    static func installed(slug: String) -> AyuGramPluginInfo? {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return AyuGramPluginManager.shared.plugins.first(where: { all[$0.id] == slug || $0.id.lowercased() == slug })
    }

    static func hasUpdate(_ plugin: AyuGramMarketPlugin) -> Bool {
        guard let info = installed(slug: plugin.slug) else {
            return false
        }
        return ayuGramCompareVersions(plugin.version, info.version) > 0
    }
}

func ayuGramCompareVersions(_ a: String, _ b: String) -> Int {
    let split: (String) -> [Int] = { value in
        value.components(separatedBy: CharacterSet(charactersIn: ".-+")).map { Int($0.filter { $0.isNumber }) ?? 0 }
    }
    let left = split(a)
    let right = split(b)
    for index in 0 ..< max(left.count, right.count) {
        let l = index < left.count ? left[index] : 0
        let r = index < right.count ? right[index] : 0
        if l != r {
            return l > r ? 1 : -1
        }
    }
    return 0
}

private final class AyuGramMarketUploadDelegate: NSObject, URLSessionDataDelegate {
    var progress: ((Double) -> Void)?
    var completion: ((Int, [String: Any]) -> Void)?
    private var data = Data()

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else {
            return
        }
        let value = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        DispatchQueue.main.async {
            self.progress?(value)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = error == nil ? ((task.response as? HTTPURLResponse)?.statusCode ?? 0) : 0
        let object = (try? JSONSerialization.jsonObject(with: self.data)) as? [String: Any] ?? [:]
        let completion = self.completion
        self.completion = nil
        session.finishTasksAndInvalidate()
        DispatchQueue.main.async {
            completion?(status, object)
        }
    }
}

final class AyuGramMarketClient {
    static let shared = AyuGramMarketClient()
    static let base = AyuGramSecurity.relayURL + "/market"
    static let site = "https://marketplace.mapixdev.com"

    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30.0
        self.session = URLSession(configuration: configuration)
    }

    private func request(_ path: String, method: String = "GET", accountId: Int64? = nil) -> URLRequest? {
        guard let url = URL(string: AyuGramMarketClient.base + path) else {
            return nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30.0)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId, !AyuGramProfileRelay.shared.authorize(&request, accountId: accountId) {
            return nil
        }
        return request
    }

    private func perform(_ request: URLRequest?, completion: @escaping (Int, [String: Any]) -> Void) {
        guard let request else {
            completion(0, [:])
            return
        }
        self.session.dataTask(with: request, completionHandler: { data, response, error in
            let status = error == nil ? ((response as? HTTPURLResponse)?.statusCode ?? 0) : 0
            let object = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            DispatchQueue.main.async {
                completion(status, object)
            }
        }).resume()
    }

    func list(query: String, sort: String, completion: @escaping ([AyuGramMarketPlugin]?) -> Void) {
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "sort", value: sort)]
        self.perform(self.request("/api/plugins" + (components.percentEncodedQuery.map { "?" + $0 } ?? "")), completion: { status, object in
            guard status == 200 else {
                completion(nil)
                return
            }
            completion((object["items"] as? [Any] ?? []).compactMap { AyuGramMarketPlugin.from($0) })
        })
    }

    func detail(slug: String, completion: @escaping (AyuGramMarketPlugin?) -> Void) {
        let escaped = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        self.perform(self.request("/api/plugins/" + escaped), completion: { status, object in
            completion(status == 200 ? AyuGramMarketPlugin.from(object["plugin"]) : nil)
        })
    }

    func mine(accountId: Int64, locale: String, completion: @escaping (Int, Bool, [AyuGramMarketPlugin], [AyuGramMarketSubmission]) -> Void) {
        self.perform(self.request("/api/mine", accountId: accountId), completion: { status, object in
            let plugins = (object["plugins"] as? [Any] ?? []).compactMap { AyuGramMarketPlugin.from($0) }
            let submissions = (object["submissions"] as? [Any] ?? []).compactMap { AyuGramMarketSubmission.from($0, locale: locale) }
            completion(status, object["verified"] as? Bool ?? false, plugins, submissions)
        })
    }

    func remove(slug: String, accountId: Int64, completion: @escaping (Bool) -> Void) {
        let escaped = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        self.perform(self.request("/api/plugins/" + escaped, method: "DELETE", accountId: accountId), completion: { status, _ in
            completion(status == 200)
        })
    }

    func scan(data: Data, name: String, completion: @escaping (AyuGramMarketScan?) -> Void) {
        let escaped = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "plugin.js"
        guard var request = self.request("/api/scan?name=" + escaped, method: "POST") else {
            completion(nil)
            return
        }
        request.timeoutInterval = 15.0
        request.httpBody = data
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        self.perform(request, completion: { status, object in
            completion(status == 200 ? AyuGramMarketScan.from(object["scan"]) : nil)
        })
    }

    func download(_ plugin: AyuGramMarketPlugin, progress: ((CGFloat) -> Void)? = nil, completion: @escaping (URL?) -> Void) {
        if let progress, let url = plugin.downloadURL {
            let ext = plugin.fileExt.isEmpty ? "js" : plugin.fileExt
            let expectedSha = plugin.sha256.lowercased()
            let delegate = AyuGramMarketDownloadDelegate(expectedSha: expectedSha, ext: ext, progress: progress, completion: completion)
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            session.downloadTask(with: url).resume()
            return
        }
        self.downloadSimple(plugin, completion: completion)
    }

    private func downloadSimple(_ plugin: AyuGramMarketPlugin, completion: @escaping (URL?) -> Void) {
        guard let url = plugin.downloadURL else {
            completion(nil)
            return
        }
        self.session.downloadTask(with: url, completionHandler: { location, response, _ in
            guard let location, (response as? HTTPURLResponse)?.statusCode == 200, let data = try? Data(contentsOf: location) else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard plugin.sha256.isEmpty || digest == plugin.sha256.lowercased() else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                return
            }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + plugin.slug + "." + (plugin.fileExt == "zip" ? "zip" : "js"))
            let saved = (try? data.write(to: target)) != nil
            DispatchQueue.main.async {
                completion(saved ? target : nil)
            }
        }).resume()
    }

    func submit(accountId: Int64, file: URL, meta: [String: Any], media: [(Data, String, String)], progress: @escaping (Double) -> Void, completion: @escaping (Int, [String: Any]) -> Void) {
        guard var request = self.request("/api/submit", method: "POST", accountId: accountId), let fileData = try? Data(contentsOf: file), let metaData = try? JSONSerialization.data(withJSONObject: meta) else {
            completion(0, [:])
            return
        }
        let boundary = "ayugram-" + UUID().uuidString
        var body = Data()
        func part(_ name: String, filename: String?, mime: String?, data: Data) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            var disposition = "Content-Disposition: form-data; name=\"\(name)\""
            if let filename {
                disposition += "; filename=\"\(filename.replacingOccurrences(of: "\"", with: "_"))\""
            }
            body.append((disposition + "\r\n").data(using: .utf8)!)
            if let mime {
                body.append("Content-Type: \(mime)\r\n".data(using: .utf8)!)
            }
            body.append("\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n".data(using: .utf8)!)
        }
        part("meta", filename: nil, mime: "application/json", data: metaData)
        part("file", filename: file.lastPathComponent, mime: "application/octet-stream", data: fileData)
        for (data, mime, name) in media {
            part("media", filename: name, mime: mime, data: data)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
        request.timeoutInterval = 300.0
        let delegate = AyuGramMarketUploadDelegate()
        delegate.progress = progress
        delegate.completion = completion
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.uploadTask(with: request, from: body).resume()
    }
}

private final class AyuGramMarketDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let expectedSha: String
    private let ext: String
    private let progress: (CGFloat) -> Void
    private let completion: (URL?) -> Void
    var session: URLSession?
    private var finished = false

    init(expectedSha: String, ext: String, progress: @escaping (CGFloat) -> Void, completion: @escaping (URL?) -> Void) {
        self.expectedSha = expectedSha
        self.ext = ext
        self.progress = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else {
            return
        }
        let ratio = max(0.0, min(1.0, CGFloat(totalBytesWritten) / CGFloat(totalBytesExpectedToWrite)))
        DispatchQueue.main.async {
            self.progress(ratio)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        var result: URL?
        if let data = try? Data(contentsOf: location), !data.isEmpty {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if self.expectedSha.isEmpty || digest == self.expectedSha {
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + self.ext)
                try? FileManager.default.removeItem(at: target)
                if (try? data.write(to: target, options: .atomic)) != nil {
                    result = target
                }
            }
        }
        self.finish(result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil {
            self.finish(nil)
        }
    }

    private func finish(_ url: URL?) {
        if self.finished {
            return
        }
        self.finished = true
        self.session?.finishTasksAndInvalidate()
        self.session = nil
        DispatchQueue.main.async {
            self.completion(url)
        }
    }
}

private final class AyuGramMarketImages {
    static let shared = AyuGramMarketImages()
    private let cache = NSCache<NSURL, UIImage>()
    private let lock = NSLock()
    private var pending: [URL: [(UIImage?) -> Void]] = [:]

    private init() {
        self.cache.totalCostLimit = 64 * 1024 * 1024
        self.cache.countLimit = 120
    }

    private func imageCost(_ image: UIImage) -> Int {
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        let scale = max(1.0, image.scale)
        return Int(image.size.width * scale * image.size.height * scale * 4.0)
    }

    func load(_ media: AyuGramMarketMedia, completion: @escaping (UIImage?) -> Void) {
        if let image = self.cache.object(forKey: media.url as NSURL) {
            completion(image)
            return
        }
        self.lock.lock()
        if self.pending[media.url] != nil {
            self.pending[media.url]?.append(completion)
            self.lock.unlock()
            return
        }
        self.pending[media.url] = [completion]
        self.lock.unlock()

        if media.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 900.0, height: 900.0)
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: 0.5, preferredTimescale: 600))], completionHandler: { [weak self] _, image, _, result, _ in
                let poster = result == .succeeded ? image.map { UIImage(cgImage: $0) } : nil
                self?.complete(url: media.url, image: poster)
            })
            return
        }
        URLSession.shared.dataTask(with: media.url, completionHandler: { [weak self] data, _, _ in
            var image: UIImage?
            if let data, let source = CGImageSourceCreateWithData(data as CFData, nil) {
                let options: [String: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                    kCGImageSourceCreateThumbnailWithTransform as String: true,
                    kCGImageSourceThumbnailMaxPixelSize as String: 1600
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
            }
            self?.complete(url: media.url, image: image)
        }).resume()
    }

    private func complete(url: URL, image: UIImage?) {
        if let image {
            self.cache.setObject(image, forKey: url as NSURL, cost: self.imageCost(image))
        }
        self.lock.lock()
        let callbacks = self.pending.removeValue(forKey: url) ?? []
        self.lock.unlock()
        DispatchQueue.main.async {
            for callback in callbacks {
                callback(image)
            }
        }
    }
}

private final class AyuGramShimmerView: UIView {
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.gradient.startPoint = CGPoint(x: 0.0, y: 0.5)
        self.gradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        self.gradient.locations = [0.0, 0.5, 1.0]
        self.layer.addSublayer(self.gradient)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.gradient.frame = CGRect(x: -self.bounds.width, y: 0.0, width: self.bounds.width * 3.0, height: self.bounds.height)
    }

    func update(theme: PresentationTheme) {
        let base = theme.list.itemPrimaryTextColor.withAlphaComponent(theme.overallDarkAppearance ? 0.07 : 0.05)
        let bright = theme.list.itemPrimaryTextColor.withAlphaComponent(theme.overallDarkAppearance ? 0.16 : 0.12)
        self.backgroundColor = base
        self.gradient.colors = [base.cgColor, bright.cgColor, base.cgColor]
        self.start()
    }

    func start() {
        guard self.gradient.animation(forKey: "shimmer") == nil else {
            return
        }
        let anim = CABasicAnimation(keyPath: "locations")
        anim.fromValue = [-1.0, -0.5, 0.0]
        anim.toValue = [1.0, 1.5, 2.0]
        anim.duration = 1.25
        anim.repeatCount = .infinity
        self.gradient.add(anim, forKey: "shimmer")
    }

    func stop() {
        self.gradient.removeAnimation(forKey: "shimmer")
    }
}

private final class AyuGramMarketZoomPage: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var playerController: AVPlayerViewController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.delegate = self
        self.minimumZoomScale = 1.0
        self.maximumZoomScale = 4.0
        self.showsHorizontalScrollIndicator = false
        self.showsVerticalScrollIndicator = false
        self.backgroundColor = .clear
        self.imageView.contentMode = .scaleAspectFit
        self.addSubview(self.imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(self.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        self.addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if self.zoomScale == 1.0 {
            self.imageView.frame = self.bounds
            self.contentSize = self.bounds.size
        }
        self.playerController?.view.frame = self.bounds
    }

    func configure(media: AyuGramMarketMedia, initialImage: UIImage?, host: UIViewController) {
        self.imageView.image = initialImage
        if media.isVideo {
            self.maximumZoomScale = 1.0
            let playerVC = AVPlayerViewController()
            playerVC.player = AVPlayer(url: media.url)
            host.addChild(playerVC)
            self.addSubview(playerVC.view)
            playerVC.view.frame = self.bounds
            playerVC.didMove(toParent: host)
            self.playerController = playerVC
        } else {
            AyuGramMarketImages.shared.load(media, completion: { [weak self] image in
                if let image {
                    self?.imageView.image = image
                }
            })
        }
    }

    func setActive(_ active: Bool) {
        if active {
            self.playerController?.player?.play()
        } else {
            self.playerController?.player?.pause()
            if self.zoomScale != 1.0 {
                self.setZoomScale(1.0, animated: false)
            }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return self.playerController == nil ? self.imageView : nil
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard self.playerController == nil else {
            return
        }
        if self.zoomScale > 1.05 {
            self.setZoomScale(1.0, animated: true)
        } else {
            let point = recognizer.location(in: self.imageView)
            let size = CGSize(width: self.bounds.width / 2.5, height: self.bounds.height / 2.5)
            let rect = CGRect(x: point.x - size.width / 2.0, y: point.y - size.height / 2.0, width: size.width, height: size.height)
            self.zoom(to: rect, animated: true)
        }
    }
}

private final class AyuGramMarketGalleryController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let media: [AyuGramMarketMedia]
    private let initialImages: [UIImage?]
    private var currentIndex: Int
    private let pager = UIScrollView()
    private var pages: [AyuGramMarketZoomPage] = []
    private let closeButton = UIButton(type: .system)
    private let counterLabel = UILabel()
    private let backdropView = UIView()
    private var didInitialLayout = false

    init(media: [AyuGramMarketMedia], initialImages: [UIImage?], startIndex: Int) {
        self.media = media
        self.initialImages = initialImages
        self.currentIndex = max(0, min(media.count - 1, startIndex))
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .overFullScreen
        self.modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .clear
        self.backdropView.backgroundColor = .black
        self.view.addSubview(self.backdropView)

        self.pager.isPagingEnabled = true
        self.pager.showsHorizontalScrollIndicator = false
        self.pager.delegate = self
        self.view.addSubview(self.pager)

        for (index, item) in self.media.enumerated() {
            let page = AyuGramMarketZoomPage()
            let preview = index < self.initialImages.count ? self.initialImages[index] : nil
            page.configure(media: item, initialImage: preview, host: self)
            self.pager.addSubview(page)
            self.pages.append(page)
        }

        self.closeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28.0)), for: .normal)
        self.closeButton.tintColor = UIColor.white.withAlphaComponent(0.9)
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.view.addSubview(self.closeButton)

        self.counterLabel.font = Font.semibold(15.0)
        self.counterLabel.textColor = .white
        self.counterLabel.textAlignment = .center
        self.view.addSubview(self.counterLabel)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.panned(_:)))
        pan.delegate = self
        self.view.addGestureRecognizer(pan)
        self.updateCounter()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = self.view.bounds
        self.backdropView.frame = bounds
        self.pager.frame = bounds
        for (index, page) in self.pages.enumerated() {
            page.frame = CGRect(x: CGFloat(index) * bounds.width, y: 0.0, width: bounds.width, height: bounds.height)
        }
        self.pager.contentSize = CGSize(width: CGFloat(self.pages.count) * bounds.width, height: bounds.height)
        let top = self.view.safeAreaInsets.top + 10.0
        self.closeButton.frame = CGRect(x: bounds.width - 54.0, y: top, width: 40.0, height: 40.0)
        self.counterLabel.frame = CGRect(x: 64.0, y: top + 8.0, width: bounds.width - 128.0, height: 24.0)
        if !self.didInitialLayout && bounds.width > 0.0 {
            self.didInitialLayout = true
            self.pager.contentOffset = CGPoint(x: CGFloat(self.currentIndex) * bounds.width, y: 0.0)
            self.activatePage(self.currentIndex)
        }
    }

    private func updateCounter() {
        self.counterLabel.text = self.media.count > 1 ? "\(self.currentIndex + 1) / \(self.media.count)" : ""
    }

    private func activatePage(_ index: Int) {
        for (idx, page) in self.pages.enumerated() {
            page.setActive(idx == index)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard self.view.bounds.width > 0.0 else {
            return
        }
        let next = max(0, min(self.pages.count - 1, Int(round(scrollView.contentOffset.x / self.view.bounds.width))))
        if next != self.currentIndex {
            self.currentIndex = next
            self.updateCounter()
            self.activatePage(next)
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        if self.currentIndex < self.pages.count && self.pages[self.currentIndex].zoomScale > 1.05 {
            return false
        }
        let velocity = pan.velocity(in: self.view)
        return abs(velocity.y) > abs(velocity.x) && velocity.y > 0.0
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: self.view)
        let progress = max(0.0, min(1.0, translation.y / 240.0))
        switch recognizer.state {
        case .changed:
            let y = max(0.0, translation.y)
            self.pager.transform = CGAffineTransform(translationX: 0.0, y: y)
            self.backdropView.alpha = 1.0 - progress * 0.75
            self.closeButton.alpha = 1.0 - progress
            self.counterLabel.alpha = 1.0 - progress
        case .ended, .cancelled:
            let velocity = recognizer.velocity(in: self.view).y
            if translation.y > 110.0 || velocity > 700.0 {
                self.activatePage(-1)
                self.dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.25, animations: {
                    self.pager.transform = .identity
                    self.backdropView.alpha = 1.0
                    self.closeButton.alpha = 1.0
                    self.counterLabel.alpha = 1.0
                })
            }
        default:
            break
        }
    }

    @objc private func closePressed() {
        self.activatePage(-1)
        self.dismiss(animated: true)
    }
}

private func ayuMarketVerdictColor(_ verdict: String) -> UIColor {
    switch verdict {
    case "clean":
        return UIColor(red: 0.24, green: 0.81, blue: 0.56, alpha: 1.0)
    case "danger":
        return UIColor(red: 1.0, green: 0.36, blue: 0.36, alpha: 1.0)
    default:
        return UIColor(red: 0.96, green: 0.69, blue: 0.25, alpha: 1.0)
    }
}

private func ayuMarketVerdictText(_ verdict: String, locale: String) -> String {
    return i18n("Ayu.Market.Verdict." + (["clean", "warn", "danger"].contains(verdict) ? verdict : "warn"), locale)
}

func ayuGramMarketScanText(_ scan: AyuGramMarketScan, locale: String) -> String {
    var lines = [i18n("Ayu.Market.Check", locale) + ": " + ayuMarketVerdictText(scan.verdict, locale: locale)]
    for finding in scan.findings.prefix(4) {
        lines.append((finding.level == "danger" ? "⛔ " : "⚠️ ") + finding.text)
    }
    if !scan.ai.isEmpty {
        lines.append(scan.ai)
    }
    return lines.joined(separator: "\n")
}

private func ayuMarketErrorText(_ status: Int, _ object: [String: Any], locale: String) -> String {
    let code = object["error"] as? String ?? ""
    if status == 0 {
        return i18n("Ayu.Market.Error.Network", locale)
    }
    let known = ["unverified", "media_required", "slug_taken", "version_not_newer", "rate_limited", "bad_plugin", "bad_plugin_id", "file_too_large", "media_too_large", "too_many_media", "bad_description", "bad_name", "author_blocked", "plugin_blocked", "too_many_plugins", "unsupported_media", "bad_media", "storage_full", "banned", "too_large"]
    if known.contains(code) {
        if code == "version_not_newer", let current = object["current"] as? String {
            return i18n("Ayu.Market.Error.version_not_newer", locale) + " (" + current + ")"
        }
        return i18n("Ayu.Market.Error." + code, locale)
    }
    return i18n("Ayu.Market.Error.Server", locale)
}

private func ayuMarketAccountId(_ context: AccountContext) -> Int64 {
    return context.account.peerId.id._internalGetInt64Value()
}

private func ayuMarketOpenAuthor(context: AccountContext, plugin: AyuGramMarketPlugin) {
    if !plugin.authorUsername.isEmpty {
        let _ = (context.engine.peers.resolvePeerByName(name: plugin.authorUsername, referrer: nil)
        |> mapToSignal { result -> Signal<EnginePeer?, NoError> in
            if case let .result(peer) = result {
                return .single(peer)
            }
            return .single(nil)
        }
        |> deliverOnMainQueue).startStandalone(next: { peer in
            guard let peer, let navigation = context.sharedContext.mainWindow?.viewController as? NavigationController else {
                return
            }
            Task { @MainActor in
                context.sharedContext.pushPeerInfoController(context: context, peer: peer, push: { [weak navigation] controller in
                    navigation?.pushViewController(controller)
                })
            }
        })
        return
    }
    guard plugin.authorId > 0 else {
        return
    }
    let peerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(plugin.authorId))
    let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
    |> deliverOnMainQueue).startStandalone(next: { peer in
        guard let peer, let navigation = context.sharedContext.mainWindow?.viewController as? NavigationController else {
            return
        }
        Task { @MainActor in
            context.sharedContext.pushPeerInfoController(context: context, peer: peer, push: { [weak navigation] controller in
                navigation?.pushViewController(controller)
            })
        }
    })
}

private final class AyuGramGlassSegmentControl: UIView {
    private let backgroundView = GlassBackgroundView()
    private let indicator = UIView()
    private var buttons: [UIButton] = []
    private(set) var selectedIndex: Int = 0
    var onSelect: ((Int) -> Void)?

    init(titles: [String]) {
        super.init(frame: .zero)
        self.addSubview(self.backgroundView)
        self.indicator.layer.cornerCurve = .continuous
        self.backgroundView.contentView.addSubview(self.indicator)
        for (index, title) in titles.enumerated() {
            let button = UIButton(type: .system)
            button.tag = index
            button.setTitle(title, for: .normal)
            button.addTarget(self, action: #selector(self.buttonPressed(_:)), for: .touchUpInside)
            self.backgroundView.contentView.addSubview(button)
            self.buttons.append(button)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitles(_ titles: [String]) {
        for (index, button) in self.buttons.enumerated() where index < titles.count {
            button.setTitle(titles[index], for: .normal)
        }
    }

    func setSelectedIndex(_ index: Int, animated: Bool) {
        guard index >= 0 && index < self.buttons.count else {
            return
        }
        self.selectedIndex = index
        let updates = {
            self.layoutIndicator()
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0.0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.0, options: [], animations: updates)
        } else {
            updates()
        }
    }

    func update(presentationData: PresentationData) {
        let theme = presentationData.theme
        let fontSize = max(13.0, presentationData.listsFontSize.baseDisplaySize - 2.0)
        self.indicator.backgroundColor = theme.list.itemPrimaryTextColor.withAlphaComponent(theme.overallDarkAppearance ? 0.16 : 0.1)
        for (index, button) in self.buttons.enumerated() {
            button.titleLabel?.font = index == self.selectedIndex ? Font.semibold(fontSize) : Font.medium(fontSize)
            button.setTitleColor(index == self.selectedIndex ? theme.list.itemPrimaryTextColor : theme.list.itemSecondaryTextColor, for: .normal)
        }
        if self.bounds.width > 0.0 && self.bounds.height > 0.0 {
            self.backgroundView.update(size: self.bounds.size, cornerRadius: self.bounds.height / 2.0, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.backgroundView.frame = self.bounds
        let count = max(1, self.buttons.count)
        let pad: CGFloat = 3.0
        let itemWidth = max(0.0, (self.bounds.width - pad * 2.0) / CGFloat(count))
        let itemHeight = max(0.0, self.bounds.height - pad * 2.0)
        for (index, button) in self.buttons.enumerated() {
            button.frame = CGRect(x: pad + CGFloat(index) * itemWidth, y: pad, width: itemWidth, height: itemHeight)
        }
        self.layoutIndicator()
    }

    private func layoutIndicator() {
        let count = max(1, self.buttons.count)
        let pad: CGFloat = 3.0
        let itemWidth = max(0.0, (self.bounds.width - pad * 2.0) / CGFloat(count))
        let itemHeight = max(0.0, self.bounds.height - pad * 2.0)
        self.indicator.frame = CGRect(x: pad + CGFloat(self.selectedIndex) * itemWidth, y: pad, width: itemWidth, height: itemHeight)
        self.indicator.layer.cornerRadius = itemHeight / 2.0
    }

    @objc private func buttonPressed(_ sender: UIButton) {
        guard sender.tag != self.selectedIndex else {
            return
        }
        self.setSelectedIndex(sender.tag, animated: true)
        self.onSelect?(sender.tag)
    }
}

private final class AyuGramGlassSearchBar: UIView, UITextFieldDelegate {
    private let backgroundView = GlassBackgroundView()
    private let iconView = UIImageView()
    let textField = UITextField()
    private let clearButton = UIButton(type: .system)
    var onTextChange: ((String) -> Void)?
    var onReturn: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addSubview(self.backgroundView)
        self.iconView.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15.0, weight: .medium))
        self.iconView.contentMode = .center
        self.textField.returnKeyType = .search
        self.textField.autocorrectionType = .no
        self.textField.delegate = self
        self.textField.addTarget(self, action: #selector(self.textChanged), for: .editingChanged)
        self.clearButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.0)), for: .normal)
        self.clearButton.addTarget(self, action: #selector(self.clearPressed), for: .touchUpInside)
        self.clearButton.isHidden = true
        self.backgroundView.contentView.addSubview(self.iconView)
        self.backgroundView.contentView.addSubview(self.textField)
        self.backgroundView.contentView.addSubview(self.clearButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(presentationData: PresentationData, placeholder: String) {
        let theme = presentationData.theme
        let fontSize = max(14.0, presentationData.listsFontSize.baseDisplaySize - 1.0)
        self.iconView.tintColor = theme.list.itemSecondaryTextColor
        self.clearButton.tintColor = theme.list.itemSecondaryTextColor
        self.textField.font = Font.regular(fontSize)
        self.textField.textColor = theme.list.itemPrimaryTextColor
        self.textField.tintColor = theme.list.itemAccentColor
        self.textField.keyboardAppearance = theme.overallDarkAppearance ? .dark : .light
        self.textField.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: theme.list.itemSecondaryTextColor, .font: Font.regular(fontSize)])
        if self.bounds.width > 0.0 && self.bounds.height > 0.0 {
            self.backgroundView.update(size: self.bounds.size, cornerRadius: self.bounds.height / 2.0, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.backgroundView.frame = self.bounds
        let height = self.bounds.height
        self.iconView.frame = CGRect(x: 10.0, y: 0.0, width: 24.0, height: height)
        self.clearButton.frame = CGRect(x: self.bounds.width - 34.0, y: 0.0, width: 28.0, height: height)
        self.textField.frame = CGRect(x: 36.0, y: 0.0, width: max(0.0, self.bounds.width - 72.0), height: height)
    }

    @objc private func textChanged() {
        let value = self.textField.text ?? ""
        self.clearButton.isHidden = value.isEmpty
        self.onTextChange?(value)
    }

    @objc private func clearPressed() {
        self.textField.text = ""
        self.clearButton.isHidden = true
        self.onTextChange?("")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        self.onReturn?()
        return true
    }
}

private final class AyuGramMarketCell: UITableViewCell {
    let coverContainer = UIView()
    let coverBackdrop = UIImageView()
    let coverBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    let cover = UIImageView()
    let shimmer = AyuGramShimmerView()
    let placeholderIcon = UIImageView()
    let title = UILabel()
    let subtitle = UILabel()
    let meta = UILabel()
    let dot = UIView()
    let state = UILabel()
    var mediaURL: URL?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.coverContainer.clipsToBounds = true
        self.coverContainer.layer.cornerRadius = 12.0
        self.coverContainer.layer.cornerCurve = .continuous
        self.coverBackdrop.contentMode = .scaleAspectFill
        self.coverBackdrop.clipsToBounds = true
        self.coverBackdrop.isHidden = true
        self.coverBlur.isHidden = true
        self.cover.contentMode = .scaleAspectFill
        self.cover.clipsToBounds = true
        self.placeholderIcon.contentMode = .center
        self.placeholderIcon.isHidden = true
        self.coverContainer.addSubview(self.shimmer)
        self.coverContainer.addSubview(self.coverBackdrop)
        self.coverContainer.addSubview(self.coverBlur)
        self.coverContainer.addSubview(self.cover)
        self.coverContainer.addSubview(self.placeholderIcon)
        self.subtitle.numberOfLines = 2
        self.dot.layer.cornerRadius = 4.0
        self.state.textAlignment = .right
        for view in [self.coverContainer, self.title, self.subtitle, self.meta, self.dot, self.state] as [UIView] {
            self.contentView.addSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyImage(_ image: UIImage?, theme: PresentationTheme) {
        self.shimmer.isHidden = true
        self.shimmer.stop()
        guard let image else {
            self.cover.image = nil
            self.coverBackdrop.image = nil
            self.coverBackdrop.isHidden = true
            self.coverBlur.isHidden = true
            self.placeholderIcon.image = UIImage(systemName: "puzzlepiece.extension.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22.0, weight: .medium))
            self.placeholderIcon.tintColor = theme.list.itemAccentColor
            self.placeholderIcon.isHidden = false
            return
        }
        self.placeholderIcon.isHidden = true
        let ratio = image.size.width / max(1.0, image.size.height)
        let targetRatio: CGFloat = 1.6
        if abs(ratio - targetRatio) > 0.35 {
            self.cover.contentMode = .scaleAspectFit
            self.coverBackdrop.image = image
            self.coverBackdrop.isHidden = false
            self.coverBlur.effect = UIBlurEffect(style: theme.overallDarkAppearance ? .systemThinMaterialDark : .systemThinMaterialLight)
            self.coverBlur.isHidden = false
        } else {
            self.cover.contentMode = .scaleAspectFill
            self.coverBackdrop.image = nil
            self.coverBackdrop.isHidden = true
            self.coverBlur.isHidden = true
        }
        self.cover.image = image
    }

    func showLoading(theme: PresentationTheme) {
        self.cover.image = nil
        self.coverBackdrop.image = nil
        self.coverBackdrop.isHidden = true
        self.coverBlur.isHidden = true
        self.placeholderIcon.isHidden = true
        self.shimmer.isHidden = false
        self.shimmer.update(theme: theme)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 14.0
        let height = self.contentView.bounds.height
        let coverHeight: CGFloat = 60.0
        let coverWidth: CGFloat = 96.0
        self.coverContainer.frame = CGRect(x: inset, y: floor((height - coverHeight) / 2.0), width: coverWidth, height: coverHeight)
        self.shimmer.frame = self.coverContainer.bounds
        self.coverBackdrop.frame = self.coverContainer.bounds
        self.coverBlur.frame = self.coverContainer.bounds
        self.cover.frame = self.coverContainer.bounds
        self.placeholderIcon.frame = self.coverContainer.bounds
        let left = self.coverContainer.frame.maxX + 12.0
        let stateWidth: CGFloat = self.state.text?.isEmpty == false ? min(110.0, ceil(self.state.intrinsicContentSize.width)) : 0.0
        let right = self.contentView.bounds.width - inset
        self.state.frame = CGRect(x: right - stateWidth, y: 12.0, width: stateWidth, height: 20.0)
        self.title.frame = CGRect(x: left, y: 10.0, width: max(0.0, right - left - stateWidth - (stateWidth > 0.0 ? 8.0 : 0.0)), height: 22.0)
        let subtitleSize = self.subtitle.sizeThatFits(CGSize(width: max(0.0, right - left), height: 40.0))
        self.subtitle.frame = CGRect(x: left, y: 33.0, width: max(0.0, right - left), height: min(38.0, subtitleSize.height))
        self.dot.frame = CGRect(x: left, y: height - 20.0, width: 8.0, height: 8.0)
        self.meta.frame = CGRect(x: left + 14.0, y: height - 25.0, width: max(0.0, right - left - 14.0), height: 18.0)
    }
}

private final class AyuGramMarketListController: ViewController, UITableViewDataSource, UITableViewDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?
    private let tableView = UITableView(frame: CGRect(), style: .insetGrouped)
    private let segment: AyuGramGlassSegmentControl
    private let searchContainer = UIView()
    private let searchBar = AyuGramGlassSearchBar()
    private let emptyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIRefreshControl()
    private var plugins: [AyuGramMarketPlugin] = []
    private var minePlugins: [AyuGramMarketPlugin] = []
    private var mineSubmissions: [AyuGramMarketSubmission] = []
    private var mineVerified = true
    private var mineLoaded = false
    private var sort = "popular"
    private var query = ""
    private var loading = false
    private var searchTimer: Foundation.Timer?
    private var pluginsObserver: NSObjectProtocol?
    private var validLayout: ContainerViewLayout?

    private var locale: String {
        return self.presentationData.strings.baseLanguageCode
    }

    init(context: AccountContext) {
        self.context = context
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationData = presentationData
        let locale = presentationData.strings.baseLanguageCode
        self.segment = AyuGramGlassSegmentControl(titles: [i18n("Ayu.Market.Catalog", locale), i18n("Ayu.Market.Mine", locale)])
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: presentationData))
        self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
        self.title = i18n("Ayu.Market.Title", locale)
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        self.updateBarButtons()
        self.pluginsObserver = NotificationCenter.default.addObserver(forName: AyuGramPluginManager.didChange, object: nil, queue: .main, using: { [weak self] _ in
            self?.tableView.reloadData()
        })
        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else {
                return
            }
            self.presentationData = data
            self.statusBar.statusBarStyle = data.theme.rootController.statusBarStyle.style
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: data), transition: .immediate)
            self.title = i18n("Ayu.Market.Title", self.locale)
            self.segment.setTitles([i18n("Ayu.Market.Catalog", self.locale), i18n("Ayu.Market.Mine", self.locale)])
            self.updateBarButtons()
            if self.isNodeLoaded {
                self.applyTheme()
                self.tableView.reloadData()
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDataDisposable?.dispose()
        if let pluginsObserver = self.pluginsObserver {
            NotificationCenter.default.removeObserver(pluginsObserver)
        }
        self.searchTimer?.invalidate()
    }

    private func updateBarButtons() {
        let color = self.presentationData.theme.rootController.navigationBar.accentTextColor
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(self.submitPressed))
        add.tintColor = color
        let sortActions = [("popular", "Ayu.Market.Sort.Popular"), ("new", "Ayu.Market.Sort.New"), ("updated", "Ayu.Market.Sort.Updated")].map { key, title in
            UIAction(title: i18n(title, self.locale), state: self.sort == key ? .on : .off, handler: { [weak self] _ in
                guard let self else {
                    return
                }
                self.sort = key
                self.updateBarButtons()
                self.reload()
            })
        }
        let web = UIAction(title: i18n("Ayu.Market.OpenSite", self.locale), image: UIImage(systemName: "safari"), handler: { [weak self] _ in
            guard let self else {
                return
            }
            ayuGramOpenLink(context: self.context, url: AyuGramMarketClient.site)
        })
        let more = UIBarButtonItem(title: nil, image: UIImage(systemName: "arrow.up.arrow.down"), primaryAction: nil, menu: UIMenu(children: [UIMenu(options: .displayInline, children: sortActions), web]))
        more.tintColor = color
        self.navigationItem.rightBarButtonItems = [add, more]
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.tableView.dataSource = self
        self.tableView.delegate = self
        self.tableView.register(AyuGramMarketCell.self, forCellReuseIdentifier: "plugin")
        self.tableView.register(UITableViewCell.self, forCellReuseIdentifier: "text")
        self.tableView.keyboardDismissMode = .onDrag
        self.refresh.addTarget(self, action: #selector(self.refreshPulled), for: .valueChanged)
        self.tableView.refreshControl = self.refresh
        self.segment.onSelect = { [weak self] _ in
            self?.segmentChanged()
        }
        self.searchBar.onTextChange = { [weak self] text in
            self?.scheduleSearch(text)
        }
        self.searchBar.onReturn = { [weak self] in
            self?.searchTimer?.invalidate()
            self?.query = self?.searchBar.textField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self?.reload()
        }
        self.searchContainer.addSubview(self.searchBar)
        self.emptyLabel.numberOfLines = 0
        self.emptyLabel.textAlignment = .center
        for view in [self.tableView, self.segment, self.emptyLabel, self.spinner] as [UIView] {
            self.displayNode.view.addSubview(view)
        }
        self.applyTheme()
        self.updateHeader()
        self.reload()
    }

    private func applyTheme() {
        let theme = self.presentationData.theme
        self.displayNode.backgroundColor = theme.list.blocksBackgroundColor
        self.tableView.backgroundColor = theme.list.blocksBackgroundColor
        self.tableView.separatorColor = theme.list.itemBlocksSeparatorColor
        self.emptyLabel.textColor = theme.list.itemSecondaryTextColor
        self.emptyLabel.font = Font.regular(max(14.0, self.presentationData.listsFontSize.baseDisplaySize - 1.0))
        self.spinner.color = theme.list.itemSecondaryTextColor
        self.segment.update(presentationData: self.presentationData)
        self.searchBar.update(presentationData: self.presentationData, placeholder: i18n("Ayu.Market.Search", self.locale))
    }

    private func updateHeader() {
        let width = max(1.0, self.tableView.bounds.width)
        if self.segment.selectedIndex == 0 {
            self.searchContainer.frame = CGRect(x: 0.0, y: 0.0, width: width, height: 52.0)
            self.searchBar.frame = CGRect(x: 16.0, y: 6.0, width: max(0.0, width - 32.0), height: 40.0)
            self.searchBar.update(presentationData: self.presentationData, placeholder: i18n("Ayu.Market.Search", self.locale))
            self.tableView.tableHeaderView = self.searchContainer
        } else {
            self.tableView.tableHeaderView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 8.0))
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.validLayout = layout
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        let side = layout.safeInsets.left
        self.segment.frame = CGRect(x: side + 16.0, y: top + 8.0, width: max(0.0, layout.size.width - side * 2.0 - 32.0), height: 38.0)
        self.segment.update(presentationData: self.presentationData)
        let tableTop = self.segment.frame.maxY + 8.0
        self.tableView.frame = CGRect(x: 0.0, y: tableTop, width: layout.size.width, height: max(0.0, layout.size.height - tableTop))
        self.tableView.contentInset.bottom = layout.intrinsicInsets.bottom
        self.updateHeader()
        self.emptyLabel.frame = CGRect(x: side + 32.0, y: tableTop + 120.0, width: max(0.0, layout.size.width - side * 2.0 - 64.0), height: 80.0)
        self.spinner.center = CGPoint(x: layout.size.width / 2.0, y: tableTop + 100.0)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if self.isNodeLoaded {
            self.tableView.reloadData()
        }
    }

    @objc private func refreshPulled() {
        self.reload()
    }

    private func segmentChanged() {
        self.segment.update(presentationData: self.presentationData)
        self.updateHeader()
        self.searchBar.textField.resignFirstResponder()
        self.tableView.reloadData()
        self.updateEmpty()
        if self.segment.selectedIndex == 1 && !self.mineLoaded {
            self.reload()
        }
    }

    @objc private func submitPressed() {
        self.push(ayuGramMarketSubmitController(context: self.context, completed: { [weak self] in
            self?.mineLoaded = false
            self?.segment.setSelectedIndex(1, animated: true)
            self?.segmentChanged()
        }))
    }

    private func scheduleSearch(_ text: String) {
        self.searchTimer?.invalidate()
        self.searchTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false, block: { [weak self] _ in
            guard let self else {
                return
            }
            self.query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.reload()
        })
    }

    private func reload() {
        self.loading = true
        if !self.refresh.isRefreshing && (self.segment.selectedIndex == 0 ? self.plugins.isEmpty : !self.mineLoaded) {
            self.spinner.startAnimating()
        }
        self.updateEmpty()
        if self.segment.selectedIndex == 0 {
            AyuGramMarketClient.shared.list(query: self.query, sort: self.sort, completion: { [weak self] items in
                guard let self else {
                    return
                }
                self.loading = false
                self.spinner.stopAnimating()
                self.refresh.endRefreshing()
                if let items {
                    self.plugins = items
                    self.emptyLabel.tag = 0
                } else {
                    self.emptyLabel.tag = 1
                }
                self.tableView.reloadData()
                self.updateEmpty()
            })
        } else {
            AyuGramMarketClient.shared.mine(accountId: ayuMarketAccountId(self.context), locale: self.locale, completion: { [weak self] status, verified, plugins, submissions in
                guard let self else {
                    return
                }
                self.loading = false
                self.spinner.stopAnimating()
                self.refresh.endRefreshing()
                if status == 200 {
                    self.mineLoaded = true
                    self.mineVerified = verified
                    self.minePlugins = plugins
                    self.mineSubmissions = submissions
                    self.emptyLabel.tag = 0
                } else {
                    self.emptyLabel.tag = 1
                }
                self.tableView.reloadData()
                self.updateEmpty()
            })
        }
    }

    private func updateEmpty() {
        let isCatalog = self.segment.selectedIndex == 0
        let empty = isCatalog ? self.plugins.isEmpty : (self.mineLoaded && self.minePlugins.isEmpty && self.mineSubmissions.isEmpty && self.mineVerified)
        if self.loading {
            self.emptyLabel.isHidden = true
        } else if self.emptyLabel.tag == 1 && (isCatalog ? self.plugins.isEmpty : !self.mineLoaded) {
            self.emptyLabel.text = i18n("Ayu.Market.Error.Network", self.locale)
            self.emptyLabel.isHidden = false
        } else {
            self.emptyLabel.text = isCatalog ? (self.query.isEmpty ? i18n("Ayu.Market.Empty", self.locale) : i18n("Ayu.Market.NothingFound", self.locale)) : i18n("Ayu.Market.MineEmpty", self.locale)
            self.emptyLabel.isHidden = !empty
        }
    }

    private enum MineRow {
        case verify
        case plugin(AyuGramMarketPlugin)
        case submission(AyuGramMarketSubmission)
    }

    private func mineSections() -> [(String, [MineRow])] {
        var sections: [(String, [MineRow])] = []
        if !self.mineVerified && self.mineLoaded {
            sections.append(("", [.verify]))
        }
        if !self.minePlugins.isEmpty {
            sections.append((i18n("Ayu.Market.MyPlugins", self.locale), self.minePlugins.map { .plugin($0) }))
        }
        if !self.mineSubmissions.isEmpty {
            sections.append((i18n("Ayu.Market.MySubmissions", self.locale), self.mineSubmissions.map { .submission($0) }))
        }
        return sections
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return self.segment.selectedIndex == 0 ? 1 : self.mineSections().count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.segment.selectedIndex == 0 ? self.plugins.count : self.mineSections()[section].1.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if self.segment.selectedIndex == 0 {
            return nil
        }
        let title = self.mineSections()[section].0
        return title.isEmpty ? nil : title
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if self.segment.selectedIndex == 1 {
            if case .plugin = self.mineSections()[indexPath.section].1[indexPath.row] {
                return 96.0
            }
            return UITableView.automaticDimension
        }
        return 96.0
    }

    private func configure(_ cell: AyuGramMarketCell, plugin: AyuGramMarketPlugin, mine: Bool) {
        let theme = self.presentationData.theme
        let baseFont = self.presentationData.listsFontSize.baseDisplaySize
        cell.backgroundColor = theme.list.itemBlocksBackgroundColor
        let selected = UIView()
        selected.backgroundColor = theme.list.itemHighlightedBackgroundColor
        cell.selectedBackgroundView = selected
        cell.title.font = Font.semibold(baseFont)
        cell.subtitle.font = Font.regular(max(12.0, baseFont - 3.0))
        cell.meta.font = Font.regular(max(11.0, baseFont - 5.0))
        cell.state.font = Font.semibold(max(12.0, baseFont - 4.0))
        cell.title.textColor = theme.list.itemPrimaryTextColor
        cell.subtitle.textColor = theme.list.itemSecondaryTextColor
        cell.meta.textColor = theme.list.itemSecondaryTextColor

        let translated = AyuGramPluginTranslator.enabled ? AyuGramPluginTranslator.shared.cachedPlugin(slug: plugin.slug, version: plugin.version, locale: self.locale) : nil
        cell.title.text = translated?.name ?? plugin.name
        cell.subtitle.text = translated?.description ?? plugin.description
        if AyuGramPluginTranslator.enabled && translated == nil {
            let slug = plugin.slug
            let locale = self.locale
            AyuGramPluginTranslator.shared.translatePlugin(plugin, locale: locale, includeDetails: false, completion: { [weak self, weak cell] result in
                guard let self, let cell, result != nil else {
                    return
                }
                if let idx = self.tableView.indexPath(for: cell), self.segment.selectedIndex == 0, idx.row < self.plugins.count, self.plugins[idx.row].slug == slug {
                    cell.title.text = result?.name ?? plugin.name
                    cell.subtitle.text = result?.description ?? plugin.description
                    cell.setNeedsLayout()
                }
            })
        }

        let verdict = plugin.scan?.verdict ?? "warn"
        cell.dot.backgroundColor = ayuMarketVerdictColor(verdict)
        var parts = [plugin.authorTitle, "v" + plugin.version]
        if plugin.downloads > 0 {
            parts.append(i18n("Ayu.Market.Downloads", self.locale, "\(plugin.downloads)"))
        }
        cell.meta.text = parts.joined(separator: " · ")
        if mine && plugin.pending {
            cell.state.text = i18n("Ayu.Market.Status.UpdatePending", self.locale)
            cell.state.textColor = ayuMarketVerdictColor("warn")
        } else if AyuGramMarketInstalls.hasUpdate(plugin) {
            cell.state.text = i18n("Ayu.Plugins.Update", self.locale)
            cell.state.textColor = theme.list.itemAccentColor
        } else if AyuGramMarketInstalls.installed(slug: plugin.slug) != nil {
            cell.state.text = i18n("Ayu.Market.Installed", self.locale)
            cell.state.textColor = theme.list.itemSecondaryTextColor
        } else {
            cell.state.text = ""
        }
        cell.mediaURL = plugin.media.first?.url
        if let media = plugin.media.first {
            cell.showLoading(theme: theme)
            AyuGramMarketImages.shared.load(media, completion: { [weak cell] image in
                guard let cell, cell.mediaURL == media.url else {
                    return
                }
                cell.applyImage(image, theme: theme)
            })
        } else {
            cell.applyImage(nil, theme: theme)
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if self.segment.selectedIndex == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "plugin", for: indexPath) as! AyuGramMarketCell
            self.configure(cell, plugin: self.plugins[indexPath.row], mine: false)
            return cell
        }
        let row = self.mineSections()[indexPath.section].1[indexPath.row]
        switch row {
        case let .plugin(plugin):
            let cell = tableView.dequeueReusableCell(withIdentifier: "plugin", for: indexPath) as! AyuGramMarketCell
            self.configure(cell, plugin: plugin, mine: true)
            return cell
        case .verify:
            let cell = tableView.dequeueReusableCell(withIdentifier: "text", for: indexPath)
            let theme = self.presentationData.theme
            cell.backgroundColor = theme.list.itemBlocksBackgroundColor
            cell.textLabel?.font = Font.regular(max(14.0, self.presentationData.listsFontSize.baseDisplaySize - 1.0))
            cell.textLabel?.textColor = theme.list.itemAccentColor
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.text = i18n("Ayu.Market.VerifyNeeded", self.locale)
            return cell
        case let .submission(sub):
            let cell = tableView.dequeueReusableCell(withIdentifier: "text", for: indexPath)
            let theme = self.presentationData.theme
            cell.backgroundColor = theme.list.itemBlocksBackgroundColor
            cell.textLabel?.font = Font.regular(max(14.0, self.presentationData.listsFontSize.baseDisplaySize - 1.0))
            cell.textLabel?.textColor = theme.list.itemPrimaryTextColor
            cell.textLabel?.numberOfLines = 0
            let statusText: String
            switch sub.status {
            case "approved":
                statusText = "✅ " + i18n("Ayu.Market.Sub.Approved", self.locale)
            case "rejected":
                statusText = "❌ " + i18n("Ayu.Market.Sub.Rejected", self.locale)
            case "superseded":
                statusText = "♻️ " + i18n("Ayu.Market.Sub.Superseded", self.locale)
            default:
                statusText = "⏳ " + i18n("Ayu.Market.Sub.Pending", self.locale)
            }
            var lines = [sub.name + " v" + sub.version, statusText]
            if sub.status == "rejected" && !sub.reason.isEmpty {
                lines.append(sub.reason)
            }
            cell.textLabel?.text = lines.joined(separator: "\n")
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if self.segment.selectedIndex == 0 {
            let plugin = self.plugins[indexPath.row]
            self.push(AyuGramMarketDetailController(context: self.context, slug: plugin.slug, preview: plugin))
            return
        }
        let row = self.mineSections()[indexPath.section].1[indexPath.row]
        switch row {
        case let .plugin(plugin):
            self.push(AyuGramMarketDetailController(context: self.context, slug: plugin.slug, preview: plugin))
        case .verify:
            self.push(ayuGramProfileExtrasController(context: self.context))
        case .submission:
            break
        }
    }
}

private final class AyuGramMarketGalleryItemView: UIView {
    let shimmer = AyuGramShimmerView()
    let imageView = UIImageView()
    let playView = UIImageView()
    var media: AyuGramMarketMedia?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.layer.cornerRadius = 14.0
        self.layer.cornerCurve = .continuous
        self.imageView.contentMode = .scaleAspectFit
        self.imageView.clipsToBounds = true
        self.playView.image = UIImage(systemName: "play.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 48.0))
        self.playView.tintColor = .white
        self.playView.isHidden = true
        self.addSubview(self.shimmer)
        self.addSubview(self.imageView)
        self.addSubview(self.playView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.shimmer.frame = self.bounds
        self.imageView.frame = self.bounds
        self.playView.frame = CGRect(x: floor((self.bounds.width - 56.0) / 2.0), y: floor((self.bounds.height - 56.0) / 2.0), width: 56.0, height: 56.0)
    }
}

private final class AyuGramMarketDetailController: ViewController, UIScrollViewDelegate {
    private let context: AccountContext
    private let slug: String
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?
    private var plugin: AyuGramMarketPlugin?
    private var translated: AyuGramTranslatedPlugin?
    private var showOriginal = false
    private var descriptionExpanded = false
    private var isDownloading = false
    private var downloadProgress: CGFloat = 0.0

    private let scrollView = UIScrollView()
    private let gallery = UIScrollView()
    private let pageControl = UIPageControl()
    private var galleryViews: [AyuGramMarketGalleryItemView] = []
    private var galleryOrigins: [CGFloat] = []

    private let iconContainer = UIView()
    private let iconImageView = UIImageView()
    private let titleLabel = UILabel()
    private let versionLabel = UILabel()
    private let authorButton = UIButton(type: .system)

    private let chipsScroll = UIScrollView()
    private var chipViews: [UIView] = []

    private let installGlass = GlassBackgroundView()
    private let installProgressFill = UIView()
    private let installButton = UIButton(type: .system)
    private let installSpinner = UIActivityIndicatorView(style: .medium)
    private let shareGlass = GlassBackgroundView()
    private let shareButton = UIButton(type: .system)

    private let descriptionLabel = UILabel()
    private let moreButton = UIButton(type: .system)
    private let translationToggle = UIButton(type: .system)

    private var sectionCards: [UIView] = []
    private let removeButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private var validLayout: ContainerViewLayout?
    private var observer: NSObjectProtocol?

    private var locale: String {
        return self.presentationData.strings.baseLanguageCode
    }

    init(context: AccountContext, slug: String, preview: AyuGramMarketPlugin?) {
        self.context = context
        self.slug = slug
        self.plugin = preview
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationData = presentationData
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: presentationData))
        self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
        self.title = preview?.name ?? i18n("Ayu.Market.Title", presentationData.strings.baseLanguageCode)
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        self.observer = NotificationCenter.default.addObserver(forName: AyuGramPluginManager.didChange, object: nil, queue: .main, using: { [weak self] _ in
            self?.apply()
        })
        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else {
                return
            }
            self.presentationData = data
            self.statusBar.statusBarStyle = data.theme.rootController.statusBarStyle.style
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: data), transition: .immediate)
            if self.isNodeLoaded {
                self.apply()
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDataDisposable?.dispose()
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.scrollView.alwaysBounceVertical = true
        self.gallery.showsHorizontalScrollIndicator = false
        self.gallery.decelerationRate = .fast
        self.gallery.delegate = self
        self.pageControl.hidesForSinglePage = true
        self.pageControl.addTarget(self, action: #selector(self.pageControlChanged), for: .valueChanged)

        self.iconContainer.layer.cornerRadius = 14.0
        self.iconContainer.layer.cornerCurve = .continuous
        self.iconContainer.clipsToBounds = true
        self.iconImageView.contentMode = .scaleAspectFill
        self.iconContainer.addSubview(self.iconImageView)

        self.titleLabel.numberOfLines = 2
        self.authorButton.contentHorizontalAlignment = .leading
        self.authorButton.addTarget(self, action: #selector(self.authorPressed), for: .touchUpInside)

        self.chipsScroll.showsHorizontalScrollIndicator = false

        self.installProgressFill.isUserInteractionEnabled = false
        self.installGlass.contentView.addSubview(self.installProgressFill)
        self.installButton.addTarget(self, action: #selector(self.installPressed), for: .touchUpInside)
        self.installGlass.contentView.addSubview(self.installButton)
        self.installSpinner.hidesWhenStopped = true
        self.installGlass.contentView.addSubview(self.installSpinner)

        self.shareButton.setImage(UIImage(systemName: "square.and.arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18.0, weight: .medium)), for: .normal)
        self.shareButton.addTarget(self, action: #selector(self.sharePressed), for: .touchUpInside)
        self.shareGlass.contentView.addSubview(self.shareButton)

        self.descriptionLabel.numberOfLines = 4
        self.moreButton.contentHorizontalAlignment = .leading
        self.moreButton.addTarget(self, action: #selector(self.morePressed), for: .touchUpInside)
        self.translationToggle.contentHorizontalAlignment = .leading
        self.translationToggle.addTarget(self, action: #selector(self.translationTogglePressed), for: .touchUpInside)

        self.removeButton.addTarget(self, action: #selector(self.removePressed), for: .touchUpInside)

        self.displayNode.view.addSubview(self.scrollView)
        for view in [self.gallery, self.pageControl, self.iconContainer, self.titleLabel, self.versionLabel, self.authorButton, self.chipsScroll, self.installGlass, self.shareGlass, self.descriptionLabel, self.moreButton, self.translationToggle, self.removeButton] as [UIView] {
            self.scrollView.addSubview(view)
        }
        self.displayNode.view.addSubview(self.spinner)
        self.apply()
        if self.plugin == nil {
            self.spinner.startAnimating()
        }
        AyuGramMarketClient.shared.detail(slug: self.slug, completion: { [weak self] plugin in
            guard let self else {
                return
            }
            self.spinner.stopAnimating()
            if let plugin {
                self.plugin = plugin
                self.title = plugin.name
                self.apply()
                self.requestTranslation(for: plugin)
            }
        })
        if let preview = self.plugin {
            self.requestTranslation(for: preview)
        }
    }

    private func requestTranslation(for plugin: AyuGramMarketPlugin) {
        guard AyuGramPluginTranslator.enabled else {
            return
        }
        AyuGramPluginTranslator.shared.translatePlugin(plugin, locale: self.locale, includeDetails: true, completion: { [weak self] result in
            guard let self, let result else {
                return
            }
            self.translated = result
            self.apply()
        })
    }

    private func effectiveName(_ plugin: AyuGramMarketPlugin) -> String {
        if !self.showOriginal, AyuGramPluginTranslator.enabled, let translated = self.translated, !translated.name.isEmpty {
            return translated.name
        }
        return plugin.name
    }

    private func effectiveDescription(_ plugin: AyuGramMarketPlugin) -> String {
        if !self.showOriginal, AyuGramPluginTranslator.enabled, let translated = self.translated, !translated.description.isEmpty {
            return translated.description
        }
        return plugin.description
    }

    private func effectiveAbout(_ plugin: AyuGramMarketPlugin) -> String {
        if !self.showOriginal, AyuGramPluginTranslator.enabled, let translated = self.translated, !translated.about.isEmpty {
            return translated.about
        }
        return plugin.about
    }

    private func effectiveChangelog(_ plugin: AyuGramMarketPlugin) -> String {
        if !self.showOriginal, AyuGramPluginTranslator.enabled, let translated = self.translated, !translated.changelog.isEmpty {
            return translated.changelog
        }
        return plugin.changelog
    }

    private func makeChip(dotColor: UIColor?, text: String, theme: PresentationTheme, fontSize: CGFloat) -> UIView {
        let pill = UIView()
        pill.backgroundColor = theme.list.itemBlocksBackgroundColor
        pill.layer.cornerRadius = 14.0
        pill.layer.cornerCurve = .continuous
        var x: CGFloat = 10.0
        if let dotColor {
            let dot = UIView(frame: CGRect(x: x, y: 10.0, width: 8.0, height: 8.0))
            dot.backgroundColor = dotColor
            dot.layer.cornerRadius = 4.0
            pill.addSubview(dot)
            x += 14.0
        }
        let label = UILabel()
        label.font = Font.medium(max(12.0, fontSize - 4.0))
        label.textColor = theme.list.itemPrimaryTextColor
        label.text = text
        let textWidth = ceil(label.intrinsicContentSize.width)
        label.frame = CGRect(x: x, y: 0.0, width: textWidth, height: 28.0)
        pill.addSubview(label)
        pill.frame = CGRect(x: 0.0, y: 0.0, width: x + textWidth + 10.0, height: 28.0)
        return pill
    }

    private func makeGlassCard(title: String, content: UIView, theme: PresentationTheme, baseFont: CGFloat, width: CGFloat) -> UIView {
        let container = UIView()
        let header = UILabel()
        header.font = Font.semibold(max(12.0, baseFont - 4.0))
        header.textColor = theme.list.sectionHeaderTextColor
        header.text = title.uppercased()
        header.frame = CGRect(x: 12.0, y: 0.0, width: max(0.0, width - 24.0), height: 20.0)
        container.addSubview(header)

        let card = UIView()
        card.backgroundColor = theme.list.itemBlocksBackgroundColor
        card.layer.cornerRadius = 16.0
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        content.frame = CGRect(x: 14.0, y: 12.0, width: max(0.0, width - 28.0), height: content.bounds.height)
        card.addSubview(content)
        card.frame = CGRect(x: 0.0, y: 24.0, width: width, height: content.bounds.height + 24.0)
        container.addSubview(card)
        container.frame = CGRect(x: 0.0, y: 0.0, width: width, height: card.frame.maxY)
        return container
    }

    private func makeIconRowList(rows: [(symbol: String, color: UIColor, text: String)], theme: PresentationTheme, baseFont: CGFloat, width: CGFloat) -> UIView {
        let list = UIView()
        let innerWidth = max(0.0, width - 28.0)
        var y: CGFloat = 0.0
        for (index, row) in rows.enumerated() {
            let icon = UIImageView(image: ayuGramRowIcon(row.symbol, color: row.color))
            icon.frame = CGRect(x: 0.0, y: y + 2.0, width: 28.0, height: 28.0)
            list.addSubview(icon)

            let label = UILabel()
            label.font = Font.regular(max(14.0, baseFont - 2.0))
            label.textColor = theme.list.itemPrimaryTextColor
            label.numberOfLines = 0
            label.text = row.text
            let labelWidth = max(0.0, innerWidth - 38.0)
            let labelHeight = max(28.0, ceil(label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height))
            label.frame = CGRect(x: 38.0, y: y + 2.0, width: labelWidth, height: labelHeight)
            list.addSubview(label)
            y += labelHeight + 10.0
            if index < rows.count - 1 {
                let sep = UIView(frame: CGRect(x: 38.0, y: y - 5.0, width: labelWidth, height: 1.0 / UIScreen.main.scale))
                sep.backgroundColor = theme.list.itemBlocksSeparatorColor
                list.addSubview(sep)
            }
        }
        list.frame = CGRect(x: 0.0, y: 0.0, width: innerWidth, height: max(0.0, y - 6.0))
        return list
    }

    private func apply() {
        guard self.isNodeLoaded, let plugin = self.plugin else {
            return
        }
        let theme = self.presentationData.theme
        let baseFont = self.presentationData.listsFontSize.baseDisplaySize
        self.displayNode.backgroundColor = theme.list.blocksBackgroundColor
        self.spinner.color = theme.list.itemSecondaryTextColor
        self.pageControl.currentPageIndicatorTintColor = theme.list.itemAccentColor
        self.pageControl.pageIndicatorTintColor = theme.list.itemSecondaryTextColor.withAlphaComponent(0.35)

        let displayName = self.effectiveName(plugin)
        self.title = displayName
        self.titleLabel.font = Font.bold(baseFont + 5.0)
        self.titleLabel.textColor = theme.list.itemPrimaryTextColor
        self.titleLabel.text = displayName

        self.versionLabel.font = Font.medium(max(12.0, baseFont - 4.0))
        self.versionLabel.textColor = theme.list.itemSecondaryTextColor
        self.versionLabel.text = "v" + plugin.version

        self.authorButton.titleLabel?.font = Font.medium(max(13.0, baseFont - 2.0))
        self.authorButton.tintColor = theme.list.itemAccentColor
        self.authorButton.setTitle(plugin.authorTitle + (plugin.authorUsername.isEmpty || plugin.authorName.isEmpty ? "" : " · @" + plugin.authorUsername), for: .normal)

        self.iconContainer.backgroundColor = theme.list.itemBlocksBackgroundColor
        if let firstMedia = plugin.media.first {
            AyuGramMarketImages.shared.load(firstMedia, completion: { [weak self] image in
                guard let self else {
                    return
                }
                if let image {
                    self.iconImageView.contentMode = .scaleAspectFill
                    self.iconImageView.image = image
                } else {
                    self.iconImageView.contentMode = .center
                    self.iconImageView.image = UIImage(systemName: "puzzlepiece.extension.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24.0, weight: .medium))
                    self.iconImageView.tintColor = theme.list.itemAccentColor
                }
            })
        } else {
            self.iconImageView.contentMode = .center
            self.iconImageView.image = UIImage(systemName: "puzzlepiece.extension.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24.0, weight: .medium))
            self.iconImageView.tintColor = theme.list.itemAccentColor
        }

        for chip in self.chipViews {
            chip.removeFromSuperview()
        }
        self.chipViews = []
        var chipSpecs: [(UIColor?, String)] = []
        chipSpecs.append((nil, i18n("Ayu.Market.Downloads", self.locale, "\(plugin.downloads)")))
        if plugin.fileSize > 0 {
            chipSpecs.append((nil, ByteCountFormatter.string(fromByteCount: Int64(plugin.fileSize), countStyle: .file)))
        }
        if plugin.updatedAt > 0.0 {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            chipSpecs.append((nil, formatter.string(from: Date(timeIntervalSince1970: plugin.updatedAt))))
        }
        if let scan = plugin.scan {
            chipSpecs.append((ayuMarketVerdictColor(scan.verdict), ayuMarketVerdictText(scan.verdict, locale: self.locale)))
        }
        for spec in chipSpecs {
            let chip = self.makeChip(dotColor: spec.0, text: spec.1, theme: theme, fontSize: baseFont)
            self.chipsScroll.addSubview(chip)
            self.chipViews.append(chip)
        }

        self.installButton.titleLabel?.font = Font.semibold(baseFont)
        self.installProgressFill.backgroundColor = theme.list.itemAccentColor.withAlphaComponent(0.35)
        self.installSpinner.color = theme.list.itemCheckColors.foregroundColor
        self.shareButton.tintColor = theme.list.itemAccentColor

        let installed = AyuGramMarketInstalls.installed(slug: plugin.slug)
        if self.isDownloading {
            let percent = Int((self.downloadProgress * 100.0).rounded())
            self.installButton.setTitle(percent > 0 ? "\(percent)%" : "", for: .normal)
            self.installButton.setTitleColor(theme.list.itemPrimaryTextColor, for: .normal)
            self.installButton.isEnabled = false
            self.installProgressFill.isHidden = false
            if percent == 0 {
                self.installSpinner.startAnimating()
            } else {
                self.installSpinner.stopAnimating()
            }
        } else {
            self.installSpinner.stopAnimating()
            self.installProgressFill.isHidden = true
            self.installButton.isEnabled = true
            if AyuGramMarketInstalls.hasUpdate(plugin) {
                self.installButton.setTitle(i18n("Ayu.Market.Update", self.locale, plugin.version), for: .normal)
                self.installButton.setTitleColor(theme.list.itemAccentColor, for: .normal)
            } else if installed != nil {
                self.installButton.setTitle(i18n("Ayu.Market.OpenSettings", self.locale), for: .normal)
                self.installButton.setTitleColor(theme.list.itemPrimaryTextColor, for: .normal)
            } else {
                self.installButton.setTitle(i18n("Ayu.Market.Install", self.locale), for: .normal)
                self.installButton.setTitleColor(theme.list.itemAccentColor, for: .normal)
            }
        }

        self.descriptionLabel.font = Font.regular(max(14.0, baseFont - 1.0))
        self.descriptionLabel.textColor = theme.list.itemPrimaryTextColor
        self.descriptionLabel.text = self.effectiveDescription(plugin)
        self.descriptionLabel.numberOfLines = self.descriptionExpanded ? 0 : 4

        self.moreButton.titleLabel?.font = Font.medium(max(13.0, baseFont - 3.0))
        self.moreButton.tintColor = theme.list.itemAccentColor
        self.moreButton.setTitle(i18n(self.descriptionExpanded ? "Ayu.Market.Less" : "Ayu.Market.More", self.locale), for: .normal)

        let hasTranslation = AyuGramPluginTranslator.enabled && self.translated != nil
        self.translationToggle.isHidden = !hasTranslation
        self.translationToggle.titleLabel?.font = Font.medium(max(12.0, baseFont - 4.0))
        self.translationToggle.tintColor = theme.list.itemSecondaryTextColor
        self.translationToggle.setTitle(i18n(self.showOriginal ? "Ayu.Market.ShowTranslation" : "Ayu.Market.TranslatedShowOriginal", self.locale), for: .normal)

        self.removeButton.setTitle(i18n("Ayu.Market.RemoveMine", self.locale), for: .normal)
        self.removeButton.titleLabel?.font = Font.medium(max(14.0, baseFont - 1.0))
        self.removeButton.tintColor = theme.list.itemDestructiveColor
        self.removeButton.isHidden = plugin.authorId != ayuMarketAccountId(self.context)

        if self.galleryViews.count != plugin.media.count {
            for view in self.galleryViews {
                view.removeFromSuperview()
            }
            self.galleryViews = plugin.media.enumerated().map { index, media in
                let item = AyuGramMarketGalleryItemView()
                item.media = media
                item.backgroundColor = theme.list.itemBlocksBackgroundColor
                item.shimmer.update(theme: theme)
                item.playView.isHidden = !media.isVideo
                item.tag = index
                item.isUserInteractionEnabled = true
                item.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.mediaTapped(_:))))
                AyuGramMarketImages.shared.load(media, completion: { [weak self, weak item] image in
                    guard let item else {
                        return
                    }
                    item.shimmer.isHidden = true
                    item.shimmer.stop()
                    item.imageView.image = image
                    self?.relayout()
                })
                self.gallery.addSubview(item)
                return item
            }
            self.pageControl.numberOfPages = plugin.media.count
            self.pageControl.currentPage = 0
        }

        self.rebuildSectionCards(plugin: plugin, theme: theme, baseFont: baseFont)
        self.relayout()
    }

    private func rebuildSectionCards(plugin: AyuGramMarketPlugin, theme: PresentationTheme, baseFont: CGFloat) {
        for card in self.sectionCards {
            card.removeFromSuperview()
        }
        self.sectionCards = []
        let layoutWidth = self.validLayout.map { $0.size.width - ($0.safeInsets.left + 16.0) * 2.0 } ?? 340.0
        let width = max(200.0, layoutWidth)

        if let scan = plugin.scan {
            var rows: [(symbol: String, color: UIColor, text: String)] = [
                (scan.verdict == "clean" ? "checkmark.shield.fill" : (scan.verdict == "danger" ? "xmark.shield.fill" : "exclamationmark.shield.fill"), ayuMarketVerdictColor(scan.verdict), ayuMarketVerdictText(scan.verdict, locale: self.locale))
            ]
            for finding in scan.findings {
                rows.append((finding.level == "danger" ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill", finding.level == "danger" ? AyuGramRowColor.red : AyuGramRowColor.orange, finding.text))
            }
            if !scan.ai.isEmpty {
                rows.append(("sparkles", AyuGramRowColor.purple, scan.ai))
            }
            let list = self.makeIconRowList(rows: rows, theme: theme, baseFont: baseFont, width: width)
            self.sectionCards.append(self.makeGlassCard(title: i18n("Ayu.Market.Check", self.locale), content: list, theme: theme, baseFont: baseFont, width: width))
        }

        let aboutText = self.effectiveAbout(plugin)
        if !aboutText.isEmpty {
            let label = UILabel()
            label.font = Font.regular(max(14.0, baseFont - 2.0))
            label.textColor = theme.list.itemPrimaryTextColor
            label.numberOfLines = 0
            label.text = aboutText
            let innerW = max(0.0, width - 28.0)
            label.frame = CGRect(x: 0.0, y: 0.0, width: innerW, height: ceil(label.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height))
            self.sectionCards.append(self.makeGlassCard(title: i18n("Ayu.Market.About", self.locale), content: label, theme: theme, baseFont: baseFont, width: width))
        }

        let changelogText = self.effectiveChangelog(plugin)
        if !changelogText.isEmpty {
            let label = UILabel()
            label.font = Font.regular(max(14.0, baseFont - 2.0))
            label.textColor = theme.list.itemPrimaryTextColor
            label.numberOfLines = 0
            label.text = changelogText
            let innerW = max(0.0, width - 28.0)
            label.frame = CGRect(x: 0.0, y: 0.0, width: innerW, height: ceil(label.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height))
            self.sectionCards.append(self.makeGlassCard(title: i18n("Ayu.Market.Changes", self.locale) + " · v" + plugin.version, content: label, theme: theme, baseFont: baseFont, width: width))
        }

        let permRows: [(symbol: String, color: UIColor, text: String)]
        if plugin.permissions.isEmpty {
            permRows = [("checkmark.circle.fill", AyuGramRowColor.green, i18n("Ayu.Plugins.NoPermissions", self.locale))]
        } else {
            permRows = plugin.permissions.map { perm in
                (ayuGramPluginPermissionSymbol(perm), AyuGramRowColor.blue, ayuGramPluginPermissionTitle(perm, locale: self.locale))
            }
        }
        let permList = self.makeIconRowList(rows: permRows, theme: theme, baseFont: baseFont, width: width)
        self.sectionCards.append(self.makeGlassCard(title: i18n("Ayu.Plugins.Requests", self.locale), content: permList, theme: theme, baseFont: baseFont, width: width))

        if !plugin.domains.isEmpty || !plugin.sha256.isEmpty {
            let label = UILabel()
            label.font = Font.regular(max(12.0, baseFont - 4.0))
            label.textColor = theme.list.itemSecondaryTextColor
            label.numberOfLines = 0
            var lines: [String] = []
            if !plugin.domains.isEmpty {
                lines.append(plugin.domains.joined(separator: ", "))
            }
            if !plugin.sha256.isEmpty {
                lines.append("sha256: " + plugin.sha256)
            }
            label.text = lines.joined(separator: "\n")
            let innerW = max(0.0, width - 28.0)
            label.frame = CGRect(x: 0.0, y: 0.0, width: innerW, height: ceil(label.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height))
            self.sectionCards.append(self.makeGlassCard(title: i18n("Ayu.Plugins.Domains", self.locale), content: label, theme: theme, baseFont: baseFont, width: width))
        }

        for card in self.sectionCards {
            self.scrollView.addSubview(card)
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let widthChanged = self.validLayout?.size.width != layout.size.width
        self.validLayout = layout
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.scrollView.frame = CGRect(x: 0.0, y: top, width: layout.size.width, height: max(0.0, layout.size.height - top))
        self.spinner.center = CGPoint(x: layout.size.width / 2.0, y: top + 120.0)
        if widthChanged, let plugin = self.plugin {
            self.rebuildSectionCards(plugin: plugin, theme: self.presentationData.theme, baseFont: self.presentationData.listsFontSize.baseDisplaySize)
        }
        self.relayout()
    }

    private func relayout() {
        guard let layout = self.validLayout else {
            return
        }
        let theme = self.presentationData.theme
        let side = layout.safeInsets.left + 16.0
        let width = max(0.0, layout.size.width - side * 2.0)
        var y: CGFloat = 14.0

        let maxMediaHeight: CGFloat = min(380.0, max(220.0, layout.size.height * 0.42))
        self.galleryOrigins = []
        if !self.galleryViews.isEmpty {
            var itemSizes: [CGSize] = []
            var stripHeight: CGFloat = 0.0
            for item in self.galleryViews {
                let image = item.imageView.image
                let ratio = image.map { $0.size.width / max(1.0, $0.size.height) } ?? 1.6
                let itemSize: CGSize
                if ratio >= 1.0 {
                    let h = min(maxMediaHeight, max(140.0, width / ratio))
                    itemSize = CGSize(width: width, height: h)
                } else {
                    let w = min(width, max(140.0, maxMediaHeight * ratio))
                    itemSize = CGSize(width: w, height: maxMediaHeight)
                }
                itemSizes.append(itemSize)
                stripHeight = max(stripHeight, itemSize.height)
            }
            stripHeight = min(maxMediaHeight, max(160.0, stripHeight))
            let singleHorizontal = self.galleryViews.count == 1 && (self.galleryViews.first?.imageView.image.map { $0.size.width >= $0.size.height } ?? true)
            self.gallery.isPagingEnabled = singleHorizontal
            self.gallery.frame = CGRect(x: 0.0, y: y, width: layout.size.width, height: stripHeight)
            var x = side
            for (index, item) in self.galleryViews.enumerated() {
                let sz = itemSizes[index]
                let itemY = floor((stripHeight - sz.height) / 2.0)
                item.frame = CGRect(x: x, y: itemY, width: sz.width, height: sz.height)
                self.galleryOrigins.append(max(0.0, x - side))
                x += sz.width + 12.0
            }
            self.gallery.contentSize = CGSize(width: max(layout.size.width, x - 12.0 + side), height: stripHeight)
            y += stripHeight + 8.0
            if self.galleryViews.count > 1 {
                self.pageControl.isHidden = false
                self.pageControl.frame = CGRect(x: side, y: y, width: width, height: 22.0)
                y += 28.0
            } else {
                self.pageControl.isHidden = true
                y += 8.0
            }
        } else {
            self.gallery.frame = .zero
            self.pageControl.isHidden = true
        }

        let iconSide: CGFloat = 58.0
        self.iconContainer.frame = CGRect(x: side, y: y, width: iconSide, height: iconSide)
        self.iconImageView.frame = self.iconContainer.bounds
        let headerLeft = self.iconContainer.frame.maxX + 12.0
        let headerWidth = max(0.0, width - iconSide - 12.0)
        let titleHeight = ceil(self.titleLabel.sizeThatFits(CGSize(width: headerWidth, height: 60.0)).height)
        self.titleLabel.frame = CGRect(x: headerLeft, y: y, width: headerWidth, height: titleHeight)
        self.authorButton.frame = CGRect(x: headerLeft, y: self.titleLabel.frame.maxY + 2.0, width: headerWidth, height: 22.0)
        self.versionLabel.frame = CGRect(x: headerLeft, y: self.authorButton.frame.maxY + 1.0, width: headerWidth, height: 18.0)
        y = max(self.iconContainer.frame.maxY, self.versionLabel.frame.maxY) + 14.0

        if !self.chipViews.isEmpty {
            self.chipsScroll.frame = CGRect(x: 0.0, y: y, width: layout.size.width, height: 30.0)
            var chipX = side
            for chip in self.chipViews {
                chip.frame = CGRect(x: chipX, y: 1.0, width: chip.bounds.width, height: 28.0)
                chipX += chip.bounds.width + 8.0
            }
            self.chipsScroll.contentSize = CGSize(width: chipX - 8.0 + side, height: 30.0)
            y += 42.0
        } else {
            self.chipsScroll.frame = .zero
        }

        let buttonHeight: CGFloat = 50.0
        let shareSide: CGFloat = 50.0
        self.shareGlass.frame = CGRect(x: side + width - shareSide, y: y, width: shareSide, height: buttonHeight)
        self.shareGlass.update(size: self.shareGlass.bounds.size, cornerRadius: 16.0, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        self.shareButton.frame = self.shareGlass.bounds

        let installWidth = max(0.0, width - shareSide - 10.0)
        self.installGlass.frame = CGRect(x: side, y: y, width: installWidth, height: buttonHeight)
        self.installGlass.update(size: self.installGlass.bounds.size, cornerRadius: 16.0, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        self.installButton.frame = self.installGlass.bounds
        self.installProgressFill.frame = CGRect(x: 0.0, y: 0.0, width: installWidth * self.downloadProgress, height: buttonHeight)
        self.installProgressFill.layer.cornerRadius = 16.0
        self.installSpinner.center = CGPoint(x: installWidth / 2.0, y: buttonHeight / 2.0)
        y += buttonHeight + 16.0

        let fullDescHeight = ceil(self.descriptionLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let lineHeight = max(18.0, self.descriptionLabel.font.lineHeight)
        let fourLineHeight = ceil(lineHeight * 4.2)
        let needsToggle = fullDescHeight > fourLineHeight + 2.0
        let descHeight = self.descriptionExpanded ? fullDescHeight : min(fullDescHeight, fourLineHeight)
        self.descriptionLabel.frame = CGRect(x: side, y: y, width: width, height: descHeight)
        y += descHeight + 4.0

        self.moreButton.isHidden = !needsToggle
        if needsToggle {
            self.moreButton.frame = CGRect(x: side, y: y, width: width, height: 24.0)
            y += 26.0
        }
        if !self.translationToggle.isHidden {
            self.translationToggle.frame = CGRect(x: side, y: y, width: width, height: 22.0)
            y += 26.0
        }
        y += 12.0

        for card in self.sectionCards {
            card.frame = CGRect(x: side, y: y, width: width, height: card.bounds.height)
            y += card.bounds.height + 16.0
        }

        if !self.removeButton.isHidden {
            self.removeButton.frame = CGRect(x: side, y: y, width: width, height: 44.0)
            y += 52.0
        }
        self.scrollView.contentSize = CGSize(width: layout.size.width, height: y + layout.intrinsicInsets.bottom + 20.0)
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === self.gallery, self.galleryOrigins.count > 1 else {
            return
        }
        let proposed = targetContentOffset.pointee.x
        var bestIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, origin) in self.galleryOrigins.enumerated() {
            let distance = abs(origin - proposed)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        let maxOffset = max(0.0, scrollView.contentSize.width - scrollView.bounds.width)
        targetContentOffset.pointee.x = min(maxOffset, self.galleryOrigins[bestIndex])
        self.pageControl.currentPage = bestIndex
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === self.gallery, !self.galleryOrigins.isEmpty else {
            return
        }
        let x = scrollView.contentOffset.x
        var bestIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, origin) in self.galleryOrigins.enumerated() {
            let d = abs(origin - x)
            if d < bestDistance {
                bestDistance = d
                bestIndex = index
            }
        }
        self.pageControl.currentPage = bestIndex
    }

    @objc private func pageControlChanged() {
        let index = self.pageControl.currentPage
        guard index >= 0 && index < self.galleryOrigins.count else {
            return
        }
        let maxOffset = max(0.0, self.gallery.contentSize.width - self.gallery.bounds.width)
        self.gallery.setContentOffset(CGPoint(x: min(maxOffset, self.galleryOrigins[index]), y: 0.0), animated: true)
    }

    @objc private func mediaTapped(_ recognizer: UITapGestureRecognizer) {
        guard let plugin = self.plugin, let index = recognizer.view?.tag, index < plugin.media.count else {
            return
        }
        let previews = self.galleryViews.map { $0.imageView.image }
        let viewer = AyuGramMarketGalleryController(media: plugin.media, initialImages: previews, startIndex: index)
        self.context.sharedContext.mainWindow?.presentNative(viewer)
    }

    @objc private func morePressed() {
        self.descriptionExpanded.toggle()
        self.apply()
    }

    @objc private func translationTogglePressed() {
        self.showOriginal.toggle()
        self.apply()
    }

    @objc private func authorPressed() {
        if let plugin = self.plugin {
            ayuMarketOpenAuthor(context: self.context, plugin: plugin)
        }
    }

    @objc private func sharePressed() {
        guard let plugin = self.plugin else {
            return
        }
        let link = URL(string: AyuGramMarketClient.site + "/p/" + plugin.slug) ?? plugin.pageURL
        guard let link else {
            return
        }
        let activity = UIActivityViewController(activityItems: [link], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = self.shareButton
            popover.sourceRect = self.shareButton.bounds
        }
        self.context.sharedContext.mainWindow?.presentNative(activity)
    }

    @objc private func installPressed() {
        guard let plugin = self.plugin else {
            return
        }
        if !AyuGramMarketInstalls.hasUpdate(plugin), let installed = AyuGramMarketInstalls.installed(slug: plugin.slug) {
            ayuGramOpenPluginSheet(context: self.context, info: installed, present: { [weak self] controller in
                self?.present(controller, in: .window(.root))
            })
            return
        }
        self.isDownloading = true
        self.downloadProgress = 0.0
        self.apply()
        AyuGramMarketClient.shared.download(plugin, progress: { [weak self] ratio in
            guard let self else {
                return
            }
            self.downloadProgress = ratio
            self.apply()
        }, completion: { [weak self] fileURL in
            guard let self else {
                return
            }
            self.isDownloading = false
            self.downloadProgress = 0.0
            self.apply()
            let presentationData = self.context.sharedContext.currentPresentationData.with { $0 }
            guard let fileURL, let package = try? ayuGramReadPluginPackage(at: fileURL) else {
                self.present(textAlertController(context: self.context, title: nil, text: i18n("Ayu.Market.DownloadFailed", self.locale), actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]), in: .window(.root))
                return
            }
            ayuGramPresentPluginInstall(context: self.context, package: package, notice: plugin.scan.map { ayuGramMarketScanText($0, locale: self.locale) }, present: { [weak self] controller in
                self?.present(controller, in: .window(.root))
            }, completion: { [weak self] in
                AyuGramMarketInstalls.record(pluginId: package.info.id, slug: plugin.slug)
                self?.apply()
            })
        })
    }

    @objc private func removePressed() {
        guard let plugin = self.plugin else {
            return
        }
        self.present(textAlertController(context: self.context, title: nil, text: i18n("Ayu.Market.RemoveConfirm", self.locale), actions: [
            TextAlertAction(type: .genericAction, title: self.presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: i18n("Ayu.Plugins.Delete", self.locale), action: { [weak self] in
                guard let self else {
                    return
                }
                AyuGramMarketClient.shared.remove(slug: plugin.slug, accountId: ayuMarketAccountId(self.context), completion: { [weak self] ok in
                    if ok {
                        (self?.navigationController as? NavigationController)?.popViewController(animated: true)
                    }
                })
            })
        ]), in: .window(.root))
    }
}

private struct AyuGramMarketDraftMedia: Equatable {
    let id: String
    let data: Data
    let mime: String
    let isVideo: Bool

    static func == (lhs: AyuGramMarketDraftMedia, rhs: AyuGramMarketDraftMedia) -> Bool {
        return lhs.id == rhs.id
    }
}

private struct AyuGramMarketDraft: Equatable {
    var fileURL: URL?
    var info: AyuGramPluginInfo?
    var scan: AyuGramMarketScan?
    var scanning = false
    var name = ""
    var description = ""
    var about = ""
    var changelog = ""
    var media: [AyuGramMarketDraftMedia] = []
    var preparing = 0
    var busy = false
    var progress: Double = 0.0
    var authorName = ""
    var authorUsername = ""
}

private final class AyuGramMarketSubmitArguments {
    let pickFile: () -> Void
    let update: ((inout AyuGramMarketDraft) -> Void) -> Void
    let addMedia: () -> Void
    let removeMedia: (String) -> Void
    let submit: () -> Void

    init(pickFile: @escaping () -> Void, update: @escaping ((inout AyuGramMarketDraft) -> Void) -> Void, addMedia: @escaping () -> Void, removeMedia: @escaping (String) -> Void, submit: @escaping () -> Void) {
        self.pickFile = pickFile
        self.update = update
        self.addMedia = addMedia
        self.removeMedia = removeMedia
        self.submit = submit
    }
}

private enum AyuGramMarketSubmitEntry: ItemListNodeEntry {
    case header(Int, Int32, String)
    case pickFile(Int, String, String)
    case text(Int, Int32, String)
    case name(Int, String, String)
    case multiline(Int, Int32, String, String, Int, Int)
    case media(Int, String, String, String)
    case addMedia(Int, String, Bool)
    case submit(Int, String, Bool)

    var section: ItemListSectionId {
        switch self {
        case let .header(_, section, _), let .text(_, section, _), let .multiline(_, section, _, _, _, _):
            return section
        case .pickFile:
            return 0
        case .name:
            return 1
        case .media, .addMedia:
            return 2
        case .submit:
            return 4
        }
    }

    var stableId: Int {
        switch self {
        case let .header(id, _, _), let .pickFile(id, _, _), let .text(id, _, _), let .name(id, _, _), let .multiline(id, _, _, _, _, _), let .media(id, _, _, _), let .addMedia(id, _, _), let .submit(id, _, _):
            return id
        }
    }

    static func < (lhs: AyuGramMarketSubmitEntry, rhs: AyuGramMarketSubmitEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let args = arguments as! AyuGramMarketSubmitArguments
        switch self {
        case let .header(_, _, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .pickFile(_, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                args.pickFile()
            })
        case let .text(_, _, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .name(_, value, placeholder):
            return ItemListSingleLineInputItem(presentationData: presentationData, title: NSAttributedString(), text: value, placeholder: placeholder, maxLength: 60, sectionId: self.section, textUpdated: { text in
                args.update { $0.name = text }
            }, action: {})
        case let .multiline(id, _, value, placeholder, limit, _):
            return ItemListMultilineInputItem(presentationData: presentationData, text: value, placeholder: placeholder, maxLength: ItemListMultilineInputItemTextLimit(value: limit, display: true), sectionId: self.section, style: .blocks, textUpdated: { text in
                args.update { draft in
                    switch id {
                    case 11:
                        draft.description = text
                    case 12:
                        draft.about = text
                    default:
                        draft.changelog = text
                    }
                }
            })
        case let .media(_, mediaId, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, action: {
                args.removeMedia(mediaId)
            })
        case let .addMedia(_, title, enabled):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: enabled ? .generic : .disabled, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                args.addMedia()
            })
        case let .submit(_, title, enabled):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: enabled ? .generic : .disabled, alignment: .center, sectionId: self.section, style: .blocks, action: {
                args.submit()
            })
        }
    }
}

private func ayuMarketSubmitEntries(_ draft: AyuGramMarketDraft, locale: String) -> [AyuGramMarketSubmitEntry] {
    var entries: [AyuGramMarketSubmitEntry] = []
    entries.append(.header(0, 0, i18n("Ayu.Market.Form.File", locale)))
    if let info = draft.info {
        entries.append(.pickFile(1, info.name + " " + info.version, i18n("Ayu.Market.Form.Change", locale)))
        var lines = ["ID: " + info.id.lowercased()]
        lines.append(info.permissions.isEmpty ? i18n("Ayu.Plugins.NoPermissions", locale) : info.permissions.map { i18n("Ayu.Plugins.Perm." + $0, locale) }.joined(separator: ", "))
        if draft.scanning {
            lines.append(i18n("Ayu.Market.Form.Scanning", locale))
        } else if let scan = draft.scan {
            lines.append(ayuGramMarketScanText(scan, locale: locale))
        }
        entries.append(.text(2, 0, lines.joined(separator: "\n")))
    } else {
        entries.append(.pickFile(1, i18n("Ayu.Market.Form.PickFile", locale), ""))
        entries.append(.text(2, 0, i18n("Ayu.Market.Form.FileHint", locale)))
    }
    entries.append(.header(9, 1, i18n("Ayu.Market.Form.Info", locale)))
    entries.append(.name(10, draft.name, i18n("Ayu.Market.Form.Name", locale)))
    entries.append(.multiline(11, 1, draft.description, i18n("Ayu.Market.Form.Description", locale), 300, 0))
    entries.append(.multiline(12, 1, draft.about, i18n("Ayu.Market.Form.About", locale), 4000, 0))
    entries.append(.multiline(13, 1, draft.changelog, i18n("Ayu.Market.Form.Changelog", locale), 1000, 0))
    entries.append(.header(20, 2, i18n("Ayu.Market.Form.Media", locale)))
    for (index, item) in draft.media.enumerated() {
        let kind = i18n(item.isVideo ? "Ayu.Market.Form.Video" : "Ayu.Market.Form.Photo", locale)
        entries.append(.media(21 + index, item.id, kind + " \(index + 1) · " + ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file), i18n("Ayu.Market.Form.Remove", locale)))
    }
    if draft.preparing > 0 {
        entries.append(.text(29, 2, i18n("Ayu.Market.Form.Preparing", locale)))
    }
    entries.append(.addMedia(30, i18n("Ayu.Market.Form.AddMedia", locale), draft.media.count + draft.preparing < 4))
    entries.append(.text(31, 2, i18n("Ayu.Market.Form.MediaHint", locale)))
    entries.append(.header(39, 3, i18n("Ayu.Market.Form.Author", locale)))
    let author = draft.authorName + (draft.authorUsername.isEmpty ? "" : " · @" + draft.authorUsername)
    entries.append(.text(40, 3, i18n("Ayu.Market.Form.AuthorHint", locale, author)))
    let ready = draft.info != nil && !draft.busy && draft.preparing == 0 && draft.description.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10 && draft.scan?.verdict != "danger"
    let title = draft.busy ? i18n("Ayu.Market.Form.Sending", locale, "\(Int(draft.progress * 100.0))") : i18n("Ayu.Market.Form.Submit", locale)
    entries.append(.submit(50, title, ready))
    entries.append(.text(51, 4, i18n("Ayu.Market.Form.Rules", locale)))
    return entries
}

private final class AyuGramMarketMediaPicker: NSObject, PHPickerViewControllerDelegate {
    let picked: ([NSItemProvider]) -> Void
    var keepAlive: AyuGramMarketMediaPicker?

    init(picked: @escaping ([NSItemProvider]) -> Void) {
        self.picked = picked
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        self.picked(results.map { $0.itemProvider })
        self.keepAlive = nil
    }
}

private func ayuMarketPrepareMedia(_ provider: NSItemProvider, completion: @escaping (AyuGramMarketDraftMedia?) -> Void) {
    let finish: (AyuGramMarketDraftMedia?) -> Void = { value in
        DispatchQueue.main.async {
            completion(value)
        }
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier, completionHandler: { url, _ in
            guard let url else {
                finish(nil)
                return
            }
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + (url.pathExtension.isEmpty ? "mov" : url.pathExtension))
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else {
                finish(nil)
                return
            }
            let size = ((try? FileManager.default.attributesOfItem(atPath: copy.path))?[.size] as? NSNumber)?.intValue ?? Int.max
            let limit = 20 * 1024 * 1024
            if size <= limit, let data = try? Data(contentsOf: copy) {
                try? FileManager.default.removeItem(at: copy)
                finish(AyuGramMarketDraftMedia(id: UUID().uuidString, data: data, mime: copy.pathExtension.lowercased() == "mp4" ? "video/mp4" : "video/quicktime", isVideo: true))
                return
            }
            let presets = [AVAssetExportPresetHEVC1920x1080, AVAssetExportPreset1280x720, AVAssetExportPreset960x540]
            func attempt(_ index: Int) {
                guard index < presets.count, let session = AVAssetExportSession(asset: AVURLAsset(url: copy), presetName: presets[index]) else {
                    try? FileManager.default.removeItem(at: copy)
                    finish(nil)
                    return
                }
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                session.outputURL = output
                session.outputFileType = .mp4
                session.shouldOptimizeForNetworkUse = true
                session.exportAsynchronously(completionHandler: {
                    let exported = ((try? FileManager.default.attributesOfItem(atPath: output.path))?[.size] as? NSNumber)?.intValue ?? Int.max
                    if session.status == .completed, exported <= limit, let data = try? Data(contentsOf: output) {
                        try? FileManager.default.removeItem(at: output)
                        try? FileManager.default.removeItem(at: copy)
                        finish(AyuGramMarketDraftMedia(id: UUID().uuidString, data: data, mime: "video/mp4", isVideo: true))
                    } else {
                        try? FileManager.default.removeItem(at: output)
                        attempt(index + 1)
                    }
                })
            }
            attempt(0)
        })
        return
    }
    guard provider.canLoadObject(ofClass: UIImage.self) else {
        finish(nil)
        return
    }
    provider.loadObject(ofClass: UIImage.self, completionHandler: { object, _ in
        guard let image = object as? UIImage else {
            finish(nil)
            return
        }
        let longest = max(image.size.width, image.size.height)
        let scale = longest > 2560.0 ? 2560.0 / longest : 1.0
        let size = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        var quality: CGFloat = 0.85
        var data = rendered.jpegData(compressionQuality: quality)
        while let current = data, current.count > 5 * 1024 * 1024, quality > 0.35 {
            quality -= 0.15
            data = rendered.jpegData(compressionQuality: quality)
        }
        guard let data else {
            finish(nil)
            return
        }
        finish(AyuGramMarketDraftMedia(id: UUID().uuidString, data: data, mime: "image/jpeg", isVideo: false))
    })
}

func ayuGramMarketSubmitController(context: AccountContext, completed: @escaping () -> Void) -> ViewController {
    let statePromise = ValuePromise(AyuGramMarketDraft(), ignoreRepeated: true)
    let stateValue = Atomic(value: AyuGramMarketDraft())
    let updateState: ((inout AyuGramMarketDraft) -> Void) -> Void = { f in
        statePromise.set(stateValue.modify { current in
            var next = current
            f(&next)
            return next
        })
    }
    var presentImpl: ((ViewController) -> Void)?
    var dismissImpl: (() -> Void)?
    var pickFileImpl: (() -> Void)?
    var addMediaImpl: (() -> Void)?
    var submitImpl: (() -> Void)?
    let arguments = AyuGramMarketSubmitArguments(pickFile: {
        pickFileImpl?()
    }, update: { f in
        updateState(f)
    }, addMedia: {
        addMediaImpl?()
    }, removeMedia: { id in
        updateState { $0.media.removeAll(where: { $0.id == id }) }
    }, submit: {
        submitImpl?()
    })
    let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId)) |> deliverOnMainQueue).startStandalone(next: { peer in
        guard let peer else {
            return
        }
        updateState { draft in
            draft.authorName = peer.compactDisplayTitle
            draft.authorUsername = peer.addressName ?? ""
        }
    })
    let signal = combineLatest(context.sharedContext.presentationData, statePromise.get())
    |> map { presentationData, draft -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let locale = presentationData.strings.baseLanguageCode
        let state = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(i18n("Ayu.Market.Form.Title", locale)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: ayuMarketSubmitEntries(draft, locale: locale), style: .blocks), arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    presentImpl = { [weak controller] next in
        controller?.present(next, in: .window(.root))
    }
    dismissImpl = { [weak controller] in
        (controller?.navigationController as? NavigationController)?.popViewController(animated: true)
    }
    let alert: (String) -> Void = { text in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        presentImpl?(textAlertController(context: context, title: nil, text: text, actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]))
    }
    pickFileImpl = {
        let locale = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode
        var types: [UTType] = [.javaScript, .zip, .plainText]
        if let plugin = UTType(filenameExtension: "plugin") {
            types.append(plugin)
        }
        types.append(.data)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        let delegate = AyuGramPluginPickerDelegate(picked: { url in
            guard let package = try? ayuGramReadPluginPackage(at: url) else {
                alert(i18n("Ayu.Plugins.BadFile", locale))
                return
            }
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
            if size > 2 * 1024 * 1024 {
                alert(i18n("Ayu.Market.Error.file_too_large", locale))
                return
            }
            updateState { draft in
                draft.fileURL = url
                draft.info = package.info
                draft.scan = nil
                draft.scanning = true
                if draft.name.isEmpty {
                    draft.name = package.info.name
                }
                if draft.description.isEmpty {
                    draft.description = package.info.description
                }
            }
            if let data = try? Data(contentsOf: url) {
                AyuGramMarketClient.shared.scan(data: data, name: url.lastPathComponent, completion: { scan in
                    updateState { draft in
                        guard draft.fileURL == url else {
                            return
                        }
                        draft.scanning = false
                        draft.scan = scan
                    }
                })
            }
        })
        delegate.keepAlive = delegate
        picker.delegate = delegate
        context.sharedContext.mainWindow?.presentNative(picker)
    }
    addMediaImpl = {
        let current = stateValue.with { $0 }
        let remaining = 4 - current.media.count - current.preparing
        guard remaining > 0 else {
            return
        }
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = remaining
        configuration.filter = .any(of: [.images, .videos])
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = AyuGramMarketMediaPicker(picked: { providers in
            guard !providers.isEmpty else {
                return
            }
            updateState { $0.preparing += providers.count }
            for provider in providers {
                ayuMarketPrepareMedia(provider, completion: { media in
                    updateState { draft in
                        draft.preparing = max(0, draft.preparing - 1)
                        if let media, draft.media.count < 4 {
                            draft.media.append(media)
                        }
                    }
                    if media == nil {
                        let locale = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode
                        alert(i18n("Ayu.Market.Error.media_too_large", locale))
                    }
                })
            }
        })
        delegate.keepAlive = delegate
        picker.delegate = delegate
        context.sharedContext.mainWindow?.presentNative(picker)
    }
    submitImpl = {
        let locale = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode
        let draft = stateValue.with { $0 }
        guard let fileURL = draft.fileURL, !draft.busy else {
            return
        }
        updateState { draft in
            draft.busy = true
            draft.progress = 0.0
        }
        let meta: [String: Any] = [
            "name": draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            "description": draft.description.trimmingCharacters(in: .whitespacesAndNewlines),
            "about": draft.about.trimmingCharacters(in: .whitespacesAndNewlines),
            "changelog": draft.changelog.trimmingCharacters(in: .whitespacesAndNewlines),
            "author": ["name": draft.authorName, "username": draft.authorUsername]
        ]
        let media = draft.media.enumerated().map { index, item in
            (item.data, item.mime, "media\(index)." + (item.mime == "image/jpeg" ? "jpg" : item.mime == "video/mp4" ? "mp4" : "mov"))
        }
        AyuGramMarketClient.shared.submit(accountId: ayuMarketAccountId(context), file: fileURL, meta: meta, media: media, progress: { value in
            updateState { $0.progress = value }
        }, completion: { status, object in
            updateState { $0.busy = false }
            if status == 200 {
                let submission = object["submission"] as? [String: Any]
                let rejected = (submission?["status"] as? String) == "rejected"
                let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                presentImpl?(textAlertController(context: context, title: nil, text: i18n(rejected ? "Ayu.Market.Form.AutoRejected" : "Ayu.Market.Form.Sent", locale), actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {
                    if !rejected {
                        dismissImpl?()
                        completed()
                    }
                })]))
                return
            }
            if (object["error"] as? String) == "unverified" {
                AyuGramProfileRelay.shared.startVerification(accountId: ayuMarketAccountId(context), completion: { result in
                    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                    if case let .success(verification) = result {
                        presentImpl?(textAlertController(context: context, title: i18n("Ayu.ProfileExtras.Verify.Title", locale), text: i18n("Ayu.Market.VerifyCode", locale, verification.code), actions: [
                            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
                            TextAlertAction(type: .defaultAction, title: i18n("Ayu.ProfileExtras.Verify.Action", locale), action: {
                                ayuGramOpenLink(context: context, url: verification.url.absoluteString)
                            })
                        ]))
                    } else {
                        alert(i18n("Ayu.Market.Error.unverified", locale))
                    }
                })
                return
            }
            alert(ayuMarketErrorText(status, object, locale: locale))
        })
    }
    return controller
}

public func ayuGramMarketController(context: AccountContext) -> ViewController {
    return AyuGramMarketListController(context: context)
}

public func ayuGramMarketPluginController(context: AccountContext, slug: String) -> ViewController {
    return AyuGramMarketDetailController(context: context, slug: slug.lowercased(), preview: nil)
}
