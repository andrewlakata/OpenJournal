import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// A photo or video exported from the Photos picker into a private temp folder,
/// keeping the original filename (e.g. IMG_1234.HEIC) where Photos provides one.
nonisolated struct PickedMediaFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try PickedMediaFile(url: copyToTemp(received.file))
        }
        FileRepresentation(importedContentType: .image) { received in
            try PickedMediaFile(url: copyToTemp(received.file))
        }
    }

    /// The received file is only valid inside the closure, so copy it out.
    private static func copyToTemp(_ file: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "OpenJournal-Photos")
            .appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        return dest
    }
}

enum PhotosImport {
    /// Loads picker items in order. Items that fail are reported, the rest kept.
    static func load(_ items: [PhotosPickerItem]) async -> (files: [URL], failures: Int) {
        var files: [URL] = []
        var failures = 0
        for item in items {
            do {
                if let picked = try await item.loadTransferable(type: PickedMediaFile.self) {
                    files.append(picked.url)
                } else {
                    failures += 1
                }
            } catch {
                failures += 1
            }
        }
        return (files, failures)
    }

    /// Removes the temp copies once they're in the journal.
    static func cleanUp(_ files: [URL]) {
        for f in files { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
    }
}
