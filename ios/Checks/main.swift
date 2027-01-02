import Foundation
import CoreGraphics
import LocalAuthentication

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
precondition(PlaybackProgress.start(time: 75, duration: 0) == 75)
precondition(PlaybackProgress.start(time: 75, duration: 20) == 18)
precondition(PlaybackProgress.start(time: -1, duration: 0) == 0)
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

var gate = PrivacyState(enabled: true)
precondition(gate.covered && !gate.mediaAllowed && !gate.shouldPrompt)
gate.setDataAvailable(true)
gate.activate()
precondition(gate.shouldPrompt && !gate.mediaAllowed)
let old = gate.begin(.unlock)!
precondition(gate.begin(.unlock) == nil)
gate.background()
gate.activate()
let live = gate.begin(.unlock)!
gate.finish(old, success: true)
precondition(gate.pending == live && gate.covered)
gate.deactivate()
gate.finish(live, success: true)
precondition(gate.covered && !gate.mediaAllowed)
gate.activate()
precondition(gate.opened && gate.mediaAllowed)
gate.lockNow()
precondition(gate.opened && !gate.shouldPrompt && !gate.mediaAllowed)
let retry = gate.begin(.unlock)!
gate.finish(retry, success: false)
precondition(gate.locked && !gate.shouldPrompt && !gate.checking)
let authorized = gate.begin(.unlock)!
gate.finish(authorized, success: true)
let disabling = gate.begin(.setEnabled(false))!
gate.setDataAvailable(false)
gate.finish(disabling, success: true)
precondition(gate.enabled && gate.covered && !gate.mediaAllowed)
gate.setDataAvailable(true)
precondition(gate.shouldPrompt)
var other = PrivacyState(enabled: false)
other.setDataAvailable(true)
other.activate()
precondition(other.mediaAllowed)
other.preferenceChanged(true)
precondition(other.covered && !other.shouldPrompt)
precondition(PrivacyState.errorMessage(for: LAError(.userCancel), action: .unlock) == nil)
precondition(PrivacyState.errorMessage(for: LAError(.systemCancel), action: .setEnabled(true)) == nil)
precondition(PrivacyState.errorMessage(for: LAError(.appCancel), action: .unlock) == nil)
precondition(PrivacyState.errorMessage(for: LAError(.passcodeNotSet), action: .unlock) == "请先在系统设置中启用设备密码。")
precondition(PrivacyState.errorMessage(for: LAError(.biometryLockout), action: .unlock) == "生物识别已锁定，请使用设备密码验证。")
precondition(PrivacyState.errorMessage(for: LAError(.authenticationFailed), action: .unlock) == "身份验证失败，请重试。")
precondition(PrivacyState.errorMessage(for: LAError(.authenticationFailed), action: .setEnabled(false)) == "身份验证失败，设置保持不变。")
precondition(PrivacyState.errorMessage(for: nil, action: .unlock) == "验证未通过，请重试。")
precondition(PrivacyState.errorMessage(for: nil, action: .setEnabled(true)) == "验证未通过，设置保持不变。")
print("Passed privacy checks for cold start, interrupted authentication, lock, retry, error mapping and multiple windows.")

var access = PlaybackAccess(foreground: false, allowed: true)
precondition(!access.canPlay)
access.pictureInPicture = true
precondition(access.canPlay)
access.protectedPlayer = true
precondition(!access.canPlay)
access.protectedPlayer = false
access.original = false
precondition(!access.canPlay)
precondition(!PlaybackAccess(foreground: true, allowed: false).canPlay)
precondition(PlaybackAccess(foreground: true, allowed: true).canPlay)
var intent = PlaybackIntent()
intent.update(allowed: false)
intent.play()
precondition(!intent.wantsPlayback)
intent.update(allowed: true)
precondition(!intent.wantsPlayback)
intent.play()
precondition(intent.wantsPlayback)
intent.pause()
intent.update(allowed: true)
precondition(!intent.wantsPlayback)
print("Passed playback checks for delayed callbacks, foreground return, PiP and manual pause.")

