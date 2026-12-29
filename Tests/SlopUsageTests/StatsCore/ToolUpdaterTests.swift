// Only in the Linux and Windows package.
#if canImport(SlopUsageTool)
import XCTest
@testable import SlopUsageTool

final class ToolUpdaterTests: XCTestCase {
    func testALoginCannotAddToTheInstallCommand() {
        XCTAssertTrue(Updater.isLogin("me+x@example.com"))
        for text in ["", "me; rm", "a'b", "$(x)", "é@example.com"] { XCTAssertFalse(Updater.isLogin(text), text) }
    }

    func testNewFilesReplaceTheOldOnesOrNothingChanges() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let (installed, new, old) = (root.appendingPathComponent("a"), root.appendingPathComponent("b"), root.appendingPathComponent("c"))
        for folder in [installed, new, old] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        func write(_ text: String, _ name: String, in folder: URL) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        func read(_ folder: URL) throws -> [String: String] {
            try files.contentsOfDirectory(atPath: folder.path).reduce(into: [:]) {
                $0[$1] = String(decoding: try Data(contentsOf: folder.appendingPathComponent($1)), as: UTF8.self)
            }
        }
        try write("1", "tool", in: installed)
        try write("1", "dropped", in: installed)
        try write("2", "tool", in: new)

        // Nothing can move onto a file that is there.
        try write("in the way", "tool", in: old)
        XCTAssertThrowsError(try Updater.replaceFiles(in: installed, with: new, movingOldTo: old))
        XCTAssertEqual(try read(installed), ["tool": "1", "dropped": "1"])

        try files.removeItem(at: old.appendingPathComponent("tool"))
        try Updater.replaceFiles(in: installed, with: new, movingOldTo: old)
        XCTAssertEqual(try read(installed), ["tool": "2"])
        XCTAssertEqual(try read(old), ["tool": "1", "dropped": "1"])
    }
}
#endif
