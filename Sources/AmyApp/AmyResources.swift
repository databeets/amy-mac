import AppKit
import Foundation
import SwiftUI

enum AmyResources {
    private static func resourceURL(name: String, ext: String) -> URL? {
        if let bundleURL = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundleURL
        }

        let fileName = "\(name).\(ext)"
        let executableDir = Bundle.main.executableURL?.deletingLastPathComponent()
        var candidates: [URL] = [
            executableDir?
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent(fileName),
            executableDir?
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent(fileName),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent(fileName),
        ].compactMap { $0 }

        #if DEBUG
            candidates.append(
                URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Resources", isDirectory: true)
                    .appendingPathComponent(fileName)
            )
        #endif

        for candidate in candidates where FileManager.default.isReadableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    static func menuBarTemplateImage() -> NSImage? {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        var loadedCount = 0

        if let url1x = resourceURL(name: "menubar-18", ext: "png"),
            let data1x = try? Data(contentsOf: url1x),
            let rep1x = NSBitmapImageRep(data: data1x)
        {
            rep1x.size = NSSize(width: 18, height: 18)
            image.addRepresentation(rep1x)
            loadedCount += 1
        }

        if let url2x = resourceURL(name: "menubar-36@2x", ext: "png"),
            let data2x = try? Data(contentsOf: url2x),
            let rep2x = NSBitmapImageRep(data: data2x)
        {
            rep2x.size = NSSize(width: 18, height: 18)
            image.addRepresentation(rep2x)
            loadedCount += 1
        }

        guard loadedCount > 0 else { return nil }
        image.isTemplate = true
        return image
    }

    static func avatarImage(for colorScheme: ColorScheme) -> NSImage? {
        let resourceName = colorScheme == .dark ? "avatar-512-dark" : "avatar-512-light"
        if let url = resourceURL(name: resourceName, ext: "png"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return nil
    }

    static func appIconImage() -> NSImage? {
        if let url = resourceURL(name: "Amy-light", ext: "icns"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return nil
    }
}
