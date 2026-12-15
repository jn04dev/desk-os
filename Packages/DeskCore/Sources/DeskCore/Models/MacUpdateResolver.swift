import Foundation

/// What the running app needs to judge a candidate release.
public struct MacUpdateCheckContext: Sendable, Equatable {
    public let installedVersion: String
    public let installedBuild: Int
    public let hostOSVersion: String
    public let trustedPublicKeysById: [String: String]
    public let feed: MacRemoteUpdateFeed?

    public init(
        installedVersion: String,
        installedBuild: Int,
        hostOSVersion: String,
        trustedPublicKeysById: [String: String],
        feed: MacRemoteUpdateFeed?
    ) {
        self.installedVersion = installedVersion
        self.installedBuild = installedBuild
        self.hostOSVersion = hostOSVersion
        self.trustedPublicKeysById = trustedPublicKeysById
        self.feed = feed
    }
}

/// Result of checking one source.
public enum MacUpdateSourceOutcome: Sendable, Equatable {
    /// A verified, newer, OS-compatible release.
    case release(MacReleaseInfo)
    /// The source answered and has nothing newer (including an unpublished remote feed).
    case noUpdate
    /// The source offered a newer release that failed verification.
    case rejected(String)
    /// The source could not be reached or answered with an unexpected error.
    case unreachable(String)
}

/// Final answer of a dual-source update check.
public enum MacUpdateResolution: Sendable, Equatable {
    case available(MacReleaseInfo, source: MacUpdateSource)
    case upToDate
    case failed(String)
}

/// Fail-closed arbitration between the paired Desk Server (schema v1) and the public signed feed (schema v2).
public enum MacUpdateResolver {
    /// Evaluates a Desk Server `/api/releases/mac/latest` response.
    public static func evaluateDeskServer(
        _ response: MacReleaseResponse,
        context: MacUpdateCheckContext
    ) -> MacUpdateSourceOutcome {
        guard response.available, let release = response.release else { return .noUpdate }
        return evaluate(release, from: .deskServer, context: context)
    }

    /// Evaluates the remote feed fetch result.
    public static func evaluateRemoteFeed(
        _ result: MacRemoteManifestFetchResult,
        context: MacUpdateCheckContext
    ) -> MacUpdateSourceOutcome {
        switch result {
        case .notPublished:
            return .noUpdate
        case .manifest(let data):
            do {
                let release = try MacReleaseManifestVerifier.decodeRemoteManifest(from: data)
                return evaluate(release, from: .remoteFeed, context: context)
            } catch {
                return .rejected(error.localizedDescription)
            }
        }
    }

    /// Releases that are not newer or not compatible are `.noUpdate` without signature checks (so stale or
    /// foreign manifests never alarm the user); anything newer must pass full source-specific verification.
    static func evaluate(
        _ release: MacReleaseInfo,
        from source: MacUpdateSource,
        context: MacUpdateCheckContext
    ) -> MacUpdateSourceOutcome {
        guard release.isNewer(thanVersion: context.installedVersion, build: context.installedBuild),
              release.isCompatibleWithOSVersion(context.hostOSVersion)
        else {
            return .noUpdate
        }
        guard release.normalizedSHA256 != nil,
              release.sizeBytes > 0,
              release.sizeBytes <= MacReleaseManifestVerifier.maxAllowedZipBytes
        else {
            return .rejected("Update manifest metadata failed validation.")
        }
        do {
            try MacReleaseManifestVerifier.verify(
                release: release,
                from: source,
                feed: context.feed,
                trustedPublicKeysById: context.trustedPublicKeysById
            )
            return .release(release)
        } catch {
            return .rejected(error.localizedDescription)
        }
    }

    /// Combines per-source outcomes (`nil` = source not attempted).
    ///
    /// 1. If both sources offer a verified release, the strictly newer `(version, build)` wins; ties go to
    ///    the Desk Server.
    /// 2. With no candidate, a rejected (tampered or invalid) newer release is reported as a failure.
    /// 3. Otherwise any source that answered cleanly means up to date; failure only if every source failed.
    public static func resolve(
        deskServer: MacUpdateSourceOutcome?,
        remoteFeed: MacUpdateSourceOutcome?
    ) -> MacUpdateResolution {
        let local: MacReleaseInfo? = if case .release(let r) = deskServer { r } else { nil }
        let remote: MacReleaseInfo? = if case .release(let r) = remoteFeed { r } else { nil }

        switch (local, remote) {
        case let (local?, remote?):
            return isStrictlyNewer(remote, than: local)
                ? .available(remote, source: .remoteFeed)
                : .available(local, source: .deskServer)
        case let (local?, nil):
            return .available(local, source: .deskServer)
        case let (nil, remote?):
            return .available(remote, source: .remoteFeed)
        case (nil, nil):
            break
        }

        for outcome in [deskServer, remoteFeed] {
            if case .rejected(let message) = outcome { return .failed(message) }
        }
        for outcome in [deskServer, remoteFeed] {
            if case .noUpdate = outcome { return .upToDate }
        }
        for outcome in [deskServer, remoteFeed] {
            if case .unreachable(let message) = outcome { return .failed(message) }
        }
        return .failed("No update source is available. Pair with Desk Server or enable the release feed.")
    }

    /// Checks both sources concurrently (`nil` closure = source skipped) and resolves the result.
    public static func resolve(
        deskServerFetch: (@Sendable () async throws -> MacReleaseResponse)?,
        remoteFeedFetch: (@Sendable () async throws -> MacRemoteManifestFetchResult)?,
        context: MacUpdateCheckContext
    ) async -> MacUpdateResolution {
        async let local = deskServerOutcome(deskServerFetch, context: context)
        async let remote = remoteFeedOutcome(remoteFeedFetch, context: context)
        return resolve(deskServer: await local, remoteFeed: await remote)
    }

    private static func deskServerOutcome(
        _ fetch: (@Sendable () async throws -> MacReleaseResponse)?,
        context: MacUpdateCheckContext
    ) async -> MacUpdateSourceOutcome? {
        guard let fetch else { return nil }
        do {
            return evaluateDeskServer(try await fetch(), context: context)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    private static func remoteFeedOutcome(
        _ fetch: (@Sendable () async throws -> MacRemoteManifestFetchResult)?,
        context: MacUpdateCheckContext
    ) async -> MacUpdateSourceOutcome? {
        guard let fetch else { return nil }
        do {
            return evaluateRemoteFeed(try await fetch(), context: context)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    /// True iff `candidate` has a strictly greater `(version, build)` than `baseline`. Fails closed (`false`).
    static func isStrictlyNewer(_ candidate: MacReleaseInfo, than baseline: MacReleaseInfo) -> Bool {
        guard let cmp = MacReleaseInfo.compareVersions(candidate.version, baseline.version) else { return false }
        if cmp != 0 { return cmp > 0 }
        return candidate.build > baseline.build
    }
}
