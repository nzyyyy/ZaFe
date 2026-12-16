import AppKit

extension NSDockTile {
    @MainActor func showPinThumbnail(_ image: NSImage?) {
        contentView = image.map {
            let view = NSImageView(image: $0)
            view.frame = CGRect(origin: .zero, size: size)
            view.autoresizingMask = [.width, .height]
            view.imageScaling = .scaleProportionallyUpOrDown
            return view
        }
        display()
    }
}
