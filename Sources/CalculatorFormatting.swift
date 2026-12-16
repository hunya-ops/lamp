import Foundation

extension Calculator {
    private static let maxPlainIntegerDigits = 24
    private static let maxSignificantDigits = 12

    static func formatResult(_ value: CalcValue, radix: RadixTarget) -> (display: String, copy: String)? {
        if radix == .decimal {
            return formatDecimalOrFloat(value)
        }
        guard let intVal = extractInteger(value) else { return nil }

        let base: Int
        let prefix: String
        switch radix {
        case .hex:
            base = 16
            prefix = "0x"
        case .binary:
            base = 2
            prefix = "0b"
        case .octal:
            base = 8
            prefix = "0o"
        case .decimal:
            return nil
        }

        let formatted: String
        switch intVal {
        case .unsigned(let u):
            let digits = String(u, radix: base, uppercase: true)
            formatted = "\(prefix)\(digits)"
        case .signed(let s):
            if s < 0 {
                let mag = s.magnitude
                let digits = String(mag, radix: base, uppercase: true)
                formatted = "-\(prefix)\(digits)"
            } else {
                let digits = String(s, radix: base, uppercase: true)
                formatted = "\(prefix)\(digits)"
            }
        }
        return (formatted, formatted)
    }

    static func cleanInexactDecimal(_ decimal: Decimal) -> Decimal? {
        guard !decimal.isNaN else { return nil }
        if decimal == 0 { return Decimal(0) }
        var copy = decimal
        NSDecimalCompact(&copy)
        let raw = NSDecimalString(&copy, posixLocale)
        let sign = raw.hasPrefix("-") ? "-" : ""
        guard let info = significantDigitsInfo(from: raw) else { return Decimal(0) }
        let rounded = roundDecimalDigits(info.digits, sigExp: info.sigExp, maxSigDigits: maxSignificantDigits)
        let (_, copyString) = formatPlainOrScientific(sign: sign, digits: rounded.digits, sigExp: rounded.sigExp)
        if let result = Decimal(string: copyString, locale: posixLocale), !result.isNaN {
            var compacted = result == 0 ? Decimal(0) : result
            NSDecimalCompact(&compacted)
            return compacted
        }
        return nil
    }

    private static func roundDecimalDigits(
        _ digits: String,
        sigExp: Int,
        maxSigDigits: Int
    ) -> (digits: String, sigExp: Int) {
        var chars = Array(digits)
        var resolvedExp = sigExp
        if chars.count > maxSigDigits {
            let roundUpDigit = chars[maxSigDigits]
            chars = Array(chars.prefix(maxSigDigits))
            if roundUpDigit >= "5" {
                var idx = chars.count - 1
                var carry = true
                while idx >= 0 && carry {
                    if chars[idx] == "9" {
                        chars[idx] = "0"
                        idx -= 1
                    } else if let scalar = chars[idx].asciiValue {
                        chars[idx] = Character(UnicodeScalar(scalar + 1))
                        carry = false
                    }
                }
                if carry {
                    chars.insert("1", at: 0)
                    chars.removeLast()
                    resolvedExp += 1
                }
            }
        }
        while chars.count > 1 && chars.last == "0" {
            chars.removeLast()
        }
        return (String(chars), resolvedExp)
    }

    private static func significantDigitsInfo(from rawDecimalString: String) -> (digits: String, sigExp: Int)? {
        let unsigned = rawDecimalString.hasPrefix("-") ? String(rawDecimalString.dropFirst()) : rawDecimalString
        let parts = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        let fracPart = parts.count > 1 ? String(parts[1]) : ""

        let strippedInt = String(intPart.drop(while: { $0 == "0" }))
        if !strippedInt.isEmpty {
            let combined = strippedInt + fracPart
            let sigExp = strippedInt.count - 1
            return (combined, sigExp)
        }

        var zeroPrefixCount = 0
        for ch in fracPart {
            if ch == "0" {
                zeroPrefixCount += 1
            } else {
                let rest = String(fracPart.dropFirst(zeroPrefixCount))
                let sigExp = -(zeroPrefixCount + 1)
                return (rest, sigExp)
            }
        }

        return nil
    }

    static func formatDecimalOrFloat(_ value: CalcValue) -> (display: String, copy: String)? {
        switch value.core {
        case .decimal(let d, let inexact):
            if inexact {
                if let cleaned = cleanInexactDecimal(d) {
                    return formatExactDecimal(cleaned)
                }
                return formatDouble(NSDecimalNumber(decimal: d).doubleValue)
            }
            return formatExactDecimal(d)
        case .double(let x):
            return formatDouble(x)
        }
    }

    private static func formatExactDecimal(_ decimal: Decimal) -> (display: String, copy: String)? {
        guard !decimal.isNaN else { return nil }
        if decimal == 0 { return ("0", "0") }

        var copy = decimal
        NSDecimalCompact(&copy)
        let raw = NSDecimalString(&copy, posixLocale)
        let isNegative = raw.hasPrefix("-")
        let unsigned = isNegative ? String(raw.dropFirst()) : raw

        let parts = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = parts[0].isEmpty ? "0" : String(parts[0])
        var fracPart = parts.count > 1 ? String(parts[1]) : ""
        while fracPart.hasSuffix("0") {
            fracPart.removeLast()
        }

        let isPureInteger = fracPart.isEmpty
        guard let sigInfo = significantDigitsInfo(from: unsigned) else {
            return ("0", "0")
        }

        let totalPlainDigits = intPart.count + fracPart.count
        let usePlain = (isPureInteger && intPart.count <= maxPlainIntegerDigits)
            || (sigInfo.sigExp >= -6 && sigInfo.sigExp < 15 && totalPlainDigits <= maxPlainIntegerDigits)

        let sign = isNegative ? "-" : ""
        if usePlain {
            let rawInt = intPart
            let groupedInt = groupThousands(rawInt)
            if fracPart.isEmpty {
                return (sign + groupedInt, sign + rawInt)
            }
            return ("\(sign)\(groupedInt).\(fracPart)", "\(sign)\(rawInt).\(fracPart)")
        }

        let rounded = roundDecimalDigits(sigInfo.digits, sigExp: sigInfo.sigExp, maxSigDigits: maxSignificantDigits)
        return formatPlainOrScientific(sign: sign, digits: rounded.digits, sigExp: rounded.sigExp)
    }

