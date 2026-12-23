/// The host of an `http(s)` link as the JDK's `java.net.URI` reads it from the authority alone,
/// ported so a hostile authority gets the answer Android's tests pin. `URL` does not.
package enum UriHost {

    /// Nil where the link has no `letters://`, or the parser refuses or finds no server host.
    package static func of(link: Substring.UnicodeScalarView) -> String? {
        var index = link.startIndex
        while index < link.endIndex, isLetter(link[index]) { link.formIndex(after: &index) }
        guard index > link.startIndex, link[index...].starts(with: "://".unicodeScalars) else { return nil }
        let start = link.index(index, offsetBy: 3)
        let authority = link[start...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return Parser(Array(authority)).serverHost()
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) || isDigit(scalar)
    }

    private static func isHex(_ scalar: Unicode.Scalar) -> Bool {
        isDigit(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }

    // unreserved plus `;:&=+$,`
    private static func isUserInfo(_ scalar: Unicode.Scalar) -> Bool {
        isAlphanumeric(scalar) || "-_.!~*'();:&=+$,".unicodeScalars.contains(scalar)
    }

    /// Past 128 anything but a space or a control stands where an escape may.
    private static func isOther(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value > 128 else { return false }
        switch scalar.properties.generalCategory {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
    }

    private struct Parser {
        let text: [Unicode.Scalar]

        init(_ text: [Unicode.Scalar]) { self.text = text }

        private func isEscape(at index: Int, before end: Int) -> Bool {
            index + 2 < end && text[index] == "%" && isHex(text[index + 1]) && isHex(text[index + 2])
        }

        private func isUserInfoRun(_ range: Range<Int>) -> Bool {
            var index = range.lowerBound
            while index < range.upperBound {
                if isUserInfo(text[index]) || isOther(text[index]) {
                    index += 1
                } else if isEscape(at: index, before: range.upperBound) {
                    index += 3
                } else {
                    return false
                }
            }
            return true
        }

        private func at(_ index: Int, _ scalar: Unicode.Scalar) -> Bool {
            index < text.count && text[index] == scalar
        }

        private func end(from start: Int, while matches: (Unicode.Scalar) -> Bool) -> Int {
            var index = start
            while index < text.count, matches(text[index]) { index += 1 }
            return index
        }

        private func slice(_ range: Range<Int>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: text[range])
            return String(view)
        }

        // `[userinfo@]host[:port]`, the whole authority or nothing.
        func serverHost() -> String? {
            var start = 0
            if let at = text.firstIndex(of: "@") {
                guard isUserInfoRun(0..<at) else { return nil }
                start = at + 1
            }
            guard let range = at(start, "[") ? bracketed(from: start) : ipv4(from: start) ?? hostname(from: start)
            else { return nil }
            var index = range.upperBound
            if at(index, ":") {
                let digits = end(from: index + 1, while: isDigit)
                guard digits == text.count else { return nil }
                if digits > index + 1, Int32(slice(index + 1..<digits)) == nil { return nil }
                index = digits
            }
            return index == text.count ? slice(range) : nil
        }

        private func hostname(from start: Int) -> Range<Int>? {
            var index = start
            var lastLabel: Int?
            repeat {
                let alphanumeric = end(from: index, while: isAlphanumeric)
                if alphanumeric <= index { break }
                lastLabel = index
                index = end(from: alphanumeric) { isAlphanumeric($0) || $0 == "-" }
                if text[index - 1] == "-" { return nil }
                if !at(index, ".") { break }
                index += 1
            } while index < text.count
            if index < text.count, !at(index, ":") { return nil }
            guard let lastLabel else { return nil }
            // The rightmost label of a qualified name starts with a letter.
            if lastLabel > start, !isLetter(text[lastLabel]) { return nil }
            return start..<index
        }

        private func ipv4(from start: Int) -> Range<Int>? {
            guard let index = dottedQuad(from: start), index == text.count || at(index, ":") else { return nil }
            return start..<index
        }

        /// The end of four bytes and three dots that use up the run of digits and dots at `start`.
        private func dottedQuad(from start: Int) -> Int? {
            let limit = end(from: start) { isDigit($0) || $0 == "." }
            var index = start
            for part in 0..<4 {
                if part > 0 {
                    guard index < limit, text[index] == "." else { return nil }
                    index += 1
                }
                var value = 0
                let first = index
                while index < limit, isDigit(text[index]) {
                    value = min(256, value * 10 + Int(text[index].value - 48))
                    index += 1
                }
                guard index > first, value <= 255 else { return nil }
            }
            return index == limit ? index : nil
        }

        private func bracketed(from start: Int) -> Range<Int>? {
            guard let close = text[(start + 1)...].firstIndex(of: "]"), close > start + 1 else { return nil }
            var address = start + 1..<close
            if let percent = text[address].firstIndex(of: "%"), percent > address.lowerBound {
                let scope = text[(percent + 1)..<close]
                guard !scope.isEmpty, scope.allSatisfy({ isAlphanumeric($0) || $0 == "_" || $0 == "." })
                else { return nil }
                address = address.lowerBound..<percent
            }
            return isIPv6(address) ? start..<(close + 1) : nil
        }

        // Sixteen bytes: up to eight hex groups, one `::`, and an IPv4 tail.
        private func isIPv6(_ range: Range<Int>) -> Bool {
            var groups = text[range].split(separator: ":", maxSplits: 10, omittingEmptySubsequences: false)
                .map { Array($0) }
            guard groups.count >= 3, groups.count <= 10 else { return false }
            var compressed = false
            if groups.first?.isEmpty == true {
                guard groups[1].isEmpty else { return false }
                groups.removeFirst()
            }
            if groups.last?.isEmpty == true {
                guard groups.count >= 2, groups[groups.count - 2].isEmpty else { return false }
                groups.removeLast()
            }
            var bytes = 0
            for (position, group) in groups.enumerated() {
                if group.isEmpty {
                    if compressed { return false }
                    compressed = true
                } else if position == groups.count - 1, group.contains(".") {
                    let tail = Parser(group)
                    guard tail.dottedQuad(from: 0) == group.count else { return false }
                    bytes += 4
                } else {
                    guard group.count <= 4, group.allSatisfy(isHex) else { return false }
                    bytes += 2
                }
            }
            return compressed ? bytes < 16 : bytes == 16
        }
    }
}
