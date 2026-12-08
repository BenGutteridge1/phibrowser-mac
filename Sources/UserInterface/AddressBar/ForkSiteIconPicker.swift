import AppKit

/// Picks a Tabler line icon for a website from nothing but its URL and page
/// titles, so a site never seen before gets its icon at once, with no network
/// request.
///
/// 1. Brand: the domain names a brand Tabler has an icon for (github.com,
///    mail.google.com, steampowered.com).
/// 2. Topic: words in the domain, subdomain, page titles and paths point to a
///    topic icon (a briefcase for job sites, a bank for banks).
/// 3. Otherwise a globe.
///
/// Picks are cached per host. Titles seen for a host are kept, so a host with
/// no brand can move from the globe to a topic as more of its pages show up.
@MainActor
enum ForkSiteIconPicker {
    /// The icon for a page.
    static func image(for url: URL, title: String?) -> NSImage? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return ForkTablerIcons.image(named: iconName(host: host, path: url.path, title: title))
    }

    /// The icon for a site known only by its host, such as a search engine's
    /// keyword ("youtube.com").
    static func image(forHost host: String) -> NSImage? {
        let host = host.lowercased()
        guard !host.isEmpty else { return nil }
        return ForkTablerIcons.image(named: iconName(host: host, path: nil, title: nil))
    }

    static func iconName(host: String, path: String?, title: String?) -> String {
        if let brand = brandCache[host] { return brand ?? topicIcon(host: host, path: path, title: title) }
        let brand = pickLocalOrBrand(host)
        brandCache[host] = .some(brand)
        return brand ?? topicIcon(host: host, path: path, title: title)
    }

    // MARK: - Caches

    /// Host to its brand or local-server icon; an inner nil means it has none.
    private static var brandCache: [String: String?] = [:]
    private static var evidence: [String: Evidence] = [:]

    /// The distinct pages seen for a host, and what they add up to. A title
    /// shared by several pages counts once per page, as a site's own name
    /// should.
    private struct Evidence {
        var seen: Set<String> = []
        var titles: [String] = []
        var paths: [String] = []
        var pick: String?
    }

    private static let maxPages = 24

    private static func topicIcon(host: String, path: String?, title: String?) -> String {
        var entry = evidence[host] ?? Evidence()
        let key = "\(path ?? "")\n\(title ?? "")"
        if entry.pick == nil || (entry.seen.count < maxPages && !entry.seen.contains(key)) {
            entry.seen.insert(key)
            if let title, !title.isEmpty { entry.titles.append(title) }
            if let path { entry.paths.append(path) }
            entry.pick = topic(host: host, paths: entry.paths, titles: entry.titles) ?? "world"
            evidence[host] = entry
        }
        return entry.pick ?? "world"
    }

    // MARK: - Domains

    /// Multi-part public suffixes that come up often enough to matter.
    private static let suffixes: Set<String> = [
        "co.uk", "ac.uk", "gov.uk", "org.uk", "nhs.uk", "com.au", "co.jp", "co.nz",
        "service.gov.uk", "police.uk", "ltd.uk", "me.uk", "workers.dev",
    ]

    /// The subdomain labels and the registrable name: "mail.google.com" gives
    /// (["mail"], "google").
    private static func split(_ host: String) -> (subs: [String], label: String) {
        var host = Substring(host)
        if host.hasPrefix("www.") { host = host.dropFirst(4) }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for n in [3, 2] where parts.count > n {
            if suffixes.contains(parts.suffix(n).joined(separator: ".")) {
                return (Array(parts.prefix(parts.count - n - 1)), parts[parts.count - n - 1])
            }
        }
        if parts.count >= 2 { return (Array(parts.prefix(parts.count - 2)), parts[parts.count - 2]) }
        return ([], parts.first ?? "")
    }

    // MARK: - Brands

    /// Domains whose name isn't the brand icon's name; nil means "not the
    /// brand the name suggests".
    private static let aliases: [String: String?] = [
        "mail.google": "gmail", "drive.google": "google-drive", "maps.google": "google-maps",
        "photos.google": "google-photos", "play.google": "google-play", "gemini.google": "google-gemini",
        "chromewebstore.google": "chrome", "youtu": "youtube", "redd": "reddit",
        "amazonaws": "aws", "chatgpt": "openai", "outlook.live": "office", "office": "office",
        "teams.microsoft": "teams", "web.whatsapp": "whatsapp", "open.spotify": "spotify",
        "bbc": .none, "theguardian": "guardian", "githubusercontent": "github",
        "kdp.amazon": "amazon", "stackexchange": "stackoverflow", "claude": "claude",
    ]

    /// Brand icon names with hyphens removed ("googledrive"), to their icon.
    private static let compactBrands: [String: String] = {
        var brands: [String: String] = [:]
        for name in ForkTablerIcons.names where name.hasPrefix("brand-") {
            brands[name.dropFirst(6).replacingOccurrences(of: "-", with: "")] = name
        }
        return brands
    }()

    /// Brand names long enough to match the start of a domain name
    /// ("steampowered" starts with "steam"), longest first.
    private static let prefixBrands: [String] =
        compactBrands.keys.filter { $0.count >= 5 }.sorted { $0.count > $1.count }

    private static func pickLocalOrBrand(_ host: String) -> String? {
        if host == "localhost" || host == "127.0.0.1" || host == "[::1]" || host.hasSuffix(".localhost") {
            return "code"
        }
        let (subs, label) = split(host)
        var keys: [String] = []
        if let sub = subs.last { keys.append("\(sub).\(label)") }
        keys.append(label)
        for key in keys {
            if let alias = aliases[key] {
                guard let alias else { return nil }
                let name = "brand-" + alias
                return ForkTablerIcons.has(name) ? name : nil
            }
        }
        var candidates: [String] = []
        if let sub = subs.last { candidates += [label + sub, sub + label] }
        candidates += [label, label.replacingOccurrences(of: "-", with: "")]
        for candidate in candidates {
            if let brand = compactBrands[candidate] { return brand }
        }
        for name in prefixBrands where label.hasPrefix(name) {
            return compactBrands[name]
        }
        return nil
    }

    // MARK: - Topics

    /// Topic icons and the words that point to them.
    private static let topics: [(icon: String, words: Set<String>)] = [
        ("briefcase", "job jobs career careers vacancy vacancies recruit recruitment recruiting hiring apply applicant applications talent workday successfactors cv resume graduate graduates employer employment hr"),
        ("school", "university uni college school academic academia student students edu ac campus"),
        ("building-bank", "bank banking finance financial money payment payments pay card cards 3ds mortgage savings loan"),
        ("news", "news newspaper times press journal magazine headlines"),
        ("shopping-cart", "shop shopping store buy cart groceries grocery retail marketplace deals fashion electronics collectibles sale prices basket"),
        ("train", "train trains rail railway railcard railcards tickets journey bus coach"),
        ("cloud-rain", "weather forecast climate rain"),
        ("home", "property properties rent rental renting estate homes letting lettings flat flats"),
        ("chef-hat", "recipe recipes cooking cook food restaurant restaurants takeaway menu"),
        ("book", "book books reads reading read library kdp publishing publish author authors novel ebook draft2digital books2read papers philosophy"),
        ("code", "dev developer developers code coding api git localhost programming sdk docs"),
        ("messages", "forum forums community discuss discussion chat board"),
        ("mail", "mail email inbox webmail"),
        ("lock", "accounts account login signin sign auth oauth oidc iam sso password passwords vault"),
        ("building-community", "gov government parliament council justice senedd civil civilservice ministry public local"),
        ("plane", "travel flight flights airline airlines holiday trip"),
        ("map", "maps map directions route"),
        ("calendar", "calendar events schedule"),
        ("music", "music songs radio"),
        ("movie", "movies film films cinema tv streaming"),
        ("photo", "photos photo images gallery"),
        ("stethoscope", "nhs health medical doctor hospital clinic"),
        ("puzzle", "extension extensions addon addons webextension"),
        ("umbrella", "insurance insure aviva mutual"),
        ("antenna", "telecom broadband network sim"),
        ("cloud", "cloud hosting storage"),
        ("device-mobile", "apk android apps app-store"),
    ].map { ($0.0, Set($0.1.split(separator: " ").map(String.init))) }

    private static let topicStems: [Set<String>] = topics.map { Set($0.words.map(stem)) }

    /// Topic words long enough to find inside a run-together domain name
    /// ("myworkdayjobs"), longest first.
    private static let labelWords: [String] =
        Set(topics.flatMap(\.words)).filter { $0.count >= 4 }.sorted { $0.count > $1.count }

    private static let suffixHints: [(suffix: String, word: String, weight: Double)] = [
        ("service.gov.uk", "gov", 1), ("ac.uk", "university", 2), ("edu", "university", 2),
        ("gov.uk", "gov", 1), ("gov", "gov", 1), ("nhs.uk", "nhs", 2), ("dev", "dev", 1),
    ]

    private static let stopWords: Set<String> = Set(
        "the a an of and for to in on at by with your you our my www com co uk org net io app apps home page site welcome sign log"
            .split(separator: " ").map(String.init)
    )

    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .map(String.init)
            .filter { !$0.allSatisfy(\.isNumber) }
    }

    private static func stem(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word
    }

    /// The best topic icon, or nil when nothing scores at least 1.5. Words
    /// in the domain weigh most, then subdomains, titles and paths. A word
    /// counts each time it appears, up to three times its weight, so what a
    /// site is mostly about outweighs a one-off mention.
    private static func topic(host: String, paths: [String], titles: [String]) -> String? {
        let (subs, label) = split(host)
        var weighted: [(String, Double)] = []
        if let hint = suffixHints.first(where: { host.hasSuffix("." + $0.suffix) }) {
            weighted.append((hint.word, hint.weight))
        }
        for word in words(label) + [label] { weighted.append((word, 3)) }
        for word in labelWords where word != label && label.contains(word) { weighted.append((word, 2)) }
        for sub in subs { for word in words(sub) { weighted.append((word, 3.5)) } }
        for title in titles { for word in words(title) { weighted.append((word, 1.5)) } }
        for path in paths { for word in words(path).prefix(6) { weighted.append((word, 1)) } }

        var best: (icon: String, score: Double)?
        for (index, topic) in topics.enumerated() {
            let stems = topicStems[index]
            var earned: [String: Double] = [:]
            var score = 0.0
            for (word, weight) in weighted {
                guard !stopWords.contains(word), topic.words.contains(word) || stems.contains(stem(word)) else { continue }
                let key = "\(word)|\(weight)"
                let got = min(3 * weight - earned[key, default: 0], weight)
                guard got > 0 else { continue }
                earned[key, default: 0] += got
                score += got
            }
            if score > (best?.score ?? 0) { best = (topic.icon, score) }
        }
        guard let best, best.score >= 1.5 else { return nil }
        return best.icon
    }
}

/// The bundled Tabler icons (`ForkTablerIconData`), drawn as template images
/// so they take the tint of the view showing them.
@MainActor
enum ForkTablerIcons {
    private static let bodies: [String: Substring] = {
        var bodies: [String: Substring] = [:]
        for line in ForkTablerIconData.source.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            bodies[String(line[..<tab])] = line[line.index(after: tab)...]
        }
        return bodies
    }()

    private static var images: [String: NSImage] = [:]

    static var names: Dictionary<String, Substring>.Keys { bodies.keys }

    static func has(_ name: String) -> Bool { bodies[name] != nil }

    static func image(named name: String) -> NSImage? {
        if let image = images[name] { return image }
        guard let body = bodies[name] else { return nil }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">"#
            + body + "</svg>"
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = name
        images[name] = image
        return image
    }
}
