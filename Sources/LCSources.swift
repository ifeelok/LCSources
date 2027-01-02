import Combine
import Foundation
import ObjectiveC
import SwiftUI
import UIKit

// MARK: - Entry points called from Bootstrap.m

@_cdecl("LCSourcesTabViewController")
public func lcSourcesTabViewController() -> UIViewController {
    MainActor.assumeIsolated {
        let vc = UIHostingController(rootView: SourcesView())
        vc.view.accessibilityIdentifier = "LCSourcesTab"
        return vc
    }
}

// MARK: - Models

struct InstalledApp: Hashable {
    var bundleID: String
    var name: String
    var version: String?
    var build: String?
}

struct SourceVersion: Hashable, Codable {
    var version: String
    var build: String?
    var downloadURL: URL
    var notes: String?
    var date: String?
    var size: Int64?
    var minOSVersion: String?
}

struct AppUpdate: Identifiable, Hashable {
    var installed: InstalledApp
    var latest: SourceVersion
    var sourceName: String
    var iconURL: URL?
    var developerName: String?
    var subtitle: String?
    var appDescription: String?
    var detailURL: URL?
    var id: String { installed.bundleID }
}

// MARK: - Version comparison

enum VersionCompare {
    /// Some sources put a commit hash (40 hex chars) in the version
    /// field instead of a version number. Those cannot be compared
    /// meaningfully and always look "newer", so they are ignored.
    /// Everything else that looks like a version is accepted:
    /// 1.2.3, 1.0, 2026.12.30, 1.0-beta1, 1.0b1, 3, 20261230.
    static func isVersionLike(_ version: String) -> Bool {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           text.dropFirst().first?.isNumber == true {
            text = String(text.dropFirst())
        }
        guard text.first?.isNumber == true,
              text.allSatisfy({ $0.isLetter || $0.isNumber || ".-_+".contains($0) })
        else { return false }
        // A lone hex string with letters is a hash, not a version:
        // ff3aa2a66a032d2e7e26528b16dde3ed03d8a2a9, deadbeef1234.
        let isHex = text.allSatisfy { $0.isHexDigit }
        if isHex, text.contains(where: { $0.isLetter }), text.count >= 7 {
            return false
        }
        if text.contains(".") {
            // First segment must be numeric: 1.0b1, 2026.12.30, 1.0-rc.2
            let first = text.split(separator: ".").first ?? ""
            return !first.isEmpty && first.allSatisfy { $0.isNumber }
        }
        // Single segment: pure number (3, 20261230) or number with a
        // short suffix (1b, 2rc1). Longer letter mixes are hashes/ids.
        let pattern = #"^\d+([a-zA-Z]{1,3}\d*)?$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func isNewer(_ candidate: SourceVersion, than installed: InstalledApp) -> Bool {
        guard isVersionLike(candidate.version) else { return false }
        guard let current = installed.version, !current.isEmpty else { return false }
        let byVersion = compare(current, candidate.version)
        if byVersion != .orderedSame { return byVersion == .orderedAscending }
        // Same marketing version: a higher build still counts as an update.
        guard let newBuild = candidate.build, let oldBuild = installed.build else { return false }
        return compare(oldBuild, newBuild) == .orderedAscending
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = segments(lhs), b = segments(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : "0"
            let y = i < b.count ? b[i] : "0"
            if x == y { continue }
            if let xi = Int(x), let yi = Int(y) {
                return xi < yi ? .orderedAscending : .orderedDescending
            }
            return x < y ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    private static func segments(_ version: String) -> [String] {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           text.dropFirst().first?.isNumber == true {
            text = String(text.dropFirst())
        }
        return text.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" })
            .map(String.init)
    }
}

// MARK: - LiveContainer discovery (official Add-on channel + fallbacks)

enum LCDiscovery {
    /// Installed guest apps via LCUITweakHelper.apps()/hiddenApps()
    /// (LC nightly 2026-12-27+). Nil when the channel is unavailable.
    @MainActor
    static func officialInstalledApps() -> [InstalledApp]? {
        guard let cls = NSClassFromString("LCUITweakHelper") else { return nil }
        typealias Fn = @convention(c) (AnyClass, Selector) -> NSArray
        var models: [AnyObject] = []
        for name in ["apps", "hiddenApps"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(cls, selector) else { return nil }
            let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            models += fn(cls, selector) as [AnyObject]
        }
        var result: [InstalledApp] = []
        for model in models {
            guard let info = model.value(forKey: "appInfo") as? NSObject,
                  let bundleID = stringValue(info, "bundleIdentifier"),
                  !bundleID.isEmpty else { continue }
            let bundlePath = stringValue(info, "bundlePath") ?? ""
            var build: String?
            if !bundlePath.isEmpty,
               let plist = NSDictionary(contentsOfFile: bundlePath + "/Info.plist") {
                build = plist["CFBundleVersion"] as? String
            }
            result.append(InstalledApp(
                bundleID: bundleID,
                name: stringValue(info, "displayName") ?? bundleID,
                version: stringValue(info, "version"),
                build: build))
        }
        return result
    }

    private static func stringValue(_ object: NSObject, _ selectorName: String) -> String? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    /// Fallback: scan Documents/Applications for .app bundles.
    static func scannedInstalledApps() -> [InstalledApp] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let appsDir = docs?.appendingPathComponent("Applications"),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: appsDir, includingPropertiesForKeys: nil) else { return [] }
        var result: [InstalledApp] = []
        for entry in entries where entry.pathExtension == "app" {
            guard let plist = NSDictionary(
                contentsOf: entry.appendingPathComponent("Info.plist")),
                  let bundleID = plist["CFBundleIdentifier"] as? String else { continue }
            result.append(InstalledApp(
                bundleID: bundleID,
                name: (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String) ?? bundleID,
                version: plist["CFBundleShortVersionString"] as? String,
                build: plist["CFBundleVersion"] as? String))
        }
        return result
    }

