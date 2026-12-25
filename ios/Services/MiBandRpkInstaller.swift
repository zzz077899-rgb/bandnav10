import Foundation

/// Uploads the bundled .rpk over the BLE V2 Mass channel (ch=2), removing the old version first.
@MainActor
final class MiBandRpkInstaller {
    private unowned let link: MiBandBLEManager
    private var rpkListContinuation: CheckedContinuation<Bool, Never>?
    private var rpkApprovalContinuation: CheckedContinuation<Int?, Never>?
    private var dataUploadAckContinuation: CheckedContinuation<Bool, Never>?
    private var watchfaceStatusContinuation: CheckedContinuation<Int?, Never>?
    private var watchfaceListContinuation: CheckedContinuation<[String], Never>?

    init(link: MiBandBLEManager) {
        self.link = link
    }

    // MARK: - Replies routed in by MiBandBLEManager

    func didReceiveRpkList() {
        guard let pending = rpkListContinuation else { return }
        rpkListContinuation = nil
        pending.resume(returning: true)
    }

    func didReceiveInstallStart(code: Int) {
        guard let pending = rpkApprovalContinuation else { return }
        rpkApprovalContinuation = nil
        pending.resume(returning: code)
    }

    func didReceiveDataUploadAck() {
        guard let pending = dataUploadAckContinuation else { return }
        dataUploadAckContinuation = nil
        pending.resume(returning: true)
    }

    // MARK: - Install

    /// True once the band lists the app.
    func install(packageId: String = NavilConstants.bandPackage, maxAttempts: Int = 2) async -> Bool {
        guard link.isAuthenticated, link.hasSessionKeys else {
            report("請先連上手環再安裝。")
            return false
        }
        guard !link.isInstallingRpk else { return false }
        guard let url = Bundle.main.url(forResource: NavilConstants.rpkResourceName, withExtension: "rpk"),
              let rpkData = try? Data(contentsOf: url),
              !rpkData.isEmpty else {
            report("找不到內附的手環程式。")
            return false
        }
        guard !UserDefaults.standard.bool(forKey: "identify_as_android") else {
            report("請先關閉「偽裝成 Android」並重新連線再安裝。")
            return false
        }

        link.isInstallingRpk = true
        link.rpkStatus = "安裝中…"
        defer { link.isInstallingRpk = false }

        for attempt in 1...max(1, maxAttempts) {
            if attempt > 1 {
                link.appendLog("RPK: retrying (\(attempt)/\(maxAttempts))...")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard link.isAuthenticated, link.hasSessionKeys else { break }
            }
            if await installOnce(rpkData, packageId: packageId, isRetry: attempt > 1) {
                await removeOldPackages()
                report("RPK OK | Apps(\(link.appFingerprints.count))")
                return true
            }
        }
        if !link.isAuthenticated {
            report("安裝途中和手環斷線了。請重新連線，手機靠近手環再試一次。")
        }
        return false
    }

    private func installOnce(_ rpkData: Data, packageId: String, isRetry: Bool) async -> Bool {
        link.appendLog("RPK: pre-warm list (\(rpkData.count)B, pkg=\(packageId))...")
        // Never remove anything unless the band is answering app commands.
        guard await refreshRpkListAndWait(timeoutNs: 5_000_000_000) else {
            report("安裝失敗：手環沒有回應程式清單，沒有移除任何東西。")
            return false
        }

        if let oldFp = link.appFingerprints[packageId] {
            // The band finished the previous try late; removing it now would undo that.
            if isRetry { return true }
            // Mi Band 9 FW 2.3.98 ignores in-place overwrites; remove the old RPK first.
            await remove(packageId, fingerprint: oldFp)
            await refreshRpkListAndWait(timeoutNs: 5_000_000_000)
        }

        link.lastAppReply = nil
        let (blob, md5) = MiWearProtocol.buildMassBlob(data: rpkData, dataType: 64)
        link.sendEncryptedCommand(MiWearProtocol.buildRpkInstallRequest(packageId: packageId, fileSize: rpkData.count))
        link.appendLog("RPK: waiting for rpkInstallStart...")
        guard let approved = await waitForRpkApproval(timeoutNs: 10_000_000_000) else {
            report("手環沒有回應安裝要求。")
            return false
        }
        guard approved == 0 else {
            report("手環拒絕安裝（代碼 \(approved)）。")
            return false
        }

        link.appendLog("RPK: approved (cmd=0). Sending DataUploadRequest...")
        link.sendEncryptedCommand(MiWearProtocol.buildDataUploadRequest(md5: md5, fileSize: rpkData.count, dataType: 64))
        guard await waitForDataUploadAck(timeoutNs: 8_000_000_000) else {
            report("手環沒有回應檔案傳輸。")
            return false
        }

        let total = await upload(blob: blob, label: "RPK")
        guard link.isAuthenticated else { return false }
        let confirmed = min(link.ackCount, total)
        let missing = link.unackedMass.count
        link.appendLog("RPK diag: band ACKs=\(link.ackCount) for \(total) chunks, unconfirmed=\(missing)")

        if await waitUntilListed(packageId) { return true }
        guard link.isAuthenticated else { return false }
        report("手環收了檔案但沒有裝起來。大小 \(rpkData.count / 1024) KB，傳輸確認 \(confirmed)/\(total)，手環回覆：\(link.lastAppReply ?? "無")")
        return false
    }

