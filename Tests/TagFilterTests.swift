import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("TagFilter")
struct TagFilterTests {
    @Test func emptyFilterMatchesEverything() {
        let filter = TagFilter()
        #expect(!filter.isActive)
        #expect(filter.matches(sessionTagIds: []))
        #expect(filter.matches(sessionTagIds: ["research"]))
    }

    @Test func tagFilterMatchesAnySelectedTag() {
        var filter = TagFilter()
        filter.toggle(tagId: "research")
        filter.toggle(tagId: "code-review")
        #expect(filter.matches(sessionTagIds: ["research", "side-task"]))
        #expect(filter.matches(sessionTagIds: ["code-review"]))
        #expect(!filter.matches(sessionTagIds: ["side-task"]))
        #expect(!filter.matches(sessionTagIds: []))
        filter.toggle(tagId: "research")
        #expect(!filter.matches(sessionTagIds: ["research"]))
    }

    @Test func untaggedMatchesSessionsWithoutTags() {
        var filter = TagFilter()
        filter.toggleUntagged()
        #expect(filter.matches(sessionTagIds: []))
        #expect(!filter.matches(sessionTagIds: ["research"]))
        filter.clear()
        #expect(!filter.isActive)
    }

    @Test func decodesMissingKeysAsEmpty() throws {
        let filter = try JSONDecoder().decode(TagFilter.self, from: Data("{}".utf8))
        #expect(filter == TagFilter())
    }
}

@Suite("TagStore HUD filter")
struct TagStoreHUDFilterTests {
    let fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("tagstore-hud-test-\(UUID().uuidString)/tags.json")

    @Test func hudFilterIsSeparateFromBoardFilter() {
        let store = TagStore(fileURL: fileURL)
        store.toggleHUDFilter(tagId: "research")
        #expect(store.hudFilter.tagIds == ["research"])
        #expect(store.activeFilterTagIds.isEmpty)
        #expect(!store.isFilterActive)
    }

    @Test func hudFilterPersistsAndRemovesDeletedTags() {
        do {
            let store = TagStore(fileURL: fileURL)
            store.addTag(name: "Custom", description: "", colorHex: "#123456")
            store.toggleHUDFilter(tagId: "custom")
            store.toggleHUDFilter(tagId: "research")
            store.toggleHUDUntaggedFilter()
        }
        let reloaded = TagStore(fileURL: fileURL)
        #expect(reloaded.hudFilter.tagIds == ["custom", "research"])
        #expect(reloaded.hudFilter.untagged)
        reloaded.removeTag(id: "custom")
        #expect(reloaded.hudFilter.tagIds == ["research"])
        reloaded.clearHUDFilter()
        #expect(!reloaded.hudFilter.isActive)
    }

    @Test func loadsFileSavedBeforeHUDFilterExisted() throws {
        let legacy = """
        {"tags":[],"assignments":{"s1":[{"tagId":"research","source":"confirmed"}]},
         "activeFilterTagIds":["research"],"filterUntagged":false,
         "inferenceAttempted":[],"inferenceEnabled":true}
        """
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(legacy.utf8).write(to: fileURL)
        let store = TagStore(fileURL: fileURL)
        #expect(store.activeFilterTagIds == ["research"])
        #expect(store.hasTag("research", on: "s1"))
        #expect(!store.hudFilter.isActive)
    }
}