// Preferences saved before NV Balanced used the original engine's name in the multiplier key.
for (savedMode, expectedMultiplier) in [("original", 1), ("rife2x", 2), ("rife4x", 4)] {
    guard let interpolation = PlaybackMode(rawValue: savedMode) else { fatalError("Lost playback preference") }
    for enhancement in EnhanceMode.allCases {
        let effects = PlaybackEffects(interpolation: interpolation, enhancement: enhancement)
        precondition(effects.usesGateway == (interpolation != .original || enhancement != .off))
        precondition(effects.interpolation.multiplier == expectedMultiplier)
        precondition(effects.interpolation.interpEngine == (expectedMultiplier == 1 ? nil : "nvfg_med"))
        precondition(effects.requestedInterpEngine == (expectedMultiplier == 1 ? nil : "nvfg_med"))
    }
}
for quality in FrameGenQuality.allCases {
    let fx = PlaybackEffects(interpolation: .x2, enhancement: .off, frameGenQuality: quality)
    precondition(fx.requestedInterpEngine == quality.rawValue)
}
let nvHealth = try JSONDecoder().decode(GatewayHealthResponse.self, from: Data(
    #"{"ok":true,"cuda_available":true,"nvfg_available":true,"nvvfx_available":false}"#.utf8
))
precondition(nvHealth.nvfgAvailable == true && nvHealth.nvvfxAvailable == false)

let verticalDrag = CGSize(width: 3, height: -40)
precondition(PlayerGestureMath.dragMode(startX: 20, translation: verticalDrag, width: 320, zoom: 1) == .brightness)
precondition(PlayerGestureMath.dragMode(startX: 20, translation: verticalDrag, width: 320, zoom: 1, inline: true) == .undecided)
precondition(PlayerGestureMath.dragMode(startX: 220, translation: verticalDrag, width: 320, zoom: 1, inline: true) == .undecided)
for dx in [-CGFloat(40), CGFloat(40)] {
    precondition(PlayerGestureMath.dragMode(startX: 20, translation: CGSize(width: dx, height: 10),
                                            width: 320, zoom: 1, inline: true) == .horizontalSeek)
}
precondition(PlayerGestureMath.dragMode(startX: 220, translation: verticalDrag, width: 320, zoom: 1) == .volume)
precondition(PlayerGestureMath.dragMode(startX: 20, translation: verticalDrag, width: 320, zoom: 2) == .pan)
precondition(PlayerGestureMath.dragMode(startX: 20, translation: CGSize(width: 20, height: 20), width: 320, zoom: 1) == .undecided)
precondition(PlayerGestureMath.seek(start: 3, translation: 250, width: 1000, duration: 12) == 6)
precondition(PlayerGestureMath.seek(start: 100, translation: 1000, width: 1000, duration: 3600) == 340)
precondition(PlayerGestureMath.scrub(x: 250, width: 1000, duration: 120) == 30)
let pan = PlayerGestureMath.boundedPan(CGSize(width: 999, height: 999), zoom: 2,
                                      viewport: CGSize(width: 400, height: 400),
                                      video: CGSize(width: 1600, height: 800), fit: true, quarterTurn: false)
precondition(pan == CGSize(width: 200, height: 0))
let rotatedPan = PlayerGestureMath.boundedPan(CGSize(width: 999, height: 999), zoom: 2,
                                             viewport: CGSize(width: 400, height: 800),
                                             video: CGSize(width: 1600, height: 800), fit: true, quarterTurn: true)
precondition(rotatedPan == CGSize(width: 200, height: 400))
print("Passed gesture direction, seek sensitivity, scrub and zoom boundary checks.")