    /// Unpacking takes the band a while, so keep asking instead of judging by one look.
    private func waitUntilListed(_ packageId: String) async -> Bool {
        link.rpkStatus = "手環安裝中，請稍候…"
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && link.isAuthenticated {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            // Only a list that arrives now counts.
            link.appFingerprints.removeValue(forKey: packageId)
            await refreshRpkListAndWait(timeoutNs: 5_000_000_000)
            if link.appFingerprints[packageId] != nil { return true }
        }
        return false
    }

    /// Only touches this project's own earlier apps.
    private func removeOldPackages() async {
        for name in NavilConstants.oldBandPackages {
            if let fingerprint = link.appFingerprints[name] { await remove(name, fingerprint: fingerprint) }
        }
    }

    private func remove(_ packageName: String, fingerprint: Data) async {
        link.appendLog("RPK: removing \(packageName)...")
        link.sendEncryptedCommand(MiWearProtocol.buildThirdPartyRemoveApp(packageName: packageName, fingerprint: fingerprint))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        link.appFingerprints.removeValue(forKey: packageName)
    }

    /// Sends a mass blob in 512-byte chunks and returns the chunk count.
    private func upload(blob: Data, label: String) async -> Int {
        let fragSize = 512
        // The session is opened with a window of 32 packets; stay well inside it.
        let window = 16
        var usesWindow = true
        let total = (blob.count + fragSize - 1) / fragSize
        link.appendLog("\(label): uploading \(total) chunks (\(blob.count)B, frag=\(fragSize)) via ch=2...")
        link.ackCount = 0
        link.unackedMass.removeAll()
        for i in 0..<total {
            let start = i * fragSize
            let end = min(start + fragSize, blob.count)
            let part = blob.subdata(in: start..<end)

            var pkt = Data(capacity: 4 + part.count)
            var totalLE = UInt16(total).littleEndian
            var seqLE = UInt16(i + 1).littleEndian
            pkt.append(Data(bytes: &totalLE, count: 2))
            pkt.append(Data(bytes: &seqLE, count: 2))
            pkt.append(part)

            link.sendMassPacket(pkt)
            while link.hasPendingWrites && link.isAuthenticated {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            if usesWindow, !(await waitForAcks(atMost: window, seconds: 4)) {
                // This band does not confirm every packet, so fall back to pacing alone.
                usesWindow = false
                link.appendLog("\(label) diag: ACKs stalled at chunk \(i + 1), pacing only")
            }
            guard link.isAuthenticated else { break }
            if i == 0 || (i + 1) % 10 == 0 || i == total - 1 {
                link.rpkStatus = "傳送中 \(i + 1)/\(total)…"
                link.appendLog("\(label): chunk \(i + 1)/\(total)")
            }
            try? await Task.sleep(nanoseconds: 90_000_000)
        }
        if usesWindow { _ = await waitForAcks(atMost: 0, seconds: 4) }
        return total
    }

    private func waitForAcks(atMost limit: Int, seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while link.unackedMass.count > limit {
            guard link.isAuthenticated, Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    // MARK: - Watchface

    func didReceiveWatchfaceInstallStatus(_ status: Int) {
        guard let pending = watchfaceStatusContinuation else { return }
        watchfaceStatusContinuation = nil
        pending.resume(returning: status)
    }

    func didReceiveWatchfaceList(_ ids: [String]) {
        guard let pending = watchfaceListContinuation else { return }
        watchfaceListContinuation = nil
        pending.resume(returning: ids)
    }

    /// Uploads the bundled navil.face and makes it the active watchface.
    func installWatchface() async {
        guard link.isAuthenticated, link.hasSessionKeys else {
            report("Connect Mi Band 10 first before installing the watchface.")
            return
        }
        guard !link.isInstallingRpk else { return }
        guard let url = Bundle.main.url(forResource: "navil", withExtension: "face"),
              let face = try? Data(contentsOf: url), !face.isEmpty else {
            report("Bundled navil.face not found.")
            return
        }

        // Like the app list, watchface commands get no reply in Android mode.
        guard !UserDefaults.standard.bool(forKey: "identify_as_android") else {
            report("請先關閉「偽裝成 Android」並重新連線再安裝。")
            return
        }

        link.isInstallingRpk = true
        defer { link.isInstallingRpk = false }
        let id = NavilConstants.watchfaceId

        // Remove an older copy so the band accepts the new one.
        link.sendEncryptedCommand(MiWearProtocol.buildWatchfaceId(subtype: 2, id: id))
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        report("Watchface: requesting install (\(face.count)B)...")
        link.sendEncryptedCommand(MiWearProtocol.buildWatchfaceInstallStart(id: id, size: face.count))
        guard let status = await waitForWatchfaceStatus(timeoutNs: 10_000_000_000) else {
            report("Watchface failed: no reply to the install request.")
            return
        }
        guard status == 0 else {
            report("Watchface failed: band status \(status). Switch to another watchface and retry.")
            return
        }

        let (blob, md5) = MiWearProtocol.buildMassBlob(data: face, dataType: 16)
        link.sendEncryptedCommand(MiWearProtocol.buildDataUploadRequest(md5: md5, fileSize: face.count, dataType: 16))
        guard await waitForDataUploadAck(timeoutNs: 8_000_000_000) else {
            report("Watchface failed: timeout waiting for DataUploadAck.")
            return
        }
        _ = await upload(blob: blob, label: "Watchface")

        link.rpkStatus = "確認中…"
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        link.sendEncryptedCommand(MiWearProtocol.buildWatchfaceId(subtype: 1, id: id))
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let ids = await requestWatchfaceList(timeoutNs: 5_000_000_000)
        report(ids.contains(id) ? "Watchface OK" : "Watchface failed: not in the band list after upload.")
    }

    private func report(_ message: String) {
        link.rpkStatus = message
        link.appendLog(message)
    }

    private func waitForWatchfaceStatus(timeoutNs: UInt64) async -> Int? {
        await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            watchfaceStatusContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let self, let pending = self.watchfaceStatusContinuation else { return }
                self.watchfaceStatusContinuation = nil
                pending.resume(returning: nil)
            }
        }
    }

    private func requestWatchfaceList(timeoutNs: UInt64) async -> [String] {
        link.sendEncryptedCommand(MiWearProtocol.buildCommand(type: 4, subtype: 0))
        return await withCheckedContinuation { (cont: CheckedContinuation<[String], Never>) in
            watchfaceListContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let self, let pending = self.watchfaceListContinuation else { return }
                self.watchfaceListContinuation = nil
                pending.resume(returning: [])
            }
        }
    }

    /// True when the band answered with its app list before the timeout.
    @discardableResult
    private func refreshRpkListAndWait(timeoutNs: UInt64) async -> Bool {
        link.sendEncryptedCommand(MiWearProtocol.buildCommand(type: 20, subtype: 0))
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            rpkListContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let self, let pending = self.rpkListContinuation else { return }
                self.rpkListContinuation = nil
                pending.resume(returning: false)
            }
        }
    }

    private func waitForRpkApproval(timeoutNs: UInt64) async -> Int? {
        await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            rpkApprovalContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let self, let pending = self.rpkApprovalContinuation else { return }
                self.rpkApprovalContinuation = nil
                pending.resume(returning: nil)
            }
        }
    }

    private func waitForDataUploadAck(timeoutNs: UInt64) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            dataUploadAckContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let self, let pending = self.dataUploadAckContinuation else { return }
                self.dataUploadAckContinuation = nil
                pending.resume(returning: false)
            }
        }
    }
}
