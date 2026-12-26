import CoreImage
import Foundation
import XCTest
import UIKit
@testable import XrayKeeperTunnel

final class SetupTests: XCTestCase {
    private let origin = URL(string: "https://delivery.example.test")!
    private let code = String(repeating: "A", count: 43)

    func testCreatesIndependentReceiptsForValidCodes() throws {
        let invite = "OT1:https://DELIVERY.example.test:443/#\(code)"
        let first = try Setup.parse(invite)
        let second = try Setup.parse(invite)
        XCTAssertEqual(first.code, code)
        XCTAssertEqual(first.receipt.count, 43)
        XCTAssertNotEqual(first.receipt, second.receipt)
    }

    func testAnonymousInvitationUsesTheSameDeviceReceiptOnRetry() throws {
        let code = String(repeating: "A", count: 43)
        let setup = try Setup.parse("OT1:https://delivery.example.test#\(code)")
        let recovered = try JSONDecoder().decode(Setup.self, from: JSONEncoder().encode(setup))
        XCTAssertEqual(recovered.deviceURL, setup.deviceURL)
        XCTAssertEqual(recovered.deviceURL?.host, "delivery.example.test")
        XCTAssertTrue(recovered.deviceURL?.path.hasPrefix("/device/") == true)
        XCTAssertNil(Setup.subscriptionURL("http://delivery.example.test/sub"))
        XCTAssertNil(Setup.subscriptionURL("https://example:password@delivery.example.test/sub"))
        XCTAssertNil(Setup.subscriptionURL("https://delivery.example.test/sub#fragment"))
    }

    func testRejectsNonCanonicalInvites() {
        let urls = [
            "http://delivery.example.test",
            "https://user@delivery.example.test",
            "https://delivery.example.test/activate",
            "https://delivery.example.test?mode=test"
        ]
        for url in urls {
            XCTAssertThrowsError(try Setup.parse("OT1:\(url)#\(code)"))
        }
        XCTAssertThrowsError(try Setup.parse("OT1:\(origin)#\(code.dropLast())B"))
    }
    func testPastedAndImageCodesUseTheSameValidationAndExpiryResponse() throws {
        let value = "OT1:https://delivery.example.test#\(code)"
        let payload = try SetupQR.decode(image(value))
        for input in [value, payload] {
            XCTAssertEqual(try Setup.parse(input).code, code)
            XCTAssertThrowsError(try Issue.checkResponse(410, expected: 204)) {
                XCTAssertEqual($0 as? Issue, .used)
            }
        }
        let wrong = "OT1:http://other.example.test#\(code)"
        for input in [wrong, try SetupQR.decode(image(wrong))] {
            XCTAssertThrowsError(try Setup.parse(input))
        }
        XCTAssertThrowsError(try SetupQR.decode(Data("not an image".utf8)))
    }

    func testUpgradeKeepsCachedProfilesAndSelectionWithoutAccountDelivery() throws {
        let profile = MobileProfile(id: "fixture-profile", name: "Fixture", link: "vless://fixture")
        let setup = try Setup.parse("OT1:\(origin)#\(code)")
        let old = Snapshot(pending: setup, profiles: [profile], selected: profile.id,
                           subscriptionURL: origin.appendingPathComponent("account/profiles"))
        let oldData = try JSONSerialization.data(withJSONObject: [
            "authData": "opaque legacy credentials",
            "snapshot": JSONSerialization.jsonObject(with: JSONEncoder().encode(old)),
        ])
        var records = [SubscriptionWorkspace.legacyKey: oldData]
        let migrated = try SubscriptionWorkspace.load(read: { records[$0] },
            save: { records[$0] = $1 }, removeLegacy: { records.removeValue(forKey: $0) })
        XCTAssertEqual(migrated.profiles, [profile])
        XCTAssertEqual(migrated.selected, profile.id)
        XCTAssertEqual(migrated.needsNewAccess, true)
        XCTAssertNil(migrated.pending)
        XCTAssertNil(migrated.subscriptionURL)
        XCTAssertNil(records[SubscriptionWorkspace.legacyKey])
        let direct = try XCTUnwrap(records[SubscriptionWorkspace.key])
        XCTAssertFalse(String(decoding: direct, as: UTF8.self).contains("opaque legacy credentials"))

        records[SubscriptionWorkspace.key] = try JSONEncoder().encode(Snapshot())
        let cleared = try SubscriptionWorkspace.load(read: { records[$0] },
            save: { _, _ in XCTFail("unexpected migration") }, removeLegacy: { _ in })
        XCTAssertTrue(cleared.profiles.isEmpty)
        XCTAssertNil(cleared.needsNewAccess)
    }

