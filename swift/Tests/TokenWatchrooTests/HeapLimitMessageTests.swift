import XCTest
@testable import TokenWatchroo

@MainActor
final class HeapLimitMessageTests: XCTestCase {

    func testTheCompiledCapIsLoggedWhenTheVariableIsNotSet() {
        XCTAssertEqual(
            Core.heapLimitMessage(limit: 536_870_912, variable: nil, pid: 42),
            "GC heap limit: 536870912 bytes, GC_MAXIMUM_HEAP_SIZE=unset pid=42"
        )
    }

    func testAnOverrideIsLoggedWithTheLimitItGives() {
        XCTAssertEqual(
            Core.heapLimitMessage(limit: 1_073_741_824, variable: "1G", pid: 42),
            "GC heap limit: 1073741824 bytes, GC_MAXIMUM_HEAP_SIZE=1G pid=42"
        )
    }

    /// The GC ignores a value that is not a size, so the line shows the variable and the limit that applies.
    func testAnInvalidValueIsLoggedWithTheLimitThatApplies() {
        XCTAssertEqual(
            Core.heapLimitMessage(limit: 536_870_912, variable: "abc", pid: 42),
            "GC heap limit: 536870912 bytes, GC_MAXIMUM_HEAP_SIZE=abc pid=42"
        )
    }
}
