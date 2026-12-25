import Foundation
import CoreBluetooth
import Combine
import Security
import UIKit

/// Native iOS BLE V2 client for Xiaomi Smart Band 10 (`FE95` -> `005E` RX notify / `005F` TX write).
///
/// The band serves one app at a time, so holding or chasing the link locks Mi Fitness out. Hence:
/// - a connection starts only from a tap or when a trip starts, never by itself in the background;
/// - every connection attempt has a deadline, and two failed handshakes end the attempt for good;
/// - a dropped link stays dropped, and ending a trip closes it.
@MainActor
final class MiBandBLEManager: NSObject, ObservableObject {
    @Published var bluetoothState: String = "Checking..."
    @Published var isScanning: Bool = false
    @Published var isAuthenticated: Bool = false
    @Published var devices: [DiscoveredBandDevice] = []
    @Published var connectedDeviceName: String?
    @Published var connectionStatus: String = "手環未連線"
    @Published var pairingInfo: BandPairingInfo?
    @Published var discoveredServices: [String] = []
    @Published var logs: [String] = []
    @Published var isInstallingRpk: Bool = false
    @Published var rpkStatus: String?
    @Published var latestDarkMapImage: UIImage?
    @Published var latestOverviewImage: UIImage?
    /// The rider pressed End on the band.
    var onEndPressed: (() -> Void)?
    @Published var batteryPercent: Int?
    @Published var firmwareVersion: String?

    private var centralManager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral? {
        didSet { isLinkActive = activePeripheral != nil }
    }
    /// True from the first connection attempt until the link is let go.
    @Published private(set) var isLinkActive = false
    private var charRx5E: CBCharacteristic?
    private var charTx5F: CBCharacteristic?

    private var rxBuffer = Data()
    private var writeQueue: [Data] = []
    /// Band ACKs seen since the RPK installer last reset it.
    var ackCount = 0
    /// Upload packets sent but not confirmed by the band yet.
    var unackedMass = Set<UInt8>()
    /// The band's last reply about apps that is neither the list nor the start approval.
    var lastAppReply: String?
    var hasPendingWrites: Bool { !writeQueue.isEmpty }
    private var sessionKeys: MiWearProtocol.SessionKeys?
    private var phoneNonce = Data()
    /// Most likely first. The band's reply decides which one is right.
    private var candidateKeys: [String] = []
    private var isReadingKeys = false
    private var autoScan: Task<Void, Never>?
    /// Handshakes that failed since the last tap or trip start.
    private var failedHandshakes = 0
    static let maxHandshakes = 2
    /// Changes whenever the user connects or disconnects, so an older retry gives up.
    private var attemptId = 0
    private var txSeq: UInt8 = 2
    private var deadline: Task<Void, Never>?
    private var authStage: AuthStage = .idle
    // Persisted: Mi Band 10 does not answer the app list (20/0) while we identify as
    // Android, so streaming in that mode relies on fingerprints learned as iOS.
    var appFingerprints = UserDefaults.standard.dictionary(forKey: "band_app_fingerprints") as? [String: Data] ?? [:] {
        didSet { UserDefaults.standard.set(appFingerprints, forKey: "band_app_fingerprints") }
    }
    private lazy var installer = MiBandRpkInstaller(link: self)
    private lazy var streamer = MiBandNavStreamer(link: self)

    var hasSessionKeys: Bool { sessionKeys != nil }

    private enum AuthStage {
        case idle
        case waitSessionConfig
        case waitWatchNonce
        case waitConfirm
        case authenticated
    }

    private let svcFE95 = CBUUID(string: "FE95")
    private let svcBattery = CBUUID(string: "180F")
    private let svcDevInfo = CBUUID(string: "180A")
    private let char5EUUID = CBUUID(string: "0000005E-0000-1000-8000-00805F9B34FB")
    private let char5FUUID = CBUUID(string: "0000005F-0000-1000-8000-00805F9B34FB")

