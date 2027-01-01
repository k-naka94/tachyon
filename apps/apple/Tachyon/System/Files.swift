import AVFoundation
import CoreTransferable
import ImageIO
import Observation
import PhotosUI
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// What the big preview shows about a file.
struct Details {
    var picture: Picture?
    /// The picture's size on screen at most, in points.
    var size = CGSize.zero
    var icon: Picture?
    var text: String?
    var line = ""
    var place = ""
}

/// Everything that touches files on this device: reading them for display, and taking in what is
/// dropped, pasted or picked. Files are only ever read.
@MainActor
@Observable
final class Files {
    private(set) var thumbs: [String: Picture] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    /// Files outside the app that an iPhone lets us read until we let go of them.
    @ObservationIgnored private var borrowed: [String: URL] = [:]
    /// How many things are still being read in.
    @ObservationIgnored private var loading = 0
    /// Pasted things and photos are kept here until they are sent.
    nonisolated static let pasted = FileManager.default.temporaryDirectory.appendingPathComponent("Pasted", isDirectory: true)

    init() {
        try? FileManager.default.removeItem(at: Self.pasted)
        try? FileManager.default.createDirectory(at: Self.pasted, withIntermediateDirectories: true)
    }

    // MARK: looking

    func look(_ paths: [String]) -> [Item] { paths.compactMap { Self.item(URL(fileURLWithPath: $0)) } }

