import AVFoundation
import CoreImage
import Foundation
import ImageIO
import SwiftUI
import Vision
import VisionKit

enum SetupQR {
    static func decode(_ data: Data) throws -> String {
        guard data.count <= 12 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw Issue.qr }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        var values: [String?] = []
        // Some simulator runtimes cannot create Vision's inference context; others run it
        // and find nothing. Core Image reads the same codes in both cases.
        if (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil {
            values = request.results?.map(\.payloadStringValue) ?? []
        }
        if values.isEmpty {
            let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                    options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            values = reader?.features(in: CIImage(cgImage: image)).map { ($0 as? CIQRCodeFeature)?.messageString } ?? []
        }
        guard values.count == 1, let value = values[0], value.utf8.count <= 512 else { throw Issue.qr }
        return value
    }

    @MainActor
    static func cameraAvailable() async -> Bool {
        guard DataScannerViewController.isSupported,
              await AVCaptureDevice.requestAccess(for: .video) else { return false }
        return DataScannerViewController.isAvailable
    }
}

struct SetupQRScanner: UIViewControllerRepresentable {
    let found: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        do {
            try scanner.startScanning()
        } catch {
            Task { @MainActor in found(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let found: (String?) -> Void
        private var completed = false

        init(found: @escaping (String?) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !completed, case let .barcode(item)? = addedItems.first,
                  let value = item.payloadStringValue else { return }
            completed = true
            scanner.stopScanning()
            found(value)
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !completed else { return }
            completed = true
            found(nil)
        }
    }
}
