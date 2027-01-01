import Foundation
import CoreFoundation

// MARK: - Error

public struct YAMLError: Error, LocalizedError, Equatable, Sendable {
    public let line: Int
    public let message: String

    public init(line: Int = 0, message: String) {
        self.line = line
        self.message = message
    }

    public init(_ message: String) {
        self.line = 0
        self.message = message
    }

    public var errorDescription: String? {
        if line > 0 {
            return "YAML error at line \(line): \(message)"
        }
        return "YAML error: \(message)"
    }
}

// MARK: - YAMLValue

public enum YAMLValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([YAMLValue])
    case object([String: YAMLValue])
}

// MARK: Accessors

extension YAMLValue {
    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            guard value.isFinite, value.rounded() == value, let integer = Int(exactly: value) else { return nil }
            return integer
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let direct = Int(trimmed) { return direct }
            if let double = Double(trimmed), double.isFinite, double.rounded() == double,
               let integer = Int(exactly: double) {
                return integer
            }
            return nil
        default:
            return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value):
            return value
        case .int(let value):
            return Double(value)
        case .string(let value):
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    /// Only matches actual YAML string scalars. Use `scalarString` when numbers/booleans
    /// should also be rendered as text.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// Text representation of any scalar value.
    public var scalarString: String? {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return String(value)
        case .double(let value):
            return yamlFormatDouble(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null, .array, .object:
            return nil
        }
    }

    public var arrayValue: [YAMLValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: YAMLValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> YAMLValue? {
        get {
            guard case .object(let map) = self else { return nil }
            return map[key]
        }
        set {
            var map: [String: YAMLValue]
            if case .object(let existing) = self {
                map = existing
            } else {
                map = [:]
            }
            if let newValue {
                map[key] = newValue
            } else {
                map.removeValue(forKey: key)
            }
            self = .object(map)
        }
    }

    public subscript(index: Int) -> YAMLValue? {
        get {
            guard case .array(let items) = self, items.indices.contains(index) else { return nil }
            return items[index]
        }
        set {
            guard case .array(var items) = self else {
                if let newValue, index == 0 { self = .array([newValue]) }
                return
            }
            if let newValue {
                if index < 0 { return }
                if index < items.count {
                    items[index] = newValue
                } else if index == items.count {
                    items.append(newValue)
                } else {
                    items.append(contentsOf: Array(repeating: .null, count: index - items.count))
                    items.append(newValue)
                }
                self = .array(items)
            } else if index >= 0 && index < items.count {
                items.remove(at: index)
                self = .array(items)
            }
        }
    }
}

// MARK: JSON bridge

extension YAMLValue {
    public init(any: Any) {
        if any is NSNull {
            self = .null
            return
        }
        if let existing = any as? YAMLValue {
            self = existing
            return
        }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
                return
            }
            let type = String(cString: number.objCType)
            if type == "d" || type == "f" {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
            return
        }
        if let string = any as? String {
            self = .string(string)
            return
        }
        if let dictionary = any as? [String: Any] {
            var map: [String: YAMLValue] = [:]
            map.reserveCapacity(dictionary.count)
            for (key, value) in dictionary {
                map[key] = YAMLValue(any: value)
            }
            self = .object(map)
            return
        }
        if let dictionary = any as? [AnyHashable: Any] {
            var map: [String: YAMLValue] = [:]
            map.reserveCapacity(dictionary.count)
            for (key, value) in dictionary {
                let name = (key.base as? String) ?? String(describing: key.base)
                map[name] = YAMLValue(any: value)
            }
            self = .object(map)
            return
        }
        if let array = any as? [Any] {
            self = .array(array.map { YAMLValue(any: $0) })
            return
        }
        if let value = any as? Bool {
            self = .bool(value)
            return
        }
        if let value = any as? Int {
            self = .int(value)
            return
        }
        if let value = any as? Double {
            self = .double(value)
            return
        }
        if let value = any as? Float {
            self = .double(Double(value))
            return
        }
        self = .null
    }

    public var anyValue: Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .array(let items):
            return items.map { $0.anyValue }
        case .object(let map):
            var result: [String: Any] = [:]
            result.reserveCapacity(map.count)
            for (key, value) in map {
                result[key] = value.anyValue
            }
            return result
        }
    }

    public var foundationJSONObject: Any {
        anyValue
    }

    public var jsonString: String {
        guard let data = try? jsonData(pretty: false),
              let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }

    public func jsonData(pretty: Bool = false) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
        if pretty {
            options.insert(.prettyPrinted)
        }
        do {
            return try JSONSerialization.data(withJSONObject: anyValue, options: options)
        } catch {
            throw YAMLError("Invalid JSON value: \(error.localizedDescription)")
        }
    }

    public static func parseJSON(_ data: Data) throws -> YAMLValue {
        do {
            let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            return YAMLValue(any: object)
        } catch {
            throw YAMLError("Invalid JSON: \(error.localizedDescription)")
        }
    }

    public static func parseJSON(_ text: String) throws -> YAMLValue {
        guard let data = text.data(using: .utf8) else {
            throw YAMLError("Invalid JSON text encoding")
        }
        return try parseJSON(data)
    }
}

// MARK: Parsing entry point

