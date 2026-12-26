import Testing
@testable import FennyCore

@Suite struct ProductTests {
    /// A build from source must never read or delete the official app's data.
    @Test func onlyTheOfficialAppUsesThePlainFolder() {
        #expect(Product.folderName(for: "app.fenny.mac") == "Fenny")
        #expect(Product.folderName(for: "app.fenny.mac.source") == "Fenny (app.fenny.mac.source)")
    }
}
