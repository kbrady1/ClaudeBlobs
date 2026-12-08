import Foundation

/// A multi-select tag filter. An empty filter, with `untagged` false, matches
/// every session.
struct TagFilter: Codable, Equatable {
    var tagIds: Set<String> = []
    /// When true, the filter also matches sessions that have no tags.
    var untagged: Bool = false

    var isActive: Bool { !tagIds.isEmpty || untagged }

    /// `sessionTagIds` holds the tag ids assigned to one session.
    func matches(sessionTagIds: Set<String>) -> Bool {
        guard isActive else { return true }
        if sessionTagIds.isEmpty { return untagged }
        return !sessionTagIds.isDisjoint(with: tagIds)
    }

    mutating func toggle(tagId: String) {
        if tagIds.contains(tagId) {
            tagIds.remove(tagId)
        } else {
            tagIds.insert(tagId)
        }
    }

    mutating func toggleUntagged() {
        untagged.toggle()
    }

    mutating func clear() {
        tagIds = []
        untagged = false
    }

    private enum CodingKeys: String, CodingKey { case tagIds, untagged }

    init(tagIds: Set<String> = [], untagged: Bool = false) {
        self.tagIds = tagIds
        self.untagged = untagged
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagIds = Set(try container.decodeIfPresent([String].self, forKey: .tagIds) ?? [])
        untagged = try container.decodeIfPresent(Bool.self, forKey: .untagged) ?? false
    }

    /// Encodes `tagIds` sorted so the saved file stays stable between writes.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tagIds.sorted(), forKey: .tagIds)
        try container.encode(untagged, forKey: .untagged)
    }
}
