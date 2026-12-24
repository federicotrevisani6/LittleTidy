import ServiceManagement
import Testing
@testable import LittleTidy

@Suite("Retired administrator service")
struct RetiredAdministratorServiceTests {
    @Test("a registered service is removed, approved or not", arguments: [
        (SMAppService.Status.enabled, 1), (.requiresApproval, 1), (.notRegistered, 0), (.notFound, 0)
    ])
    func removesOnlyRegistered(status: SMAppService.Status, expectedCalls: Int) async throws {
        var calls = 0
        try await RetiredAdministratorService.remove(status: status) { calls += 1 }
        #expect(calls == expectedCalls)
    }
}
