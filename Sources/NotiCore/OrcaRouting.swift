import Foundation

/// Builds `orca` CLI arguments that show the chat a notification came from.
/// Orca has no deep link or CLI command that focuses an arbitrary chat, so this
/// locates the chat first and then uses the command its workspace type supports.
public enum OrcaRouting {
    private struct ShowResponse: Decodable {
        struct Place: Decodable {
            let orcaSessionId: String
            let kind: String
            let worktreeId: String
            let hostId: String
            let workspace: String?
            let title: String?
        }
        struct Result: Decodable { let places: [Place] }
        let ok: Bool
        let result: Result
    }

    public static func locateArguments(sessionID: String) -> [String] {
        ["agent", "show", "orca_session_id:" + sessionID, "--environment", "local", "--json"]
    }

    private static func place(sessionID: String, located: Data) -> ShowResponse.Place? {
        guard let response = try? JSONDecoder().decode(ShowResponse.self, from: located), response.ok else { return nil }
        return response.result.places.first { $0.orcaSessionId == sessionID && $0.kind == "chat" && $0.hostId == "local" }
    }

    /// - Parameter located: output of `locateArguments`.
    /// - Returns: nil when the chat is closed, remote, or in a workspace the CLI cannot open.
    public static func openArguments(sessionID: String, located: Data) -> [String]? {
        guard let place = place(sessionID: sessionID, located: located) else { return nil }
        let command: [String]
        if place.worktreeId.hasPrefix("folder:") {
            // `worktree activate` refuses folder workspaces; a bot's home workspace carries the bot's name.
            guard let bot = place.workspace, !bot.isEmpty, !bot.hasPrefix("-") else { return nil }
            command = ["bot", "chats", "open", sessionID, "--bot", bot, "--focus"]
        } else {
            // Opens the workspace on its last active tab; `tabTitle` then finds the chat among several.
            command = ["worktree", "activate", "--worktree", "id:" + place.worktreeId]
        }
        return command + ["--environment", "local", "--json"]
    }

    /// Title of the tab still to be selected after `openArguments` ran; nil when that command opens the chat itself.
    public static func tabTitle(sessionID: String, located: Data) -> String? {
        guard let place = place(sessionID: sessionID, located: located), !place.worktreeId.hasPrefix("folder:"),
              let title = place.title, !title.isEmpty else { return nil }
        return title
    }

    /// Whether a tab's accessible name belongs to `title`. Orca builds the name as
    /// "[status ]<title> <close label>", and the close label repeats the title in every UI language.
    public static func isTab(named name: String, titled title: String) -> Bool {
        func normalized(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let normTitle = normalized(title)
        guard !normTitle.isEmpty else { return false }
        let around = normalized(name).components(separatedBy: normTitle)
        return around.count == 3 && (around[0].isEmpty || around[0].hasSuffix(" ")) && around[1].hasPrefix(" ")
    }
}
