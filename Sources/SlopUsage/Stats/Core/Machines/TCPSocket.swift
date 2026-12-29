import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import WinSDK
#endif

/// The few blocking IPv4 socket calls `MachineServer` needs, the same on macOS, Linux and Windows.
struct TCPSocket: Sendable {
    #if os(Windows)
    typealias Handle = SOCKET
    private static let invalid = INVALID_SOCKET
    private static let isStarted: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()
    #else
    typealias Handle = Int32
    private static let invalid: Int32 = -1
    #endif

    private let handle: Handle

    private static func open() -> Handle {
        #if os(Windows)
        guard isStarted else { return invalid }
        return socket(AF_INET, SOCK_STREAM, 0)
        #elseif canImport(Glibc)
        return socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        return socket(AF_INET, SOCK_STREAM, 0)
        #endif
    }

    /// Nil when `address` isn't on this machine right now or the port is taken.
    static func listen(address: String, port: UInt16) -> TCPSocket? {
        let bytes = address.split(separator: ".").compactMap { UInt8($0) }
        guard bytes.count == 4 else { return nil }
        let handle = open()
        guard handle != invalid else { return nil }
        let result = TCPSocket(handle: handle)
        #if os(Windows)
        // On Windows, reusing an address would let another program take over the port.
        result.set(~SO_REUSEADDR, Int32(1)) // SO_EXCLUSIVEADDRUSE, a macro Swift can't import.
        #else
        result.set(SO_REUSEADDR, Int32(1))
        #endif

        var local = sockaddr_in()
        #if canImport(Darwin)
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        local.sin_family = numericCast(AF_INET)
        local.sin_port = port.bigEndian
        withUnsafeMutableBytes(of: &local.sin_addr) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, numericCast(MemoryLayout<sockaddr_in>.size)) }
        }
        #if os(Windows)
        let isListening = bound == 0 && WinSDK.listen(handle, 16) == 0
        #elseif canImport(Darwin)
        let isListening = bound == 0 && Darwin.listen(handle, 16) == 0
        #elseif canImport(Glibc)
        let isListening = bound == 0 && Glibc.listen(handle, 16) == 0
        #else
        let isListening = bound == 0 && Musl.listen(handle, 16) == 0
        #endif
        guard isListening else {
            result.close()
            return nil
        }
        return result
    }

    /// Waits for a connection. Nil once the socket is closed. `peer` is `ip:port`.
    func accept() -> (connection: TCPSocket, peer: String)? {
        var remote = sockaddr_in()
        var size = numericCast(MemoryLayout<sockaddr_in>.size) as socklen_t
        let accepted = withUnsafeMutablePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                #if os(Windows)
                WinSDK.accept(handle, pointer, &size)
                #elseif canImport(Darwin)
                Darwin.accept(handle, pointer, &size)
                #elseif canImport(Glibc)
                Glibc.accept(handle, pointer, &size)
                #else
                Musl.accept(handle, pointer, &size)
                #endif
            }
        }
        guard accepted != Self.invalid else { return nil }
        let connection = TCPSocket(handle: accepted)
        connection.limitWaits()
        let ip = withUnsafeBytes(of: &remote.sin_addr) { $0.prefix(4).map(String.init).joined(separator: ".") }
        return (connection, "\(ip):\(UInt16(bigEndian: remote.sin_port))")
    }

    /// Empty at the end of the stream, after a wait of ten seconds, or on an error.
    func receive(upTo count: Int) -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        #if os(Windows)
        let read = Int(recv(handle, &buffer, Int32(count), 0))
        #else
        let read = recv(handle, &buffer, count, 0)
        #endif
        return read > 0 ? Data(buffer[..<read]) : Data()
    }

    func send(_ data: Data) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let start = bytes.baseAddress! + sent
                #if os(Windows)
                let count = Int(WinSDK.send(handle, start.assumingMemoryBound(to: CChar.self), Int32(min(bytes.count - sent, 1 << 20)), 0))
                #elseif canImport(Darwin)
                let count = Darwin.send(handle, start, bytes.count - sent, 0)
                #elseif canImport(Glibc)
                let count = Glibc.send(handle, start, bytes.count - sent, Int32(MSG_NOSIGNAL))
                #else
                let count = Musl.send(handle, start, bytes.count - sent, Int32(MSG_NOSIGNAL))
                #endif
                guard count > 0 else { return }
                sent += count
            }
        }
    }

    /// Also wakes a thread waiting in `accept`.
    func close() {
        #if os(Windows)
        closesocket(handle)
        #else
        shutdown(handle, numericCast(SHUT_RDWR))
        #if canImport(Darwin)
        Darwin.close(handle)
        #elseif canImport(Glibc)
        Glibc.close(handle)
        #else
        Musl.close(handle)
        #endif
        #endif
    }

    /// A client that stops reading or writing can't hold the server up for more than ten seconds.
    private func limitWaits() {
        #if os(Windows)
        set(SO_RCVTIMEO, Int32(10_000))
        set(SO_SNDTIMEO, Int32(10_000))
        #else
        set(SO_RCVTIMEO, timeval(tv_sec: 10, tv_usec: 0))
        set(SO_SNDTIMEO, timeval(tv_sec: 10, tv_usec: 0))
        #endif
        #if canImport(Darwin)
        set(SO_NOSIGPIPE, Int32(1))
        #endif
    }

    private func set<Value>(_ option: Int32, _ value: Value) {
        withUnsafeBytes(of: value) { bytes in
            #if os(Windows)
            _ = setsockopt(handle, SOL_SOCKET, option, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(bytes.count))
            #else
            _ = setsockopt(handle, SOL_SOCKET, option, bytes.baseAddress!, socklen_t(bytes.count))
            #endif
        }
    }
}
