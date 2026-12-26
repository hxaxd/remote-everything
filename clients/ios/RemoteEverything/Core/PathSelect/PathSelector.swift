import Foundation

enum PathSelector {
    static func choose(_ paths: [Path]) -> Path? {
        let reachable = paths.filter { $0.reachable == true }
        return reachable.min { left, right in
            if left.isPrivate != right.isPrivate { return left.isPrivate }
            let leftLatency = left.latencyMs ?? Int.max
            let rightLatency = right.latencyMs ?? Int.max
            if leftLatency != rightLatency { return leftLatency < rightLatency }
            return false
        }
    }

    final class Cache {
        private var networkKey: String?
        private var choices: [String: Path] = [:]

        func resolve(node: Node, networkKey: String) -> Path? {
            if self.networkKey != networkKey {
                self.networkKey = networkKey
                _ = choices.removeAll()
            }
            let best = PathSelector.choose(node.paths)
            let remembered = choices[node.id].flatMap { cached in
                node.paths.first(where: { $0.origin == cached.origin && $0.reachable == true })
            }
            let chosen: Path?
            switch (best, remembered) {
            case (nil, _):
                chosen = nil
            case (let best?, nil):
                chosen = best
            case (let best?, let remembered?):
                // Keep a stable route between polls, but let a newly reachable LAN route take priority.
                chosen = remembered.isPrivate == best.isPrivate ? remembered : best
            }
            if let chosen { choices[node.id] = chosen } else { _ = choices.removeValue(forKey: node.id) }
            return chosen
        }

        func preferred(node: Node, networkKey: String) -> Path? {
            resolve(node: node, networkKey: networkKey)
        }

        func invalidate(nodeID: String) {
            _ = choices.removeValue(forKey: nodeID)
        }

        func reset() {
            _ = choices.removeAll()
        }
    }
}
