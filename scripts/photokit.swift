// PhotoKit helper: download originals (from iCloud if needed), import files, set dates and flags.
// import, date and flags WRITE to the library. Don't run this directly: use photokit.sh, which builds
// it into a small app and launches that, so the Photos permission belongs to the app and not to
// whatever terminal, ssh session or daemon happened to start the shell.
//
//   download OUT_DIR < uuids.txt              original of each asset into OUT_DIR (iCloud download allowed)
//   live OUT_DIR < uuids.txt                  motion half of each Live Photo, as <uuid>_live.mov
//   import ALBUM FILE... (or paths on stdin)  prints file \t localIdentifier per imported file
//   date < id_dates.tsv                       lines: UUID-or-localIdentifier \t YYYY-MM-DDTHH:MM:SS (local)
//   flags < flags.tsv                         lines: UUID-or-localIdentifier \t hide(0/1) \t favorite(0/1)
//   allow                                     asks for the Photos permission and waits for the click
//   status                                    prints the Photos permission without asking for it
//
// Unlike AppleScript this never drives Photos.app, so there is no per-launch import ceiling and no error dialog to
// get stuck behind. Assets are addressed by bare UUID (as in Photos.sqlite / osxphotos) or full localIdentifier.
// Exit codes: 1 something failed, 2 usage, 3 no Photos permission.
import Foundation
import Photos
import UniformTypeIdentifiers

func err(_ msg: String) { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!) }

// photokit.sh launches this with `open`, which can't pass back an exit status, so it goes in a file.
func quit(_ code: Int32) -> Never {
    if let f = ProcessInfo.processInfo.environment["PHOTOKIT_EXIT_FILE"] {
        try? "\(code)\n".write(toFile: f, atomically: true, encoding: .utf8)
    }
    exit(code)
}
func fail(_ msg: String, _ code: Int32 = 1) -> Never { err(msg); quit(code) }

func permission() -> String {
    switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    case .authorized: return "authorized"
    case .limited: return "limited"
    case .denied: return "denied"
    case .restricted: return "restricted"
    default: return "not asked yet"
    }
}

func authorize(minutes: Int = 2) {
    if permission() == "not asked yet" { err("Waiting up to \(minutes) minutes for someone to click Allow in the Photos dialog on this Mac's screen") }
    let sem = DispatchSemaphore(value: 0)
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }
    _ = sem.wait(timeout: .now() + .seconds(minutes * 60))
    guard permission() == "authorized" else {
        fail("No Photos access (\(permission())): turn on Full Access for Photo Skill Helper in System Settings → Privacy & Security → Photos", 3)
    }
}

func localID(_ s: String) -> String { s.contains("/") ? s : s + "/L0/001" }

func stdinLines() -> [String] {
    var out: [String] = []
    while let l = readLine() { let t = l.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) } }
    return out
}

func fetch(_ ids: [String]) -> [String: PHAsset] {
    var found: [String: PHAsset] = [:]
    for start in stride(from: 0, to: ids.count, by: 500) {
        let chunk = ids[start..<min(start + 500, ids.count)].map(localID)
        PHAsset.fetchAssets(withLocalIdentifiers: chunk, options: nil).enumerateObjects { a, _, _ in found[a.localIdentifier] = a }
    }
    return found
}

// Writes one resource per asset, a few at a time, since nearly all the time is waiting on iCloud.
// Each goes to a .part file first, so an interrupted download is never mistaken for a finished one.
func save(_ outDir: String, _ name: (String, PHAssetResource) -> String, _ skipped: String, _ pick: ([PHAssetResource]) -> PHAssetResource?) {
    let ids = stdinLines()
    let assets = fetch(ids)
    let out = URL(fileURLWithPath: outDir)
    let fm = FileManager.default
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    let opts = PHAssetResourceRequestOptions()
    opts.isNetworkAccessAllowed = true
    var ok = 0, failed = 0, none = 0
    let lock = NSLock(), slots = DispatchSemaphore(value: 4), all = DispatchGroup()
    func report(_ path: String?, _ id: String, _ why: String) {
        lock.lock(); defer { lock.unlock() }
        if let path { print(path); fflush(stdout); ok += 1 } else { err("\(why) \(id)"); failed += 1 }
    }
    for id in ids {
        guard let asset = assets[localID(id)] else { report(nil, id, "NOT FOUND"); continue }
        guard let res = pick(PHAssetResource.assetResources(for: asset)) else {
            lock.lock(); err("\(skipped) \(id)"); none += 1; lock.unlock(); continue
        }
        let dest = out.appendingPathComponent(name(String(asset.localIdentifier.split(separator: "/")[0]), res))
        if fm.fileExists(atPath: dest.path) { report(dest.path, id, ""); continue }
        let part = dest.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        slots.wait(); all.enter()
        PHAssetResourceManager.default().writeData(for: res, toFile: part, options: opts) { e in
            var why = e?.localizedDescription
            if e == nil { do { try fm.moveItem(at: part, to: dest) } catch { why = error.localizedDescription } }
            if why != nil { try? fm.removeItem(at: part) }
            report(why == nil ? dest.path : nil, id, "FAILED (\(why ?? ""))")
            slots.signal(); all.leave()
        }
    }
    all.wait()
    err("downloaded \(ok), \(skipped.lowercased()) \(none), failed \(failed)")
    if failed > 0 { quit(1) }
}

