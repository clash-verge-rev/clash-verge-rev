@_exported import Foundation

// A small XCTest-compatible harness used by scripts/run-tests.sh when only the
// Command Line Tools are installed (the CLT toolchain ships without XCTest).

public final class FailureRecorder: @unchecked Sendable {
    public static let shared = FailureRecorder()
    private let lock = NSLock()
    private var count = 0
    private var skipCount = 0

    public var failureCount: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    public var skipTotal: Int {
        lock.lock(); defer { lock.unlock() }
        return skipCount
    }

    public func record(_ message: String, file: String, line: Int) {
        lock.lock(); count += 1; lock.unlock()
        let name = (file as NSString).lastPathComponent
        print("      FAIL \(name):\(line): \(message)")
    }

    public func recordSkip(_ message: String) {
        lock.lock(); skipCount += 1; lock.unlock()
        print("      SKIP \(message)")
    }
}

public func testFailureCount() -> Int { FailureRecorder.shared.failureCount }
public func recordTestFailure(_ message: String, file: String = #filePath, line: Int = #line) {
    FailureRecorder.shared.record(message, file: file, line: line)
}

public struct XCTSkip: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String = "Test skipped") { self.message = message }
    public var description: String { message }
}

public func XCTSkipIf(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "Test skipped", file: StaticString = #filePath, line: UInt = #line) throws {
    if try condition() { throw XCTSkip(message()) }
}

public func XCTSkipUnless(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "Test skipped", file: StaticString = #filePath, line: UInt = #line) throws {
    if try !condition() { throw XCTSkip(message()) }
}

open class XCTestCase: NSObject {
    public override init() { super.init() }
    open func setUp() {}
    open func tearDown() {}
    open func setUpWithError() throws {}
    open func tearDownWithError() throws {}

    open func expectation(description: String) -> XCTestExpectation {
        XCTestExpectation(description: description)
    }

    open func wait(for expectations: [XCTestExpectation], timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if expectations.allSatisfy({ $0.isFulfilled }) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        for expectation in expectations where !expectation.isFulfilled {
            recordTestFailure("Asynchronous wait failed: timed out waiting for \(expectation.expectationDescription)")
        }
    }

    open func fulfillment(of expectations: [XCTestExpectation], timeout: TimeInterval, enforceOrder: Bool = false) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if expectations.allSatisfy({ $0.isFulfilled }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        for expectation in expectations where !expectation.isFulfilled {
            recordTestFailure("Asynchronous wait failed: timed out waiting for \(expectation.expectationDescription)")
        }
    }
}

public final class XCTestExpectation: @unchecked Sendable {
    public let expectationDescription: String
    public var expectedFulfillmentCount: Int = 1
    public var assertForOverFulfill: Bool = true
    public var isInverted: Bool = false
    private let lock = NSLock()
    private var fulfillmentCount = 0

    public init(description: String) {
        self.expectationDescription = description
    }

    public func fulfill() {
        lock.lock()
        fulfillmentCount += 1
        let count = fulfillmentCount
        lock.unlock()
        if assertForOverFulfill, count > expectedFulfillmentCount {
            recordTestFailure("API violation - multiple calls made to expectation \"\(expectationDescription)\"")
        }
    }

    public var isFulfilled: Bool {
        lock.lock(); defer { lock.unlock() }
        return isInverted ? fulfillmentCount == 0 : fulfillmentCount >= expectedFulfillmentCount
    }
}

public func expectation(description: String) -> XCTestExpectation {
    XCTestExpectation(description: description)
}

public func fulfillment(of expectations: [XCTestExpectation], timeout: TimeInterval, enforceOrder: Bool = false) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if expectations.allSatisfy({ $0.isFulfilled }) { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    for expectation in expectations where !expectation.isFulfilled {
        recordTestFailure("Asynchronous wait failed: timed out waiting for \(expectation.expectationDescription)")
    }
}

public struct XCTUnwrapFailure: Error {}

