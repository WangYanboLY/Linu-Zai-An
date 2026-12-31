import Foundation
import CryptoKit

/// Response accounting only. Never store the request, response, or a reversible identifier.
struct LinuUsage {
    struct Entry: Codable {
        let at: Double
        let input: Int?
        let output: Int?
        let cached: Int?
        let amount: Double?
        let estimated: Bool
        let historical: Bool
        let model: String?
    }
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Linu/Usage")
    var entries: [Entry] = []

    static func parse(_ data: Data, at: Double, historical: Bool = false) -> Entry {
        let object = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any] ?? [:]
        let usage = object["usage"] as? [String:Any] ?? [:]
        let details = usage["input_tokens_details"] as? [String:Any] ?? [:]
        let input = usage["input_tokens"] as? Int
        let output = usage["output_tokens"] as? Int
        let cached = (details["cached_tokens"] as? Int) ?? ((input ?? 1024) < 1024 ? 0 : nil)
        let valid = input != nil && output != nil && (input ?? -1) >= 0 && (output ?? -1) >= 0 &&
            (input ?? 0) < 1_000_000_000 && (output ?? 0) < 1_000_000_000 &&
            (usage["total_tokens"] == nil || usage["total_tokens"] as? Int == (input ?? 0) + (output ?? 0))
        let model = object["model"] as? String ?? ""
        let tier = object["service_tier"] as? String ?? "default"
        let actual = ((usage["cost_usd"] ?? object["cost_usd"]) as? Double).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
        func price() -> Double? {
            if let value = actual { return value }
            guard valid, let i = input, let o = output, let c = cached, c >= 0, c <= i,
                  let priced = SoulRequest.models.first, priced == "gpt-6.3-astra",
                  model == priced || (model.hasPrefix(priced+"-") && model.dropFirst(priced.count).range(of:"^-[0-9]{4}-[0-9]{2}-[0-9]{2}$",options:.regularExpression) != nil),
                  ["default","standard","auto"].contains(tier) else { return nil }
            var regular = i-c
            let long = i > 272000
            var cost = Double(c) * (long ? 0.80 : 0.40) + Double(o) * (long ? 60 : 40)
            for fields in [details,usage] {
                for (key,value) in fields where key.contains("write") || key.contains("creation") {
                    guard let count = value as? Int, count >= 0, count <= regular else { return nil }
                    if count == 0 { continue }
                    guard fields.keys.contains("input_tokens") == false else { return nil }
                    switch key {
                    case "cache_write_30m_tokens", "cache_creation_30m_tokens": cost += Double(count) * (long ? 20 : 10)
                    case "cache_write_12h_tokens", "cache_creation_12h_tokens": cost += Double(count) * (long ? 40 : 20)
                    default: return nil
                    }
                    regular -= count
                }
            }
            return (cost + Double(regular) * (long ? 16 : 8)) / 1_000_000
        }
        return Entry(at:at,input:valid ? input:nil,output:valid ? output:nil,cached:cached,
                     amount:price(),estimated:actual == nil,historical:historical,
                     model:SoulRequest.models.first(where: { model == $0 || model.hasPrefix($0 + "-") }))
    }

    static func record(_ data:Data, attempt:String, requestID:String? = nil, folder:URL = directory) {
        let obj = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        let identity = (obj?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? requestID ?? attempt
        let digest = SHA256.hash(data:Data(identity.utf8)).map { String(format:"%02x",$0) }.joined()
        let entry = parse(data, at:obj?["created_at"] as? Double ?? Date().timeIntervalSince1970)
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let target = folder.appendingPathComponent(digest + ".json")
            let temp = folder.appendingPathComponent(UUID().uuidString + ".pending")
            try JSONEncoder().encode(entry).write(to:temp,options:.withoutOverwriting)
            defer { try? FileManager.default.removeItem(at:temp) }
            try FileManager.default.linkItem(at:temp,to:target)
        } catch let e as CocoaError where e.code == .fileWriteFileExists { return }
        catch { NSLog("Linu usage unavailable") }
    }

    static func read(_ folder:URL = directory) -> LinuUsage {
        let list = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        return LinuUsage(entries:list.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf:url) else { return nil }
            return try? JSONDecoder().decode(Entry.self,from:data)
        })
    }

    func display(_ window:String, now:Double = Date().timeIntervalSince1970) -> (String,String) {
        // The API account has no verified reset timestamp in response usage.
        guard window == "1h" || window == "24h" else { return ("—","$ 未核") }
        let start = now - (window == "1h" ? 3600 : 86400)
        let rows = entries.filter { $0.at >= start && $0.at <= now }
        let known = rows.filter { $0.input != nil && $0.output != nil }
        let total = known.reduce(0) { $0 + ($1.input ?? 0) + ($1.output ?? 0) }
        let partial = known.count < rows.count || rows.contains(where: { $0.historical })
        let tokens = known.isEmpty ? "—" : (partial ? "≥" : "") + total.formatted()
        guard !rows.isEmpty, rows.allSatisfy({ $0.amount != nil }) else { return (tokens,"$ 未核") }
        let sum = rows.reduce(0.0) { $0 + ($1.amount ?? 0) }
        let prefix = (partial ? "≥" : "") + (rows.contains(where: { $0.estimated }) ? "≈$" : "$")
        let money = sum.formatted(.number.precision(.fractionLength(2...9)).grouping(.never))
        return (tokens, prefix + money)
    }
}
