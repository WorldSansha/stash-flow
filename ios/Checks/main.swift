import Foundation

// Synthetic Stash Web editor values and the SceneFilterType JSON sent over the wire.
// A nil expectation requires sceneInput() itself to reject the decoded condition.
let cases: [(name: String, input: String, expected: String?)] = [
    ("no object filter", "null", "{}"),
    ("empty object filter", "{}", "{}"),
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