    /// Source URLs the user added in LiveContainer itself.
    static func sourceURLs() -> [URL] {
        let raw = UserDefaults.standard.array(forKey: "LCAltStoreSourceURLs") ?? []
        var urls: [URL] = []
        for item in raw {
            if let string = item as? String, let url = URL(string: string) {
                urls.append(url)
            } else if let dict = item as? [String: Any],
                      let string = dict["url"] as? String ?? dict["sourceURL"] as? String,
                      let url = URL(string: string) {
                urls.append(url)
            }
        }
        return urls
    }
}

// MARK: - AltStore source parsing

struct SourceApp: Codable {
    var bundleID: String
    var name: String
    var iconURL: URL?
    var latest: SourceVersion
    var developerName: String?
    var subtitle: String?
    var appDescription: String?
    var detailURL: URL?
    var screenshots: [URL]?
}

enum SourceFetcher {
    static func fetch(_ url: URL) async throws -> (name: String, apps: [SourceApp]) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("LCAppUpdates/0.1", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw URLError(.cannotParseResponse) }
        let sourceName = root["name"] as? String ?? url.host ?? "Source"
        var apps: [SourceApp] = []
        for rawApp in root["apps"] as? [[String: Any]] ?? [] {
            guard let bundleID = rawApp["bundleIdentifier"] as? String,
                  let latest = latestVersion(of: rawApp, base: url) else { continue }
            // Detail page: explicit website if the source provides
            // one, otherwise derive the GitHub repo from the IPA
            // download URL (…/owner/repo/releases/download/…).
            // Never fall back to the source JSON address.
            var detail: URL?
            let parts = latest.downloadURL.pathComponents
                .filter { $0 != "/" }
            if latest.downloadURL.host == "github.com", parts.count >= 2 {
                detail = URL(string:
                    "https://github.com/\(parts[0])/\(parts[1])")
            } else {
                detail = ["website", "url", "homepage", "detailURL"]
                    .compactMap { (rawApp[$0] as? String).flatMap(URL.init(string:)) }
                    .first
            }
            apps.append(SourceApp(
                bundleID: bundleID,
                name: rawApp["name"] as? String ?? bundleID,
                iconURL: (rawApp["iconURL"] as? String).flatMap(URL.init(string:)),
                latest: latest,
                developerName: rawApp["developerName"] as? String,
                subtitle: rawApp["subtitle"] as? String,
                appDescription: rawApp["localizedDescription"] as? String,
                detailURL: detail,
                screenshots: Self.screenshotURLs(of: rawApp)))
        }
        return (sourceName, apps)
    }

    private static func screenshotURLs(of app: [String: Any]) -> [URL]? {
        var urls: [URL] = []
        for key in ["screenshotURLs", "screenshots"] {
            for entry in app[key] as? [Any] ?? [] {
                if let string = entry as? String,
                   let url = URL(string: string) {
                    urls.append(url)
                } else if let dict = entry as? [String: Any],
                          let string = dict["imageURL"] as? String
                              ?? dict["url"] as? String,
                          let url = URL(string: string) {
                    urls.append(url)
                }
            }
        }
        return urls.isEmpty ? nil : urls
    }

    private static func latestVersion(of app: [String: Any], base: URL) -> SourceVersion? {
        var versions: [SourceVersion] = []
        for raw in app["versions"] as? [[String: Any]] ?? [] {
            guard let version = raw["version"] as? String,
                  VersionCompare.isVersionLike(version),
                  let download = (raw["downloadURL"] as? String).flatMap({ URL(string: $0, relativeTo: base)?.absoluteURL })
            else { continue }
            versions.append(SourceVersion(
                version: version,
                build: raw["buildVersion"] as? String,
                downloadURL: download,
                notes: raw["localizedDescription"] as? String,
                date: raw["date"] as? String,
                size: (raw["size"] as? NSNumber)?.int64Value,
                minOSVersion: raw["minOSVersion"] as? String))
        }
        if versions.isEmpty,
           let version = app["version"] as? String,
           VersionCompare.isVersionLike(version),
           let download = (app["downloadURL"] as? String).flatMap({ URL(string: $0, relativeTo: base)?.absoluteURL }) {
            versions.append(SourceVersion(
                version: version,
                build: app["buildVersion"] as? String,
                downloadURL: download,
                notes: app["versionDescription"] as? String,
                date: app["versionDate"] as? String,
                size: (app["size"] as? NSNumber)?.int64Value,
                minOSVersion: app["minOSVersion"] as? String))
        }
        // Sources list newest first, but do not trust the order.
        return versions.max {
            let byVersion = VersionCompare.compare($0.version, $1.version)
            if byVersion != .orderedSame { return byVersion == .orderedAscending }
            return VersionCompare.compare($0.build ?? "0", $1.build ?? "0") == .orderedAscending
        }
    }
}


