import Foundation
import UIKit

/// NyxGram: photo banner behind the avatar in the profile header, ported from Android
/// `NyxBanner.java`. Shown only for users that have https://nyxgram.new.tg/banner/<id>.jpg
/// on the server. Disk cache in Caches/nyxbanner, refreshed at most every 30 minutes with
/// If-Modified-Since; a 404/410 removes the cached banner.
final class NyxBannerStore {
    static let shared = NyxBannerStore()

    private static let baseUrl = "https://nyxgram.new.tg/banner/"
    private static let refreshInterval: CFAbsoluteTime = 30.0 * 60.0

    private var images: [Int64: UIImage] = [:]
    private var checked: [Int64: CFAbsoluteTime] = [:]
    private var loading = Set<Int64>()
    private var listeners: [Int64: [Int: (UIImage?) -> Void]] = [:]
    private var nextListenerId = 0

    private let queue = DispatchQueue(label: "org.nyxgram.banner", qos: .utility)
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15.0
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private var directory: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("nyxbanner", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url
    }

    /// Main thread only. The banner known right now (nil if none yet / none on the server).
    func image(userId: Int64) -> UIImage? {
        return self.images[userId]
    }

    /// Main thread only. Starts a (re)load if needed and reports every change of the banner.
    func subscribe(userId: Int64, _ f: @escaping (UIImage?) -> Void) -> () -> Void {
        guard userId > 0 else {
            return {}
        }
        let id = self.nextListenerId
        self.nextListenerId += 1
        self.listeners[userId, default: [:]][id] = f
        self.load(userId: userId)
        return { [weak self] in
            self?.listeners[userId]?[id] = nil
        }
    }

    private func notify(userId: Int64) {
        let image = self.images[userId]
        for (_, f) in self.listeners[userId] ?? [:] {
            f(image)
        }
    }

    private static func decode(_ url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            return nil
        }
        // Android BitmapFactory inSampleSize: halve while the halved width stays >= 1080px.
        let pixelWidth = image.size.width * image.scale
        var sampleSize: CGFloat = 1.0
        while pixelWidth / (sampleSize * 2.0) >= 1080.0 {
            sampleSize *= 2.0
        }
        if sampleSize <= 1.0 {
            return image
        }
        let scale = 1.0 / sampleSize
        let size = CGSize(width: floor(image.size.width * image.scale * scale), height: floor(image.size.height * image.scale * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func load(userId: Int64) {
        if self.loading.contains(userId) {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if let t = self.checked[userId], now - t < NyxBannerStore.refreshInterval {
            return
        }
        self.loading.insert(userId)
        self.checked[userId] = now
        let hasImage = self.images[userId] != nil
        let file = self.directory.appendingPathComponent("\(userId).jpg")

        self.queue.async {
            // Show the cached banner at once, then revalidate it.
            if !hasImage, FileManager.default.fileExists(atPath: file.path), let cached = NyxBannerStore.decode(file) {
                DispatchQueue.main.async {
                    if self.images[userId] == nil {
                        self.images[userId] = cached
                        self.notify(userId: userId)
                    }
                }
            }
            guard let url = URL(string: NyxBannerStore.baseUrl + "\(userId).jpg") else {
                DispatchQueue.main.async {
                    self.loading.remove(userId)
                }
                return
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15.0
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path), let modified = attributes[.modificationDate] as? Date {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(identifier: "GMT")
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                request.setValue(formatter.string(from: modified), forHTTPHeaderField: "If-Modified-Since")
            }
            self.session.dataTask(with: request, completionHandler: { data, response, _ in
                var newImage: UIImage?
                var gone = false
                if let response = response as? HTTPURLResponse {
                    if response.statusCode == 200, let data, !data.isEmpty {
                        let tmp = self.directory.appendingPathComponent("\(userId).tmp")
                        if (try? data.write(to: tmp, options: .atomic)) != nil {
                            let _ = try? FileManager.default.removeItem(at: file)
                            if (try? FileManager.default.moveItem(at: tmp, to: file)) != nil {
                                if let lastModified = response.value(forHTTPHeaderField: "Last-Modified") {
                                    let formatter = DateFormatter()
                                    formatter.locale = Locale(identifier: "en_US_POSIX")
                                    formatter.timeZone = TimeZone(identifier: "GMT")
                                    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                                    if let date = formatter.date(from: lastModified) {
                                        let _ = try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
                                    }
                                }
                                newImage = NyxBannerStore.decode(file)
                            }
                        }
                    } else if response.statusCode == 404 || response.statusCode == 410 {
                        gone = true
                        let _ = try? FileManager.default.removeItem(at: file)
                    }
                }
                DispatchQueue.main.async {
                    self.loading.remove(userId)
                    if gone {
                        if self.images[userId] != nil {
                            self.images[userId] = nil
                            self.notify(userId: userId)
                        }
                    } else if let newImage {
                        self.images[userId] = newImage
                        self.notify(userId: userId)
                    }
                }
            }).resume()
        }
    }
}

/// The banner view: center-crop anchored a bit above the middle (y 0.4) and the same soft shade
/// as Android (top for the status bar, bottom for the name and buttons).
final class NyxBannerView: UIView {
    private let imageLayer = CALayer()
    private let shadeLayer = CAGradientLayer()
    private(set) var image: UIImage?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.imageLayer.contentsGravity = .resize
        self.layer.addSublayer(self.imageLayer)
        self.shadeLayer.colors = [
            UIColor(white: 0.0, alpha: 0x66 / 255.0).cgColor,
            UIColor(white: 0.0, alpha: 0x14 / 255.0).cgColor,
            UIColor(white: 0.0, alpha: 0x66 / 255.0).cgColor,
            UIColor(white: 0.0, alpha: 0x59 / 255.0).cgColor,
            UIColor(white: 0.0, alpha: 0x8C / 255.0).cgColor
        ]
        self.shadeLayer.locations = [0.0, 0.3, 0.6, 0.75, 1.0]
        self.shadeLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        self.shadeLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        self.layer.addSublayer(self.shadeLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: UIImage?, animated: Bool) {
        let hadImage = self.image != nil
        self.image = image
        self.imageLayer.contents = image?.cgImage
        self.updateCrop()
        if image != nil && !hadImage && animated {
            self.layer.animateAlphaNyx(duration: 0.35)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.imageLayer.frame = self.bounds
        self.shadeLayer.frame = self.bounds
        self.updateCrop()
        CATransaction.commit()
    }

    private func updateCrop() {
        guard let image = self.image, self.bounds.width > 0.0, self.bounds.height > 0.0, image.size.width > 0.0, image.size.height > 0.0 else {
            return
        }
        let w = self.bounds.width
        let h = self.bounds.height
        let scale = max(w / image.size.width, h / image.size.height)
        let sw = (w / scale) / image.size.width
        let sh = (h / scale) / image.size.height
        let sx = (1.0 - sw) / 2.0
        let sy = (1.0 - sh) * 0.4
        self.imageLayer.contentsRect = CGRect(x: sx, y: sy, width: sw, height: sh)
    }
}

private extension CALayer {
    func animateAlphaNyx(duration: Double) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.0
        animation.toValue = 1.0
        animation.duration = duration
        // Android: alpha = elapsed / 350 ms, linear
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        self.add(animation, forKey: "nyxFadeIn")
    }
}
