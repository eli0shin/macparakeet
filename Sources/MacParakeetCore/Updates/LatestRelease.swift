import Foundation

/// A release's version: `x.y.z`, as the release workflow tags it (`vX.Y.Z`).
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// Reads a version or a tag (`v1.2.3`); nil for anything else
    public init?(_ text: String) {
        var text = Substring(text)
        if text.first == "v" { text = text.dropFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard numbers.count == 3 else { return nil }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

/// Why an update step couldn't be done
public struct UpdateFailure: Error, Equatable, Sendable {
    public let why: String
    /// The request never left the Mac: there's no network, so try again soon, and quietly
    public let offline: Bool

    public init(_ why: String, offline: Bool = false) {
        self.why = why
        self.offline = offline
    }
}

/// GitHub's latest release of MacParakeet, and whether its download and checksum are up yet
public struct LatestRelease: Equatable, Sendable {
    public let version: ReleaseVersion
    public let ready: Bool

    public init(version: ReleaseVersion, ready: Bool) {
        self.version = version
        self.ready = ready
    }

    /// The release's download, as the release workflow publishes it and install.sh looks for it
    public static let downloadName = "MacParakeet.dmg"

    public static func parse(_ json: Data) -> Result<LatestRelease, UpdateFailure> {
        guard let release = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            return .failure(UpdateFailure("GitHub's answer isn't a release"))
        }
        guard let tag = release["tag_name"] as? String else {
            return .failure(UpdateFailure("GitHub's answer has no tag_name"))
        }
        guard let version = ReleaseVersion(tag) else {
            return .failure(UpdateFailure("the release's tag '\(tag)' isn't a version"))
        }
        let assets = (release["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let ready = assets.contains(downloadName) && assets.contains(downloadName + ".sha256")
        return .success(LatestRelease(version: version, ready: ready))
    }
}

/// A failed request for the latest release
public struct ReleaseRequestFailure: Error, Equatable, Sendable {
    public let why: String
    public var offline: Bool
    /// GitHub answered, with this status
    public var httpStatus: Int?

    public init(why: String, offline: Bool = false, httpStatus: Int? = nil) {
        self.why = why
        self.offline = offline
        self.httpStatus = httpStatus
    }
}

/// Reads the latest release from GitHub, with the GitHub CLI's token when it has one, as install.sh
/// does. docs/distribution.md "Updates".
public struct LatestReleaseReader: Sendable {
    public static let releaseURLEnvironmentKey = "MACPARAKEET_RELEASE_URL"
    public static let defaultReleaseURL = "https://api.github.com/repos/eli0shin/macparakeet/releases/latest"

    public typealias Request = @Sendable (_ url: URL, _ token: String?) async -> Result<Data, ReleaseRequestFailure>

    let releaseURL: String
    let token: @Sendable () async -> String?
    let request: Request

    public init(
        releaseURL: String,
        token: @escaping @Sendable () async -> String?,
        request: @escaping Request
    ) {
        self.releaseURL = releaseURL
        self.token = token
        self.request = request
    }

    public static func live(environment: [String: String], userAgent: String) -> LatestReleaseReader {
        let override = environment[releaseURLEnvironmentKey].flatMap { $0.isEmpty ? nil : $0 }
        return LatestReleaseReader(
            releaseURL: override ?? defaultReleaseURL,
            token: { await GitHubToken.read(environment: environment) },
            request: { url, token in await urlSessionRequest(url, token: token, userAgent: userAgent) }
        )
    }

    /// Only GitHub's API gets the token
    static func sendsToken(to releaseURL: String) -> Bool {
        releaseURL.hasPrefix("https://api.github.com/")
    }

    public func latest() async -> Result<LatestRelease, UpdateFailure> {
        guard let url = URL(string: releaseURL) else {
            return .failure(UpdateFailure("'\(releaseURL)' isn't a URL"))
        }
        let token = Self.sendsToken(to: releaseURL) ? await token() : nil
        var result = await request(url, token)
        // A token GitHub refuses (a revoked one, say) is dropped, and the request made once more without it
        if token != nil, case .failure(let failure) = result, failure.httpStatus != nil {
            result = await request(url, nil)
        }
        return
            result
            .mapError {
                UpdateFailure("can't read the latest release from \(releaseURL): \($0.why)", offline: $0.offline)
            }
            .flatMap { LatestRelease.parse($0) }
    }

    /// A request that never left the Mac: no network, no DNS, or nothing answered the connection
    static let offlineErrors: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed,
        .internationalRoamingOff,
    ]

    private static func urlSessionRequest(
        _ url: URL,
        token: String?,
        userAgent: String
    ) async -> Result<Data, ReleaseRequestFailure> {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(
                    ReleaseRequestFailure(why: "GitHub answered \(http.statusCode)", httpStatus: http.statusCode))
            }
            return .success(data)
        } catch let error as URLError {
            return .failure(
                ReleaseRequestFailure(why: error.localizedDescription, offline: offlineErrors.contains(error.code)))
        } catch {
            return .failure(ReleaseRequestFailure(why: error.localizedDescription))
        }
    }
}

/// The GitHub CLI's token, when `gh` is installed and logged in. It's never logged, and goes to no
/// process's arguments and nowhere on disk.
enum GitHubToken {
    static func read(environment: [String: String]) async -> String? {
        guard let gh = findExecutable("gh", environment: environment) else { return nil }
        var environment = environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        guard
            let output = try? await UpdateProcess.run(
                gh, ["auth", "token", "--hostname", "github.com"], environment: environment, timeout: 5),
            output.status == 0
        else { return nil }
        return sanitized(String(decoding: output.stdout, as: UTF8.self))
    }

    /// A token is one word of printable ASCII; anything else is no token
    static func sanitized(_ output: String) -> String? {
        let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let printable = token.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }
        return !token.isEmpty && printable ? token : nil
    }

    /// An app started from Finder or at login gets launchd's PATH, so also look where tools are usually installed
    static func findExecutable(_ name: String, environment: [String: String]) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let usual = [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.nix-profile/bin",
            "/run/current-system/sw/bin", "\(home)/.local/share/mise/shims",
        ]
        return (path + usual)
            .lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