// MARK: - Downloader with progress

final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    private var continuation: CheckedContinuation<URL, Error>?
    private var progressHandler: ((Double) -> Void)?
    private var destinationName = "update.ipa"
    private lazy var session = URLSession(
        configuration: .default, delegate: self, delegateQueue: nil)

    func download(_ url: URL, suggestedName: String,
                  progress: @escaping (Double) -> Void) async throws -> URL {
        destinationName = suggestedName
        progressHandler = progress
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progressHandler?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCAppUpdates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent(destinationName)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume(returning: destination)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let continuation else { return }
        continuation.resume(throwing: error)
        self.continuation = nil
    }
}

// MARK: - Catalog state

struct CatalogApp: Identifiable, Hashable, Codable {
    var app: SourceApp
    var sourceName: String
    var sourceURL: String?
    var installedVersion: String?
    var id: String { app.bundleID + "|" + sourceName }
    var hasUpdate: Bool {
        guard let installedVersion else { return false }
        let local = InstalledApp(bundleID: app.bundleID, name: app.name,
                                 version: installedVersion, build: nil)
        return VersionCompare.isNewer(app.latest, than: local)
    }
}

extension SourceApp: Hashable {
    static func == (lhs: SourceApp, rhs: SourceApp) -> Bool {
        lhs.bundleID == rhs.bundleID && lhs.latest == rhs.latest
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(bundleID)
        hasher.combine(latest.version)
    }
}

@MainActor
final class CatalogState: ObservableObject {
    static let shared = CatalogState()
    static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
    @Published var apps: [CatalogApp] = []
    @Published var sourceNames: [String] = []
    @Published var isLoading = false
    @Published var cacheChecked = false

    init() {
        // Warm the cache as soon as the plugin loads, so the
        // first visit to the Sources tab shows the list at once.
        Task { await loadCacheIfNeeded() }
    }
    @Published var failedCount = 0
    @Published var message: String?
    @Published var progress: [String: Double] = [:]
    @Published var remarks: [String: String] =
        UserDefaults.standard.dictionary(forKey: "LCSources.remarks")
            as? [String: String] ?? [:]
    @Published var sourceHealth: [String: String] =
        UserDefaults.standard.dictionary(forKey: "LCSources.health")
            as? [String: String] ?? [:]
    @Published var queuedIDs: [String] = []
    private var installQueue: [CatalogApp] = []
    private var downloading = false

