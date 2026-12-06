import SwiftUI
import AVFoundation
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins
import Photos
import UIKit

// MARK: - Image enhancement (auto AI-style upscale + cleanup)

enum ImageEnhancer {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func normalized(_ image: UIImage, maxLongEdge: CGFloat = 4096) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let longEdge = max(size.width, size.height)
        let scale = min(1.0, maxLongEdge / longEdge)
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    static func centerCrop(_ image: UIImage, keepFraction: CGFloat) -> UIImage {
        let f = min(1.0, max(0.05, keepFraction))
        guard f < 0.999, let cg = image.cgImage else { return image }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let rect = CGRect(x: (w - w * f) / 2, y: (h - h * f) / 2, width: w * f, height: h * f)
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    /// Upscales up to 2x (capped at 4K long edge), denoises and sharpens.
    static func autoEnhance(_ image: UIImage) -> UIImage {
        let base = normalized(image)
        guard let cg = base.cgImage else { return base }
        var ci = CIImage(cgImage: cg)
        let longEdge = max(ci.extent.width, ci.extent.height)
        if longEdge > 0, longEdge < 4096 {
            let target = min(longEdge * 2, 4096)
            let scaleFilter = CIFilter.lanczosScaleTransform()
            scaleFilter.inputImage = ci
            scaleFilter.scale = Float(target / longEdge)
            scaleFilter.aspectRatio = 1
            if let out = scaleFilter.outputImage { ci = out }
        }
        let denoise = CIFilter.noiseReduction()
        denoise.inputImage = ci
        denoise.noiseLevel = 0.02
        denoise.sharpness = 0.4
        if let out = denoise.outputImage { ci = out }
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = ci
        sharpen.sharpness = 0.6
        if let out = sharpen.outputImage { ci = out }
        let color = CIFilter.colorControls()
        color.inputImage = ci
        color.saturation = 1.05
        color.contrast = 1.03
        if let out = color.outputImage { ci = out }
        guard let rendered = context.createCGImage(ci, from: ci.extent) else { return base }
        return UIImage(cgImage: rendered)
    }

    static func applyLook(_ image: UIImage, look: Look, brightness: Float, contrast: Float, saturation: Float) -> UIImage {
        guard let cg = image.cgImage else { return image }
        var ci = CIImage(cgImage: cg)
        switch look {
        case .clean: break
        case .harbor:
            let f = CIFilter.photoEffectProcess(); f.inputImage = ci
            if let out = f.outputImage { ci = out }
        case .dusk:
            let f = CIFilter.photoEffectInstant(); f.inputImage = ci
            if let out = f.outputImage { ci = out }
        case .press:
            let f = CIFilter.photoEffectMono(); f.inputImage = ci
            if let out = f.outputImage { ci = out }
        case .album:
            let f = CIFilter.photoEffectFade(); f.inputImage = ci
            if let out = f.outputImage { ci = out }
        }
        let color = CIFilter.colorControls()
        color.inputImage = ci
        color.brightness = brightness
        color.contrast = contrast
        color.saturation = saturation
        if let out = color.outputImage { ci = out }
        guard let rendered = context.createCGImage(ci, from: ci.extent) else { return image }
        return UIImage(cgImage: rendered)
    }

    static func applyFrame(_ image: UIImage, frame: FrameStyle) -> UIImage {
        guard frame != .none else { return image }
        let border = max(image.size.width, image.size.height) * 0.04
        let canvas = CGSize(width: image.size.width + border * 2, height: image.size.height + border * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
            (frame == .white ? UIColor.white : UIColor.black).setFill()
            ctx.fill(CGRect(origin: .zero, size: canvas))
            image.draw(in: CGRect(x: border, y: border, width: image.size.width, height: image.size.height))
        }
    }
}

enum Look: String, CaseIterable { case clean = "CLEAN", harbor = "HARBOR", dusk = "DUSK", press = "PRESS", album = "ALBUM" }
enum FrameStyle: String, CaseIterable { case none = "None", white = "White", black = "Black" }
enum EditorTab: String, CaseIterable { case looks = "Looks", adjust = "Adjust", effects = "Effects", frames = "Frames" }

// MARK: - Camera engine

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var subjectBox: CGRect? = nil
    @Published var subjectLabel: String = "subject"
    @Published var guidance: String = "Point at a subject."
    @Published var isReady: Bool = false
    @Published var captured: UIImage? = nil
    @Published var isProcessing: Bool = false
    @Published var permissionDenied: Bool = false
    @Published var zoom: Double = 1

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "frameshot.session")
    private let analysisQueue = DispatchQueue(label: "frameshot.analysis")
    private var device: AVCaptureDevice?
    private var lastAnalysis = Date.distantPast
    private var requestedZoom: Double = 1
    private var appliedZoom: Double = 1

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.configure() } else { self?.permissionDenied = true }
                }
            }
        default:
            permissionDenied = true
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            if self?.session.isRunning == true { self?.session.stopRunning() }
        }
    }

    private func configure() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
                mediaType: .video, position: .back)
            if let cam = discovery.devices.first,
               let input = try? AVCaptureDeviceInput(device: cam),
               self.session.canAddInput(input) {
                self.session.addInput(input)
                self.device = cam
            }
            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
            }
            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: self.analysisQueue)
            if self.session.canAddOutput(videoOutput) {
                self.session.addOutput(videoOutput)
            }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
            self.applyZoom(self.requestedZoom)
        }
    }

    func setZoom(_ value: Double) {
        requestedZoom = value
        zoom = value
        sessionQueue.async { [weak self] in self?.applyZoom(value) }
    }

    private func applyZoom(_ value: Double) {
        guard let device else { return }
        let minZ = Double(device.minAvailableVideoZoomFactor)
        let maxZ = Double(device.maxAvailableVideoZoomFactor)
        let target = min(max(value, minZ), maxZ)
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = CGFloat(target)
            device.unlockForConfiguration()
            appliedZoom = target
        } catch {
            appliedZoom = Double(device.videoZoomFactor)
        }
    }

    func capture() {
        guard !isProcessing else { return }
        isProcessing = true
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            DispatchQueue.main.async { [weak self] in self?.isProcessing = false }
            return
        }
        let requested = requestedZoom
        let applied = appliedZoom
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var working = image
            if requested > applied, applied > 0 {
                working = ImageEnhancer.centerCrop(working, keepFraction: CGFloat(applied / requested))
            }
            let enhanced = ImageEnhancer.autoEnhance(working)
            DispatchQueue.main.async {
                self?.captured = enhanced
                self?.isProcessing = false
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastAnalysis) > 0.35,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysis = now
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        do {
            try handler.perform([saliency, classify])
        } catch {
            return
        }
        var box: CGRect? = nil
        if let result = saliency.results?.first, let object = result.salientObjects?.first {
            let b = object.boundingBox
            box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        var label = "subject"
        if let top = classify.results?.first, top.confidence > 0.15 {
            label = top.identifier.replacingOccurrences(of: "_", with: " ").lowercased()
        }
        let finalBox = box
        let finalLabel = label
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.subjectBox = finalBox
            self.subjectLabel = finalLabel
            self.updateGuidance(box: finalBox)
        }
    }

    private func updateGuidance(box: CGRect?) {
        guard let box else {
            guidance = "Point at a subject."
            isReady = false
            return
        }
        let area = box.width * box.height
        if area < 0.04 {
            guidance = "Move closer or zoom in."
            isReady = false
        } else if abs(box.midX - 0.5) > 0.18 {
            guidance = box.midX < 0.5 ? "Shift right to center it." : "Shift left to center it."
            isReady = false
        } else if abs(box.midY - 0.5) > 0.22 {
            guidance = box.midY < 0.5 ? "Tilt down a little." : "Tilt up a little."
            isReady = false
        } else {
            guidance = "Capture it."
            isReady = true
        }
    }
}

