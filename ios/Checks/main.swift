import Foundation
import CoreGraphics

// Synthetic Stash Web editor values and the SceneFilterType JSON sent over the wire.
// A nil expectation requires sceneInput() itself to reject the decoded condition.
let cases: [(name: String, input: String, expected: String?)] = [
    ("no object filter", "null", "{}"),
    ("empty object filter", "{}", "{}"),
    ("nested operators", """
        {"AND":{"rating100":{"modifier":"GREATER_THAN","value":{"value":79}},
                "OR":{"NOT":{"organized":{"value":"true"}}}}}
        """, """
        {"AND":{"rating100":{"modifier":"GREATER_THAN","value":79},"OR":{"NOT":{"organized":true}}}}
        """),
    ("invalid nested filter", #"{"NOT":[{"organized":true}]}"#, nil),
    ("ranges and rating", """
        {
          "duration": {"modifier":"BETWEEN","value":{"value":15,"value2":90}},
          "rating100": {"modifier":"GREATER_THAN","value":{"value":79}},
          "date": {"modifier":"BETWEEN","value":{"value":"2021-09-01","value2":"2022-01-02"}}
        }
        """, """
        {
          "duration": {"modifier":"BETWEEN","value":15,"value2":90},
          "rating100": {"modifier":"GREATER_THAN","value":79},
          "date": {"modifier":"BETWEEN","value":"2021-09-01","value2":"2022-01-02"}
        }
        """),
    ("timestamp endpoints", """
        {"created_at":{"modifier":"BETWEEN","value":{"value":"2021-09-01 10:15:30","value2":"2022-01-02 18:45:00"}}}
        """, """
        {"created_at":{"modifier":"BETWEEN","value":"2021-09-01T10:15:30","value2":"2022-01-02T18:45:00"}}
        """),
    ("related IDs and exclusions", """
        {
          "tags": {"modifier":"INCLUDES_ALL","value":{
            "items":[{"id":"201","label":"Example"},{"id":202}],
            "excluded":[{"id":"203","label":"Exclude"}],"depth":-1
          }},
          "performers": {"modifier":"INCLUDES","value":["206",207],"excludes":["208"]}
        }
        """, """
        {
          "tags": {"modifier":"INCLUDES_ALL","value":["201","202"],"excludes":["203"],"depth":-1},
          "performers": {"modifier":"INCLUDES","value":["206","207"],"excludes":["208"]}
        }
        """),
    ("exclude and exact hierarchy", """
        {
          "groups": {"modifier":"EXCLUDES","value":{"items":[{"id":"3"}],"excluded":["2"],"depth":1}},
          "studios": {"modifier":"EQUALS","value":{"items":[{"id":"4"}],"depth":-1}}
        }
        """, """
        {
          "groups": {"modifier":"INCLUDES","value":[],"excludes":["2","3"],"depth":1},
          "studios": {"modifier":"EQUALS","value":["4"],"excludes":[],"depth":0}
        }
        """),
    ("booleans and string flags", """
        {
          "organized":{"value":"false"},"performer_favorite":{"value":true},"interactive":{"value":false},
          "has_markers":{"value":"true"},"is_missing":{"value":"studio"}
        }
        """, """
        {"organized":false,"performer_favorite":true,"interactive":false,"has_markers":"true","is_missing":"studio"}
        """),
    ("resolution, orientation and captions", """
        {
          "orientation":{"value":["landscape","portrait"]},
          "resolution":{"modifier":"EQUALS","value":"4K"},
          "captions":{"modifier":"EQUALS","value":"English"}
        }
        """, """
        {
          "orientation":{"value":["LANDSCAPE","PORTRAIT"]},
          "resolution":{"modifier":"EQUALS","value":"FOUR_K"},
          "captions":{"modifier":"EQUALS","value":"en"}
        }
        """),
    ("custom field array", """
        {"custom_fields":[{"field":"sample","modifier":"EQUALS","value":["demo"]}]}
        """, """
        {"custom_fields":[{"field":"sample","modifier":"EQUALS","value":["demo"]}]}
        """),
    ("invalid boolean", #"{"organized":{"value":"maybe"}}"#, nil),
    ("invalid relation list", #"{"performers":{"modifier":"INCLUDES","value":"123"}}"#, nil),
    ("missing excluded ID", #"{"tags":{"modifier":"INCLUDES","value":{"excluded":[{"label":"Missing"}]}}}"#, nil)
]

for test in cases {
    let json = #"{"id":"1","name":"Sample","object_filter":\#(test.input)}"#
    let filter = try JSONDecoder().decode(StashSavedFilter.self, from: Data(json.utf8))
    do {
        let criteria = try filter.sceneInput()
        guard let expected = test.expected else {
            print("FAIL \(test.name): malformed input was accepted")
            exit(1)
        }
        let reference = try JSONSerialization.jsonObject(with: Data(expected.utf8))
        let want = try JSONSerialization.data(withJSONObject: reference, options: [.sortedKeys])
        let got = try JSONSerialization.data(withJSONObject: criteria, options: [.sortedKeys])
        guard got == want else {
            print("FAIL \(test.name)\nexpected \(String(decoding: want, as: UTF8.self))\nreceived \(String(decoding: got, as: UTF8.self))")
            exit(1)
        }
    } catch StashAPIError.graphQLError(let message) {
        if test.expected != nil {
            print("FAIL \(test.name): \(message)")
            exit(1)
        }
    }
}
print("Passed \(cases.count) saved scene filter checks.")

let sample = #"{"count":1,"scene_markers":[{"id":"21","title":"","seconds":12.5,"end_seconds":38,"primary_tag":{"id":"1","name":"Primary"},"tags":[{"id":"1","name":"Primary"},{"id":"2","name":"Second"}],"scene":{"id":"9","files":[{"duration":30}],"paths":{}}}]}"#
let page = try JSONDecoder().decode(MarkerPage.self, from: Data(sample.utf8))
precondition(page.count == 1 && page.markers.count == 1)
let clip = page.markers[0]
let collection = """
    {"id":"3","subGroups":[],"scenes":[
        {"id":"1","files":[],"paths":{},"groups":[{"group":{"id":"3","name":"Group"},"sceneIndex":2}]},
        {"id":"2","files":[],"paths":{},"groups":[{"group":{"id":"3","name":"Group"},"sceneIndex":1}]},
        {"id":"3","files":[],"paths":{},"groups":[]}
    ]}
    """
let group = try JSONDecoder().decode(GroupContents.self, from: Data(collection.utf8))
precondition(group.scenes.map(\.id) == ["2", "1", "3"])
precondition(clip.id == "21" && clip.scene.id == "9")
precondition(clip.tags.map(\.id) == ["1", "2"])
precondition(clip.marker.displayTitle == "Primary")
precondition(clip.startSeconds == 12.5 && clip.previewEnd == 30)

let list = WatchlistQuery(ids: ["2", "99999", "1"])
let rows = #"{"item2":{"id":"1","files":[],"paths":{}},"item1":null,"item0":{"id":"2","files":[],"paths":{}}}"#
let response = try JSONDecoder().decode([String: StashScene?].self, from: Data(rows.utf8))
let queue = try list.scenes(in: response)
precondition(queue.map(\.id) == ["2", "1"])
precondition(list.variables["id1"] as? String == "99999" && !list.document.contains("99999"))
precondition((try? list.scenes(in: [:])) == nil)
precondition(PlaybackProgress.position(time: 6.3, duration: 12, ended: false) == 6.3)
precondition(PlaybackProgress.position(time: 0, duration: 4, ended: true) == 0)
precondition(PlaybackProgress.position(time: 11.9, duration: 12, ended: false) == 0)
precondition(PlaybackProgress.position(time: 1, duration: 12, ended: false) == nil)
print("Passed group ordering, marker, watchlist and playback checks.")

var original = SceneMetadata(clip.scene)
original.date = "2025-02-23"
original.studioID = "1"
original.performerIDs = ["2", "1"]
var draft = original
draft.performerIDs.reverse()
precondition(draft.changes(from: original).isEmpty)
draft.title = "Example"
precondition(draft.changes(from: original) as? [String: String] == ["title": "Example"])
draft.date = ""
draft.studioID = nil
draft.performerIDs = []
let changes = draft.changes(from: original)
precondition(changes["date"] is NSNull && changes["studio_id"] is NSNull)
precondition(changes["performer_ids"] as? [String] == [])
let performer = StashPerformer(id: "1", name: "Demo", imagePath: nil, favorite: false, rating100: 80,
                               sceneCount: 1, country: "AU", birthdate: "1989-02-03", details: "Example")
let clears = performer.changes(name: "Demo", country: "", birthdate: "", details: "", rating100: 0)
precondition(clears.count == 4 && clears.values.allSatisfy { $0 is NSNull })
let tag = StashTag(id: "1", name: "Sample", description: nil, aliases: ["Alias"], imagePath: nil,
                   favorite: true, sceneCount: 1)
precondition(tag.changes(name: "Sample", aliases: "Alias\nalias\n", details: "", favorite: true).isEmpty)
precondition(validStashDate("2000-02-29") && !validStashDate("1900-02-29"))
print("Passed partial metadata and date checks.")

func spriteStamp(_ i: Int) -> String {
    let ms = i * 1000 / 12
    return String(format: "00:00:%02d.%03d", ms / 1000, ms % 1000)
}
precondition(spriteStamp(1) == "00:00:00.083", spriteStamp(1))
let firstCue = "WEBVTT\n\n00:00:00.000 --> 00:00:00.083\nsample_sprite.jpg#xywh=0,0,160,90\n"
precondition(SpriteTimeline(vtt: firstCue).cues.count == 1, "Cannot parse the Stash 0.32 single-frame fixture")
let spriteRows = (0..<81).map { i in
    "\(spriteStamp(i)) --> \(spriteStamp(i + 1)) align:start\r\nsample.jpg#xywh=\(i % 9 * 160),\(i / 9 * 90),160,90"
}
let timeline = SpriteTimeline(vtt: "WEBVTT\r\n\r\n" + spriteRows.joined(separator: "\r\n\r\n"))
precondition(timeline.cues.count == 81, "Read \(timeline.cues.count) of 81 CRLF frames. First row \(spriteRows[0])")
for (i, cue) in timeline.cues.enumerated() {
    precondition(timeline.index(at: cue.start) == i)
    precondition(timeline.index(at: (cue.start + cue.end) / 2) == i)
}
precondition(timeline.index(at: 3.375) == 40)
precondition(timeline.cues[40].rect == CGRect(x: 640, y: 360, width: 160, height: 90))
precondition(timeline.index(at: 12) == 80 && timeline.index(at: .nan) == nil)
precondition(timeline.sampleTimes(duration: 12) == [0, 0.916, 1.833, 2.833, 3.75, 4.75, 5.666, 6.666])
let invalid = SpriteTimeline(vtt: "00:02.000 --> 00:01.000\nx#xywh=0,0,4,5\n\n00:02.000 --> 00:03.000\nx#xywh=0,0,0,5")
precondition(invalid.cues.isEmpty && invalid.index(at: 1) == nil)
print("Passed sprite checks at 81 frame boundaries and midpoints.")
