import AVFoundation
import Metal
import Photos
import SwiftUI
import UIKit

enum LogProfile: Int, CaseIterable, Identifiable {
    case applelog, applelog2, slog3, vlog, logc4, log3g10, bmdgen5, flog2, nlog, davinci, acescct, hlg
    var id: Int { rawValue }
    var name: String {
        ["Apple Log / Rec.2020",
         "Apple Log 2 / Apple Wide Gamut",
         "S-Log3 / S-Gamut3.Cine",
         "V-Log / V-Gamut",
         "ARRI LogC4 / ARRI Wide Gamut 4",
         "RED Log3G10 / REDWideGamutRGB",
         "Blackmagic Film Gen 5 / BMD Wide Gamut Gen 5",
         "F-Log2 / F-Gamut (Rec.2020)",
         "N-Log / Rec.2020",
         "DaVinci Intermediate / DaVinci Wide Gamut",
         "ACEScct / ACES AP1",
         "HLG / Rec.2020 (no log)"][rawValue]
    }
    var shortName: String {
        ["A-LOG", "A-LOG2", "S-LOG3", "V-LOG", "LOGC4", "LOG3G10", "BMD G5", "F-LOG2", "N-LOG", "DWG/DI", "ACESCCT", "HLG"][rawValue]
    }
    var detail: String {
        rawValue == 11
            ? "Plain HLG, not log. Grade with an HLG/Rec.2020 input."
            : "In your grading software, set the input gamut and gamma to the same names as above."
    }
}

enum LensChoice: Int, CaseIterable, Identifiable {
    case ultra, wide, tele
    var id: Int { rawValue }
    var name: String { ["0.5x", "1x", "2.5x"][rawValue] }
    var type: AVCaptureDevice.DeviceType {
        [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera][rawValue]
    }
}

enum GateChoice: Int, CaseIterable, Identifiable {
    case open, uhd, hd
    var id: Int { rawValue }
    var name: String { ["Open gate 4:3", "4K 16:9", "1080p 16:9"][rawValue] }
    var shortName: String { ["OG", "4K", "HD"][rawValue] }
}

enum CaptureMode: Int, CaseIterable, Identifiable {
    case video, raw
    var id: Int { rawValue }
    var name: String { ["VIDEO", "RAW"][rawValue] }
}

struct Subject: Identifiable {
    let id: Int
    let rect: CGRect
}

