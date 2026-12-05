import Foundation

/// A forgiving HTML/XML parser for EPUB files: the package (OPF), the contents (NCX, nav) and the
/// chapters (XHTML). EPUB requires well-formed XHTML, but books in the wild break that often enough
/// (stray `&nbsp;`, unclosed tags) that a strict XML parser would lose whole chapters. This one
/// never fails: unknown entities stay as text, unmatched end tags are ignored, and open elements
/// close when an ancestor does. Element and attribute names are lowercased.
nonisolated final class HTMLNode: @unchecked Sendable {
    enum Child {
        case element(HTMLNode)
        case text(String)
    }

    /// Lowercased, prefix included ("dc:title", "svg").
    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [Child] = []
    fileprivate(set) weak var parent: HTMLNode?

    init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    /// The name without a namespace prefix ("title" for "dc:title").
    var localName: String { name.split(separator: ":").last.map(String.init) ?? name }

    func attr(_ name: String) -> String? { attributes[name] }

    /// `epub:type`, or the same attribute under another prefix, split into words.
    var epubTypes: [String] {
        let value = attributes["epub:type"] ?? attributes.first(where: { $0.key.hasSuffix(":type") })?.value ?? ""
        return value.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
    }

    var roles: [String] { (attributes["role"] ?? "").split(whereSeparator: \.isWhitespace).map { $0.lowercased() } }

    var elements: [HTMLNode] {
        children.compactMap { if case .element(let e) = $0 { e } else { nil } }
    }

    /// Every element below this one, in document order.
    func descendants(where match: (HTMLNode) -> Bool) -> [HTMLNode] {
        var out: [HTMLNode] = []
        func walk(_ node: HTMLNode) {
            for child in node.elements {
                if match(child) { out.append(child) }
                walk(child)
            }
        }
        walk(self)
        return out
    }

    func first(where match: (HTMLNode) -> Bool) -> HTMLNode? {
        for child in elements {
            if match(child) { return child }
            if let hit = child.first(where: match) { return hit }
        }
        return nil
    }

    func first(named local: String) -> HTMLNode? { first { $0.localName == local } }

    func all(named local: String) -> [HTMLNode] { descendants { $0.localName == local } }

    /// All the text below this element, as written (whitespace kept).
    var text: String {
        var out = ""
        func walk(_ node: HTMLNode) {
            for child in node.children {
                switch child {
                case .text(let t): out += t
                case .element(let e): walk(e)
                }
            }
        }
        walk(self)
        return out
    }

    /// The text with runs of whitespace made single spaces and the ends trimmed.
    var flatText: String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    func hasAncestor(where match: (HTMLNode) -> Bool) -> Bool {
        var node = parent
        while let n = node {
            if match(n) { return true }
            node = n.parent
        }
        return false
    }
}