    /// Remark if set, else the source's own name.
    func displayName(for item: CatalogApp) -> String {
        if let url = item.sourceURL, let remark = remarks[url],
           !remark.isEmpty { return remark }
        return item.sourceName
    }
    func displayName(forSourceName name: String) -> String {
        if let item = apps.first(where: { $0.sourceName == name }) {
            return displayName(for: item)
        }
        return name
    }
    func setRemark(_ remark: String, for url: URL) {
        let trimmed = remark.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            remarks.removeValue(forKey: url.absoluteString)
        } else {
            remarks[url.absoluteString] = trimmed
        }
        UserDefaults.standard.set(remarks, forKey: "LCSources.remarks")
    }
    private var lastLoad: Date?

    private var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("LCSourcesCache.json")
    }

    /// Show the last fetched catalog instantly, then refresh.
    /// Decoding happens off the main thread so tapping the tab
    /// never blocks on it.
    func loadCacheIfNeeded() async {
        guard apps.isEmpty else { return }
        let url = cacheURL
        let cached = await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: url)).flatMap {
                try? JSONDecoder().decode([CatalogApp].self, from: $0)
            }
        }.value
        cacheChecked = true
        guard let cached, !cached.isEmpty, apps.isEmpty else { return }
        apps = cached.sorted {
            ($0.app.latest.date ?? "") > ($1.app.latest.date ?? "")
        }
        var seen: [String] = []
        for item in cached where !seen.contains(item.sourceName) {
            seen.append(item.sourceName)
        }
        sourceNames = seen
    }

    private func saveCache() {
        // Slim cache: list fields only. Long descriptions,
        // release notes and screenshots refill on refresh,
        // so cold-start decoding stays fast.
        let slim = apps.map { item -> CatalogApp in
            var copy = item
            copy.app.appDescription = nil
            copy.app.screenshots = nil
            copy.app.latest.notes = nil
            return copy
        }
        if let data = try? JSONEncoder().encode(slim) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    func loadIfStale() async {
        await loadCacheIfNeeded()
        if let lastLoad, Date().timeIntervalSince(lastLoad) < 30 * 60,
           !apps.isEmpty { return }
        await load()
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false; lastLoad = Date() }
        let urls = LCDiscovery.sourceURLs()
        let installed = Dictionary(
            (LCDiscovery.officialInstalledApps()
                ?? LCDiscovery.scannedInstalledApps())
                .map { ($0.bundleID, $0.version) },
            uniquingKeysWith: { first, _ in first })
        var collected: [CatalogApp] = []
        var nameByURL: [String: String] = [:]
        var failed = 0
        let stamp = DateFormatter.localizedString(
            from: Date(), dateStyle: .none, timeStyle: .short)
        await withTaskGroup(
            of: (URL, String, [SourceApp])?.self) { group in
            for url in urls {
                group.addTask {
                    guard let (name, apps) =
                        try? await SourceFetcher.fetch(url)
                    else { return nil }
                    return (url, name, apps)
                }
            }
            for await result in group {
                guard let (url, name, sourceApps) = result else {
                    failed += 1
                    continue
                }
                nameByURL[url.absoluteString] = name
                sourceHealth[url.absoluteString] =
                    "正常 · \(sourceApps.count) 个应用 · \(stamp)"
                for app in sourceApps {
                    collected.append(CatalogApp(
                        app: app, sourceName: name,
                        sourceURL: url.absoluteString,
                        installedVersion: installed[app.bundleID] ?? nil))
                }
            }
        }
        for url in urls where nameByURL[url.absoluteString] == nil {
            sourceHealth[url.absoluteString] = "拉取失败 · \(stamp)"
        }
        UserDefaults.standard.set(sourceHealth,
                                  forKey: "LCSources.health")
        // Keep LC's source order (user-arranged), not alphabetical.
        var names: [String] = []
        for url in urls {
            if let name = nameByURL[url.absoluteString],
               !names.contains(name) { names.append(name) }
        }
        // Same app in several sources: keep the newest version only.
        var best: [String: CatalogApp] = [:]
        for item in collected {
            if let existing = best[item.app.bundleID] {
                let order = VersionCompare.compare(
                    item.app.latest.version, existing.app.latest.version)
                if order == .orderedDescending { best[item.app.bundleID] = item }
            } else {
                best[item.app.bundleID] = item
            }
        }
        // Only replace what is on screen when the fetch produced
        // something; a total network failure keeps the cache.
        if !best.isEmpty {
            apps = Array(best.values).sorted {
                ($0.app.latest.date ?? "") > ($1.app.latest.date ?? "")
            }
            sourceNames = names
            saveCache()
        }
        failedCount = failed
    }

    // MARK: Source management (writes LC's own source list)

    @Published var sourceURLs: [URL] = []
    @Published var sourceDisplayNames: [String: String] = [:]

    func refreshSourceURLs() {
        sourceURLs = LCDiscovery.sourceURLs()
        Task {
            for url in sourceURLs
            where sourceDisplayNames[url.absoluteString] == nil {
                if let (name, _) = try? await SourceFetcher.fetch(url) {
                    sourceDisplayNames[url.absoluteString] = name
                }
            }
        }
    }

    func addSource(_ text: String) async -> Bool {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.contains("://") { candidate = "https://" + candidate }
        guard let url = URL(string: candidate),
              url.host != nil else { return false }
        // Validate it really is an AltStore source before saving.
        guard (try? await SourceFetcher.fetch(url)) != nil else {
            return false
        }
        var raw = UserDefaults.standard
            .array(forKey: "LCAltStoreSourceURLs") ?? []
        let exists = LCDiscovery.sourceURLs().contains(url)
        if !exists {
            if raw.first is [String: Any] {
                raw.append(["url": url.absoluteString])
            } else {
                raw.append(url.absoluteString)
            }
            UserDefaults.standard.set(raw, forKey: "LCAltStoreSourceURLs")
        }
        refreshSourceURLs()
        await load()
        return true
    }

    func moveSources(from: IndexSet, to: Int) {
        sourceURLs.move(fromOffsets: from, toOffset: to)
        let raw = UserDefaults.standard
            .array(forKey: "LCAltStoreSourceURLs") ?? []
        let dictFormat = raw.first is [String: Any]
        let rebuilt: [Any] = sourceURLs.map {
            dictFormat ? ["url": $0.absoluteString] as [String: Any]
                : $0.absoluteString as Any
        }
        UserDefaults.standard.set(rebuilt,
                                  forKey: "LCAltStoreSourceURLs")
        Task { await load() }
    }

    func removeSource(_ url: URL) {
        var raw = UserDefaults.standard
            .array(forKey: "LCAltStoreSourceURLs") ?? []
        raw.removeAll { item in
            if let string = item as? String {
                return URL(string: string) == url
            }
            if let dict = item as? [String: Any],
               let string = dict["url"] as? String
                ?? dict["sourceURL"] as? String {
                return URL(string: string) == url
            }
            return false
        }
        UserDefaults.standard.set(raw, forKey: "LCAltStoreSourceURLs")
        refreshSourceURLs()
        Task { await load() }
    }

    // MARK: Self update (GitHub Releases)

    @Published var latestPluginVersion: String?
    @Published var pluginUpdateURL: URL?
    @Published var updatingPlugin = false

    private var didAutoCheck = false

    func checkPluginUpdate(force: Bool = false, manual: Bool = false) async {
        // Automatic check runs once per LC launch (first visit
        // to the Sources tab); manual taps always check.
        if !manual {
            guard !didAutoCheck else { return }
            didAutoCheck = true
        }
        // Use the releases/latest redirect instead of the GitHub
        // API: no unauthenticated rate limit (60/hour/IP) to hit.
        guard let url = URL(string:
            "https://github.com/ifeelok/LCSources/releases/latest")
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await URLSession.shared
                .data(for: request),
              let finalURL = response.url,
              let tag = finalURL.pathComponents.last,
              tag.hasPrefix("v") else {
            if manual { message = "检查更新失败，请稍后再试" }
            return
        }
        let version = String(tag.dropFirst())
        guard VersionCompare.compare(version, lcSourcesVersion)
                == .orderedDescending else {
            if manual { message = "已是最新版 v\(lcSourcesVersion)" }
            return
        }
        latestPluginVersion = version
        pluginUpdateURL = URL(string:
            "https://github.com/ifeelok/LCSources/releases/download/"
            + "\(tag)/LCSources.dylib")
        if manual {
            message = "发现新版 v\(version)，点顶部横幅更新"
        }
    }

    func updatePlugin() {
        guard let pluginUpdateURL, !updatingPlugin else { return }
        updatingPlugin = true
        Task {
            defer { updatingPlugin = false }
            do {
                let (file, _) = try await URLSession.shared
                    .download(from: pluginUpdateURL)
                let data = try Data(contentsOf: file)
                let ownPath = String(cString: lcSourcesOwnPath())
                try data.write(to: URL(fileURLWithPath: ownPath),
                               options: .atomic)
                latestPluginVersion = nil
                message = "已更新到最新版。请在插件管理里重新签名 LCSources，然后彻底退出并重开 LiveContainer 生效。"
            } catch {
                message = "插件更新失败：\(error.localizedDescription)"
            }
        }
    }

    func install(_ item: CatalogApp) {
        let key = item.id
        guard progress[key] == nil, !queuedIDs.contains(key)
        else { return }
        installQueue.append(item)
        queuedIDs = installQueue.map(\.id)
        processQueue()
    }

    func cancelQueued(_ item: CatalogApp) {
        installQueue.removeAll { $0.id == item.id }
        queuedIDs = installQueue.map(\.id)
    }

    private func processQueue() {
        guard !downloading, !installQueue.isEmpty else { return }
        downloading = true
        let item = installQueue.removeFirst()
        queuedIDs = installQueue.map(\.id)
        let key = item.id
        progress[key] = 0
        Task {
            do {
                let file = try await Downloader.shared.download(
                    item.app.latest.downloadURL,
                    suggestedName: item.app.name + ".ipa"
                ) { value in
                    Task { @MainActor in self.progress[key] = value }
                }
                progress[key] = nil
                handOff(file)
            } catch {
                progress[key] = nil
                message = "下载失败：\(error.localizedDescription)"
            }
            downloading = false
            processQueue()
        }
    }

    private func handOff(_ fileURL: URL) {
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "install"
        components.queryItems = [
            URLQueryItem(name: "url", value: fileURL.absoluteString)]
        guard let url = components.url else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            if !ok {
                Task { @MainActor in
                    self?.message = "无法调起 LiveContainer 安装流程。"
                }
            }
        }
    }
}

