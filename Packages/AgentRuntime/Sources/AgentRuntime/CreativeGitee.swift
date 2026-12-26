import Foundation

/// Reads Gitee's public repository metadata and file tree. File entries are
/// discovery candidates, never cached assets or proof of original authorship.
enum CreativeGitee {
    static func repository(_ url: URL) -> String? {
        guard CreativeAssetOrigin.mainlandAllowed(url), url.host == "gitee.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2,
              !["api", "explore", "search", "organizations", "enterprises", "dashboard", "help", "login"].contains(parts[0]),
              !["projects", "repos", "starred", "stared_projects", "followers"].contains(parts[1]),
              parts.prefix(2).allSatisfy({ $0.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$"#, options: .regularExpression) != nil }),
              parts.count == 2 || ["blob", "tree", "raw"].contains(parts[2]) else { return nil }
        return parts.prefix(2).joined(separator: "/")
    }

    static func discover(_ repo: String, query: String, kind: String, count: Int) async throws -> [JSONValue] {
        guard let url = URL(string: "https://gitee.com/" + repo), repository(url) == repo else { return [] }
        let http = CreativeAssetHTTP()
        let base = URL(string: "https://gitee.com/api/v5/repos/" + repo)!
        let (metadata, _) = try await http.get(base, limit: 128_000, accept: "application/json", international: false, timeout: 8)
        guard let info = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
              let branch = info["default_branch"] as? String, !branch.isEmpty,
              info["fork"] as? Bool == false,
              let canonical = info["full_name"] as? String,
              let canonicalURL = URL(string: "https://gitee.com/" + canonical),
              repository(canonicalURL) == canonical else { return [] }
        let treeBase = URL(string: "https://gitee.com/api/v5/repos/" + canonical)!
            .appendingPathComponent("git/trees").appendingPathComponent(branch)
        var treeURL = URLComponents(url: treeBase, resolvingAgainstBaseURL: false)!
        treeURL.queryItems = [.init(name: "recursive", value: "1")]
        let (tree, _) = try await http.get(treeURL.url!, limit: 4_000_000, accept: "application/json", international: false, timeout: 8)
        return try parse(metadata: metadata, tree: tree, query: query, kind: kind, count: count)
    }

    static func parse(metadata: Data, tree: Data, query: String, kind: String, count: Int) throws -> [JSONValue] {
        guard let info = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
              info["fork"] as? Bool == false,
              let name = info["full_name"] as? String,
              let repo = URL(string: "https://gitee.com/" + name), repository(repo) == name,
              let branch = info["default_branch"] as? String, !branch.isEmpty,
              let license = info["license"] as? String, !license.isEmpty, license != "NOASSERTION",
              let index = try JSONSerialization.jsonObject(with: tree) as? [String: Any],
              let entries = index["tree"] as? [[String: Any]] else { return [] }
        func validPath(_ path: String) -> Bool {
            !path.isEmpty && path.count <= 900 && !path.contains("\\") &&
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }
        guard validPath(branch) else { return [] }
        func fileURL(_ mode: String, _ path: String) -> URL {
            repo.appendingPathComponent(mode).appendingPathComponent(branch).appendingPathComponent(path)
        }
        let licensePath = entries.compactMap { $0["path"] as? String }.first {
            validPath($0) && !$0.contains("/") &&
            ["LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING"].contains($0)
        }
        guard let licensePath else { return [] }
        let extensions: Set<String> = kind == "model3d" ? ["glb"] : ["png", "jpg", "jpeg", "webp"]
        let tokens = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
        let matches = entries.compactMap { entry -> (path: String, size: Int, score: Int)? in
            guard entry["type"] as? String == "blob", entry["mode"] as? String != "120000",
                  let path = entry["path"] as? String, validPath(path),
                  extensions.contains((path as NSString).pathExtension.lowercased()),
                  let size = entry["size"] as? Int, size > 0, size <= CreativeAssetFormat.maxBytes else { return nil }
            let normalized = path.lowercased()
            // A project license cannot confer rights on its bundled dependencies.
            let components = Set(normalized.split(separator: "/").map(String.init))
            guard components.isDisjoint(with: ["node_modules", "vendor", "third_party", "third-party", "lib", "libs", "dependencies", "external"]) else { return nil }
            let score = tokens.reduce(0) { $0 + (normalized.contains($1) ? 1 : 0) }
            guard tokens.isEmpty || score > 0 else { return nil }
            return (path, size, score)
        }.sorted { a, b in
            a.score == b.score ? a.path < b.path : a.score > b.score
        }
        return matches.prefix(max(0, min(10, count))).map { file in
            .object([
                "title": .string((file.path as NSString).lastPathComponent),
                "path": .string(file.path), "sourceURL": .string(fileURL("blob", file.path).absoluteString),
                "url": .string(fileURL("raw", file.path).absoluteString),
                "repositoryURL": .string(repo.absoluteString), "credit": .string(name),
                "license": .string(license), "licenseURL": .string(fileURL("blob", licensePath).absoluteString),
                "licenseStatus": .string("repository_license_only_asset_rights_unverified"),
                "provenanceStatus": .string("original_asset_author_unverified"),
                "bytes": .number(Double(file.size)), "ready": .bool(false), "downloaded": .bool(false),
                "candidateType": .string("file"), "provider": .string("Gitee")
            ])
        }
    }
}
