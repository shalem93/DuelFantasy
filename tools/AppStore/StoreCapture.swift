import SwiftUI
import Testing
@testable import DuelFantasy

@MainActor
struct StoreCapture {
    struct Device {
        let name: String
        let width: Int
        let height: Int
        let layoutWidth: CGFloat
        var wide: Bool { CGFloat(height) / CGFloat(width) < 1.7 }

        static let all = [
            Device(name: "iPhone-6.9-inch", width: 1320, height: 2868, layoutWidth: 396),
            Device(name: "iPhone-6.3-inch", width: 1206, height: 2622, layoutWidth: 396),
            Device(name: "iPad-13-inch", width: 2064, height: 2752, layoutWidth: 735),
            Device(name: "iPhone-Duo-outer", width: 1398, height: 2034, layoutWidth: 501),
            Device(name: "iPhone-Duo-inner", width: 2007, height: 2853, layoutWidth: 655)
        ]
    }

    @Test func export() async throws {
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        for device in Device.all {
            for page in StorePage.allCases {
                try await capture(page, device)
            }
        }
    }

    private func capture(_ page: StorePage, _ device: Device) async throws {
        let wide = device.wide
        let font: DynamicTypeSize = .large
        let adjustment: CGFloat
        switch page {
        case .lobby: adjustment = wide ? 0 : 23
        case .fantasy: adjustment = wide ? -20 : 16
        case .lineup: adjustment = wide ? -5 : 4
        default: adjustment = 0
        }
        let width = device.layoutWidth + adjustment
        let height = CGFloat(device.height) * 440 / CGFloat(device.width)
        let top: CGFloat = wide ? 152 : 225
        let inset: CGFloat = wide ? 21 : 22
        let scale = (440 - inset * 2) / width
        let size = CGSize(width: width, height: 1500)
        let root = StoreScreens(page: page)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(DuelStyle.page)
            .environment(\.colorScheme, page.dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "en_US"))
            .dynamicTypeSize(font)
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = []
        host.overrideUserInterfaceStyle = page.dark ? .dark : .light
        host.view.bounds = CGRect(origin: .zero, size: size)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.view.layoutIfNeeded()
        try autoreleasepool {
            let art = StoreArtwork(page: page, height: height, wide: wide)
            let window = CGRect(x: inset, y: top, width: 440 - inset * 2, height: height)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(device.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(page.rawValue + ".png")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let pixels = CGSize(width: device.width, height: device.height)
            let output = UIGraphicsImageRenderer(size: pixels, format: format)
            var complete = false
            let data = output.pngData { graphics in
                let context = graphics.cgContext
                context.scaleBy(x: pixels.width / 440, y: pixels.width / 440)
                art.draw(context, window: window)
                context.saveGState()
                UIBezierPath(roundedRect: window, cornerRadius: wide ? 20 : 30).addClip()
                context.translateBy(x: inset, y: top)
                context.scaleBy(x: scale, y: scale)
                complete = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                context.restoreGState()
            }
            #expect(complete)
            try data.write(to: file, options: .atomic)
            print("STORE_PNG \(file.path)")
        }
    }
}
