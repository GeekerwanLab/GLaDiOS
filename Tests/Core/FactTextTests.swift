import XCTest
@testable import DeckCore

final class FactTextTests: XCTestCase {
    func testDetailsBeforeInstallation() {
        XCTAssertEqual(DeckFactText.title("Download size"), DeckLanguage.isChinese ? "下载大小" : "Download size")
        XCTAssertEqual(DeckFactText.title("Size on this device"), DeckLanguage.isChinese ? "安装后占用" : "Size on this device")
        XCTAssertEqual(DeckFactText.value("About 2.3 GB", for:"Download size"), DeckLanguage.isChinese ? "约 2.3 GB" : "About 2.3 GB")
        XCTAssertEqual(DeckFactText.value("About 2,5 GB", for:"Size on this device"), DeckLanguage.isChinese ? "约 2,5 GB" : "About 2,5 GB")
        XCTAssertEqual(DeckFactText.value("10 MB", for:"Size on this device"), "10 MB")
        XCTAssertEqual(DeckFactText.value("Not yet", for:"Last played"), DeckLanguage.isChinese ? "尚未游玩" : "Not yet")
    }

    func testProgramAndTuning() {
        XCTAssertEqual(DeckFactText.value("64-bit · Direct3D 12", for:"Program"), DeckLanguage.isChinese ? "64 位 · Direct3D 12" : "64-bit · Direct3D 12")
        XCTAssertEqual(DeckFactText.value("32-bit · DirectDraw", for:"Program"), DeckLanguage.isChinese ? "32 位 · DirectDraw" : "32-bit · DirectDraw")
        XCTAssertEqual(DeckFactText.value("32-bit", for:"Program"), DeckLanguage.isChinese ? "32 位" : "32-bit")
        XCTAssertEqual(DeckFactText.value("64-bit", for:"Program"), DeckLanguage.isChinese ? "64 位" : "64-bit")
        XCTAssertEqual(DeckFactText.value("Your own", for:"Settings"), DeckLanguage.isChinese ? "自定义" : "Your own")
        XCTAssertEqual(DeckFactText.value("Auto-tune on", for:"Settings"), DeckLanguage.isChinese ? "已开启自动调优" : "Auto-tune on")
        XCTAssertEqual(DeckFactText.value("Recommended", for:"Settings"), DeckLanguage.isChinese ? "推荐配置" : "Recommended")
    }

    func testExternalNamesStayIntact() {
        XCTAssertEqual(DeckFactText.value("Your own", for:"Store"), "Your own")
        XCTAssertEqual(DeckFactText.value("64-bit.exe", for:"Program"), "64-bit.exe")
        XCTAssertEqual(DeckFactText.value("About Face", for:"Download size"), "About Face")
        XCTAssertEqual(DeckFactText.value("About 10", for:"Folder"), "About 10")
        XCTAssertEqual(DeckFactText.value("Direct3D 9", for:"Program"), "Direct3D 9")
        XCTAssertEqual(DeckFactText.value("32 位 · Vulkan", for:"Program"), DeckLanguage.isChinese ? "32 位 · Vulkan" : "32 位 · Vulkan")
    }
}
