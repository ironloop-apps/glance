import Foundation

enum SharedFile {
    case file(String, Data)
    case tooLarge(String)
}

/// What the share sheet was given.
struct CapturePayload {
    var url = ""
    var text = ""
    var filename = ""
    var data: Data?
    /// The name of a file that is too big to send.
    var tooLarge: String?

    mutating func add(_ file: SharedFile) {
        switch file {
        case .file(let name, let bytes): filename = name; data = bytes
        case .tooLarge(let name): tooLarge = name
        }
    }

    var hasFile: Bool { data != nil }
    var isEmpty: Bool { url.isEmpty && text.isEmpty && !hasFile }

    /// Matches the `accepts` field the API reports for each target.
    func suits(_ accepts: String) -> Bool {
        switch accepts {
        case "file": return hasFile
        case "text": return !url.isEmpty || !text.isEmpty
        default: return true
        }
    }
}
