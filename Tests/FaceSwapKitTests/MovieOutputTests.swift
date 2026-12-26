import XCTest
@testable import FaceSwapKit

final class MovieOutputTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var source: URL { folder.appendingPathComponent("take.mov") }
    private var destination: URL { folder.appendingPathComponent("old.mov") }
    private let old = Data("previous".utf8)
    private let new = Data("complete".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try old.write(to: destination)
        try new.write(to: source)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testAbortAndFailedPublishKeepOldFile() throws {
        let output = try MovieOutput(source: source, destination: destination)
        try Data("partial".utf8).write(to: output.staged)
        output.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.staged.path))
        XCTAssertThrowsError(try output.publish())
        XCTAssertEqual(try Data(contentsOf: destination), old)
        XCTAssertEqual(try Data(contentsOf: source), new)
    }

    func testRejectsSameFileAndAliases() throws {
        XCTAssertThrowsError(try MovieOutput(source: source, destination: source))
        let alias = folder.appendingPathComponent("alias.mov")
        try FileManager.default.linkItem(at: source, to: alias)
        XCTAssertThrowsError(try MovieOutput(source: source, destination: alias))
        let link = folder.appendingPathComponent("link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try MovieOutput(source: source, destination: link))
    }

    func testRecordingSaveOnlyConsumesTakeAfterSuccess() throws {
        XCTAssertThrowsError(try VideoExporter.saveRecording(source, to: folder))
        XCTAssertEqual(try Data(contentsOf: source), new)
        try VideoExporter.saveRecording(source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertThrowsError(try VideoExporter.saveRecording(source, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), new)
    }

    func testFirstSave() throws {
        let fresh = folder.appendingPathComponent("fresh.mov")
        try VideoExporter.saveRecording(source, to: fresh)
        XCTAssertEqual(try Data(contentsOf: fresh), new)
    }
}
