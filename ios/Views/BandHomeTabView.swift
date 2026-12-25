import SwiftUI

struct BandHomeTabView: View {
    @EnvironmentObject private var navEngine: NavigationEngine
    @EnvironmentObject private var bleManager: MiBandBLEManager
    @AppStorage("hud_without_route") private var hudWithoutRoute = false
    @AppStorage("band_orientation") private var bandOrientation = "portrait"
    @AppStorage(BandLayout.key) private var bandLayout = BandLayout.turn
    @State private var showFolderPicker = false

    private let strap = Color(light: 0xCFD3CE, dark: 0x5A6166)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(spacing: 22) {
                    mainAction
                    options
                }
                .padding(20)
            }
        }
        .background(Color.ground.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerView { result in
                if case .success(let url) = result { bleManager.applyMiFitnessFolder(url: url) }
            }
        }
    }

    /// The band lies on the page as it does on a wrist, its strap running off the top edge.
    private var hero: some View {
        HStack(alignment: .bottom, spacing: 22) {
            ZStack {
                UnevenRoundedRectangle(bottomLeadingRadius: 34, bottomTrailingRadius: 34, style: .continuous)
                    .fill(strap)
                    .frame(width: 112, height: 540)
                BandScreen(width: 150)
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
            }
            .frame(width: 164, height: 500, alignment: .center)

            VStack(alignment: .leading, spacing: 14) {
                Text(bleManager.connectionStatus)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(bleManager.connectedDeviceName ?? "小米手環 10")
                    if bleManager.isAuthenticated, let battery = bleManager.batteryPercent {
                        Label("電量 \(battery)%", systemImage: battery > 20 ? "battery.75percent" : "battery.25percent")
                    }
                    if bleManager.isAuthenticated, let firmware = bleManager.firmwareVersion {
                        Text("韌體 \(firmware)")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.quiet)
            }
            .padding(.bottom, 92)
            Spacer(minLength: 0)
        }
        .padding(.leading, 24)
        .padding(.trailing, 16)
    }

    @ViewBuilder private var mainAction: some View {
        VStack(alignment: .leading, spacing: 10) {
            if bleManager.isInstallingRpk {
                ProgressView().frame(maxWidth: .infinity, minHeight: 54)
            } else if bleManager.isAuthenticated, bleManager.isBandAppInstalled {
                Button("在手環打開導航") { bleManager.launchBandApp() }.buttonStyle(MainButtonStyle())
            } else if bleManager.isAuthenticated {
                Button("安裝手環程式") { install() }.buttonStyle(MainButtonStyle())
            } else if bleManager.pairingInfo == nil {
                Button("選擇小米運動健康資料夾") { showFolderPicker = true }.buttonStyle(MainButtonStyle())
                note("只要一次。選「我的 iPhone」裡的 Mi Fitness，用來讀取手環金鑰。金鑰只留在這支手機。")
            } else if bleManager.isLinkActive {
                ProgressView().frame(maxWidth: .infinity, minHeight: 54)
            } else {
                if bleManager.devices.count > 1 {
                    ForEach(bleManager.devices) { device in
                        Button(device.name) { bleManager.connect(to: device) }.buttonStyle(QuietButtonStyle(fill: .panel))
                    }
                }
                Button("連線") { bleManager.connectDirectly() }.buttonStyle(MainButtonStyle())
                note("按了才會連線。結束導航、離開 App 或閒置 2 分鐘，都會自動放開手環。")
            }
            if bleManager.isLinkActive || bleManager.isScanning {
                Button("中斷手環連線") { bleManager.disconnect() }
                    .buttonStyle(QuietButtonStyle(fill: .panel, label: .warning))
                    .disabled(bleManager.isInstallingRpk)
            }
            if let status = bleManager.rpkStatus { note(status) }
        }
    }

    private var options: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("手環畫面")
                    if bandOrientation == "landscape" {
                        Text("直向才能切換").font(.footnote).foregroundStyle(Color.quiet)
                    }
                }
                Spacer()
                Picker("手環畫面", selection: $bandLayout) {
                    Text("轉彎指示").tag(BandLayout.turn)
                    Text("小地圖").tag(BandLayout.map)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                .disabled(bandOrientation == "landscape")
            }
            .frame(minHeight: 60)
            Divider().overlay(Color.hairline)
            HStack {
                Text("手環畫面方向")
                Spacer()
                Picker("手環畫面方向", selection: $bandOrientation) {
                    Text("直向").tag("portrait")
                    Text("橫向").tag("landscape")
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }
            .frame(minHeight: 60)
            Divider().overlay(Color.hairline)
            Toggle(isOn: $hudWithoutRoute) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("沒有導航也顯示時速")
                    Text("會持續使用定位，比較耗電").font(.footnote).foregroundStyle(Color.quiet)
                }
            }
            .tint(.signGreen)
            .frame(minHeight: 68)
            if bleManager.isAuthenticated {
                Divider().overlay(Color.hairline)
                Button { install() } label: {
                    HStack {
                        Text(bleManager.isBandAppInstalled ? "重新安裝手環程式" : "安裝手環程式")
                        Spacer()
                    }
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .disabled(bleManager.isInstallingRpk)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onChange(of: bandOrientation) { _, value in sendOrientation(value) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Color.quiet)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func install() { Task { await bleManager.installBundledRpk() } }

    private func sendOrientation(_ value: String) {
        // A vector packet takes the band out of standby, so only send one while streaming.
        guard bleManager.isAuthenticated, navEngine.isNavigating || hudWithoutRoute else { return }
        bleManager.sendNavVector(
            speedKmh: navEngine.speedKmh,
            distance: navEngine.currentStep?.formattedDistance ?? "-- m",
            street: navEngine.currentStep?.streetName ?? "",
            maneuver: navEngine.currentStep?.maneuver.velaKey ?? "STRAIGHT",
            vibrate: false,
            orientation: value
        )
    }
}
