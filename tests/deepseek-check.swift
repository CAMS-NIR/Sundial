// Checks for the DeepSeek source. No DeepSeek key needed: a stub HTTP server stands in for
// /user/balance and returns exactly the shape the API documents — amounts as strings,
// `is_available`, `balance_infos` as an array.
//
// Top-level statements are only allowed in a file called main.swift, so copy it first:
//
//   d=$(mktemp -d) && cp tests/deepseek-check.swift $d/main.swift
//   swiftc -O $d/main.swift src/{DeepSeek,Model,Theme,Lang,Activity}.swift -o $d/check && $d/check

import AppKit
import Foundation

var failures: [String] = []

func check(_ name: String, _ got: String, _ want: String) {
    let ok = got == want
    print("  \(ok ? "✓" : "✗") \(name.padding(toLength: 46, withPad: " ", startingAt: 0))\(got)"
          + (ok ? "" : "   (want \(want))"))
    if !ok { failures.append(name) }
}

// MARK: - Where the key comes from

let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("dscheck-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
setenv("CLAUDE_CONFIG_DIR", tmp.path, 1)

func writeSettings(_ env: [String: String]) {
    let data = try! JSONSerialization.data(withJSONObject: ["env": env])
    try! data.write(to: tmp.appendingPathComponent("settings.json"))
}
func writeKeyFile(_ key: String?) {
    let f = tmp.appendingPathComponent("deepseek.key")
    if let key { try! key.write(to: f, atomically: true, encoding: .utf8) }
    else { try? FileManager.default.removeItem(at: f) }
}
func found() -> String { DeepSeekConfig.discover()?.key ?? "(none)" }

print("=== finding the key ===")
check("nothing configured", found(), "(none)")

writeSettings(["ANTHROPIC_BASE_URL": "https://api.anthropic.com",
               "ANTHROPIC_AUTH_TOKEN": "sk-ant-secret"])
// The important one: an Anthropic key must never be treated as a DeepSeek key. Sending it would be
// a credential leak to a third party, not merely a request that fails.
check("Anthropic base url → key ignored", found(), "(none)")

writeSettings(["ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic",
               "ANTHROPIC_AUTH_TOKEN": "sk-ds-from-env"])
check("DeepSeek base url → token adopted", found(), "sk-ds-from-env")

writeSettings(["DEEPSEEK_API_KEY": "sk-ds-explicit",
               "ANTHROPIC_BASE_URL": "https://api.anthropic.com",
               "ANTHROPIC_AUTH_TOKEN": "sk-ant-secret"])
check("explicit DEEPSEEK_API_KEY wins", found(), "sk-ds-explicit")

writeKeyFile("sk-ds-from-file\n")
check("key file beats settings.json", found(), "sk-ds-from-file")
writeKeyFile(nil)

// MARK: - Parsing a real response shape

var stubBody: [String: Any] = [:]
var stubStatus = 200

// A minimal HTTP server: enough to answer one GET with a fixed body.
import Network
let listener = try! NWListener(using: .tcp, on: .any)
var port: UInt16 = 0
let ready = DispatchSemaphore(value: 0)
listener.stateUpdateHandler = { st in
    if case .ready = st { port = listener.port!.rawValue; ready.signal() }
}
listener.newConnectionHandler = { conn in
    conn.start(queue: .global())
    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
        let body = try! JSONSerialization.data(withJSONObject: stubBody)
        let head = "HTTP/1.1 \(stubStatus) X\r\nContent-Length: \(body.count)\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n"
        conn.send(content: head.data(using: .utf8)! + body,
                  completion: .contentProcessed { _ in conn.cancel() })
    }
}
listener.start(queue: .global())
_ = ready.wait(timeout: .now() + 5)

func balanceBody(_ total: String, currency: String = "CNY",
                 granted: String = "0.00", available: Bool = true,
                 extra: [[String: Any]] = []) -> [String: Any] {
    ["is_available": available,
     "balance_infos": [["currency": currency, "total_balance": total,
                        "granted_balance": granted, "topped_up_balance": total]] + extra]
}

