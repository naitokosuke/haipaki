import Foundation
import Testing
@testable import HaipakiCore

@Suite struct ConfigTests {
    @Test func emptyObjectGivesDefaults() throws {
        let c = try Config.decode(Data("{}".utf8))
        #expect(c == Config())
        #expect(c.engineSettings == EngineSettings())
    }

    @Test func fullConfig() throws {
        let json = """
        {"hyper_modifiers": ["control", "option", "command", "shift"],
         "tap_action": "none", "tap_window_ms": 150,
         "double_tap_control": {"enabled": true, "window_ms": 300,
                                "key_code": 49, "modifiers": ["command"]}}
        """
        let c = try Config.decode(Data(json.utf8))
        #expect(c.hyperModifiers.count == 4)
        #expect(c.engineSettings == EngineSettings(
            tapEscape: false, tapWindow: 0.15, doubleTapControl: true, doubleTapWindow: 0.3))
    }

    @Test func rejectsBadValues() {
        #expect(throws: (any Error).self) {
            try Config.decode(Data(#"{"hyper_modifiers": []}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try Config.decode(Data(#"{"tap_window_ms": 0}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try Config.decode(Data(#"{"tap_action": "beep"}"#.utf8))
        }
    }
}