extension YAMLValue {
    public static func parse(_ text: String) throws -> YAMLValue {
        guard text.utf8.count <= 20 * 1024 * 1024 else {
            throw YAMLError("YAML document is too large")
        }
        var source = text
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        source = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rawLines = source.components(separatedBy: "\n")
        guard rawLines.count <= 300_000 else {
            throw YAMLError("YAML document has too many lines")
        }
        if source.hasSuffix("\n"), !rawLines.isEmpty {
            rawLines.removeLast()
        }

        // Skip leading blank lines, comments, directives, and a leading document marker.
        var startIndex = 0
        while startIndex < rawLines.count {
            let line = rawLines[startIndex]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("%") {
                startIndex += 1
                continue
            }
            if trimmed == "---" {
                startIndex += 1
                continue
            }
            if trimmed.hasPrefix("--- ") || trimmed.hasPrefix("---\t") {
                let rest = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    startIndex += 1
                    continue
                }
                rawLines[startIndex] = rest
            }
            break
        }

        var lines: [YAMLLine] = []
        if startIndex < rawLines.count {
            for index in startIndex..<rawLines.count {
                let raw = rawLines[index]
                let trimmedRight = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                if !lines.isEmpty && (trimmedRight == "..." || trimmedRight == "---") {
                    // Document end / next document marker at column zero.
                    break
                }
                lines.append(YAMLLine(raw: raw, number: index + 1))
            }
        }
        guard !lines.isEmpty else { return .null }
        var parser = YAMLParser(lines: lines)
        return try parser.parseDocument()
    }
}

// MARK: Serialization

extension YAMLValue {
    public func serialize() -> String {
        let body = YAMLSerializer.emitRoot(self)
        return body.hasSuffix("\n") ? body : body + "\n"
    }
}

// MARK: - Parser helpers

private func yamlFormatDouble(_ value: Double) -> String {
    if value.isNaN { return ".nan" }
    if value.isInfinite { return value < 0 ? "-.inf" : ".inf" }
    return String(value)
}

private func yamlIsHexDigits(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    return text.allSatisfy { $0.isHexDigit }
}

private func yamlStripComment(_ s: String) -> String {
    let chars = Array(s)
    var quote: Character? = nil
    var escaped = false
    var i = 0
    var prevWasSpace = true
    var prevChar: Character? = nil
    while i < chars.count {
        let ch = chars[i]
        if let q = quote {
            if q == "\"" {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    quote = nil
                }
            } else if ch == "'" {
                if i + 1 < chars.count && chars[i + 1] == "'" {
                    i += 2
                    prevWasSpace = false
                    prevChar = "'"
                    continue
                }
                quote = nil
            }
            prevWasSpace = ch == " " || ch == "\t"
            prevChar = ch
            i += 1
            continue
        }
        let canStartQuote = i == 0 || prevWasSpace || prevChar == "[" || prevChar == "{" || prevChar == "," || prevChar == ":"
        if (ch == "\"" || ch == "'") && canStartQuote {
            quote = ch
            prevWasSpace = false
            prevChar = ch
            i += 1
            continue
        }
        if ch == "#" && prevWasSpace {
            return String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
        }
        prevWasSpace = ch == " " || ch == "\t"
        prevChar = ch
        i += 1
    }
    return String(chars).trimmingCharacters(in: .whitespaces)
}

private func yamlFindMappingColon(_ s: String) -> String.Index? {
    var i = s.startIndex
    var quote: Character? = nil
    var escaped = false
    var depth = 0
    var prevWasSpace = true
    while i < s.endIndex {
        let ch = s[i]
        if let q = quote {
            if q == "\"" {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    quote = nil
                }
            } else if ch == "'" {
                let next = s.index(after: i)
                if next < s.endIndex && s[next] == "'" {
                    i = next
                } else {
                    quote = nil
                }
            }
        } else {
            if (ch == "\"" || ch == "'") && (i == s.startIndex || prevWasSpace || depth > 0) {
                quote = ch
            } else if ch == "[" || ch == "{" {
                depth += 1
            } else if ch == "]" || ch == "}" {
                if depth > 0 { depth -= 1 }
            } else if ch == ":" && depth == 0 {
                let next = s.index(after: i)
                if next == s.endIndex || s[next] == " " || s[next] == "\t" {
                    return i
                }
            }
        }
        prevWasSpace = ch == " " || ch == "\t"
        i = s.index(after: i)
    }
    return nil
}

private func yamlIsSequenceIndicator(_ content: String) -> Bool {
    if content == "-" { return true }
    if content.hasPrefix("- ") || content.hasPrefix("-\t") { return true }
    return false
}

private func yamlIsBlockScalarHeader(_ s: String) -> Bool {
    guard let first = s.first, first == "|" || first == ">" else { return false }
    var hasChomp = false
    var hasIndent = false
    for ch in s.dropFirst() {
        if ch == "+" || ch == "-" {
            if hasChomp { return false }
            hasChomp = true
        } else if let digit = ch.wholeNumberValue, (1...9).contains(digit) {
            if hasIndent { return false }
            hasIndent = true
        } else {
            return false
        }
    }
    return true
}