    static func item(_ url: URL) -> Item? {
        let url = url.standardizedFileURL
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else { return nil }
        let ending = String(url.pathExtension.prefix(5)).uppercased()
        var item = Item(path: url.path, name: url.lastPathComponent, group: ending.isEmpty ? "other" : ending, ext: ending.isEmpty ? "File" : ending)
        if folder.boolValue { item.group = "folder"; item.ext = "Folder" }
        else if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .image) { item.group = "photo" }
            else if type.conforms(to: .movie) { item.group = "video" }
        }
        return item
    }

    /// Takes in files that were picked or opened from outside the app.
    func take(_ urls: [URL]) async -> [Item] {
        var items: [Item] = []
        for url in urls where url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            // Fetches it first if it is still in iCloud.
            await Task.detached {
                var problem: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { _ in }
            }.value
            if let item = Self.item(url) {
                if scoped { if borrowed[item.path] == nil { borrowed[item.path] = url } else { url.stopAccessingSecurityScopedResource() } }
                items.append(item)
            } else if scoped { url.stopAccessingSecurityScopedResource() }
        }
        return items
    }

    /// Lets go of everything that was sent.
    func release(keeping paths: [String]) {
        let keep = Set(paths)
        for (path, url) in borrowed where !keep.contains(path) { url.stopAccessingSecurityScopedResource(); borrowed[path] = nil }
        for url in loading > 0 ? [] : (try? FileManager.default.contentsOfDirectory(at: Self.pasted, includingPropertiesForKeys: nil)) ?? [] where !keep.contains(url.standardizedFileURL.path) {
            try? FileManager.default.removeItem(at: url)
        }
        thumbs = thumbs.filter { keep.contains($0.key) }
        asked = Set(thumbs.keys)
    }

    /// Makes the small picture for a tile, once.
    func want(_ item: Item) async {
        guard ["text", "folder"].contains(item.group) == false, asked.insert(item.path).inserted else { return }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: item.path), size: CGSize(width: 192, height: 192), scale: 2, representationTypes: .thumbnail)
        if let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbs[item.path] = Self.picture(made) }
    }

    private nonisolated static func picture(_ made: QLThumbnailRepresentation) -> Picture {
        #if os(macOS)
        made.nsImage
        #else
        made.uiImage
        #endif
    }

    private nonisolated static func picture(_ image: CGImage) -> Picture {
        #if os(macOS)
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #else
        UIImage(cgImage: image)
        #endif
    }

    // MARK: details

    nonisolated static func details(_ item: Item, scale: CGFloat) async -> Details {
        let url = URL(fileURLWithPath: item.path)
        var out = Details()
        guard let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .contentModificationDateKey, .isDirectoryKey]) else {
            out.line = "This file isn't there any more."
            return out
        }
        let type = values.contentType
        var line: [String] = []
        if values.isDirectory == true {
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: item.path).count) ?? 0
            line = ["Folder", inside == 1 ? "1 item" : "\(inside) items"]
        } else {
            var kind = type?.localizedDescription ?? "File"
            kind = kind.prefix(1).uppercased() + kind.dropFirst()
            line = [kind, ByteCountFormatter.string(fromByteCount: Int64(values.fileSize ?? 0), countStyle: .file)]
            if type?.conforms(to: .image) == true, let (image, real) = photo(url) {
                line.insert("\(Int(real.width)) × \(Int(real.height))", at: 1)
                out.picture = picture(image)
                // Small pictures may grow a little, but not so far that they turn to mush.
                out.size = CGSize(width: real.width / scale * 1.5, height: real.height / scale * 1.5)
            } else if type?.conforms(to: .text) == true, type?.conforms(to: .rtf) != true, let handle = try? FileHandle(forReadingFrom: url) {
                let start = (try? handle.read(upToCount: 20_000)) ?? Data()
                try? handle.close()
                if !start.contains(0) { out.text = String(decoding: start, as: UTF8.self) + ((values.fileSize ?? 0) > start.count ? "\n…" : "") }
            }
        }
        if let date = values.contentModificationDate { line.append(date.formatted(date: .abbreviated, time: .shortened)) }
        out.line = line.joined(separator: "  ·  ")

        if out.picture == nil, out.text == nil {
            let url = URL(fileURLWithPath: item.path)
            func ask(_ kind: QLThumbnailGenerator.Request.RepresentationTypes, _ side: CGFloat) async -> QLThumbnailRepresentation? {
                try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: .init(fileAt: url, size: CGSize(width: side, height: side), scale: scale, representationTypes: kind))
            }
            if values.isDirectory != true, let made = await ask(.thumbnail, 900) {
                out.picture = picture(made)
                out.size = CGSize(width: made.cgImage.width, height: made.cgImage.height)
            } else if let made = await ask(.icon, 168) { out.icon = picture(made) }
        }

        let folder = url.deletingLastPathComponent().path
        if folder == pasted.standardizedFileURL.path { out.place = "Added here" }
        else {
            #if os(macOS)
            out.place = (folder as NSString).abbreviatingWithTildeInPath
            #else
            out.place = url.deletingLastPathComponent().lastPathComponent
            #endif
        }
        return out
    }

    /// A photo the right way up, no larger than a screen needs, and its full size in pixels.
    private nonisolated static func photo(_ url: URL) -> (CGImage, CGSize)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2600, kCGImageSourceShouldCacheImmediately: true,
              ] as [CFString: Any] as CFDictionary) else { return nil }
        let turned = (facts[kCGImagePropertyOrientation] as? UInt32 ?? 1) > 4
        return (image, turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    // MARK: pasting and dropping

    nonisolated static func fresh(_ name: String) -> URL {
        let name = (name as NSString).lastPathComponent, base = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        for n in 1... {
            let url = pasted.appendingPathComponent(n == 1 ? name : "\(base) \(n)" + (ending.isEmpty ? "" : ".\(ending)"))
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        fatalError("unreachable")
    }

    static func note(_ text: String) -> Item? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines), url = fresh("Note.txt")
        guard !words.isEmpty, (try? Data(text.utf8).write(to: url)) != nil, var item = Self.item(url) else { return nil }
        item.group = "text"
        item.words = String(words.prefix(240))
        return item
    }

    private static var stamp: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format.string(from: Date())
    }

    func paste() async -> [Item] {
        #if os(macOS)
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return await take(urls) }
        if let image = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
            let url = Self.fresh("Pasted \(Self.stamp).png")
            return (try? image.write(to: url)) == nil ? [] : [Self.item(url)].compactMap { $0 }
        }
        return board.string(forType: .string).flatMap(Self.note).map { [$0] } ?? []
        #else
        return await take(UIPasteboard.general.itemProviders)
        #endif
    }

    /// Dropped or pasted things, in order.
    func take(_ providers: [NSItemProvider]) async -> [Item] {
        loading += 1
        defer { loading -= 1 }
        var items: [Item] = []
        for provider in providers {
            if let url = await Self.link(provider), url.isFileURL { items += await take([url]) }
            else if let url = await Self.copy(provider) { items += [Self.item(url)].compactMap { $0 } }
            else if let text = await Self.words(provider), let note = Self.note(text) { items.append(note) }
        }
        return items
    }

    private nonisolated static func link(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { done in _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) } }
    }

    private nonisolated static func words(_ provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { done in _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) } }
    }

    private nonisolated static func copy(_ provider: NSItemProvider) async -> URL? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // Selected words come as plain text, or as text with fonts or links. Those become a note.
        let real = types.first { $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .audio) || $0.conforms(to: .pdf) || $0.conforms(to: .archive) }
            ?? (provider.suggestedName == nil ? nil : types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) })
        guard let real else { return nil }
        let name = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: real.identifier) { url, _ in
                // The file only exists until this returns.
                guard let url else { return done.resume(returning: nil) }
                var called = name ?? url.lastPathComponent
                if (called as NSString).pathExtension.isEmpty {
                    let ending = url.pathExtension.isEmpty ? real.preferredFilenameExtension ?? "" : url.pathExtension
                    if !ending.isEmpty { called += ".\(ending)" }
                }
                let kept = fresh(called)
                done.resume(returning: (try? FileManager.default.copyItem(at: url, to: kept)) == nil ? nil : kept)
            }
        }
    }

    // MARK: the photo library

    func take(_ picks: [PhotosPickerItem]) async -> [Item] {
        loading += 1
        defer { loading -= 1 }
        var items: [Item] = []
        for pick in picks {
            if let got = try? await pick.loadTransferable(type: Shot.self), let item = Self.item(got.url) { items.append(item) }
        }
        return items
    }
}

/// A photo or video from the library, exactly as it is stored there.
private struct Shot: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try keep($0) }
        FileRepresentation(importedContentType: .image) { try keep($0) }
    }
    private static func keep(_ file: ReceivedTransferredFile) throws -> Shot {
        let url = Files.fresh(file.file.lastPathComponent)
        try FileManager.default.copyItem(at: file.file, to: url)
        return Shot(url: url)
    }
}