    private static func formatDouble(_ value: Double) -> (display: String, copy: String)? {
        guard value.isFinite else { return nil }
        if value == 0 { return ("0", "0") }

        let sign = value < 0 ? "-" : ""
        let absValue = Swift.abs(value)
        if let parsed = parseScientificComponents(String(format: "%.11e", absValue)) {
            return formatPlainOrScientific(sign: sign, digits: parsed.digits, sigExp: parsed.exp)
        }

        let formatter = NumberFormatter()
        formatter.locale = posixLocale
        formatter.numberStyle = .scientific
        formatter.usesSignificantDigits = true
        formatter.minimumSignificantDigits = 1
        formatter.maximumSignificantDigits = maxSignificantDigits
        formatter.minimumIntegerDigits = 1
        formatter.maximumIntegerDigits = 1
        formatter.roundingMode = .halfUp
        formatter.exponentSymbol = "e"
        formatter.groupingSeparator = ""
        formatter.usesGroupingSeparator = false
        if let formatted = formatter.string(from: NSNumber(value: absValue)),
           let parsed = parseScientificComponents(formatted) {
            return formatPlainOrScientific(sign: sign, digits: parsed.digits, sigExp: parsed.exp)
        }

        return nil
    }

    private static func parseScientificComponents(_ text: String) -> (digits: String, exp: Int)? {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ",", with: ".")
        let components = normalized.split(separator: "e", maxSplits: 1)
        guard components.count == 2, let exp = Int(components[1]) else { return nil }

        var trimmedDigits = components[0].filter { $0 != "." }
        guard !trimmedDigits.isEmpty, trimmedDigits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        while trimmedDigits.count > 1 && trimmedDigits.hasSuffix("0") {
            trimmedDigits.removeLast()
        }
        return (trimmedDigits, exp)
    }

    private static func formatPlainOrScientific(
        sign: String,
        digits: String,
        sigExp: Int
    ) -> (display: String, copy: String) {
        if sigExp >= -6 && sigExp < 15 {
            var trimmedDigits = digits
            while trimmedDigits.count > 1 && trimmedDigits.hasSuffix("0") {
                trimmedDigits.removeLast()
            }

            let rawInt: String
            let fracPart: String
            if sigExp < 0 {
                rawInt = "0"
                fracPart = String(repeating: "0", count: -sigExp - 1) + trimmedDigits
            } else {
                let intCount = sigExp + 1
                if trimmedDigits.count <= intCount {
                    rawInt = trimmedDigits + String(repeating: "0", count: intCount - trimmedDigits.count)
                    fracPart = ""
                } else {
                    rawInt = String(trimmedDigits.prefix(intCount))
                    fracPart = String(trimmedDigits.dropFirst(intCount))
                }
            }

            let groupedInt = groupThousands(rawInt)
            if fracPart.isEmpty {
                return (sign + groupedInt, sign + rawInt)
            }
            return ("\(sign)\(groupedInt).\(fracPart)", "\(sign)\(rawInt).\(fracPart)")
        }

        let sci = formatScientific(sign: sign, digits: digits, sigExp: sigExp)
        return (sci, sci)
    }

    private static func formatScientific(sign: String, digits: String, sigExp: Int) -> String {
        var trimmed = digits
        while trimmed.count > 1 && trimmed.hasSuffix("0") {
            trimmed.removeLast()
        }
        if trimmed.count <= 1 {
            return "\(sign)\(trimmed)e\(sigExp)"
        }
        let first = trimmed.prefix(1)
        let rest = trimmed.dropFirst()
        return "\(sign)\(first).\(rest)e\(sigExp)"
    }

    private static func groupThousands(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        var result = ""
        result.reserveCapacity(digits.count + (digits.count - 1) / 3)
        let count = digits.count
        for (offset, ch) in digits.enumerated() {
            if offset > 0 && (count - offset) % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return result
    }

    static func formatExpression(
        tokens: [AnnotatedToken],
        autoClosedParens: Int,
        radixTarget: RadixTarget?
    ) -> String {
        var out = ""
        for token in tokens {
            switch token.kind {
            case .plus, .minus:
                if token.isUnary {
                    out.append(token.display)
                } else {
                    out.append(" \(token.display) ")
                }
            case .multiply, .divide, .mod, .of, .shiftLeft, .shiftRight, .bitAnd, .bitOr:
                out.append(" \(token.display) ")
            case .percent:
                if token.isBinaryModulo {
                    out.append(" % ")
                } else {
                    out.append("%")
                }
            case .comma:
                out.append(", ")
            default:
                out.append(token.display)
            }
        }
        if autoClosedParens > 0 {
            out.append(String(repeating: ")", count: autoClosedParens))
        }
        if let radixTarget {
            out.append(" → \(radixTarget.label)")
        }
        return out
    }
}
