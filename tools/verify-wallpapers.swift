import Foundation
import ImageIO

// Verify that the build host's native Apple ImageIO can decode each generated image.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
let assets = files.filter { ["webp", "png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
precondition(assets.count == 36, "Expected exactly 36 wallpaper assets")
precondition(assets.filter { $0.pathExtension == "webp" }.count == 24)
precondition(assets.filter { $0.pathExtension == "png" }.count == 12)
for url in assets {
    let name = url.deletingPathExtension().lastPathComponent
    let side = name.hasSuffix("-thumb") ? 512 : 2048
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          image.width == side, image.height == side else {
        fatalError("Native ImageIO decoding or dimension validation failed: \(url.lastPathComponent)")
    }
}
print("Native ImageIO validation passed for \(assets.count) wallpapers")
