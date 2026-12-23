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
        let regex = try NSRegularExpression(pattern: #"\b(?:L|Phrase)\("([A-Za-z0-9_.]+)""#)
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

    // MARK: Nothing stays in the other language

    /// Runs in both languages and puts the language back.
    private func inBothLanguages(_ body: (AppLanguage) throws -> Void) rethrows {
        let before = Localizer.shared.language
        defer { Localizer.shared.setLanguage(before) }
        for language in AppLanguage.allCases {
            Localizer.shared.setLanguage(language)
            try body(language)
        }
    }

    private static func hasCyrillic(_ text: String) -> Bool {
        text.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil
    }

    func testStringsAreInTheirLanguage() {
        let localizer = Localizer(bundle: .main)
        // Names, formats and symbols that are the same everywhere.
        let same: Set<String> = Set(localizer.keys(for: .en).filter { key in
            let texts = Set(localizer.translations(of: key))
            return texts.count == 1 && !Self.hasCyrillic(texts.first ?? "")
        })
        for key in localizer.keys(for: .en) {
            let texts = AppLanguage.allCases.map { language -> String in
                localizer.setLanguage(language)
                return localizer.string(key)
            }
            XCTAssertFalse(Self.hasCyrillic(texts[1]), "\(key): Russian letters in English: \(texts[1])")
            if !same.contains(key), texts[0].contains(where: \.isLetter) { XCTAssertTrue(Self.hasCyrillic(texts[0]), "\(key): no Russian: \(texts[0])") }
        }
        XCTAssertLessThan(same.count, 40, "the same text in both languages: \(same.sorted())")
    }

    /// An error, a note or a saved text must follow the switch even when it was made before it.
    func testStoredPhrasesFollowTheLanguage() throws {
        let error = CleanError(Phrase("clean.error.putback", "фото.jpg"))
        let nested = Phrase("mask.note.done", Phrase(MaskLevel.medium.titleKey))
        let server = OpenRouterError.server(502, "Bad gateway").phrase
        var seen: [String: Set<String>] = [:]
        inBothLanguages { language in
            for (name, text) in [("error", error.message), ("nested", nested.text), ("server", server.text)] {
                XCTAssertEqual(Self.hasCyrillic(text.replacingOccurrences(of: "фото.jpg", with: "")), language == .ru, text)
                seen[name, default: []].insert(text)
            }
            XCTAssertTrue(error.message.contains("фото.jpg"))
            XCTAssertTrue(server.text.hasSuffix(" — Bad gateway"))
        }
        XCTAssertTrue(seen.values.allSatisfy { $0.count == 2 })
        XCTAssertEqual(try JSONDecoder().decode(Phrase.self, from: JSONEncoder().encode(nested)), nested)
        XCTAssertEqual(try JSONDecoder().decode([Phrase].self, from: Data(#"["Старый текст"]"#.utf8)), [.plain("Старый текст")])
    }

    func testPastedTextIsNamedInTheLanguageOfTheInterface() throws {
        let document = try XCTUnwrap(PlainTextFormat.pasted("Some words of a text."))
        inBothLanguages { language in
            XCTAssertEqual(document.displayName, language == .ru ? "Вставленный текст" : L("text.pasted.name"))
            for old in Localizer.shared.translations(of: "text.pasted.name") {
                XCTAssertEqual(TextDocument.displayName(old), L("text.pasted.name"))
            }
            XCTAssertEqual(TextDocument.displayName("book.docx"), "book.docx")
        }
    }

    func testNumbersSizesAndDatesFollowTheLanguage() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        inBothLanguages { language in
            let russian = language == .ru
            XCTAssertEqual(Localized.number(1.5), russian ? "1,50" : "1.50")
            XCTAssertEqual(Self.hasCyrillic(Localized.size(66_000)), russian, Localized.size(66_000))
            XCTAssertEqual(Self.hasCyrillic(Localized.date(date)), russian, Localized.date(date))
            XCTAssertTrue(Localized.percent(0.427).hasPrefix("42"), Localized.percent(0.427))
        }
    }

    // MARK: Names and values of metadata fields

    func testDictionaryIsComplete() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "fields", withExtension: "json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let names = try XCTUnwrap(json["names"] as? [String: [String]])
        XCTAssertGreaterThan(names.count, 5_000)
        let wrong = names.filter { $0.value.count < 2 || Self.hasCyrillic($0.value[0]) }
        XCTAssertTrue(wrong.isEmpty, "\(wrong)")
        // Every list of the classifier has words: these are the fields people look at.
        let dictionary = FieldDictionary.shared
        let important = FieldClassifier.deviceNames.union(FieldClassifier.authorNames).union(FieldClassifier.softwareNames)
            .union(FieldClassifier.identifierNames).union(FieldClassifier.aiNames)
        let missing = important.filter { dictionary.knownName($0, language: .ru) == nil }
        XCTAssertTrue(missing.isEmpty, "\(missing.sorted())")
    }

    func testNamesOfFields() {
        let dictionary = FieldDictionary.shared
        func check(_ name: String, _ group: String, _ english: String, _ russian: String, line: UInt = #line) {
            XCTAssertEqual(dictionary.name(name, group: group, language: .en), english, line: line)
            XCTAssertEqual(dictionary.name(name, group: group, language: .ru), russian, line: line)
        }
        check("DateTimeOriginal", "ExifIFD", "Date Taken", "Дата съёмки")
        check("Artist", "IFD0", "Author", "Автор")
        check("Artist", "ID3v2_3", "Artist", "Автор или исполнитель")
        check("creation_time", "Container", "Creation Time", "Время создания")
        check("LastModifiedBy", "DOCX-Core", "Last Modified by", "Кто последним изменил")
        check("CuePoint27Name", "Flash", "Cue Point 27 Name", "Метка 27: имя")
        check("ProfileDescriptionML-de-DE", "ICC_Profile", "Profile Description (de-DE)", "Цветовой профиль (de-DE)")
        // Nested fields of photos with people, licences and Lightroom edits: exiftool -listx does not list them.
        check("RegionAreaY", "XMP-mwg-rs", "Region Area Y", "Область: центр по вертикали")
        check("RegionName", "XMP-mwg-rs", "Region Name", "Область: имя")
        check("LicensorURL", "XMP-plus", "Licensor URL", "Кто выдал лицензию: сайт")
        check("AFDetectedSubject", "Canon", "AF Detected Subject", "Автофокус: найденный объект")
        check("CameraProfilesLens", "XMP-photoshop", "Camera Profiles Lens", "Профиль объектива: объектив")
        check("My Own Field", "DOCX-Custom", "My Own Field", "My Own Field")
    }

    func testValuesOfFields() {
        let dictionary = FieldDictionary.shared
        func check(_ name: String, _ value: String, _ russian: String, _ english: String? = nil, source: FieldSource = .exiftool, line: UInt = #line) {
            XCTAssertEqual(dictionary.value(value, name: name, source: source, language: .ru), russian, line: line)
            XCTAssertEqual(dictionary.value(value, name: name, source: source, language: .en), english ?? value, line: line)
        }
        check("Orientation", "Rotate 90 CW", "Повёрнуто на 90° по часовой стрелке")
        check("Flash", "Auto, Fired", "Авто, сработала")
        check("GPSLatitudeRef", "North", "Северная широта")
        check("FocalLength", "26.0 mm", "26.0 мм")
        check("GPSAltitude", "120.5 m Above Sea Level", "120.5 м над уровнем моря", "120.5 m above sea level")
        check("ThumbnailImage", "(Binary data 6153 bytes, use -b option to extract)", "(двоичные данные, байт: 6153)", "(binary data, 6153 bytes)")
        check("Created_AssertionsHash", "(Binary data 32 bytes, use -b option to extract), (Binary data 8 bytes, use -b option to extract)",
              "(двоичные данные, байт: 32), (двоичные данные, байт: 8)", "(binary data, 32 bytes), (binary data, 8 bytes)")
        check("ActionsAction", "c2pa.created, c2pa.converted", "Создан, сохранён в другом формате", "Created, saved in another format")
        check("Relationship", "parentOf", "Исходный файл", "Source file")
        check("Marked", "True", "Да")
        check("Quality", "high", "Высокое")
        check("UserDef2PictureStyle", "Standard", "Стандартное")
        check("RegionType", "Face", "Лицо")
        check("RegionAreaUnit", "normalized", "В долях снимка")
        check("Func1Button", "Rating 5", "Оценка 5")
        check("BayerPattern", "Unknown (0)", "Неизвестно (0)")
        // Texts of people stay as they are, even when they look like a value.
        for (name, value) in [("Title", "Yes"), ("Title", "5 m"), ("Description", "Auto"), ("Comment", "Normal"), ("Artist", "None"), ("Model", "Unknown")] {
            check(name, value, value)
        }
        check("title", "Yes", "Yes", source: .ffprobe)
        check("SomethingNew", "Auto", "Auto")
        XCTAssertTrue(dictionary.remark("[minor] Unrecognized MakerNotes [x2]", language: .ru).contains("Служебные данные"))
    }

    func testGroupsMadeByTheAppHaveWords() {
        inBothLanguages { language in
            for group in ["Container", "Stream1", "Track2", "Chapter3", "XLSX-Core", "DOCX-Custom", "PDF-Images", "PPTX-Media"] {
                XCTAssertNotEqual(FieldDictionary.group(group), group)
                XCTAssertEqual(Self.hasCyrillic(FieldDictionary.group(group)), language == .ru, FieldDictionary.group(group))
            }
            for group in ["IFD0", "XMP-dc", "GPS", "ICC_Profile", "DOCX"] { XCTAssertEqual(FieldDictionary.group(group), group) }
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
