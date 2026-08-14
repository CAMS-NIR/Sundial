// DeepSeek as an alternative source for the dials.
//
// Point Claude Code at another backend — `ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic`
// with a DeepSeek key — and Sundial's usual reading becomes meaningless: it queries Anthropic's usage
// endpoint, which knows nothing about a DeepSeek account, so the dials would show a figure with no
// relation to what is actually being billed. Worse, they would show it without complaining. This
// reads DeepSeek's own balance instead, and the app switches to it whenever it is configured.
//
// Two facts about DeepSeek decide what can be shown at all:
//
//   · **There is no "tokens remaining".** The only account endpoint is `GET /user/balance`, and it
//     returns money — CNY or USD. Billing is pay-as-you-go: cost is tokens × price, taken off the
//     balance. So "how much is left" is a currency amount, not a quota percentage.
//   · **There is no spend endpoint.** Nothing reports usage or cost. The only way to know what has
//     been spent is to watch the balance fall.
//
// The consequence for the interface: money has no natural nought-to-a-hundred, so the arc cannot be
// "fraction of allowance used" the way the Claude dials are. It is **the fraction of today's opening
// balance that has been spent**, which resets each midnight — the same daily rhythm the five-hour and
// weekly dials already speak in, so the sun's mood keeps meaning the same kind of thing. The figure
// in the middle of the dial is the money left, because that is the number anybody actually wants.

import Foundation

// MARK: - Configuration

/// Where the key comes from.
///
/// **Environment variables are not enough here.** The status-line script in `extras/` can read
/// `ANTHROPIC_BASE_URL` straight out of its environment because Claude Code starts it. Sundial is
/// launched from the Finder, which gives it a login environment with none of the user's shell exports
/// in it — so a `~/.zshrc` line setting the base URL is invisible to this process. Everything below
/// is therefore read from files.
struct DeepSeekConfig {
    let key: String

    private static var claudeDir: URL {
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }

