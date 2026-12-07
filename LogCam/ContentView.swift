import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

final class PreviewUIView: UIView {
    var onTap: ((CGPoint, CGPoint) -> Void)?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let lp = g.location(in: self)
        let dp = previewLayer.captureDevicePointConverted(fromLayerPoint: lp)
        onTap?(lp, dp)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let c = previewLayer.connection, c.isVideoRotationAngleSupported(0) {
            c.videoRotationAngle = 0
        }
    }
}

struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let onLayer: (AVCaptureVideoPreviewLayer) -> Void
    let onTap: (CGPoint, CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        v.onTap = onTap
        onLayer(v.previewLayer)
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

enum Panel: String, Identifiable {
    case mode, lens, res, shutter, wb, iso, focus, log, monitor, cine, info
    var id: String { rawValue }
}

struct ContentView: View {
    @StateObject private var cam = CameraModel()
    @State private var panel: Panel?
    @State private var showLUTPicker = false
    private let gold = Color(red: 1.0, green: 0.78, blue: 0.1)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewView(session: cam.session, onLayer: { cam.previewLayer = $0 }, onTap: cam.tap)
                .ignoresSafeArea()
            MonitorView(renderer: cam.monitor)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if cam.showGrid { gridOverlay }
            subjectOverlay
            VStack(spacing: 0) {
                topBar
                if !cam.status.isEmpty {
                    Text(cam.status)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(gold)
                        .padding(6)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(6)
                        .padding(.top, 6)
                }
                Spacer()
                HStack {
                    if cam.showHistogram { histogramView }
                    Spacer()
                }
                .padding(.leading, 8)
                if let p = panel { panelView(p) }
                bottomBar
            }
            HStack(alignment: .center) {
                leftTools
                Spacer()
                VStack(spacing: 14) {
                    recButton
                    autoButton
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 44)
            .padding(.bottom, 80)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cam.start()
        }
        .fileImporter(isPresented: $showLUTPicker,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { cam.importLUTs(urls) }
        }
    }

    private var topBar: some View {
        HStack {
            Text("\(cam.dimsText) \(cam.fps)p  \(cam.sourceText)" + (cam.captureMode == .raw ? String(format: "  %.1f fps captured", cam.rawRate) : ""))
            Spacer()
            Text(cam.timecode())
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundColor(cam.isRecording ? .red : .white)
            Spacer()
            Text(String(format: "%.0f GB", cam.freeGB))
            Text("\(cam.battery)%")
        }
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.6))
    }

    private var leftTools: some View {
        VStack(spacing: 8) {
            tool("ZEBRA", cam.showZebra) { cam.showZebra.toggle() }
            tool("PEAK", cam.showPeaking) { cam.showPeaking.toggle() }
            tool("HIST", cam.showHistogram) { cam.showHistogram.toggle() }
            tool("GRID", cam.showGrid) { cam.showGrid.toggle() }
            tool(cam.monitorMode == .rec709 ? "VIEW 709" : (cam.monitorMode == .log ? "VIEW LOG" : "VIEW LUT"), false) {
                cam.cycleMonitor()
            }
        }
    }

    private func tool(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 66, height: 42)
                .background(on ? gold : Color.black.opacity(0.7))
                .foregroundColor(on ? Color.black : Color.white)
                .cornerRadius(8)
        }
    }

    private var autoButton: some View {
        Button { cam.resetAuto() } label: {
            Text("ALL AUTO")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 76, height: 38)
                .background(Color.black.opacity(0.7))
                .foregroundColor(gold)
                .cornerRadius(8)
        }
    }

    private func presets(_ items: [(String, Double)], _ action: @escaping (Double) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Button {
                        action(items[i].1)
                    } label: {
                        Text(items[i].0)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.16))
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                }
            }
        }
    }

    private var recButton: some View {
        Button(action: cam.toggleRecord) {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 70, height: 70)
                RoundedRectangle(cornerRadius: cam.isRecording ? 6 : 30)
                    .fill(Color.red)
                    .frame(width: cam.isRecording ? 28 : 56, height: cam.isRecording ? 28 : 56)
            }
        }
    }

    private var bottomBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("MODE", cam.captureMode.name, .mode)
                chip("LENS", cam.lens.name, .lens)
                chip("RES", "\(cam.gate.shortName) \(cam.fps)", .res)
                chip("SHUTTER", cam.manualExposure ? "1/\(Int(cam.shutter))" : "AUTO", .shutter)
                chip("WB", cam.wbAuto ? "AUTO" : "\(Int(cam.kelvin))K", .wb)
                chip("ISO", cam.manualExposure ? "\(Int(cam.iso))" : "AUTO", .iso)
                chip("FOCUS", cam.manualFocus ? String(format: "MF %.2f", cam.lensPos) : "AF", .focus)
                chip("LOG", cam.profile.shortName, .log)
                chip("MONITOR", cam.monitorMode == .lut ? cam.lutName : cam.monitorMode.name, .monitor)
                chip("CINE", cam.cinematicBlur ? "BLUR" : (cam.cinematic ? "FOCUS" : "OFF"), .cine)
                chip("INFO", "CAM", .info)
            }
            .padding(.horizontal, 8)
            .padding(.trailing, 90)
        }
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.35))
    }

    private func chip(_ title: String, _ value: String, _ p: Panel) -> some View {
        Button {
            panel = (panel == p) ? nil : p
        } label: {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 10, weight: .medium)).foregroundColor(.gray)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundColor(panel == p ? gold : .white)
            }
            .frame(minWidth: 74)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(Color.black.opacity(0.75))
            .cornerRadius(6)
        }
    }

    private var histogramView: some View {
        Canvas { ctx, size in
            let n = cam.histogram.count
            let bw = size.width / CGFloat(n)
            for i in 0..<n {
                let h = CGFloat(cam.histogram[i]) * size.height
                let r = CGRect(x: CGFloat(i) * bw, y: size.height - h, width: bw, height: h)
                ctx.fill(Path(r), with: .color(Color.white.opacity(0.85)))
            }
        }
        .frame(width: 150, height: 56)
        .background(Color.black.opacity(0.55))
        .cornerRadius(4)
        .allowsHitTesting(false)
    }

    private var gridOverlay: some View {
        Canvas { ctx, size in
            let a = cam.aspect
            var r = CGRect(origin: .zero, size: size)
            if size.width / size.height > a {
                let w = size.height * a
                r = CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
            } else {
                let h = size.width / a
                r = CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
            }
            var path = Path()
            for i in 1...2 {
                let fx = r.minX + r.width * CGFloat(i) / 3
                let fy = r.minY + r.height * CGFloat(i) / 3
                path.move(to: CGPoint(x: fx, y: r.minY))
                path.addLine(to: CGPoint(x: fx, y: r.maxY))
                path.move(to: CGPoint(x: r.minX, y: fy))
                path.addLine(to: CGPoint(x: r.maxX, y: fy))
            }
            ctx.stroke(path, with: .color(Color.white.opacity(0.4)), lineWidth: 1)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var subjectOverlay: some View {
        GeometryReader { _ in
            ForEach(cam.subjects) { s in
                Rectangle()
                    .stroke(s.id == cam.selectedSubject ? gold : Color.white.opacity(0.6),
                            lineWidth: s.id == cam.selectedSubject ? 3 : 1.5)
                    .frame(width: s.rect.width, height: s.rect.height)
                    .position(x: s.rect.midX, y: s.rect.midY)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func panelView(_ p: Panel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            panelContent(p)
        }
        .font(.system(size: 13, design: .monospaced))
        .foregroundColor(.white)
        .padding(12)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.black.opacity(0.82))
        .cornerRadius(10)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func panelContent(_ p: Panel) -> some View {
        switch p {
        case .mode:
            Picker("Mode", selection: $cam.captureMode) {
                ForEach(CaptureMode.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(cam.isRecording)
            Text(cam.captureMode == .raw
                 ? "RAW: records the sensor's full RAW frames and develops them in the app, like RAW Cam. Open gate or 4K crop. The frame rate depends on what the phone can deliver (see the captured fps in the top bar). Set focus before recording."
                 : "VIDEO: uses the camera's normal 10-bit video and converts it to log.")
                .foregroundColor(.gray)
        case .lens:
            Picker("Lens", selection: $cam.lens) {
                ForEach(LensChoice.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(cam.cinematicBlur || cam.captureMode == .raw)
            Text("0.5x ultra wide, 1x wide, 2.5x telephoto. Fixed to 1x with cinematic blur.")
                .foregroundColor(.gray)
        case .res:
            Picker("Resolution", selection: $cam.gate) {
                ForEach(GateChoice.allCases.filter { cam.captureMode == .video || $0 != .hd }) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            if cam.captureMode == .raw {
                Picker("Frame rate", selection: $cam.fps) {
                    ForEach(cam.supports10BitHLG ? [12, 15, 24, 30] : [12, 15, 24]) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                Text(cam.supports10BitHLG ? "RAW: up to 30 fps on this device" : "RAW: 24 fps max recommended on this device").font(.system(size: 11)).foregroundColor(.gray)
            } else {
                Picker("Frame rate", selection: $cam.fps) {
                    Text("24").tag(24)
                    Text("25").tag(25)
                    Text("30").tag(30)
                    Text("60").tag(60)
                    Text("120").tag(120)
                }
                .pickerStyle(.segmented)
            }
            Picker("Quality", selection: $cam.quality) {
                Text("STD").tag(0)
                Text("HIGH").tag(1)
                Text("MAX").tag(2)
            }
            .pickerStyle(.segmented)
            if cam.supports10BitHLG {
                Toggle("10-bit sources only", isOn: $cam.tenBitOnly).tint(gold)
                Text("Open gate records the full sensor area (4:3). With the switch off, it picks a true 4K-size picture even if only an 8-bit source exists. Turn it on to always use 10-bit.")
                    .foregroundColor(.gray)
            } else {
                Text("10-bit HLG not available on this device — using 8-bit SDR source (more banding in shadows)").font(.system(size: 11)).foregroundColor(.orange)
            }
        case .shutter:
            Toggle("Manual exposure", isOn: $cam.manualExposure).tint(gold)
            presets([("1/24", 24), ("1/48", 48), ("1/60", 60), ("1/100", 100), ("1/250", 250)]) {
                cam.manualExposure = true
                cam.shutter = $0
            }
            if cam.manualExposure {
                HStack {
                    Text("1/\(Int(cam.shutter))").frame(width: 70, alignment: .leading)
                    Slider(value: $cam.shutter, in: 24...2000).tint(gold)
                }
            }
        case .iso:
            Toggle("Manual exposure", isOn: $cam.manualExposure).tint(gold)
            presets([("32", 32), ("100", 100), ("200", 200), ("400", 400), ("800", 800), ("1600", 1600)]) {
                cam.manualExposure = true
                cam.iso = Float($0)
            }
            if cam.manualExposure {
                HStack {
                    Text("ISO \(Int(cam.iso))").frame(width: 80, alignment: .leading)
                    Slider(value: $cam.iso, in: 32...2500).tint(gold)
                }
            }
        case .wb:
            Toggle("Auto white balance", isOn: $cam.wbAuto).tint(gold)
            presets([("TUNGSTEN 3200", 3200), ("FLUOR 4300", 4300), ("DAY 5600", 5600), ("CLOUD 6500", 6500), ("SHADE 7500", 7500)]) {
                cam.wbAuto = false
                cam.kelvin = Float($0)
            }
            if !cam.wbAuto {
                HStack {
                    Text("\(Int(cam.kelvin))K").frame(width: 70, alignment: .leading)
                    Slider(value: $cam.kelvin, in: 2500...10000, step: 50).tint(gold)
                }
                HStack {
                    Text(String(format: "TINT %+.0f", cam.tint)).frame(width: 80, alignment: .leading)
                    Slider(value: $cam.tint, in: -100...100, step: 1).tint(gold)
                }
            }
        case .focus:
            Toggle("Manual focus", isOn: $cam.manualFocus).tint(gold)
            if cam.manualFocus {
                Slider(value: $cam.lensPos, in: 0...1).tint(gold)
            }
            Text("Tap the picture to focus.").foregroundColor(.gray)
        case .log:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LogProfile.allCases) { lp in
                        Button {
                            cam.profile = lp
                        } label: {
                            Text(lp.shortName)
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(cam.profile == lp ? gold : Color.white.opacity(0.15))
                                .foregroundColor(cam.profile == lp ? Color.black : Color.white)
                                .cornerRadius(6)
                        }
                    }
                }
            }
            Text(cam.profile.name).foregroundColor(gold)
            Text(cam.profile.detail).foregroundColor(.gray)
            HStack {
                Text(String(format: "EI %+.1f", cam.evOffset)).frame(width: 70, alignment: .leading)
                Slider(value: $cam.evOffset, in: -3...3, step: 0.1).tint(gold)
            }
        case .monitor:
            Picker("Monitor", selection: $cam.monitorMode) {
                ForEach(MonitorMode.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Toggle("Zebra", isOn: $cam.showZebra).tint(gold)
                Toggle("Peaking", isOn: $cam.showPeaking).tint(gold)
            }
            HStack {
                Toggle("Histogram", isOn: $cam.showHistogram).tint(gold)
                Toggle("Grid", isOn: $cam.showGrid).tint(gold)
            }
            Text("LUT: \(cam.lutName)").foregroundColor(gold)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("NONE") { cam.clearLUT() }
                    ForEach(cam.lutNames, id: \.self) { name in
                        Button(name) { cam.selectLUT(name, activate: true) }
                    }
                }
            }
            Button("IMPORT .CUBE LUT") { showLUTPicker = true }
        case .info:
            HStack(spacing: 14) {
                Button("REFRESH") { cam.refreshDiag() }
                Button("RAW TEST") { cam.runRawProbe() }
                Button("COPY") { UIPasteboard.general.string = cam.diagText + "\n\n" + cam.rawText }
            }
            .onAppear { cam.refreshDiag() }
            VStack(alignment: .leading, spacing: 4) {
                Text("Device: \(cam.deviceModel)").font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                Text(cam.supports10BitHLG ? "10-bit HLG: YES" : "10-bit HLG: NO (8-bit only)").font(.system(size: 11, design: .monospaced)).foregroundColor(cam.supports10BitHLG ? .green : .orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !cam.rawText.isEmpty {
                        Text(cam.rawText).foregroundColor(gold)
                    }
                    Text(cam.diagText)
                }
                .font(.system(size: 10, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
        case .cine:
            Toggle("Cinematic focus (face tracking)", isOn: $cam.cinematic).tint(gold)
            Toggle("Cinematic blur (LiDAR)", isOn: $cam.cinematicBlur).tint(gold)
            if cam.cinematicBlur {
                HStack {
                    Text(String(format: "f/%.1f", cam.aperture)).frame(width: 70, alignment: .leading)
                    Slider(value: $cam.aperture, in: 1.4...8, step: 0.1).tint(gold)
                }
            }
        }
    }
}
