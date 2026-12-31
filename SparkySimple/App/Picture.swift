import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A picture picked for the next message, small enough to send.
struct Picture: Identifiable, Sendable {
    let id = UUID()
    let jpeg: Data

    /// Large enough for the AI to read a food label.
    private static let longestSide = 1536

    /// Redraws the picture, which also leaves its place and camera data out.
    @concurrent
    static func make(from data: Data) async -> Picture? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let destination = CGImageDestinationCreateWithData(
                output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Picture(jpeg: output as Data)
    }
}

struct CameraView: UIViewControllerRepresentable {
    let onPicture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
        UINavigationControllerDelegate
    {
        private let view: CameraView

        init(_ view: CameraView) { self.view = view }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
                let data = image.jpegData(compressionQuality: 0.9)
            {
                view.onPicture(data)
            }
            view.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            view.dismiss()
        }
    }
}
