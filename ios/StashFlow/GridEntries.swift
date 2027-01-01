/// Expose one upcoming item per cell without copying a growing, paginated list.
/// SwiftUI still identifies cards by their server ID across edits and reordering.
struct GridEntries<Item: Identifiable>: RandomAccessCollection {
    struct Entry: Identifiable {
        let index: Int
        let item: Item
        let ahead: Item?
        var id: Item.ID { item.id }
    }

    let items: [Item]
    let lookahead: Int
    var startIndex: Int { items.startIndex }
    var endIndex: Int { items.endIndex }

    subscript(index: Int) -> Entry {
        let next = index + lookahead
        return Entry(index: index, item: items[index], ahead: next < endIndex ? items[next] : nil)
    }
}
