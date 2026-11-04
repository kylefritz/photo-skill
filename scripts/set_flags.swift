// Sets Hidden and/or Favorite on Photos items. WRITES to the library. Photos' AppleScript can't hide; PhotoKit can.
// Usage: swift set_flags.swift < flags.tsv   (lines: localIdentifier \t hide(0/1) \t favorite(0/1))
import Foundation
import Photos

let sem = DispatchSemaphore(value: 0)
PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }
sem.wait()
guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
    print("No Photos access: allow it in System Settings → Privacy & Security → Photos"); exit(1)
}

var want: [String: (hide: Bool, star: Bool)] = [:]
while let line = readLine() {
    let f = line.split(separator: "\t").map(String.init)
    if f.count == 3 { want[f[0]] = (f[1] == "1", f[2] == "1") }
}
let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(want.keys), options: nil)
var found: [PHAsset] = []
assets.enumerateObjects { a, _, _ in found.append(a) }
print("found \(found.count) of \(want.count)")

do {
    try PHPhotoLibrary.shared().performChangesAndWait {
        for a in found {
            let w = want[a.localIdentifier]!
            let req = PHAssetChangeRequest(for: a)
            if w.hide { req.isHidden = true }
            if w.star { req.isFavorite = true }
        }
    }
} catch {
    print("change failed: \(error)"); exit(1)
}
// Hidden assets drop out of a by-id fetch even with includeHiddenAssets, so verify by "still visible = 0".
let toHide = want.filter { $0.value.hide }.map { $0.key }
let toStar = want.filter { $0.value.star }.map { $0.key }
let stillVisible = PHAsset.fetchAssets(withLocalIdentifiers: toHide, options: nil).count
var fav = 0
PHAsset.fetchAssets(withLocalIdentifiers: toStar, options: nil).enumerateObjects { a, _, _ in if a.isFavorite { fav += 1 } }
print("to hide: \(toHide.count), still visible: \(stillVisible); to favorite: \(toStar.count), favorite: \(fav)")