private func yamlParseQuotedStringPrefix(_ s: String) -> (value: String, end: String.Index)? {
    guard let first = s.first else { return nil }
    var i = s.index(after: s.startIndex)
    var output = String()
    if first == "\"" {
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\"" {
                return (output, s.index(after: i))
            }
            if ch == "\\" {
                let next = s.index(after: i)
                guard next < s.endIndex else { return nil }
                let escape = s[next]
                i = s.index(after: next)
                switch escape {
                case "n": output.append("\n")
                case "r": output.append("\r")
                case "t": output.append("\t")
                case "0": output.append("\0")
                case "a": output.append("\u{07}")
                case "b": output.append("\u{08}")
                case "f": output.append("\u{0C}")
                case "v": output.append("\u{0B}")
                case "e": output.append("\u{1B}")
                case " ": output.append(" ")
                case "\"": output.append("\"")
                case "/": output.append("/")
                case "\\": output.append("\\")
                case "N": output.append("\u{0085}")
                case "_": output.append("\u{00A0}")
                case "L": output.append("\u{2028}")
                case "P": output.append("\u{2029}")
                case "x", "u", "U":
                    let count = escape == "x" ? 2 : (escape == "u" ? 4 : 8)
                    var hex = ""
                    for _ in 0..<count {
                        guard i < s.endIndex, s[i].isHexDigit else { break }
                        hex.append(s[i])
                        i = s.index(after: i)
                    }
                    if hex.count == count, let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) {
                        output.unicodeScalars.append(scalar)
                    } else {
                        output.append(escape)
                    }
                case "\n":
                    while i < s.endIndex && (s[i] == " " || s[i] == "\t") {
                        i = s.index(after: i)
                    }
                default:
                    output.append(escape)
                }
                continue
            }
            if ch == "\n" {
                output.append(" ")
            } else {
                output.append(ch)
            }
            i = s.index(after: i)
        }
        return nil
    } else if first == "'" {
        while i < s.endIndex {
            let ch = s[i]
            if ch == "'" {
                let next = s.index(after: i)
                if next < s.endIndex && s[next] == "'" {
                    output.append("'")
                    i = s.index(after: next)
                    continue
                }
                return (output, next)
            }
            output.append(ch)
            i = s.index(after: i)
        }
        return nil
    }
    return nil
}

private func yamlParseInteger(_ s: String) -> Int? {
    guard !s.isEmpty else { return nil }
    var body = s
    var sign = 1
    if body.hasPrefix("+") {
        body.removeFirst()
    } else if body.hasPrefix("-") {
        sign = -1
        body.removeFirst()
    }
    guard !body.isEmpty else { return nil }
    let lower = body.lowercased()
    if lower.hasPrefix("0x") {
        let digits = String(body.dropFirst(2))
        guard !digits.isEmpty, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        guard let value = Int(digits, radix: 16) else { return nil }
        return sign * value
    }
    if lower.hasPrefix("0o") {
        let digits = String(body.dropFirst(2))
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "7" }) else { return nil }
        guard let value = Int(digits, radix: 8) else { return nil }
        return sign * value
    }
    if lower.hasPrefix("0b") {
        let digits = String(body.dropFirst(2))
        guard !digits.isEmpty, digits.allSatisfy({ $0 == "0" || $0 == "1" }) else { return nil }
        guard let value = Int(digits, radix: 2) else { return nil }
        return sign * value
    }
    guard body.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
    guard let value = Int(body, radix: 10) else { return nil }
    return sign * value
}

private func yamlParseFloat(_ s: String) -> Double? {
    guard !s.isEmpty else { return nil }
    let chars = Array(s)
    var i = 0
    if chars[i] == "+" || chars[i] == "-" { i += 1 }
    var sawDigit = false
    while i < chars.count && chars[i] >= "0" && chars[i] <= "9" {
        sawDigit = true
        i += 1
    }
    var sawDot = false
    if i < chars.count && chars[i] == "." {
        sawDot = true
        i += 1
        while i < chars.count && chars[i] >= "0" && chars[i] <= "9" {
            sawDigit = true
            i += 1
        }
    }
    guard sawDigit else { return nil }
    var sawExp = false
    if i < chars.count && (chars[i] == "e" || chars[i] == "E") {
        sawExp = true
        i += 1
        if i < chars.count && (chars[i] == "+" || chars[i] == "-") { i += 1 }
        var expDigits = false
        while i < chars.count && chars[i] >= "0" && chars[i] <= "9" {
            expDigits = true
            i += 1
        }
        guard expDigits else { return nil }
    }
    guard i == chars.count, sawDot || sawExp else { return nil }
    guard let value = Double(s), value.isFinite else { return nil }
    return value
}

private func yamlParsePlainScalar(_ raw: String) -> YAMLValue {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty || s == "~" || s == "null" || s == "Null" || s == "NULL" {
        return .null
    }
    if s == "true" || s == "True" || s == "TRUE" { return .bool(true) }
    if s == "false" || s == "False" || s == "FALSE" { return .bool(false) }
    let lower = s.lowercased()
    if lower == ".inf" || lower == "+.inf" { return .double(.infinity) }
    if lower == "-.inf" { return .double(-.infinity) }
    if lower == ".nan" || lower == "+.nan" || lower == "-.nan" { return .double(.nan) }
    if let integer = yamlParseInteger(s) { return .int(integer) }
    if let double = yamlParseFloat(s) { return .double(double) }
    return .string(s)
}

private func yamlApplyTag(_ tag: String?, to value: YAMLValue) -> YAMLValue {
    guard let tag else { return value }
    switch tag {
    case "!!str", "!str":
        switch value {
        case .string:
            return value
        case .int(let i):
            return .string(String(i))
        case .double(let d):
            return .string(yamlFormatDouble(d))
        case .bool(let b):
            return .string(b ? "true" : "false")
        case .null:
            return .string("")
        default:
            return value
        }
    case "!!int", "!int":
        switch value {
        case .int:
            return value
        case .double(let d):
            if d.isFinite, d.rounded() == d, let integer = Int(exactly: d) {
                return .int(integer)
            }
            return value
        case .string(let s):
            if let i = yamlParseInteger(s.trimmingCharacters(in: .whitespaces)) { return .int(i) }
            return value
        default:
            return value
        }
    case "!!float", "!float":
        switch value {
        case .double:
            return value
        case .int(let i):
            return .double(Double(i))
        case .string(let s):
            if let d = yamlParseFloat(s.trimmingCharacters(in: .whitespaces)) { return .double(d) }
            return value
        default:
            return value
        }
    case "!!bool", "!bool":
        if case .string(let s) = value {
            let lower = s.lowercased()
            if lower == "true" { return .bool(true) }
            if lower == "false" { return .bool(false) }
        }
        return value
    case "!!null", "!null":
        return .null
    default:
        return value
    }
}

