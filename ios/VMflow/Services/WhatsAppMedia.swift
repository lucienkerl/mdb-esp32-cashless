import AVFoundation
import CoreTransferable
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Files on disk

/// Everything the WhatsApp chats keep on this device lives in three folders,
/// so signing out can remove it completely (`wipe`).
enum WhatsAppFiles {
    /// Drafts and unsent messages: must survive the system clearing caches.
    static let support = makeFolder(.applicationSupportDirectory, "WhatsApp")
    static var outgoing: URL { subfolder(support, "outgoing") }
    /// Downloaded media, can be fetched again at any time.
    static var cache: URL { makeFolder(.cachesDirectory, "WhatsApp") }
    /// Recordings, picked files and copies handed to the share sheet.
    static var temp: URL { subfolder(FileManager.default.temporaryDirectory, "WhatsApp") }
    static var state: URL { support.appendingPathComponent("state.json") }

    private static func makeFolder(_ base: FileManager.SearchPathDirectory, _ name: String) -> URL {
        subfolder(FileManager.default.urls(for: base, in: .userDomainMask)[0], name)
    }

    private static func subfolder(_ base: URL, _ name: String) -> URL {
        var url = base.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return url
    }

    static func wipe() {
        for folder in [support, cache, temp] { empty(folder) }
        WhatsAppThumbnails.clear()
    }

    static func emptyTemp() { empty(temp) }

    private static func empty(_ folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    /// Media not opened for a month goes; the server decides how long chats live.
    static func pruneCache() {
        let limit = Date().addingTimeInterval(-30 * 86400)
        let keys: Set<URLResourceKey> = [.contentAccessDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys))) ?? []
        for file in files where (try? file.resourceValues(forKeys: keys).contentAccessDate).map({ $0 < limit }) ?? false {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Hashed: the path is the server's, the name on disk ours.
    static func cached(_ path: String) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let ext = (WhatsApp.uploadName(path) as NSString).pathExtension
        return cache.appendingPathComponent(ext.isEmpty ? hash : "\(hash).\(ext)")
    }

    static func newTemp(_ ext: String) -> URL {
        let url = temp.appendingPathComponent(UUID().uuidString)
        return ext.isEmpty ? url : url.appendingPathExtension(ext)
    }

    /// A copy under the real file name, for previews and the share sheet.
    static func named(_ file: URL, _ name: String?) throws -> URL {
        let safe = WhatsApp.safeFileName(name, fallbackExtension: file.pathExtension)
        let folder = newTemp("")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(safe)
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    static func size(_ file: URL) -> Int {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}

// MARK: - Attachments

/// A file ready to be uploaded: photos as JPEG, videos as MP4.
struct PreparedAttachment: Identifiable, Equatable {
    let id = UUID()
    let file: URL
    let kind: WAMessageType
    let mimeType: String
    let fileName: String
    var durationMs: Int?
}

/// What the photo picker hands over, copied because its file is gone afterwards.
struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedMedia {
        PickedMedia(file: try WhatsAppFiles.named(received.file, received.file.lastPathComponent))
    }
}

enum AttachmentError: LocalizedError {
    case unreadable, tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable: String(localized: "This file could not be read.")
        case .tooLarge: String(localized: "This file is too large. The limit is 100 MB.")
        }
    }
}

enum WhatsAppAttachments {
    private static let maxEdge = 2560

    static func mimeType(_ file: URL) -> String {
        UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Photos and videos are made small and compatible; `asDocument` keeps the file as it is.
    static func prepare(_ file: URL, asDocument: Bool = false) async throws -> PreparedAttachment {
        let mime = mimeType(file)
        let kind = asDocument ? .document : WhatsApp.mediaKind(mime)
        let base = (file.lastPathComponent as NSString).deletingPathExtension
        var result: PreparedAttachment
        switch kind {
        case .image:
            result = try jpeg(file, name: base)
        case .video:
            let mp4 = await exportVideo(file)
            result = PreparedAttachment(file: mp4 ?? file, kind: .video, mimeType: mp4 == nil ? mime : "video/mp4",
                                        fileName: mp4 == nil ? file.lastPathComponent : base + ".mp4")
            if let duration = try? await AVURLAsset(url: result.file).load(.duration), duration.isNumeric {
                result.durationMs = Int(duration.seconds * 1000)
            }
        default:
            result = PreparedAttachment(file: file, kind: .document, mimeType: mime, fileName: file.lastPathComponent)
        }
        let size = WhatsAppFiles.size(result.file)
        guard size > 0 else { throw AttachmentError.unreadable }
        guard size <= WhatsApp.maxUploadBytes else { throw AttachmentError.tooLarge }
        return result
    }

    static func prepare(_ image: UIImage) async throws -> PreparedAttachment {
        let file = WhatsAppFiles.newTemp("jpg")
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw AttachmentError.unreadable }
        try data.write(to: file)
        return try await prepare(file)
    }

    /// Re-encoding also drops the metadata, including where the photo was taken.
    private static func jpeg(_ file: URL, name: String) throws -> PreparedAttachment {
        guard var image = downsample(file, maxEdge: maxEdge) else { throw AttachmentError.unreadable }
        if ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            image = onWhite(image) ?? image
        }
        let out = WhatsAppFiles.newTemp("jpg")
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw AttachmentError.unreadable }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw AttachmentError.unreadable }
        return PreparedAttachment(file: out, kind: .image, mimeType: "image/jpeg", fileName: name + ".jpg")
    }

    private static func onWhite(_ image: CGImage) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(rect)
            UIImage(cgImage: image).draw(in: rect)
        }.cgImage
    }

    /// Never loads the full bitmap, a photo from the customer can be huge.
    static func downsample(_ file: URL, maxEdge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ] as CFDictionary)
    }

    /// nil = could not convert; the original goes up and the server converts it.
    private static func exportVideo(_ file: URL) async -> URL? {
        let asset = AVURLAsset(url: file)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return nil }
        let out = WhatsAppFiles.newTemp("mp4")
        export.outputURL = out
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.metadataItemFilter = .forSharing()
        await export.export()
        return export.status == .completed ? out : nil
    }
}

// MARK: - Thumbnails

/// Small decoded images for the bubbles, in memory only.
enum WhatsAppThumbnails {
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 150
        return cache
    }()

    static func clear() { cache.removeAllObjects() }

    static func cached(_ file: URL) -> UIImage? { cache.object(forKey: file as NSURL) }

    static func load(_ file: URL, maxEdge: Int = 800) async -> UIImage? {
        if let hit = cached(file) { return hit }
        let isVideo = UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) ?? false
        let image: CGImage? = await Task.detached(priority: .userInitiated) {
            guard isVideo else { return WhatsAppAttachments.downsample(file, maxEdge: maxEdge) }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
            return try? await generator.image(at: .zero).image
        }.value
        guard let image else { return nil }
        let result = UIImage(cgImage: image)
        cache.setObject(result, forKey: file as NSURL)
        return result
    }
}
