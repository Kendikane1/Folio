import Foundation

/// Identify math before Markdown consumes backslashes, subscripts or table pipes.
/// Code spans and literal dollar signs take precedence over equation delimiters.
enum MathSource {
    struct Formula {
        let source: String
        let latex: String
        let display: Bool
    }

    enum Part {
        case prose(AttributedString)
        case equation(Formula)
    }

    private static let tokens = try! NSRegularExpression(pattern: [
        "(?ms:^[ ]{0,3}(`{3,}|~{3,})[^\\n]*\\n.*?(?:^[ ]{0,3}\\1[ \\t]*$|\\z))",
        "(`+)[^`\\n]*?\\2",
        #"\\\$"#,
        #"(?<!\\)\$\$[\s\S]{1,4096}?(?<!\\)\$\$"#,
        #"(?<![\\$])\$(?![\s$])(?:\\.|[^$\\\n]){1,1024}?(?<![\s\\])\$(?![\d$])"#,
        #"(?<!\\)\\\([\s\S]{1,2048}?\\\)"#,
        #"(?<!\\)\\\[[\s\S]{1,4096}?\\\]"#,
        #"(?m)^\\(?:frac|dfrac|tfrac|sqrt|sum|prod|int|lim|binom)(?=[{_^\\])[^$\r\n]{1,1024}$"#,
        #"\\begin\{((?:equation|align|aligned|gather|gathered|split|cases|[pbBvV]?matrix)\*?)\}[\s\S]{1,4096}?\\end\{\3\}"#
    ].joined(separator: "|"))

    private static func matches(_ value: String) -> [NSTextCheckingResult] {
        guard value.contains("$") || value.contains("\\") else { return [] }
        return tokens.matches(in: value, range: NSRange(value.startIndex..., in: value))
    }

    private struct Literal: AttributedStringKey {
        typealias Value = Bool
        static let name = "FolioLiteral"
    }

    struct Shield {
        let markdown: String
        private let prefix = "FolioMath" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        private var originals: [String] = []

        init(_ text: String) {
            var result = ""
            var last = text.startIndex
            for hit in matches(text) {
                guard hit.range(at: 1).location == NSNotFound, hit.range(at: 2).location == NSNotFound,
                      let range = Range(hit.range, in: text) else { continue }
                result += text[last..<range.lowerBound]
                result += prefix + String(originals.count) + "Z"
                originals.append(String(text[range]))
                last = range.upperBound
            }
            result += text[last...]
            markdown = result
        }

        func restore(_ value: String) -> AttributedString {
            guard !originals.isEmpty, value.contains(prefix) else { return AttributedString(value) }
            var result = AttributedString()
            var rest = value[...]
            while let marker = rest.range(of: prefix), let end = rest[marker.upperBound...].firstIndex(of: "Z"),
                  let i = Int(rest[marker.upperBound..<end]), originals.indices.contains(i) {
                result.append(AttributedString(String(rest[..<marker.lowerBound])))
                var original = AttributedString(originals[i])
                if originals[i] == #"\$"# {
                    original = AttributedString("$")
                    original[Literal.self] = true
                }
                result.append(original)
                rest = rest[rest.index(after: end)...]
            }
            result.append(AttributedString(String(rest)))
            return result
        }
    }

    static func parts(_ value: AttributedString) -> [Part] {
        var parts: [Part] = []
        var pending = AttributedString()
        func flush() {
            if !pending.characters.isEmpty {
                parts.append(.prose(pending))
                pending = AttributedString()
            }
        }
        for run in value.runs {
            let span = AttributedString(value[run.range])
            if run.inlinePresentationIntent?.contains(.code) == true || run[Literal.self] == true || run.link != nil {
                pending.append(span)
                continue
            }
            let raw = String(span.characters)
            var last = raw.startIndex
            for hit in matches(raw) {
                guard hit.range(at: 1).location == NSNotFound, hit.range(at: 2).location == NSNotFound,
                      let range = Range(hit.range, in: raw) else { continue }
                let token = String(raw[range])
                guard token != #"\$"# else { continue }
                let bare = token.hasPrefix("\\") && !token.hasPrefix(#"\("#) && !token.hasPrefix(#"\["#)
                let inline = token.hasPrefix("$") && !token.hasPrefix("$$")
                let depth = bare ? 0 : inline ? 1 : 2
                let content = token.dropFirst(depth).dropLast(depth).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { continue }
                pending.append(AttributedString(String(raw[last..<range.lowerBound]), attributes: run.attributes))
                flush()
                parts.append(.equation(.init(source: token, latex: content,
                    display: !(inline || token.hasPrefix(#"\("#)))))
                last = range.upperBound
            }
            pending.append(AttributedString(String(raw[last...]), attributes: run.attributes))
        }
        flush()
        return parts
    }
}

extension MathSource {
    static func supportsLayout(_ value: String) -> Bool {
        guard value.utf8.count <= 1200, !value.isEmpty,
              !value.contains("$"), !value.contains("\0"),
              value.range(of: #"\\(?:input|include|url|href|def|newcommand|renewcommand|rule|kern|hspace|vspace|color|raisebox|fontsize|write|phantom)\b"#,
                          options: .regularExpression) == nil else { return false }
        var depth = 0, commands = 0, cells = 0
        var escaped = false
        for ch in value {
            if escaped { escaped = false; continue }
            switch ch {
            case "\\": escaped = true; commands += 1
            case "{": depth += 1
            case "}": depth -= 1
            case "&": cells += 1
            default: continue
            }
            if depth < 0 || depth > 24 || commands > 96 || cells > 64 { return false }
        }
        return depth == 0 && !escaped
    }
}
