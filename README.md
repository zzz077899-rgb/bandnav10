# 手環導航（小米手環 10 / 10 NFC＋iPhone）

以 [muliaabdi/navil](https://github.com/muliaabdi/navil)（MIT 授權，見 LICENSE）v0.9.30 改成手環 10 版。

改了什麼：212×520 畫面、手環顯示下一條路名、中文介面、支援 Google Maps 分享「路線」連結、分享精確地點時直接開始導航、移除手環 9 專用錶盤。

## 編譯 iPhone App
推到 GitHub 的 `main` 就會自動編譯（Actions → Build iOS IPA），成品是 `BandNav10-iOS-IPA`。未簽名，要用 Sideloadly 或 SideStore 以自己的 Apple ID 安裝，免費帳號 7 天到期。

## 第一次使用
1. 關閉小米運動健康。
2. 開「手環導航」→ 設定 → 選擇小米運動健康資料夾 → 連線。
3. 按「安裝／更新手環程式」。
4. 導航分頁按「模擬行駛」，確認手環有畫面。
5. Google Maps → 分享 → 手環導航。

金鑰等於手環的密碼，只存在 iPhone，不要上傳。`band-app/sign/` 是手環程式的簽名金鑰，也不要上傳。

## 重新編譯手環程式
`cd band-app && npm install && npx aiot build`，再把 `dist/*.rpk` 複製成 `ios/Resources/navil.rpk`。

## 限制
- 不是 Google 的路線。機車用 Valhalla，汽車和步行用 OSRM，圖資是 OpenStreetMap，沒有即時路況；機車待轉、禁行機車請以現場標誌為準。
- 尚未在手環 10 實機驗證。
