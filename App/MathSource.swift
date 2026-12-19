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
        #"(?<![\p{L}\d_/\\])(?!(?:e_g|i_e)\b)[A-Za-zΑ-Ωα-ω]_[a-zA-Z0-9](?![\p{L}\d_/\\])"#,
        #"(?<![\p{L}\d_])[A-Za-zΑ-Ωα-ω][₀-₉ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ]+(?![\p{L}\d_])"#,
        #"(?<!\\)\$\$[\s\S]{1,4096}?(?<!\\)\$\$"#,
        #"(?<![\\$])\$(?![\s$])(?:\\.|[^$\\\n]){1,1024}?(?<![\s\\])\$(?![\d$])"#,
        #"(?<!\\)\\\([\s\S]{1,2048}?\\\)"#,
        #"(?<!\\)\\\[[\s\S]{1,4096}?\\\]"#,
        #"(?m)^\\(?:frac|dfrac|tfrac|sqrt|sum|prod|int|lim|binom)(?=[{_^\\])[^$\r\n]{1,1024}$"#,
        #"\\begin\{((?:equation|align|aligned|gather|gathered|split|cases|[pbBvV]?matrix)\*?)\}[\s\S]{1,4096}?\\end\{\3\}"#
    ].joined(separator: "|"))

    private static func matches(_ value: String) -> [NSTextCheckingResult] {
        guard value.contains("$") || value.contains("\\") || value.contains("_") || value.contains(where: hasScript) else { return [] }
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
                if token.first?.isLetter == true, token.contains("_") || token.last.map(hasScript) == true {
                    pending.append(AttributedString(String(raw[last..<range.lowerBound]), attributes: run.attributes))
                    flush()
                    parts.append(.equation(.init(source: token, latex: notation(token), display: false)))
                    last = range.upperBound
                    continue
                }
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

extension MathSource {
    struct EquationLine {
        let formula: Formula
        var note: String = ""
    }

    private static let scripts = Dictionary(uniqueKeysWithValues:
        zip("₀₁₂₃₄₅₆₇₈₉ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ", "0123456789aehijklmnoprstuvx"))
    private static let greek = Dictionary(uniqueKeysWithValues:
        zip("αβγδεζηθικλμνξπρστυφχψωΓΔΘΛΞΠΣΥΦΨΩ",
            "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi pi rho sigma tau upsilon phi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega".split(separator: " ")))

    static func hasScript(_ c: Character) -> Bool { !c.isASCII && scripts[c] != nil }

    // Keep the original expression for accessibility, sharing and fallback.
    static func nativeLaTeX(_ value: String) -> String {
        value.replacing(#/\\circlearrow(left|right)\b/#) { $0.1 == "left" ? "↺" : "↻" }
    }

    private static func notation(_ value: String) -> String {
        var result = "", subscriptText = ""
        func flush() {
            if !subscriptText.isEmpty {
                result += "_{" + subscriptText + "}"
                subscriptText = ""
            }
        }
        let expanded = value.replacing(#/[⁰¹²³⁴⁵⁶⁷⁸⁹]+/#) { power in
            let digits = Dictionary(uniqueKeysWithValues: zip("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789"))
            return "^{" + String(power.0.compactMap { digits[$0] }) + "}"
        }
        for c in expanded {
            if let sub = scripts[c] { subscriptText.append(sub); continue }
            flush()
            if let name = greek[c] { result += "\\" + name + " " }
            else if c == "−" { result += "-" }
            else if c == "×" { result += "\\times " }
            else if c == "·" { result += "\\cdot " }
            else { result.append(c) }
        }
        flush()
        return result.replacingOccurrences(of: #"\b([A-Z]{2,8}|mean|var|cov|std)(?=\()"#,
                                           with: #"\\mathrm{$1}"#, options: .regularExpression)
    }

    private static func balanced(_ expression: String) -> Bool {
        var stack: [Character] = []
        for c in expression {
            switch c {
            case "(": stack.append(")")
            case "[": stack.append("]")
            case ")", "]": if stack.popLast() != c { return false }
            default: continue
            }
        }
        return stack.isEmpty
    }

    // A bracketed numerator and denominator retain their grouping as a fraction.
    private static func rightSide(_ expression: String) -> String {
        if let pair = expression.wholeMatch(of: #/\[([^\[\]]+)\]\s*\/\s*\[([^\[\]]+)\]/#),
           balanced(String(pair.1)), balanced(String(pair.2)) {
            return "\\frac{" + notation(String(pair.1)) + "}{" + notation(String(pair.2)) + "}"
        }
        return notation(expression)
    }

    /// Only infer a group of definitions with mathematical left-hand sides.
    /// A language tag, a program statement or an ambiguous line keeps the entire fence literal.
    static func fence(_ source: String, language: String?) -> [EquationLine] {
        guard source.utf8.count <= 4096 else { return [] }
        let tag = language?.lowercased() ?? ""
        let body = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return [] }
        if ["math", "tex", "latex"].contains(tag) {
            if case .equation(let item) = parts(AttributedString(body)).first, item.source == body {
                return [.init(formula: .init(source: body, latex: item.latex, display: true))]
            }
            if body.contains("\\") || !body.contains("\n") {
                guard supportsLayout(body) else { return [] }
                return [.init(formula: .init(source: body, latex: body, display: true))]
            }
        } else if !["", "text", "plain", "plaintext"].contains(tag) { return [] }

        var lines: [String] = []
        for raw in body.split(whereSeparator: \.isNewline) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            if let previous = lines.last, let last = previous.last, "+−-/×·".contains(last), !part.contains("=") {
                lines[lines.count - 1] += " " + part
            } else { lines.append(part) }
        }
        guard (2...20).contains(lines.count) else { return [] }
        var result: [EquationLine] = []
        var distinct = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count <= 240, let match = line.firstMatch(of: #/^([^=]+?)\s*=\s*([^=].*)$/#),
                  !line.contains("//"), !line.contains("**"),
                  !line.contains(where: { ";#\"'{}\\:$".contains($0) }) else { return [] }
            let lhs = String(match.1)
            let terms = lhs.split(omittingEmptySubsequences: false) { "+−-".contains($0) }
            guard terms.allSatisfy({ term in
                term.trimmingCharacters(in: .whitespaces).wholeMatch(of:
                    #/(?:[A-Za-zΑ-Ωα-ω]|[A-Z]{2,8}|mean|var|cov|std)(?:_[a-zA-Z0-9]|[₀-₉ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ]+)?(?:\([a-zA-Z0-9_, ]+\)|\[[a-zA-Z0-9_, ]+\])?[⁰¹²³⁴⁵⁶⁷⁸⁹]*/#) != nil
            }) else { return [] }
            distinct = distinct || lhs.contains("(") || lhs.contains(where: hasScript) ||
                (terms.count > 1 && lhs.contains("_"))
            let rhs = String(match.2)
            let condition = rhs.firstMatch(of: #/\s+(?:with|where|for)\s+/#)
            let expression = condition.map { String(rhs[..<$0.range.lowerBound]) } ?? rhs
            let note = condition.map { rhs[$0.range.lowerBound...].trimmingCharacters(in: .whitespaces) } ?? ""
            guard balanced(expression), !expression.contains("="), !rhs.contains("==") else { return [] }
            if expression.contains(#/[a-z]{2,}\s+[a-z]{2,}/#) {
                result.append(.init(formula: .init(source: lhs + " =", latex: notation(lhs) + " =", display: false),
                                    note: rhs))
            } else {
                guard !expression.contains(#/[a-z]{3,}\b(?!\()/#) else { return [] }
                let eq = lhs + " = " + expression
                let latex = notation(lhs) + " = " + rightSide(expression)
                result.append(.init(formula: .init(source: eq, latex: latex, display: true), note: note))
            }
        }
        return distinct ? result : []
    }
}
