import AppKit

/// Thread-safe icon cache keyed by bundle ID or enclosing app path.
/// `NSCache` already serializes access; the lock only protects the optional test loader.
final class AppIconCache: @unchecked Sendable {
    static let shared = AppIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private let lock = NSLock()
    private var loader: (NSRunningApplication) -> NSImage?
    private(set) var loadCount = 0

    init(countLimit: Int = 128, totalCostLimit: Int = 12 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        loader = Self.loadIcon
    }

    func icon(forPID pid: pid_t) -> NSImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return icon(for: app)
    }

    func icon(for app: NSRunningApplication) -> NSImage? {
        let key = Self.cacheKey(for: app)
        if let cached = cache.object(forKey: key) { return cached }
        lock.lock()
        let load = loader
        lock.unlock()
        guard let image = load(app) else { return nil }
        cache.setObject(image, forKey: key, cost: Self.cost(of: image))
        lock.lock()
        loadCount += 1
        lock.unlock()
        return image
    }

    func icon(forFile path: String) -> NSImage {
        let key = "path:\(path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(image, forKey: key, cost: Self.cost(of: image))
        lock.lock()
        loadCount += 1
        lock.unlock()
        return image
    }

    func invalidateAll() {
        cache.removeAllObjects()
    }

    func setLoaderForTesting(_ loader: @escaping (NSRunningApplication) -> NSImage?) {
        lock.lock()
        self.loader = loader
        lock.unlock()
    }

    func resetForTesting() {
        invalidateAll()
        lock.lock()
        loader = Self.loadIcon
        loadCount = 0
        lock.unlock()
    }

    static func cacheKey(for app: NSRunningApplication) -> NSString {
        if let url = AppOwner.url(of: app) {
            return "path:\(url.path)" as NSString
        }
        if let bundle = app.bundleIdentifier, !bundle.isEmpty {
            return "bundle:\(bundle)" as NSString
        }
        if let path = app.bundleURL?.path, !path.isEmpty {
            return "path:\(path)" as NSString
        }
        return "pid:\(app.processIdentifier)" as NSString
    }

    private static func loadIcon(for app: NSRunningApplication) -> NSImage? {
        if let url = AppOwner.url(of: app) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return app.icon
    }

    private static func cost(of image: NSImage) -> Int {
        let size = image.size
        return max(1, Int(size.width * size.height * 4))
    }
}
