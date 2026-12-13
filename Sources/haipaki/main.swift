import Foundation
import HaipakiCore

let version = "0.1.0"

func printUsage() {
    print("""
    usage: haipaki [--config PATH] [--check-config] [--version]

    Turns Caps Lock into a Hyper key. Run it as a launchd user agent.
    The default config is ~/.config/haipaki/config.json.
    """)
}

var args = Array(CommandLine.arguments.dropFirst())
var configPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/haipaki/config.json").path
var checkOnly = false

while let arg = args.first {
    args.removeFirst()
    switch arg {
    case "--version":
        print("haipaki \(version)")
        exit(0)
    case "--help", "-h":
        printUsage()
        exit(0)
    case "--check-config":
        checkOnly = true
    case "--config":
        guard let path = args.first else { printUsage(); exit(64) }
        args.removeFirst()
        configPath = path
    default:
        printUsage()
        exit(64)
    }
}

func loadConfig(_ path: String) -> Config {
    guard let data = FileManager.default.contents(atPath: path) else {
        logMessage("no config at \(path), using the defaults")
        return Config()
    }
    do {
        return try Config.decode(data)
    } catch {
        logMessage("invalid config at \(path): \(error)")
        exit(78)
    }
}

func logMessage(_ message: String) {
    FileHandle.standardError.write(Data("haipaki: \(message)\n".utf8))
}

let config = loadConfig(configPath)
if checkOnly {
    print("config OK")
    exit(0)
}

#if canImport(CoreGraphics)
HaipakiApp(config: config).run()
#else
logMessage("the event tap needs macOS")
exit(69)
#endif