// MARK: - Preview

final class PreviewView: UIView {
    var previewLayer: AVCaptureVideoPreviewLayer?
    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        view.previewLayer = layer
        return view
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer?.frame = uiView.bounds
    }
}

// MARK: - UI

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    private let zoomPresets: [Double] = [0.5, 1, 2, 4.5, 9, 20]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.permissionDenied {
                permissionView
            } else if let captured = camera.captured {
                EditorView(image: captured) { camera.captured = nil }
            } else {
                cameraScreen
            }
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }

    private var permissionView: some View {
        VStack(spacing: 16) {
            Text("Camera access is off.").foregroundColor(.white).font(.headline)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .foregroundColor(.yellow)
        }
    }

    private var cameraScreen: some View {
        VStack(spacing: 14) {
            HStack {
                Text("3:4").font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.15)).foregroundColor(.white).clipShape(Capsule())
                Spacer()
                Text("3/3").font(.caption.bold()).foregroundColor(.white.opacity(0.7))
            }
            .padding(.horizontal, 16)

            viewfinder
                .padding(.horizontal, 12)

            HStack(spacing: 10) {
                Text(camera.guidance).font(.subheadline).foregroundColor(.white)
                if camera.isReady {
                    Text("Ready ✓").font(.subheadline.bold()).foregroundColor(.green)
                }
            }
            .frame(height: 22)

            HStack(spacing: 18) {
                ForEach(zoomPresets, id: \.self) { preset in
                    Button {
                        camera.setZoom(preset)
                    } label: {
                        Text(preset == 0.5 ? ".5x" : (preset == 4.5 ? "4.5x" : "\(Int(preset))x"))
                            .font(.subheadline.bold())
                            .foregroundColor(camera.zoom == preset ? .yellow : .white)
                    }
                }
            }

            Button {
                camera.capture()
            } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 74, height: 74)
                    Circle().fill(Color.white).frame(width: 60, height: 60)
                }
            }
            .disabled(camera.isProcessing)
            .padding(.bottom, 10)
        }
        .overlay {
            if camera.isProcessing {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Enhancing…").foregroundColor(.white).font(.subheadline)
                }
                .padding(20)
                .background(Color.black.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: camera.session)
            gridOverlay
            if let box = camera.subjectBox {
                GeometryReader { geo in
                    let w = geo.size.width, h = geo.size.height
                    let rect = CGRect(x: box.minX * w, y: box.minY * h, width: box.width * w, height: box.height * h)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                        Text(camera.subjectLabel)
                            .font(.caption2.bold())
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.yellow).foregroundColor(.black)
                            .clipShape(Capsule())
                            .position(x: rect.minX + 44, y: max(12, rect.minY - 12))
                    }
                }
            }
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var gridOverlay: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            Path { path in
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3
                    let y = h * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 1)
        }
    }
}

