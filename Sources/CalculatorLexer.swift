import Foundation

extension Calculator {
    private static let maxTokens = 256

    // MARK: - Normalization & Prefix/Suffix Parsing

    enum RadixTarget: Equatable {
        case hex
        case binary
        case octal
        case decimal

        var label: String {
            switch self {
            case .hex: "hex"
            case .binary: "bin"
            case .octal: "oct"
            case .decimal: "dec"
            }
        }
    }

    struct StrippedInput {
        let expression: String
        let hasExplicitEquals: Bool
        let radixTarget: RadixTarget?
    }

    static func normalizeInput(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        for character in input {
            switch character {
            case "\u{3000}":
                result.append(" ")
            case "×", "·", "•":
                result.append("*")
            case "÷":
                result.append("/")
            case "−", "–":
                result.append("-")
            default:
                if let scalar = character.unicodeScalars.first,
                   character.unicodeScalars.count == 1,
                   scalar.value >= 0xFF01 && scalar.value <= 0xFF5E,
                   let mapped = UnicodeScalar(scalar.value - 0xFEE0) {
                    result.append(Character(mapped))
                } else {
                    result.append(character)
                }
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripEqualsAndRadix(_ input: String) -> StrippedInput? {
        var text = input
        var hasExplicitEquals = false

        if text.hasPrefix("=") {
            hasExplicitEquals = true
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.hasSuffix("=") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !text.isEmpty, !text.contains("=") else { return nil }

        let (expression, radixTarget) = extractRadixSuffix(from: text)
        let finalExpression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalExpression.isEmpty else { return nil }

        return StrippedInput(
            expression: finalExpression,
            hasExplicitEquals: hasExplicitEquals,
            radixTarget: radixTarget
        )
    }

    private static func parseRadixTarget(_ keyword: String) -> RadixTarget? {
        switch keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hex", "hexadecimal", "十六进制", "16进制":
            return .hex
        case "bin", "binary", "二进制", "2进制":
            return .binary
        case "oct", "octal", "八进制", "8进制":
            return .octal
        case "dec", "decimal", "十进制", "10进制":
            return .decimal
        default:
            return nil
        }
    }

    private static func extractRadixSuffix(from text: String) -> (String, RadixTarget?) {
        if let arrowRange = text.range(of: "->", options: .backwards) {
            let lhs = String(text[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rhs = String(text[arrowRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !lhs.isEmpty, let target = parseRadixTarget(rhs) {
                return (lhs, target)
            }
        }

        let targetKeywords = [
            "hexadecimal", "hex", "十六进制", "16进制",
            "binary", "bin", "二进制", "2进制",
            "octal", "oct", "八进制", "8进制",
            "decimal", "dec", "十进制", "10进制",
        ]

        let lowercased = text.lowercased()
        for keyword in targetKeywords {
            guard lowercased.hasSuffix(keyword) else { continue }
            let targetStart = text.index(text.endIndex, offsetBy: -keyword.count)
            let prefixWithSep = String(text[..<targetStart])
            let trimmedBeforeTarget = prefixWithSep.replacingOccurrences(
                of: #"[ \t]+$"#,
                with: "",
                options: .regularExpression
            )
            let lowerPrefix = trimmedBeforeTarget.lowercased()

            if lowerPrefix.hasSuffix("转") {
                let lhs = String(trimmedBeforeTarget.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !lhs.isEmpty, let target = parseRadixTarget(keyword) {
                    return (lhs, target)
                }
            }

            for separator in ["in", "to"] {
                guard lowerPrefix.hasSuffix(separator) else { continue }
                let sepStart = trimmedBeforeTarget.index(trimmedBeforeTarget.endIndex, offsetBy: -separator.count)
                let hadTrailingSpaceAfterSep = prefixWithSep.count > trimmedBeforeTarget.count
                let beforeSep = trimmedBeforeTarget[..<sepStart]
                let hadLeadingSpaceBeforeSep = beforeSep.last?.isWhitespace == true
                if hadTrailingSpaceAfterSep && hadLeadingSpaceBeforeSep {
                    let lhs = beforeSep.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !lhs.isEmpty, let target = parseRadixTarget(keyword) {
                        return (lhs, target)
                    }
                }
            }
        }

        return (text, nil)
    }

    // MARK: - Lexer

    enum ConstantKind {
        case pi
        case e
        case tau
    }

    enum FunctionKind {
        case sqrt
        case cbrt
        case abs
        case sin
        case cos
        case tan
        case sind
        case cosd
        case tand
        case asin
        case acos
        case atan
        case sinh
        case cosh
        case tanh
        case ln
        case log
        case log10
        case log2
        case exp
        case floor
        case ceil
        case trunc
        case round
        case deg
        case rad
        case pow
        case mod
        case min
        case max
        case sum
        case avg

        var supportsMultipleArgs: Bool {
            switch self {
            case .log, .round, .pow, .mod, .min, .max, .sum, .avg:
                true
            default:
                false
            }
        }
    }

    enum TokenKind: Equatable {
        case number(CalcValue)
        case constant(ConstantKind)
        case function(FunctionKind)
        case plus
        case minus
        case multiply
        case divide
        case power
        case percent
        case mod
        case of
        case factorial
        case degree
        case sqrtPrefix
        case shiftLeft
        case shiftRight
        case bitAnd
        case bitOr
        case leftParen
        case rightParen
        case comma

        var canEndOperand: Bool {
            switch self {
            case .number, .constant, .rightParen, .percent, .factorial, .degree:
                true
            default:
                false
            }
        }

        var canStartPrimary: Bool {
            switch self {
            case .number, .constant, .function, .sqrtPrefix, .leftParen:
                true
            default:
                false
            }
        }

        var canStartImplicitMultiplication: Bool {
            switch self {
            case .leftParen, .sqrtPrefix, .constant, .function:
                true
            default:
                false
            }
        }
    }

    struct LexToken {
        let kind: TokenKind
        let display: String
    }

    struct LexResult {
        let tokens: [LexToken]
        let hasConvertedLiteral: Bool
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isIdentifierStart(_ scalar: UnicodeScalar) -> Bool {
        isASCIILetter(scalar) || scalar.value == 0x5F
    }

    private static func isIdentifierContinue(_ scalar: UnicodeScalar) -> Bool {
        isASCIILetter(scalar) || isASCIIDigit(scalar) || scalar.value == 0x5F
    }

    private static func radixDigitValue(_ scalar: UnicodeScalar, radix: Int) -> Int? {
        let value: Int?
        switch scalar.value {
        case 0x30...0x39:
            value = Int(scalar.value - 0x30)
        case 0x41...0x46:
            value = Int(scalar.value - 0x41) + 10
        case 0x61...0x66:
            value = Int(scalar.value - 0x61) + 10
        default:
            value = nil
        }
        guard let value, value < radix else { return nil }
        return value
    }

    static func tokenize(_ input: String) -> LexResult? {
        let scalars = Array(input.unicodeScalars)
        var index = 0
        var tokens: [LexToken] = []
        var parenMultiArgStack: [Bool] = []
        var hasConvertedLiteral = false

        func peek(_ offset: Int = 0) -> UnicodeScalar? {
            let target = index + offset
            guard target >= 0 && target < scalars.count else { return nil }
            return scalars[target]
        }

        func appendToken(_ kind: TokenKind, _ display: String) -> Bool {
            guard tokens.count < maxTokens else { return false }
            tokens.append(LexToken(kind: kind, display: display))
            return true
        }

        while index < scalars.count {
            let current = scalars[index]
            if current.properties.isWhitespace {
                index += 1
                continue
            }

            if current == "π" || current == "Π" {
                guard appendToken(.constant(.pi), "π") else { return nil }
                index += 1
                continue
            }
            if current == "τ" {
                guard appendToken(.constant(.tau), "τ") else { return nil }
                index += 1
                continue
            }
            if current == "√" {
                guard appendToken(.sqrtPrefix, "√") else { return nil }
                index += 1
                continue
            }
            if current == "°" {
                guard appendToken(.degree, "°") else { return nil }
                index += 1
                continue
            }

            if isASCIIDigit(current) || (current == "." && peek(1).map(isASCIIDigit) == true) {
                let insideMultiArg = parenMultiArgStack.last == true
                guard let scanned = scanNumber(
                    scalars: scalars,
                    startIndex: index,
                    allowThousandsCommas: !insideMultiArg
                ) else {
                    return nil
                }
                if scanned.isConvertedLiteral {
                    hasConvertedLiteral = true
                }
                guard appendToken(.number(scanned.value), scanned.display) else { return nil }
                index = scanned.nextIndex
                continue
            }

            if (current == "x" || current == "X"),
               tokens.last?.kind.canEndOperand == true,
               peek(1).map(isASCIILetter) != true {
                guard appendToken(.multiply, "×") else { return nil }
                index += 1
                continue
            }

            if isIdentifierStart(current) {
                let start = index
                index += 1
                while let next = peek(), isIdentifierContinue(next) {
                    index += 1
                }
                let raw = String(scalars[start..<index].map(Character.init))
                let lower = raw.lowercased()

                if let constant = constantKind(for: lower) {
                    guard appendToken(.constant(constant), raw) else { return nil }
                    continue
                }
                if lower == "mod" {
                    if tokens.last?.kind.canEndOperand == true {
                        guard appendToken(.mod, "mod") else { return nil }
                    } else {
                        guard appendToken(.function(.mod), "mod") else { return nil }
                    }
                    continue
                }
                if lower == "of" {
                    guard tokens.last?.kind.canEndOperand == true else { return nil }
                    guard appendToken(.of, "of") else { return nil }
                    continue
                }
                if let function = functionKind(for: lower) {
                    guard appendToken(.function(function), lower) else { return nil }
                    continue
                }
                return nil
            }

            switch current {
            case "+":
                guard appendToken(.plus, "+") else { return nil }
                index += 1
            case "-":
                guard appendToken(.minus, "-") else { return nil }
                index += 1
            case "*":
                if peek(1) == "*" {
                    guard appendToken(.power, "^") else { return nil }
                    index += 2
                } else {
                    guard appendToken(.multiply, "×") else { return nil }
                    index += 1
                }
            case "/":
                guard appendToken(.divide, "÷") else { return nil }
                index += 1
            case "^":
                guard appendToken(.power, "^") else { return nil }
                index += 1
            case "%":
                guard appendToken(.percent, "%") else { return nil }
                index += 1
            case "!":
                guard appendToken(.factorial, "!") else { return nil }
                index += 1
            case "&":
                guard appendToken(.bitAnd, "&") else { return nil }
                index += 1
            case "|":
                guard appendToken(.bitOr, "|") else { return nil }
                index += 1
            case "<":
                guard peek(1) == "<" else { return nil }
                guard appendToken(.shiftLeft, "<<") else { return nil }
                index += 2
            case ">":
                guard peek(1) == ">" else { return nil }
                guard appendToken(.shiftRight, ">>") else { return nil }
                index += 2
            case "(":
                let isMultiArg: Bool
                if case .function(let fn) = tokens.last?.kind {
                    isMultiArg = fn.supportsMultipleArgs
                } else {
                    isMultiArg = false
                }
                parenMultiArgStack.append(isMultiArg)
                guard appendToken(.leftParen, "(") else { return nil }
                index += 1
            case ")":
                if !parenMultiArgStack.isEmpty {
                    parenMultiArgStack.removeLast()
                }
                guard appendToken(.rightParen, ")") else { return nil }
                index += 1
            case ",":
                guard appendToken(.comma, ",") else { return nil }
                index += 1
            default:
                return nil
            }
        }

        return LexResult(tokens: tokens, hasConvertedLiteral: hasConvertedLiteral)
    }

    private struct ScannedNumber {
        let value: CalcValue
        let display: String
        let nextIndex: Int
        let isConvertedLiteral: Bool
    }

    private static func scanNumber(
        scalars: [UnicodeScalar],
        startIndex: Int,
        allowThousandsCommas: Bool
    ) -> ScannedNumber? {
        func at(_ idx: Int) -> UnicodeScalar? {
            guard idx >= 0 && idx < scalars.count else { return nil }
            return scalars[idx]
        }

        // Check radix prefix: 0x, 0b, 0o
        if at(startIndex) == "0", let prefix = at(startIndex + 1) {
            let radix: Int?
            let canonicalPrefix: String
            switch prefix {
            case "x", "X":
                radix = 16
                canonicalPrefix = "0x"
            case "b", "B":
                radix = 2
                canonicalPrefix = "0b"
            case "o", "O":
                radix = 8
                canonicalPrefix = "0o"
            default:
                radix = nil
                canonicalPrefix = ""
            }

            if let radix {
                var idx = startIndex + 2
                var digits = ""
                var lastWasUnderscore = false
                while idx < scalars.count {
                    let s = scalars[idx]
                    if s == "_" {
                        guard !digits.isEmpty, !lastWasUnderscore else { return nil }
                        lastWasUnderscore = true
                        idx += 1
                        continue
                    }
                    if radixDigitValue(s, radix: radix) != nil {
                        digits.append(Character(s))
                        lastWasUnderscore = false
                        idx += 1
                    } else {
                        break
                    }
                }
                guard !digits.isEmpty, !lastWasUnderscore else { return nil }
                if let next = at(idx), next == "." || isIdentifierStart(next) || isASCIIDigit(next) {
                    return nil
                }
                guard let value = decimalFromRadixDigits(digits, radix: radix) else { return nil }
                let displayDigits = radix == 16 ? digits.uppercased() : digits
                return ScannedNumber(
                    value: CalcValue(core: .decimal(value, inexact: false)),
                    display: canonicalPrefix + displayDigits,
                    nextIndex: idx,
                    isConvertedLiteral: true
                )
            }
        }

        var idx = startIndex
        var integerDigits = ""
        var displayText = ""
        var usedUnderscores = false
        var usedCommas = false

        if at(idx) != "." {
            var currentGroupCount = 0
            var lastWasUnderscore = false

            while idx < scalars.count {
                let s = scalars[idx]
                if isASCIIDigit(s) {
                    integerDigits.append(Character(s))
                    displayText.append(Character(s))
                    currentGroupCount += 1
                    lastWasUnderscore = false
                    idx += 1
                } else if s == "_" {
                    guard !usedCommas, !integerDigits.isEmpty, !lastWasUnderscore else { return nil }
                    usedUnderscores = true
                    lastWasUnderscore = true
                    idx += 1
                } else if s == ",", allowThousandsCommas, !usedUnderscores {
                    let validLeadingGroup = usedCommas
                        ? (currentGroupCount == 3)
                        : (currentGroupCount >= 1 && currentGroupCount <= 3 && integerDigits.first != "0")
                    let nextThreeDigits = (1...3).allSatisfy { at(idx + $0).map(isASCIIDigit) == true }
                    let fourthNotDigit = at(idx + 4).map(isASCIIDigit) != true
                    if validLeadingGroup && nextThreeDigits && fourthNotDigit {
                        usedCommas = true
                        displayText.append(",")
                        currentGroupCount = 0
                        idx += 1
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            if lastWasUnderscore { return nil }
            if usedCommas && currentGroupCount != 3 { return nil }
        }

        var fractionDigits = ""
        if at(idx) == "." {
            guard at(idx + 1).map(isASCIIDigit) == true else { return nil }
            idx += 1
            if integerDigits.isEmpty {
                displayText.append("0")
            }
            displayText.append(".")
            var lastWasUnderscore = false
            while idx < scalars.count {
                let s = scalars[idx]
                if isASCIIDigit(s) {
                    fractionDigits.append(Character(s))
                    displayText.append(Character(s))
                    lastWasUnderscore = false
                    idx += 1
                } else if s == "_" {
                    guard !fractionDigits.isEmpty, !lastWasUnderscore else { return nil }
                    lastWasUnderscore = true
                    idx += 1
                } else {
                    break
                }
            }
            if lastWasUnderscore || fractionDigits.isEmpty { return nil }
        }

        guard !integerDigits.isEmpty || !fractionDigits.isEmpty else { return nil }

        // Reject malformed trailing dot like 1.2.3
        if at(idx) == "." { return nil }

        var exponentString = ""
        var isScientific = false
        if let expChar = at(idx), expChar == "e" || expChar == "E" {
            var expIdx = idx + 1
            var expSign = ""
            if let signChar = at(expIdx), signChar == "+" || signChar == "-" {
                expSign = String(Character(signChar))
                expIdx += 1
            }
            var expDigits = ""
            while let digit = at(expIdx), isASCIIDigit(digit) {
                expDigits.append(Character(digit))
                expIdx += 1
            }
            if !expDigits.isEmpty {
                isScientific = true
                exponentString = "e" + expSign + expDigits
                displayText.append("e" + expSign + expDigits)
                idx = expIdx
            }
        }

        let canonicalString = (integerDigits.isEmpty ? "0" : integerDigits)
            + (fractionDigits.isEmpty ? "" : ".\(fractionDigits)")
            + exponentString

        if let decimal = Decimal(string: canonicalString, locale: posixLocale), !decimal.isNaN {
            var normalizedDecimal = decimal
            if normalizedDecimal == 0 { normalizedDecimal = 0 }
            NSDecimalCompact(&normalizedDecimal)
            return ScannedNumber(
                value: CalcValue(core: .decimal(normalizedDecimal, inexact: false)),
                display: displayText,
                nextIndex: idx,
                isConvertedLiteral: isScientific
            )
        }

        if let doubleVal = Double(canonicalString), doubleVal.isFinite {
            let clean = doubleVal == 0 ? 0.0 : doubleVal
            return ScannedNumber(
                value: CalcValue(core: .double(clean)),
                display: displayText,
                nextIndex: idx,
                isConvertedLiteral: isScientific
            )
        }

        return nil
    }

    private static func decimalFromRadixDigits(_ digits: String, radix: Int) -> Decimal? {
        if let exactUInt64 = UInt64(digits, radix: radix) {
            return Decimal(exactUInt64)
        }
        var acc = Decimal(0)
        var base = Decimal(radix)
        for scalar in digits.unicodeScalars {
            guard let digit = radixDigitValue(scalar, radix: radix) else { return nil }
            var multiplied = Decimal(0)
            let mulErr = NSDecimalMultiply(&multiplied, &acc, &base, .plain)
            guard mulErr == .noError else { return nil }
            var d = Decimal(digit)
            var summed = Decimal(0)
            let addErr = NSDecimalAdd(&summed, &multiplied, &d, .plain)
            guard addErr == .noError else { return nil }
            acc = summed
        }
        NSDecimalCompact(&acc)
        return acc
    }

    private static func constantKind(for lower: String) -> ConstantKind? {
        switch lower {
        case "pi": .pi
        case "e": .e
        case "tau": .tau
        default: nil
        }
    }

    private static func functionKind(for lower: String) -> FunctionKind? {
        switch lower {
        case "sqrt": .sqrt
        case "cbrt": .cbrt
        case "abs": .abs
        case "sin": .sin
        case "cos": .cos
        case "tan": .tan
        case "sind": .sind
        case "cosd": .cosd
        case "tand": .tand
        case "asin": .asin
        case "acos": .acos
        case "atan": .atan
        case "sinh": .sinh
        case "cosh": .cosh
        case "tanh": .tanh
        case "ln": .ln
        case "log": .log
        case "log10": .log10
        case "log2": .log2
        case "exp": .exp
        case "floor": .floor
        case "ceil": .ceil
        case "trunc": .trunc
        case "round": .round
        case "deg": .deg
        case "rad": .rad
        case "pow": .pow
        case "mod": .mod
        case "min": .min
        case "max": .max
        case "sum": .sum
        case "avg": .avg
        default: nil
        }
    }
}