nonisolated enum HTMLTree {
    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    /// Elements whose content is not markup.
    private static let rawTextElements: Set<String> = ["script", "style", "textarea", "title"]

    /// Parses a document into a root node named "#document".
    static func parse(_ source: String) -> HTMLNode {
        let root = HTMLNode(name: "#document")
        var stack: [HTMLNode] = [root]
        let s = Array(source.unicodeScalars)
        var i = 0
        var text = ""

        func flushText() {
            guard !text.isEmpty else { return }
            stack.last!.children.append(.text(decodeEntities(text)))
            text = ""
        }
        func starts(_ literal: String, at index: Int) -> Bool {
            var j = index
            for c in literal.unicodeScalars {
                guard j < s.count, s[j] == c || (c.properties.isLowercase && s[j] == Unicode.Scalar(c.value - 32)) else { return false }
                j += 1
            }
            return true
        }
        func skip(past literal: String, from index: Int) -> Int {
            var j = index
            while j < s.count {
                if starts(literal, at: j) { return j + literal.unicodeScalars.count }
                j += 1
            }
            return s.count
        }

        while i < s.count {
            let c = s[i]
            guard c == "<" else { text.unicodeScalars.append(c); i += 1; continue }
            if starts("<!--", at: i) { flushText(); i = skip(past: "-->", from: i + 4); continue }
            if starts("<![CDATA[", at: i) {
                flushText()
                let end = skip(past: "]]>", from: i + 9)
                let body = String(String.UnicodeScalarView(s[(i + 9)..<max(i + 9, end - 3)]))
                stack.last!.children.append(.text(body))
                i = end
                continue
            }
            if starts("<!", at: i) || starts("<?", at: i) { flushText(); i = skip(past: ">", from: i + 2); continue }

            let closing = i + 1 < s.count && s[i + 1] == "/"
            var j = i + (closing ? 2 : 1)
            let nameStart = j
            while j < s.count, !s[j].properties.isWhitespace, s[j] != ">", s[j] != "/" { j += 1 }
            let name = String(String.UnicodeScalarView(s[nameStart..<j])).lowercased()
            // "a < b" in text: not a tag.
            guard !name.isEmpty, let first = name.unicodeScalars.first, first.properties.isAlphabetic else {
                text.unicodeScalars.append(c)
                i += 1
                continue
            }
            flushText()

            if closing {
                i = skip(past: ">", from: j)
                if let index = stack.lastIndex(where: { $0.name == name }), index > 0 {
                    stack.removeSubrange(index...)
                }
                continue
            }

            // Attributes: name="value", name='value', name=value, or a bare name.
            var attributes: [String: String] = [:]
            var selfClosing = false
            while j < s.count {
                while j < s.count, s[j].properties.isWhitespace { j += 1 }
                guard j < s.count else { break }
                if s[j] == ">" { j += 1; break }
                if s[j] == "/" { selfClosing = true; j += 1; continue }
                let attrStart = j
                while j < s.count, !s[j].properties.isWhitespace, s[j] != "=", s[j] != ">", s[j] != "/" { j += 1 }
                let attrName = String(String.UnicodeScalarView(s[attrStart..<j])).lowercased()
                while j < s.count, s[j].properties.isWhitespace { j += 1 }
                var value = ""
                if j < s.count, s[j] == "=" {
                    j += 1
                    while j < s.count, s[j].properties.isWhitespace { j += 1 }
                    if j < s.count, s[j] == "\"" || s[j] == "'" {
                        let quote = s[j]
                        let valueStart = j + 1
                        j = valueStart
                        while j < s.count, s[j] != quote { j += 1 }
                        value = String(String.UnicodeScalarView(s[valueStart..<min(j, s.count)]))
                        j += 1
                    } else {
                        let valueStart = j
                        while j < s.count, !s[j].properties.isWhitespace, s[j] != ">" { j += 1 }
                        value = String(String.UnicodeScalarView(s[valueStart..<j]))
                    }
                }
                if !attrName.isEmpty, attributes[attrName] == nil { attributes[attrName] = decodeEntities(value) }
                if attrStart == j { j += 1 } // never stall on a stray character
            }
            i = j

            let element = HTMLNode(name: name, attributes: attributes)
            element.parent = stack.last
            stack.last!.children.append(.element(element))
            if selfClosing || voidElements.contains(name) { continue }
            if rawTextElements.contains(name) {
                // Up to the matching end tag, as text.
                var k = i
                while k < s.count, !(s[k] == "<" && starts("</\(name)", at: k)) { k += 1 }
                let body = String(String.UnicodeScalarView(s[i..<k]))
                if !body.isEmpty { element.children.append(.text(name == "title" ? decodeEntities(body) : body)) }
                i = k < s.count ? skip(past: ">", from: k) : k
                continue
            }
            stack.append(element)
        }
        flushText()
        return root
    }

    // MARK: Entities

    /// `&amp;`, `&#8212;`, `&#x2014;` and HTML's named entities; anything unknown stays as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(32).firstIndex(of: ";") {
                let name = after[..<semi]
                var scalar: Unicode.Scalar?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    scalar = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
                } else if name.hasPrefix("#") {
                    scalar = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
                } else if let named = entities[String(name)] {
                    out += named
                    rest = after[after.index(after: semi)...]
                    continue
                }
                if let scalar {
                    out.unicodeScalars.append(scalar)
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        out += rest
        return out
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "shy": "\u{00AD}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "hairsp": "\u{200A}", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”",
        "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›", "prime": "′", "Prime": "″",
        "bull": "•", "middot": "·", "dagger": "†", "Dagger": "‡", "sect": "§", "para": "¶", "copy": "©", "reg": "®",
        "trade": "™", "deg": "°", "plusmn": "±", "times": "×", "divide": "÷", "minus": "−", "frac12": "½", "frac14": "¼",
        "frac34": "¾", "sup1": "¹", "sup2": "²", "sup3": "³", "micro": "µ", "cent": "¢", "pound": "£", "euro": "€",
        "yen": "¥", "curren": "¤", "iexcl": "¡", "iquest": "¿", "ordf": "ª", "ordm": "º", "not": "¬", "macr": "¯",
        "acute": "´", "cedil": "¸", "uml": "¨", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔",
        "crarr": "↵", "lArr": "⇐", "rArr": "⇒", "hArr": "⇔", "infin": "∞", "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈",
        "equiv": "≡", "sum": "∑", "prod": "∏", "radic": "√", "part": "∂", "int": "∫", "isin": "∈", "empty": "∅",
        "loz": "◊", "spades": "♠", "clubs": "♣", "hearts": "♥", "diams": "♦", "oline": "‾", "frasl": "⁄",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï",
        "ETH": "Ð", "Ntilde": "Ñ", "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý", "THORN": "Þ", "szlig": "ß",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï",
        "eth": "ð", "ntilde": "ñ", "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "thorn": "þ", "yuml": "ÿ", "OElig": "Œ",
        "oelig": "œ", "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ", "fnof": "ƒ", "circ": "ˆ", "tilde": "˜",
        "Alpha": "Α", "Beta": "Β", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Pi": "Π", "Sigma": "Σ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "omicron": "ο", "pi": "π", "rho": "ρ", "sigma": "σ", "sigmaf": "ς", "tau": "τ", "upsilon": "υ", "phi": "φ",
        "chi": "χ", "psi": "ψ", "omega": "ω",
    ]
}
