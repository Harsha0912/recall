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
    ///
    /// Run the result through the redactor before showing it. Escapes such
    /// as `+` and `%3A` can hide a secret from the rules when the address is
    /// saved, and decoding brings it back in plain form.
    public static func query(in url: String) -> String? {
        // A "%" that does not start an escape, as in "100%", stands for itself. Escaping it
        // first keeps URLComponents from re-escaping every other "%" in the address.
        let escaped = url.replacing(/%(?![0-9A-Fa-f]{2})/, with: "%25")
        guard let components = URLComponents(string: escaped) else { return nil }
        guard let site = matchingSite(for: components) else { return nil }
        let items = components.percentEncodedQueryItems ?? []
        guard let raw = items.first(where: { $0.name == site.parameter })?.value else {
            return nil
        }
        // Forms send a space as "+", so turn those back before decoding.
        let spaced = raw.replacingOccurrences(of: "+", with: " ")
        let decoded = spaced.removingPercentEncoding ?? spaced
        let words = decoded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    private static func matchingSite(for components: URLComponents) -> Site? {
        guard let typed = components.host?.lowercased() else { return nil }
        let host = isGoogle(typed) ? "google.com" : typed
        let path = components.path.isEmpty ? "/" : components.path
        return sites.first { site in
            (host == site.host || host.hasSuffix("." + site.host)) && path == site.path
        }
    }

    /// Google runs the same search on every country domain, such as
    /// `google.de`, `google.co.uk` and `google.com.au`.
    private static func isGoogle(_ host: String) -> Bool {
        let labels = host.split(separator: ".")
        guard let index = labels.lastIndex(of: "google") else { return false }
        let ending = labels.count - index - 1
        guard let last = labels.last, last == "com" || last.count == 2 else { return false }
        if ending == 1 { return true }
        return ending == 2 && (labels[index + 1] == "co" || labels[index + 1] == "com")
    }
}