let lcSourcesVersion = "0.4.3"

@_silgen_name("LCSourcesOwnPath")
func lcSourcesOwnPath() -> UnsafePointer<CChar>

// MARK: - UI

struct SourcesView: View {
    @ObservedObject private var state = CatalogState.shared
    @State private var query = ""
    @State private var selectedSource: String?
    @State private var sortByDate = true
    @State private var detail: CatalogApp?
    @State private var managingSources = false
    @State private var showChips = false
    @State private var visibleCount = 12

    private var filtered: [CatalogApp] {
        var list = state.apps
        if let selectedSource {
            list = list.filter { $0.sourceName == selectedSource }
        }
        if !query.isEmpty {
            list = list.filter {
                $0.app.name.localizedCaseInsensitiveContains(query)
                    || ($0.app.subtitle ?? "")
                        .localizedCaseInsensitiveContains(query)
                    || $0.app.bundleID
                        .localizedCaseInsensitiveContains(query)
            }
        }
        // Default order is pre-sorted when data lands; only
        // name sorting pays the sort cost, on demand.
        if sortByDate { return list }
        return list.sorted {
            $0.app.name.localizedStandardCompare($1.app.name)
                == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let newVersion = state.latestPluginVersion {
                        HStack {
                            Image(systemName: "arrow.up.circle.fill")
                            Text("LCSources v\(newVersion) 可用")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button(state.updatingPlugin ? "更新中…" : "更新") {
                                state.updatePlugin()
                            }
                            .font(.subheadline.weight(.semibold))
                            .disabled(state.updatingPlugin)
                        }
                        .padding(12)
                        .background(Color.accentColor.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 14))
                    }
                    if showChips {
                        chips
                    } else {
                        Color.clear.frame(height: 32)
                    }
                    if (state.isLoading || !state.cacheChecked)
                        && state.apps.isEmpty {
                        ProgressView("正在拉取软件源…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else if filtered.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("没有应用").font(.headline)
                            Text(state.apps.isEmpty
                                ? "先在 LiveContainer 里添加软件源，再下拉刷新。"
                                : "换个关键词或源试试。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(filtered.prefix(visibleCount))) { item in
                                card(item)
                                    .onAppear {
                                        if item.id == filtered.prefix(visibleCount).last?.id,
                                           visibleCount < filtered.count {
                                            visibleCount += 24
                                        }
                                    }
                            }
                        }
                        .onChange(of: query) { _ in visibleCount = 12 }
                        .onChange(of: selectedSource) { _ in visibleCount = 12 }

                    }
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .background(Color(.systemGroupedBackground))
            .simultaneousGesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        guard value.startLocation.y > 150 else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > 50, abs(dx) > abs(dy) * 1.5
                        else { return }
                        switchSource(forward: dx < 0)
                    })
            .navigationTitle("源")
            .searchable(text: $query, prompt: "搜索应用")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.refreshSourceURLs()
                        managingSources = true
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("排序", selection: $sortByDate) {
                            Text("最近更新").tag(true)
                            Text("名称").tag(false)
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
            }
            .refreshable { await state.load() }
            .task { await state.loadIfStale() }
            .task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                showChips = true
            }
            .onAppear { Task { await state.checkPluginUpdate(force: true) } }
            .sheet(item: $detail) { item in
                DetailView(item: item)
            }
            .sheet(isPresented: $managingSources) {
                ManageSourcesView()
            }
            .alert("提示", isPresented: Binding(
                get: { state.message != nil },
                set: { if !$0 { state.message = nil } })
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(state.message ?? "")
            }
        }
    }

    /// Swipe left/right cycles through 全部 + each source.
    private func switchSource(forward: Bool) {
        let options: [String?] = [nil] + state.sourceNames.map { $0 }
        guard options.count > 1 else { return }
        let current = options.firstIndex(of: selectedSource) ?? 0
        let next = (current + (forward ? 1 : -1) + options.count)
            % options.count
        withAnimation { selectedSource = options[next] }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(title: "全部", selected: selectedSource == nil) {
                        selectedSource = nil
                    }
                    .id("__all__")
                    ForEach(state.sourceNames, id: \.self) { name in
                        chip(title: state.displayName(forSourceName: name),
                             selected: selectedSource == name) {
                            selectedSource = name
                        }
                        .id(name)
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: selectedSource) { _ in
                withAnimation {
                    proxy.scrollTo(selectedSource ?? "__all__",
                                   anchor: .center)
                }
            }
        }
    }

    private func chip(title: String, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(selected ? Color.accentColor
                            : Color(.secondarySystemGroupedBackground),
                            in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        Text("LCSources v\(lcSourcesVersion) · \(filtered.count) 个应用 · \(state.sourceNames.count) 个源"
             + (state.failedCount > 0
                ? " · \(state.failedCount) 个源拉取失败" : ""))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                Task { await state.checkPluginUpdate(force: true, manual: true) }
            }
    }

    /// Deterministic pastel tile with the app's initial, shown
    /// while the icon downloads (and if it never does).
    private func iconPlaceholder(_ name: String) -> some View {
        let hue = Double(abs(name.hashValue) % 360) / 360.0
        return RoundedRectangle(cornerRadius: 14)
            .fill(LinearGradient(
                colors: [Color(hue: hue, saturation: 0.45, brightness: 0.75),
                         Color(hue: hue, saturation: 0.65, brightness: 0.55)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                Text(String(name.prefix(1)).uppercased())
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9)))
    }

    private func card(_ item: CatalogApp) -> some View {
        HStack(spacing: 14) {
            AsyncImage(url: item.app.iconURL,
                       transaction: Transaction(animation: nil)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    iconPlaceholder(item.app.name)
                }
            }
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if item.hasUpdate {
                        badge("可更新", color: .orange)
                    } else if item.installedVersion != nil {
                        badge("已安装", color: .green)
                    }
                }
                if let subtitle = item.app.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(metaLine(item))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()
            installButton(item)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { detail = item }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func metaLine(_ item: CatalogApp) -> String {
        var parts = ["v\(item.app.latest.version)",
                     state.displayName(for: item)]
        if let date = item.app.latest.date, !date.isEmpty {
            parts.append(String(date.prefix(10)))
        }
        if let size = item.app.latest.size, size > 0 {
            parts.append(CatalogState.byteFormatter.string(fromByteCount: size))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func installButton(_ item: CatalogApp) -> some View {
        if let position = state.queuedIDs.firstIndex(of: item.id) {
            Button("排队 \(position + 1)") {
                state.cancelQueued(item)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        } else if let value = state.progress[item.id] {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(value, 0.02))
                    .stroke(Color.accentColor,
                            style: StrokeStyle(lineWidth: 3,
                                               lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(value * 100))")
                    .font(.caption2.weight(.semibold))
            }
            .frame(width: 36, height: 36)
        } else {
            Button(item.installedVersion == nil ? "安装"
                   : (item.hasUpdate ? "更新" : "重装")) {
                state.install(item)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)
        }
    }
}

struct DetailView: View {
    let item: CatalogApp
    @ObservedObject private var state = CatalogState.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        AsyncImage(url: item.app.iconURL) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            RoundedRectangle(cornerRadius: 18)
                                .fill(Color.secondary.opacity(0.12))
                        }
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.app.name).font(.title3.weight(.bold))
                            if let developer = item.app.developerName {
                                Text(developer)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Text("v\(item.app.latest.version) · \(state.displayName(for: item))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    Button {
                        state.install(item)
                    } label: {
                        Text(item.installedVersion == nil ? "安装"
                             : (item.hasUpdate ? "更新" : "重新安装"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.accentColor,
                                        in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    if let shots = item.app.screenshots,
                       !shots.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(shots, id: \.absoluteString) { url in
                                    AsyncImage(url: url) { image in
                                        image.resizable()
                                            .scaledToFit()
                                    } placeholder: {
                                        RoundedRectangle(cornerRadius: 14)
                                            .fill(Color.secondary
                                                .opacity(0.12))
                                            .frame(width: 160, height: 320)
                                    }
                                    .frame(height: 320)
                                    .clipShape(RoundedRectangle(
                                        cornerRadius: 14))
                                }
                            }
                        }
                    }
                    if let notes = item.app.latest.notes, !notes.isEmpty {
                        section("更新说明", notes)
                    }
                    if let description = item.app.appDescription,
                       !description.isEmpty {
                        section("简介", description)
                    }
                    section("信息", infoLine)
                    HStack(spacing: 20) {
                        if let detailURL = item.app.detailURL {
                            Link(destination: detailURL) {
                                Label("详情链接", systemImage: "safari")
                            }
                        }
                        Link(destination: item.app.latest.downloadURL) {
                            Label("下载地址", systemImage: "link")
                        }
                    }
                    .font(.subheadline)
                    HStack(spacing: 20) {
                        Button {
                            UIPasteboard.general.string = item.app.bundleID
                        } label: {
                            Label("复制 Bundle ID", systemImage: "doc.on.doc")
                        }
                        if let sourceURL = item.sourceURL {
                            Button {
                                UIPasteboard.general.string = sourceURL
                            } label: {
                                Label("复制源链接", systemImage: "link")
                            }
                        }
                    }
                    .font(.subheadline)
                }
                .padding(20)
            }
            .navigationTitle(item.app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var infoLine: String {
        var parts: [String] = []
        if let build = item.app.latest.build, !build.isEmpty {
            parts.append("Build \(build)")
        }
        if let date = item.app.latest.date, !date.isEmpty {
            parts.append(String(date.prefix(10)))
        }
        if let size = item.app.latest.size, size > 0 {
            parts.append(CatalogState.byteFormatter.string(fromByteCount: size))
        }
        if let minOS = item.app.latest.minOSVersion, !minOS.isEmpty {
            parts.append("iOS \(minOS)+")
        }
        if let installed = item.installedVersion {
            parts.append("已安装 v\(installed)")
        }
        parts.append(item.app.bundleID)
        return parts.joined(separator: " · ")
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            MarkdownView(text: text)
        }
    }
}


