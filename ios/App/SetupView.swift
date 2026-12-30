import AVFoundation
import PocketDropCore
import SwiftUI
import UIKit

struct SetupView: View {
    @Environment(TransferCenter.self) private var center
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var nearby = Nearby()
    @State private var typing = false
    @State private var scanning = false

    var body: some View {
        VStack(spacing: 0) {
            FerryScene(position: 0, moving: true)
                .frame(height: 230)
                .overlay(alignment: .topLeading) {
                    Text("Dropferry").font(.sign(.title)).foregroundStyle(Theme.ink).padding(20)
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Connect your PC").font(.sign(.title2)).accessibilityAddTraits(.isHeader)
                    if center.number == nil { VStack(alignment: .leading, spacing: 14) {
                        step(1, "Get Dropferry for your PC at \(SharedConfig.website.absoluteString.dropFirst(8)). Open it, and use the same network on both.")
                        step(2, "On the PC, choose “Connect a phone or iPad”.")
                        step(3, "Scan the code, or pick your PC below. Then say yes on the PC.")
                    } }
                    if let number = center.number {
                        compare(number)
                    } else if let step = center.pairingStep {
                        HStack(spacing: 12) { ProgressView(); Text(step).fontWeight(.semibold) }.frame(minHeight: 52)
                    } else {
                        if AVCaptureDevice.default(for: .video) != nil {
                            Button { Task { await scan() } } label: { Label("Scan QR code", systemImage: "qrcode.viewfinder") }
                                .buttonStyle(BlockButtonStyle())
                        }
                        nearbyList
                        typedAddress
                        Button("Try it without a PC") { center.startExample() }
                            .buttonStyle(.plain).font(.body.weight(.semibold)).foregroundStyle(Theme.link).frame(minHeight: 44)
                    }
                    Text("Files go straight from this \(SharedConfig.deviceKind) to your PC, encrypted. They are not stored anywhere else.")
                        .font(.footnote).foregroundStyle(Theme.quiet)
                }
                .foregroundStyle(Theme.ink)
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.ground.ignoresSafeArea())
        .onAppear { nearby.start() }
        .onDisappear { nearby.stop() }
        .onChange(of: phase) { _, new in if new == .active { nearby.start() } }
        .sheet(isPresented: $scanning) {
            QRScanner { text in
                scanning = false
                center.connect(text)
            }.ignoresSafeArea()
        }
    }

    private func compare(_ number: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Does your PC show this number?").font(.sign(.title3))
            Text("\(number.prefix(3)) \(number.suffix(3))").font(.system(size: 52, weight: .bold).width(.expanded))
                .minimumScaleFactor(0.5).lineLimit(1).monospacedDigit()
                .accessibilityLabel(number.map(String.init).joined(separator: " "))
            Text("If it is different, somebody else may be in between. Then say no.").font(.subheadline).foregroundStyle(Theme.quiet)
            Button("Yes, same number") { center.compared(true) }.buttonStyle(BlockButtonStyle())
            Button("No") { center.compared(false) }.frame(maxWidth: .infinity, minHeight: 48).foregroundStyle(Theme.link)
        }
    }

    private var nearbyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nearby").font(.sign(.title3)).accessibilityAddTraits(.isHeader)
            if nearby.pcs.isEmpty {
                HStack(spacing: 12) { ProgressView(); Text("Your PC shows up here while its connect window is open.") }
                    .font(.subheadline).foregroundStyle(Theme.quiet)
            }
            ForEach(nearby.pcs) { pc in
                Button { center.connect(to: pc.place) } label: {
                    Label(pc.name, systemImage: "desktopcomputer").fontWeight(.semibold).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).padding(.horizontal, 16)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)
            }
        }
    }

    private var typedAddress: some View {
        DisclosureGroup("Type the PC’s address", isExpanded: $typing) {
            HStack(spacing: 10) {
                TextField("192.168.1.20", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    .onSubmit(connectTyped)
                Button("Connect", action: connectTyped).fontWeight(.semibold).frame(minHeight: 48).disabled(address.isEmpty)
            }.padding(.top, 8)
        }.tint(Theme.link)
    }

    private func connectTyped() {
        if let place = PCPlace(typed: address) { center.connect(to: place) } else if address.contains("://") { center.connect(address) } else {
            center.error = "This is not an address on your own network. The PC shows it under “Connect a phone or iPad”, for example 192.168.1.20."
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.sign(.title3)).foregroundStyle(Theme.link)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scan() async {
        if await AVCaptureDevice.requestAccess(for: .video) { scanning = true } else {
            center.error = "Camera access is off. Turn it on in Settings > Dropferry."
        }
    }
}

/// The camera, looking for one QR code. AVFoundation works on every iPhone and iPad; VisionKit's scanner does not.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController { ScannerController(found: found) }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private var found: ((String) -> Void)?
    private nonisolated(unsafe) let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera")
    private var preview: AVCaptureVideoPreviewLayer!
    private var rotation: AVCaptureDevice.RotationCoordinator?

    init(found: @escaping (String) -> Void) {
        self.found = found
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
        if let angle = rotation?.videoRotationAngleForHorizonLevelPreview, let connection = preview.connection,
           connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        queue.async { [session] in session.startRunning() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        queue.async { [session] in session.stopRunning() }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        MainActor.assumeIsolated {
            guard let found else { return }
            self.found = nil  // report once
            found(text)
        }
    }
}
