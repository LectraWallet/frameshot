import SwiftUI
import AVFoundation
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins
import Photos
import CoreMotion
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

    /// Upscales up to 4x (capped at 4K long edge), denoises, then detail-sharpens.
    static func autoEnhance(_ image: UIImage) -> UIImage {
        let base = normalized(image)
        guard let cg = base.cgImage else { return base }
        var ci = CIImage(cgImage: cg)
        let longEdge = max(ci.extent.width, ci.extent.height)
        if longEdge > 0, longEdge < 4096 {
            let target = min(longEdge * 4, 4096)
            let scaleFilter = CIFilter.lanczosScaleTransform()
            scaleFilter.inputImage = ci
            scaleFilter.scale = Float(target / longEdge)
            scaleFilter.aspectRatio = 1
            if let out = scaleFilter.outputImage { ci = out }
        }
        let denoise = CIFilter.noiseReduction()
        denoise.inputImage = ci
        denoise.noiseLevel = 0.015
        denoise.sharpness = 0.5
        if let out = denoise.outputImage { ci = out }
        let unsharp = CIFilter.unsharpMask()
        unsharp.inputImage = ci
        unsharp.radius = 2.5
        unsharp.intensity = 0.9
        if let out = unsharp.outputImage { ci = out }
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = ci
        sharpen.sharpness = 1.0
        if let out = sharpen.outputImage { ci = out }
        let color = CIFilter.colorControls()
        color.inputImage = ci
        color.contrast = 1.04
        color.saturation = 1.02
        if let out = color.outputImage { ci = out }
        guard let rendered = context.createCGImage(ci, from: ci.extent) else { return base }
        return UIImage(cgImage: rendered)
    }

    static func cropToAspect(_ image: UIImage, ratio: CGFloat) -> UIImage {
        guard let cg = image.cgImage, ratio > 0 else { return image }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let current = w / h
        var rect = CGRect(x: 0, y: 0, width: w, height: h)
        if current > ratio {
            let nw = h * ratio
            rect = CGRect(x: (w - nw) / 2, y: 0, width: nw, height: h)
        } else {
            let nh = w / ratio
            rect = CGRect(x: 0, y: (h - nh) / 2, width: w, height: nh)
        }
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    static func applyStyle(_ image: UIImage, style: PhotoStyle, tone: Double, color: Double, palette: Double) -> UIImage {
        guard let cg = image.cgImage else { return image }
        var ci = CIImage(cgImage: cg)
        let intensity = Float(min(100, max(0, palette))) / 100
        switch style {
        case .standard:
            break
        case .amber:
            let t = CIFilter.temperatureAndTint()
            t.inputImage = ci
            t.neutral = CIVector(x: 6500, y: 0)
            t.targetNeutral = CIVector(x: 6500 - CGFloat(1200 * intensity), y: 0)
            if let out = t.outputImage { ci = out }
        case .cool:
            let t = CIFilter.temperatureAndTint()
            t.inputImage = ci
            t.neutral = CIVector(x: 6500, y: 0)
            t.targetNeutral = CIVector(x: 6500 + CGFloat(1200 * intensity), y: 0)
            if let out = t.outputImage { ci = out }
        case .vivid:
            let v = CIFilter.vibrance()
            v.inputImage = ci
            v.amount = 0.6 * intensity
            if let out = v.outputImage { ci = out }
        case .mono:
            let f = CIFilter.photoEffectMono()
            f.inputImage = ci
            if let out = f.outputImage { ci = out }
        }
        let ev = CIFilter.exposureAdjust()
        ev.inputImage = ci
        ev.ev = Float((tone - 50) / 50) * 0.5
        if let out = ev.outputImage { ci = out }
        let cc = CIFilter.colorControls()
        cc.inputImage = ci
        cc.saturation = 1 + Float((color - 50) / 50) * 0.5
        cc.contrast = 1 + Float((tone - 50) / 50) * 0.15
        if let out = cc.outputImage { ci = out }
        guard let rendered = context.createCGImage(ci, from: ci.extent) else { return image }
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
enum EditorTab: String, CaseIterable { case adjust = "Adjust", effects = "Effects", frames = "Frames" }
enum PhotoStyle: String, CaseIterable { case standard = "STANDARD", amber = "AMBER", cool = "COOL", vivid = "VIVID", mono = "MONO" }
enum AspectChoice: String, CaseIterable {
    case threeFour = "3:4", fourThree = "4:3", square = "1:1", nineSixteen = "9:16"
    var ratio: CGFloat {
        switch self {
        case .threeFour: return 3.0 / 4.0
        case .fourThree: return 4.0 / 3.0
        case .square: return 1
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}
enum FlashChoice: String, CaseIterable { case off = "Off", on = "On", auto = "Auto" }

// MARK: - Camera engine

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureFileOutputRecordingDelegate {
    @Published var subjectBox: CGRect? = nil
    @Published var subjectLabel: String = "subject"
    @Published var guidance: String = "Point at a subject."
    @Published var isReady: Bool = false
    @Published var captured: UIImage? = nil
    @Published var isProcessing: Bool = false
    @Published var permissionDenied: Bool = false
    @Published var zoom: Double = 1
    @Published var flash: FlashChoice = .off
    @Published var livePhoto: Bool = false
    @Published var aspect: AspectChoice = .threeFour
    @Published var timerSeconds: Int = 0
    @Published var countdown: Int = 0
    @Published var exposureBias: Float = 0
    @Published var style: PhotoStyle = .standard
    @Published var tone: Double = 20
    @Published var colorAmount: Double = 20
    @Published var palette: Double = 100
    @Published var depthEnabled: Bool = false
    @Published var nightMode: Bool = true
    @Published var resolutionMP: Int = 24
    @Published var focusPoint: CGPoint? = nil
    @Published var rollDegrees: Double = 0
    @Published var videoMode: Bool = false
    @Published var isRecording: Bool = false
    @Published var recordingSeconds: Int = 0
    private let movieOutput = AVCaptureMovieFileOutput()
    private var recordTimer: Timer? = nil
    private let motion = CMMotionManager()

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "frameshot.session")
    private let analysisQueue = DispatchQueue(label: "frameshot.analysis")
    private var device: AVCaptureDevice?
    private var lastAnalysis = Date.distantPast
    private var smoothedBox: CGRect? = nil
    private var switchCandidate: CGRect? = nil
    private var switchCount: Int = 0
    private var pendingLabel: String = ""
    private var pendingLabelCount: Int = 0
    private var cycle: Int = 0
    private var missCount: Int = 0
    private var requestedZoom: Double = 1
    private var appliedZoom: Double = 1

    func start() {
        if motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 0.05
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                guard let g = data?.gravity else { return }
                self?.rollDegrees = atan2(g.x, g.y) * 180 / .pi
            }
        }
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
                do {
                    try cam.lockForConfiguration()
                    if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
                    if cam.isExposureModeSupported(.continuousAutoExposure) { cam.exposureMode = .continuousAutoExposure }
                    if cam.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { cam.whiteBalanceMode = .continuousAutoWhiteBalance }
                    if cam.isLowLightBoostSupported { cam.automaticallyEnablesLowLightBoostWhenAvailable = self.nightMode }
                    cam.unlockForConfiguration()
                } catch {}
            }
            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
            }
            if self.session.canAddOutput(self.movieOutput) {
                self.session.addOutput(self.movieOutput)
            }
            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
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

    func applyExposure() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(self.exposureBias, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func applyNightMode() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device, device.isLowLightBoostSupported else { return }
            do {
                try device.lockForConfiguration()
                device.automaticallyEnablesLowLightBoostWhenAvailable = self.nightMode
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func focus(atViewPoint point: CGPoint) {
        focusPoint = point
        let devicePoint = CGPoint(x: point.y, y: 1 - point.x)
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                }
                device.unlockForConfiguration()
            } catch {}
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.focusPoint == point { self?.focusPoint = nil }
        }
    }

    func toggleRecording() {
        if isRecording {
            movieOutput.stopRecording()
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        movieOutput.startRecording(to: url, recordingDelegate: self)
        isRecording = true
        recordingSeconds = 0
        recordTimer?.invalidate()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.recordingSeconds += 1
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { [weak self] in
            self?.isRecording = false
            self?.recordTimer?.invalidate()
            self?.recordTimer = nil
        }
        guard error == nil else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outputFileURL)
            }, completionHandler: nil)
        }
    }

    func capture() {
        if videoMode { toggleRecording(); return }
        if timerSeconds > 0, countdown == 0 {
            countdown = timerSeconds
            tickCountdown()
            return
        }
        performCapture()
    }

    private func tickCountdown() {
        if countdown <= 0 { performCapture(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.countdown -= 1
            if self.countdown <= 0 { self.performCapture() } else { self.tickCountdown() }
        }
    }

    private func performCapture() {
        guard !isProcessing else { return }
        isProcessing = true
        let settings = AVCapturePhotoSettings()
        if let device, device.hasFlash {
            switch flash {
            case .off: settings.flashMode = .off
            case .on: settings.flashMode = .on
            case .auto: settings.flashMode = .auto
            }
        }
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = livePhoto
            if livePhoto {
                settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            }
        }
        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = depthEnabled
            settings.isDepthDataDeliveryEnabled = depthEnabled
        }
        if let device {
            let dims = device.activeFormat.supportedMaxPhotoDimensions
            if !dims.isEmpty {
                let target = Double(resolutionMP) * 1_000_000
                let best = dims.min { abs(Double($0.width) * Double($0.height) - target) < abs(Double($1.width) * Double($1.height) - target) }
                if let best { photoOutput.maxPhotoDimensions = best }
            }
        }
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
            let cropped = ImageEnhancer.cropToAspect(working, ratio: self?.aspect.ratio ?? 0.75)
            let enhanced = ImageEnhancer.applyStyle(ImageEnhancer.autoEnhance(cropped), style: self?.style ?? .standard, tone: self?.tone ?? 20, color: self?.colorAmount ?? 20, palette: self?.palette ?? 100)
            DispatchQueue.main.async {
                self?.captured = enhanced
                self?.isProcessing = false
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastAnalysis) > 0.06,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysis = now
        cycle += 1
        // Downscale for speed: Vision runs far faster on a small frame.
        let full = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = 384 / max(full.extent.width, 1)
        let small = full.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let faces = VNDetectFaceRectanglesRequest()
        let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
        var requests: [VNRequest] = [faces, objects]
        let classify = VNClassifyImageRequest()
        let animals = VNRecognizeAnimalsRequest()
        let humans = VNDetectHumanRectanglesRequest()
        if cycle % 3 == 0 { requests += [classify, animals, humans] }
        let handler = VNImageRequestHandler(ciImage: small, orientation: .right, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            return
        }
        func flip(_ b: CGRect) -> CGRect { CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height) }
        func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let inter = a.intersection(b)
            guard !inter.isNull else { return 0 }
            let union = a.width * a.height + b.width * b.height - inter.width * inter.height
            return union > 0 ? (inter.width * inter.height) / union : 0
        }
        var candidate: CGRect? = nil
        var label = subjectLabel
        if let face = faces.results?.first {
            candidate = flip(face.boundingBox)
            label = "person"
        } else if cycle % 3 == 0, let human = humans.results?.first {
            candidate = flip(human.boundingBox)
            label = "person"
        } else if cycle % 3 == 0, let animal = animals.results?.first, let top = animal.labels.first {
            candidate = flip(animal.boundingBox)
            label = top.identifier.lowercased()
        } else if let salient = objects.results?.first, let object = salient.salientObjects?.first {
            candidate = flip(object.boundingBox)
        }
        if cycle % 3 == 0, label == subjectLabel || label == "subject" {
            if let top = classify.results?.first(where: { $0.confidence > 0.08 }) {
                label = top.identifier.replacingOccurrences(of: "_", with: " ").lowercased()
            }
        }
        // Label hysteresis: only switch after 3 agreeing reads.
        if label != subjectLabel {
            if label == pendingLabel { pendingLabelCount += 1 } else { pendingLabel = label; pendingLabelCount = 1 }
            if pendingLabelCount < 3 { label = subjectLabel }
        } else {
            pendingLabelCount = 0
        }
        // Box stabilization: lock on, ignore jitter, require persistence to switch.
        var finalBox: CGRect? = smoothedBox
        if let cand = candidate {
            missCount = 0
            if let current = smoothedBox {
                if iou(cand, current) > 0.25 {
                    switchCount = 0
                    let f: CGFloat = 0.3
                    let moved = CGRect(
                        x: current.minX + (cand.minX - current.minX) * f,
                        y: current.minY + (cand.minY - current.minY) * f,
                        width: current.width + (cand.width - current.width) * f,
                        height: current.height + (cand.height - current.height) * f)
                    let dead: CGFloat = 0.008
                    if abs(moved.minX - current.minX) > dead || abs(moved.minY - current.minY) > dead ||
                       abs(moved.width - current.width) > dead || abs(moved.height - current.height) > dead {
                        finalBox = moved
                    }
                } else {
                    if let sc = switchCandidate, iou(cand, sc) > 0.3 { switchCount += 1 } else { switchCandidate = cand; switchCount = 1 }
                    if switchCount >= 3 {
                        finalBox = cand
                        switchCount = 0
                        switchCandidate = nil
                    }
                }
            } else {
                finalBox = cand
            }
            smoothedBox = finalBox
        } else {
            missCount += 1
            if missCount > 8 {
                smoothedBox = nil
                finalBox = nil
            }
        }
        let publishBox = finalBox
        let publishLabel = label
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.subjectBox = publishBox
            self.subjectLabel = publishLabel
            self.updateGuidance(box: publishBox)
        }
        if let publishBox {
            let center = CGPoint(x: publishBox.midX, y: publishBox.midY)
            let devicePoint = CGPoint(x: center.y, y: 1 - center.x)
            sessionQueue.async { [weak self] in
                guard let self, let device = self.device else { return }
                do {
                    try device.lockForConfiguration()
                    if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = devicePoint }
                    if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = devicePoint }
                    device.unlockForConfiguration()
                } catch {}
            }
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
            guidance = "Move closer to the \(subjectLabel)."
            isReady = false
        } else if abs(box.midX - 0.5) > 0.18 {
            guidance = box.midX < 0.5 ? "Shift right to center the \(subjectLabel)." : "Shift left to center the \(subjectLabel)."
            isReady = false
        } else if abs(box.midY - 0.5) > 0.22 {
            guidance = box.midY < 0.5 ? "Tilt down a little." : "Tilt up a little."
            isReady = false
        } else {
            guidance = "Capture the \(subjectLabel)."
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
    @State private var showControls = false
    @State private var showStyles = false
    @State private var pinchBaseZoom: Double = 1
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
                Text(camera.aspect.rawValue).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial).foregroundColor(.white).clipShape(Capsule())
                Spacer()
                Button {
                    showControls = true
                } label: {
                    Image(systemName: "chevron.up").font(.caption.bold()).foregroundColor(.white)
                        .padding(8).background(.ultraThinMaterial).clipShape(Circle())
                }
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
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay { Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1) }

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

            HStack(spacing: 24) {
                Button("PHOTO") { camera.videoMode = false }
                    .font(.caption.bold())
                    .foregroundColor(camera.videoMode ? .white.opacity(0.6) : .yellow)
                Button("VIDEO") { camera.videoMode = true }
                    .font(.caption.bold())
                    .foregroundColor(camera.videoMode ? .yellow : .white.opacity(0.6))
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())

            if camera.isRecording {
                Text(String(format: "%d:%02d", camera.recordingSeconds / 60, camera.recordingSeconds % 60))
                    .font(.subheadline.bold()).foregroundColor(.red)
            }

            Button {
                camera.capture()
            } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 74, height: 74)
                    if camera.videoMode {
                        RoundedRectangle(cornerRadius: camera.isRecording ? 8 : 30)
                            .fill(Color.red)
                            .frame(width: camera.isRecording ? 30 : 56, height: camera.isRecording ? 30 : 56)
                    } else {
                        Circle().fill(Color.white).frame(width: 60, height: 60)
                    }
                }
            }
            .disabled(camera.isProcessing && !camera.videoMode)
            .padding(.bottom, 10)
        }
        .sheet(isPresented: $showControls) {
            ControlPanel(camera: camera) { showControls = false; showStyles = true }
                .presentationDetents([.height(430)])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showStyles) {
            StylesView(camera: camera)
                .presentationDetents([.height(320)])
                .presentationBackground(.ultraThinMaterial)
        }
        .overlay {
            if camera.countdown > 0 {
                Text("\(camera.countdown)").font(.system(size: 90, weight: .bold)).foregroundColor(.white)
            }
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
            centerGuides
            if let box = camera.subjectBox {
                GeometryReader { geo in
                    let w = geo.size.width, h = geo.size.height
                    let rect = CGRect(x: box.minX * w, y: box.minY * h, width: box.width * w, height: box.height * h)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .animation(.easeOut(duration: 0.15), value: rect)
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
        .aspectRatio(camera.aspect.ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { value in
                        let point = CGPoint(x: value.location.x / geo.size.width, y: value.location.y / geo.size.height)
                        camera.focus(atViewPoint: point)
                    })
                    .simultaneousGesture(MagnificationGesture()
                        .onChanged { value in
                            camera.setZoom(min(20, max(0.5, pinchBaseZoom * value)))
                        }
                        .onEnded { _ in pinchBaseZoom = camera.zoom })
                if let fp = camera.focusPoint {
                    Image(systemName: "plus").font(.title2.bold()).foregroundColor(.yellow)
                        .position(x: fp.x * geo.size.width, y: fp.y * geo.size.height)
                }
            }
        }
    }

    private var centerGuides: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let box = camera.subjectBox
            let xAligned = box.map { abs($0.midX - 0.5) < 0.03 } ?? false
            let yAligned = box.map { abs($0.midY - 0.5) < 0.03 } ?? false
            let level = abs(camera.rollDegrees) < 1.5 || abs(abs(camera.rollDegrees) - 180) < 1.5
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: w / 2, y: 0))
                    path.addLine(to: CGPoint(x: w / 2, y: h))
                }
                .stroke(xAligned ? Color.green : Color.white.opacity(0.5), style: StrokeStyle(lineWidth: xAligned ? 2 : 1, dash: xAligned ? [] : [6, 6]))
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h / 2))
                    path.addLine(to: CGPoint(x: w, y: h / 2))
                }
                .stroke(yAligned ? Color.green : Color.white.opacity(0.5), style: StrokeStyle(lineWidth: yAligned ? 2 : 1, dash: yAligned ? [] : [6, 6]))
                if let box, !camera.isReady {
                    Path { path in
                        path.move(to: CGPoint(x: box.midX * w, y: box.midY * h))
                        path.addLine(to: CGPoint(x: w / 2, y: h / 2))
                    }
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                }
                Rectangle()
                    .fill(level ? Color.green : Color.white.opacity(0.8))
                    .frame(width: 120, height: 2)
                    .rotationEffect(.degrees(camera.rollDegrees))
                    .position(x: w / 2, y: h / 2)
            }
        }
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
    @State private var tab: EditorTab = .adjust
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
        .onChange(of: frame) { _ in refresh() }
        .onChange(of: brightness) { _ in refresh() }
        .onChange(of: contrast) { _ in refresh() }
        .onChange(of: saturation) { _ in refresh() }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .adjust:
            VStack(spacing: 8) {
                sliderRow("Brightness", value: $brightness, range: -0.3...0.3)
                sliderRow("Contrast", value: $contrast, range: 0.7...1.3)
                sliderRow("Saturation", value: $saturation, range: 0.5...1.5)
            }
            .padding(.horizontal, 24)
        case .effects:
            VStack(spacing: 8) {
                Text("AI Upscale applied").font(.subheadline.bold()).foregroundColor(.green)
                Text("Upscaled up to 4K with detail sharpening.").font(.caption).foregroundColor(.white.opacity(0.7))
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
        let f = frame
        let b = Float(brightness), c = Float(contrast), s = Float(saturation)
        DispatchQueue.global(qos: .userInitiated).async {
            let styled = ImageEnhancer.applyLook(base, look: .clean, brightness: b, contrast: c, saturation: s)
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


struct ControlPanel: View {
    @ObservedObject var camera: CameraManager
    let openStyles: () -> Void
    @State private var showExposure = false

    var body: some View {
        VStack(spacing: 22) {
            Capsule().fill(Color.white.opacity(0.4)).frame(width: 44, height: 5).padding(.top, 10)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 22) {
                control("bolt.slash.fill", "FLASH", camera.flash.rawValue) {
                    camera.flash = camera.flash == .off ? .on : (camera.flash == .on ? .auto : .off)
                }
                control("livephoto.slash", "LIVE", camera.livePhoto ? "On" : "Off") { camera.livePhoto.toggle() }
                control("aspectratio", "ASPECT", camera.aspect.rawValue) {
                    let all = AspectChoice.allCases
                    let idx = all.firstIndex(of: camera.aspect) ?? 0
                    camera.aspect = all[(idx + 1) % all.count]
                }
                control("timer", "TIMER", camera.timerSeconds == 0 ? "Off" : "\(camera.timerSeconds)s") {
                    camera.timerSeconds = camera.timerSeconds == 0 ? 3 : (camera.timerSeconds == 3 ? 10 : 0)
                }
                control("plusminus", "EXPOSURE", String(format: "%.1f", camera.exposureBias)) { showExposure.toggle() }
                control("circle.grid.3x3.fill", "STYLES", camera.style.rawValue) { openStyles() }
                control("f.cursive", "DEPTH", camera.depthEnabled ? "On" : "Off") { camera.depthEnabled.toggle() }
                control("moon.fill", "NIGHT MODE", camera.nightMode ? "Auto" : "Off") {
                    camera.nightMode.toggle()
                    camera.applyNightMode()
                }
                control("photo", "RESOLUTION", "JPEG \(camera.resolutionMP)") {
                    camera.resolutionMP = camera.resolutionMP == 12 ? 24 : (camera.resolutionMP == 24 ? 48 : 12)
                }
            }
            if showExposure {
                HStack {
                    Text("Exposure").font(.caption).foregroundColor(.white)
                    Slider(value: Binding(get: { Double(camera.exposureBias) }, set: { camera.exposureBias = Float($0); camera.applyExposure() }), in: -2...2)
                        .tint(.yellow)
                }
                .padding(.horizontal, 24)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private func control(_ icon: String, _ title: String, _ value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.12)).frame(width: 72, height: 72)
                    Image(systemName: icon).font(.title3).foregroundColor(.white)
                }
                Text(title).font(.caption2.bold()).foregroundColor(.white)
                Text(value).font(.caption2).foregroundColor(.yellow)
            }
        }
    }
}