private func yamlMergeInto(_ result: inout [String: YAMLValue], value: YAMLValue) {
    if let map = value.objectValue {
        for (key, item) in map where result[key] == nil {
            result[key] = item
        }
    } else if let items = value.arrayValue {
        for item in items {
            if let map = item.objectValue {
                for (key, entry) in map where result[key] == nil {
                    result[key] = entry
                }
            }
        }
    }
}

private func yamlExtractPrefixes(_ text: String) -> (anchors: [String], tag: String?, remainder: String, offset: Int) {
    let chars = Array(text)
    var i = 0
    var anchors: [String] = []
    var tag: String? = nil
    while i < chars.count {
        let ch = chars[i]
        if ch == "&" || ch == "!" {
            let start = i
            while i < chars.count {
                let c = chars[i]
                if c == " " || c == "\t" || c == "," || c == "[" || c == "]" || c == "{" || c == "}" { break }
                i += 1
            }
            let token = String(chars[start..<i])
            if ch == "&" {
                let name = String(token.dropFirst())
                if !name.isEmpty { anchors.append(name) }
            } else {
                tag = token
            }
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        } else {
            break
        }
    }
    let remainder = i < chars.count ? String(chars[i...]) : ""
    return (anchors, tag, remainder, i)
}

private final class YAMLAnchorTable {
    var values: [String: YAMLValue] = [:]
}

private struct YAMLLine {
    var raw: String
    let number: Int

    var indent: Int {
        var count = 0
        for ch in raw {
            if ch == " " { count += 1 } else { break }
        }
        return count
    }

