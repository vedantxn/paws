import Foundation

enum Scenario: String, CaseIterable {
    case install, saturn, missions, cats, scroll, pause

    // Each column is one pass. A second line denotes a separate utterance.
    func commands(_ pass: Int) -> [String] {
        switch self {
        case .install:
            return [[
                "Find the GitHub repository for llama dot C P P and show me the Mac install instructions.",
                "Find llama dot C P P on GitHub and show me the Mac installation instructions.",
                "Find the GitHub repo for llama dot C P P, go to the read me, actually show me the Mac install instructions.",
                "Look for llama dot C P P on GitHub, then show me how to install on Mac.",
                "Find the GitHub repository for llama dot C P P, and show me the Mac install guide."
            ][pass]]
        case .saturn:
            return [[
                "Find the Wikipedia article on the rings of Saturn.",
                "Find the rings of Saturn on Wikipedia.",
                "Look for the Wikipedia page about Saturn's rings.",
                "Find Saturn's rings on Wikipedia.",
                "Find the Wikipedia article about the rings of Saturn."
            ][pass]]
        case .missions:
            return [[
                "Find the official NASA website and open Missions.",
                "Find the NASA website and go to Missions.",
                "Find NASA's official website then open Missions.",
                "Look for the NASA website and click Missions.",
                "Find the official NASA site and go to Missions."
            ][pass]]
        case .cats:
            return [[
                "Search for cats and open the first result and go back.",
                "Search for cats then click the first result then go back.",
                "Look up cats and open the first link and go back.",
                "Search for cats and select the first result then go back.",
                "Open Chrome and search for cats then open the first result and go back."
            ][pass]]
        case .scroll:
            return [
                ["Scroll down.", "Scroll up."],
                ["Please scroll down.", "Please scroll up."],
                ["Scroll down the page.", "Scroll up the page."],
                ["Can you scroll down?", "Can you scroll up?"],
                ["Scroll down a little.", "Scroll back up."]
            ][pass]
        case .pause:
            return [
                ["Search for whales, wait.", "Continue."],
                ["Look up whales, hold on.", "Resume."],
                ["Search for whales, pause.", "Continue."],
                ["Please search for whales, wait.", "Keep going."],
                ["Search for whales, hold on.", "Continue."]
            ][pass]
        }
    }
    func matches(_ g: Goal, utterance: Int) -> Bool {
        let q = g.query ?? ""
        switch self {
        case .install:
            guard case .reveal(let target) = g.steps.last else { return false }
            return q.contains("llama.cpp") && q.contains("github") && target.contains("mac") && target.contains("install")
        case .saturn: return q.contains("saturn") && q.contains("ring") && q.contains("wikipedia") && g.steps.last == .follow(q)
        case .missions: return q.contains("nasa") && g.steps.last == .follow("missions")
        case .cats: return g.steps == [.search("cats"), .result(1), .back]
        case .scroll: return g.steps == [.scroll(utterance == 0 ? -1 : 1)]
        case .pause: return utterance == 0 ? (q == "whales" && g.pause) : g.resume
        }
    }
}