let (a,b,c,d) = (UUID(), UUID(), UUID(), UUID())
let plan = OfflineRecoveryPlan(records: [a,b,c], complete: [a], tasks: [a,b,d])
precondition(plan.saved == [a] && plan.attached == [b] && plan.interrupted == [c])
precondition(plan.orphaned == Set([a,d]))
precondition(OfflineTransferPolicy.accepts(status: 200, mime: "video/mp4"))
precondition(!OfflineTransferPolicy.accepts(status: 200, mime: "text/html"))
precondition(!OfflineTransferPolicy.accepts(status: 200, mime: "application/x-mpegURL"))
precondition(!OfflineTransferPolicy.accepts(status: 403, mime: "video/mp4"))
precondition(OfflineTransferPolicy.accepts(status: 206, mime: "video/mp4", contentRange: "bytes 5-9/10", fileSize: 10))
precondition(!OfflineTransferPolicy.accepts(status: 206, mime: "video/mp4", contentRange: "bytes 5-9/10", fileSize: 5))
precondition(!OfflineTransferPolicy.complete(bytes: 5, expected: 6))
precondition(OfflineTransferPolicy.complete(bytes: 5, expected: nil))
precondition(!OfflineTransferPolicy.hasCapacity(free: 100, requested: 60, remaining: [41]))
precondition(OfflineTransferPolicy.hasCapacity(free: 100, requested: 60, remaining: [40]))
precondition(OfflineTransferPolicy.canStartEmpty(hasTasks: false, files: []))
precondition(!OfflineTransferPolicy.canStartEmpty(hasTasks: true, files: []))
do {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let output = folder.appendingPathComponent(a.uuidString + ".mp4")
    let incoming = folder.appendingPathComponent(a.uuidString + ".stashflow-incoming")
    precondition(!OfflineTransferPolicy.canStartEmpty(hasTasks: false, files: [incoming]))
    try Data([1]).write(to: output)
    try Data([2,3]).write(to: incoming)
    let recovered = try OfflineTransferPolicy.recoverFile(at: output, incoming: incoming) { try Data(contentsOf: $0).count == 2 }
    let contents = try Data(contentsOf: output)
    precondition(recovered && contents == Data([2,3]) && !FileManager.default.fileExists(atPath: incoming.path))
    try Data([4,5]).write(to: incoming)
    let kept = try OfflineTransferPolicy.recoverFile(at: output, incoming: incoming) { try Data(contentsOf: $0).count == 2 }
    let original = try Data(contentsOf: output)
    precondition(kept && original == contents && !FileManager.default.fileExists(atPath: incoming.path))

    let nestedDir = folder.appendingPathComponent("MissingDownloadsDir", isDirectory: true)
    let staged = nestedDir.appendingPathComponent(b.uuidString + ".stashflow-incoming")
    let temp1 = folder.appendingPathComponent("temp1.bin")
    let temp2 = folder.appendingPathComponent("temp2.bin")
    try Data([10, 20, 30]).write(to: temp1)
    try OfflineTransferPolicy.stageFile(from: temp1, to: staged)
    precondition(FileManager.default.fileExists(atPath: staged.path))
    precondition(!FileManager.default.fileExists(atPath: temp1.path))
    let stagedContents = try Data(contentsOf: staged)
    precondition(stagedContents == Data([10, 20, 30]))

    try Data([40, 50, 60, 70]).write(to: temp2)
    try OfflineTransferPolicy.stageFile(from: temp2, to: staged)
    precondition(!FileManager.default.fileExists(atPath: temp2.path))
    let replacementContents = try Data(contentsOf: staged)
    precondition(replacementContents == Data([40, 50, 60, 70]))
}
print("Passed download staging, recovery with real files, truncated response, partial content and storage reservation checks.")

let times = LibraryActivity.events([
    .init(id: "1", play_history: ["2025-10-01T02:00:00Z", "invalid"], o_history: nil),
    .init(id: "2", play_history: ["2025-10-01T09:00:00+08:00"], o_history: ["2025-10-01T02:00:00.900Z"])
])
precondition(times.map(\.sceneID) == ["2", "1", "2"] && times.first?.counter == true)
print("Passed activity timeline time zone and timestamp checks.")

let tagTree = """
    {"tags":[
        {"id":"1","name":"A","scene_count":1,"favorite":false,"parents":[]},
        {"id":"2","name":"B","scene_count":1,"favorite":false,"parents":[]},
        {"id":"3","name":"Shared","scene_count":1,"favorite":false,"parents":[{"id":"1","name":"A"},{"id":"2","name":"B"}]},
        {"id":"4","name":"Cycle","scene_count":0,"favorite":false,"parents":[{"id":"5","name":"Loop"}]},
        {"id":"5","name":"Loop","scene_count":0,"favorite":false,"parents":[{"id":"4","name":"Cycle"}]}
    ]}
    """
let hierarchy = try JSONDecoder().decode(TagHierarchy.self, from: Data(tagTree.utf8))
let branches = hierarchy.rows(search: "shared", expanded: [])
precondition(branches.map(\.id) == [["1"], ["1","3"], ["2"], ["2","3"]])
precondition(hierarchy.rows(search: "loop", expanded: []).map(\.id) == [["4"], ["4","5"]])
print("Passed tag hierarchy checks for multiple parents and cycles.")