    var content: String {
        let chars = Array(raw)
        let start = min(indent, chars.count)
        return String(chars[start...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
    }
}

private struct YAMLParser {
    static let maxNestingDepth = 128
    var lines: [YAMLLine]
    var pos: Int = 0
    var nestingDepth: Int = 0
    let anchors = YAMLAnchorTable()

    init(lines: [YAMLLine]) {
        self.lines = lines
    }

    mutating func skipIgnorable() {
        while pos < lines.count {
            let content = lines[pos].content
            if content.isEmpty || content.hasPrefix("#") {
                pos += 1
                continue
            }
            if lines[pos].indent == 0 && content.hasPrefix("%") {
                pos += 1
                continue
            }
            break
        }
    }

    func isDocumentBoundary(_ line: YAMLLine) -> Bool {
        guard line.indent == 0 else { return false }
        let trimmed = line.raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return trimmed == "---" || trimmed == "..."
    }

    func peekSignificant() -> (line: YAMLLine, indent: Int, content: String)? {
        var index = pos
        while index < lines.count {
            let line = lines[index]
            let content = line.content
            if content.isEmpty || content.hasPrefix("#") {
                index += 1
                continue
            }
            return (line, line.indent, content)
        }
        return nil
    }

    mutating func parseDocument() throws -> YAMLValue {
        skipIgnorable()
        guard pos < lines.count else { return .null }
        let value = try parseBlock(indent: lines[pos].indent)
        return value
    }

    mutating func parseBlock(indent: Int) throws -> YAMLValue {
        nestingDepth += 1
        defer { nestingDepth -= 1 }
        if nestingDepth > Self.maxNestingDepth {
            let line = pos < lines.count ? lines[pos].number : 0
            throw YAMLError(line: line, message: "YAML nesting is too deep")
        }
        skipIgnorable()
        guard pos < lines.count else { return .null }
        let line = lines[pos]
        if isDocumentBoundary(line) { return .null }
        if line.indent < indent { return .null }
        let actual = line.indent
        let content = line.content
        if content.isEmpty { return .null }
        if yamlIsSequenceIndicator(content) {
            return try parseSequence(indent: actual)
        }
        if yamlFindMappingColon(content) != nil {
            return try parseMapping(indent: actual)
        }
        pos += 1
        return try parseValue(
            rest: content,
            headerIndent: actual,
            parentIndent: actual,
            allowSameIndentSequence: false,
            allowInlineCollection: false,
            isTopLevel: true,
            lineNo: line.number
        )
    }

    mutating func parseSequence(indent: Int) throws -> YAMLValue {
        var items: [YAMLValue] = []
        while true {
            skipIgnorable()
            guard pos < lines.count else { break }
            let line = lines[pos]
            if isDocumentBoundary(line) { break }
            if line.indent < indent { break }
            if line.indent > indent {
                throw YAMLError(line: line.number, message: "Unexpected indentation in sequence")
            }
            let content = line.content
            guard yamlIsSequenceIndicator(content) else { break }
            let chars = Array(line.raw)
            var restStart = indent + 1
            while restStart < chars.count && (chars[restStart] == " " || chars[restStart] == "\t") {
                restStart += 1
            }
            let rest = restStart < chars.count ? String(chars[restStart...]) : ""
            let lineNo = line.number
            let prefixes = yamlExtractPrefixes(rest)
            let remTrim = prefixes.remainder.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if !remTrim.isEmpty && !remTrim.hasPrefix("#") &&
                (yamlIsSequenceIndicator(remTrim) || yamlFindMappingColon(remTrim) != nil) {
                let column = restStart + prefixes.offset
                lines[pos].raw = String(repeating: " ", count: column) + remTrim
                var value = try parseBlock(indent: column)
                value = yamlApplyTag(prefixes.tag, to: value)
                for name in prefixes.anchors { anchors.values[name] = value }
                items.append(value)
            } else {
                pos += 1
                let value = try parseValue(
                    rest: rest,
                    headerIndent: indent,
                    parentIndent: indent,
                    allowSameIndentSequence: false,
                    allowInlineCollection: false,
                    isTopLevel: false,
                    lineNo: lineNo
                )
                items.append(value)
            }
        }
        return .array(items)
    }

    mutating func parseMapping(indent: Int) throws -> YAMLValue {
        var result: [String: YAMLValue] = [:]
        while true {
            skipIgnorable()
            guard pos < lines.count else { break }
            let line = lines[pos]
            if isDocumentBoundary(line) { break }
            if line.indent < indent { break }
            if line.indent > indent {
                throw YAMLError(line: line.number, message: "Unexpected indentation in mapping")
            }
            let content = line.content
            if yamlIsSequenceIndicator(content) { break }
            guard let colonIndex = yamlFindMappingColon(content) else { break }
            let keyRaw = String(content[..<colonIndex]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let afterColon = content.index(after: colonIndex)
            let restRaw = String(content[afterColon...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let lineNo = line.number
            pos += 1

            var key: String
            var keyWasQuoted = false
            if keyRaw.hasPrefix("\"") || keyRaw.hasPrefix("'") {
                guard let parsed = yamlParseQuotedStringPrefix(keyRaw) else {
                    throw YAMLError(line: lineNo, message: "Unterminated quoted mapping key")
                }
                key = parsed.value
                keyWasQuoted = true
            } else {
                key = keyRaw
            }
            if key.isEmpty && !keyWasQuoted { continue }

            var value: YAMLValue
            if key == "short-id" && !keyWasQuoted && yamlLooksLikePlainShortID(restRaw) {
                value = .string(yamlStripComment(restRaw).trimmingCharacters(in: .whitespaces))
            } else {
                value = try parseValue(
                    rest: restRaw,
                    headerIndent: indent,
                    parentIndent: indent,
                    allowSameIndentSequence: true,
                    allowInlineCollection: false,
                    isTopLevel: false,
                    lineNo: lineNo
                )
            }
            if key == "<<" && !keyWasQuoted {
                yamlMergeInto(&result, value: value)
            } else {
                result[key] = value
            }
        }
        return .object(result)
    }

    func yamlLooksLikePlainShortID(_ rest: String) -> Bool {
        let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard let first = trimmed.first else { return false }
        if "\"'[{&*!|>#".contains(first) { return false }
        let stripped = yamlStripComment(trimmed)
        return yamlIsHexDigits(stripped)
    }

    mutating func parseValue(
        rest: String,
        headerIndent: Int,
        parentIndent: Int,
        allowSameIndentSequence: Bool,
        allowInlineCollection: Bool,
        isTopLevel: Bool,
        lineNo: Int
    ) throws -> YAMLValue {
        let prefixes = yamlExtractPrefixes(rest)
        let r = prefixes.remainder
        let trimmedR = r.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))

        if trimmedR.isEmpty || trimmedR.hasPrefix("#") {
            var value: YAMLValue = .null
            if let next = peekSignificant() {
                if !isDocumentBoundary(next.line) {
                    if next.indent > parentIndent ||
                        (allowSameIndentSequence && next.indent == parentIndent && yamlIsSequenceIndicator(next.content)) {
                        value = try parseBlock(indent: next.indent)
                    }
                }
            }
            value = yamlApplyTag(prefixes.tag, to: value)
            for name in prefixes.anchors { anchors.values[name] = value }
            return value
        }

        if r.hasPrefix("*") {
            let chars = Array(r.dropFirst())
            var name = ""
            for ch in chars {
                if ch.isWhitespace || ",[]{}".contains(ch) { break }
                name.append(ch)
            }
            var value = anchors.values[name] ?? .null
            value = yamlApplyTag(prefixes.tag, to: value)
            for anchor in prefixes.anchors { anchors.values[anchor] = value }
            return value
        }

        let rNoComment = yamlStripComment(r).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if yamlIsBlockScalarHeader(rNoComment) {
            let string = try parseBlockScalar(
                header: rNoComment,
                headerIndent: headerIndent,
                minContentIndent: isTopLevel ? headerIndent : headerIndent + 1,
                lineNo: lineNo
            )
            var value: YAMLValue = .string(string)
            value = yamlApplyTag(prefixes.tag, to: value)
            for name in prefixes.anchors { anchors.values[name] = value }
            return value
        }

        if r.hasPrefix("[") || r.hasPrefix("{") {
            let flowText = try gatherFlow(startingWith: r, lineNo: lineNo)
            var flowParser = YAMLFlowParser(text: flowText, anchors: anchors, line: lineNo)
            var value = try flowParser.parseRoot()
            value = yamlApplyTag(prefixes.tag, to: value)
            for name in prefixes.anchors { anchors.values[name] = value }
            return value
        }

        if r.hasPrefix("\"") || r.hasPrefix("'") {
            let string = try parseQuotedValue(startingWith: r, lineNo: lineNo)
            var value: YAMLValue = .string(string)
            value = yamlApplyTag(prefixes.tag, to: value)
            for name in prefixes.anchors { anchors.values[name] = value }
            return value
        }

        // Plain scalar, possibly spanning indented continuation lines.
        var text = yamlStripComment(r).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        while true {
            var index = pos
            var blankCount = 0
            while index < lines.count {
                let rawTrim = lines[index].raw.trimmingCharacters(in: .whitespaces)
                if rawTrim.isEmpty {
                    blankCount += 1
                    index += 1
                    continue
                }
                if rawTrim.hasPrefix("#") {
                    index += 1
                    continue
                }
                break
            }
            guard index < lines.count else { break }
            let next = lines[index]
            if isDocumentBoundary(next) { break }
            guard next.indent > parentIndent else { break }
            let continuation = yamlStripComment(next.content)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if !continuation.isEmpty {
                if blankCount > 0 {
                    text += String(repeating: "\n", count: blankCount) + continuation
                } else {
                    text += " " + continuation
                }
            }
            pos = index + 1
        }
        var value = yamlParsePlainScalar(text)
        value = yamlApplyTag(prefixes.tag, to: value)
        for name in prefixes.anchors { anchors.values[name] = value }
        return value
    }

    mutating func parseQuotedValue(startingWith initial: String, lineNo: Int) throws -> String {
        var text = initial
        while true {
            if let parsed = yamlParseQuotedStringPrefix(text) {
                return parsed.value
            }
            guard pos < lines.count else {
                throw YAMLError(line: lineNo, message: "Unterminated quoted string")
            }
            let next = lines[pos].raw.trimmingCharacters(in: .whitespacesAndNewlines)
            pos += 1
            text += " " + next
            if lines.count > 100_000 && text.count > 10_000_000 {
                throw YAMLError(line: lineNo, message: "Quoted string too large")
            }
        }
    }

    mutating func gatherFlow(startingWith first: String, lineNo: Int) throws -> String {
        var output = ""
        var quote: Character? = nil
        var depth = 0
        var sawOpen = false
        var current = first
        while true {
            let chars = Array(current)
            var i = 0
            var prevWasSpace = true
            var prevChar: Character? = nil
            var brokeLine = false
            while i < chars.count {
                let ch = chars[i]
                if let q = quote {
                    output.append(ch)
                    if q == "\"" {
                        if ch == "\\" {
                            if i + 1 < chars.count {
                                output.append(chars[i + 1])
                                i += 2
                                prevWasSpace = false
                                prevChar = chars[i - 1]
                                continue
                            }
                        } else if ch == "\"" {
                            quote = nil
                        }
                    } else if ch == "'" {
                        if i + 1 < chars.count && chars[i + 1] == "'" {
                            output.append("'")
                            i += 2
                            prevWasSpace = false
                            prevChar = "'"
                            continue
                        }
                        quote = nil
                    }
                    prevWasSpace = ch == " " || ch == "\t"
                    prevChar = ch
                    i += 1
                    continue
                }
                let canStartQuote = i == 0 || prevWasSpace || prevChar == "[" || prevChar == "{" || prevChar == "," || prevChar == ":"
                if (ch == "\"" || ch == "'") && canStartQuote {
                    quote = ch
                    output.append(ch)
                    prevWasSpace = false
                    prevChar = ch
                    i += 1
                    continue
                }
                if ch == "#" && prevWasSpace {
                    brokeLine = true
                    break
                }
                if ch == "[" || ch == "{" {
                    depth += 1
                    sawOpen = true
                } else if ch == "]" || ch == "}" {
                    depth -= 1
                }
                output.append(ch)
                prevWasSpace = ch == " " || ch == "\t"
                prevChar = ch
                i += 1
                if sawOpen && depth <= 0 && quote == nil {
                    brokeLine = true
                    break
                }
            }
            _ = brokeLine
            if sawOpen && depth <= 0 && quote == nil { break }
            if pos >= lines.count { break }
            output.append("\n")
            current = lines[pos].raw
            pos += 1
        }
        return output
    }

    mutating func parseBlockScalar(
        header: String,
        headerIndent: Int,
        minContentIndent: Int,
        lineNo: Int
    ) throws -> String {
        let isLiteral = header.first == "|"
        let chomp: Character? = header.contains("-") ? "-" : (header.contains("+") ? "+" : nil)
        let explicitIndent = header.first(where: { $0.isNumber }).flatMap { $0.wholeNumberValue }

        var contentIndent: Int? = explicitIndent.map { headerIndent + $0 }
        var contentLines: [String] = []

        while pos < lines.count {
            let line = lines[pos]
            let rawTrim = line.raw.trimmingCharacters(in: .whitespaces)
            if rawTrim.isEmpty {
                contentLines.append("")
                pos += 1
                continue
            }
            let indent = line.indent
            if contentIndent == nil {
                if indent >= minContentIndent {
                    contentIndent = indent
                } else {
                    break
                }
            }
            guard let required = contentIndent, indent >= required else { break }
            let chars = Array(line.raw)
            let content = required <= chars.count ? String(chars[required...]) : ""
            contentLines.append(content)
            pos += 1
        }

        var base: String
        if isLiteral {
            if contentLines.isEmpty {
                base = ""
            } else {
                base = contentLines.joined(separator: "\n") + "\n"
            }
        } else {
            var out = ""
            var pendingBlank = 0
            var started = false
            var previousMoreIndented = false
            for line in contentLines {
                if line.isEmpty {
                    pendingBlank += 1
                    continue
                }
                let moreIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
                if !started {
                    if pendingBlank > 0 {
                        out += String(repeating: "\n", count: pendingBlank)
                    }
                    out += line
                    started = true
                } else {
                    if pendingBlank > 0 {
                        out += String(repeating: "\n", count: pendingBlank)
                    } else if moreIndented || previousMoreIndented {
                        out += "\n"
                    } else {
                        out += " "
                    }
                    out += line
                }
                previousMoreIndented = moreIndented
                pendingBlank = 0
            }
            if started {
                out += "\n"
                if pendingBlank > 0 {
                    out += String(repeating: "\n", count: pendingBlank)
                }
            } else if pendingBlank > 0 {
                out = String(repeating: "\n", count: pendingBlank)
            }
            base = out
        }

        switch chomp {
        case "-":
            while base.hasSuffix("\n") { base.removeLast() }
            return base
        case "+":
            return base
        default:
            while base.hasSuffix("\n") { base.removeLast() }
            return base.isEmpty ? "" : base + "\n"
        }
    }
}

private struct YAMLFlowParser {
    static let maxNestingDepth = 128
    let chars: [Character]
    var index: Int = 0
    var nestingDepth: Int = 0
    let anchors: YAMLAnchorTable
    let line: Int

    init(text: String, anchors: YAMLAnchorTable, line: Int) {
        self.chars = Array(text)
        self.anchors = anchors
        self.line = line
    }

    mutating func skipWS() {
        while index < chars.count && chars[index].isWhitespace {
            index += 1
        }
    }

    mutating func parseRoot() throws -> YAMLValue {
        skipWS()
        return try parseValue()
    }

    mutating func parseValue() throws -> YAMLValue {
        nestingDepth += 1
        defer { nestingDepth -= 1 }
        guard nestingDepth <= Self.maxNestingDepth else {
            throw YAMLError(line: line, message: "YAML nesting is too deep")
        }
        skipWS()
        guard index < chars.count else { return .null }
        let ch = chars[index]
        switch ch {
        case "[":
            return try parseFlowSequence()
        case "{":
            return try parseFlowMapping()
        case "\"", "'":
            return .string(try parseQuoted())
        case "&":
            index += 1
            let name = readToken()
            skipWS()
            let value = try parseValue()
            if !name.isEmpty { anchors.values[name] = value }
            return value
        case "!":
            let tag = readTag()
            skipWS()
            let value = try parseValue()
            return yamlApplyTag(tag, to: value)
        case "*":
            index += 1
            let name = readToken()
            return anchors.values[name] ?? .null
        default:
            return parsePlainFlowValue()
        }
    }

    mutating func readToken() -> String {
        var token = ""
        while index < chars.count {
            let ch = chars[index]
            if ch.isWhitespace || ",[]{}".contains(ch) { break }
            token.append(ch)
            index += 1
        }
        return token
    }

    mutating func readTag() -> String {
        var token = ""
        while index < chars.count {
            let ch = chars[index]
            if ch.isWhitespace || ",[]{}".contains(ch) { break }
            token.append(ch)
            index += 1
        }
        return token
    }

    mutating func parseQuoted() throws -> String {
        let remaining = String(chars[index...])
        guard let parsed = yamlParseQuotedStringPrefix(remaining) else {
            throw YAMLError(line: line, message: "Unterminated quoted string in flow collection")
        }
        let consumed = remaining.distance(from: remaining.startIndex, to: parsed.end)
        index += consumed
        return parsed.value
    }

    mutating func parseFlowSequence() throws -> YAMLValue {
        index += 1
        var items: [YAMLValue] = []
        while true {
            skipWS()
            guard index < chars.count else {
                throw YAMLError(line: line, message: "Unterminated flow sequence")
            }
            if chars[index] == "]" {
                index += 1
                break
            }
            let value = try parseValue()
            items.append(value)
            skipWS()
            guard index < chars.count else {
                throw YAMLError(line: line, message: "Unterminated flow sequence")
            }
            if chars[index] == "," {
                index += 1
                continue
            }
            if chars[index] == "]" {
                index += 1
                break
            }
            throw YAMLError(line: line, message: "Expected ',' or ']' in flow sequence")
        }
        return .array(items)
    }

    mutating func parseFlowMapping() throws -> YAMLValue {
        index += 1
        var result: [String: YAMLValue] = [:]
        while true {
            skipWS()
            guard index < chars.count else {
                throw YAMLError(line: line, message: "Unterminated flow mapping")
            }
            if chars[index] == "}" {
                index += 1
                break
            }
            var key: String
            var keyQuoted = false
            if chars[index] == "\"" || chars[index] == "'" {
                key = try parseQuoted()
                keyQuoted = true
            } else {
                var rawKey = ""
                while index < chars.count {
                    let ch = chars[index]
                    if ch == ":" || ch == "," || ch == "}" { break }
                    rawKey.append(ch)
                    index += 1
                }
                key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            skipWS()
            var value: YAMLValue = .null
            if index < chars.count && chars[index] == ":" {
                index += 1
                skipWS()
                if index < chars.count && (chars[index] == "," || chars[index] == "}") {
                    value = .null
                } else if !keyQuoted && key == "short-id" && index < chars.count {
                    let first = chars[index]
                    if first != "\"" && first != "'" && first != "[" && first != "{" && first != "&" && first != "!" && first != "*" {
                        let saved = index
                        var raw = ""
                        while index < chars.count {
                            let ch = chars[index]
                            if ch == "," || ch == "}" || ch == "]" { break }
                            raw.append(ch)
                            index += 1
                        }
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if yamlIsHexDigits(trimmed) {
                            value = .string(trimmed)
                        } else {
                            index = saved
                            value = try parseValue()
                        }
                    } else {
                        value = try parseValue()
                    }
                } else {
                    value = try parseValue()
                }
            }
            if key == "<<" && !keyQuoted {
                yamlMergeInto(&result, value: value)
            } else if !key.isEmpty || keyQuoted {
                result[key] = value
            }
            skipWS()
            guard index < chars.count else {
                throw YAMLError(line: line, message: "Unterminated flow mapping")
            }
            if chars[index] == "," {
                index += 1
                continue
            }
            if chars[index] == "}" {
                index += 1
                break
            }
            throw YAMLError(line: line, message: "Expected ',' or '}' in flow mapping")
        }
        return .object(result)
    }

    mutating func parsePlainFlowValue() -> YAMLValue {
        var raw = ""
        while index < chars.count {
            let ch = chars[index]
            if ch == "," || ch == "]" || ch == "}" { break }
            raw.append(ch)
            index += 1
        }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("\n") {
            trimmed = trimmed
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
        }
        return yamlParsePlainScalar(trimmed)
    }
}

// MARK: - Serializer helpers

private enum YAMLSerializer {
    static let specialLeading: Set<Character> = [
        "-", "?", ":", ",", "[", "]", "{", "}", "#", "&", "*", "!", "|", ">", "'", "\"", "%", "@", "`",
    ]
    static let reservedWords: Set<String> = [
        "null", "~", "true", "false", "yes", "no", "on", "off", "y", "n", ".inf", "+.inf", "-.inf", ".nan", "<<",
    ]

    static func emitRoot(_ value: YAMLValue) -> String {
        if let map = value.objectValue, map.isEmpty { return "{}" }
        if let items = value.arrayValue, items.isEmpty { return "[]" }
        if isInlineValue(value) {
            return inlineValue(value)
        }
        return emitLines(value, indent: 0).joined(separator: "\n")
    }

    static func isInlineValue(_ value: YAMLValue) -> Bool {
        switch value {
        case .object(let map):
            return map.isEmpty
        case .array(let items):
            return items.isEmpty
        default:
            return true
        }
    }

    static func emitLines(_ value: YAMLValue, indent: Int) -> [String] {
        let prefix = String(repeating: " ", count: indent)
        switch value {
        case .object(let map):
            if map.isEmpty { return [prefix + "{}"] }
            var lines: [String] = []
            for key in map.keys.sorted() {
                guard let item = map[key] else { continue }
                let keyText = quoteKey(key)
                if isInlineValue(item) {
                    lines.append(prefix + keyText + ": " + inlineValue(item))
                } else {
                    lines.append(prefix + keyText + ":")
                    lines.append(contentsOf: emitLines(item, indent: indent + 2))
                }
            }
            return lines
        case .array(let items):
            if items.isEmpty { return [prefix + "[]"] }
            var lines: [String] = []
            for item in items {
                if isInlineValue(item) {
                    lines.append(prefix + "- " + inlineValue(item))
                } else {
                    let childIndent = indent + 2
                    var child = emitLines(item, indent: childIndent)
                    if child.isEmpty { continue }
                    let childPrefix = String(repeating: " ", count: childIndent)
                    let first = child.removeFirst()
                    let firstTrimmed = first.hasPrefix(childPrefix) ? String(first.dropFirst(childPrefix.count)) : first
                    lines.append(prefix + "- " + firstTrimmed)
                    lines.append(contentsOf: child)
                }
            }
            return lines
        default:
            return [prefix + inlineValue(value)]
        }
    }

    static func inlineValue(_ value: YAMLValue) -> String {
        switch value {
        case .null:
            return "null"
        case .bool(let flag):
            return flag ? "true" : "false"
        case .int(let number):
            return String(number)
        case .double(let number):
            return yamlFormatDouble(number)
        case .string(let text):
            return quoteString(text)
        case .array(let items):
            return items.isEmpty ? "[]" : "[]"
        case .object(let map):
            return map.isEmpty ? "{}" : "{}"
        }
    }

    static func quoteKey(_ key: String) -> String {
        if key.isEmpty { return "\"\"" }
        if key == "<<" { return "\"" + "<<" + "\"" }
        if key.contains(":") || key.contains("#") || requiresQuoting(key) {
            return doubleQuoted(key)
        }
        return key
    }

    static func quoteString(_ value: String) -> String {
        if value.isEmpty { return "\"\"" }
        if requiresQuoting(value) { return doubleQuoted(value) }
        return value
    }

    static func requiresQuoting(_ value: String) -> Bool {
        guard let first = value.first else { return true }
        if first == " " || first == "\t" || value.last == " " || value.last == "\t" { return true }
        if specialLeading.contains(first) { return true }
        for scalar in value.unicodeScalars {
            let code = scalar.value
            if code < 0x20 || code == 0x7F || code == 0x85 || code == 0x2028 || code == 0x2029 {
                return true
            }
        }
        if value.contains("\n") || value.contains("\r") || value.contains("\t") { return true }
        if value.contains(": ") || value.hasSuffix(":") || value.contains(" #") || value.contains("\t#") {
            return true
        }
        let lower = value.lowercased()
        if reservedWords.contains(lower) { return true }
        if case .string = yamlParsePlainScalar(value) {
            // Safe plain scalar.
        } else {
            return true
        }
        // Strings that start with a digit but look like something else (e.g. IP-ish
        // or version-ish) are still fine unquoted; parsePlainScalar already decided
        // whether the whole text would be reinterpreted.
        return false
    }

    static func doubleQuoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\":
                out += "\\\\"
            case "\"":
                out += "\\\""
            case "\n":
                out += "\\n"
            case "\r":
                out += "\\r"
            case "\t":
                out += "\\t"
            case "\0":
                out += "\\0"
            default:
                let code = scalar.value
                if code < 0x20 || code == 0x7F {
                    out += String(format: "\\u%04X", code)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}
