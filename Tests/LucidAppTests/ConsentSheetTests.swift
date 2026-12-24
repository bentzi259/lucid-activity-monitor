import Testing
import AppKit
import LucidReports
@testable import Lucid

@MainActor
@Suite struct ConsentSheetTests {
    @Test func twoButtonsShareIsTheDefaultAndTheyWakeUpLater() {
        var answers: [Bool] = []
        let s = ConsentSheet(parent: nil, onAnswer: { answers.append($0) }, example: { "{}" })
        let info = s.answerButtonInfo
        #expect(info.map(\.title) == ["Don\u{2019}t share", "Share anonymously"])
        #expect(info.first { $0.isDefault }?.title == "Share anonymously" && info.filter(\.isDefault).count == 1)
        #expect(ConsentSheet.title.contains("usage statistics") && ConsentSheet.title.contains("problem reports"))
        #expect(answers.isEmpty)   // nothing is answered by opening the sheet
        s.press(true); s.press(false)
        #expect(answers == [true, false])
    }
    @Test func theTextNamesEverythingSentAndNeverSent() {
        let text = ConsentSheet.lines.joined(separator: " ")
        #expect(text.contains("install ID") && text.contains("Never sent") && text.contains("Settings"))
    }
}