struct StylesView: View {
    @ObservedObject var camera: CameraManager
    @State private var customize = false

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button {
                    customize = false
                } label: {
                    Image(systemName: "chevron.left").foregroundColor(.white)
                        .padding(8).background(Color.white.opacity(0.12)).clipShape(Circle())
                }
                Spacer()
                Text(camera.style.rawValue).font(.subheadline.bold()).foregroundColor(.white)
                Spacer()
                Color.clear.frame(width: 32, height: 32)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            if customize {
                VStack(spacing: 12) {
                    HStack(spacing: 18) {
                        Text("TONE \(Int(camera.tone))").font(.caption.bold()).foregroundColor(.white)
                        Text("COLOR \(Int(camera.colorAmount))").font(.caption.bold()).foregroundColor(.white)
                        Text("PALETTE \(Int(camera.palette))").font(.caption.bold()).foregroundColor(.white)
                    }
                    sliderRow("Tone", value: $camera.tone)
                    sliderRow("Color", value: $camera.colorAmount)
                    sliderRow("Palette", value: $camera.palette)
                }
                .padding(.horizontal, 24)
            } else {
                HStack(spacing: 12) {
                    ForEach(PhotoStyle.allCases, id: \.self) { style in
                        Button {
                            camera.style = style
                        } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(swatch(style))
                                    .frame(width: 58, height: 58)
                                    .overlay {
                                        if camera.style == style {
                                            RoundedRectangle(cornerRadius: 12).stroke(Color.white, lineWidth: 2)
                                        }
                                    }
                                Text(style.rawValue).font(.caption2.bold()).foregroundColor(.white)
                            }
                        }
                    }
                }
                Button("CUSTOMIZE") { customize = true }
                    .font(.caption.bold()).foregroundColor(.white)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Color.white.opacity(0.15)).clipShape(Capsule())
            }
            Spacer()
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundColor(.white).frame(width: 70, alignment: .leading)
            Slider(value: value, in: 0...100).tint(.yellow)
        }
    }

    private func swatch(_ style: PhotoStyle) -> LinearGradient {
        switch style {
        case .standard: return LinearGradient(colors: [.gray, .white], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .amber: return LinearGradient(colors: [.orange, .brown], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .cool: return LinearGradient(colors: [.blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .vivid: return LinearGradient(colors: [.pink, .green], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .mono: return LinearGradient(colors: [.black, .gray], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}
