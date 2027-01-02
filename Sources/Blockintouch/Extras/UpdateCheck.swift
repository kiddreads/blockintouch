// Is there a newer build on Blockintouch's releases page? One request to GitHub that carries nothing
// about the player or the device.

import Foundation

struct AvailableUpdate: Equatable, Sendable {
    var build: Int
    var page: URL
}

enum UpdateCheck {
    static let releasesPage = URL(string: "https://github.com/kiddreads/blockintouch/releases")!
    private static let api = URL(string: "https://api.github.com/repos/kiddreads/blockintouch/releases?per_page=30")!

    /// The newest published "build-N" that has the app attached.
    static func newest(in data: Data) throws -> AvailableUpdate? {
        guard let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw BlockintouchError.message("GitHub’s answer couldn’t be read.")
        }
        return releases.compactMap { release -> AvailableUpdate? in
            guard release["draft"] as? Bool != true, release["prerelease"] as? Bool != true,
                  let tag = release["tag_name"] as? String, tag.hasPrefix("build-"),
                  // "build-94", or "build-94-2" when a run was repeated
                  let build = tag.dropFirst(6).split(separator: "-").first.flatMap({ Int($0) }),
                  let assets = release["assets"] as? [[String: Any]],
                  assets.contains(where: { $0["name"] as? String == "Blockintouch.ipa" && $0["state"] as? String == "uploaded" })
            else { return nil }
            let page = (release["html_url"] as? String).flatMap(URL.init(string:))
            return AvailableUpdate(build: build, page: page?.scheme == "https" && page?.host == "github.com" ? page! : releasesPage)
        }
        .max { $0.build < $1.build }
    }

    /// nil when this is the newest.
    static func newer(than build: Int) async throws -> AvailableUpdate? {
        var request = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BlockintouchError.message("GitHub didn’t answer. Try again later.")
        }
        guard let found = try newest(in: data), found.build > build else { return nil }
        return found
    }
}