    func testDirectWorkspaceAndClaimedReceiptTakePrecedence() throws {
        let profile = MobileProfile(id: "manual", name: "Manual", link: "vless://fixture")
        let setup = try Setup.parse("OT1:\(origin)#\(code)")
        let old = Snapshot(manualProfiles: [profile], pending: setup,
                           selected: profile.id, subscriptionURL: setup.deviceURL)
        let records = [
            SubscriptionWorkspace.key: try JSONEncoder().encode(old),
            SubscriptionWorkspace.legacyKey: Data("unread legacy data".utf8),
        ]
        let direct = try SubscriptionWorkspace.load(read: { records[$0] },
            save: { _, _ in XCTFail("unexpected migration") }, removeLegacy: { _ in })
        XCTAssertEqual(direct.pending?.receipt, setup.receipt)
        XCTAssertEqual(direct.subscriptionURL, setup.deviceURL)
        XCTAssertEqual(direct.manualProfiles, [profile])
        XCTAssertEqual(direct.selected, profile.id)
    }

    func testSplitLegacyStoragePreservesSelectionAndRetriesCleanupWithoutDuplicates() throws {
        let profile = MobileProfile(id: "fixture-profile", name: "Fixture", link: "vless://fixture#first")
        let duplicate = MobileProfile(id: "legacy-alias", name: "Alias", link: "vless://fixture#second")
        let setup = try Setup.parse("OT1:\(origin)#\(code)")
        let cached = Snapshot(pending: setup, profiles: [profile, duplicate], selected: duplicate.id,
                              subscriptionURL: origin.appendingPathComponent("account/profiles"))
        var records = ["account": Data("old credentials".utf8),
                       SubscriptionWorkspace.legacyProfilesKey: try JSONEncoder().encode(cached)]
        func load(failSaving: Bool = false, failRemoving: Bool = false) throws -> Snapshot {
            try SubscriptionWorkspace.load(read: { records[$0] }, save: { key, value in
                if failSaving { throw AccessStorage.Failure.keychain }
                records[key] = value
            }, removeLegacy: { key in
                if key == SubscriptionWorkspace.legacyProfilesKey && failRemoving { throw AccessStorage.Failure.keychain }
                records.removeValue(forKey: key)
            })
        }

        XCTAssertThrowsError(try load(failSaving: true))
        XCTAssertNotNil(records["account"])
        XCTAssertNotNil(records[SubscriptionWorkspace.legacyProfilesKey])

        let migrated = try load(failRemoving: true)
        XCTAssertEqual(migrated.profiles, [profile])
        XCTAssertEqual(migrated.selected, profile.id)
        XCTAssertEqual(migrated.needsNewAccess, true)
        XCTAssertNil(migrated.pending)
        XCTAssertNil(migrated.subscriptionURL)
        XCTAssertNotNil(records[SubscriptionWorkspace.legacyProfilesKey])

        let recovered = try load(failSaving: true)
        XCTAssertEqual(recovered.profiles, [profile])
        XCTAssertEqual(recovered.selected, profile.id)
        XCTAssertNil(records[SubscriptionWorkspace.legacyProfilesKey])
        XCTAssertNil(records["account"])

        // A prior build may have written an empty placeholder while ignoring the split cache.
        records[SubscriptionWorkspace.key] = try JSONEncoder().encode(Snapshot(needsNewAccess: true))
        records[SubscriptionWorkspace.legacyProfilesKey] = try JSONEncoder().encode(cached)
        XCTAssertEqual(try load().selected, profile.id)
        XCTAssertNil(records[SubscriptionWorkspace.legacyProfilesKey])

        // Removing access must stay effective if interrupted before deleting the old key.
        records[SubscriptionWorkspace.key] = try JSONEncoder().encode(Snapshot(legacyProfilesHandled: true))
        records[SubscriptionWorkspace.legacyProfilesKey] = try JSONEncoder().encode(cached)
        XCTAssertTrue(try load(failSaving: true).profiles.isEmpty)
        XCTAssertNil(records[SubscriptionWorkspace.legacyProfilesKey])
    }

    private func image(_ text: String) throws -> Data {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        let image = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        // Keep the four-module quiet zone present in a normal QR image.
        let background = CIImage(color: .white).cropped(to: image.extent.insetBy(dx: -32, dy: -32))
        let qr = image.composited(over: background)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CIContext().pngRepresentation(of: qr, format: .RGBA8, colorSpace: colorSpace))
    }
}
