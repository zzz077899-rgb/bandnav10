import SwiftUI

struct BandSetupTabView: View {
    @EnvironmentObject private var bleManager: MiBandBLEManager

    @AppStorage(NavilPalette.darkModeKey) private var appDarkMode: Bool = false
    @AppStorage("identify_as_android") private var identifyAsAndroid: Bool = false
    @State private var showFolderPicker: Bool = false
    @State private var keyError: String?
    @State private var manualKeyInput: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("外觀") {
                    Toggle("深色模式", isOn: $appDarkMode)
                }

                Section {
                    Toggle("偽裝成 Android", isOn: $identifyAsAndroid)
                } header: {
                    Text("進階")
                } footer: {
                    Text("安裝手環程式時請保持關閉。若手環上找不到程式，再打開並重新連線。")
                }

                if bleManager.isAuthenticated {
                    Section("連線") {
                        LabeledContent("裝置", value: bleManager.connectedDeviceName ?? bleManager.pairingInfo?.deviceName ?? "Xiaomi Smart Band 10")
                        LabeledContent("狀態", value: "已連線")
                        Button {
                            Task { await bleManager.installBundledRpk() }
                        } label: {
                            Text(bleManager.isInstallingRpk ? "安裝中…" : "安裝／更新手環程式")
                        }
                        .disabled(bleManager.isInstallingRpk)
                        if let rpkStatus = bleManager.rpkStatus {
                            Text(rpkStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("中斷連線", role: .destructive) {
                            bleManager.disconnect()
                        }
                    }
                } else {
                    Section {
                        Button {
                            showFolderPicker = true
                        } label: {
                            Label("選擇小米運動健康資料夾", systemImage: "folder.badge.gearshape")
                        }

                        if let info = bleManager.pairingInfo {
                            LabeledContent("裝置", value: info.deviceName)
                            if let mac = info.macAddress {
                                LabeledContent("MAC", value: mac)
                            }
                            if let preview = info.encryptKeyPreview {
                                LabeledContent("金鑰", value: preview)
                            }
                            LabeledContent("來源", value: info.sourceFile)
                        }

                        if let keyError {
                            Text(keyError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("1. 小米運動健康資料夾")
                    } footer: {
                        Text("選「我的 iPhone」裡的小米運動健康（Mi Fitness）資料夾，只要一次。金鑰只存在這支手機。")
                    }

                    Section {
                        TextField("貼上 32 位金鑰", text: $manualKeyInput)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button("儲存金鑰並連線") {
                            let ok = bleManager.applyManualAuthKey(manualKeyInput)
                            if ok {
                                keyError = nil
                                manualKeyInput = ""
                            } else {
                                keyError = "authKey must be exactly 32 hex characters."
                            }
                        }
                        .disabled(manualKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } header: {
                        Text("手動輸入金鑰")
                    } footer: {
                        Text("上面的資料夾讀不到金鑰時才需要。金鑰等於手環的密碼，不要傳給任何人。")
                    }

                    Section("2. 藍牙連線") {
                        LabeledContent("藍牙", value: bleManager.bluetoothState)
                        LabeledContent("狀態", value: bleManager.connectionStatus)

                        HStack {
                            Button("連線") {
                                bleManager.connectDirectly(userInitiated: true)
                            }
                            .buttonStyle(.borderedProminent)

                            Button(bleManager.isScanning ? "停止搜尋" : "搜尋裝置") {
                                if bleManager.isScanning {
                                    bleManager.stopScan()
                                } else {
                                    bleManager.startScan()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if !bleManager.devices.isEmpty {
                        Section("找到的裝置") {
                            ForEach(bleManager.devices) { device in
                                Button {
                                    bleManager.connect(to: device)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(device.name)
                                                .font(.subheadline.weight(device.isLikelyXiaomi ? .bold : .regular))
                                            Text(device.id.uuidString)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(device.rssi) dBm")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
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
}
