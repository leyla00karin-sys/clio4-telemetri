import Foundation

enum FormulaError: Error, Equatable, LocalizedError {
    case syntaxError(String)
    case unknownIdentifier(String)
    case outOfBoundsByte(index: Int, count: Int)
    case divisionByZero

    var errorDescription: String? {
        switch self {
        case .syntaxError(let msg): return "Formül sözdizimi hatası: \(msg)"
        case .unknownIdentifier(let id): return "Bilinmeyen tanımlayıcı: \(id)"
        case .outOfBoundsByte(let index, let count): return "Byte indeksi (\(index)) yanıt uzunluğunu (\(count)) aşıyor"
        case .divisionByZero: return "Sıfıra bölme hatası"
        }
    }
}

/// Car Scanner / ddt4all formül motoru: A..Z, AA..AZ, SIGNED(x), INT(x), ABS(x), +, -, *, /, ()
final class FormulaEvaluator {
    static let shared = FormulaEvaluator()

    private indirect enum Node {
        case number(Double)
        case byteIndex(Int)
        case unaryMinus(Node)
        case binary(op: BinaryOp, lhs: Node, rhs: Node)
        case function(name: FuncName, arg: Node)
    }

    private enum BinaryOp {
        case add, sub, mul, div
    }

    private enum FuncName {
        case signed, intFloor, absVal
    }

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case plus, minus, star, slash
        case lParen, rParen
    }

    private var cache: [String: Node] = [:]
    private let lock = NSLock()

    func evaluate(_ equation: String, bytes: [UInt8]) throws -> Double {
        let ast = try compiledAST(for: equation)
        return try eval(ast, bytes: bytes)
    }

    func validate(_ equation: String) throws {
        _ = try compiledAST(for: equation)
    }

    /// "A" -> 0, "Z" -> 25, "AA" -> 26, "AC" -> 28, "AE" -> 30, "AL" -> 37
    static func byteIndex(from symbol: String) -> Int? {
        let chars = Array(symbol.uppercased())
        guard !chars.isEmpty, chars.count <= 2 else { return nil }
        for c in chars where c < "A" || c > "Z" {
            return nil
        }
        if chars.count == 1 {
            return Int(chars[0].asciiValue! - Character("A").asciiValue!)
        } else {
            let high = Int(chars[0].asciiValue! - Character("A").asciiValue!) + 1
            let low = Int(chars[1].asciiValue! - Character("A").asciiValue!)
            return high * 26 + low
        }
    }

    private func compiledAST(for equation: String) throws -> Node {
        lock.lock()
        if let cached = cache[equation] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let tokens = try tokenize(equation)
        var parser = Parser(tokens: tokens)
        let node = try parser.parseExpression()
        if !parser.isAtEnd {
            throw FormulaError.syntaxError("Beklenmeyen ifade sonu: \(equation)")
        }

        lock.lock()
        cache[equation] = node
        lock.unlock()
        return node
    }

    private func eval(_ node: Node, bytes: [UInt8]) throws -> Double {
        switch node {
        case .number(let v):
            return v
        case .byteIndex(let idx):
            guard idx >= 0, idx < bytes.count else {
                throw FormulaError.outOfBoundsByte(index: idx, count: bytes.count)
            }
            return Double(bytes[idx])
        case .unaryMinus(let inner):
            return -(try eval(inner, bytes: bytes))
        case .binary(let op, let lhs, let rhs):
            let l = try eval(lhs, bytes: bytes)
            let r = try eval(rhs, bytes: bytes)
            switch op {
            case .add: return l + r
            case .sub: return l - r
            case .mul: return l * r
            case .div:
                if abs(r) < 1e-12 {
                    throw FormulaError.divisionByZero
                }
                return l / r
            }
        case .function(let name, let arg):
            switch name {
            case .signed:
                if case .byteIndex(let idx) = arg {
                    guard idx >= 0, idx < bytes.count else {
                        throw FormulaError.outOfBoundsByte(index: idx, count: bytes.count)
                    }
                    let signedVal = Int8(bitPattern: bytes[idx])
                    return Double(signedVal)
                }
                let val = try eval(arg, bytes: bytes)
                guard val.isFinite else {
                    throw FormulaError.syntaxError("SIGNED() için sonlu olmayan değer")
                }
                let clamped = max(0.0, min(255.0, val.rounded()))
                let u8 = UInt8(clamping: Int(clamped))
                return Double(Int8(bitPattern: u8))
            case .intFloor:
                let val = try eval(arg, bytes: bytes)
                return floor(val)
            case .absVal:
                let val = try eval(arg, bytes: bytes)
                return abs(val)
            }
        }
    }

    private func tokenize(_ input: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var numStr = ""
                var hasDot = false
                while i < chars.count && (chars[i].isNumber || (chars[i] == "." && !hasDot)) {
                    if chars[i] == "." { hasDot = true }
                    numStr.append(chars[i])
                    i += 1
                }
                guard let val = Double(numStr) else {
                    throw FormulaError.syntaxError("Geçersiz sayı: \(numStr)")
                }
                tokens.append(.number(val))
                continue
            }
            if c.isLetter {
                var idStr = ""
                while i < chars.count && chars[i].isLetter {
                    idStr.append(chars[i])
                    i += 1
                }
                tokens.append(.identifier(idStr.uppercased()))
                continue
            }
            switch c {
            case "+": tokens.append(.plus)
            case "-": tokens.append(.minus)
            case "*": tokens.append(.star)
            case "/": tokens.append(.slash)
            case "(": tokens.append(.lParen)
            case ")": tokens.append(.rParen)
            default:
                throw FormulaError.syntaxError("Bilinmeyen karakter: '\(c)'")
            }
            i += 1
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0

        var isAtEnd: Bool { index >= tokens.count }

        private var current: Token? {
            isAtEnd ? nil : tokens[index]
        }

        mutating func parseExpression() throws -> Node {
            var node = try parseTerm()
            while let tok = current {
                if tok == .plus {
                    index += 1
                    let rhs = try parseTerm()
                    node = .binary(op: .add, lhs: node, rhs: rhs)
                } else if tok == .minus {
                    index += 1
                    let rhs = try parseTerm()
                    node = .binary(op: .sub, lhs: node, rhs: rhs)
                } else {
                    break
                }
            }
            return node
        }

        private mutating func parseTerm() throws -> Node {
            var node = try parseUnary()
            while let tok = current {
                if tok == .star {
                    index += 1
                    let rhs = try parseUnary()
                    node = .binary(op: .mul, lhs: node, rhs: rhs)
                } else if tok == .slash {
                    index += 1
                    let rhs = try parseUnary()
                    node = .binary(op: .div, lhs: node, rhs: rhs)
                } else {
                    break
                }
            }
            return node
        }

        private mutating func parseUnary() throws -> Node {
            if current == .minus {
                index += 1
                return .unaryMinus(try parseUnary())
            }
            if current == .plus {
                index += 1
                return try parseUnary()
            }
            return try parsePrimary()
        }

        private mutating func parsePrimary() throws -> Node {
            guard let tok = current else {
                throw FormulaError.syntaxError("Beklenmedik formül sonu")
            }
            switch tok {
            case .number(let v):
                index += 1
                return .number(v)
            case .identifier(let name):
                index += 1
                if current == .lParen {
                    index += 1
                    let arg = try parseExpression()
                    guard current == .rParen else {
                        throw FormulaError.syntaxError("\(name)(...) kapanış parantezi eksik")
                    }
                    index += 1
                    switch name {
                    case "SIGNED": return .function(name: .signed, arg: arg)
                    case "INT": return .function(name: .intFloor, arg: arg)
                    case "ABS": return .function(name: .absVal, arg: arg)
                    default: throw FormulaError.unknownIdentifier(name)
                    }
                } else {
                    guard let bIdx = FormulaEvaluator.byteIndex(from: name) else {
                        throw FormulaError.unknownIdentifier(name)
                    }
                    return .byteIndex(bIdx)
                }
            case .lParen:
                index += 1
                let inner = try parseExpression()
                guard current == .rParen else {
                    throw FormulaError.syntaxError("Kapanış parantezi ')' eksik")
                }
                index += 1
                return inner
            default:
                throw FormulaError.syntaxError("Beklenmeyen token: \(tok)")
            }
        }
    }
}