struct ManageSourcesView: View {
    @ObservedObject private var state = CatalogState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var newSource = ""
    @State private var adding = false
    @State private var error: String?
    @State private var renaming: URL?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                Section("添加源") {
                    HStack {
                        TextField("源地址（https://…）", text: $newSource)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button(adding ? "验证中…" : "添加") {
                            Task {
                                adding = true
                                let ok = await state.addSource(newSource)
                                adding = false
                                if ok {
                                    newSource = ""
                                    error = nil
                                } else {
                                    error = "无法读取这个源，请检查地址。"
                                }
                            }
                        }
                        .disabled(newSource.isEmpty || adding)
                    }
                    if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section("已添加的源（拖动排序 · 左滑删除/备注）") {
                    ForEach(state.sourceURLs, id: \.absoluteString) { url in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.remarks[url.absoluteString]
                                 ?? state.sourceDisplayNames[url.absoluteString]
                                 ?? url.host ?? url.absoluteString)
                                .font(.body)
                            Text(url.absoluteString)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let health =
                                state.sourceHealth[url.absoluteString] {
                                Text(health)
                                    .font(.caption)
                                    .foregroundStyle(
                                        health.hasPrefix("正常")
                                            ? Color.green : Color.red)
                            }
                        }
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = url.absoluteString
                            } label: {
                                Label("复制源链接", systemImage: "doc.on.doc")
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button("复制链接") {
                                UIPasteboard.general.string = url.absoluteString
                            }
                            .tint(.blue)
                            Button("备注") {
                                renameText =
                                    state.remarks[url.absoluteString] ?? ""
                                renaming = url
                            }
                            .tint(.orange)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                state.removeSource(url)
                            }
                        }
                    }
                    .onMove { from, to in
                        state.moveSources(from: from, to: to)
                    }
                }
            }
            .navigationTitle("管理源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("源备注", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } })) {
                TextField("备注名（留空清除）", text: $renameText)
                Button("保存") {
                    if let renaming {
                        state.setRemark(renameText, for: renaming)
                    }
                    renaming = nil
                }
                Button("取消", role: .cancel) { renaming = nil }
            }
            .onAppear { state.refreshSourceURLs() }
        }
    }
}

