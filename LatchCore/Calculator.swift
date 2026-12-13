import Foundation

/// Arithmetic for the search field: + - * / ^ %, parentheses, a few functions and
/// constants. Percent works the way people type it: "200 + 10%" is 220.
public enum Calculator {
    public struct Value: Equatable, Sendable {
        public let number: Double
        /// A bare "n%": a fraction that + and - apply relative to the left side.
        let isPercent: Bool
    }

    enum Token: Equatable {
        case number(Double)
        case op(Character)
        case open, close
        case identifier(String)
        case percent
    }

    static let functions: [String: (Double) -> Double] = [
        "sqrt": { $0.squareRoot() }, "abs": { abs($0) }, "ln": { log($0) }, "log": { log10($0) },
        "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) },
        "round": { $0.rounded() }, "floor": { $0.rounded(.down) }, "ceil": { $0.rounded(.up) },
    ]
    static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E]

    /// The value of `text` if it is arithmetic with at least one operation, so that a
    /// plain number or an app name never shows a result.
    public static func evaluate(_ text: String) -> Double? {
        guard let tokens = tokenize(text), tokens.contains(where: isOperation) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.number.isFinite else { return nil }
        return value.number
    }

    static func isOperation(_ token: Token) -> Bool {
        switch token {
        case .op, .percent: true
        case .identifier(let name): functions[name] != nil
        default: false
        }
    }

    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text.lowercased())
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || c == "." {
                var literal = ""
                while i < chars.count {
                    let d = chars[i]
                    if d.isNumber || d == "." {
                        literal.append(d)
                    } else if d == ",", isThousandsSeparator(chars, at: i) {
                        // "1,000": skip the separator.
                    } else {
                        break
                    }
                    i += 1
                }
                guard let value = Double(literal) else { return nil }
                tokens.append(.number(value))
                continue
            }
            if c.isLetter || c == "π" {
                var name = ""
                while i < chars.count, chars[i].isLetter || chars[i] == "π" {
                    name.append(chars[i])
                    i += 1
                }
                guard functions[name] != nil || constants[name] != nil else { return nil }
                tokens.append(.identifier(name))
                continue
            }
            switch c {
            case "+", "-", "^": tokens.append(.op(c))
            case "*", "×": tokens.append(.op("*"))
            case "/", "÷": tokens.append(.op("/"))
            case "−": tokens.append(.op("-"))
            case "(": tokens.append(.open)
            case ")": tokens.append(.close)
            case "%": tokens.append(.percent)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    static func isThousandsSeparator(_ chars: [Character], at i: Int) -> Bool {
        let group = chars[(i + 1)..<min(i + 4, chars.count)]
        return group.count == 3 && group.allSatisfy(\.isNumber) && (i + 4 == chars.count || !chars[i + 4].isNumber)
    }

    struct Parser {
        let tokens: [Token]
        var index = 0

        var isAtEnd: Bool { index == tokens.count }

        mutating func next() -> Token? {
            guard index < tokens.count else { return nil }
            defer { index += 1 }
            return tokens[index]
        }

        func peek() -> Token? { index < tokens.count ? tokens[index] : nil }

        mutating func parseExpression() -> Value? {
            guard var left = parseTerm() else { return nil }
            while case .op(let op)? = peek(), op == "+" || op == "-" {
                index += 1
                guard let right = parseTerm() else { return nil }
                let sign: Double = op == "+" ? 1 : -1
                let number = right.isPercent ? left.number * (1 + sign * right.number) : left.number + sign * right.number
                left = Value(number: number, isPercent: false)
            }
            return left
        }

        mutating func parseTerm() -> Value? {
            guard var left = parsePower() else { return nil }
            while case .op(let op)? = peek(), op == "*" || op == "/" {
                index += 1
                guard let right = parsePower() else { return nil }
                left = Value(number: op == "*" ? left.number * right.number : left.number / right.number, isPercent: false)
            }
            return left
        }

        mutating func parsePower() -> Value? {
            guard let base = parseUnary() else { return nil }
            guard case .op("^")? = peek() else { return base }
            index += 1
            guard let exponent = parsePower() else { return nil }
            return Value(number: pow(base.number, exponent.number), isPercent: false)
        }

        mutating func parseUnary() -> Value? {
            if case .op(let op)? = peek(), op == "-" || op == "+" {
                index += 1
                guard let value = parseUnary() else { return nil }
                return Value(number: op == "-" ? -value.number : value.number, isPercent: value.isPercent)
            }
            return parsePostfix()
        }

        mutating func parsePostfix() -> Value? {
            guard let value = parsePrimary() else { return nil }
            if case .percent? = peek() {
                index += 1
                return Value(number: value.number / 100, isPercent: true)
            }
            return value
        }

        mutating func parsePrimary() -> Value? {
            switch next() {
            case .number(let n)?:
                return Value(number: n, isPercent: false)
            case .open?:
                guard let inner = parseExpression(), case .close? = next() else { return nil }
                return Value(number: inner.number, isPercent: false)
            case .identifier(let name)?:
                if let constant = Calculator.constants[name] { return Value(number: constant, isPercent: false) }
                guard let function = Calculator.functions[name], case .open? = next(),
                      let argument = parseExpression(), case .close? = next() else { return nil }
                return Value(number: function(argument.number), isPercent: false)
            default:
                return nil
            }
        }
    }

    // MARK: - Formatting

    /// For display: grouped, up to 12 significant digits.
    public static func display(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = 12
        if abs(value) >= 1e15 || (abs(value) < 1e-9 && value != 0) {
            formatter.numberStyle = .scientific
            formatter.maximumSignificantDigits = 10
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// For the clipboard: no grouping, so it pastes into other calculations.
    public static func plain(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.usesGroupingSeparator = false
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = 15
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if abs(value) >= 1e15 || (abs(value) < 1e-9 && value != 0) {
            formatter.numberStyle = .scientific
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