struct EditorView: View {
    let image: UIImage
    let onDelete: () -> Void
    @State private var tab: EditorTab = .looks
    @State private var look: Look = .dusk
    @State private var frame: FrameStyle = .none
    @State private var brightness: Double = 0
    @State private var contrast: Double = 1
    @State private var saturation: Double = 1
    @State private var processed: UIImage? = nil
    @State private var saved = false

    var body: some View {
        VStack(spacing: 14) {
            Image(uiImage: processed ?? image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 12)

            HStack(spacing: 22) {
                ForEach(EditorTab.allCases, id: \.self) { item in
                    Button(item.rawValue) { tab = item }
                        .font(.subheadline.bold())
                        .foregroundColor(tab == item ? .yellow : .white.opacity(0.7))
                }
            }

            tabContent.frame(height: 120)

            HStack(spacing: 40) {
                Button("Delete", role: .destructive) { onDelete() }
                Button(saved ? "Saved ✓" : "Save") { save() }
                    .font(.headline)
                    .foregroundColor(.yellow)
            }
            .padding(.bottom, 10)
        }
        .onAppear { refresh() }
        .onChange(of: look) { _ in refresh() }
        .onChange(of: frame) { _ in refresh() }
        .onChange(of: brightness) { _ in refresh() }
        .onChange(of: contrast) { _ in refresh() }
        .onChange(of: saturation) { _ in refresh() }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .looks:
            HStack(spacing: 12) {
                ForEach(Look.allCases, id: \.self) { item in
                    Button(item.rawValue) { look = item }
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(look == item ? Color.yellow : Color.white.opacity(0.15))
                        .foregroundColor(look == item ? .black : .white)
                        .clipShape(Capsule())
                }
            }
        case .adjust:
            VStack(spacing: 8) {
                sliderRow("Brightness", value: $brightness, range: -0.3...0.3)
                sliderRow("Contrast", value: $contrast, range: 0.7...1.3)
                sliderRow("Saturation", value: $saturation, range: 0.5...1.5)
            }
            .padding(.horizontal, 24)
        case .effects:
            VStack(spacing: 8) {
                Text("Auto AI Upscale applied").font(.subheadline.bold()).foregroundColor(.green)
                Text("Sharpened and upscaled up to 4K on capture.").font(.caption).foregroundColor(.white.opacity(0.7))
                Button("Re-enhance") {
                    processed = ImageEnhancer.autoEnhance(processed ?? image)
                }
                .foregroundColor(.yellow)
            }
        case .frames:
            HStack(spacing: 12) {
                ForEach(FrameStyle.allCases, id: \.self) { item in
                    Button(item.rawValue) { frame = item }
                        .font(.caption.bold())
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(frame == item ? Color.yellow : Color.white.opacity(0.15))
                        .foregroundColor(frame == item ? .black : .white)
                        .clipShape(Capsule())
                }
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundColor(.white).frame(width: 90, alignment: .leading)
            Slider(value: value, in: range).tint(.yellow)
        }
    }

    private func refresh() {
        let base = image
        let l = look, f = frame
        let b = Float(brightness), c = Float(contrast), s = Float(saturation)
        DispatchQueue.global(qos: .userInitiated).async {
            let styled = ImageEnhancer.applyLook(base, look: l, brightness: b, contrast: c, saturation: s)
            let framed = ImageEnhancer.applyFrame(styled, frame: f)
            DispatchQueue.main.async { processed = framed }
        }
    }

    private func save() {
        let toSave = processed ?? image
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: toSave)
            } completionHandler: { success, _ in
                if success { DispatchQueue.main.async { saved = true } }
            }
        }
    }
}
