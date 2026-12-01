import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import UIKit

/// Lecteur QR code universel (caméra en direct, photo/capture d'écran ou presse-papiers) pour Pronote, MBN et iCal.
struct QRCodeScannerSheet: View {
    let title: String
    let subtitle: String
    let onScannedCode: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var authStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var isTorchOn = false
    @State private var hasCameraHardware = (AVCaptureDevice.default(for: .video) != nil)
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var localError: String?

    init(
        title: String = "Scanner un QR code",
        subtitle: String = "Pronote (app mobile), Mon Bureau Numérique ou lien iCal (.ics / webcal://)",
        onScannedCode: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onScannedCode = onScannedCode
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                cameraArea
                    .frame(maxWidth: .infinity)
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.blue.opacity(0.45), lineWidth: 1.5)
                    )
                    .padding(.horizontal)

                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if let localError {
                    Text(localError)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                VStack(spacing: 10) {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Lire un QR code depuis une photo / capture", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)

                    Button {
                        if let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !raw.isEmpty {
                            AppHaptics.success()
                            dismiss()
                            onScannedCode(raw)
                        } else {
                            localError = "Le presse-papiers est vide."
                            AppHaptics.warning()
                        }
                    } label: {
                        Label("Utiliser le texte / lien du presse-papiers", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal)

                Spacer()
            }
            .padding(.top, 12)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
            .task {
                if authStatus == .notDetermined && hasCameraHardware {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authStatus = granted ? .authorized : .denied
                }
            }
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                selectedPhotoItem = nil
                Task {
                    await extractQRCodeFromPhoto(newItem)
                }
            }
        }
    }

    @ViewBuilder
    private var cameraArea: some View {
        if !hasCameraHardware {
            VStack(spacing: 10) {
                Image(systemName: "camera.metering.unknown")
                    .font(.largeTitle)
                    .foregroundColor(.secondary)
                Text("Caméra indisponible sur cet appareil.")
                    .font(.subheadline.weight(.medium))
                Text("Utilise le bouton photo / capture ou presse-papiers ci-dessous.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemGroupedBackground))
        } else if authStatus == .authorized {
            ZStack {
                LiveQRCodeCameraRepresentable(
                    isTorchOn: $isTorchOn,
                    onCodeDetected: { payload in
                        AppHaptics.success()
                        dismiss()
                        onScannedCode(payload)
                    },
                    onError: { err in
                        localError = err
                    }
                )

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 2.5, dash: [18, 12]))
                    .frame(width: 200, height: 200)

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            AppHaptics.selection()
                            isTorchOn.toggle()
                        } label: {
                            Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                .font(.body.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(10)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }
                        .padding(12)
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "camera.fill")
                    .font(.largeTitle)
                    .foregroundColor(.orange)
                Text("Accès caméra requis pour scanner")
                    .font(.subheadline.weight(.semibold))
                Text("Autorise la caméra dans Réglages ou importe une capture d'écran ci-dessous.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button("Ouvrir Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .font(.caption.weight(.semibold))
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemGroupedBackground))
        }
    }

    private func extractQRCodeFromPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: data),
              let ciImage = CIImage(image: uiImage) else {
            localError = "Impossible de lire cette image."
            AppHaptics.warning()
            return
        }

        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) ?? []
        for case let qrFeature as CIQRCodeFeature in features {
            if let message = qrFeature.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                AppHaptics.success()
                dismiss()
                onScannedCode(message)
                return
            }
        }

        localError = "Aucun QR code détecté sur cette image."
        AppHaptics.warning()
    }
}

private final class QRPreviewContainerView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}

private struct LiveQRCodeCameraRepresentable: UIViewRepresentable {
    @Binding var isTorchOn: Bool
    let onCodeDetected: (String) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCodeDetected: onCodeDetected, onError: onError)
    }

    func makeUIView(context: Context) -> QRPreviewContainerView {
        let view = QRPreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.startSession(previewLayer: view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: QRPreviewContainerView, context: Context) {
        context.coordinator.setTorch(enabled: isTorchOn)
    }

    static func dismantleUIView(_ uiView: QRPreviewContainerView, coordinator: Coordinator) {
        coordinator.stopSession()
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private let onCodeDetected: (String) -> Void
        private let onError: (String) -> Void
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.out.qrscanner.session")
        private var didEmitCode = false
        private var configured = false

        init(onCodeDetected: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
            self.onCodeDetected = onCodeDetected
            self.onError = onError
        }

        func startSession(previewLayer: AVCaptureVideoPreviewLayer) {
            previewLayer.session = session
            sessionQueue.async { [weak self] in
                guard let self else { return }
                if !self.configured {
                    self.configured = true
                    guard let device = AVCaptureDevice.default(for: .video),
                          let input = try? AVCaptureDeviceInput(device: device),
                          self.session.canAddInput(input) else {
                        DispatchQueue.main.async {
                            self.onError("Impossible d'initialiser la caméra.")
                        }
                        return
                    }
                    self.session.addInput(input)

                    let output = AVCaptureMetadataOutput()
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                        if output.availableMetadataObjectTypes.contains(.qr) {
                            output.metadataObjectTypes = [.qr]
                        }
                    }
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }

        func stopSession() {
            setTorch(enabled: false)
            sessionQueue.async { [weak self] in
                guard let self, self.session.isRunning else { return }
                self.session.stopRunning()
            }
        }

        func setTorch(enabled: Bool) {
            sessionQueue.async {
                guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
                do {
                    try device.lockForConfiguration()
                    device.torchMode = enabled ? .on : .off
                    device.unlockForConfiguration()
                } catch {}
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmitCode,
                  let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let value = readable.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                return
            }
            didEmitCode = true
            sessionQueue.async { [weak self] in
                self?.session.stopRunning()
            }
            onCodeDetected(value)
        }
    }
}