    /// The config as it stands, or nil to carry on talking to Anthropic.
    ///
    /// Read fresh each time rather than cached: someone who has just added the key should see the
    /// dials change on the next poll, not on the next launch.
    static func discover() -> DeepSeekConfig? {
        // 1. A key file on its own is an unambiguous "use DeepSeek".
        let keyFile = claudeDir.appendingPathComponent("deepseek.key")
        if let raw = try? String(contentsOf: keyFile, encoding: .utf8) {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { return DeepSeekConfig(key: key) }
        }
        // 2. Otherwise Claude Code's own settings. Its `env` block is how a persistent redirection is
        //    normally configured, and unlike a shell export it is a file this process can read.
        guard let data = try? Data(contentsOf: claudeDir.appendingPathComponent("settings.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let env = root["env"] as? [String: Any] else { return nil }
        func str(_ k: String) -> String? {
            (env[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let key = str("DEEPSEEK_API_KEY"), !key.isEmpty {
            return DeepSeekConfig(key: key)
        }
        // The Anthropic variables are only trusted once the base URL says the traffic really is going
        // to DeepSeek. Reading them unconditionally would send an Anthropic key to a third party,
        // which is a credential leak rather than merely a failed request.
        guard let base = str("ANTHROPIC_BASE_URL")?.lowercased(),
              base.contains("deepseek.com") else { return nil }
        for name in ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY"] {
            if let key = str(name), !key.isEmpty { return DeepSeekConfig(key: key) }
        }
        return nil
    }
}

// MARK: - The balance

struct DeepSeekBalance {
    let currency: String
    let total: Double
    let granted: Double
    let toppedUp: Double
    let isAvailable: Bool

    var symbol: String {
        switch currency {
        case "CNY": return "¥"
        case "USD": return "$"
        default: return currency.isEmpty ? "" : currency + " "
        }
    }

    func money(_ amount: Double) -> String {
        // Decimals only below a hundred. The ring's clear space is 44pt and "¥1234.56" does not fit,
        // but more than that: the pennies of a prepaid balance are not what anybody is squinting at a
        // dial to find out, while "¥12.5" left over genuinely is worth the one decimal.
        symbol + String(format: amount >= 100 ? "%.0f" : "%.1f", amount)
    }

    func moneyExact(_ amount: Double) -> String { symbol + String(format: "%.2f", amount) }
}

enum DeepSeekError: Error {
    case rejected           // 401/403 — the key is wrong, retrying will not help
    case http(Int)
    case network
    case malformed
}

// MARK: - Fetching

enum DeepSeekAPI {
    static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!

    /// One request, on whatever queue the caller is already on. Synchronous by design: the usage
    /// fetcher already runs on a utility queue and its own flow is written this way.
    static func fetchBalance(key: String, timeout: TimeInterval = 12) -> Result<DeepSeekBalance, DeepSeekError> {
        var req = URLRequest(url: balanceURL)
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = timeout

        var out: Result<DeepSeekBalance, DeepSeekError> = .failure(.network)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, response, _ in
            defer { done.signal() }
            guard let http = response as? HTTPURLResponse, let data else { return }
            if http.statusCode == 401 || http.statusCode == 403 {
                out = .failure(.rejected); return
            }
            guard http.statusCode == 200 else { out = .failure(.http(http.statusCode)); return }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let infos = root["balance_infos"] as? [[String: Any]], !infos.isEmpty else {
                out = .failure(.malformed); return
            }
            // The amounts come back as strings ("110.00"), not numbers.
            func num(_ info: [String: Any], _ field: String) -> Double {
                if let s = info[field] as? String, let d = Double(s) { return d }
                if let d = info[field] as? Double { return d }
                return 0
            }
            // More than one currency can be present. Take the funded one: a zeroed USD row sitting
            // beside a funded CNY row would otherwise be reported as an empty account.
            guard let best = infos.max(by: { num($0, "total_balance") < num($1, "total_balance") }) else {
                out = .failure(.malformed); return
            }
            out = .success(DeepSeekBalance(
                currency: best["currency"] as? String ?? "",
                total: num(best, "total_balance"),
                granted: num(best, "granted_balance"),
                toppedUp: num(best, "topped_up_balance"),
                isAvailable: root["is_available"] as? Bool ?? true))
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 3)
        return out
    }
}

// MARK: - Today's spend

/// The opening balance for the day, so spend can be derived at all.
///
/// Kept in `UserDefaults` rather than shared with the status-line script's own state file. Sharing
/// would give one baseline instead of two slightly different ones, but it would also mean two
/// processes writing the same JSON, and the failure that buys — one clobbering the other's session
/// baselines — is worse than the two front-ends disagreeing by a few minutes' worth of spend.
enum DeepSeekDay {
    private static let dayKey = "DeepSeekDay"
    private static let openKey = "DeepSeekDayOpen"
    private static let currencyKey = "DeepSeekDayCurrency"

    /// Records today's opening balance if it is not already known, and returns it.
    ///
    /// A change of currency resets it. Subtracting a CNY figure from a USD one produces a number, and
    /// that number is nonsense.
    static func opening(for balance: DeepSeekBalance, today: String = todayString()) -> Double {
        let d = UserDefaults.standard
        if d.string(forKey: dayKey) == today,
           d.string(forKey: currencyKey) == balance.currency,
           let open = d.object(forKey: openKey) as? Double {
            // A balance above the recorded opening means a top-up. Move the opening up to match,
            // otherwise the rest of the day reports negative spend.
            if balance.total > open {
                d.set(balance.total, forKey: openKey)
                return balance.total
            }
            return open
        }
        d.set(today, forKey: dayKey)
        d.set(balance.currency, forKey: currencyKey)
        d.set(balance.total, forKey: openKey)
        return balance.total
    }

    static func todayString(_ date: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// What the interface draws: one row, carrying the balance as its figure and the day's spend as
    /// its arc.
    static func row(for balance: DeepSeekBalance) -> UsageRow {
        let open = opening(for: balance)
        let spent = max(0, open - balance.total)
        // Guard the division: an account that opened the day at nought cannot have a meaningful
        // fraction, and 0/0 would be a crash dressed up as a reading.
        let frac = open > 0.0001 ? spent / open : 0
        return UsageRow(label: "DeepSeek",
                        percent: Int((frac * 100).rounded()),
                        resetAt: nil,
                        priority: 0,
                        display: balance.money(balance.total),
                        detail: spent > 0.0049
                            ? "−" + balance.moneyExact(spent)
                            : balance.moneyExact(balance.total))
    }
}
