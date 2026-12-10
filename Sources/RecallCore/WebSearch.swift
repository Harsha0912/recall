import Foundation

/// Reads the words someone typed into a web search back out of the page
/// address.
///
/// Recall saves the address of every browser page, so each search on Google,
/// YouTube or GitHub is already stored. This lets a digest or an assistant
/// list what someone looked up without guessing keywords.
public enum WebSearch {
    /// A search results page: its host, its path and the query parameter
    /// that holds the typed words. A host also covers its subdomains.
    struct Site: Sendable {
        let host: String
        let path: String
        let parameter: String
    }

    static let sites = [
        Site(host: "google.com", path: "/search", parameter: "q"),
        Site(host: "bing.com", path: "/search", parameter: "q"),
        Site(host: "duckduckgo.com", path: "/", parameter: "q"),
        Site(host: "search.brave.com", path: "/search", parameter: "q"),
        Site(host: "kagi.com", path: "/search", parameter: "q"),
        Site(host: "ecosia.org", path: "/search", parameter: "q"),
        Site(host: "search.yahoo.com", path: "/search", parameter: "p"),
        Site(host: "perplexity.ai", path: "/search", parameter: "q"),
        Site(host: "youtube.com", path: "/results", parameter: "search_query"),
        Site(host: "github.com", path: "/search", parameter: "q"),
        Site(host: "stackoverflow.com", path: "/search", parameter: "q"),
        Site(host: "wikipedia.org", path: "/w/index.php", parameter: "search"),
    ]

    /// The typed words, with runs of spaces collapsed, or nil when `url` is
    /// not a search results page or the search box was empty.
    public static func query(in url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        guard let site = matchingSite(for: components) else { return nil }
        let items = components.percentEncodedQueryItems ?? []
        guard let raw = items.first(where: { $0.name == site.parameter })?.value else {
            return nil
        }
        // Forms send a space as "+", so turn those back before decoding.
        let spaced = raw.replacingOccurrences(of: "+", with: " ")
        guard let decoded = spaced.removingPercentEncoding else { return nil }
        let words = decoded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    private static func matchingSite(for components: URLComponents) -> Site? {
        guard let host = components.host?.lowercased() else { return nil }
        let path = components.path.isEmpty ? "/" : components.path
        return sites.first { site in
            (host == site.host || host.hasSuffix("." + site.host)) && path == site.path
        }
    }
}
