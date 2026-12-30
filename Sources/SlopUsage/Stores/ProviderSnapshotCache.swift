import Foundation

struct ProviderSnapshotCache {
    private struct Payload: Codable {
        var snapshots: [String: ProviderSnapshot]
    }

    private static let storageKey = "slopusage.providerSnapshots.v12"
    private static let codecLock = NSLock()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    let userDefaults: UserDefaults

    func load(for providers: [Provider]) -> [String: ProviderSnapshot] {
        let snapshots = load()
        return providers.reduce(into: [:]) { result, provider in
            guard !provider.needsAntigravitySignIn, let snapshot = snapshots[provider.id],
                  snapshot.antigravityProfileID == provider.antigravityProfileID else { return }
            result[provider.id] = snapshot
        }
    }

    func load() -> [String: ProviderSnapshot] {
        guard let data = userDefaults.data(forKey: Self.storageKey) else { return [:] }
        do {
            Self.codecLock.lock()
            defer { Self.codecLock.unlock() }
            return try Self.decoder.decode(Payload.self, from: data).snapshots
        } catch {
            AppLog.warn(.cache, "cache decode failed, dropping stored snapshots: \(error.logDescription)")
            return [:]
        }
    }

    func save(_ snapshots: [String: ProviderSnapshot]) {
        do {
            Self.codecLock.lock()
            let data = try Self.encoder.encode(Payload(snapshots: snapshots))
            Self.codecLock.unlock()
            userDefaults.set(data, forKey: Self.storageKey)
        } catch {
            AppLog.warn(.cache, "encode failed, snapshot not persisted: \(error.logDescription)")
        }
    }
}
