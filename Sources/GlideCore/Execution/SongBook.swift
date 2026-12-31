import Foundation

/// The public list of Wikidata knows the Spotify number of nearly every artist, and of many albums and songs.
/// It answers in about half a second, also when Spotify is covered by other windows and does not show its page.
public enum SongBook {
    private static let property = ["artist": "P1902", "album": "P2205", "song": "P2207"]

    public static func find(kind: String, query: String) async -> (id: String, title: String)? {
        guard Consent.given, let property = property[kind] else { return nil }  // the name of the song goes to Wikidata
        guard let hits = await ask(["action": "query", "list": "search", "srsearch": "\(query) haswbstatement:\(property)", "srlimit": "6", "srprop": ""]),
              let list = (hits["query"] as? [String: Any])?["search"] as? [[String: Any]] else { return nil }
        let ids = list.compactMap { $0["title"] as? String }
        guard !ids.isEmpty, let named = await ask(["action": "wbgetentities", "ids": ids.joined(separator: "|"), "props": "labels", "languages": "en|mul"]),
              let entities = named["entities"] as? [String: [String: Any]] else { return nil }
        let titles = ids.compactMap { id -> (id: String, title: String)? in
            let labels = entities[id]?["labels"] as? [String: [String: Any]]
            return ((labels?["en"] ?? labels?["mul"])?["value"] as? String).map { (id, $0) }
        }
        guard let hit = SpotifyPlayer.best(titles, for: query),
              let claims = await ask(["action": "wbgetclaims", "entity": hit.id, "property": property]),
              let first = ((claims["claims"] as? [String: Any])?[property] as? [[String: Any]])?.first,
              let value = ((first["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String,
              value.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else { return nil }
        return (value, hit.title)
    }

    private static func ask(_ question: [String: String]) async -> [String: Any]? {
        var address = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        address.queryItems = (question.merging(["format": "json"]) { a, _ in a }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = address.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("music-lookup/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, answer) = try? await URLSession.shared.data(for: request), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
