import Foundation
import ImageIO
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers
import QuickLookThumbnailing

/// Smaller copies of photos (and still frames of videos) for showing in the feed.
///
/// A 12 MP iPhone photo decodes to ~46 MB; shown in a 720 pt column it never needs
/// more than ~1600 px, which decodes to ~7 MB. Copies live in the app's Caches
/// folder — never in the journal — so deleting the app (or the cache) loses
/// nothing; they're rebuilt from the originals whenever needed. Quick Look and
/// Reveal in Finder always use the originals.
nonisolated enum MediaCache {
    /// Longest side of a display copy, in pixels (~2x the feed column).
    static let maxPixel = 1600
    /// Cache size kept after pruning at launch.
    static let maxCacheBytes = 1_000_000_000

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: Bundle.main.bundleIdentifier ?? "OpenJournal").appending(path: "DisplayCopies")
    }

    static func isVideo(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }

    // MARK: Where the original is

    /// Whether the original's bytes are on this device. A photo that iCloud Drive
    /// (or Dropbox, Google Drive…) keeps only in the cloud isn't opened just to lay
    /// out or preview a page: that would download it, and a journal can hold far
    /// more photos than the phone has room for.
    static func isLocal(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }    // missing, or an iCloud `.name.icloud` placeholder
        if st.st_flags & 0x4000_0000 != 0 { return false }       // SF_DATALESS: a cloud-only file (macOS, File Provider)
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        return status != .notDownloaded
    }

    /// The original's size in bytes, from the file or, if iCloud hasn't downloaded
    /// it, from its placeholder.
    private static func byteSize(of url: URL) -> Int64? {
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber {
            return size.int64Value
        }
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        guard let data = try? Data(contentsOf: placeholder),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (plist["NSURLFileSizeKey"] as? NSNumber)?.int64Value
    }

    // MARK: Sizes (from the file header, nothing decoded; remembered for photos not on this device)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sizes: [String: CGSize]?
    nonisolated(unsafe) private static var sizesSaveScheduled = false

    private static var sizesFile: URL { directory.deletingLastPathComponent().appending(path: "MediaSizes.plist") }

    /// Pixel size as displayed (EXIF rotation applied), for reserving layout space.
    /// Nil if it isn't known yet (a photo not on this device and never shown here).
    static func displaySize(of url: URL) -> CGSize? {
        let key = cacheKey(for: url)
        if let s = knownSize(key) { return s }
        guard !isVideo(url), isLocal(url), let s = headerSize(url) else { return nil }
        remember(s, for: key)
        return s
    }

    private static func knownSize(_ key: String) -> CGSize? {
        lock.withLock {
            if sizes == nil {
                let data = try? Data(contentsOf: sizesFile)
                let raw = data.flatMap { try? PropertyListDecoder().decode([String: [Double]].self, from: $0) } ?? [:]
                sizes = raw.compactMapValues { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
            }
            return sizes?[key]
        }
    }

    private static func remember(_ size: CGSize, for key: String) {
        _ = knownSize(key)   // loads the saved sizes first
        let schedule = lock.withLock { () -> Bool in
            guard sizes?[key] != size else { return false }
            sizes?[key] = size
            defer { sizesSaveScheduled = true }
            return !sizesSaveScheduled
        }
        // Saved a moment later, once for a whole page of photos.
        if schedule {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                let raw = lock.withLock { () -> [String: [Double]] in
                    sizesSaveScheduled = false
                    return (sizes ?? [:]).mapValues { [$0.width, $0.height] }
                }
                guard let data = try? PropertyListEncoder().encode(raw) else { return }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: sizesFile, options: .atomic)
            }
        }
    }

    private static func headerSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)   // 5–8 are rotated 90°
    }

    // MARK: Display copies

    /// Bytes and MIME type to show for `url` (slow; call off the main thread):
    /// - on this device: a cached smaller copy, made on first use (small images as they are);
    /// - only in the cloud: a copy made before, else the provider's own preview
    ///   (Files shows the same ones), else the original is downloaded, a few at a
    ///   time, and a copy made from it. A video isn't downloaded just for a still.
    static func displayData(for url: URL) async throws -> (Data, String) {
        let key = cacheKey(for: url)
        if isLocal(url) { return try await localCopy(url, key: key) }
        if let cached = cached(key) ?? cached(key + "-preview") { return cached }
        // A link to a file that isn't anywhere (a typo, a deleted photo) stays broken.
        guard isInCloud(url) else { throw CocoaError(.fileReadNoSuchFile) }
        do {
            return try await fetch(url, key: key)
        } catch {
            throw NotDownloaded()
        }
    }

    /// A photo or video that's in the cloud but couldn't be fetched right now
    /// (offline, say). Shown as an empty box rather than a broken image.
    struct NotDownloaded: Error {}

    /// In the cloud but not on this device: an iCloud placeholder, or a cloud-only
    /// (dataless) file.
    static func isInCloud(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
            || (FileManager.default.fileExists(atPath: url.path) && !isLocal(url))
    }

    private static func fetch(_ url: URL, key: String) async throws -> (Data, String) {
        try await downloads.run {
            if let cached = cached(key) ?? cached(key + "-preview") { return cached }   // made while waiting
            if let preview = await providerPreview(url, isVideo: isVideo(url)) {
                let data = try encode(preview, as: .jpeg)
                store(data, as: .jpeg, key: key + "-preview")
                remember(CGSize(width: preview.width, height: preview.height), for: key)
                return (data, "image/jpeg")
            }
            guard !isVideo(url) else { throw CocoaError(.fileReadNoPermission) }
            // Reading through a file coordinator has iCloud or the provider download it.
            var result: Result<(Data, String), Error> = .failure(CocoaError(.fileReadUnknown))
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
                result = Result { try makeCopy(local, key: key) }
            }
            if let error { throw error }
            return try result.get()
        }
    }

    private static func localCopy(_ url: URL, key: String) async throws -> (Data, String) {
        if !isVideo(url), let size = headerSize(url) {
            remember(size, for: key)
            if max(size.width, size.height) <= CGFloat(maxPixel) {
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                return (try Data(contentsOf: url), mime)
            }
        }
        if let cached = cached(key) { return cached }
        if isVideo(url) {
            let still = try await videoStill(url)
            remember(CGSize(width: still.width, height: still.height), for: key)
            let data = try encode(still, as: .jpeg)
            store(data, as: .jpeg, key: key)
            return (data, "image/jpeg")
        }
        return try makeCopy(url, key: key)
    }

    /// A smaller copy of a photo that's on this device, cached under `key`.
    private static func makeCopy(_ url: URL, key: String) throws -> (Data, String) {
        if let size = headerSize(url) {
            remember(size, for: key)
            if max(size.width, size.height) <= CGFloat(maxPixel) {
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                return (try Data(contentsOf: url), mime)
            }
        }
        let type = outputType(for: url)
        let data = try imageCopy(url, as: type)
        store(data, as: type, key: key)
        return (data, type.preferredMIMEType!)
    }

    /// PNG for images with transparency (so it's kept), JPEG otherwise.
    private static func outputType(for url: URL) -> UTType {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyHasAlpha] as? Bool == true else { return .jpeg }
        return .png
    }

    /// The provider's preview of a file that isn't on this device, if it has one
    /// big enough for the feed (a small one would look blurry; the original is
    /// downloaded instead). Any size will do for a video's still.
    private static func providerPreview(_ url: URL, isVideo: Bool) async -> CGImage? {
        let side = CGFloat(maxPixel) / 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: 2, representationTypes: .thumbnail)
        let image = await withTaskGroup(of: CGImage?.self) { group in
            group.addTask { try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage }
            group.addTask { try? await Task.sleep(for: .seconds(20)); return nil }   // don't wait forever
            let first = await group.next() ?? nil
            group.cancelAll()
            if first == nil { QLThumbnailGenerator.shared.cancel(request) }
            return first
        }
        guard let image, isVideo || max(image.width, image.height) >= minPreviewPixel else { return nil }
        return image
    }

    /// Smallest provider preview used for a photo (longest side, pixels).
    static let minPreviewPixel = 1000

    /// Downloads and provider previews run a few at a time, newest asked first,
    /// so scrolling a long page doesn't start dozens at once.
    private static let downloads = Limiter(3)

    private static func imageCopy(_ url: URL, as type: UTType) throws -> Data {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,   // apply EXIF rotation
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        return try encode(image, as: type)
    }

    private static func videoStill(_ url: URL) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
    }

    /// JPEG or PNG, standard dynamic range (HDR gain maps aren't carried over), keeping
    /// the colour space so wide-gamut (P3) colour stays accurate.
    private static func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }

    // MARK: Cache files

    /// Changes whenever the original changes (path or size). Not the modification
    /// date: iCloud placeholders don't have one, and a copy made before the photo
    /// was evicted should still be found.
    private static func cacheKey(for url: URL) -> String {
        let raw = "\(url.standardizedFileURL.path)|\(byteSize(of: url) ?? 0)|\(maxPixel)|v2"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func cached(_ key: String) -> (Data, String)? {
        for type in [UTType.jpeg, .png] {
            let file = directory.appending(path: key + "." + type.preferredFilenameExtension!)
            if let data = try? Data(contentsOf: file) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)  // for pruning
                return (data, type.preferredMIMEType!)
            }
        }
        return nil
    }

    private static func store(_ data: Data, as type: UTType, key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appending(path: key + "." + type.preferredFilenameExtension!), options: .atomic)
    }

    /// Keeps the cache under `maxCacheBytes`, dropping least recently used copies.
    static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys:
                                                        [.contentModificationDateKey, .fileSizeKey]) else { return }
        var entries = files.compactMap { f -> (URL, Date, Int)? in
            guard let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            return (f, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > maxCacheBytes else { return }
        entries.sort { $0.1 < $1.1 }   // oldest first
        for (file, _, size) in entries where total > maxCacheBytes {
            try? fm.removeItem(at: file)
            total -= size
        }
    }
}

/// Runs at most `count` jobs at once; the rest wait their turn (latest first,
/// as the newest request is usually what's on screen).
nonisolated final class Limiter: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    func run<T>(_ job: () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await job()
    }

    private func acquire() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                if free > 0 { free -= 1; return true }
                waiting.append(c)
                return false
            }
            if go { c.resume() }
        }
    }

    private func release() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if let c = waiting.popLast() { return c }
            free += 1
            return nil
        }
        next?.resume()
    }
}
