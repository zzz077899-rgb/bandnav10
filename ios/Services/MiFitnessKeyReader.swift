import Foundation

/// Reads Xiaomi pairing metadata (`encryptKey`, MAC address, device name) from a
/// user-selected `Mi Fitness` folder in the iOS Files app.
/// Read-only: never modifies files, never persists keys, never transmits keys externally.
enum MiFitnessKeyReader {
    private static let bookmarkDefaultsKey = "mi_fitness_folder_bookmark"
    private static let manualKeyDefaultsKey = "navil_manual_auth_key_hex"

    static func saveManualKey(_ rawHex: String) -> BandPairingInfo? {
        let cleaned = rawHex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { $0.isHexDigit }
        guard cleaned.count == 32 else { return nil }
        UserDefaults.standard.set(cleaned, forKey: manualKeyDefaultsKey)
        return BandPairingInfo(
            deviceName: "Xiaomi Smart Band 10",
            macAddress: nil,
            hasEncryptKey: true,
            encryptKeyHex: cleaned,
            encryptKeyPreview: "已儲存",
            sourceFile: "已儲存的金鑰"
        )
    }

    static func loadManualKey() -> BandPairingInfo? {
        guard let key = UserDefaults.standard.string(forKey: manualKeyDefaultsKey), key.count == 32 else {
            return nil
        }
        return BandPairingInfo(
            deviceName: "Xiaomi Smart Band 10",
            macAddress: nil,
            hasEncryptKey: true,
            encryptKeyHex: key,
            encryptKeyPreview: "已儲存",
            sourceFile: "已儲存的金鑰"
        )
    }

    static func clearManualKey() {
        UserDefaults.standard.removeObject(forKey: manualKeyDefaultsKey)
    }

    struct ScanError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Saves a security-scoped bookmark to the user-selected `Mi Fitness` folder
    /// (does NOT store the encryptKey itself — re-reads cleanly each connection).
    static func saveFolderBookmark(for url: URL) {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        if let bookmark = try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            UserDefaults.standard.set(bookmark, forKey: bookmarkDefaultsKey)
        }
    }

    static func resolveSavedFolderURL() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkDefaultsKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        if isStale {
            saveFolderBookmark(for: url)
        }
        return url
    }

    static func clearSavedFolderBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkDefaultsKey)
    }

    static func scanFolder(url: URL) throws -> BandPairingInfo {
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer {
            if accessGranted {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            throw ScanError(message: "Cannot open the Mi Fitness folder.")
        }

        let skippedExtensions = Set([
            "jpg", "jpeg", "png", "gif", "webp", "heic", "mp4", "mov", "mp3", "aac", "wav",
            "zip", "gz", "rpk", "ttf", "otf", "pdf", "lottie", "svga"
        ])
        var files: [(url: URL, modified: Date, size: Int)] = []
        var notes: [String] = []
        // Names can hold account numbers, so long digit runs are masked before they reach the log.
        func label(_ url: URL) -> String {
            url.lastPathComponent.replacingOccurrences(of: #"\d{5,}"#, with: "#", options: .regularExpression)
        }
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values?.isRegularFile == true, !skippedExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
            let size = values?.fileSize ?? 0
            guard size > 0 else { continue }
            guard size <= 96 * 1024 * 1024 else {
                notes.append("太大沒讀：\(label(fileURL))（\(size / 1_048_576) MB）")
                continue
            }
            files.append((fileURL, values?.contentModificationDate ?? .distantPast, size))
        }

        // Newest first: the current band's key is the one written last.
        var finder = KeyCandidateFinder()
        for (index, file) in files.sorted(by: { $0.modified > $1.modified }).enumerated() {
            autoreleasepool {
                guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else {
                    notes.append("讀不到：\(label(file.url))")
                    return
                }
                let before = finder.count
                finder.scan(data, source: label(file.url))
                if index < 12 {
                    let minutes = Int(Date().timeIntervalSince(file.modified) / 60)
                    notes.append("\(label(file.url))，\(minutes) 分鐘前更新，\(file.size / 1024) KB，\(finder.count - before) 組")
                }
            }
        }

        let keys = finder.keys
        guard let first = keys.first else {
            throw ScanError(message: "資料夾裡找不到金鑰（檢查了 \(files.count) 個檔案）。請確認選的是小米運動健康的整個資料夾。")
        }
        saveFolderBookmark(for: url)
        return BandPairingInfo(
            deviceName: "Xiaomi Smart Band 10",
            macAddress: nil,
            hasEncryptKey: true,
            encryptKeyHex: first,
            encryptKeyPreview: "找到 \(keys.count) 組候選",
            sourceFile: "\(files.count) 個檔案",
            candidateKeys: keys,
            candidateSources: finder.sources,
            scanNotes: notes
        )
    }
}