public func XCTFail(_ message: String = "XCTFail", file: StaticString = #filePath, line: UInt = #line) {
    FailureRecorder.shared.record(message, file: "\(file)", line: Int(line))
}

public func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        if try !expression() { FailureRecorder.shared.record(message().isEmpty ? "XCTAssertTrue failed" : message(), file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertTrue threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        if try expression() { FailureRecorder.shared.record(message().isEmpty ? "XCTAssertFalse failed" : message(), file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertFalse threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertEqual<T: Equatable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if a != b {
            let suffix = message().isEmpty ? "" : " - \(message())"
            FailureRecorder.shared.record("XCTAssertEqual failed: \(a) != \(b)\(suffix)", file: "\(file)", line: Int(line))
        }
    } catch {
        FailureRecorder.shared.record("XCTAssertEqual threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertNotEqual<T: Equatable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if a == b {
            let suffix = message().isEmpty ? "" : " - \(message())"
            FailureRecorder.shared.record("XCTAssertNotEqual failed: \(a) == \(b)\(suffix)", file: "\(file)", line: Int(line))
        }
    } catch {
        FailureRecorder.shared.record("XCTAssertNotEqual threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertEqual<T: FloatingPoint>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, accuracy: T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if abs(a - b) > accuracy {
            let suffix = message().isEmpty ? "" : " - \(message())"
            FailureRecorder.shared.record("XCTAssertEqual(accuracy) failed: \(a) != \(b) ± \(accuracy)\(suffix)", file: "\(file)", line: Int(line))
        }
    } catch {
        FailureRecorder.shared.record("XCTAssertEqual(accuracy) threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertNil<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        if let value = try expression() {
            let suffix = message().isEmpty ? "" : " - \(message())"
            FailureRecorder.shared.record("XCTAssertNil failed: \(value)\(suffix)", file: "\(file)", line: Int(line))
        }
    } catch {
        FailureRecorder.shared.record("XCTAssertNil threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertNotNil<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        if try expression() == nil {
            FailureRecorder.shared.record(message().isEmpty ? "XCTAssertNotNil failed" : message(), file: "\(file)", line: Int(line))
        }
    } catch {
        FailureRecorder.shared.record("XCTAssertNotNil threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertGreaterThan<T: Comparable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if !(a > b) { FailureRecorder.shared.record("XCTAssertGreaterThan failed: \(a) <= \(b)", file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertGreaterThan threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertGreaterThanOrEqual<T: Comparable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if !(a >= b) { FailureRecorder.shared.record("XCTAssertGreaterThanOrEqual failed: \(a) < \(b)", file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertGreaterThanOrEqual threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertLessThan<T: Comparable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if !(a < b) { FailureRecorder.shared.record("XCTAssertLessThan failed: \(a) >= \(b)", file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertLessThan threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertLessThanOrEqual<T: Comparable>(_ expression1: @autoclosure () throws -> T, _ expression2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let a = try expression1(), b = try expression2()
        if !(a <= b) { FailureRecorder.shared.record("XCTAssertLessThanOrEqual failed: \(a) > \(b)", file: "\(file)", line: Int(line)) }
    } catch {
        FailureRecorder.shared.record("XCTAssertLessThanOrEqual threw \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line, _ errorHandler: (Error) -> Void = { _ in }) {
    do {
        _ = try expression()
        FailureRecorder.shared.record(message().isEmpty ? "XCTAssertThrowsError failed: did not throw" : message(), file: "\(file)", line: Int(line))
    } catch {
        errorHandler(error)
    }
}

public func XCTAssertNoThrow<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try expression() }
    catch {
        FailureRecorder.shared.record(message().isEmpty ? "XCTAssertNoThrow failed: threw \(error)" : "\(message()): \(error)", file: "\(file)", line: Int(line))
    }
}

public func XCTUnwrap<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
    if let value = try expression() { return value }
    FailureRecorder.shared.record(message().isEmpty ? "XCTUnwrap failed: nil" : message(), file: "\(file)", line: Int(line))
    throw XCTUnwrapFailure()
}
