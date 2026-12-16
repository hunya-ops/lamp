import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    guard condition() else {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

private func expectCalc(
    _ input: String,
    display: String? = nil,
    copy: String,
    expression: String? = nil,
    line: Int = #line
) throws {
    guard let result = Calculator.evaluate(input) else {
        throw TestFailure(description: "Line \(line): Expected result for '\(input)', got nil")
    }
    try expect(result.copyValue == copy, "'\(input)' copyValue expected '\(copy)', got '\(result.copyValue)'", line: line)
    if let display {
        try expect(result.displayValue == display, "'\(input)' displayValue expected '\(display)', got '\(result.displayValue)'", line: line)
    }
    if let expression {
        try expect(result.expression == expression, "'\(input)' expression expected '\(expression)', got '\(result.expression)'", line: line)
    }
}

private func expectApprox(
    _ input: String,
    expected: Double,
    tolerance: Double = 1e-9,
    expression: String? = nil,
    line: Int = #line
) throws {
    guard let result = Calculator.evaluate(input) else {
        throw TestFailure(description: "Line \(line): Expected result for '\(input)', got nil")
    }
    guard let actual = Double(result.copyValue) else {
        throw TestFailure(description: "Line \(line): Expected numeric copyValue for '\(input)', got '\(result.copyValue)'")
    }
    try expect(
        abs(actual - expected) <= tolerance,
        "'\(input)' expected \(expected) ± \(tolerance), got \(actual) ('\(result.copyValue)')",
        line: line
    )
    if let expression {
        try expect(result.expression == expression, "'\(input)' expression expected '\(expression)', got '\(result.expression)'", line: line)
    }
}

private func expectNil(_ input: String, line: Int = #line) throws {
    if let result = Calculator.evaluate(input) {
        throw TestFailure(description: "Line \(line): Expected nil for '\(input)', got \(result)")
    }
}

@main
enum CalculatorTests {
    static func main() {
        do {
            try testBasicArithmeticAndPrecedence()
            try testExactDecimalPrecisionAndLargeIntegers()
            try testSeparatorsFullwidthAndUnicode()
            try testPercentageAndModulo()
            try testImplicitMultiplication()
            try testFunctionsAndTrigonometry()
            try testFactorial()
            try testRadixBitwiseAndConversions()
            try testEqualsAndAutoCloseParens()
            try testNonTriggerAndErrorGuards()
            print("All CalculatorTests passed.")
        } catch {
            fputs("CalculatorTests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testBasicArithmeticAndPrecedence() throws {
        try expectCalc("1 + 2", display: "3", copy: "3", expression: "1 + 2")
        try expectCalc("2 + 3 * 4", display: "14", copy: "14", expression: "2 + 3 × 4")
        try expectCalc("(2 + 3) * 4", display: "20", copy: "20", expression: "(2 + 3) × 4")
        try expectCalc("-2^2", display: "-4", copy: "-4", expression: "-2^2")
        try expectCalc("(-2)^2", display: "4", copy: "4", expression: "(-2)^2")
        try expectCalc("2^3^2", display: "512", copy: "512", expression: "2^3^2")
        try expectCalc("2^-3", display: "0.125", copy: "0.125", expression: "2^-3")
        try expectCalc("2^-9223372036854775808", copy: "0")
        try expectCalc("pow(1, -9223372036854775808)", copy: "1")
        try expectNil("0^-9223372036854775808")
        try expectNil("2^9223372036854775807")
        try expectCalc("2**10", display: "1,024", copy: "1024", expression: "2^10")
        try expectCalc("10 + -3", display: "7", copy: "7", expression: "10 + -3")
        try expectCalc("2 - -3", display: "5", copy: "5", expression: "2 - -3")
        try expectCalc("10^-6", display: "0.000001", copy: "0.000001")
        try expectCalc("10^-7", display: "1e-7", copy: "1e-7")
        try expectCalc("10^50", display: "1e50", copy: "1e50")
    }

    private static func testExactDecimalPrecisionAndLargeIntegers() throws {
        try expectCalc("0.1 + 0.2", display: "0.3", copy: "0.3")
        try expectCalc("19.9 * 3", display: "59.7", copy: "59.7")
        try expectCalc("100 - 99.95", display: "0.05", copy: "0.05")
        try expectCalc("(1 / 3) * 3", display: "1", copy: "1")
        try expectCalc("1 / 3", display: "0.333333333333", copy: "0.333333333333")
        try expectCalc(
            "12345678901234567890 + 1",
            display: "12,345,678,901,234,567,891",
            copy: "12345678901234567891"
        )
    }

    private static func testSeparatorsFullwidthAndUnicode() throws {
        try expectCalc("1,000 + 2,500", display: "3,500", copy: "3500")
        try expectCalc("1,000,000 - 1", display: "999,999", copy: "999999")
        try expectCalc("1_000_000 + 1", display: "1,000,001", copy: "1000001")
        try expectCalc(".5 + .25", display: "0.75", copy: "0.75")
        try expectCalc("1e5", display: "100,000", copy: "100000")
        try expectCalc("2.5e-3", display: "0.0025", copy: "0.0025")
        try expectCalc("2e+1", display: "20", copy: "20")
        try expectApprox("2e + 1", expected: 2.0 * Foundation.exp(1.0) + 1.0)
        try expectApprox("2e", expected: 2.0 * Foundation.exp(1.0))

        try expectCalc("１＋２＊３", display: "7", copy: "7", expression: "1 + 2 × 3")
        try expectCalc("（１０＋２０）÷３", display: "10", copy: "10", expression: "(10 + 20) ÷ 3")
        try expectCalc("128 × 32", display: "4,096", copy: "4096", expression: "128 × 32")
        try expectCalc("128x32", display: "4,096", copy: "4096", expression: "128 × 32")
        try expectCalc("128 x 32", display: "4,096", copy: "4096", expression: "128 × 32")
        try expectCalc("10 − 3", display: "7", copy: "7", expression: "10 - 3")
        try expectApprox("√2", expected: Foundation.sqrt(2.0), expression: "√2")
        try expectCalc("√(9+16)", display: "5", copy: "5", expression: "√(9 + 16)")
        try expectCalc("2√9", display: "6", copy: "6", expression: "2√9")
        try expectApprox("2π", expected: 2.0 * .pi, expression: "2π")
    }

    private static func testPercentageAndModulo() throws {
        try expectCalc("50%", display: "0.5", copy: "0.5", expression: "50%")
        try expectCalc("100 + 20%", display: "120", copy: "120", expression: "100 + 20%")
        try expectCalc("100 - 15%", display: "85", copy: "85", expression: "100 - 15%")
        try expectCalc("100 + (20%)", display: "100.2", copy: "100.2")
        try expectCalc("50% + 25%", display: "0.75", copy: "0.75")
        try expectCalc("50% - 20%", display: "0.3", copy: "0.3")
        try expectCalc("20% * 150", display: "30", copy: "30")
        try expectCalc("20% of 150", display: "30", copy: "30", expression: "20% of 150")
        try expectCalc("10 % 3", display: "1", copy: "1", expression: "10 % 3")
        try expectCalc("10 % (2 + 1)", display: "1", copy: "1", expression: "10 % (2 + 1)")
        try expectCalc("10 mod 3", display: "1", copy: "1", expression: "10 mod 3")
        try expectCalc("10.5 mod 3", display: "1.5", copy: "1.5", expression: "10.5 mod 3")
        try expectCalc("0.3 mod 0.1", display: "0", copy: "0")
    }

    private static func testImplicitMultiplication() throws {
        try expectCalc("2(3+4)", display: "14", copy: "14", expression: "2(3 + 4)")
        try expectCalc("(1+2)(3+4)", display: "21", copy: "21", expression: "(1 + 2)(3 + 4)")
        try expectApprox("2pi", expected: 2.0 * .pi)
        try expectCalc("3sqrt(4)", display: "6", copy: "6")
        try expectCalc("√2^2", display: "2", copy: "2")
    }

    private static func testFunctionsAndTrigonometry() throws {
        try expectCalc("sqrt(144)", display: "12", copy: "12")
        try expectCalc("cbrt(27)", display: "3", copy: "3")
        try expectCalc("abs(-42)", display: "42", copy: "42")
        try expectCalc("sin(30°)", display: "0.5", copy: "0.5")
        try expectCalc("sin(pi/2)", display: "1", copy: "1")
        try expectCalc("cos(pi/2)", display: "0", copy: "0")
        try expectCalc("cos(90°)", display: "0", copy: "0")
        try expectCalc("tan(45°)", display: "1", copy: "1")
        try expectNil("tan(90°)")
        try expectCalc("sind(30)", display: "0.5", copy: "0.5")
        try expectCalc("cosd(60)", display: "0.5", copy: "0.5")
        try expectCalc("tand(45)", display: "1", copy: "1")
        try expectNil("tand(90)")
        try expectCalc("ln(e)", display: "1", copy: "1")
        try expectCalc("log(1000)", display: "3", copy: "3")
        try expectCalc("log10(100)", display: "2", copy: "2")
        try expectCalc("log2(1024)", display: "10", copy: "10")
        try expectCalc("log(8, 2)", display: "3", copy: "3")
        try expectCalc("round(3.14159, 2)", display: "3.14", copy: "3.14")
        try expectCalc("round(1234, -2)", display: "1,200", copy: "1200")
        try expectCalc("floor(-1.2)", display: "-2", copy: "-2")
        try expectCalc("ceil(-1.2)", display: "-1", copy: "-1")
        try expectCalc("trunc(-1.2)", display: "-1", copy: "-1")
        try expectCalc("min(3,1,5)", display: "1", copy: "1", expression: "min(3, 1, 5)")
        try expectCalc("max(1,234)", display: "234", copy: "234", expression: "max(1, 234)")
        try expectCalc("avg(10, 20, 30)", display: "20", copy: "20")
        try expectCalc("sum(1, 2, 3, 4)", display: "10", copy: "10")
        try expectCalc("mod(10, 3)", display: "1", copy: "1")
        try expectCalc("pow(2, 10)", display: "1,024", copy: "1024")
        try expectCalc("deg(pi)", display: "180", copy: "180")
        try expectApprox("rad(180)", expected: .pi)
    }

    private static func testFactorial() throws {
        try expectCalc("0!", display: "1", copy: "1")
        try expectCalc("5!", display: "120", copy: "120")
        try expectCalc("20!", display: "2,432,902,008,176,640,000", copy: "2432902008176640000")
        try expectCalc("-5!", display: "-120", copy: "-120")
        try expectNil("(-5)!")
        try expectNil("2.5!")
        try expectNil("171!")
    }

    private static func testRadixBitwiseAndConversions() throws {
        try expectCalc("0xff", display: "255", copy: "255")
        try expectCalc("0b1010 + 0o10", display: "18", copy: "18")
        try expectCalc("1 << 10", display: "1,024", copy: "1024")
        try expectCalc("1024 >> 3", display: "128", copy: "128")
        try expectCalc("0xff & 0x0f", display: "15", copy: "15")
        try expectCalc("0x10 | 0x01", display: "17", copy: "17")
        try expectCalc("255 in hex", display: "0xFF", copy: "0xFF", expression: "255 → hex")
        try expectCalc("10 to bin", display: "0b1010", copy: "0b1010", expression: "10 → bin")
        try expectCalc("64 -> oct", display: "0o100", copy: "0o100", expression: "64 → oct")
        try expectCalc("255 转 十六进制", display: "0xFF", copy: "0xFF", expression: "255 → hex")
        try expectCalc("255转16进制", display: "0xFF", copy: "0xFF", expression: "255 → hex")
        try expectCalc("0xff in dec", display: "255", copy: "255", expression: "0xFF → dec")
        try expectCalc("-255 in hex", display: "-0xFF", copy: "-0xFF")
        try expectNil("10.5 in hex")
        try expectNil("1 << 64")
    }

    private static func testEqualsAndAutoCloseParens() throws {
        try expectCalc("=42", display: "42", copy: "42", expression: "42")
        try expectCalc("=-42", display: "-42", copy: "-42", expression: "-42")
        try expectApprox("=pi", expected: .pi, expression: "pi")
        try expectCalc("1 + 2 =", display: "3", copy: "3", expression: "1 + 2")
        try expectNil("=")
        try expectNil("==")
        try expectNil("1 = 2")

        try expectCalc("sqrt(9", display: "3", copy: "3", expression: "sqrt(9)")
        try expectCalc("(1 + 2) * (3 + 4", display: "21", copy: "21", expression: "(1 + 2) × (3 + 4)")
        try expectCalc("max(1, 2", display: "2", copy: "2", expression: "max(1, 2)")
        try expectNil("(1 + ")
        try expectNil("max(1,")
        try expectNil("(1 + 2))")
        try expectNil("(42")
    }

    private static func testNonTriggerAndErrorGuards() throws {
        let nonTriggerInputs = [
            "",
            "   ",
            "safari",
            "微信",
            "计算器",
            "1",
            "42",
            "-5",
            "(42)",
            "3.14",
            "1password",
            "360",
            "7zip",
            "2do",
            "4k",
            "e",
            "pi",
            "tau",
            "sin",
            "log",
            "abs",
            "1/0",
            "sqrt(-1)",
            "ln(0)",
            "ln(-5)",
            "asin(2)",
            "1+",
            "1,23",
            "0,100",
            "1234,567",
            "0x1g",
            "1.2.3",
            "1e5.2",
            String(repeating: "(", count: 100) + "1" + String(repeating: ")", count: 100),
            String(repeating: "1+", count: 300) + "1",
        ]
        for input in nonTriggerInputs {
            try expectNil(input)
        }
    }
}
