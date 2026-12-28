import Foundation

package enum ReviewAgent: String, Codable, Sendable, CaseIterable {
    case deepSeek, codex, claude, antigravity, external

    package var title: String {
        switch self {
        case .deepSeek: "DeepSeek"
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .antigravity: "Antigravity"
        case .external: "External Agent"
        }
    }

    package var efforts: [String] {
        switch self {
        case .deepSeek: ["off", "low", "high", "max"]
        case .codex: ["low", "medium", "high", "xhigh"]
        case .claude: ["low", "medium", "high", "xhigh", "max"]
        case .external, .antigravity: []
        }
    }

    package var canRun: Bool { self != .external && self != .antigravity }
}

package struct AgentProfile: Codable, Hashable, Sendable {
    package var agent: ReviewAgent
    package var model: String
    package var effort: String
    package var instructions: String

    package init(agent: ReviewAgent = .deepSeek, model: String = "", effort: String = "", instructions: String = "") {
        self.agent = agent
        self.model = model
        self.effort = effort
        self.instructions = instructions
    }
}

package struct ReviewLink: Codable, Hashable, Sendable {
    package let path: String
    package let side: Side
    package let line: Int
    package let quote: String
}

extension AgentProfile {
    package static func saved(in store: UserDefaults, agent selected: ReviewAgent? = nil) -> AgentProfile {
        let agent = selected ?? store.string(forKey: "review.agent").flatMap(ReviewAgent.init) ?? .deepSeek
        guard agent.canRun else { return .init() }
        guard let data = store.data(forKey: "review.profile." + agent.rawValue),
            let profile = try? JSONDecoder().decode(AgentProfile.self, from: data),
            profile.agent == agent
        else { return .init(agent: agent) }
        return profile
    }

    package func save(in store: UserDefaults) {
        guard agent.canRun, let value = try? JSONEncoder().encode(self) else { return }
        store.set(value, forKey: "review.profile." + agent.rawValue)
        store.set(agent.rawValue, forKey: "review.agent")
    }

    package func validate() throws {
        guard agent.canRun else { throw ReaderError("Connect this agent through the Better Git MCP server.") }
        guard effort.isEmpty || agent.efforts.contains(effort) else {
            throw ReaderError("Choose a supported reasoning effort for \(agent.title).")
        }
        guard
            model.isEmpty || (model.utf8.count <= 128 && model.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._:\/-]*/) != nil),
            agent != .deepSeek || ["", "deepseek-flash", "deepseek-v4-pro"].contains(model)
        else { throw ReaderError("Enter a supported model name for \(agent.title).") }
        guard instructions.count <= 4000, instructions.utf8.count <= 16000, !instructions.contains("\0"),
            !InsightAnalysis.sensitive(instructions), !InsightAnalysis.sensitive(model)
        else { throw ReaderError("Use up to 4,000 characters of instructions without credentials.") }
    }
}
