import Foundation

struct CalculatorResult: Equatable, Sendable {
    let expression: String
    let displayValue: String
    let copyValue: String
}

enum Calculator {
    private static let maxInputLength = 512
    private static let maxParserDepth = 64
    static let posixLocale = Locale(identifier: "en_US_POSIX")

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

    // MARK: - Numeric Core & Arithmetic

    enum NumericCore: Equatable {
        case decimal(Decimal, inexact: Bool)
        case double(Double)
    }

    struct CalcValue: Equatable {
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
           (-1000...1000).contains(expInt) {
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

    enum Int64OrUInt64 {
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

    static func extractInteger(_ value: CalcValue) -> Int64OrUInt64? {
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

    struct AnnotatedToken {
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
}
