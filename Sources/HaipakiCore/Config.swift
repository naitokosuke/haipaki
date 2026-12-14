import Foundation

/// The JSON config at ~/.config/haipaki/config.json. Nix writes it; every
/// field is optional, and an unknown field is an error, so a typo never
/// goes unnoticed.
///
///     {
///       "hyper_modifiers": ["control", "option", "command"],
///       "tap_action": "escape",
///       "tap_window_ms": 200,
///       "diagnostics": false
///     }
public struct Config: Codable, Equatable, Sendable {
    public enum ModifierName: String, Codable, Sendable, CaseIterable {
        case control, option, command, shift
    }

    public enum TapAction: String, Codable, Sendable {
        case escape, none
    }

    public var hyperModifiers: [ModifierName]
    public var tapAction: TapAction
    public var tapWindowMs: Int
    /// Log one line per key event, without the key itself: its kind, the
    /// process that posted it, its flags and what haipaki did. For checking
    /// haipaki on a real Mac.
    public var diagnostics: Bool

    public init(hyperModifiers: [ModifierName] = [.control, .option, .command],
                tapAction: TapAction = .escape,
                tapWindowMs: Int = 200,
                diagnostics: Bool = false) {
        self.hyperModifiers = hyperModifiers
        self.tapAction = tapAction
        self.tapWindowMs = tapWindowMs
        self.diagnostics = diagnostics
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case hyperModifiers = "hyper_modifiers"
        case tapAction = "tap_action"
        case tapWindowMs = "tap_window_ms"
        case diagnostics
    }

    /// Fields that earlier versions accepted, with what to do instead.
    static let removedFields = [
        "double_tap_control":
            "double_tap_control was removed; set Dupin's \"hotkey\" to \"double-ctrl\" instead",
    ]

    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let all = try decoder.container(keyedBy: AnyKey.self)
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        for key in all.allKeys.map(\.stringValue).sorted() where !known.contains(key) {
            throw InvalidConfig(description: Self.removedFields[key] ?? "unknown field \"\(key)\"")
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        hyperModifiers = try c.decodeIfPresent([ModifierName].self, forKey: .hyperModifiers) ?? d.hyperModifiers
        tapAction = try c.decodeIfPresent(TapAction.self, forKey: .tapAction) ?? d.tapAction
        tapWindowMs = try c.decodeIfPresent(Int.self, forKey: .tapWindowMs) ?? d.tapWindowMs
        diagnostics = try c.decodeIfPresent(Bool.self, forKey: .diagnostics) ?? d.diagnostics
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
        if Set(hyperModifiers).count != hyperModifiers.count {
            throw InvalidConfig(description: "hyper_modifiers lists a modifier twice")
        }
        if !(1...1000).contains(tapWindowMs) {
            throw InvalidConfig(description: "tap_window_ms must be between 1 and 1000")
        }
    }

    public var engineSettings: EngineSettings {
        EngineSettings(tapEscape: tapAction == .escape,
                       tapWindow: Double(tapWindowMs) / 1000)
    }
}
