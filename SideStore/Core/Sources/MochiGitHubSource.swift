//
//  MochiGitHubSource.swift
//  MochiLoad
//
//  Lets a GitHub repo be a source, like Feather: paste "github.com/owner/repo" (or just
//  "owner/repo") and MochiLoad finds its apps.
//   1. If the repo has a source file (source.json, apps.json, ...) that is used as-is.
//   2. Otherwise every release with an .ipa becomes an app version. The bundle ID and version
//      are read from the .ipa itself, so updates are detected and installs verify correctly.
//

import Foundation

enum MochiGitHubSourceError: LocalizedError
{
    case noApps(String)
    case notFound(String)
    case rateLimited

    var errorDescription: String? {
        switch self
        {
        case .noApps(let repo): return String(format: NSLocalizedString("%@ has no apps yet. Publish a release with an .ipa file attached.", comment: ""), repo)
        case .notFound(let repo): return String(format: NSLocalizedString("Couldn't find the GitHub repo %@. Check the spelling and that it's public.", comment: ""), repo)
        case .rateLimited: return NSLocalizedString("GitHub is busy right now. Try again in a few minutes.", comment: "")
        }
    }
}

enum MochiGitHubSource
{
    struct Repo: Equatable
    {
        var owner: String
        var name: String

        var fullName: String { "\(self.owner)/\(self.name)" }
        var webURL: URL { URL(string: "https://github.com/\(self.owner)/\(self.name)")! }
    }

    private static let sourceFileNames = ["source.json", "apps.json", "altstore.json", "sidestore.json", "repo.json", "feather.json"]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// The repo for a github.com URL (any page inside it), or nil.
    static func repo(from url: URL) -> Repo?
    {
        guard let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        var name = parts[1]
        if name.lowercased().hasSuffix(".git") { name.removeLast(4) }
        guard !parts[0].isEmpty, !name.isEmpty else { return nil }
        return Repo(owner: parts[0], name: name)
    }

    /// Turns whatever was typed ("owner/repo", "github.com/owner/repo/releases", a source URL)
    /// into the URL to add. GitHub repos become "https://github.com/owner/repo".
    static func sourceURL(fromInput input: String) -> URL?
    {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // "owner/repo"
        let shortPattern = #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#
        if text.range(of: shortPattern, options: .regularExpression) != nil, !text.contains(".json")
        {
            text = "https://github.com/" + text
        }

        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "https://" + text }
        guard let url = URL(string: text), url.host != nil else { return nil }

        if let repo = self.repo(from: url) { return repo.webURL }
        return url
    }

    // MARK: - Building the source

    /// Data for FetchSourceOperation: a normal source JSON for this repo.
    static func sourceData(for repo: Repo) async throws -> (Data, URLResponse)
    {
        // 1. A source file in the repo.
        for fileName in self.sourceFileNames
        {
            guard let url = URL(string: "https://raw.githubusercontent.com/\(repo.owner)/\(repo.name)/HEAD/\(fileName)") else { continue }
            var request = URLRequest(url: url)
            request.setValue("MochiLoad", forHTTPHeaderField: "User-Agent")
            guard let result = try? await self.session.data(for: request),
                  (result.1 as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
                  json["apps"] is [Any], json["name"] is String
            else { continue }
            return result
        }

        // 2. Releases.
        let data = try await self.sourceFromReleases(repo)
        let response = HTTPURLResponse(url: repo.webURL, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (data, response)
    }

    private struct Release: Decodable
    {
        struct Asset: Decodable
        {
            var name: String
            var size: Int64
            var browser_download_url: URL
        }
        var tag_name: String
        var name: String?
        var body: String?
        var draft: Bool
        var prerelease: Bool
        var published_at: String?
        var assets: [Asset]
    }

    private struct RepoInfo: Decodable
    {
        var description: String?
        var owner: Owner
        struct Owner: Decodable { var login: String; var avatar_url: URL? }
    }

    private static func apiData(_ path: String) async throws -> Data
    {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(path)")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MochiLoad", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await self.session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0
        {
        case 200: return data
        case 404: throw MochiGitHubSourceError.notFound(path.components(separatedBy: "/").prefix(2).joined(separator: "/"))
        case 403, 429: throw MochiGitHubSourceError.rateLimited
        default: throw URLError(.badServerResponse)
        }
    }

    private static func sourceFromReleases(_ repo: Repo) async throws -> Data
    {
        var repoInfo: RepoInfo?
        if let repoData = try? await self.apiData(repo.fullName)
        {
            repoInfo = try? JSONDecoder().decode(RepoInfo.self, from: repoData)
        }
        let releasesData = try await self.apiData("\(repo.fullName)/releases?per_page=20")
        let releases = try JSONDecoder().decode([Release].self, from: releasesData)

        // Newest first; only the last few releases are read to keep it quick.
        let published = releases.filter { !$0.draft }.sorted { ($0.published_at ?? "") > ($1.published_at ?? "") }

        struct Found { var info: MochiIPAPeek.Info; var release: Release; var asset: Release.Asset }
        var found: [Found] = []
        var peeked = 0
        for release in published
        {
            for asset in release.assets where asset.name.lowercased().hasSuffix(".ipa")
            {
                guard peeked < 12 else { break }
                peeked += 1
                if let info = try? await MochiIPAPeek.info(for: asset.browser_download_url, size: asset.size)
                {
                    found.append(Found(info: info, release: release, asset: asset))
                }
            }
        }

        guard !found.isEmpty else { throw MochiGitHubSourceError.noApps(repo.fullName) }

        let iconURL = (repoInfo?.owner.avatar_url ?? URL(string: "https://github.com/\(repo.owner).png")!).absoluteString
        var apps: [[String: Any]] = []
        var order: [String] = []
        var versionsByApp: [String: [[String: Any]]] = [:]
        var infoByApp: [String: MochiIPAPeek.Info] = [:]

        for item in found
        {
            let bundleID = item.info.bundleIdentifier
            if versionsByApp[bundleID] == nil { order.append(bundleID); infoByApp[bundleID] = item.info }
            var notes = (item.release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if notes.isEmpty { notes = item.release.name ?? item.release.tag_name }
            var version: [String: Any] = [
                "version": item.info.version,
                "buildVersion": item.info.buildVersion,
                "date": item.release.published_at ?? ISO8601DateFormatter().string(from: Date()),
                "localizedDescription": String(notes.prefix(4000)),
                "downloadURL": item.asset.browser_download_url.absoluteString,
                "size": item.asset.size,
            ]
            if let minOS = item.info.minOSVersion { version["minOSVersion"] = minOS }
            versionsByApp[bundleID, default: []].append(version)
        }

        for bundleID in order
        {
            guard let info = infoByApp[bundleID], let versions = versionsByApp[bundleID] else { continue }
            var app: [String: Any] = [
                "name": info.name,
                "bundleIdentifier": bundleID,
                "developerName": repoInfo?.owner.login ?? repo.owner,
                "localizedDescription": repoInfo?.description ?? String(format: NSLocalizedString("From %@ on GitHub.", comment: ""), repo.fullName),
                "iconURL": iconURL,
                "versions": versions,
            ]
            if !info.privacy.isEmpty
            {
                app["appPermissions"] = ["entitlements": [], "privacy": info.privacy]
            }
            apps.append(app)
        }

        let source: [String: Any] = [
            "name": repo.name,
            "identifier": "com.github.\(repo.owner).\(repo.name)".lowercased(),
            "iconURL": iconURL,
            "website": repo.webURL.absoluteString,
            "apps": apps,
            "news": [],
        ]
        return try JSONSerialization.data(withJSONObject: source)
    }
}
