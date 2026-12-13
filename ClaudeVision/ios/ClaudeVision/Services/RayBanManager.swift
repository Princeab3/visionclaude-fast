import Foundation
import Combine
import UIKit
import ExternalAccessory
import CoreBluetooth
import MWDATCore
import MWDATCamera

@MainActor
class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: - FrameSource Protocol

    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0

    let sourceType: FrameSourceType = .rayBan

    // MARK: - State

    @Published var glassesName: String = "Not Connected"
    @Published var hasActiveDevice: Bool = false
    @Published var registrationState: String = "unregistered"
    @Published var isRegistered: Bool = false

    // DAT SDK
    @Published private(set) var accessoryStatus = "Checking"
    @Published private(set) var bluetoothAccess = "Checking"
    @Published private(set) var deviceCount = 0
    @Published private(set) var metaLink = "Idle"
    @Published private(set) var streamDetail = "Idle"
    enum Quality: String, CaseIterable {
        case low = "Low", medium = "Medium", high = "High"
        var resolution: MWDATCamera.StreamingResolution {
            switch self {
            case .low: return .low
            case .medium: return .medium
            case .high: return .high
            }
        }
    }
    @Published private(set) var quality = Quality(rawValue: UserDefaults.standard.string(forKey: "glassesStreamQuality") ?? "") ?? .medium
    @Published private(set) var frameSize = "Waiting for frame"
    private var deviceSession: DeviceSession?
    private var deviceErrors: Task<Void, Never>?
    private var camera: MWDATCamera.Camera?
    private var startup: Task<Void, Never>?
    private var streamID = UUID()
    private var wantsStream = false
    private var requestingRegistration = false
    private var streamSession: MWDATCamera.Stream?
    private var deviceSelector: AutoDeviceSelector?
    private var stateToken: AnyListenerToken?
    private var frameToken: AnyListenerToken?
    private var errorToken: AnyListenerToken?
    private var deviceMonitorTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?

    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var lastCaptureTime: Date = .distantPast

    // MARK: - Configuration

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    // MARK: - Registration (MUST complete before streaming)

    func startMonitoringRegistration() {
        let wearables = Wearables.shared
        // Keep the SDK discovery subscription alive across Meta AI handoffs.
        discoveryTask?.cancel()
        discoveryTask = Task { @MainActor [weak self] in
            for await ids in wearables.devicesStream() {
                guard let self, !Task.isCancelled else { return }
                self.deviceCount = ids.count
                self.refreshAccessoryStatus()
            }
        }
        registrationTask = Task { @MainActor in
            for await state in wearables.registrationStateStream() {
                switch state {
                case .registered:
                    self.registrationState = "registered"
                    self.isRegistered = true
                    if self.wantsStream && self.startup == nil {
                        self.beginStream()
                    } else if !self.wantsStream {
                        self.connectionStatus = .disconnected
                    }
                case .registering:
                    self.registrationState = "registering"
                    print("[RayBan] Registration in progress...")
                case .available, .unavailable:
                    if self.isRegistered { self.stop() }
                    self.registrationState = "unregistered"
                    self.isRegistered = false
                    print("[RayBan] Not registered")
                @unknown default:
                    break
                }
            }
        }

        // Check current state
        let currentState = wearables.registrationState
        switch currentState {
        case .registered:
            isRegistered = true
            registrationState = "registered"
        case .registering:
            registrationState = "registering"
        case .available, .unavailable:
            registrationState = "unregistered"
        @unknown default:
            break
        }
    }

    private func refreshAccessoryStatus() {
        let visible = EAAccessoryManager.shared().connectedAccessories.contains {
            $0.isConnected && $0.protocolStrings.contains("com.meta.ar.wearable")
        }
        accessoryStatus = visible ? "Visible" : "Not visible"
        switch CBManager.authorization {
        case .allowedAlways: bluetoothAccess = "Allowed"
        case .denied: bluetoothAccess = "Denied"
        case .restricted: bluetoothAccess = "Restricted"
        case .notDetermined: bluetoothAccess = "Not requested"
        @unknown default: bluetoothAccess = "Unknown"
        }
    }

    func unlinkApp() async {
        guard isRegistered else { return }
        stop()
        do {
            try await Wearables.shared.startUnregistration()
        } catch {
            connectionStatus = .error("Could not disconnect VisionClaude. Check App Connections in Meta AI.")
        }
    }

    func register() async {
        guard !requestingRegistration, Wearables.shared.registrationState != .registering else { return }
        requestingRegistration = true
        defer { requestingRegistration = false }
        guard !isRegistered else {
            print("[RayBan] Already registered")
            return
        }

        do {
            print("[RayBan] Starting registration with Meta AI...")
            connectionStatus = .connecting
            try await Wearables.shared.startRegistration()
        } catch {
            print("[RayBan] Registration error: \(error)")
            connectionStatus = .error("Registration failed: \(error.description)")
        }
    }

    // MARK: - FrameSource Implementation

    func start() throws {
        wantsStream = true
        guard startup == nil else { return }

        // Re-check registration state directly from SDK
        let currentState = Wearables.shared.registrationState
        if currentState == .registered {
            isRegistered = true
            registrationState = "registered"
        }

        guard currentState == .registered else {
            print("[RayBan] Not registered (state: \(currentState)) — starting registration first")
            connectionStatus = .error("Tap 'Connect Glasses' in Settings to register with Meta AI first")
            Task { if wantsStream { await register() } }
            return
        }

        beginStream()
    }

    private func beginStream() {
        guard wantsStream, startup == nil else { return }
        connectionStatus = .connecting
        print("[RayBan] Starting stream session...")

        let wearables = Wearables.shared
        let selector = AutoDeviceSelector(wearables: wearables)
        self.deviceSelector = selector

        let id = UUID()
        streamID = id
        streamDetail = "Preparing camera"
        frameCount = 0
        lastCaptureTime = .distantPast
        // Monitor device availability
        deviceMonitorTask = Task { @MainActor in
            for await device in selector.activeDeviceStream() {
                guard self.streamID == id, !Task.isCancelled else { return }
                self.hasActiveDevice = device != nil
                if device != nil {
                    self.glassesName = "Ray-Ban Meta"
                    print("[RayBan] Device active")
                } else {
                    self.glassesName = "No Device"
                    if self.metaLink == "Connected" { self.metaLink = "Waiting for connection" }
                    print("[RayBan] No active device")
                }
            }
        }

        // Meta can return permission before iOS has brought our app to the foreground.
        startup = Task { @MainActor in
            guard self.streamID == id else { return }
            do {
                guard var permission = try await self.waitForCamera(id: id, selector: selector) else { return }
                guard self.streamID == id else { return }
                if permission != .granted {
                    self.streamDetail = "Approve camera access in Meta AI"
                    permission = try await wearables.requestPermission(.camera)
                }
                guard self.streamID == id else { return }
                guard permission == .granted else {
                    self.streamDetail = "Permission denied"
                    self.connectionStatus = .error("Allow camera access in Meta AI.")
                    return
                }
                self.streamDetail = "Waiting for VisionClaude to be active"
                while UIApplication.shared.applicationState != .active {
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                guard self.streamID == id, !Task.isCancelled else { return }
                try await self.attachCamera(id: id, selector: selector)
            } catch {
                guard self.streamID == id, !Task.isCancelled else { return }
                if let issue = error as? DeviceSessionError {
                    self.sessionFailure(issue)
                    return
                }
                self.streamDetail = "Permission check failed"
                if let error = error as? MWDATCore.PermissionError {
                    self.connectionStatus = .error(error.description)
                    return
                }
                self.connectionStatus = .error("Camera permission: \(error.localizedDescription)")
            }
        }
    }

    @Published private(set) var updateIssue: String?

    func openGlassesUpdate() async {
        updateIssue = nil
        do { try await Wearables.shared.openDATGlassesAppUpdate() }
        catch {
            updateIssue = "Open Meta AI → App Connections. " + error.localizedDescription
            connectionStatus = .error(updateIssue ?? error.localizedDescription)
        }
    }

    private func sessionFailure(_ issue: DeviceSessionError) {
        if issue == .dwaOutOfStuRange { return }
        clearFrame()
        streamDetail = "Device session failed"
        connectionStatus = .error(issue.description)
    }

    private func attachCamera(id: UUID, selector: AutoDeviceSelector) async throws {
        let sdk = Wearables.shared
        guard let target = selector.activeDevice ?? sdk.devices.first(where: {
            sdk.deviceForIdentifier($0)?.linkState == .connected
        }) else { throw DeviceSessionError.noEligibleDevice }
        let device = try sdk.createSession(deviceSelector: SpecificDeviceSelector(device: target))
        deviceSession = device
        let errors = device.errorStream()
        deviceErrors = Task { [weak self] in
            for await issue in errors {
                guard let self, self.streamID == id else { return }
                self.sessionFailure(issue)
            }
        }
        streamDetail = "Starting device session"
        try device.start()
        for _ in 0..<150 {
            guard streamID == id, !Task.isCancelled else { return }
            if case .error = connectionStatus { return }
            if device.state == .started { break }
            if device.state == .stopped { throw DeviceSessionError.sessionAlreadyStopped }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard streamID == id else { return }
        guard device.state == .started else {
            connectionStatus = .error("Glasses session timed out. Check the glasses app in Meta AI.")
            device.stop()
            return
        }
        let config = StreamConfiguration(videoCodec: .raw,
            resolution: quality.resolution, frameRate: 24)
        guard let camera = try device.addCamera(config: config) else {
            throw DeviceSessionError.capabilityNotFound
        }
        self.camera = camera
        let session = camera.stream
        streamSession = session
        streamDetail = "Starting camera"
        // State changes
        stateToken = session.statePublisher.listen { [weak self] (state: StreamState) in
            Task { @MainActor [weak self] in
                guard let self, self.streamID == id else { return }
                print("[RayBan] State: \(state)")
                if case .error = self.connectionStatus { return }
                if state != .streaming {
                    self.clearFrame()
                    self.connectionStatus = .connecting
                }
                switch state {
                case .streaming:
                    self.streamDetail = self.isRunning ? "Live" : "Waiting for first frame"
                case .stopped:
                    self.connectionStatus = .disconnected
                    self.streamDetail = "Stopped"
                case .waitingForDevice: self.streamDetail = "Waiting for glasses"
                case .starting: self.streamDetail = "Starting camera"
                case .stopping: self.streamDetail = "Stopping camera"
                case .paused: self.streamDetail = "Paused. Keep VisionClaude open."
                @unknown default: self.streamDetail = "Waiting for Meta"
                }
            }
        }

        // Video frames
        frameToken = session.videoFramePublisher.listen { [weak self] (videoFrame: VideoFrame) in
            Task { @MainActor [weak self] in
                guard let self, self.streamID == id else { return }

                if case .error = self.connectionStatus { return }
                guard let uiImage = videoFrame.makeUIImage() else {
                    if !self.isRunning { self.streamDetail = "Cannot decode frame" }
                    return
                }
                if !self.isRunning {
                    self.isRunning = true
                    self.connectionStatus = .connected
                    self.metaLink = "Connected"
                    self.streamDetail = "Live"
                }

                // Always update preview
                self.latestImage = uiImage
                if let pixels = uiImage.cgImage {
                    let dimensions = "\(pixels.width) × \(pixels.height)"
                    if dimensions != self.frameSize { self.frameSize = dimensions }
                }
                self.frameCount += 1

                // Throttle JPEG for Claude
                let now = Date()
                if now.timeIntervalSince(self.lastCaptureTime) >= self.frameInterval {
                    self.lastCaptureTime = now
                    if let jpegData = uiImage.jpegData(compressionQuality: self.jpegQuality) {
                        self.latestFrame = jpegData
                        print("[RayBan] Captured JPEG frame (\(jpegData.count) bytes)")
                    }
                }
            }
        }

        // Errors
        errorToken = session.errorPublisher.listen { [weak self] (error: MWDATCamera.StreamError) in
            Task { @MainActor [weak self] in
                guard let self, self.streamID == id else { return }
                self.clearFrame()
                self.streamDetail = "Stream failed"
                let msg = self.formatError(error)
                print("[RayBan] Error: \(msg)")
                self.connectionStatus = .error(msg)
            }
        }

        session.start()
    }

    // A registered app can still have zero devices while Meta AI reconnects.
    // Only repeat the silent query. Never loop over the user's approval prompt.
    private func waitForCamera(id: UUID, selector: AutoDeviceSelector) async throws -> PermissionStatus? {
        let sdk = Wearables.shared
        var misses = 0
        while streamID == id && !Task.isCancelled {
            guard UIApplication.shared.applicationState == .active else {
                streamDetail = "Return to VisionClaude"
                try await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            refreshAccessoryStatus()
            deviceCount = sdk.devices.count
            let devices = sdk.devices.compactMap { sdk.deviceForIdentifier($0) }
            let linked = devices.filter { $0.linkState == .connected }
            if linked.isEmpty && selector.activeDevice == nil {
                metaLink = devices.isEmpty ? "No glasses detected" : "Found, not connected"
                streamDetail = "Waiting for glasses"
            } else {
                metaLink = "Connected"
                if let device = linked.first, linked.count == 1 {
                    switch device.compatibility() {
                    case .sdkUpdateRequired:
                        metaLink = "SDK update required"
                        connectionStatus = .error("This device requires a newer Meta SDK in VisionClaude.")
                        return nil
                    case .deviceUpdateRequired:
                        metaLink = "Firmware update required"
                        connectionStatus = .error("Update the glasses in Meta AI, then retry.")
                        return nil
                    default: break
                    }
                }
                connectionStatus = .connecting
                streamDetail = "Checking camera permission"
                do {
                    return try await sdk.checkPermissionStatus(.camera)
                } catch {
                    guard streamID == id else { return nil }
                    switch error {
                    case .noDevice, .noDeviceWithConnection, .connectionError:
                        metaLink = "Waiting for connection"
                    default: throw error
                    }
                }
            }
            misses += 1
            if misses == 40 {
                streamDetail = "Waiting for Meta device"
                connectionStatus = .error("Check the glasses app in Meta AI. Discovery will continue.")
            }
            try await Task.sleep(nanoseconds: misses >= 40 ? 2_000_000_000 : 500_000_000)
        }
        return nil
    }

    private func clearFrame() {
        frameSize = "Waiting for frame"
        isRunning = false
        latestFrame = nil
        latestImage = nil
        lastCaptureTime = .distantPast
    }

    func selectQuality(_ value: Quality) {
        guard value != quality else { return }
        quality = value
        UserDefaults.standard.set(value.rawValue, forKey: "glassesStreamQuality")
        if isRunning { retry() }
    }

    func retry() {
        stop()
        try? start()
    }

    func stop() {
        wantsStream = false
        streamID = UUID()
        startup?.cancel()
        startup = nil
        deviceErrors?.cancel()
        deviceErrors = nil
        streamSession?.stop()
        camera?.stop()
        camera = nil
        deviceSession?.stop()
        deviceSession = nil
        streamDetail = "Idle"
        metaLink = "Idle"
        frameCount = 0
        stateToken = nil
        frameToken = nil
        errorToken = nil
        deviceMonitorTask?.cancel()
        deviceMonitorTask = nil
        streamSession = nil
        deviceSelector = nil
        clearFrame()
        connectionStatus = .disconnected
        glassesName = "Not Connected"
        hasActiveDevice = false
    }

    func consumeFrame() -> Data? {
        guard isRunning, Date().timeIntervalSince(lastCaptureTime) < max(3, frameInterval * 2) else { return nil }
        return latestFrame
    }

    func cleanup() {
        stop()
        discoveryTask?.cancel()
        discoveryTask = nil
        registrationTask?.cancel()
        registrationTask = nil
    }

    // MARK: - Error Formatting

    private func formatError(_ error: MWDATCamera.StreamError) -> String {
        switch error {
        case .deviceNotFound: return "Glasses not found. Power on and open hinges."
        case .deviceNotConnected: return "Glasses disconnected. Check Bluetooth."
        case .permissionDenied: return "Camera permission denied. Grant in Meta AI app Settings."
        case .hingesClosed: return "Open the glasses hinges to stream."
        case .thermalHot: return "Glasses overheating. Streaming paused."
        case .timeout: return "Connection timed out. Try again."
        case .videoStreamingError: return "Meta could not stream video. End other camera sessions, then retry."
        case .internalError: return "Internal SDK error. Restart app."
        default: return error.description
        }
    }
}
