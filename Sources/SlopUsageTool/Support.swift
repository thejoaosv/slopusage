import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Download {
    @Sendable static func data(from url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }
}
