import Foundation
import Testing
@testable import GravityCore

@Suite("Profile derivation")
struct DerivationTests {
    @Test("A derived profile is strict, loadable and applicable")
    func derivesStrictProfile() async throws {
        let fixture = try FixtureContext(label: "derive")
        let derived = try ProfileDeriver.derive(from: fixture.installation,
                                                rule: DerivationRule(literal: "ineligible", replacement: "inexigible"))
        #expect(derived.occurrenceCount == 1)
        #expect(derived.profile.testStatus.state == "derived")
        #expect(derived.profile.targets.first?.originalSHA256 == SyntheticFixture.languageServerSHA256)
        // The fixture target is a shell script, so nothing needs re-signing.
        #expect(derived.profile.targets.first?.signedSHA256 == nil)
        #expect(ProfileValidator.validate(derived.profile).filter { $0.severity == .error }.isEmpty)

        let directory = try TemporaryDirectory("derive-save")
        let saved = try ProfileDeriver.save(derived, to: directory.url)
        #expect(FileManager.default.fileExists(atPath: saved.path))

        let catalog = ProfileCatalog.load(directories: [directory.url])
        #expect(catalog.profiles.contains { $0.id == derived.profile.id })
        #expect(catalog.rejected.isEmpty)

        let transaction = PatchTransaction(catalog: catalog, store: fixture.store, configuration: .synthetic)
        let report = try await transaction.apply(fixture.installation, confirmed: true)
        #expect(report.applied)
        let text = try String(decoding: Data(contentsOf: fixture.languageServer), as: UTF8.self)
        #expect(text.contains("inexigible"))
    }

    @Test("An absent literal refuses derivation")
    func rejectsAbsentLiteral() throws {
        let fixture = try FixtureContext(label: "derive-absent")
        #expect(throws: DerivationError.self) {
            try ProfileDeriver.derive(from: fixture.installation,
                                      rule: DerivationRule(literal: "not-in-this-file", replacement: "xxxxxxxxxxxxxxx"))
        }
    }

    @Test("A wrong occurrence count refuses derivation")
    func rejectsOccurrenceMismatch() throws {
        let fixture = try FixtureContext(label: "derive-count")
        #expect(throws: DerivationError.self) {
            try ProfileDeriver.derive(from: fixture.installation,
                                      rule: DerivationRule(literal: "ineligible", replacement: "inexigible",
                                                           expectedOccurrences: 7))
        }
    }

    @Test("A rule that changes length is refused before touching anything")
    func rejectsLengthChange() throws {
        let fixture = try FixtureContext(label: "derive-length")
        #expect(throws: DerivationError.self) {
            try ProfileDeriver.derive(from: fixture.installation,
                                      rule: DerivationRule(literal: "ineligible", replacement: "shorter"))
        }
    }

    @Test("A missing target refuses derivation")
    func rejectsMissingTarget() throws {
        let fixture = try FixtureContext(label: "derive-missing")
        #expect(throws: DerivationError.self) {
            try ProfileDeriver.derive(from: fixture.installation,
                                      rule: DerivationRule(path: "Contents/Resources/bin/absent",
                                                           literal: "ineligible", replacement: "inexigible"))
        }
    }

    @Test("Deriving does not modify the installation")
    func derivationIsReadOnly() throws {
        let fixture = try FixtureContext(label: "derive-readonly")
        let before = try fixture.hash()
        _ = try ProfileDeriver.derive(from: fixture.installation,
                                      rule: DerivationRule(literal: "ineligible", replacement: "inexigible"))
        #expect(try fixture.hash() == before)
    }
}
