import Foundation

// Logic tests for the app's Foundation-only code, compiled together with those sources by
// Tests/run-tests.sh (no simulator needed).

var failures = 0

@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("FAIL:", message)
    }
}

/// Records behaviour that is known to be wrong, without failing the run, until it is fixed.
/// Turns into a failure once the behaviour is right, so the marker gets swapped back to `check`.
@MainActor func knownBug(_ condition: Bool, _ message: String) {
    if condition {
        failures += 1
        print("FIXED? (switch knownBug to check):", message)
    } else {
        print("KNOWN BUG:", message)
    }
}

runExportTests()
runFolderTests()
runEpubTests()
runContentsTests()
runReadingSpanTests()
runReadingClockTests()
runShelfTests()
runSettingsTests()

print(failures == 0 ? "swift: all passed" : "swift: \(failures) failed")
exit(failures == 0 ? 0 : 1)