    override init() {
        super.init()
        // Older versions could leave this on, which may upset the band's pairing with this iPhone.
        if !UserDefaults.standard.bool(forKey: "android_mode_reset") {
            UserDefaults.standard.set(false, forKey: "identify_as_android")
            UserDefaults.standard.set(true, forKey: "android_mode_reset")
        }
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Key

    /// Loads the key only. Opening the app never touches the band.
    private func loadSavedKey() {
        guard candidateKeys.isEmpty else { return }
        if let info = MiFitnessKeyReader.loadManualKey(), let keyHex = info.encryptKeyHex {
            pairingInfo = info
            candidateKeys = [keyHex]
        }
    }

    @discardableResult
    func applyManualAuthKey(_ rawHex: String) -> Bool {
        guard let info = MiFitnessKeyReader.saveManualKey(rawHex), let keyHex = info.encryptKeyHex else {
            appendLog("金鑰格式不對，要 32 個 0-9、a-f 字元")
            return false
        }
        pairingInfo = info
        candidateKeys = [keyHex]
        appendLog("已儲存手動輸入的金鑰")
        connectDirectly()
        return true
    }

    /// Picked by the user, so it also connects.
    func applyMiFitnessFolder(url: URL) {
        MiFitnessKeyReader.clearManualKey()
        candidateKeys = []
        failedHandshakes = 0
        attemptId += 1
        readFolder(url, thenConnectAs: attemptId)
    }

    private func readFolder(_ url: URL, thenConnectAs attempt: Int) {
        guard !isReadingKeys else { return }
        isReadingKeys = true
        connectionStatus = "讀取金鑰中…"
        appendLog("正在讀取小米運動健康資料夾…")
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MiFitnessKeyReader.scanFolder(url: url) }
            }.value
            isReadingKeys = false
            switch result {
            case .success(let info):
                pairingInfo = info
                candidateKeys = info.candidateKeys
                info.scanNotes.prefix(30).reversed().forEach { appendLog("檔案 \($0)") }
                appendLog("找到 \(info.candidateKeys.count) 組候選金鑰，連上手環後會自動比對")
                if attempt == attemptId { openLink() } else { connectionStatus = "手環未連線" }
            case .failure(let error):
                connectionStatus = "找不到金鑰"
                appendLog("讀取資料夾失敗：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Connecting

    /// Only for a tap or the start of a trip. Never call this from a loop or a callback.
    func connectDirectly() {
        guard !isAuthenticated else { return }
        if isLinkActive || autoScan != nil || isReadingKeys {
            appendLog("已經在連線中")
            return
        }
        failedHandshakes = 0
        attemptId += 1
        openLink()
    }

    private func openLink() {
        guard centralManager.state == .poweredOn else {
            connectionStatus = "藍牙\(bluetoothState)"
            appendLog("藍牙\(bluetoothState)，沒有連線")
            return
        }
        guard activePeripheral == nil else { return }
        loadSavedKey()
        guard !candidateKeys.isEmpty else {
            if let url = MiFitnessKeyReader.resolveSavedFolderURL() {
                readFolder(url, thenConnectAs: attemptId)
                return
            }
            connectionStatus = "請先選擇小米運動健康資料夾"
            return
        }

        let connected = centralManager.retrieveConnectedPeripherals(withServices: [svcFE95, svcBattery, svcDevInfo])
        // Never fall back to "any" device: earbuds and watches expose the same battery service.
        if let band = connected.first(where: { Self.isBandName($0.name ?? "") }) ?? lastBand() {
            connect(peripheral: band)
        } else {
            scanAndConnect()
        }
    }

    nonisolated static func isBandName(_ name: String) -> Bool {
        ["band", "xiaomi", "redmi", "小米", "手环", "手環"].contains { name.localizedCaseInsensitiveContains($0) }
    }

    private static let lastBandKey = "last_band_peripheral_id"

    private func lastBand() -> CBPeripheral? {
        guard let saved = UserDefaults.standard.string(forKey: Self.lastBandKey),
              let id = UUID(uuidString: saved) else { return nil }
        return centralManager.retrievePeripherals(withIdentifiers: [id]).first
    }

    /// First connection, or the band is not linked to iOS: look for it and connect by itself.
    private func scanAndConnect() {
        autoScan?.cancel()
        appendLog("iPhone 目前沒有連著手環，開始搜尋")
        startScan()
        autoScan = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.autoScan = nil } }
            for second in 1...20 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.activePeripheral == nil else { return }
                // A few seconds to hear every band nearby, so a neighbour's is not taken by mistake.
                guard second >= 4, let only = self.devices.first else { continue }
                if self.devices.count == 1 {
                    self.appendLog("找到 \(only.name)，自動連線")
                    if let band = self.peripherals[only.id] { self.connect(peripheral: band) }
                } else {
                    self.stopScan()
                    self.connectionStatus = "附近有 \(self.devices.count) 支手環，請選一支"
                    self.appendLog("附近有 \(self.devices.count) 支手環，等你選擇")
                }
                return
            }
            guard !Task.isCancelled, let self, self.activePeripheral == nil else { return }
            self.stopScan()
            self.connectionStatus = "找不到手環"
            self.appendLog("搜尋 20 秒沒有找到手環。打開小米運動健康讓手環連上，再回來按連線")
        }
    }

    func startScan() {
        guard centralManager.state == .poweredOn else {
            appendLog("Bluetooth is not on (\(bluetoothState))")
            return
        }
        devices.removeAll()
        peripherals.removeAll()
        isScanning = true
        connectionStatus = "搜尋中…"
        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func stopScan() {
        centralManager.stopScan()
        isScanning = false
        if activePeripheral == nil {
            connectionStatus = "手環未連線"
        }
    }

    func connect(to device: DiscoveredBandDevice) {
        guard let peripheral = peripherals[device.id], !isLinkActive else { return }
        failedHandshakes = 0
        attemptId += 1
        autoScan?.cancel()
        autoScan = nil
        connect(peripheral: peripheral)
    }

    private func connect(peripheral: CBPeripheral) {
        stopScan()
        activePeripheral = peripheral
        peripheral.delegate = self
        resetLink()
        connectionStatus = "連線中…"
        appendLog("開始連線：\(peripheral.name ?? "手環")")
        centralManager.connect(peripheral, options: nil)
        // Without a deadline iOS keeps the request forever and takes the band from Mi Fitness later.
        startDeadline(for: peripheral)
    }

    /// One deadline from the first request until the band has accepted the key.
    private func startDeadline(for peripheral: CBPeripheral) {
        deadline?.cancel()
        deadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, self.activePeripheral === peripheral, !self.isAuthenticated else { return }
            if peripheral.state == .connected {
                self.handshakeFailed("手環沒有回應驗證")
            } else {
                self.closeLink(status: "連不到手環")
                self.appendLog("15 秒內連不到手環，已取消連線要求")
            }
        }
    }

    /// Lets go of the band, tries once more after a pause, and then stops until the user taps.
    private func handshakeFailed(_ reason: String) {
        failedHandshakes += 1
        appendLog("\(reason)（第 \(failedHandshakes) 次）")
        guard failedHandshakes < Self.maxHandshakes else {
            closeLink(status: "驗證失敗，已停止連線")
            appendLog("失敗 \(failedHandshakes) 次，已停止並放開手環。不會再自動重試")
            return
        }
        closeLink(status: "準備再試一次…")
        let attempt = attemptId
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.attemptId == attempt else { return }
            self.openLink()
        }
    }

    /// The user's "disconnect" button. Also cancels searches, pending requests and retries.
    func disconnect() {
        attemptId += 1
        autoScan?.cancel()
        autoScan = nil
        closeLink(status: "已中斷手環連線")
    }

    /// Ends a trip: puts the band back on standby, then releases Bluetooth even if the app is
    /// about to be suspended.
    func endSession() {
        guard !isInstallingRpk else { return }
        // First of all, so a retry that is waiting its turn gives up too.
        attemptId += 1
        guard isLinkActive || autoScan != nil else { return }
        let attempt = attemptId
        let app = UIApplication.shared
        var background = UIBackgroundTaskIdentifier.invalid
        background = app.beginBackgroundTask { app.endBackgroundTask(background) }
        Task { @MainActor in
            if isAuthenticated {
                writeQueue.removeAll()
                streamer.sendNavIdle()
                for _ in 0..<20 where hasPendingWrites { try? await Task.sleep(nanoseconds: 50_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if attempt == attemptId {
                disconnect()
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
            app.endBackgroundTask(background)
        }
    }

    /// The only way a link ends from our side. Nothing here or in the callbacks reconnects.
    private func closeLink(status: String) {
        deadline?.cancel()
        deadline = nil
        if isScanning { stopScan() }
        if let peripheral = activePeripheral {
            if peripheral.state == .connected, let rx = charRx5E {
                peripheral.setNotifyValue(false, for: rx)
            }
            activePeripheral = nil
            centralManager.cancelPeripheralConnection(peripheral)
            appendLog("已放開手環的藍牙連線")
        }
        charRx5E = nil
        charTx5F = nil
        resetLink()
        connectionStatus = status
    }

    private func resetLink() {
        connectedDeviceName = nil
        authStage = .idle
        isAuthenticated = false
        sessionKeys = nil
        rxBuffer = Data()
        writeQueue.removeAll()
        unackedMass.removeAll()
    }

    /// A saved key goes stale when the band is paired again, so the second and last try uses
    /// every key in the folder.
    private func rejectKeys() {
        let tried = candidateKeys.count
        let wasSavedKey = pairingInfo?.candidateKeys.isEmpty ?? true
        candidateKeys = []
        if wasSavedKey, MiFitnessKeyReader.resolveSavedFolderURL() != nil {
            MiFitnessKeyReader.clearManualKey()
            handshakeFailed("已儲存的金鑰不符，會改讀資料夾")
            return
        }
        closeLink(status: "金鑰不符（試了 \(tried) 組）")
        appendLog("\(tried) 組金鑰都不符，已停止並放開手環。重新配對過的話，先讓小米運動健康同步一次再重選資料夾")
    }

    // MARK: - Band App (streaming and installation)

    func sendNavVector(
        packageName: String = NavilConstants.bandPackage,
        speedKmh: Int,
        distance: String,
        street: String,
        maneuver: String,
        vibrate: Bool,
        vibrateMode: String? = nil,
        orientation: String = "portrait",
        near: Bool = false,
        extras: [String: Any] = [:]
    ) {
        streamer.sendNavVector(
            packageName: packageName,
            speedKmh: speedKmh,
            distance: distance,
            street: street,
            maneuver: maneuver,
            vibrate: vibrate,
            vibrateMode: vibrateMode,
            orientation: orientation,
            near: near,
            extras: extras
        )
    }

    func sendNavIdle() {
        streamer.sendNavIdle()
    }

    func launchBandApp() {
        streamer.launchBandApp()
    }

    func sendNavFrame(jpegData: Data, kind: String = "map") async {
        await streamer.sendNavFrame(jpegData: jpegData, kind: kind)
    }

    func sendPlan(destination: String, next: [NavStepInfo]) {
        streamer.sendPlan(destination: destination, next: next)
    }

    func installBundledRpk() async {
        let rpkInstalled = await installer.install()
        guard rpkInstalled else { return }
        UserDefaults.standard.set(NavilConstants.bandAppVersion, forKey: NavilConstants.bandAppInstalledKey)
        launchBandApp()
        rpkStatus = "手環程式已安裝。在手環的應用列表找「手環導航」"
        if UIApplication.shared.applicationState == .background { endSession() }
    }

    func installBundledWatchface() async {
        await installer.installWatchface()
    }

    // MARK: - Transport Helpers (BLE V2 005E/005F)

    private func writeRaw(_ data: Data) {
        guard let peripheral = activePeripheral, charTx5F != nil else { return }
        let mtu = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        var offset = 0
        while offset < data.count {
            let end = min(offset + mtu, data.count)
            writeQueue.append(data.subdata(in: offset..<end))
            offset = end
        }
        flushWriteQueue()
    }

    /// CoreBluetooth silently drops write-without-response data when its buffer is full,
    /// so only write while it reports room; `peripheralIsReady` resumes the queue.
    private func flushWriteQueue() {
        guard let peripheral = activePeripheral, let tx = charTx5F else { return }
        let writeType: CBCharacteristicWriteType = tx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        while !writeQueue.isEmpty {
            if writeType == .withoutResponse && !peripheral.canSendWriteWithoutResponse { return }
            peripheral.writeValue(writeQueue.removeFirst(), for: tx, type: writeType)
        }
    }

    /// Sends one unencrypted fragment on the Mass channel (RPK upload).
    func sendMassPacket(_ packet: Data) {
        let seq = nextSeq()
        unackedMass.insert(seq)
        writeRaw(MiWearProtocol.encodeDataFrame(
            seq: seq,
            channel: MiWearProtocol.chMass,
            opcode: MiWearProtocol.opPlain,
            payload: packet
        ))
    }

    private func nextSeq() -> UInt8 {
        let s = txSeq
        txSeq = txSeq &+ 1
        return s
    }

    func sendEncryptedCommand(_ plain: Data) {
        guard let keys = sessionKeys else { return }
        let encrypted = MiWearProtocol.aes128Ctr(key: keys.encKey, data: plain)
        let frame = MiWearProtocol.encodeDataFrame(
            seq: nextSeq(),
            channel: MiWearProtocol.chPb,
            opcode: MiWearProtocol.opEncrypted,
            payload: encrypted
        )
        writeRaw(frame)
    }

    private func beginAuthHandshake() {
        guard !candidateKeys.isEmpty, charRx5E != nil, charTx5F != nil else { return }
        txSeq = 2
        authStage = .waitSessionConfig
        connectionStatus = "驗證中…"
        appendLog("BLE V2: sending SessionConfig...")
        writeRaw(MiWearProtocol.sessionConfigFrame)
    }

    private func handleIncomingFrame(_ frame: MiWearProtocol.Frame) {
        if frame.type == MiWearProtocol.pktAck {
            ackCount += 1
            unackedMass.remove(frame.seq)
            return
        }
        if isInstallingRpk && frame.type != MiWearProtocol.pktData {
            appendLog("RPK diag: frame type=\(frame.type) body=\(hex(frame.body))")
        }

        if frame.type == MiWearProtocol.pktData {
            // Auto-ACK every incoming data frame
            writeRaw(MiWearProtocol.encodeAck(seq: frame.seq))
        }

        switch authStage {
        case .waitSessionConfig:
            if frame.type == MiWearProtocol.pktSessionConfig {
                appendLog("BLE V2: SessionConfig reply \(hex(frame.body))")
                var rng = Data(count: 16)
                _ = rng.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
                phoneNonce = rng
                let step1 = MiWearProtocol.buildAuthStep1(phoneNonce: phoneNonce)
                let pkt = MiWearProtocol.encodeDataFrame(seq: 0, channel: MiWearProtocol.chPb, opcode: MiWearProtocol.opPlain, payload: step1)
                authStage = .waitWatchNonce
                appendLog("BLE V2: sending Auth Step 1 (seq=0)...")
                writeRaw(pkt)
            }

        case .waitWatchNonce:
            guard frame.type == MiWearProtocol.pktData,
                  let data = MiWearProtocol.unpackData(frame.body) else { return }
            let cmd = MiWearProtocol.parsePb(data.payload)
            let auth = cmd.firstBytes(3).map(MiWearProtocol.parsePb)
            let wnMsg = auth?.firstBytes(31).map(MiWearProtocol.parsePb)
            guard let watchNonce = wnMsg?.firstBytes(1),
                  let watchHmac = wnMsg?.firstBytes(2) else { return }

            // The band proves which key it holds, so every candidate is checked here, on the phone.
            var matched: (hex: String, keys: MiWearProtocol.SessionKeys)?
            for hex in candidateKeys {
                guard let authKey = Data(hexString: hex), authKey.count == 16 else { continue }
                let derived = MiWearProtocol.deriveSessionKeys(authKey16: authKey, phoneNonce: phoneNonce, watchNonce: watchNonce)
                if MiWearProtocol.verifyWatchHmac(decKey: derived.decKey, watchNonce: watchNonce, phoneNonce: phoneNonce, watchHmac: watchHmac) {
                    matched = (hex, derived)
                    break
                }
            }
            guard let matched else {
                rejectKeys()
                return
            }
            let keys = matched.keys
            if candidateKeys.count > 1 {
                appendLog("金鑰比對成功（來自 \(pairingInfo?.candidateSources[matched.hex] ?? "資料夾")）")
                pairingInfo = MiFitnessKeyReader.saveManualKey(matched.hex)
                candidateKeys = [matched.hex]
            }
            sessionKeys = keys
            // Experiment: once the iOS bond exists, try identifying as Android (0).
            let asAndroid = UserDefaults.standard.bool(forKey: "identify_as_android")
            appendLog("BLE V2: identifying as \(asAndroid ? "Android" : "iOS")")
            let step2 = MiWearProtocol.buildAuthStep2(
                keys: keys,
                phoneNonce: phoneNonce,
                watchNonce: watchNonce,
                phoneModel: UIDevice.current.model,
                region: "ID",
                deviceType: asAndroid ? 0 : 1
            )
            let pkt = MiWearProtocol.encodeDataFrame(seq: 1, channel: MiWearProtocol.chPb, opcode: MiWearProtocol.opPlain, payload: step2)
            authStage = .waitConfirm
            appendLog("BLE V2: Watch HMAC VALID! Sending Auth Step 2 (seq=1)...")
            writeRaw(pkt)

        case .waitConfirm:
            guard frame.type == MiWearProtocol.pktData else { return }
            authStage = .authenticated
            isAuthenticated = true
            failedHandshakes = 0
            deadline?.cancel()
            deadline = nil
            connectionStatus = "手環已連線"
            if let id = activePeripheral?.identifier {
                UserDefaults.standard.set(id.uuidString, forKey: Self.lastBandKey)
            }
            appendLog("BLE V2: AUTH OK! Fetching RpkList...")
            sendEncryptedCommand(MiWearProtocol.buildCommand(type: 20, subtype: 0))
            sendEncryptedCommand(MiWearProtocol.buildCommand(type: 2, subtype: 1))
            sendEncryptedCommand(MiWearProtocol.buildCommand(type: 2, subtype: 2))

        case .authenticated:
            guard frame.type == MiWearProtocol.pktData,
                  let data = MiWearProtocol.unpackData(frame.body),
                  let keys = sessionKeys else { return }
            let decoded = data.opcode == MiWearProtocol.opEncrypted
                ? MiWearProtocol.aes128Ctr(key: keys.decKey, data: data.payload)
                : data.payload
            let cmd = MiWearProtocol.parsePb(decoded)
            if isInstallingRpk, cmd.firstVarint(1) != 8 {
                appendLog("RPK diag: rx \(hex(decoded))")
            }
            if cmd.firstVarint(1) == 2 {
                readSystemInfo(cmd)
            }
            // The wrapping around a band app's message is undocumented, so look for the command itself.
            if cmd.firstVarint(1) == 20, decoded.range(of: Data(NavilConstants.bandEndCommand.utf8)) != nil {
                appendLog("手環按了結束導航")
                onEndPressed?()
                return
            }
            if cmd.firstVarint(1) == 20, let rpkMsg = cmd.firstBytes(22).map(MiWearProtocol.parsePb) {
                if isInstallingRpk, rpkMsg.firstBytes(1) == nil, rpkMsg.firstBytes(3) == nil {
                    lastAppReply = String(hex(decoded).prefix(60))
                }
                if let rpkList = rpkMsg.firstBytes(1).map(MiWearProtocol.parsePb) {
                    // Replaces the old list: pairing the band again wipes its apps.
                    var installed: [String: Data] = [:]
                    for raw in rpkList.bytes[1] ?? [] {
                        let item = MiWearProtocol.parsePb(raw)
                        if let pkg = item.firstString(1), let fp = item.firstBytes(2) { installed[pkg] = fp }
                    }
                    appFingerprints = installed
                    objectWillChange.send()
                    appendLog("RpkList: \(appFingerprints.keys.sorted().joined(separator: ", "))")
                    installer.didReceiveRpkList()
                }
                if let startMsg = rpkMsg.firstBytes(3).map(MiWearProtocol.parsePb),
                   let cmdVal = startMsg.firstVarint(1) {
                    installer.didReceiveInstallStart(code: Int(cmdVal))
                }
            } else if cmd.firstVarint(1) == 22 {
                installer.didReceiveDataUploadAck()
            } else if cmd.firstVarint(1) == 4, let face = cmd.firstBytes(6).map(MiWearProtocol.parsePb) {
                if cmd.firstVarint(2) == 4 {
                    installer.didReceiveWatchfaceInstallStatus(Int(face.firstVarint(5) ?? 0))
                } else if let list = face.firstBytes(1).map(MiWearProtocol.parsePb) {
                    let ids = (list.bytes[1] ?? []).compactMap { MiWearProtocol.parsePb($0).firstString(1) }
                    installer.didReceiveWatchfaceList(ids)
                }
            }

        case .idle:
            break
        }
    }

    private func hex(_ data: Data) -> String {
        data.prefix(256).map { String(format: "%02x", $0) }.joined()
    }

    /// Battery (system 2/1) and firmware version (system 2/2) replies.
    private func readSystemInfo(_ cmd: MiWearProtocol.PbMessage) {
        guard let system = cmd.firstBytes(4).map(MiWearProtocol.parsePb) else { return }
        if cmd.firstVarint(2) == 1,
           let power = system.firstBytes(2).map(MiWearProtocol.parsePb),
           let battery = power.firstBytes(1).map(MiWearProtocol.parsePb),
           let level = battery.firstVarint(1), level <= 100 {
            batteryPercent = Int(level)
        }
        if cmd.firstVarint(2) == 2,
           let info = (system.firstBytes(3) ?? system.firstBytes(2)).map(MiWearProtocol.parsePb),
           let firmware = info.firstString(2) ?? info.firstString(3) {
            firmwareVersion = firmware
        }
    }

    #if DEBUG
    /// Simulator screenshots only: the simulator has no Bluetooth.
    func pretendConnected() {
        isAuthenticated = true
        connectionStatus = "手環已連線"
        connectedDeviceName = "小米手環 10 NFC"
        batteryPercent = 82
        appFingerprints[NavilConstants.bandPackage] = Data([1])
    }
    #endif

    var isBandAppInstalled: Bool { appFingerprints[NavilConstants.bandPackage] != nil }

    func appendLog(_ message: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        NSLog("NavilLog %@", message)
        logs.insert("[\(df.string(from: Date()))] \(message)", at: 0)
        if logs.count > 200 { logs.removeLast() }
    }
}

// MARK: - CBCentralManagerDelegate

extension MiBandBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                bluetoothState = "已開啟"
                loadSavedKey()
            case .poweredOff:
                bluetoothState = "已關閉"
                linkLost("藍牙已關閉")
            case .unauthorized:
                bluetoothState = "沒有權限"
                linkLost("藍牙沒有權限")
            case .unsupported: bluetoothState = "不支援"
            case .resetting: bluetoothState = "重置中"
            case .unknown: bluetoothState = "未知"
            @unknown default: bluetoothState = "未知"
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "未知裝置"
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasXiaomiUUID = serviceUUIDs.contains { ["FE95", "FEE0", "FEE1"].contains($0.uuidString.uppercased()) }
        let nameMatches = Self.isBandName(name)
        let likelyXiaomi = hasXiaomiUUID || nameMatches
        guard likelyXiaomi else { return }

        Task { @MainActor in
            peripherals[peripheral.identifier] = peripheral
            let entry = DiscoveredBandDevice(
                id: peripheral.identifier,
                name: name,
                rssi: RSSI.intValue,
                isLikelyXiaomi: true
            )
            if let idx = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
                devices[idx] = entry
            } else {
                devices.append(entry)
                appendLog("搜尋到 \(name)（訊號 \(RSSI.intValue)）")
            }
            devices.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard peripheral === activePeripheral else { return }
            stopScan()
            connectedDeviceName = peripheral.name ?? "Xiaomi Band"
            connectionStatus = "讀取手環服務…"
            discoveredServices.removeAll()
            charRx5E = nil
            charTx5F = nil
            peripheral.discoverServices([svcFE95])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            guard peripheral === activePeripheral else { return }
            appendLog("連線失敗：\(error?.localizedDescription ?? "原因不明")")
            closeLink(status: "連線失敗")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            guard peripheral === activePeripheral else {
                appendLog("iPhone 確認已斷開")
                return
            }
            let reason = error?.localizedDescription ?? "手環主動斷線"
            if isAuthenticated {
                appendLog("連線中斷：\(reason)。不會自動重連")
                linkLost("手環已斷線，按「連線」恢復")
            } else {
                handshakeFailed("驗證途中斷線：\(reason)")
            }
        }
    }

    private func linkLost(_ status: String) {
        attemptId += 1
        autoScan?.cancel()
        autoScan = nil
        closeLink(status: status)
    }
}

// MARK: - CBPeripheralDelegate

extension MiBandBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard error == nil, let services = peripheral.services else { return }
            discoveredServices = services.map { $0.uuid.uuidString }
            for service in services where service.uuid == svcFE95 {
                peripheral.discoverCharacteristics([char5EUUID, char5FUUID], for: service)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            guard error == nil, let chars = service.characteristics else { return }
            for ch in chars {
                if ch.uuid == char5EUUID {
                    charRx5E = ch
                    peripheral.setNotifyValue(true, for: ch)
                } else if ch.uuid == char5FUUID {
                    charTx5F = ch
                }
            }
            if charRx5E != nil && charTx5F != nil {
                beginAuthHandshake()
            }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            flushWriteQueue()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == char5EUUID, let chunk = characteristic.value else { return }
        Task { @MainActor in
            rxBuffer.append(chunk)
            let result = MiWearProtocol.parseFrames(from: rxBuffer)
            rxBuffer = result.remainder
            for frame in result.frames {
                handleIncomingFrame(frame)
            }
        }
    }
}
