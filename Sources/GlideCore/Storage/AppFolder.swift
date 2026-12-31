import Foundation
import os

/// Where Pip keeps his files.
public enum AppFolder {
    public static let url: URL = {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Pip", isDirectory: true)
    }()
}

/// Whether the user said Claude may be used. Checked where a Claude process starts, so nothing can forget to ask.
public enum Consent {
    /// The gauntlet has its own settings and is started by hand.
    public static let forced = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    public static var given: Bool {
        if let forced = forced.withLock({ $0 }) { return forced }
        guard let data = try? Data(contentsOf: AppFolder.url.appendingPathComponent("config.json")),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return config["allowCloud"] as? Bool ?? false
    }
}
