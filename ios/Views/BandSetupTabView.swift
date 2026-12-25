import SwiftUI
import UIKit

struct BandSetupTabView: View {
    @EnvironmentObject private var bleManager: MiBandBLEManager
    @AppStorage(AppSettings.darkModeKey) private var appDarkMode = false
    @AppStorage("identify_as_android") private var identifyAsAndroid = false
    @AppStorage(NavilConstants.bandAppInstalledKey) private var installedBandApp = ""
    @State private var showFolderPicker = false
    @State private var keyError: String?
    @State private var manualKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("手環導航", value: Self.appVersion)
                    LabeledContent("手環上的程式", value: installedBandApp.isEmpty ? "未知" : installedBandApp)
                } header: {
                    Text("版本")
                } footer: {
                    if installedBandApp != NavilConstants.bandAppVersion {
                        Text("這版 App 附的手環程式是 \(NavilConstants.bandAppVersion)。請到「手環」分頁連線後安裝。")
                            .foregroundStyle(Color.warning)
                    } else {
                        Text("手環程式是最新的。")
                    }
                }
                .listRowBackground(Color.panel)

                Section {
                    Button { showFolderPicker = true } label: {
                        LabeledContent("小米運動健康資料夾") {
                            Text(bleManager.pairingInfo?.encryptKeyPreview ?? "選擇")
                        }
                    }
                    .foregroundStyle(Color.ink)
                } header: {
                    Text("手環金鑰")
                } footer: {
                    Text(keyError ?? "選「我的 iPhone」裡的 Mi Fitness 資料夾。重新配對手環後要再選一次。")
                        .foregroundStyle(keyError == nil ? Color.quiet : Color.warning)
                }
                .listRowBackground(Color.panel)

                Section("外觀") {
                    Toggle("深色模式", isOn: $appDarkMode).tint(.signGreen)
                }
                .listRowBackground(Color.panel)

                Section {
                    NavigationLink("找不到手環") { DeviceSearchView() }
                    NavigationLink("連線紀錄") { ConnectionLogView() }
                } header: {
                    Text("連線有問題時")
                }
                .listRowBackground(Color.panel)

                Section {
                    Toggle("偽裝成 Android", isOn: $identifyAsAndroid).tint(.signGreen)
                } footer: {
                    Text("請保持關閉。打開後可能弄亂手環和這支 iPhone 的配對，讓小米運動健康也連不上。")
                }
                .listRowBackground(Color.panel)

                Section {
                    SecureField("32 位金鑰", text: $manualKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("儲存金鑰並連線") {
                        if bleManager.applyManualAuthKey(manualKey) {
                            manualKey = ""
                            keyError = nil
                        } else {
                            keyError = "金鑰要剛好 32 個字，只能有 0–9 和 a–f。"
                        }
                    }
                    .disabled(manualKey.isEmpty)
                } header: {
                    Text("手動輸入金鑰")
                } footer: {
                    Text("上面的資料夾讀不到金鑰時才需要。金鑰等於手環的密碼，不要傳給任何人。")
                }
                .listRowBackground(Color.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("設定")
            .sheet(isPresented: $showFolderPicker) {
                FolderPickerView { result in
                    switch result {
                    case .success(let url):
                        keyError = nil
                        bleManager.applyMiFitnessFolder(url: url)
                    case .failure(let error):
                        keyError = error.localizedDescription
                    }
                }
            }
        }
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}

private struct DeviceSearchView: View {
    @EnvironmentObject private var bleManager: MiBandBLEManager

    var body: some View {
        List {
            Section {
                LabeledContent("藍牙", value: bleManager.bluetoothState)
                LabeledContent("狀態", value: bleManager.connectionStatus)
                Button(bleManager.isScanning ? "停止搜尋" : "搜尋附近的手環") {
                    bleManager.isScanning ? bleManager.stopScan() : bleManager.startScan()
                }
            } footer: {
                Text("搜尋不到時，代表手環可能正連著小米運動健康或其他裝置。")
            }
            .listRowBackground(Color.panel)

            if !bleManager.devices.isEmpty {
                Section("附近的手環") {
                    ForEach(bleManager.devices) { device in
                        Button { bleManager.connect(to: device) } label: {
                            LabeledContent(device.name, value: device.rssi > -65 ? "很近" : device.rssi > -80 ? "附近" : "較遠")
                        }
                        .foregroundStyle(Color.ink)
                    }
                }
                .listRowBackground(Color.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle("找不到手環")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if bleManager.isScanning { bleManager.disconnect() } }
    }
}

private struct ConnectionLogView: View {
    @EnvironmentObject private var bleManager: MiBandBLEManager
    @State private var copied = false

    var body: some View {
        List {
            if bleManager.logs.isEmpty {
                Text("連線後，這裡會出現每一步的紀錄。").foregroundStyle(Color.quiet)
            }
            ForEach(Array(bleManager.logs.enumerated()), id: \.offset) { _, line in
                Text(line).font(.footnote).textSelection(.enabled)
            }
            .listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle("連線紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(copied ? "已複製" : "複製") {
                UIPasteboard.general.string = bleManager.logs.joined(separator: "\n")
                copied = true
            }
            .disabled(bleManager.logs.isEmpty)
        }
    }
}
