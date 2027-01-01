import Foundation

struct TagHierarchy: Decodable {
    struct Node: Decodable, Identifiable {
        let id: String
        let name: String
        let sceneCount: Int
        let favorite: Bool
        let parents: [StashNamedEntity]

        enum CodingKeys: String, CodingKey {
            case id, name, favorite, parents
            case sceneCount = "scene_count"
        }
    }

    struct Row: Identifiable {
        // The same tag can appear under several parents, each expanded independently.
        let id: [String]
        let node: Node
        let hasChildren: Bool
        let expanded: Bool
        let matches: Bool
    }

    let roots: [Node]
    private let nodes: [String: Node]
    private let children: [String: [Node]]
    var count: Int { nodes.count }

    private enum CodingKeys: String, CodingKey { case tags }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let tags = try values.decode([Node].self, forKey: .tags)
        let nodes = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var roots: [Node] = []
        var children: [String: [Node]] = [:]
        for tag in tags {
            let parents = Set(tag.parents.map(\.id)).filter { $0 != tag.id && nodes[$0] != nil }
            if parents.isEmpty { roots.append(tag) }
            for parent in parents { children[parent, default: []].append(tag) }
        }

        // A disconnected cycle has no natural root. Give it one entry instead of losing it.
        var reachable = Set<String>()
        func markReachable(_ node: Node) {
            var stack = [node]
            while let current = stack.popLast() {
                if reachable.insert(current.id).inserted {
                    stack.append(contentsOf: children[current.id] ?? [])
                }
            }
        }
        for root in roots { markReachable(root) }
        for node in tags where !reachable.contains(node.id) {
            roots.append(node)
            markReachable(node)
        }
        self.nodes = nodes
        self.roots = roots
        self.children = children
    }

    func rows(search: String, expanded: Set<[String]>) -> [Row] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var matches = Set<String>()
        var included = Set<String>()
        if !query.isEmpty {
            matches = Set(nodes.values.filter { $0.name.localizedStandardContains(query) }.map(\.id))
            var stack = Array(matches)
            while let id = stack.popLast() {
                if included.insert(id).inserted, let node = nodes[id] {
                    stack.append(contentsOf: node.parents.map(\.id))
                }
            }
        }

        var result: [Row] = []
        var stack = roots.reversed().map { (node: $0, path: [$0.id]) }
        while let (node, path) = stack.popLast() {
            guard query.isEmpty || included.contains(node.id) else { continue }
            let next = (children[node.id] ?? []).filter {
                !path.contains($0.id) && (query.isEmpty || included.contains($0.id))
            }
            let open = !next.isEmpty && (!query.isEmpty || expanded.contains(path))
            result.append(Row(id: path, node: node, hasChildren: !next.isEmpty, expanded: open,
                              matches: query.isEmpty || matches.contains(node.id)))
            if open {
                for child in next.reversed() { stack.append((child, path + [child.id])) }
            }
        }
        return result
    }
}