// MARK: - Lightweight Markdown rendering for release notes

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    private enum Block {
        case heading(String, Int)
        case paragraph(String)
        case bullet(String)
        case numbered(String, String)
        case quote(String)
        case code(String)
        case divider
        case image(URL)
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var codeLines: [String]?
        func flush() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph = []
            }
        }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = codeLines {
                    result.append(.code(lines.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    flush()
                    codeLines = []
                }
                continue
            }
            if codeLines != nil {
                codeLines?.append(rawLine)
                continue
            }
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("!["),
               let open = line.range(of: "]("),
               line.hasSuffix(")"),
               let url = URL(string: String(
                   line[open.upperBound..<line.index(before: line.endIndex)])) {
                flush(); result.append(.image(url)); continue
            }
            if line == "---" || line == "***" || line == "___" {
                flush(); result.append(.divider); continue
            }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix(while: { $0 == "#" }).count
                let title = line.dropFirst(level)
                    .trimmingCharacters(in: .whitespaces)
                result.append(.heading(title, min(level, 3)))
                continue
            }
            if line.hasPrefix("> ") || line == ">" {
                flush()
                result.append(.quote(String(line.dropFirst(1))
                    .trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ")
                || line.hasPrefix("+ ") {
                flush()
                result.append(.bullet(String(line.dropFirst(2))))
                continue
            }
            if let dot = line.firstIndex(of: "."),
               line[..<dot].allSatisfy(\.isNumber),
               !line[..<dot].isEmpty,
               line[line.index(after: dot)...].hasPrefix(" ") {
                flush()
                result.append(.numbered(
                    String(line[..<dot]),
                    String(line[line.index(dot, offsetBy: 2)...])))
                continue
            }
            // Table rows and anything else: plain paragraph text.
            paragraph.append(line)
        }
        if let lines = codeLines {
            result.append(.code(lines.joined(separator: "\n")))
        }
        flush()
        return result
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let title, let level):
            inline(title)
                .font(level == 1 ? .title3.weight(.bold)
                      : level == 2 ? .headline
                      : .subheadline.weight(.semibold))
                .padding(.top, 4)
        case .paragraph(let body):
            inline(body).font(.subheadline).foregroundStyle(.secondary)
        case .bullet(let body):
            HStack(alignment: .top, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                inline(body).font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .numbered(let number, let body):
            HStack(alignment: .top, spacing: 8) {
                Text("\(number).").foregroundStyle(.secondary)
                inline(body).font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .quote(let body):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 3)
                inline(body).font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .code(let body):
            Text(body)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 8))
        case .divider:
            Divider()
        case .image(let url):
            AsyncImage(url: url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.secondary.opacity(0.1))
                    .frame(height: 160)
                    .overlay(ProgressView())
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    /// Inline formatting (bold, italic, links, code) via the
    /// system Markdown parser; falls back to plain text.
    private func inline(_ string: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: string,
            options: .init(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(string)
    }
}
