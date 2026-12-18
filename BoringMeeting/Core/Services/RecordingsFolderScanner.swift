import Foundation
import AVFoundation

nonisolated struct FileInfo: Equatable {
    let name: String
    let bytes: Int64
}

nonisolated struct RecordingFolderInfo: Equatable {
    let name: String
    let url: URL
    let files: [FileInfo]
    let totalBytes: Int64
    let newestModification: Date
    /// Max duration of readable .caf/.m4a files; nil if none is readable.
    let audioSeconds: Double?
    /// True if the folder holds anything beyond mic/system/mixed.caf that is empty, header-only or readable audio
    /// (subdirectories, symlinks, other files, large unreadable audio files). Such folders are never deleted outright.
    var hasUnaccountedData: Bool = false
}

nonisolated enum RecordingsFolderScanner {

    /// Real `recording_*` directories directly under `root` (symlinks and stray files ignored), sorted by name.
    static func scan(root: URL) -> [RecordingFolderInfo] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }

        return names.sorted().compactMap { name -> RecordingFolderInfo? in
            guard name.hasPrefix("recording_") else { return nil }
            let url = root.appendingPathComponent(name, isDirectory: true)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  (attrs[.type] as? FileAttributeType) == .typeDirectory else { return nil }

            var newest = (attrs[.modificationDate] as? Date) ?? .distantPast
            var files: [FileInfo] = []
            var total: Int64 = 0
            var audioSeconds: Double?
            var unaccounted = false
            let knownNames: Set<String> = ["mic.caf", "system.caf", "mixed.caf"]

            for fileName in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() {
                let fileURL = url.appendingPathComponent(fileName)
                guard let fileAttrs = try? fm.attributesOfItem(atPath: fileURL.path),
                      (fileAttrs[.type] as? FileAttributeType) == .typeRegular else {
                    unaccounted = true
                    continue
                }
                let bytes = (fileAttrs[.size] as? NSNumber)?.int64Value ?? 0
                files.append(FileInfo(name: fileName, bytes: bytes))
                total += bytes
                if let date = fileAttrs[.modificationDate] as? Date, date > newest { newest = date }

                let ext = fileURL.pathExtension.lowercased()
                var fileSeconds: Double?
                if ext == "caf" || ext == "m4a" {
                    fileSeconds = duration(of: fileURL)
                    if let seconds = fileSeconds { audioSeconds = max(audioSeconds ?? 0, seconds) }
                }
                if !knownNames.contains(fileName)
                    || (fileSeconds == nil && bytes > RecordingFolderPolicy.headerOnlyBytes) {
                    unaccounted = true
                }
            }

            return RecordingFolderInfo(
                name: name,
                url: url,
                files: files,
                totalBytes: total,
                newestModification: newest,
                audioSeconds: audioSeconds,
                hasUnaccountedData: unaccounted
            )
        }
    }

    /// Size of every regular file in the whole tree under `root`.
    static func totalBytes(root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return 0 }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            if Task.isCancelled { return total }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    private static func duration(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }
}
