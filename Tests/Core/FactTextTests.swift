import XCTest
@testable import DeckCore

final class FactTextTests: XCTestCase {
    func testDetailsBeforeInstallation() {
        XCTAssertEqual(DeckFactText.title("Download size"), "下载大小")
        XCTAssertEqual(DeckFactText.title("Size on this device"), "安装后占用")
        XCTAssertEqual(DeckFactText.value("About 2.3 GB", for:"Download size"), "约 2.3 GB")
        XCTAssertEqual(DeckFactText.value("About 2,5 GB", for:"Size on this device"), "约 2,5 GB")
        XCTAssertEqual(DeckFactText.value("10 MB", for:"Size on this device"), "10 MB")
        XCTAssertEqual(DeckFactText.value("Not yet", for:"Last played"), "尚未游玩")
    }

    func testProgramAndTuning() {
        XCTAssertEqual(DeckFactText.value("64-bit · Direct3D 12", for:"Program"), "64 位 · Direct3D 12")
        XCTAssertEqual(DeckFactText.value("32-bit · DirectDraw", for:"Program"), "32 位 · DirectDraw")
        XCTAssertEqual(DeckFactText.value("32-bit", for:"Program"), "32 位")
        XCTAssertEqual(DeckFactText.value("64-bit", for:"Program"), "64 位")
        XCTAssertEqual(DeckFactText.value("Your own", for:"Settings"), "自定义")
        XCTAssertEqual(DeckFactText.value("Auto-tune on", for:"Settings"), "已开启自动调优")
        XCTAssertEqual(DeckFactText.value("Recommended", for:"Settings"), "推荐配置")
    }

    func testExternalNamesStayIntact() {
        XCTAssertEqual(DeckFactText.value("Your own", for:"Store"), "Your own")
        XCTAssertEqual(DeckFactText.value("64-bit.exe", for:"Program"), "64-bit.exe")
        XCTAssertEqual(DeckFactText.value("About Face", for:"Download size"), "About Face")
        XCTAssertEqual(DeckFactText.value("About 10", for:"Folder"), "About 10")
        XCTAssertEqual(DeckFactText.value("Direct3D 9", for:"Program"), "Direct3D 9")
        XCTAssertEqual(DeckFactText.value("32 位 · Vulkan", for:"Program"), "32 位 · Vulkan")
    }
}
