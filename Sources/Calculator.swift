import Foundation

struct CalculatorResult: Equatable, Sendable {
    let expression: String
    let displayValue: String
    let copyValue: String
}

enum Calculator {
    private static let maxInputLength = 512
    private static let maxTokens = 256
    private static let maxParserDepth = 64
    private static let maxSignificantDigits = 12
    private static let maxPlainIntegerDigits = 24
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func evaluate(_ input: String) -> CalculatorResult? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxInputLength else { return nil }

        let normalized = normalizeInput(trimmed)
        guard !normalized.isEmpty else { return nil }

        guard let stripped = stripEqualsAndRadix(normalized) else { return nil }
        guard let lexed = tokenize(stripped.expression), !lexed.tokens.isEmpty else { return nil }

        var parser = Parser(
            tokens: lexed.tokens,
            hasExplicitEquals: stripped.hasExplicitEquals,
            hasRadixTarget: stripped.radixTarget != nil,
            hasConvertedLiteral: lexed.hasConvertedLiteral
        )
        guard let evaluated = parser.parse() else { return nil }

        let formatted: (display: String, copy: String)?
        if let radixTarget = stripped.radixTarget {
            formatted = formatResult(evaluated.value, radix: radixTarget)
        } else {
            formatted = formatDecimalOrFloat(evaluated.value)
        }
        guard let formatted else { return nil }

