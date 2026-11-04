// PhotoKit helper: download originals (from iCloud if needed), import files, set dates. Imports and dates WRITE.
// Build once: swiftc -O photokit.swift -o <scratch>/photokit   (runs as the terminal app, which needs Photos access)
//
//   photokit download OUT_DIR < uuids.txt             original of each asset into OUT_DIR (iCloud download allowed)
//   photokit import ALBUM FILE... (or paths on stdin)  prints file \t localIdentifier per imported file
//   photokit date < id_dates.tsv                       lines: UUID-or-localIdentifier \t YYYY-MM-DDTHH:MM:SS (local)
//
// Unlike AppleScript this never drives Photos.app, so there is no per-launch import ceiling and no error dialog to
// get stuck behind. Assets are addressed by bare UUID (as in Photos.sqlite / osxphotos) or full localIdentifier.
import Foundation
import Photos
import UniformTypeIdentifiers

func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }
func err(_ msg: String) { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!) }

func authorize() {
    let sem = DispatchSemaphore(value: 0)
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }
    sem.wait()
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
        fail("No Photos access: allow the terminal app in System Settings → Privacy & Security → Photos")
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

func download(_ outDir: String) {
    let ids = stdinLines()
    let assets = fetch(ids)
    let out = URL(fileURLWithPath: outDir)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let opts = PHAssetResourceRequestOptions()
    opts.isNetworkAccessAllowed = true
    var ok = 0, failed = 0
    for id in ids {
        guard let asset = assets[localID(id)] else { err("NOT FOUND \(id)"); failed += 1; continue }
        let resources = PHAssetResource.assetResources(for: asset)
        // the unedited original: .photo for stills, .video for movies
        guard let res = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .video }) else {
            err("NO ORIGINAL \(id)"); failed += 1; continue
        }
        let uuid = String(asset.localIdentifier.split(separator: "/")[0])
        let dest = out.appendingPathComponent("\(uuid).\((res.originalFilename as NSString).pathExtension.lowercased())")
        if FileManager.default.fileExists(atPath: dest.path) { print(dest.path); ok += 1; continue }
        let sem = DispatchSemaphore(value: 0)
        var error: Error?
        PHAssetResourceManager.default().writeData(for: res, toFile: dest, options: opts) { e in error = e; sem.signal() }
        sem.wait()
        if let error { err("FAILED \(id): \(error.localizedDescription)"); failed += 1 } else { print(dest.path); ok += 1 }
    }
    err("downloaded \(ok), failed \(failed)")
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

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fail("usage: photokit download OUT_DIR | import ALBUM [FILE...] | date") }
authorize()
switch cmd {
case "download" where args.count == 2: download(args[1])
case "import" where args.count >= 2: importFiles(args[1], Array(args.dropFirst(2)))
case "date": setDates()
default: fail("usage: photokit download OUT_DIR | import ALBUM [FILE...] | date")
}
