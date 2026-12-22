import Foundation
import UniformTypeIdentifiers

/// The kinds of files that can be added to an entry: any image or video the
/// system knows, and the audio formats every supported system can play.
nonisolated enum MediaTypes {
    static let audioExtensions = ["m4a", "mp3", "wav", "aac", "aif", "aiff", "aifc", "caf", "flac"]

    /// For the file pickers.
    static let addable: [UTType] = [.image, .movie] + audioExtensions.compactMap { UTType(filenameExtension: $0) }

    static func isAddable(_ type: UTType) -> Bool { addable.contains { type.conforms(to: $0) } }

    /// Any audio file, including ones that can't be added from the app: an entry
    /// that links to one still shows it as audio, not as a broken photo.
    static func isAudio(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) ?? false
    }
}
