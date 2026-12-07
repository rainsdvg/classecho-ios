import Foundation

/// 知识库。直接读取仓库里原样拷进 Bundle 的 JSON：
///   Resources/knowledge/basic.json          （内置基础库）
///   Resources/knowledge-packs/<学科>.json    （26 个学科包）
///
/// 对应 Android 版 `app/src/main/assets/knowledge*/` + KnowledgeRepository。
/// 检索用轻量关键词打分（Android 版也是本地关键词匹配，不走向量库）。
@MainActor
final class KnowledgeStore: ObservableObject {

    /// 内置基础库 + 已启用学科包的全部条目
    @Published private(set) var entries: [KnowledgeEntry] = []

    /// 供 QAEngine 判断「有没有可用资料」用。
    var isEmpty: Bool { entries.isEmpty }
    /// Bundle 里实际存在的学科包名（不含 .json），供设置页勾选
    @Published private(set) var availablePacks: [String] = []

    private var basic: [KnowledgeEntry] = []
    private var packs: [String: [KnowledgeEntry]] = [:]

    func load() {
        basic = Self.readArray(resource: "basic", subdirectory: "knowledge")
        packs.removeAll()
        var names: [String] = []
        if let urls = Bundle.main.urls(forResourcesWithExtension: "json",
                                       subdirectory: "knowledge-packs") {
            for url in urls {
                let name = url.deletingPathExtension().lastPathComponent
                let items = Self.readArray(at: url)
                guard !items.isEmpty else { continue }
                packs[name] = items
                names.append(name)
            }
        }
        availablePacks = names.sorted()
    }

    /// 按启用集合重建生效条目。
    func apply(enabled: Set<String>) {
        var all = basic
        for name in enabled.sorted() {
            if let items = packs[name] { all.append(contentsOf: items) }
        }
        entries = all
    }

    /// 关键词打分检索。命中 title 权重 3、tags 权重 2、content 权重 1。
    func search(_ query: String, limit: Int = 6) -> [KnowledgeEntry] {
        let tokens = Self.tokenize(query)
        guard !tokens.isEmpty else { return [] }
        var scored: [(KnowledgeEntry, Int)] = []
        for entry in entries {
            var score = 0
            for token in tokens {
                if entry.title.contains(token) { score += 3 }
                if entry.tags.contains(token) { score += 2 }
                if entry.content.contains(token) { score += 1 }
            }
            if score > 0 { scored.append((entry, score)) }
        }
        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: - 读取

    private static func readArray(resource: String, subdirectory: String) -> [KnowledgeEntry] {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "json",
                                        subdirectory: subdirectory) else {
            return []
        }
        return readArray(at: url)
    }

    private static func readArray(at url: URL) -> [KnowledgeEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([KnowledgeEntry].self, from: data)) ?? []
    }

    /// 粗切词：中文按 2 字滑窗 + 英文数字按词。够用且零依赖，
    /// 对应 Android 版不引分词库的做法。
    private static func tokenize(_ text: String) -> [String] {
        var tokens = Set<String>()
        let lower = text.lowercased()
        var latin = ""
        for ch in lower {
            if ch.isASCII, ch.isLetter || ch.isNumber {
                latin.append(ch)
            } else {
                if latin.count >= 2 { tokens.insert(latin) }
                latin = ""
            }
        }
        if latin.count >= 2 { tokens.insert(latin) }

        let cjk = lower.filter { $0.unicodeScalars.first.map { $0.value >= 0x4E00 && $0.value <= 0x9FFF } ?? false }
        let chars = Array(cjk)
        if chars.count >= 2 {
            for i in 0..<(chars.count - 1) {
                tokens.insert(String(chars[i]) + String(chars[i + 1]))
            }
        }
        return Array(tokens)
    }
}
