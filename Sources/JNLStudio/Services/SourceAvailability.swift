import Dispatch
import Foundation
import JNLCore

/// How the store asks for originals. Every call may stall on a sleeping disk
/// or a share that has gone, so whole libraries are only asked off the main
/// actor.
package struct SourceProbe: Sendable {
    package var exists: @Sendable (URL) -> Bool
    package var identity: @Sendable (FilmAsset) -> PreviewSourceIdentity?

    package init(
        exists: @escaping @Sendable (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        identity: @escaping @Sendable (FilmAsset) -> PreviewSourceIdentity? = { PreviewSourceIdentity($0) }
    ) {
        self.exists = exists
        self.identity = identity
    }
}

/// What one look at all originals found.
struct SourceAnswers: Sendable {
    var available: [URL: Bool] = [:]
    var identities: [UUID: PreviewSourceIdentity] = [:]

    /// Each folder is asked once. Nothing below one that is gone is touched.
    init(_ assets: [FilmAsset], identifying: Bool, probe: SourceProbe) {
        var folders: [URL: Bool] = [:]
        available.reserveCapacity(assets.count)
        for asset in assets {
            // Virtual copies share the file; each has an identity of its own.
            let known = available[asset.url]
            if known == false || (known == true && !identifying) { continue }
            let folder = asset.url.deletingLastPathComponent()
            let isReachable = folders[folder] ?? probe.exists(folder)
            folders[folder] = isReachable
            guard isReachable else {
                available[asset.url] = false
                continue
            }
            // One call tells both.
            if identifying, let identity = probe.identity(asset) {
                identities[asset.id] = identity
                available[asset.url] = true
            } else if known == nil {
                available[asset.url] = probe.exists(asset.url)
            }
        }
    }

    /// On a thread of its own: one that never comes back must not take a place
    /// in the pool all tasks share.
    static func look(at assets: [FilmAsset], identifying: Bool, probe: SourceProbe) async -> SourceAnswers {
        await withCheckedContinuation { continuation in
            DispatchQueue(label: "JNL.sources", qos: .utility).async {
                continuation.resume(returning: SourceAnswers(assets, identifying: identifying, probe: probe))
            }
        }
    }
}

/// The last known answers, and the one check that may be running.
struct SourceCheckState {
    var task: Task<Void, Never>?
    /// Asked for while one was running. It follows, once.
    var isWanted = false
    /// Its answers are out of date once everything was forgotten.
    var isObsolete = false
    /// Looked at, or changed, by a command meanwhile; that is newer.
    var overtaken: Set<URL> = []
}

package extension LibraryStore {
    /// A previous positive probe can outlive the volume. A failed decoder
    /// alone cannot tell a missing original from a damaged but present scan.
    internal func readFailure(_ error: Error, for asset: FilmAsset) async -> StudioMessage {
        let revision = sourceAvailabilityRevision
        let answers = await SourceAnswers.look(at: [asset], identifying: false, probe: platform.sourceProbe)
        guard answers.available[asset.url] == false else { return .failure(error) }
        if !Task.isCancelled, revision == sourceAvailabilityRevision, asset.url == self.asset(id: asset.id)?.url {
            refreshSourceAvailability(of: [asset])
            sourceAvailability[asset.url] = false
        }
        return StudioMessage("studio.originalOffline", "“%@”已离线。请重新连接或重新定位原片后重试。", asset.filename)
    }

    /// The answers so far stay until the new ones are complete. An original
    /// nobody has looked at yet counts as present.
    func checkSources() {
        guard sourceCheck.task == nil else { return sourceCheck.isWanted = true }
        let assets = rolls.flatMap(\.assets)
        guard !assets.isEmpty else { return }
        let probe = platform.sourceProbe, identifying = thumbnailsOnDemand
        sourceCheck.isObsolete = false
        sourceCheck.overtaken = []
        sourceCheck.task = Task { [weak self] in
            let answers = await SourceAnswers.look(at: assets, identifying: identifying, probe: probe)
            guard let self else { return }
            sourceCheck.task = nil
            if !sourceCheck.isObsolete { take(answers) }
            if sourceCheck.isWanted {
                sourceCheck.isWanted = false
                checkSources()
            }
        }
    }

    /// A quick disk answers before the first photo is chosen, so nothing is
    /// drawn twice. A slow one does not hold up the window.
    internal func checkSourcesAtLaunch(patience: Duration = .milliseconds(300)) async {
        checkSources()
        let limit = ContinuousClock.now + patience
        while sourceCheck.task != nil, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Looks at these files now if nobody has. For commands about to read them.
    internal func settleSources(of assets: [FilmAsset]) {
        guard isAwaitingSources else { return }
        var found = SourceAnswers([], identifying: false, probe: platform.sourceProbe)
        for asset in assets where sourceAvailability[asset.url] == nil && found.available[asset.url] == nil {
            found.available[asset.url] = platform.sourceProbe.exists(asset.url)
        }
        guard !found.available.isEmpty else { return }
        take(found)
        sourceCheck.overtaken.formUnion(found.available.keys)
    }

    internal var isAwaitingSources: Bool { sourceCheck.task != nil && !sourceCheck.isObsolete }

    private func take(_ answers: SourceAnswers) {
        var hasMoved = false, isRedrawn = false
        for (url, available) in answers.available where !sourceCheck.overtaken.contains(url) {
            if (sourceAvailability[url] ?? true) != available { hasMoved = true }
            sourceAvailability[url] = available
        }
        for (id, identity) in answers.identities
        where !sourceCheck.overtaken.contains(identity.url) && renderSources[id] != identity {
            renderSources[id] = identity
            isRedrawn = true
        }
        // The same answers as before reach nobody.
        guard hasMoved || isRedrawn else { return }
        sourceAvailabilityRevision &+= 1
        if hasMoved { invalidateVisibleAssets() }
        if hasMoved, answers.available.values.contains(false) {
            scheduleRenamedFolderSearch()
        } else if hasMoved {
            cancelRenamedFolderSearch()
        }
    }
}
