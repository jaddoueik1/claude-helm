import Foundation

public struct FileEntry: Identifiable, Sendable, Hashable, Codable {
    public var name: String
    public var path: String
    public var isDir: Bool
    public var id: String { path }
    public init(name: String, path: String, isDir: Bool) {
        self.name = name; self.path = path; self.isDir = isDir
    }
}

public struct FileReadResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var content: String
    public var mtime: Int
    public var binary: Bool
    public var tooLarge: Bool
    public var readOnly: Bool
    public var stderr: String
    public init(ok: Bool = false, content: String = "", mtime: Int = 0,
                binary: Bool = false, tooLarge: Bool = false, readOnly: Bool = false, stderr: String = "") {
        self.ok = ok; self.content = content; self.mtime = mtime
        self.binary = binary; self.tooLarge = tooLarge; self.readOnly = readOnly; self.stderr = stderr
    }
}

public struct FileListResult: Sendable, Equatable, Codable {
    public var paths: [String]
    public var truncated: Bool
    public init(paths: [String] = [], truncated: Bool = false) { self.paths = paths; self.truncated = truncated }
}

public struct FileBytesResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var base64: String
    public var mime: String
    public var tooLarge: Bool
    public var stderr: String
    public init(ok: Bool = false, base64: String = "", mime: String = "", tooLarge: Bool = false, stderr: String = "") {
        self.ok = ok; self.base64 = base64; self.mime = mime; self.tooLarge = tooLarge; self.stderr = stderr
    }
}

public struct FileOpResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var mtime: Int
    public var trashed: Bool
    public var stderr: String
    public init(ok: Bool = false, mtime: Int = 0, trashed: Bool = false, stderr: String = "") {
        self.ok = ok; self.mtime = mtime; self.trashed = trashed; self.stderr = stderr
    }
}

public struct FileFormatResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var formatted: String
    public var stderr: String
    public init(ok: Bool = false, formatted: String = "", stderr: String = "") {
        self.ok = ok; self.formatted = formatted; self.stderr = stderr
    }
}

public struct SearchMatch: Sendable, Equatable, Codable {
    public var path: String
    public var line: Int
    public var text: String
    public init(path: String, line: Int, text: String) { self.path = path; self.line = line; self.text = text }
}

public struct SearchResult: Sendable, Equatable, Codable {
    public var matches: [SearchMatch]
    public var truncated: Bool
    public init(matches: [SearchMatch] = [], truncated: Bool = false) { self.matches = matches; self.truncated = truncated }
}

/// JSON encoder for the file API — snake_case wire format, matching the Rust serde output.
public enum FileJSON {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }
}
