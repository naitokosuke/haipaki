import Foundation

/// The JSON config at ~/.config/haipaki/config.json. Nix writes it; every
/// field is optional.
///
///     {
///       "hyper_modifiers": ["control", "option", "command"],
///       "tap_action": "escape",
///       "tap_window_ms": 200,
///       "double_tap_control": {
///         "enabled": true,
///         "window_ms": 400,
///         "key_code": 49,
///         "modifiers": ["command"]
///       }
///     }
public struct Config: Codable, Equatable, Sendable {
    public enum ModifierName: String, Codable, Sendable, CaseIterable {
        case control, option, command, shift
    }

    public enum TapAction: String, Codable, Sendable {
        case escape, none
    }

    public struct DoubleTapControl: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var windowMs: Int
        /// The macOS virtual key code to post, e.g. 49 for Space.
        public var keyCode: Int
        public var modifiers: [ModifierName]

        public init(enabled: Bool = false, windowMs: Int = 400,
                    keyCode: Int = 49, modifiers: [ModifierName] = [.command]) {
            self.enabled = enabled
            self.windowMs = windowMs
            self.keyCode = keyCode
            self.modifiers = modifiers
        }

        enum CodingKeys: String, CodingKey {
            case enabled, windowMs = "window_ms", keyCode = "key_code", modifiers
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = DoubleTapControl()
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
            windowMs = try c.decodeIfPresent(Int.self, forKey: .windowMs) ?? d.windowMs
            keyCode = try c.decodeIfPresent(Int.self, forKey: .keyCode) ?? d.keyCode
            modifiers = try c.decodeIfPresent([ModifierName].self, forKey: .modifiers) ?? d.modifiers
        }
    }

    public var hyperModifiers: [ModifierName]
    public var tapAction: TapAction
    public var tapWindowMs: Int
    public var doubleTapControl: DoubleTapControl

    public init(hyperModifiers: [ModifierName] = [.control, .option, .command],
                tapAction: TapAction = .escape,
                tapWindowMs: Int = 200,
                doubleTapControl: DoubleTapControl = DoubleTapControl()) {
        self.hyperModifiers = hyperModifiers
        self.tapAction = tapAction
        self.tapWindowMs = tapWindowMs
        self.doubleTapControl = doubleTapControl
    }

    enum CodingKeys: String, CodingKey {
        case hyperModifiers = "hyper_modifiers"
        case tapAction = "tap_action"
        case tapWindowMs = "tap_window_ms"
        case doubleTapControl = "double_tap_control"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        hyperModifiers = try c.decodeIfPresent([ModifierName].self, forKey: .hyperModifiers) ?? d.hyperModifiers
        tapAction = try c.decodeIfPresent(TapAction.self, forKey: .tapAction) ?? d.tapAction
        tapWindowMs = try c.decodeIfPresent(Int.self, forKey: .tapWindowMs) ?? d.tapWindowMs
        doubleTapControl = try c.decodeIfPresent(DoubleTapControl.self, forKey: .doubleTapControl) ?? d.doubleTapControl
    }

    public static func decode(_ data: Data) throws -> Config {
        let config = try JSONDecoder().decode(Config.self, from: data)
        try config.validate()
        return config
    }

    public struct InvalidConfig: Error, CustomStringConvertible {
        public var description: String
    }

    public func validate() throws {
        if hyperModifiers.isEmpty {
            throw InvalidConfig(description: "hyper_modifiers must not be empty")
        }
        if !(1...1000).contains(tapWindowMs) {
            throw InvalidConfig(description: "tap_window_ms must be between 1 and 1000")
        }
        if !(1...2000).contains(doubleTapControl.windowMs) {
            throw InvalidConfig(description: "double_tap_control.window_ms must be between 1 and 2000")
        }
        if !(0...127).contains(doubleTapControl.keyCode) {
            throw InvalidConfig(description: "double_tap_control.key_code must be between 0 and 127")
        }
    }

    public var engineSettings: EngineSettings {
        EngineSettings(tapEscape: tapAction == .escape,
                       tapWindow: Double(tapWindowMs) / 1000,
                       doubleTapControl: doubleTapControl.enabled,
                       doubleTapWindow: Double(doubleTapControl.windowMs) / 1000)
    }
}
