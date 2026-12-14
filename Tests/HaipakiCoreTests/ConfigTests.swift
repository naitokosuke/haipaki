import Foundation
import Testing
@testable import HaipakiCore

@Suite struct ConfigTests {
    @Test func emptyObjectGivesDefaults() throws {
        let c = try Config.decode(Data("{}".utf8))
        #expect(c == Config())
        #expect(c.engineSettings == EngineSettings())
        #expect(!c.diagnostics)
    }

    @Test func fullConfig() throws {
        let json = """
        {"hyper_modifiers": ["control", "option", "command", "shift"],
         "tap_action": "none", "tap_window_ms": 150, "diagnostics": true}
        """
        let c = try Config.decode(Data(json.utf8))
        #expect(c.hyperModifiers.count == 4)
        #expect(c.diagnostics)
        #expect(c.engineSettings == EngineSettings(tapEscape: false, tapWindow: 0.15))
    }

    @Test func rejectsBadValues() {
        for json in [
            #"{"hyper_modifiers": []}"#,
            #"{"hyper_modifiers": ["command", "command"]}"#,
            #"{"tap_window_ms": 0}"#,
            #"{"tap_action": "beep"}"#,
        ] {
            #expect(throws: (any Error).self, "\(json)") {
                try Config.decode(Data(json.utf8))
            }
        }
    }

    @Test func rejectsUnknownFields() {
        do {
            _ = try Config.decode(Data(#"{"tap_windw_ms": 100}"#.utf8))
            Issue.record("a misspelt field was accepted")
        } catch {
            #expect("\(error)".contains("tap_windw_ms"))
        }
    }

    @Test func pointsRemovedDoubleTapToDupin() {
        do {
            _ = try Config.decode(Data(#"{"double_tap_control": {"enabled": true}}"#.utf8))
            Issue.record("the removed double_tap_control was accepted")
        } catch {
            #expect("\(error)".contains("double-ctrl"))
        }
    }
}
