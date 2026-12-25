import Foundation

/// Both the camera preview and the Vision input are upright and unmirrored.
/// Account for aspect-fill cropping, then convert UIKit's top-left origin to Vision's lower left.
struct CardCrop: Equatable, Sendable {
    let card: CGRect
    let title: CGRect
    let footer: CGRect

    init?(guide: CGRect, preview: CGSize, image: CGSize) {
        guard [preview.width, preview.height, image.width, image.height,
               guide.size.width, guide.size.height].allSatisfy({ $0.isFinite && $0 > 0 }),
              CGRect(origin: .zero, size: preview).contains(guide) else { return nil }

        let scale = max(preview.width / image.width, preview.height / image.height)
        let width = image.width * scale
        let height = image.height * scale
        let rectangle = CGRect(
            x: (guide.minX + (width - preview.width) / 2) / width,
            y: (preview.height - guide.maxY + (height - preview.height) / 2) / height,
            width: guide.width / width,
            height: guide.height / height
        )
        guard !rectangle.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(rectangle) else { return nil }
        card = rectangle
        let inset = rectangle.width * 0.02
        title = CGRect(
            x: rectangle.minX + inset, y: rectangle.minY + rectangle.height * 0.85,
            width: rectangle.width - 2 * inset, height: rectangle.height * 0.14
        )
        footer = CGRect(
            x: rectangle.minX + inset, y: rectangle.minY + rectangle.height * 0.01,
            width: rectangle.width - 2 * inset, height: rectangle.height * 0.12
        )
    }
}
