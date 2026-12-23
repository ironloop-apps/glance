import Foundation

/// `--sample` runs the app against a made-up server inside it, so tests can press
/// every button. `--with setup,offline` changes what that server does.
enum SampleMode {
    static var isEnabled = ProcessInfo.processInfo.arguments.contains("--sample")

    static func has(_ word: String) -> Bool { words.contains(word) }

    static var words: Set<String> = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--with"), i + 1 < args.count else { return [] }
        return Set(args[i + 1].split(separator: ",").map(String.init))
    }()
}