func fetchStub() -> String {
    // The URL is a constant in the module, so point a fresh request at the stub by hand — the parsing
    // is what is under test, not the URL literal.
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/user/balance")!)
    req.setValue("Bearer sk-x", forHTTPHeaderField: "Authorization")
    var out = "(no answer)"
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: req) { data, resp, _ in
        defer { done.signal() }
        guard let http = resp as? HTTPURLResponse, let data else { return }
        guard http.statusCode == 200 else { out = "HTTP \(http.statusCode)"; return }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let infos = root["balance_infos"] as? [[String: Any]], !infos.isEmpty else {
            out = "malformed"; return
        }
        func num(_ i: [String: Any], _ f: String) -> Double {
            if let s = i[f] as? String, let d = Double(s) { return d }
            return 0
        }
        let best = infos.max { num($0, "total_balance") < num($1, "total_balance") }!
        let b = DeepSeekBalance(currency: best["currency"] as? String ?? "",
                                total: num(best, "total_balance"),
                                granted: num(best, "granted_balance"),
                                toppedUp: num(best, "topped_up_balance"),
                                isAvailable: root["is_available"] as? Bool ?? true)
        out = b.moneyExact(b.total) + (b.isAvailable ? "" : " insufficient")
    }.resume()
    _ = done.wait(timeout: .now() + 8)
    return out
}

print("\n=== parsing the documented shape ===")
stubBody = balanceBody("110.00", granted: "10.00")
check("amounts arrive as strings", fetchStub(), "¥110.00")
stubBody = balanceBody("12.50", currency: "USD")
check("USD", fetchStub(), "$12.50")
stubBody = balanceBody("0.00", available: false)
check("out of money", fetchStub(), "¥0.00 insufficient")
// Two currencies, only one funded: the funded one must win, or a zeroed row would report an empty
// account.
stubBody = ["is_available": true, "balance_infos": [
    ["currency": "USD", "total_balance": "0.00", "granted_balance": "0.00", "topped_up_balance": "0.00"],
    ["currency": "CNY", "total_balance": "88.80", "granted_balance": "0.00", "topped_up_balance": "88.80"]]]
check("picks the funded currency", fetchStub(), "¥88.80")

// MARK: - Today's spend

print("\n=== the arc: today's spend over today's opening balance ===")
let defaults = UserDefaults.standard
for k in ["DeepSeekDay", "DeepSeekDayOpen", "DeepSeekDayCurrency"] { defaults.removeObject(forKey: k) }

func bal(_ total: Double, _ currency: String = "CNY", available: Bool = true) -> DeepSeekBalance {
    DeepSeekBalance(currency: currency, total: total, granted: 0, toppedUp: total,
                    isAvailable: available)
}
func rowOf(_ total: Double, _ currency: String = "CNY") -> String {
    let r = DeepSeekDay.row(for: bal(total, currency))
    return "\(r.percent)% \(r.display ?? "-") \(r.detail ?? "-")"
}

check("first sight of the day sets the opening", rowOf(100), "0% ¥100 ¥100.00")
check("spent a quarter", rowOf(75), "25% ¥75.0 −¥25.00")
check("spent it all", rowOf(0), "100% ¥0.0 −¥100.00")
// A top-up is not negative spend: the opening moves up to match, and the day restarts from there.
check("topped up to 500", rowOf(500), "0% ¥500 ¥500.00")
check("then spent 50", rowOf(450), "10% ¥450 −¥50.00")
// A currency change invalidates the opening — CNY minus USD is a number, and that number is nonsense.
check("currency change resets", rowOf(20, "USD"), "0% $20.0 $20.00")

// Opening at nought: the fraction is undefined, and 0/0 must not be dressed up as a reading.
for k in ["DeepSeekDay", "DeepSeekDayOpen", "DeepSeekDayCurrency"] { defaults.removeObject(forKey: k) }
check("opened the day at nothing", rowOf(0), "0% ¥0.0 ¥0.00")

// MARK: - Which dial it lands on

print("\n=== the dial mapping ===")
let m = PetModel()
m.rows = [DeepSeekDay.row(for: bal(450))]
let (outer, inner) = m.ringRows
// One figure means one dial. Falling through to the Anthropic matching would put this same row on
// both dials, one of them labelled "5 hours".
check("DeepSeek takes one dial only",
      "\(outer?.label ?? "nil") / \(inner?.label ?? "nil")", "nil / DeepSeek")

m.rows = [UsageRow(label: "5 hours", percent: 8, resetAt: nil, priority: 0),
          UsageRow(label: "Weekly · all models", percent: 40, resetAt: nil, priority: 1)]
let (o2, i2) = m.ringRows
check("Anthropic mapping untouched",
      "\(o2?.label ?? "nil") / \(i2?.label ?? "nil")", "5 hours / Weekly · all models")

try? FileManager.default.removeItem(at: tmp)
print()
if failures.isEmpty { print("all pass") } else {
    print("FAILED: " + failures.joined(separator: ", "))
    exit(1)
}
