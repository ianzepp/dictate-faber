import AppKit
import FaberRuntime
import Foundation

faberInstallRoutes()
let host = AppleHost()
installFaberHost(host)

// Golden parity harness executing all 1,254 Python/Swift golden cases directly against pure Faber!
private struct GoldenFile: Decodable {
    struct Pair: Decodable { let source: String; let replacement: String }
    struct Msg: Decodable { let role: String; let content: String }
    struct Drift: Decodable { let source: String; let cleaned: String; let expected: Bool; let accepted: String? }
    struct MatcherCase: Decodable {
        struct Opcode: Decodable { let tag: String; let i1: Int; let i2: Int; let j1: Int; let j2: Int }
        let a: [String]; let b: [String]; let autojunk: Bool; let ratio: Double; let opcodes: [Opcode]
    }
    struct ReplaceCase: Decodable { let text: String; let pairs: [Pair]; let expected: String }
    struct WrappedCase: Decodable { let text: String; let expected: String }
    struct ChunksCase: Decodable { let text: String; let expected: [String] }
    struct MessagesCase: Decodable { let text: String; let pairs: [Pair]; let expected: [Msg] }
    let drift: [Drift]
    let matcher: [MatcherCase]
    let replacements: [ReplaceCase]
    let wrappers: [WrappedCase]
    let chunks: [ChunksCase]
    let messages: [MessagesCase]
}

func runGoldenSuite(path: String) -> Int32 {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let golden = try? JSONDecoder().decode(GoldenFile.self, from: data)
    else {
        FileHandle.standardError.write(Data("Failed to decode golden JSON at \(path)\n".utf8))
        return 2
    }

    var failures: [String] = []
    var total = 0

    for (idx, c) in golden.matcher.enumerated() {
        total += 1
        let m = Matcher.new_matcher(c.a, c.b, c.autojunk)
        let r = Matcher.ratio(m)
        if abs(r - c.ratio) > 1e-12 {
            failures.append("matcher[\(idx)] ratio got=\(r) expected=\(c.ratio)")
            continue
        }
        let ops = Matcher.opcodes(m)
        if ops.count != c.opcodes.count {
            failures.append("matcher[\(idx)] opcodes count got=\(ops.count) expected=\(c.opcodes.count)")
            continue
        }
        for (o, e) in zip(ops, c.opcodes) {
            if o.tag != e.tag || o.i1 != e.i1 || o.i2 != e.i2 || o.j1 != e.j1 || o.j2 != e.j2 {
                failures.append("matcher[\(idx)] opcode mismatch got=(\(o.tag),\(o.i1),\(o.i2),\(o.j1),\(o.j2)) expected=(\(e.tag),\(e.i1),\(e.i2),\(e.j1),\(e.j2))")
                break
            }
        }
    }

    for (idx, c) in golden.drift.enumerated() {
        total += 1
        let gotDrift = Cleanup.drifted(c.source, c.cleaned)
        let gotAcc = Cleanup.accepted(c.source, c.cleaned)
        if gotDrift != c.expected || gotAcc != c.accepted {
            failures.append("drift[\(idx)] src=\(c.source) clean=\(c.cleaned) drift=(\(gotDrift) vs \(c.expected)) acc=(\(String(describing: gotAcc)) vs \(String(describing: c.accepted)))")
        }
    }

    for (idx, c) in golden.replacements.enumerated() {
        total += 1
        let pairs = c.pairs.map { Config.Replacement(source: $0.source, replacement: $0.replacement) }
        let got = Cleanup.replacements(c.text, pairs)
        if got != c.expected {
            failures.append("replacements[\(idx)] got=\(String(reflecting: got)) expected=\(String(reflecting: c.expected))")
        }
    }

    for (idx, c) in golden.wrappers.enumerated() {
        total += 1
        let got = Cleanup.strip_wrapping(c.text)
        if got != c.expected {
            failures.append("wrappers[\(idx)] got=\(String(reflecting: got)) expected=\(String(reflecting: c.expected))")
        }
    }

    for (idx, c) in golden.chunks.enumerated() {
        total += 1
        let got = Cleanup.chunks(c.text)
        if got != c.expected {
            failures.append("chunks[\(idx)] got=\(got) expected=\(c.expected)")
        }
    }

    for (idx, c) in golden.messages.enumerated() {
        total += 1
        let pairs = c.pairs.map { Config.Replacement(source: $0.source, replacement: $0.replacement) }
        let got = Cleanup.messages(c.text, pairs)
        let ok = got.count == c.expected.count && zip(got, c.expected).allSatisfy { $0.role == $1.role && $0.content == $1.content }
        if !ok {
            failures.append("messages[\(idx)] mismatch")
        }
    }

    if failures.isEmpty {
        print("GOLDEN PARITY OK: \(total)/\(total) cases matched Python/Swift reference identically!")
        return 0
    } else {
        for f in failures.prefix(15) {
            FileHandle.standardError.write(Data("FAIL: \(f)\n".utf8))
        }
        FileHandle.standardError.write(Data("Total failures: \(failures.count)/\(total)\n".utf8))
        return 1
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "--check-config":
    guard arguments.count == 2 else {
        FileHandle.standardError.write(Data("Usage: DictateFaber --check-config CONFIG\n".utf8))
        exit(2)
    }
    do {
        let result = try FaberSermo.answer("@ianzepp/dictate:check_config", opener: arguments[1]) as? String ?? "ERR: empty"
        if result == "OK" {
            print("Config is valid")
            exit(0)
        } else {
            FileHandle.standardError.write(Data("Config problem: \(result)\n".utf8))
            exit(1)
        }
    } catch {
        FileHandle.standardError.write(Data("Config check error: \(error)\n".utf8))
        exit(1)
    }

case "--test-core":
    do {
        let result = try FaberSermo.answer("@ianzepp/dictate:test_core") as? String ?? "FAIL: empty"
        print(result)
        exit(result.hasPrefix("OK") ? 0 : 1)
    } catch {
        FileHandle.standardError.write(Data("Test core error: \(error)\n".utf8))
        exit(1)
    }

case "--verify-golden":
    guard arguments.count == 2 else {
        FileHandle.standardError.write(Data("Usage: DictateFaber --verify-golden PATH_TO_JSON\n".utf8))
        exit(2)
    }
    exit(runGoldenSuite(path: arguments[1]))

case nil:
    let app = NSApplication.shared
    app.delegate = host
    app.setActivationPolicy(.accessory)
    app.run()

default:
    FileHandle.standardError.write(
        Data("Usage: DictateFaber [--check-config CONFIG | --test-core | --verify-golden JSON]\n".utf8)
    )
    exit(2)
}