precondition(StashAPI.endpointURL(baseURL: "http://example.local:9999", path: "/graphql")?.absoluteString == "http://example.local:9999/graphql")
precondition(StashAPI.endpointURL(baseURL: "http://example.local:9999/", path: "/graphql")?.absoluteString == "http://example.local:9999/graphql")
precondition(StashAPI.endpointURL(baseURL: "  https://example.local///  ", path: "health")?.absoluteString == "https://example.local/health")
precondition(StashAPI.endpointURL(baseURL: "", path: "/graphql") == nil)
precondition(StashAPI.endpointURL(baseURL: "   ///  ", path: "/graphql") == nil)
precondition(StashAPI.endpointURL(baseURL: "http://bad host:9999", path: "/graphql") == nil)
precondition(StashAPI.endpointURL(baseURL: "not-a-url", path: "/graphql") == nil)
precondition(StashAPI.endpointURL(baseURL: "ftp://example.local", path: "/graphql") == nil)

precondition(StashAPI.truncatedErrorBody(from: Data("Unauthorized".utf8), statusCode: 401) == "Unauthorized")
let htmlBody = Data("<html>\n  <body>\n    <h1>502 Bad Gateway</h1>\n  </body>\n</html>".utf8)
precondition(StashAPI.truncatedErrorBody(from: htmlBody, statusCode: 502) == "<html> <body> <h1>502 Bad Gateway</h1> </body> </html>")
let longBody = Data(String(repeating: "A", count: 250).utf8)
let truncated = StashAPI.truncatedErrorBody(from: longBody, statusCode: 500, limit: 200)
precondition(truncated == String(repeating: "A", count: 200) + "...")
precondition(StashAPI.truncatedErrorBody(from: Data(), statusCode: 503) == "HTTP 503")
precondition(StashAPI.truncatedErrorBody(from: Data("  \n\t \n ".utf8), statusCode: 504) == "HTTP 504")
print("Passed API endpoint URL and HTTP error truncation checks.")

let srtSample = """
2
00:00:05,250 --> 00:00:08,500
<b>第二句</b>

1
00:00:01,000 --> 00:00:03,200
<i>第一句</i>
"""
let srtCues = SubtitleParser.parse(srtSample)
precondition(srtCues.count == 2)
precondition(srtCues[0].start == 1.0 && srtCues[0].end == 3.2 && srtCues[0].text == "第一句")
precondition(srtCues[1].start == 5.25 && srtCues[1].end == 8.5 && srtCues[1].text == "第二句")

let vttSample = "WEBVTT\r\n\r\n01:02.500 --> 01:05.000 align:start position:10%\r\n<c.yellow>VTT 字幕</c>\r\n第二行\r\n\r\n00:10.000 --> 00:12.000\r\n前置字幕"
let vttCues = SubtitleParser.parse(vttSample)
precondition(vttCues.count == 2)
precondition(vttCues[0].start == 10.0 && vttCues[0].end == 12.0 && vttCues[0].text == "前置字幕")
precondition(vttCues[1].start == 62.5 && vttCues[1].end == 65.0 && vttCues[1].text == "VTT 字幕\n第二行")
print("Passed subtitle SRT/VTT parsing, HTML stripping and ordering checks.")

precondition(ImageSizing.displayPixels(points: 100, scale: 3) == 320)
precondition(ImageSizing.displayPixels(points: 64, scale: 2) == 128)
precondition(ImageSizing.displayPixels(points: 0, scale: 2) == 32)
precondition(ImageSizing.displayPixels(points: -10, scale: 2) == 32)
precondition(ImageSizing.displayPixels(points: .nan, scale: 2) == 32)
precondition(ImageSizing.displayPixels(points: .infinity, scale: 2) == 32)
precondition(ImageSizing.displayPixels(points: 100, scale: .nan) == 32)
precondition(ImageSizing.displayPixels(points: 3000, scale: 3) == 4096)

precondition(ImageSizing.thumbnailMaxPixel(
    imageWidth: 1920, imageHeight: 1080, orientation: 1,
    targetWidth: 320, targetHeight: 180, fill: true
) == 352)
precondition(ImageSizing.thumbnailMaxPixel(
    imageWidth: 1920, imageHeight: 1080, orientation: 6,
    targetWidth: 320, targetHeight: 180, fill: false
) == 198)
precondition(ImageSizing.thumbnailMaxPixel(
    imageWidth: 300, imageHeight: 15000, orientation: 1,
    targetWidth: 320, targetHeight: 180, fill: true
) == 960)
precondition(ImageSizing.thumbnailMaxPixel(
    imageWidth: 8000, imageHeight: 8000, orientation: 1,
    targetWidth: 5000, targetHeight: 5000, fill: false
) == 4096)
print("Passed image sizing and extreme aspect ratio clamping checks.")