// The unedited original: .photo for stills, .video for movies.
func download(_ outDir: String) {
    save(outDir, { "\($0).\(($1.originalFilename as NSString).pathExtension.lowercased())" }, "NO ORIGINAL") { r in
        r.first { $0.type == .photo } ?? r.first { $0.type == .video }
    }
}

func downloadLive(_ outDir: String) {
    save(outDir, { uuid, _ in "\(uuid)_live.mov" }, "NOT LIVE") { r in r.first { $0.type == .pairedVideo } }
}

func album(named title: String) -> PHAssetCollection {
    let opts = PHFetchOptions()
    opts.predicate = NSPredicate(format: "title == %@", title)
    if let a = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: opts).firstObject { return a }
    var placeholder: PHObjectPlaceholder?
    try! PHPhotoLibrary.shared().performChangesAndWait {
        placeholder = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).placeholderForCreatedAssetCollection
    }
    return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholder!.localIdentifier], options: nil).firstObject!
}

func importFiles(_ title: String, _ paths: [String]) {
    let files = paths.isEmpty ? stdinLines() : paths
    let target = album(named: title)
    var imported = 0
    for start in stride(from: 0, to: files.count, by: 100) {
        let batch = Array(files[start..<min(start + 100, files.count)])
        var placeholders: [(String, PHObjectPlaceholder)] = []
        do {
            try PHPhotoLibrary.shared().performChangesAndWait {
                let add = PHAssetCollectionChangeRequest(for: target)
                for path in batch {
                    let url = URL(fileURLWithPath: path)
                    let isVideo = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
                    let req = PHAssetCreationRequest.forAsset()
                    let ro = PHAssetResourceCreationOptions()
                    ro.originalFilename = url.lastPathComponent
                    req.addResource(with: isVideo ? .video : .photo, fileURL: url, options: ro)
                    if let p = req.placeholderForCreatedAsset { placeholders.append((path, p)); add?.addAssets([p] as NSArray) }
                }
            }
        } catch {
            fail("import failed in batch starting at \(start) (\(imported) imported so far): \(error.localizedDescription)")
        }
        for (path, p) in placeholders { print("\(path)\t\(p.localIdentifier)") }
        imported += placeholders.count
        err("  \(imported)/\(files.count)")
    }
}

func setDates() {
    let fmt = DateFormatter()
    fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    fmt.timeZone = .current
    var want: [String: Date] = [:]
    for line in stdinLines() {
        let f = line.split(separator: "\t").map(String.init)
        guard f.count == 2, let d = fmt.date(from: f[1]) else { fail("bad line: \(line)") }
        want[localID(f[0])] = d
    }
    let assets = fetch(Array(want.keys))
    try! PHPhotoLibrary.shared().performChangesAndWait {
        for (id, a) in assets { PHAssetChangeRequest(for: a).creationDate = want[id] }
    }
    let wrong = fetch(Array(want.keys)).filter { want[$0.key] != $0.value.creationDate }.count
    err("dates set on \(assets.count) of \(want.count); \(wrong) not matching after the change")
}

func setFlags() {
    var want: [String: (hide: Bool, star: Bool)] = [:]
    for line in stdinLines() {
        let f = line.split(separator: "\t").map(String.init)
        guard f.count == 3 else { fail("bad line: \(line)") }
        want[localID(f[0])] = (f[1] == "1", f[2] == "1")
    }
    let assets = fetch(Array(want.keys))
    do {
        try PHPhotoLibrary.shared().performChangesAndWait {
            for (id, a) in assets {
                let req = PHAssetChangeRequest(for: a)
                if want[id]!.hide { req.isHidden = true }
                if want[id]!.star { req.isFavorite = true }
            }
        }
    } catch { fail("change failed: \(error.localizedDescription)") }
    // A hidden asset drops out of a by-id fetch, so "still visible 0" means it worked.
    let hide = want.filter { $0.value.hide }.map(\.key), star = want.filter { $0.value.star }.map(\.key)
    let visible = fetch(hide).count, faved = fetch(star).values.filter(\.isFavorite).count
    print("found \(assets.count) of \(want.count); to hide \(hide.count), still visible \(visible); to favorite \(star.count), favorite \(faved)")
}

let usage = "usage: photokit.sh download OUT_DIR | live OUT_DIR | import ALBUM [FILE...] | date | flags | allow | status"
let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fail(usage, 2) }
if let f = ProcessInfo.processInfo.environment["PHOTOKIT_EXIT_FILE"] {
    try? "\(getpid())\n".write(toFile: f + ".pid", atomically: true, encoding: .utf8)
}
if cmd == "status" { print(permission()); quit(0) }
if cmd == "allow" { authorize(minutes: 30); print(permission()); quit(0) }
guard ["download", "live", "import", "date", "flags"].contains(cmd) else { fail(usage, 2) }
authorize()
switch cmd {
case "download" where args.count == 2: download(args[1])
case "live" where args.count == 2: downloadLive(args[1])
case "import" where args.count >= 2: importFiles(args[1], Array(args.dropFirst(2)))
case "date": setDates()
case "flags": setFlags()
default: fail(usage, 2)
}
quit(0)
