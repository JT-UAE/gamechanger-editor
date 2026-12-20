// The preset library is Ernie Ball's data, so it isn't in the repository.
// It's read at launch from library.json: first from the app's Resources
// (scripts/build-app.sh copies library/library.json there), then from
// library/library.json in this source tree (for swift test and swift run),
// then from ~/Library/Application Support/Game Changer Editor/library.json.
// Without it the app still works: the Library panel is empty and factory
// slots are mute. See the README for how to make library.json.

import Foundation

let libraryJSON: String = {
    var places: [URL] = []
    if let u = Bundle.main.url(forResource: "library", withExtension: "json") { places.append(u) }
    places.append(URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("library/library.json"))
    if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        places.append(support.appendingPathComponent("Game Changer Editor/library.json"))
    }
    for u in places { if let s = try? String(contentsOf: u, encoding: .utf8) { return s } }
    return #"{"presets":{},"names":{},"banks":[],"schemes":[]}"#
}()