        let pretty = formatExpression(
            tokens: evaluated.annotatedTokens,
            autoClosedParens: evaluated.autoClosedParens,
            radixTarget: stripped.radixTarget
        )
        return CalculatorResult(
            expression: pretty,
            displayValue: formatted.display,
            copyValue: formatted.copy
        )
    }

    // MARK: - Normalization & Prefix/Suffix Parsing

    private enum RadixTarget: Equatable {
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

    private struct StrippedInput {
        let expression: String
        let hasExplicitEquals: Bool
        let radixTarget: RadixTarget?
    }

    private static func normalizeInput(_ input: String) -> String {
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

    private static func stripEqualsAndRadix(_ input: String) -> StrippedInput? {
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

    private enum ConstantKind {
        case pi
        case e
        case tau
    }

    private enum FunctionKind {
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

    private enum TokenKind: Equatable {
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

    private struct LexToken {
        let kind: TokenKind
        let display: String
    }

    private struct LexResult {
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

    private static func tokenize(_ input: String) -> LexResult? {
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

    // MARK: - Numeric Core & Arithmetic

    private enum NumericCore: Equatable {
        case decimal(Decimal, inexact: Bool)
        case double(Double)
    }

    private struct CalcValue: Equatable {
        var core: NumericCore
        var isPercent: Bool = false

        var doubleValue: Double {
            switch core {
            case .decimal(let d, _):
                let v = NSDecimalNumber(decimal: d).doubleValue
                return v == 0 ? 0.0 : v
            case .double(let x):
                return x == 0 ? 0.0 : x
            }
        }
    }

    private static func makeDoubleValue(_ value: Double) -> CalcValue? {
        guard value.isFinite else { return nil }
        return CalcValue(core: .double(value == 0 ? 0.0 : value))
    }

    private static func makeDecimalValue(_ value: Decimal, inexact: Bool) -> CalcValue? {
        guard !value.isNaN else { return nil }
        var normalized = value == 0 ? Decimal(0) : value
        NSDecimalCompact(&normalized)
        return CalcValue(core: .decimal(normalized, inexact: inexact))
    }

    private static func add(_ lhs: CalcValue, _ rhs: CalcValue, applyPercentageSugar: Bool) -> CalcValue? {
        if applyPercentageSugar && !lhs.isPercent && rhs.isPercent {
            guard let delta = multiply(lhs, rhs) else { return nil }
            return addRaw(lhs, delta, resultIsPercent: false)
        }
        return addRaw(lhs, rhs, resultIsPercent: applyPercentageSugar && lhs.isPercent && rhs.isPercent)
    }

    private static func subtract(_ lhs: CalcValue, _ rhs: CalcValue, applyPercentageSugar: Bool) -> CalcValue? {
        if applyPercentageSugar && !lhs.isPercent && rhs.isPercent {
            guard let delta = multiply(lhs, rhs) else { return nil }
            return subtractRaw(lhs, delta, resultIsPercent: false)
        }
        return subtractRaw(lhs, rhs, resultIsPercent: applyPercentageSugar && lhs.isPercent && rhs.isPercent)
    }

    private static func addRaw(_ lhs: CalcValue, _ rhs: CalcValue, resultIsPercent: Bool) -> CalcValue? {
        if case .decimal(var l, let lInexact) = lhs.core,
           case .decimal(var r, let rInexact) = rhs.core {
            var out = Decimal(0)
            let err = NSDecimalAdd(&out, &l, &r, .plain)
            switch err {
            case .noError:
                guard var val = makeDecimalValue(out, inexact: lInexact || rInexact) else { return nil }
                val.isPercent = resultIsPercent
                return val
            case .lossOfPrecision:
                guard var val = makeDecimalValue(out, inexact: true) else { return nil }
                val.isPercent = resultIsPercent
                return val
            case .overflow, .underflow:
                break
            case .divideByZero:
                return nil
            @unknown default:
                break
            }
        }
        guard var val = makeDoubleValue(lhs.doubleValue + rhs.doubleValue) else { return nil }
        val.isPercent = resultIsPercent
        return val
    }

    private static func subtractRaw(_ lhs: CalcValue, _ rhs: CalcValue, resultIsPercent: Bool) -> CalcValue? {
        if case .decimal(var l, let lInexact) = lhs.core,
           case .decimal(var r, let rInexact) = rhs.core {
            var out = Decimal(0)
            let err = NSDecimalSubtract(&out, &l, &r, .plain)
            switch err {
            case .noError:
                guard var val = makeDecimalValue(out, inexact: lInexact || rInexact) else { return nil }
                val.isPercent = resultIsPercent
                return val
            case .lossOfPrecision:
                guard var val = makeDecimalValue(out, inexact: true) else { return nil }
                val.isPercent = resultIsPercent
                return val
            case .overflow, .underflow:
                break
            case .divideByZero:
                return nil
            @unknown default:
                break
            }
        }
        guard var val = makeDoubleValue(lhs.doubleValue - rhs.doubleValue) else { return nil }
        val.isPercent = resultIsPercent
        return val
    }

    private static func multiply(_ lhs: CalcValue, _ rhs: CalcValue) -> CalcValue? {
        if case .decimal(var l, let lInexact) = lhs.core,
           case .decimal(var r, let rInexact) = rhs.core {
            var out = Decimal(0)
            let err = NSDecimalMultiply(&out, &l, &r, .plain)
            switch err {
            case .noError:
                return makeDecimalValue(out, inexact: lInexact || rInexact)
            case .lossOfPrecision:
                return makeDecimalValue(out, inexact: true)
            case .overflow, .underflow:
                break
            case .divideByZero:
                return nil
            @unknown default:
                break
            }
        }
        return makeDoubleValue(lhs.doubleValue * rhs.doubleValue)
    }

    private static func divide(_ lhs: CalcValue, _ rhs: CalcValue) -> CalcValue? {
        if case .decimal(var l, let lInexact) = lhs.core,
           case .decimal(var r, let rInexact) = rhs.core {
            if r == 0 { return nil }
            var out = Decimal(0)
            let err = NSDecimalDivide(&out, &l, &r, .plain)
            switch err {
            case .noError:
                return makeDecimalValue(out, inexact: lInexact || rInexact)
            case .lossOfPrecision:
                return makeDecimalValue(out, inexact: true)
            case .divideByZero:
                return nil
            case .overflow, .underflow:
                break
            @unknown default:
                break
            }
        }
        let divisor = rhs.doubleValue
        guard divisor != 0 else { return nil }
        return makeDoubleValue(lhs.doubleValue / divisor)
    }

    private static func negate(_ value: CalcValue) -> CalcValue? {
        switch value.core {
        case .decimal(let d, let inexact):
            let neg = d == 0 ? Decimal(0) : -d
            return CalcValue(core: .decimal(neg, inexact: inexact), isPercent: value.isPercent)
        case .double(let x):
            let neg = x == 0 ? 0.0 : -x
            return CalcValue(core: .double(neg), isPercent: value.isPercent)
        }
    }

    private static func power(_ base: CalcValue, _ exponent: CalcValue) -> CalcValue? {
        if case .decimal(var b, let bInexact) = base.core,
           let expInt = exactInt(from: exponent),
           abs(expInt) <= 1000 {
            if expInt == 0 {
                return CalcValue(core: .decimal(Decimal(1), inexact: false))
            }
            if expInt > 0 {
                var out = Decimal(0)
                let err = NSDecimalPower(&out, &b, expInt, .plain)
                switch err {
                case .noError:
                    return makeDecimalValue(out, inexact: bInexact)
                case .lossOfPrecision:
                    return makeDecimalValue(out, inexact: true)
                case .overflow, .underflow, .divideByZero:
                    break
                @unknown default:
                    break
                }
            } else if b != 0 {
                var positive = Decimal(0)
                let err = NSDecimalPower(&positive, &b, -expInt, .plain)
                if err == .noError || err == .lossOfPrecision {
                    if let denom = makeDecimalValue(positive, inexact: bInexact || err == .lossOfPrecision),
                       let inverted = divide(CalcValue(core: .decimal(Decimal(1), inexact: false)), denom) {
                        return inverted
                    }
                }
            }
        }

        let b = base.doubleValue
        let e = exponent.doubleValue
        if b == 0 && e < 0 { return nil }
        return makeDoubleValue(Foundation.pow(b, e))
    }

    private static func modulo(_ lhs: CalcValue, _ rhs: CalcValue) -> CalcValue? {
        if case .decimal(let l, let lInexact) = lhs.core,
           case .decimal(let r, let rInexact) = rhs.core,
           !lInexact, !rInexact {
            if r == 0 { return nil }
            var lCopy = l
            var rCopy = r
            var quotient = Decimal(0)
            let divErr = NSDecimalDivide(&quotient, &lCopy, &rCopy, .plain)
            if divErr == .noError || divErr == .lossOfPrecision {
                var truncated = Decimal(0)
                let mode: NSDecimalNumber.RoundingMode = quotient < 0 ? .up : .down
                NSDecimalRound(&truncated, &quotient, 0, mode)
                var product = Decimal(0)
                let mulErr = NSDecimalMultiply(&product, &truncated, &rCopy, .plain)
                if mulErr == .noError {
                    var remainder = Decimal(0)
                    let subErr = NSDecimalSubtract(&remainder, &lCopy, &product, .plain)
                    if subErr == .noError {
                        let absR = r < 0 ? -r : r
                        let absRem = remainder < 0 ? -remainder : remainder
                        if absRem < absR {
                            return makeDecimalValue(remainder, inexact: false)
                        }
                    }
                }
            }
        }

        let d = rhs.doubleValue
        guard d != 0 else { return nil }
        return makeDoubleValue(lhs.doubleValue.truncatingRemainder(dividingBy: d))
    }

    private static func absValue(_ value: CalcValue) -> CalcValue? {
        switch value.core {
        case .decimal(let d, let inexact):
            let absD = d < 0 ? -d : d
            return makeDecimalValue(absD, inexact: inexact)
        case .double(let x):
            return makeDoubleValue(Swift.abs(x))
        }
    }

    private static func roundDecimal(_ value: CalcValue, scale: Int, mode: NSDecimalNumber.RoundingMode) -> CalcValue? {
        guard scale >= -128 && scale <= 127 else { return nil }
        switch value.core {
        case .decimal(var d, let inexact):
            if inexact, let cleaned = cleanInexactDecimal(d) {
                d = cleaned
            }
            var out = Decimal(0)
            NSDecimalRound(&out, &d, scale, mode)
            return makeDecimalValue(out, inexact: false)
        case .double(let x):
            guard x.isFinite else { return nil }
            if scale >= -15 && scale <= 15 {
                let factor = Foundation.pow(10.0, Double(scale))
                let scaled = x * factor
                if scaled.isFinite {
                    let rounded: Double
                    switch mode {
                    case .down: rounded = Foundation.floor(scaled)
                    case .up: rounded = Foundation.ceil(scaled)
                    case .plain: rounded = scaled.rounded()
                    case .bankers: rounded = scaled.rounded(.toNearestOrEven)
                    @unknown default: rounded = scaled.rounded()
                    }
                    return makeDoubleValue(rounded / factor)
                }
            }
            return nil
        }
    }

    private static func truncValue(_ value: CalcValue) -> CalcValue? {
        switch value.core {
        case .decimal(let d, _):
            return roundDecimal(value, scale: 0, mode: d < 0 ? .up : .down)
        case .double(let x):
            return makeDoubleValue(Foundation.trunc(x))
        }
    }

    private static func factorial(_ value: CalcValue) -> CalcValue? {
        guard let n = exactInt(from: value), n >= 0, n <= 170 else { return nil }
        if n <= 1 {
            return CalcValue(core: .decimal(Decimal(1), inexact: false))
        }
        if n <= 33 {
            var acc = Decimal(1)
            for k in 2...n {
                var factor = Decimal(k)
                var next = Decimal(0)
                let err = NSDecimalMultiply(&next, &acc, &factor, .plain)
                if err != .noError {
                    break
                }
                acc = next
                if k == n {
                    return makeDecimalValue(acc, inexact: false)
                }
            }
        }
        var accDouble = 1.0
        for k in 2...n {
            accDouble *= Double(k)
        }
        return makeDoubleValue(accDouble)
    }

    private enum Int64OrUInt64 {
        case signed(Int64)
        case unsigned(UInt64)
    }

    private static func exactIntegerString(from value: CalcValue) -> String? {
        let dec: Decimal
        switch value.core {
        case .decimal(let d, let inexact):
            if inexact {
                guard let rounded = cleanInexactDecimal(d) else { return nil }
                dec = rounded
            } else {
                dec = d
            }
        case .double(let x):
            guard x.isFinite, x.rounded(.towardZero) == x, Swift.abs(x) <= 9_007_199_254_740_992.0 else {
                return nil
            }
            let intVal = Int64(x)
            return String(intVal)
        }

        var copy = dec == 0 ? Decimal(0) : dec
        NSDecimalCompact(&copy)
        let raw = NSDecimalString(&copy, posixLocale)
        let parts = raw.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard parts[1].allSatisfy({ $0 == "0" }) else { return nil }
        }
        let intString = String(parts[0])
        return intString == "-0" ? "0" : intString
    }

    private static func exactInt(from value: CalcValue) -> Int? {
        guard let str = exactIntegerString(from: value) else { return nil }
        return Int(str)
    }

    private static func extractInteger(_ value: CalcValue) -> Int64OrUInt64? {
        guard let str = exactIntegerString(from: value) else { return nil }
        if let u = UInt64(str) {
            return .unsigned(u)
        }
        if let s = Int64(str) {
            return .signed(s)
        }
        return nil
    }

    private static func bitwiseAnd(_ lhs: CalcValue, _ rhs: CalcValue) -> CalcValue? {
        guard let l = extractInteger(lhs), let r = extractInteger(rhs) else { return nil }
        switch (l, r) {
        case (.unsigned(let a), .unsigned(let b)):
            return CalcValue(core: .decimal(Decimal(a & b), inexact: false))
        case (.signed(let a), .signed(let b)):
            return CalcValue(core: .decimal(Decimal(a & b), inexact: false))
        case (.unsigned(let a), .signed(let b)):
            if let sa = Int64(exactly: a) {
                return CalcValue(core: .decimal(Decimal(sa & b), inexact: false))
            }
            return nil
        case (.signed(let a), .unsigned(let b)):
            if let sb = Int64(exactly: b) {
                return CalcValue(core: .decimal(Decimal(a & sb), inexact: false))
            }
            return nil
        }
    }

    private static func bitwiseOr(_ lhs: CalcValue, _ rhs: CalcValue) -> CalcValue? {
        guard let l = extractInteger(lhs), let r = extractInteger(rhs) else { return nil }
        switch (l, r) {
        case (.unsigned(let a), .unsigned(let b)):
            return CalcValue(core: .decimal(Decimal(a | b), inexact: false))
        case (.signed(let a), .signed(let b)):
            return CalcValue(core: .decimal(Decimal(a | b), inexact: false))
        case (.unsigned(let a), .signed(let b)):
            if let sa = Int64(exactly: a) {
                return CalcValue(core: .decimal(Decimal(sa | b), inexact: false))
            }
            return nil
        case (.signed(let a), .unsigned(let b)):
            if let sb = Int64(exactly: b) {
                return CalcValue(core: .decimal(Decimal(a | sb), inexact: false))
            }
            return nil
        }
    }

    private static func bitwiseShift(_ lhs: CalcValue, _ rhs: CalcValue, left: Bool) -> CalcValue? {
        guard let shift = exactInt(from: rhs), shift >= 0 && shift < 64 else { return nil }
        guard let l = extractInteger(lhs) else { return nil }
        switch l {
        case .unsigned(let a):
            let out = left ? (a << shift) : (a >> shift)
            return CalcValue(core: .decimal(Decimal(out), inexact: false))
        case .signed(let a):
            let out = left ? (a << shift) : (a >> shift)
            return CalcValue(core: .decimal(Decimal(out), inexact: false))
        }
    }

    // MARK: - Recursive-Descent Parser

    private struct AnnotatedToken {
        let kind: TokenKind
        let display: String
        let isUnary: Bool
        let isBinaryModulo: Bool
        let followsImplicitMultiply: Bool
    }

    private struct ParseResult {
        let value: CalcValue
        let annotatedTokens: [AnnotatedToken]
        let autoClosedParens: Int
    }

    private struct Parser {
        let tokens: [LexToken]
        let hasExplicitEquals: Bool
        let hasRadixTarget: Bool
        let hasConvertedLiteral: Bool

        private var cursor = 0
        private var depth = 0
        private var hasOperation = false
        private var autoClosedParens = 0
        private var annotated: [AnnotatedToken] = []

        init(tokens: [LexToken], hasExplicitEquals: Bool, hasRadixTarget: Bool, hasConvertedLiteral: Bool) {
            self.tokens = tokens
            self.hasExplicitEquals = hasExplicitEquals
            self.hasRadixTarget = hasRadixTarget
            self.hasConvertedLiteral = hasConvertedLiteral
            if hasConvertedLiteral {
                self.hasOperation = true
            }
            self.annotated.reserveCapacity(tokens.count)
        }

        private var current: LexToken? {
            guard cursor < tokens.count else { return nil }
            return tokens[cursor]
        }

        private var nextToken: LexToken? {
            guard cursor + 1 < tokens.count else { return nil }
            return tokens[cursor + 1]
        }

        private var isAtEnd: Bool { cursor >= tokens.count }

        private mutating func consume(
            isUnary: Bool = false,
            isBinaryModulo: Bool = false,
            followsImplicitMultiply: Bool = false
        ) -> LexToken? {
            guard let tok = current else { return nil }
            annotated.append(
                AnnotatedToken(
                    kind: tok.kind,
                    display: tok.display,
                    isUnary: isUnary,
                    isBinaryModulo: isBinaryModulo,
                    followsImplicitMultiply: followsImplicitMultiply
                )
            )
            cursor += 1
            return tok
        }

        private mutating func enterDepth() -> Bool {
            guard depth < maxParserDepth else { return false }
            depth += 1
            return true
        }

        private mutating func exitDepth() {
            depth -= 1
        }

        mutating func parse() -> ParseResult? {
            guard !tokens.isEmpty else { return nil }
            guard let value = parseBitwiseOr() else { return nil }
            guard isAtEnd else { return nil }
            guard hasExplicitEquals || hasRadixTarget || hasOperation else { return nil }
            return ParseResult(
                value: value,
                annotatedTokens: annotated,
                autoClosedParens: autoClosedParens
            )
        }

        private mutating func parseBitwiseOr() -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var lhs = parseBitwiseAnd() else { return nil }
            while let tok = current, tok.kind == .bitOr {
                _ = consume()
                hasOperation = true
                guard let rhs = parseBitwiseAnd(),
                      let next = bitwiseOr(lhs, rhs) else { return nil }
                lhs = next
            }
            return lhs
        }

        private mutating func parseBitwiseAnd() -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var lhs = parseBitwiseShift() else { return nil }
            while let tok = current, tok.kind == .bitAnd {
                _ = consume()
                hasOperation = true
                guard let rhs = parseBitwiseShift(),
                      let next = bitwiseAnd(lhs, rhs) else { return nil }
                lhs = next
            }
            return lhs
        }

        private mutating func parseBitwiseShift() -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var lhs = parseAdditive() else { return nil }
            while let tok = current, tok.kind == .shiftLeft || tok.kind == .shiftRight {
                let isLeft = tok.kind == .shiftLeft
                _ = consume()
                hasOperation = true
                guard let rhs = parseAdditive(),
                      let next = bitwiseShift(lhs, rhs, left: isLeft) else { return nil }
                lhs = next
            }
            return lhs
        }

        private mutating func parseAdditive() -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var lhs = parseMultiplicative() else { return nil }
            while let tok = current, tok.kind == .plus || tok.kind == .minus {
                let isAdd = tok.kind == .plus
                _ = consume()
                hasOperation = true
                guard let rhs = parseMultiplicative() else { return nil }
                if isAdd {
                    guard let sum = add(lhs, rhs, applyPercentageSugar: true) else { return nil }
                    lhs = sum
                } else {
                    guard let diff = subtract(lhs, rhs, applyPercentageSugar: true) else { return nil }
                    lhs = diff
                }
            }
            return lhs
        }

        private mutating func parseMultiplicative() -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var lhs = parseUnary() else { return nil }

            while let tok = current {
                switch tok.kind {
                case .multiply, .of:
                    _ = consume()
                    hasOperation = true
                    guard let rhs = parseUnary(),
                          let product = multiply(lhs, rhs) else { return nil }
                    lhs = product
                case .divide:
                    _ = consume()
                    hasOperation = true
                    guard let rhs = parseUnary(),
                          let quotient = divide(lhs, rhs) else { return nil }
                    lhs = quotient
                case .mod:
                    _ = consume()
                    hasOperation = true
                    guard let rhs = parseUnary(),
                          let rem = modulo(lhs, rhs) else { return nil }
                    lhs = rem
                case .percent where nextToken?.kind.canStartPrimary == true:
                    _ = consume(isBinaryModulo: true)
                    hasOperation = true
                    guard let rhs = parseUnary(),
                          let rem = modulo(lhs, rhs) else { return nil }
                    lhs = rem
                default:
                    if tok.kind.canStartImplicitMultiplication {
                        hasOperation = true
                        guard let rhs = parseUnary(followsImplicitMultiply: true),
                              let product = multiply(lhs, rhs) else { return nil }
                        lhs = product
                    } else {
                        return lhs
                    }
                }
            }
            return lhs
        }

        private mutating func parseUnary(followsImplicitMultiply: Bool = false) -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            if let tok = current, tok.kind == .plus || tok.kind == .minus {
                let isMinus = tok.kind == .minus
                _ = consume(isUnary: true, followsImplicitMultiply: followsImplicitMultiply)
                guard let inner = parseUnary() else { return nil }
                return isMinus ? negate(inner) : inner
            }
            return parsePower(followsImplicitMultiply: followsImplicitMultiply)
        }

        private mutating func parsePower(followsImplicitMultiply: Bool = false) -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard let base = parsePostfix(followsImplicitMultiply: followsImplicitMultiply) else { return nil }
            if let tok = current, tok.kind == .power {
                _ = consume()
                hasOperation = true
                guard let exp = parseUnary() else { return nil }
                return power(base, exp)
            }
            return base
        }

        private mutating func parsePostfix(followsImplicitMultiply: Bool = false) -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard var value = parsePrimary(followsImplicitMultiply: followsImplicitMultiply) else { return nil }

            while let tok = current {
                switch tok.kind {
                case .factorial:
                    _ = consume()
                    hasOperation = true
                    guard let fac = factorial(value) else { return nil }
                    value = fac
                case .percent:
                    // Binary modulo takes precedence if followed by a primary expression.
                    if nextToken?.kind.canStartPrimary == true {
                        return value
                    }
                    _ = consume(isBinaryModulo: false)
                    hasOperation = true
                    guard var divided = divide(value, CalcValue(core: .decimal(Decimal(100), inexact: false))) else {
                        return nil
                    }
                    divided.isPercent = true
                    value = divided
                case .degree:
                    _ = consume()
                    hasOperation = true
                    let radians = value.doubleValue * .pi / 180.0
                    guard let radVal = makeDoubleValue(radians) else { return nil }
                    value = radVal
                default:
                    return value
                }
            }
            return value
        }

        private mutating func parsePrimary(followsImplicitMultiply: Bool = false) -> CalcValue? {
            guard enterDepth() else { return nil }
            defer { exitDepth() }
            guard let tok = current else { return nil }

            switch tok.kind {
            case .number(let val):
                _ = consume(followsImplicitMultiply: followsImplicitMultiply)
                return val
            case .constant(let kind):
                _ = consume(followsImplicitMultiply: followsImplicitMultiply)
                let val: Double = switch kind {
                case .pi: .pi
                case .e: Foundation.exp(1.0)
                case .tau: 2.0 * .pi
                }
                return makeDoubleValue(val)
            case .sqrtPrefix:
                _ = consume(followsImplicitMultiply: followsImplicitMultiply)
                hasOperation = true
                let operand: CalcValue?
                if current?.kind == .leftParen {
                    operand = parseParenthesized()
                } else {
                    operand = parsePrimary()
                }
                guard let inner = operand else { return nil }
                let x = inner.doubleValue
                guard x >= 0 else { return nil }
                return makeDoubleValue(Foundation.sqrt(x))
            case .function(let fn):
                _ = consume(followsImplicitMultiply: followsImplicitMultiply)
                return parseFunctionCall(fn)
            case .leftParen:
                return parseParenthesized(followsImplicitMultiply: followsImplicitMultiply)
            default:
                return nil
            }
        }

        private mutating func parseParenthesized(followsImplicitMultiply: Bool = false) -> CalcValue? {
            guard current?.kind == .leftParen else { return nil }
            _ = consume(followsImplicitMultiply: followsImplicitMultiply)
            guard var inner = parseBitwiseOr() else { return nil }
            if current?.kind == .rightParen {
                _ = consume()
            } else if isAtEnd {
                autoClosedParens += 1
            } else {
                return nil
            }
            // Parenthesizing strips bare percentage sugar, e.g. 100 + (20%) == 100.2
            inner.isPercent = false
            return inner
        }

        private mutating func parseFunctionCall(_ fn: FunctionKind) -> CalcValue? {
            guard current?.kind == .leftParen else { return nil }
            _ = consume()
            hasOperation = true

            var args: [CalcValue] = []
            guard let first = parseBitwiseOr() else { return nil }
            args.append(first)

            while current?.kind == .comma {
                _ = consume()
                guard let nextArg = parseBitwiseOr() else { return nil }
                args.append(nextArg)
            }

            if current?.kind == .rightParen {
                _ = consume()
            } else if isAtEnd {
                autoClosedParens += 1
            } else {
                return nil
            }

            return evaluateFunction(fn, args: args)
        }
    }

    // MARK: - Functions

    private static func evaluateFunction(_ fn: FunctionKind, args: [CalcValue]) -> CalcValue? {
        switch fn {
        case .sqrt:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x >= 0 else { return nil }
            return makeDoubleValue(Foundation.sqrt(x))
        case .cbrt:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.cbrt(args[0].doubleValue))
        case .abs:
            guard args.count == 1 else { return nil }
            return absValue(args[0])
        case .sin:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(snapTrigZero(Foundation.sin(args[0].doubleValue)))
        case .cos:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(snapTrigZero(Foundation.cos(args[0].doubleValue)))
        case .tan:
            guard args.count == 1 else { return nil }
            let rad = args[0].doubleValue
            guard Swift.abs(Foundation.cos(rad)) >= 1e-15 else { return nil }
            return makeDoubleValue(snapTrigZero(Foundation.tan(rad)))
        case .sind:
            guard args.count == 1 else { return nil }
            return evaluateDegreeTrig(args[0].doubleValue, kind: .sin)
        case .cosd:
            guard args.count == 1 else { return nil }
            return evaluateDegreeTrig(args[0].doubleValue, kind: .cos)
        case .tand:
            guard args.count == 1 else { return nil }
            return evaluateDegreeTrig(args[0].doubleValue, kind: .tan)
        case .asin:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x >= -1.0 && x <= 1.0 else { return nil }
            return makeDoubleValue(Foundation.asin(x))
        case .acos:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x >= -1.0 && x <= 1.0 else { return nil }
            return makeDoubleValue(Foundation.acos(x))
        case .atan:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.atan(args[0].doubleValue))
        case .sinh:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.sinh(args[0].doubleValue))
        case .cosh:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.cosh(args[0].doubleValue))
        case .tanh:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.tanh(args[0].doubleValue))
        case .ln:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x > 0 else { return nil }
            return makeDoubleValue(Foundation.log(x))
        case .log10:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x > 0 else { return nil }
            return makeDoubleValue(Foundation.log10(x))
        case .log2:
            guard args.count == 1 else { return nil }
            let x = args[0].doubleValue
            guard x > 0 else { return nil }
            return makeDoubleValue(Foundation.log2(x))
        case .log:
            if args.count == 1 {
                let x = args[0].doubleValue
                guard x > 0 else { return nil }
                return makeDoubleValue(Foundation.log10(x))
            } else if args.count == 2 {
                let x = args[0].doubleValue
                let base = args[1].doubleValue
                guard x > 0, base > 0, base != 1 else { return nil }
                return makeDoubleValue(Foundation.log(x) / Foundation.log(base))
            }
            return nil
        case .exp:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(Foundation.exp(args[0].doubleValue))
        case .floor:
            guard args.count == 1 else { return nil }
            return roundDecimal(args[0], scale: 0, mode: .down)
        case .ceil:
            guard args.count == 1 else { return nil }
            return roundDecimal(args[0], scale: 0, mode: .up)
        case .trunc:
            guard args.count == 1 else { return nil }
            return truncValue(args[0])
        case .round:
            if args.count == 1 {
                return roundDecimal(args[0], scale: 0, mode: .plain)
            } else if args.count == 2 {
                guard let digits = exactInt(from: args[1]), digits >= -15 && digits <= 15 else { return nil }
                return roundDecimal(args[0], scale: digits, mode: .plain)
            }
            return nil
        case .deg:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(args[0].doubleValue * 180.0 / .pi)
        case .rad:
            guard args.count == 1 else { return nil }
            return makeDoubleValue(args[0].doubleValue * .pi / 180.0)
        case .pow:
            guard args.count == 2 else { return nil }
            return power(args[0], args[1])
        case .mod:
            guard args.count == 2 else { return nil }
            return modulo(args[0], args[1])
        case .min:
            guard !args.isEmpty else { return nil }
            return args.min { compareValues($0, $1) < 0 }
        case .max:
            guard !args.isEmpty else { return nil }
            return args.max { compareValues($0, $1) < 0 }
        case .sum:
            guard !args.isEmpty else { return nil }
            var total = args[0]
            total.isPercent = false
            for item in args.dropFirst() {
                var cleanItem = item
                cleanItem.isPercent = false
                guard let next = addRaw(total, cleanItem, resultIsPercent: false) else { return nil }
                total = next
            }
            return total
        case .avg:
            guard !args.isEmpty else { return nil }
            guard let total = evaluateFunction(.sum, args: args) else { return nil }
            return divide(total, CalcValue(core: .decimal(Decimal(args.count), inexact: false)))
        }
    }

    private enum DegreeTrigKind {
        case sin, cos, tan
    }

    private static func evaluateDegreeTrig(_ degrees: Double, kind: DegreeTrigKind) -> CalcValue? {
        guard degrees.isFinite else { return nil }
        var normalized = degrees.truncatingRemainder(dividingBy: 360.0)
        if normalized < 0 { normalized += 360.0 }

        switch kind {
        case .sin:
            if normalized == 0 || normalized == 180 { return makeDoubleValue(0) }
            if normalized == 90 { return makeDoubleValue(1) }
            if normalized == 270 { return makeDoubleValue(-1) }
            if normalized == 30 || normalized == 150 { return makeDoubleValue(0.5) }
            if normalized == 210 || normalized == 330 { return makeDoubleValue(-0.5) }
            return makeDoubleValue(snapTrigZero(Foundation.sin(normalized * .pi / 180.0)))
        case .cos:
            if normalized == 90 || normalized == 270 { return makeDoubleValue(0) }
            if normalized == 0 { return makeDoubleValue(1) }
            if normalized == 180 { return makeDoubleValue(-1) }
            if normalized == 60 || normalized == 300 { return makeDoubleValue(0.5) }
            if normalized == 120 || normalized == 240 { return makeDoubleValue(-0.5) }
            return makeDoubleValue(snapTrigZero(Foundation.cos(normalized * .pi / 180.0)))
        case .tan:
            if normalized == 90 || normalized == 270 { return nil }
            if normalized == 0 || normalized == 180 { return makeDoubleValue(0) }
            if normalized == 45 || normalized == 225 { return makeDoubleValue(1) }
            if normalized == 135 || normalized == 315 { return makeDoubleValue(-1) }
            let rad = normalized * .pi / 180.0
            guard Swift.abs(Foundation.cos(rad)) >= 1e-15 else { return nil }
            return makeDoubleValue(snapTrigZero(Foundation.tan(rad)))
        }
    }

    private static func snapTrigZero(_ value: Double) -> Double {
        Swift.abs(value) < 1e-15 ? 0.0 : value
    }

    private static func compareValues(_ lhs: CalcValue, _ rhs: CalcValue) -> Int {
        if case .decimal(let l, let lInexact) = lhs.core,
           case .decimal(let r, let rInexact) = rhs.core,
           !lInexact, !rInexact {
            if l < r { return -1 }
            if l > r { return 1 }
            return 0
        }
        let lDouble = lhs.doubleValue
        let rDouble = rhs.doubleValue
        if lDouble < rDouble { return -1 }
        if lDouble > rDouble { return 1 }
        return 0
    }

    // MARK: - Output Formatting

    private static func formatResult(_ value: CalcValue, radix: RadixTarget) -> (display: String, copy: String)? {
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

    private static func cleanInexactDecimal(_ decimal: Decimal) -> Decimal? {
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

    private static func formatDecimalOrFloat(_ value: CalcValue) -> (display: String, copy: String)? {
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

    private static func formatExpression(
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
