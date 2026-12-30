import Foundation
import XCTest
#if canImport(SlopUsage)
@testable import SlopUsage
#else
@testable import SlopUsageTool
#endif

final class SignInShelfTests: XCTestCase {
    private let group = String(repeating: "a", count: 64)
    private let id = String(repeating: "1", count: 64)
    private let other = String(repeating: "2", count: 64)
    private var file = URL(fileURLWithPath: "/")

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/shelf.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func item(_ version: Int64, _ text: String = "x") -> SignInShelf.Item { .init(version: version, box: Data(text.utf8)) }

    private func ask(_ shelf: SignInShelf, _ request: SignInShelf.Request) throws -> SignInShelf.Reply {
        try JSONDecoder().decode(SignInShelf.Reply.self, from: XCTUnwrap(shelf.answer(JSONEncoder().encode(request))))
    }

    func testTheNewestCopyWinsWhoeverBringsIt() throws {
        let shelf = SignInShelf(fileURL: file)
        XCTAssertEqual(try ask(shelf, .init(group: group, have: [id: 2], items: [:])).missing, [id])
        XCTAssertEqual(try ask(shelf, .init(group: group, have: [id: 2], items: [id: item(2, "new")])).missing, [])
        XCTAssertEqual(try ask(shelf, .init(group: group, have: [id: 1], items: [id: item(1, "old")])).items, [id: item(2, "new")])
        XCTAssertEqual(try ask(shelf, .init(group: group, have: [id: 2])).items, [:])
        XCTAssertEqual(try ask(shelf, .init(group: other)).items, [:], "groups don't mix")
        XCTAssertEqual(SignInShelf(fileURL: file).items(in: group), [id: item(2, "new")], "it lasts through a restart")
    }

    func testItKeepsOnlySoMuch() throws {
        let shelf = SignInShelf(fileURL: file)
        XCTAssertNil(shelf.answer(Data("{}".utf8)))
        XCTAssertNil(shelf.answer(try JSONEncoder().encode(SignInShelf.Request(group: "../x"))))
        XCTAssertFalse(shelf.store(["short": item(1), id: .init(version: 1, box: Data(count: SignInShelf.largestBox + 1))], in: group))
        let many = Dictionary(uniqueKeysWithValues: (0..<400).map { (String(format: "%064x", $0), item(1)) })
        shelf.store(many, in: group)
        XCTAssertEqual(shelf.items(in: group).count, SignInShelf.mostItems)
        for number in 0..<10 { shelf.store([id: item(1)], in: String(format: "%064x", number)) }
        XCTAssertEqual(shelf.items(in: group), [:], "the group unused for longest goes first")
        XCTAssertEqual(shelf.items(in: String(format: "%064x", 9)).count, 1)
    }

    func testOneDeviceAtATimeRenews() throws {
        let clock = Clock()
        let shelf = SignInShelf(fileURL: file, now: { clock.now })
        func claim(_ holder: String, _ id: String) throws -> Bool? {
            try ask(shelf, .init(group: group, claim: .init(id: id, holder: holder))).isGranted
        }
        XCTAssertEqual(try claim("mac", id), true)
        XCTAssertEqual(try claim("phone", id), false)
        XCTAssertEqual(try claim("mac", id), true)
        XCTAssertEqual(try claim("phone", other), true)
        clock.now += SignInShelf.claimLasts + 1
        XCTAssertEqual(try claim("phone", id), true, "a device that went away doesn't block the others")
        XCTAssertNil(try ask(shelf, .init(group: group)).isGranted)
    }

    private final class Clock: @unchecked Sendable { var now = Date() }
}
