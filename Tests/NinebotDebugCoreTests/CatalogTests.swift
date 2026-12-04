import XCTest
@testable import NinebotDebugCore

final class CatalogTests: XCTestCase {
    func testModelMerge() {
        XCTAssertEqual(VehicleModelCatalog.displayName("2PDA000000000"), "MzMAX 2025 / MMAX2 110P")
        XCTAssertEqual(VehicleModelCatalog.displayName("0WDA00000000000"), "MzMIX 2024")
        XCTAssertNil(VehicleModelCatalog.displayName("ZZZZ"))
    }

    func testCandidateFilter() {
        XCTAssertTrue(VehicleModelCatalog.isVehicleCandidate("0WDAB2422J3513"))
        XCTAssertFalse(VehicleModelCatalog.isVehicleCandidate("NBNavi-1"))
        XCTAssertFalse(VehicleModelCatalog.isVehicleCandidate(""))
    }

    func testAutoProfile() {
        XCTAssertEqual(FirmwareLibrary.profile(forSerial: "0WDAB2422J3513"), FirmwareLibrary.mzMixV2)
        XCTAssertEqual(FirmwareLibrary.profile(forSerial: "4LDA00000000000"), FirmwareLibrary.mz3_30)
        XCTAssertEqual(FirmwareLibrary.profile(forSerial: "2PDE00000000000"), FirmwareLibrary.mzMix25)
        XCTAssertEqual(FirmwareLibrary.profile(forSerial: "1RDF00000000000"), FirmwareLibrary.mmax2_110P)
        XCTAssertNil(FirmwareLibrary.profile(forSerial: "ZZZZ00000000000"))
    }
}

final class FirmwareLibraryTests: XCTestCase {
    func testAssetsPerProfile() {
        for profile in FirmwareLibrary.profiles {
            XCTAssertNotNil(FirmwareLibrary.stockAsset(for: profile))
            XCTAssertNotNil(FirmwareLibrary.speedAsset(for: profile))
            XCTAssertNotNil(FirmwareLibrary.disEncryptedSize(for: profile))
        }
        XCTAssertNil(FirmwareLibrary.stockAsset(for: "未知"))
    }

    func testTFTOnlyForMzMix() {
        XCTAssertTrue(FirmwareLibrary.hasTftFirmware(FirmwareLibrary.mzMixV1))
        XCTAssertTrue(FirmwareLibrary.hasTftFirmware(FirmwareLibrary.mzMixV2))
        XCTAssertFalse(FirmwareLibrary.hasTftFirmware(FirmwareLibrary.mz3_30))
    }

    func testVoltageVariants() {
        XCTAssertEqual(
            FirmwareLibrary.voltageAsset(for: FirmwareLibrary.mzMixV1, stock: false),
            FirmwareLibrary.disUnlockVoltageV1Asset
        )
        XCTAssertEqual(
            FirmwareLibrary.voltageAsset(for: FirmwareLibrary.mzMixV2, stock: true),
            FirmwareLibrary.disStockVoltageV2Asset
        )
        XCTAssertNil(FirmwareLibrary.voltageAsset(for: FirmwareLibrary.mz3_30, stock: true))
    }

    func testThirdPartyFlag() {
        XCTAssertTrue(FirmwareLibrary.isThirdPartySpeedProfile(FirmwareLibrary.mmax2_110P))
        XCTAssertTrue(FirmwareLibrary.isThirdPartySpeedProfile(FirmwareLibrary.mzMix25))
        XCTAssertFalse(FirmwareLibrary.isThirdPartySpeedProfile(FirmwareLibrary.mzMixV1))
    }

    func testLabels() {
        XCTAssertEqual(
            FirmwareLibrary.recommendedFirmwareLabel(sha256: FirmwareLibrary.disStockSha256, tft: false),
            "DIS 原厂 v601"
        )
        XCTAssertEqual(
            FirmwareLibrary.recommendedFirmwareLabel(sha256: FirmwareLibrary.tftStockSha256, tft: true),
            "TFT 原厂 v341"
        )
        XCTAssertNil(FirmwareLibrary.recommendedFirmwareLabel(sha256: "deadbeef", tft: false))
    }

    func testRemovedTFT() {
        XCTAssertTrue(FirmwareLibrary.isRemovedTftFirmware(
            sha256: "118da1b5c89878569c3b4229da0189fb0aa76cfa2024732cd48f87e06ab3772b"
        ))
        XCTAssertFalse(FirmwareLibrary.isRemovedTftFirmware(sha256: FirmwareLibrary.tftStockSha256))
    }
}
