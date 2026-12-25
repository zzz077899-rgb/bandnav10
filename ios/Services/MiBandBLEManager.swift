import Foundation
import CoreBluetooth
import Combine
import Security
import UIKit

/// Native iOS BLE V2 client for Xiaomi Smart Band 10 (`FE95` -> `005E` RX notify / `005F` TX write).
/// Auto-connects directly to an already-paired Mi Band 10 via `retrieveConnectedPeripherals`
/// using the `encryptKey` read from the user-selected `Mi Fitness` folder (zero manual MAC/token).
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
    @Published var batteryPercent: Int?
    @Published var firmwareVersion: String?

    private var centralManager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var charRx5E: CBCharacteristic?
    private var charTx5F: CBCharacteristic?

    private var rxBuffer = Data()
    private var writeQueue: [Data] = []
    /// Band ACKs seen since the RPK installer last reset it.
    var ackCount = 0
    var hasPendingWrites: Bool { !writeQueue.isEmpty }
    private var sessionKeys: MiWearProtocol.SessionKeys?
    private var phoneNonce = Data()
    /// Most likely first. The band's reply decides which one is right.
    private var candidateKeys: [String] = []
    private var isReadingKeys = false
    private var autoScan: Task<Void, Never>?
    /// Consecutive handshakes the band left unanswered.
    private var silentHandshakes = 0
    private var isReauthenticating = false
    /// Set after no key matched, so background retries do not hammer the band.
    private var keyRejected = false
    private var txSeq: UInt8 = 2
    private var handshakeTimeout: Task<Void, Never>?
    /// Overrides the "偽裝成 Android" setting while revealing a freshly installed app.
    private var forceAndroid = false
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
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Zero-Input Folder Auto-Connect

    func loadSavedMiFitnessFolderAndConnect() {
        if let info = MiFitnessKeyReader.loadManualKey(), let keyHex = info.encryptKeyHex {
            pairingInfo = info
            candidateKeys = [keyHex]
            appendLog("使用已儲存的金鑰")
            connectDirectly()
        } else if let url = MiFitnessKeyReader.resolveSavedFolderURL() {
            applyMiFitnessFolder(url: url)
        } else {
            appendLog("請到「設定」選擇小米運動健康資料夾")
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
        connectDirectly(userInitiated: true)
        return true
    }

    func applyMiFitnessFolder(url: URL) {
        guard !isReadingKeys else { return }
        isReadingKeys = true
        keyRejected = false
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
                appendLog("找到 \(info.candidateKeys.count) 組候選金鑰，連上手環後會自動比對")
                connectDirectly(userInitiated: true)
            case .failure(let error):
                connectionStatus = "找不到金鑰"
                appendLog("讀取資料夾失敗：\(error.localizedDescription)")
            }
        }
    }

    /// Grabs the already-paired Mi Band 10 straight from iOS without asking for a MAC address!
    /// `userInitiated` restarts an attempt that is stuck instead of ignoring the tap.
    func connectDirectly(userInitiated: Bool = false) {
        if userInitiated {
            keyRejected = false
            if isAuthenticated {
                appendLog("手環已經連線")
                return
            }
            if let stuck = activePeripheral { drop(stuck) }
        }
        guard !keyRejected, !isReadingKeys else { return }
        guard centralManager.state == .poweredOn else {
            appendLog("Bluetooth is not on (\(bluetoothState))")
            return
        }
        // The stream loop calls this every tick: do not restart an attempt that is already running.
        if let p = activePeripheral, p.state != .disconnected { return }
        guard !candidateKeys.isEmpty else {
            if let url = MiFitnessKeyReader.resolveSavedFolderURL() {
                applyMiFitnessFolder(url: url)
                return
            }
            connectionStatus = "請先選擇小米運動健康資料夾"
            appendLog("Select the Mi Fitness folder first to read the encryptKey.")
            return
        }

        let connected = centralManager.retrieveConnectedPeripherals(withServices: [svcFE95, svcBattery, svcDevInfo])
        // Never fall back to "any" device: earbuds and watches expose the same battery service.
        if let band = connected.first(where: { Self.isBandName($0.name ?? "") }) {
            appendLog("Found a band paired with iOS: \(band.name ?? "Xiaomi Band")")
            connect(peripheral: band)
        } else if let band = lastBand() {
            // A bonded band often stops advertising, so a scan would never find it.
            appendLog("Reconnecting to the last used band...")
            connect(peripheral: band)
            scanIfNotConnected(band, afterNs: 12_000_000_000)
        } else {
            if autoScan != nil && !userInitiated { return }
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

    /// Also scan if the band is slow to answer. The connect request stays pending, so
    /// CoreBluetooth still connects by itself once the band is reachable again.
    private func scanIfNotConnected(_ band: CBPeripheral, afterNs: UInt64) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: afterNs)
            guard let self, self.activePeripheral === band, band.state != .connected else { return }
            self.appendLog("Last used band has not answered yet, scanning too...")
            self.startScan()
        }
    }

    /// First connection, or the band is not linked to iOS: look for it and connect by itself.
    private func scanAndConnect() {
        autoScan?.cancel()
        appendLog("iPhone 目前沒有連著手環，開始搜尋")
        startScan()
        autoScan = Task { @MainActor [weak self] in
            defer { self?.autoScan = nil }
            for second in 1...20 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.activePeripheral == nil else { return }
                // A few seconds to hear every band nearby, so a neighbour's is not taken by mistake.
                guard second >= 4, let only = self.devices.first else { continue }
                if self.devices.count == 1 {
                    self.appendLog("找到 \(only.name)，自動連線")
                    self.connect(to: only)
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
        guard let peripheral = peripherals[device.id] else { return }
        keyRejected = false
        stopScan()
        connect(peripheral: peripheral)
    }

    private func connect(peripheral: CBPeripheral) {
        stopScan()
        if let pending = activePeripheral, pending !== peripheral {
            centralManager.cancelPeripheralConnection(pending)
        }
        activePeripheral = peripheral
        peripheral.delegate = self
        authStage = .idle
        isAuthenticated = false
        sessionKeys = nil
        rxBuffer = Data()
        writeQueue.removeAll()
        connectionStatus = "連線中…"
        centralManager.connect(peripheral, options: nil)
        appendLog("Connecting to \(peripheral.name ?? "Mi Band 10")...")
    }

    func disconnect() {
        guard let peripheral = activePeripheral else { return }
        drop(peripheral)
        connectionStatus = "手環未連線"
        appendLog("Disconnected by user.")
    }

    /// Cancels without auto-reconnect: callbacks for anything but `activePeripheral` are ignored.
    private func drop(_ peripheral: CBPeripheral) {
        activePeripheral = nil
        centralManager.cancelPeripheralConnection(peripheral)
        resetLink()
    }

    private func resetLink() {
        connectedDeviceName = nil
        authStage = .idle
        isAuthenticated = false
        sessionKeys = nil
        rxBuffer = Data()
        writeQueue.removeAll()
    }

    /// A saved key goes stale when the band is paired again, so read the folder once more before giving up.
    private func rejectKeys() {
        let tried = candidateKeys.count
        let wasSavedKey = pairingInfo?.candidateKeys.isEmpty ?? true
        if let peripheral = activePeripheral { drop(peripheral) }
        candidateKeys = []
        if wasSavedKey, let url = MiFitnessKeyReader.resolveSavedFolderURL() {
            appendLog("已儲存的金鑰不符，重新讀取資料夾")
            MiFitnessKeyReader.clearManualKey()
            applyMiFitnessFolder(url: url)
            return
        }
        keyRejected = true
        connectionStatus = "金鑰不符（試了 \(tried) 組）"
        appendLog("手環已回應，但 \(tried) 組金鑰都不符")
    }

    /// A connected but silent band would otherwise stay in "驗證中…" forever.
    /// Cancelling ends in `didDisconnectPeripheral`, which connects again.
    private func watchHandshake(_ peripheral: CBPeripheral) {
        handshakeTimeout?.cancel()
        handshakeTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self,
                  self.activePeripheral === peripheral, !self.isAuthenticated else { return }
            self.silentHandshakes += 1
            self.appendLog("手環沒有回應驗證（第 \(self.silentHandshakes) 次），重新連線")
            self.centralManager.cancelPeripheralConnection(peripheral)
        }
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
        orientation: String = "portrait"
    ) {
        streamer.sendNavVector(
            packageName: packageName,
            speedKmh: speedKmh,
            distance: distance,
            street: street,
            maneuver: maneuver,
            vibrate: vibrate,
            vibrateMode: vibrateMode,
            orientation: orientation
        )
    }

    func sendNavIdle() {
        streamer.sendNavIdle()
    }

    func launchBandApp() {
        streamer.launchBandApp()
    }

    func sendNavFrame(jpegData: Data) async {
        await streamer.sendNavFrame(jpegData: jpegData)
    }

    func installBundledRpk() async {
        await installer.install()
        if rpkStatus?.hasPrefix("RPK OK") == true {
            await revealBandApp()
        }
    }

    /// Mi Band 9 FW 2.3.98 does not open an app installed by an "iOS" phone until it has seen
    /// one Android session, so authenticate as Android once and then switch back.
    private func revealBandApp() async {
        guard !UserDefaults.standard.bool(forKey: "identify_as_android") else { return }
        rpkStatus = "正在啟用手環程式…"
        forceAndroid = true
        let seenAsAndroid = await reauthenticate()
        if seenAsAndroid { try? await Task.sleep(nanoseconds: 3_000_000_000) }
        forceAndroid = false
        let restored = await reauthenticate()
        guard seenAsAndroid, restored else {
            rpkStatus = "已安裝，但啟用失敗。請把「偽裝成 Android」開關一次。"
            appendLog(rpkStatus ?? "")
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        launchBandApp()
        rpkStatus = "手環程式已安裝，可以使用了"
    }

    /// Drops the link and waits for `didDisconnectPeripheral` to bring up a new session.
    private func reauthenticate() async -> Bool {
        guard let peripheral = activePeripheral else { return false }
        isReauthenticating = true
        defer { isReauthenticating = false }
        isAuthenticated = false
        centralManager.cancelPeripheralConnection(peripheral)
        for _ in 0..<400 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if isAuthenticated { return true }
        }
        return false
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
        writeRaw(MiWearProtocol.encodeDataFrame(
            seq: nextSeq(),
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
        connectionStatus = silentHandshakes < 2 ? "驗證中…" : "手環沒回應：到 iPhone 設定關閉藍牙再打開"
        appendLog("BLE V2: sending SessionConfig...")
        writeRaw(MiWearProtocol.sessionConfigFrame)
    }

    private func handleIncomingFrame(_ frame: MiWearProtocol.Frame) {
        if frame.type == MiWearProtocol.pktAck {
            ackCount += 1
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
            let asAndroid = forceAndroid || UserDefaults.standard.bool(forKey: "identify_as_android")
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
            silentHandshakes = 0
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
            if cmd.firstVarint(1) == 20, let rpkMsg = cmd.firstBytes(22).map(MiWearProtocol.parsePb) {
                if let rpkList = rpkMsg.firstBytes(1).map(MiWearProtocol.parsePb) {
                    if let items = rpkList.bytes[1] {
                        for raw in items {
                            let item = MiWearProtocol.parsePb(raw)
                            if let pkg = item.firstString(1), let fp = item.firstBytes(2) {
                                appFingerprints[pkg] = fp
                            }
                        }
                    }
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
                loadSavedMiFitnessFolderAndConnect()
            case .poweredOff: bluetoothState = "已關閉"
            case .unauthorized: bluetoothState = "沒有權限"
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
            watchHandshake(peripheral)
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
            appendLog("Connection failed: \(error?.localizedDescription ?? "unknown")")
            activePeripheral = nil
            resetLink()
            connectionStatus = "連線失敗"
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if activePeripheral == nil { connectDirectly() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            // Disconnects we asked for have already cleared `activePeripheral`.
            guard peripheral === activePeripheral else { return }
            appendLog("Band disconnected: \(error?.localizedDescription ?? "no error")")
            resetLink()
            connectionStatus = "手環未連線"
            // The band needs a moment to close the old session before it answers a new handshake.
            if isReauthenticating || silentHandshakes > 0 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard peripheral === activePeripheral, peripheral.state == .disconnected else { return }
            }
            // A pending connect never times out and also completes while the app is in the background.
            if centralManager.state == .poweredOn { connect(peripheral: peripheral) }
        }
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
