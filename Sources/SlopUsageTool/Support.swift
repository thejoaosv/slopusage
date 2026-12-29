import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What `Stats/Core` gets from the app on a Mac: here, problems go to standard error, where systemd keeps them.
enum AppLog {
    enum Category {
        case cache
    }

    static func warn(_ category: Category, _ message: String) {
        FileHandle.standardError.write(Data("slopusage: \(message)\n".utf8))
    }
}

extension Error {
    var logDescription: String { localizedDescription }
}

enum Download {
    @Sendable static func data(from url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }
}