final class CameraModel: NSObject, ObservableObject,
    AVCaptureAudioDataOutputSampleBufferDelegate,
    AVCaptureMetadataOutputObjectsDelegate,
    AVCaptureDataOutputSynchronizerDelegate,
    AVCapturePhotoCaptureDelegate {

    let session = AVCaptureSession()
    let monitor = MonitorRenderer()
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    private let q = DispatchQueue(label: "logcam.capture")
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private let metaOut = AVCaptureMetadataOutput()
    private let depthOut = AVCaptureDepthDataOutput()
    private let photoOut = AVCapturePhotoOutput()
    private var probeRunning = false
    private var probeSent = 0
    private var probeDone = 0
    private var probeFail = 0
    private var probeStart = Date()
    private var probeLines: [String] = []
    private var probeFmt: OSType = 0
    private var probeInfoLogged = false
    private var probeStage = 0
    private var probeLabel = ""
    private var probeBurstTarget = 24
    private var probeBurstStart = Date()
    private let rawEngine = RawEngine()
    private var rawLoopOn = false
    private var rawInFlight = 0
    private var rawFmt: OSType = 0
    private var rawT0: CMTime?
    private var rawLastIdx = -1
    private var rawErrors = 0
    private var rawCount = 0
    private var rawRateStart = Date()
    private var rawFrameCounter = 0
    private let depthProc = DepthProcessor()
    private var sync: AVCaptureDataOutputSynchronizer?
    private var videoInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var lidarActive = false
    private var recorder: LogRecorder?
    private var recording = false
    private var blurPoint = CGPoint(x: 0.5, y: 0.5)
    private var lastFocusTime = Date.distantPast
    private var frameCount = 0
    private var tickCount = 0
    private var recStart: Date?

    private var liveProfile: Int32 = 0
    private var liveGain: Float = 1
    private var liveMonitor: Int32 = 2
    private var liveOverlays: Int32 = 0

    @Published var isRecording = false
    @Published var recSeconds: Double = 0
    @Published var status = ""
    @Published var dimsText = ""
    @Published var aspect: CGFloat = 16.0 / 9.0
    @Published var freeGB: Double = 0
    @Published var battery = 0
    @Published var histogram: [Float] = [Float](repeating: 0, count: 64)

    @Published var profile: LogProfile = .applelog { didSet { liveProfile = Int32(profile.rawValue) } }
    @Published var evOffset: Float = 0 { didSet { liveGain = pow(2, evOffset) } }
    @Published var gate: GateChoice = .open {
        didSet {
            if cinematicBlur && gate == .uhd { gate = .hd; return }
            applyFormat()
        }
    }
    @Published var fps = 24 { didSet { applyFormat() } }
    @Published var quality = 1
    @Published var tenBitOnly = false { didSet { applyFormat() } }
    @Published var sourceText = ""
    @Published var captureMode: CaptureMode = .video { didSet { applyMode() } }
    @Published var rawRate: Double = 0
    @Published var diagText = ""
    @Published var rawText = ""
    @Published var lens: LensChoice = .wide { didSet { applyLens() } }

    @Published var manualExposure = false { didSet { applyExposure() } }
    @Published var iso: Float = 100 { didSet { applyExposure() } }
    @Published var shutter: Double = 48 { didSet { applyExposure() } }
    @Published var wbAuto = true { didSet { applyWB() } }
    @Published var kelvin: Float = 5600 { didSet { applyWB() } }
    @Published var tint: Float = 0 { didSet { applyWB() } }
    @Published var manualFocus = false { didSet { applyFocus() } }
    @Published var lensPos: Float = 0.5 { didSet { applyFocus() } }

    @Published var monitorMode: MonitorMode = .rec709 { didSet { liveMonitor = Int32(monitorMode.rawValue) } }
    @Published var lutName = "None"

    var rawFpsOptions: [Int] {
        supports10BitHLG ? [12, 15, 24, 30] : [12, 15, 24]
    }
    @Published var lutNames: [String] = []
    @Published var showZebra = false { didSet { updateOverlays() } }
    @Published var showPeaking = false { didSet { updateOverlays() } }
    @Published var showHistogram = true
    @Published var showGrid = false

    @Published var cinematic = false { didSet { applyCinematic() } }
    @Published var subjects: [Subject] = []
    @Published var selectedSubject: Int?
    @Published var autoPick = true
    @Published var cinematicBlur = false { didSet { applyBlur() } }
    @Published var aperture: Float = 2.8

    @Published var supports10BitHLG = false
    @Published var deviceModel = ""

    override init() {
        super.init()
        liveProfile = Int32(profile.rawValue)
        detectDeviceCapabilities()
    }

    private func detectDeviceCapabilities() {
        var sys = utsname()
        uname(&sys)
        deviceModel = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        // iPhone 13 Pro (iPhone14,2/3/5/6) and later support 10-bit HLG
        let proModels13 = ["iPhone14,2", "iPhone14,3", "iPhone14,5", "iPhone14,6", // 13 Pro/Max
                           "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5", // 14 Pro/Max
                           "iPhone16,1", "iPhone16,2", "iPhone16,3", "iPhone16,4"]  // 15 Pro/Max
        supports10BitHLG = proModels13.contains(deviceModel) || deviceModel.hasPrefix("iPhone17,") || deviceModel.hasPrefix("iPhone18,")
        if !supports10BitHLG {
            tenBitOnly = false
            fps = 24 // safer default for RAW on older devices
        }
    }

    func start() {
        refreshLUTs()
        if let saved = UserDefaults.standard.string(forKey: "lut"), lutNames.contains(saved) {
            selectLUT(saved, activate: false)
        }
        startTimer()
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.q.async { self.configure() }
            }
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
    }

    private func startTimer() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        tick()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        tickCount += 1
        if isRecording, let s = recStart { recSeconds = Date().timeIntervalSince(s) }
        if tickCount % 6 == 1 {
            let url = URL(fileURLWithPath: NSHomeDirectory())
            if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let c = v.volumeAvailableCapacityForImportantUsage {
                freeGB = Double(c) / 1_000_000_000
            }
            battery = Int(max(UIDevice.current.batteryLevel, 0) * 100)
        }
    }

    func timecode() -> String {
        let t = Int(recSeconds)
        let f = Int((recSeconds - Double(t)) * Double(max(fps, 1)))
        return String(format: "%02d:%02d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60, f)
    }

    private func updateOverlays() {
        var v: Int32 = 0
        if showZebra { v |= 1 }
        if showPeaking { v |= 2 }
        liveOverlays = v
    }

    private func configure() {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let vin = try? AVCaptureDeviceInput(device: dev) else { return }
        device = dev
        session.beginConfiguration()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.sessionPreset = .inputPriority
        if session.canAddInput(vin) { session.addInput(vin); videoInput = vin }
        if let mic = AVCaptureDevice.default(for: .audio),
           let ain = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(ain) { session.addInput(ain) }
        videoOut.alwaysDiscardsLateVideoFrames = true
        audioOut.setSampleBufferDelegate(self, queue: q)
        if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
        if session.canAddOutput(photoOut) { session.addOutput(photoOut) }
        if session.canAddOutput(metaOut) {
            session.addOutput(metaOut)
            metaOut.setMetadataObjectsDelegate(self, queue: .main)
            if metaOut.availableMetadataObjectTypes.contains(.face) {
                metaOut.metadataObjectTypes = [.face]
            }
        }
        session.commitConfiguration()
        applyFormatNow()
        makeSynchronizer()
        session.startRunning()
        fixPreview()
    }

    private func fixPreview() {
        DispatchQueue.main.async {
            if let c = self.previewLayer?.connection, c.isVideoRotationAngleSupported(0) {
                c.videoRotationAngle = 0
            }
        }
    }

    private func makeSynchronizer() {
        let outs: [AVCaptureOutput] = lidarActive ? [videoOut, depthOut] : [videoOut]
        let s = AVCaptureDataOutputSynchronizer(dataOutputs: outs)
        s.setDelegate(self, queue: q)
        sync = s
    }

    private func applyLens() {
        if captureMode == .raw {
            status = "Switch to VIDEO mode to change lens"
            return
        }
        if cinematicBlur {
            status = "Lens is fixed to 1x while cinematic blur is on"
            return
        }
        q.async { self.switchDevice() }
    }

    private func applyBlur() {
        if cinematicBlur && captureMode == .raw {
            cinematicBlur = false
            status = "Cinematic blur needs VIDEO mode"
            return
        }
        if cinematicBlur {
            if gate == .uhd { gate = .hd }
            if fps == 60 { fps = 30 }
            if !cinematic { cinematic = true }
        }
        depthProc.reset()
        q.async { self.switchDevice() }
    }

    private func desiredType() -> AVCaptureDevice.DeviceType {
        cinematicBlur ? .builtInLiDARDepthCamera : lens.type
    }

    @discardableResult
    private func performSwitch(to type: AVCaptureDevice.DeviceType) -> Bool {
        guard let newDev = AVCaptureDevice.default(type, for: .video, position: .back),
              let newIn = try? AVCaptureDeviceInput(device: newDev) else { return false }
        let lidar = type == .builtInLiDARDepthCamera
        sync = nil
        session.beginConfiguration()
        if let old = videoInput { session.removeInput(old) }
        if session.canAddInput(newIn) {
            session.addInput(newIn)
            videoInput = newIn
        }
        if lidar {
            if !session.outputs.contains(depthOut), session.canAddOutput(depthOut) {
                session.addOutput(depthOut)
            }
            depthOut.isFilteringEnabled = true
        } else if session.outputs.contains(depthOut) {
            session.removeOutput(depthOut)
        }
        session.commitConfiguration()
        device = newDev
        lidarActive = lidar
        let ok = applyFormatNow()
        makeSynchronizer()
        fixPreview()
        return ok
    }

    private func switchDevice() {
        guard !recording else { return }
        let type = desiredType()
        if device?.deviceType == type { return }
        if !performSwitch(to: type) {
            performSwitch(to: .builtInWideAngleCamera)
            DispatchQueue.main.async {
                self.status = "That lens or mode has no 10-bit HLG format for this setting"
                if type == .builtInLiDARDepthCamera { self.cinematicBlur = false }
                self.lens = .wide
            }
        }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer, didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let sv = collection.synchronizedData(for: videoOut) as? AVCaptureSynchronizedSampleBufferData,
              !sv.sampleBufferWasDropped else { return }
        var depth: AVDepthData?
        if lidarActive,
           let sd = collection.synchronizedData(for: depthOut) as? AVCaptureSynchronizedDepthData,
           !sd.depthDataWasDropped {
            depth = sd.depthData
        }
        handleFrame(sv.sampleBuffer, depth: depth)
    }

    private func handleFrame(_ sb: CMSampleBuffer, depth: AVDepthData?) {
        guard captureMode == .video else { return }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        var blur = BlurParams.off
        var tex: MTLTexture?
        if cinematicBlur, lidarActive {
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            if let r = depthProc.process(depth, point: blurPoint, pts: pts, aperture: aperture, imageWidth: CVPixelBufferGetWidth(pb)) {
                tex = r.0
                blur = r.1
            }
        }
        recorder?.appendVideo(sb, profile: liveProfile, gain: liveGain, blur: blur, depth: tex)
        monitor.render(pb, mode: liveMonitor, profile: liveProfile, gain: liveGain, overlays: liveOverlays, blur: blur, depth: tex)
        frameCount += 1
        if frameCount % 5 == 0 { updateHistogram(pb) }
    }

    private func updateHistogram(_ pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let pfInfo = planeFormats(pb)
        let is8 = pfInfo.2 == 1
        var prof = Int(liveProfile)
        if is8 && prof == 11 { prof = 0 }
        let gain = liveGain
        var bins = [Float](repeating: 0, count: 64)
        let stepX = max(w / 160, 1)
        let stepY = max(h / 90, 1)
        for y in stride(from: 0, to: h, by: stepY) {
            let row16 = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
            let row8 = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: w, by: stepX) {
                let code: Float = is8 ? Float(row8[x]) * 4 : Float(row16[x] >> 6)
                let yn = min(max((code - 64) / 876, 0), 1)
                var v = yn
                if prof != 11 {
                    let scene = is8 ? LogMath.sdrToLinear(yn) * gain : LogMath.hlgToScene(yn) * 3.77 * gain
                    v = LogMath.encode(scene, profile: prof)
                }
                let idx = min(max(Int(v * 63.999), 0), 63)
                bins[idx] += 1
            }
        }
        let mx = max(bins.max() ?? 1, 1)
        let out = bins.map { sqrt($0 / mx) }
        DispatchQueue.main.async { self.histogram = out }
    }

    private func applyFormat() {
        if captureMode == .raw {
            refreshRawDims()
            return
        }
        q.async { self.applyFormatNow() }
    }

    @discardableResult
    private func applyFormatNow() -> Bool {
        guard let dev = device, !recording else { return false }
        if captureMode == .raw { return true }
        let g = gate
        let rate = Double(fps)
        let maxGateW = lidarActive ? 2100 : 100_000
        let only10 = tenBitOnly

        func dimsOf(_ f: AVCaptureDevice.Format) -> (Int, Int) {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return (Int(d.width), Int(d.height))
        }
        func sub(_ f: AVCaptureDevice.Format) -> UInt32 {
            CMFormatDescriptionGetMediaSubType(f.formatDescription)
        }
        let usable = dev.formats.filter { f in
            let (w, h) = dimsOf(f)
            let shapeOK: Bool
            switch g {
            case .open: shapeOK = w * 3 == h * 4 && w >= 1920 && w <= maxGateW
            case .uhd: shapeOK = w == 3840 && w * 9 == h * 16
            case .hd: shapeOK = w == 1920 && w * 9 == h * 16
            }
            return shapeOK
                && (!lidarActive || !f.supportedDepthDataFormats.isEmpty)
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= rate && $0.maxFrameRate >= rate }
        }
        func ordered(_ list: [AVCaptureDevice.Format]) -> [AVCaptureDevice.Format] {
            list.sorted { a, b in
                let wa = dimsOf(a).0
                let wb = dimsOf(b).0
                return wa == wb ? (!a.isVideoBinned && b.isVideoBinned) : wa > wb
            }
        }
        let ten = ordered(usable.filter {
            sub($0) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange && $0.supportedColorSpaces.contains(.HLG_BT2020)
        })
        let eight = ordered(usable.filter {
            sub($0) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange && $0.supportedColorSpaces.contains(.sRGB)
        })

        var pick: (AVCaptureDevice.Format, Int)?
        if g == .open && !only10 {
            if let f = ten.first(where: { dimsOf($0).0 >= 3800 }) {
                pick = (f, 0)
            } else if let f = eight.first(where: { dimsOf($0).0 >= 3800 }) {
                pick = (f, 1)
            } else if let f = ten.first {
                pick = (f, 0)
            } else if let f = eight.first {
                pick = (f, 1)
            }
        } else if let f = ten.first {
            pick = (f, 0)
        } else if !only10, let f = eight.first {
            pick = (f, 1)
        }
        guard let (fmt, srcKind) = pick else {
            let msg = "No \(only10 ? "10-bit " : "")\(g.shortName) format at \(fps) fps on this lens"
            DispatchQueue.main.async { self.status = msg }
            return false
        }

        var ok = true
        do {
            try dev.lockForConfiguration()
            dev.activeFormat = fmt
            dev.activeColorSpace = srcKind == 0 ? .HLG_BT2020 : .sRGB
            let d = CMTime(value: 1, timescale: CMTimeScale(fps))
            dev.activeVideoMinFrameDuration = d
            dev.activeVideoMaxFrameDuration = d
            if lidarActive {
                let depthFormats = fmt.supportedDepthDataFormats.filter {
                    let t = CMFormatDescriptionGetMediaSubType($0.formatDescription)
                    return t == kCVPixelFormatType_DepthFloat32 || t == kCVPixelFormatType_DepthFloat16
                }
                let best = depthFormats.max { a, b in
                    let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                    let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                    return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
                }
                if let best {
                    dev.activeDepthDataFormat = best
                } else {
                    ok = false
                }
            }
            dev.unlockForConfiguration()
            let wanted = srcKind == 0
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            if videoOut.availableVideoPixelFormatTypes.contains(wanted) {
                videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: wanted]
            } else {
                ok = false
            }
        } catch {
            ok = false
        }
        let (w, h) = dimsOf(fmt)
        DispatchQueue.main.async {
            self.dimsText = "\(w)x\(h)"
            self.aspect = CGFloat(w) / CGFloat(h)
            self.sourceText = srcKind == 0 ? "10-bit HLG source" : "8-bit SDR source"
            if !ok {
                self.status = "Camera format error"
            } else if srcKind == 1 {
                self.status = "\(w)x\(h) has no 10-bit format here, using 8-bit source (more banding)"
            } else {
                self.status = ""
            }
        }
        applyExposureNow()
        applyFocusNow()
        applyWBNow()
        return ok
    }

    private func applyExposure() {
        q.async { self.applyExposureNow() }
    }

    private func applyExposureNow() {
        guard let dev = device else { return }
        let manual = manualExposure
        let isoValue = min(max(iso, dev.activeFormat.minISO), dev.activeFormat.maxISO)
        var dur = CMTime(value: 1, timescale: CMTimeScale(max(shutter, 1)))
        dur = CMTimeMaximum(dur, dev.activeFormat.minExposureDuration)
        dur = CMTimeMinimum(dur, dev.activeMaxExposureDuration)
        do {
            try dev.lockForConfiguration()
            if manual {
                dev.setExposureModeCustom(duration: dur, iso: isoValue, completionHandler: nil)
            } else {
                dev.exposureMode = .continuousAutoExposure
            }
            dev.unlockForConfiguration()
        } catch {}
    }

    private func applyWB() {
        q.async { self.applyWBNow() }
    }

    private func applyWBNow() {
        guard let dev = device else { return }
        let auto = wbAuto
        let k = kelvin
        let t = tint
        do {
            try dev.lockForConfiguration()
            if auto {
                if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    dev.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            } else {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: k, tint: t)
                var gains = dev.deviceWhiteBalanceGains(for: tt)
                let mx = dev.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), mx)
                gains.greenGain = min(max(gains.greenGain, 1), mx)
                gains.blueGain = min(max(gains.blueGain, 1), mx)
                dev.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            }
            dev.unlockForConfiguration()
        } catch {}
    }

    private func applyFocus() {
        q.async { self.applyFocusNow() }
    }

    private func applyFocusNow() {
        guard let dev = device else { return }
        let manual = manualFocus
        let pos = lensPos
        do {
            try dev.lockForConfiguration()
            if manual {
                dev.setFocusModeLocked(lensPosition: pos, completionHandler: nil)
            } else if dev.isFocusModeSupported(.continuousAutoFocus) {
                dev.focusMode = .continuousAutoFocus
            }
            dev.unlockForConfiguration()
        } catch {}
    }

    private func applyCinematic() {
        let on = cinematic
        if on {
            manualFocus = false
        } else {
            subjects = []
            selectedSubject = nil
            autoPick = true
        }
        q.async {
            guard let dev = self.device, dev.isSmoothAutoFocusSupported else { return }
            do {
                try dev.lockForConfiguration()
                dev.isSmoothAutoFocusEnabled = on
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    private func trackFocus(_ p: CGPoint) {
        blurPoint = p
        if manualFocus { return }
        let manualExp = manualExposure
        q.async {
            guard let dev = self.device else { return }
            do {
                try dev.lockForConfiguration()
                if dev.isFocusPointOfInterestSupported {
                    dev.focusPointOfInterest = p
                }
                if dev.isFocusModeSupported(.continuousAutoFocus) {
                    dev.focusMode = .continuousAutoFocus
                }
                if !manualExp, dev.isExposurePointOfInterestSupported {
                    dev.exposurePointOfInterest = p
                    dev.exposureMode = .continuousAutoExposure
                }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    func cycleMonitor() {
        var order: [MonitorMode] = [.rec709, .log]
        if lutName != "None" { order.append(.lut) }
        let idx = order.firstIndex(of: monitorMode) ?? -1
        monitorMode = order[(idx + 1) % order.count]
    }

    func resetAuto() {
        manualExposure = false
        wbAuto = true
        manualFocus = false
    }

    func tap(_ layerPoint: CGPoint, _ devicePoint: CGPoint) {
        if cinematic, let hit = subjects.first(where: { $0.rect.insetBy(dx: -14, dy: -14).contains(layerPoint) }) {
            selectedSubject = hit.id
            autoPick = true
            trackFocus(devicePoint)
            return
        }
        if cinematic {
            selectedSubject = nil
            autoPick = false
        }
        manualFocus = false
        blurPoint = devicePoint
        q.async {
            guard let dev = self.device, dev.isFocusPointOfInterestSupported else { return }
            do {
                try dev.lockForConfiguration()
                dev.focusPointOfInterest = devicePoint
                dev.focusMode = .autoFocus
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard cinematic, let layer = previewLayer else { return }
        var found: [Subject] = []
        for obj in metadataObjects {
            guard let face = obj as? AVMetadataFaceObject,
                  let t = layer.transformedMetadataObject(for: face) else { continue }
            found.append(Subject(id: face.faceID, rect: t.bounds))
        }
        subjects = found
        if let sel = selectedSubject, !found.contains(where: { $0.id == sel }) {
            selectedSubject = nil
        }
        if selectedSubject == nil, autoPick,
           let big = found.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
            selectedSubject = big.id
        }
        guard let s = found.first(where: { $0.id == selectedSubject }) else { return }
        let now = Date()
        if now.timeIntervalSince(lastFocusTime) > 0.2 {
            lastFocusTime = now
            let p = layer.captureDevicePointConverted(fromLayerPoint: CGPoint(x: s.rect.midX, y: s.rect.midY))
            trackFocus(p)
        }
    }

    private var lutDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("LUTs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func refreshLUTs() {
        let files = (try? FileManager.default.contentsOfDirectory(at: lutDir, includingPropertiesForKeys: nil)) ?? []
        lutNames = files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    func importLUTs(_ urls: [URL]) {
        var failed = 0
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            let dest = lutDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: url, to: dest)
            } catch {
                failed += 1
            }
            if access { url.stopAccessingSecurityScopedResource() }
        }
        refreshLUTs()
        if let last = urls.last { selectLUT(last.deletingPathExtension().lastPathComponent, activate: true) }
        if failed > 0 { status = "Could not import \(failed) file(s)" }
    }

    func selectLUT(_ name: String, activate: Bool) {
        let url = lutDir.appendingPathComponent(name + ".cube")
        if monitor.loadLUT(url: url) != nil {
            lutName = name
            UserDefaults.standard.set(name, forKey: "lut")
            if activate { monitorMode = .lut }
            status = ""
        } else {
            status = "Could not read LUT (needs a 3D .cube file)"
        }
    }

    func clearLUT() {
        lutName = "None"
        UserDefaults.standard.removeObject(forKey: "lut")
        if monitorMode == .lut { monitorMode = .rec709 }
    }

    func runRawProbe() {
        if captureMode == .raw {
            rawText = "Switch to VIDEO mode to run the RAW test"
            return
        }
        DispatchQueue.main.async { self.rawText = "Running RAW test, about 10 seconds..." }
        q.async { self.startProbe() }
    }

    private func publishProbe(_ lines: [String]) {
        let t = lines.joined(separator: "\n")
        DispatchQueue.main.async { self.rawText = t }
    }

    private func startProbe() {
        guard !probeRunning, !recording, let dev = device else {
            publishProbe(["RAW test can't run while recording or before the camera starts"])
            return
        }
        probeLines = ["RAW test, camera \(dev.deviceType.rawValue), format at start \(dimsText) \(fps) fps"]
        probeLines.append("ProRAW supported: \(photoOut.isAppleProRAWSupported)")
        probeLines.append("Zero shutter lag supported: \(photoOut.isZeroShutterLagSupported)")
        probeRunning = true
        probeStage = 0
        probeStart = Date()
        runProbeStage()
        q.asyncAfter(deadline: .now() + 30) {
            if self.probeRunning {
                self.probeLines.append("Timed out waiting for frames")
                self.finishProbe()
            }
        }
    }

    private func runProbeStage() {
        guard probeRunning else { return }
        switch probeStage {
        case 0:
            probeLabel = "current camera setup"
            evaluateProbe()
        case 1:
            probeLabel = "photo preset"
            session.beginConfiguration()
            session.sessionPreset = .photo
            session.commitConfiguration()
            q.asyncAfter(deadline: .now() + 1.0) { self.evaluateProbe() }
        case 2:
            probeLabel = "photo preset + ProRAW"
            if photoOut.isAppleProRAWSupported {
                session.beginConfiguration()
                photoOut.isAppleProRAWEnabled = true
                session.commitConfiguration()
            }
            q.asyncAfter(deadline: .now() + 1.0) { self.evaluateProbe() }
        default:
            finishProbe()
        }
    }

    private func evaluateProbe() {
        guard probeRunning else { return }
        let all = photoOut.availableRawPhotoPixelFormatTypes
        let names = all.map { fourCC($0) + (AVCapturePhotoOutput.isBayerRAWPixelFormat($0) ? " (bayer)" : " (proraw)") }
        let sizes = (device?.activeFormat.supportedMaxPhotoDimensions ?? []).map { "\($0.width)x\($0.height)" }
        probeLines.append("[\(probeLabel)] RAW formats: " + (names.isEmpty ? "none" : names.joined(separator: ", "))
            + "; photo sizes: " + (sizes.isEmpty ? "none" : sizes.joined(separator: ", ")))
        let bayer = all.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })
        let pro = all.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
        guard let fmt = bayer ?? pro, photoOut.connection(with: .video)?.isActive == true else {
            probeStage += 1
            runProbeStage()
            return
        }
        probeFmt = fmt
        probeBurstTarget = bayer != nil ? 24 : 6
        probeSent = 0
        probeDone = 0
        probeFail = 0
        probeInfoLogged = false
        probeBurstStart = Date()
        sendProbeCapture()
        sendProbeCapture()
    }

    private func sendProbeCapture() {
        guard probeRunning, probeSent < probeBurstTarget else { return }
        probeSent += 1
        let settings = AVCapturePhotoSettings(rawPixelFormatType: probeFmt)
        photoOut.capturePhoto(with: settings, delegate: self)
    }

    private func logProbePhoto(_ photo: AVCapturePhoto) {
        if let pb = photo.pixelBuffer {
            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            probeLines.append("First frame: \(w)x\(h), format \(fourCC(CVPixelBufferGetPixelFormatType(pb))), about \(bpr * h / 1_000_000) MB per frame")
        } else {
            probeLines.append("First frame had no pixel buffer (raw flag \(photo.isRawPhoto))")
        }
        let md = photo.metadata
        probeLines.append("Metadata keys: " + md.keys.sorted().joined(separator: ", "))
        if let dng = md["{DNG}"] as? [String: Any] {
            probeLines.append("DNG keys: " + dng.keys.sorted().joined(separator: ", "))
        } else {
            probeLines.append("No DNG metadata block in the frame")
        }
    }

    private func finishProbe() {
        probeRunning = false
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        if photoOut.isAppleProRAWEnabled { photoOut.isAppleProRAWEnabled = false }
        session.commitConfiguration()
        applyFormatNow()
        publishProbe(probeLines)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        q.async {
            if self.probeRunning {
                if let error {
                    self.probeFail += 1
                    if self.probeFail == 1 { self.probeLines.append("Capture error: \(error.localizedDescription)") }
                } else {
                    self.probeDone += 1
                    if !self.probeInfoLogged {
                        self.probeInfoLogged = true
                        self.logProbePhoto(photo)
                    }
                }
                if self.probeDone + self.probeFail >= self.probeBurstTarget || self.probeFail >= 3 {
                    let secs = max(Date().timeIntervalSince(self.probeBurstStart), 0.001)
                    self.probeLines.append(String(format: "Burst: %d frames in %.2f s = %.1f fps (failed %d)", self.probeDone, secs, Double(self.probeDone) / secs, self.probeFail))
                    self.finishProbe()
                } else {
                    self.sendProbeCapture()
                }
                return
            }
            guard self.rawLoopOn else { return }
            self.rawInFlight = max(self.rawInFlight - 1, 0)
            if let error {
                self.rawErrors += 1
                if self.rawErrors >= 8 {
                    self.rawLoopOn = false
                    self.failRaw("RAW capture keeps failing: \(error.localizedDescription)")
                    return
                }
            } else {
                self.handleRawPhoto(photo)
            }
            if self.recording {
                self.pumpRaw()
            } else {
                self.q.asyncAfter(deadline: .now() + 0.15) { self.pumpRaw() }
            }
        }
    }

    private func applyMode() {
        let target = captureMode
        q.async {
            if target == .raw { self.enterRaw() } else { self.leaveRaw() }
        }
    }

    private func failRaw(_ msg: String) {
        DispatchQueue.main.async {
            self.captureMode = .video
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.status = msg }
        }
    }

    private func refreshRawDims() {
        let crop = gate != .open
        let sz = rawEngine.outputSize(cropUHD: crop)
        dimsText = "\(sz.0)x\(sz.1)"
        aspect = CGFloat(sz.0) / CGFloat(sz.1)
        sourceText = "14-bit RAW"
    }

    private func enterRaw() {
        guard !recording else { return }
        if cinematicBlur || lidarActive {
            failRaw("Turn off cinematic blur to use RAW mode")
            return
        }
        rawLoopOn = false
        session.beginConfiguration()
        session.sessionPreset = .photo
        if photoOut.isAppleProRAWEnabled { photoOut.isAppleProRAWEnabled = false }
        session.commitConfiguration()
        q.asyncAfter(deadline: .now() + 1.0) { self.beginRawLoop() }
    }

    private func beginRawLoop() {
        guard captureMode == .raw else { return }
        guard let bayer = photoOut.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }),
              photoOut.connection(with: .video)?.isActive == true else {
            failRaw("This lens has no Bayer RAW. Back to VIDEO mode.")
            return
        }
        rawFmt = bayer
        rawLoopOn = true
        rawInFlight = 0
        rawErrors = 0
        rawCount = 0
        rawRateStart = Date()
        rawT0 = nil
        rawLastIdx = -1
        DispatchQueue.main.async {
            self.refreshRawDims()
            self.status = ""
        }
        pumpRaw()
    }

    private func leaveRaw() {
        guard !recording else { return }
        rawLoopOn = false
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        session.commitConfiguration()
        applyFormatNow()
        DispatchQueue.main.async { self.rawRate = 0 }
    }

    private func pumpRaw() {
        guard rawLoopOn else { return }
        let target = recording ? 4 : 1
        while rawInFlight < target {
            rawInFlight += 1
            let settings = AVCapturePhotoSettings(rawPixelFormatType: rawFmt)
            photoOut.capturePhoto(with: settings, delegate: self)
            if !recording { break }
        }
    }

    private func handleRawPhoto(_ photo: AVCapturePhoto) {
        guard let pb = photo.pixelBuffer else { return }
        let crop = gate != .open
        guard let frame = rawEngine.develop(pb, meta: photo.metadata, cropUHD: crop, ev: evOffset) else { return }
        let ts = photo.timestamp
        rawCount += 1
        let elapsed = Date().timeIntervalSince(rawRateStart)
        if elapsed > 1.5 {
            let r = Double(rawCount) / elapsed
            rawCount = 0
            rawRateStart = Date()
            let note = rawEngine.note
            DispatchQueue.main.async {
                self.rawRate = r
                if !note.isEmpty { self.status = note }
            }
        }
        if let rec = recorder {
            if rawT0 == nil {
                rawT0 = ts
                rawLastIdx = -1
            }
            let t0 = rawT0 ?? ts
            let k = Int((CMTimeGetSeconds(CMTimeSubtract(ts, t0)) * Double(fps)).rounded())
            if k > rawLastIdx {
                let first = max(rawLastIdx + 1, k - 7)
                for idx in first...k {
                    let t = CMTimeAdd(t0, CMTime(value: Int64(idx), timescale: CMTimeScale(fps)))
                    rec.appendScene(frame.texture, pts: t, profile: liveProfile, seed: Float(idx % 977) * 0.37)
                }
                rawLastIdx = k
            }
        }
        monitor.renderScene(frame.texture, mode: liveMonitor, profile: liveProfile, overlays: liveOverlays)
        rawFrameCounter += 1
        if rawFrameCounter % 3 == 0 { updateRawHistogram(pb) }
    }

    private func updateRawHistogram(_ pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        var prof = Int(liveProfile)
        if prof == 11 { prof = 0 }
        let gain = rawEngine.baseGain * liveGain
        let blk = rawEngine.black
        let inv = rawEngine.invRange
        var bins = [Float](repeating: 0, count: 64)
        let stepX = max(w / 160, 2)
        let stepY = max(h / 90, 2)
        for y in stride(from: 0, to: h, by: stepY) {
            let row = base.advanced(by: (y & ~1) * bpr).assumingMemoryBound(to: UInt16.self)
            for x in stride(from: 0, to: w, by: stepX) {
                let v = max((Float(row[x | 1]) - blk) * inv * gain, 0)
                let e = LogMath.encode(v, profile: prof)
                let idx = min(max(Int(e * 63.999), 0), 63)
                bins[idx] += 1
            }
        }
        let mx = max(bins.max() ?? 1, 1)
        let out = bins.map { sqrt($0 / mx) }
        DispatchQueue.main.async { self.histogram = out }
    }

    func refreshDiag() {
        q.async {
            let text = self.buildDiag()
            DispatchQueue.main.async { self.diagText = text }
        }
    }

    private func fourCC(_ v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return String(bytes: bytes, encoding: .ascii) ?? "?"
        }
        return String(format: "0x%X", v)
    }

    private func buildDiag() -> String {
        var sys = utsname()
        uname(&sys)
        let model = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        var lines = ["LogCam diagnostics", "Model \(model), iOS \(UIDevice.current.systemVersion)"]
        guard let dev = device else { return lines.joined(separator: "\n") + "\nNo camera" }
        lines.append("Camera: \(dev.deviceType.rawValue)")
        lines.append("Output pixel formats: " + videoOut.availableVideoPixelFormatTypes.map { fourCC($0) }.joined(separator: " "))
        lines.append("Color space ids: 0 sRGB, 1 P3, 2 HLG, 3 AppleLog, 4+ newer")
        for f in dev.formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            if d.width < 1920 { continue }
            let sub = fourCC(CMFormatDescriptionGetMediaSubType(f.formatDescription))
            let cs = f.supportedColorSpaces.map { String($0.rawValue) }.joined(separator: ",")
            let fr = f.videoSupportedFrameRateRanges.map { String(Int($0.maxFrameRate)) }.joined(separator: "/")
            let depth = f.supportedDepthDataFormats.isEmpty ? "" : " depth"
            lines.append("\(d.width)x\(d.height) \(sub) cs[\(cs)] maxfps[\(fr)] \(f.isVideoBinned ? "binned" : "full")\(depth)")
        }
        return lines.joined(separator: "\n")
    }

    func toggleRecord() {
        q.async {
            if self.recording { self.stopRecording() } else { self.startRecording() }
        }
    }

    private func startRecording() {
        guard let dev = device else { return }
        let dims = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = Int(Date().timeIntervalSince1970)
        let url = docs.appendingPathComponent("LogCam_\(stamp)_\(profile.shortName).mov")
        var recW = Int(dims.width)
        var recH = Int(dims.height)
        if captureMode == .raw {
            let sz = rawEngine.outputSize(cropUHD: gate != .open)
            recW = sz.0
            recH = sz.1
            rawT0 = nil
            rawLastIdx = -1
        }
        let info = "LogCam clip\nProfile: \(profile.name)\nSource: \(captureMode == .raw ? "iPhone 14-bit Bayer RAW developed in the app" : "iPhone 10-bit HLG (Rec.2020) converted to log in the app")\nEI offset: \(evOffset) stops\nResolution: \(recW)x\(recH) at \(fps) fps\nLens: \(lens.name)\n"
        try? info.write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        let audio = audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any]
        let px = recW * recH
        let tiers = px >= 8_000_000 ? [100, 160, 250] : (px >= 3_000_000 ? [60, 100, 160] : [40, 70, 100])
        let mbps = tiers[min(max(quality, 0), 2)]
        guard let r = LogRecorder(url: url, width: recW, height: recH, bitrate: mbps * 1_000_000, audioSettings: audio) else {
            DispatchQueue.main.async { self.status = "Recorder failed to start" }
            return
        }
        recorder = r
        recording = true
        DispatchQueue.main.async {
            self.recStart = Date()
            self.recSeconds = 0
            self.isRecording = true
            self.status = ""
        }
    }

    private func stopRecording() {
        guard let r = recorder else { return }
        recorder = nil
        recording = false
        DispatchQueue.main.async { self.isRecording = false }
        r.finish { url in
            guard let url else {
                DispatchQueue.main.async { self.status = "Save failed" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in
                DispatchQueue.main.async { self.status = ok ? "Saved to Photos and Files" : "Saved to Files only" }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        recorder?.appendAudio(sampleBuffer)
    }
}
