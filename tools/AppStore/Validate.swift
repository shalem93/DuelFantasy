import Foundation
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let devices = ["iPhone-6.9-inch":(1320,2868), "iPhone-6.3-inch":(1206,2622),
               "iPad-13-inch":(2064,2752), "iPhone-Duo-outer":(1398,2034), "iPhone-Duo-inner":(2007,2853)]
var expected: [String]?
for (name, dimensions) in devices.sorted(by: { $0.key < $1.key }) {
    let directory = root.appendingPathComponent(name)
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
    let names = files.map(\.lastPathComponent)
    guard files.count == 7, expected == nil || names == expected,
          names.enumerated().allSatisfy({ i, file in file.hasPrefix("0\(i+1)-") && file.hasSuffix(".png") }) else {
        fatalError("Check screenshot count and order in \(name)")
    }
    expected = names
    for url in files {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == dimensions.0, image.height == dimensions.1, image.colorSpace?.model == .rgb,
              [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo), image.bitsPerComponent == 8,
              CGImageSourceGetStatus(source) == .statusComplete else { fatalError("Check \(url.lastPathComponent) in \(name)") }
    }
    print("\(name) • \(dimensions.0) × \(dimensions.1) • 7 RGB PNGs, opaque")
}
