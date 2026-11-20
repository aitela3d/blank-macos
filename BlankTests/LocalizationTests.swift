import XCTest
@testable import Blank

final class LocalizationTests: XCTestCase {
    func testBothLanguagesHaveTheSameKeys() {
        let localizer = Localizer(bundle: .main)
        let ru = localizer.keys(for: .ru)
        let en = localizer.keys(for: .en)
        XCTAssertFalse(ru.isEmpty, "Russian strings missing from the app bundle")
        XCTAssertEqual(ru, en, "Keys differ: \(ru.symmetricDifference(en).sorted())")
    }

    func testEveryKeyUsedInCodeExists() throws {
        let known = Localizer(bundle: .main).keys(for: .en)
        let sources = TestSupport.repoRoot.appendingPathComponent("Blank")
        let regex = try NSRegularExpression(pattern: #"\bL\("([A-Za-z0-9_.]+)""#)
        var missing: [String] = []
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let key = String(text[range])
                if !known.contains(key) { missing.append("\(url.lastPathComponent): \(key)") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "Missing localization keys: \(missing)")
    }

    func testDynamicKeysExist() {
        let known = Localizer(bundle: .main).keys(for: .en)
        var dynamicKeys = SidebarTab.allCases.map(\.titleKey)
        dynamicKeys += MaskLevel.allCases.map(\.titleKey)
        for key in dynamicKeys {
            XCTAssertTrue(known.contains(key), "Missing key \(key)")
        }
    }

    func testLanguageSwitchIsInstant() {
        let localizer = Localizer(bundle: .main, language: .en)
        XCTAssertEqual(localizer.string("tab.media"), "Media")
        localizer.setLanguage(.ru)
        XCTAssertEqual(localizer.string("tab.media"), "Медиа")
        XCTAssertEqual(localizer.string("no.such.key"), "no.such.key")
    }
}
