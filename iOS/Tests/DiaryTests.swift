import Foundation
import Testing
@testable import Jarvis

struct DiaryTests {
    private let file = URL.temporaryDirectory.appending(path: "diary-\(UUID().uuidString).json")

    @Test func keepsTheNewestAndTheSameTroubleOnce() {
        defer { try? FileManager.default.removeItem(at: file) }
        var diary = Diary(file: file)
        diary.note(.busy)
        diary.note(.busy)
        #expect(diary.entries.map(\.kind) == [.busy])
        for n in 1 ... Diary.most + 1 { diary.note(.sent, "\(n)") }
        #expect(diary.entries.count == Diary.most)
        #expect(diary.entries.first?.detail == "\(Diary.most + 1)")
        #expect(Diary(file: file).entries == diary.entries)   // also after the app was closed
        diary.clear()
        #expect(Diary(file: file).entries.isEmpty)
    }

    @Test func aBrokenFileIsNoProblem() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("[{".utf8).write(to: file)
        var diary = Diary(file: file)
        #expect(diary.entries.isEmpty)
        diary.note(.heard, "Hi Jarvis")
        #expect(Diary(file: file).entries.map(\.detail) == ["Hi Jarvis"])
    }
}
