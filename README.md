# 手環導航（小米手環 10 / 10 NFC＋iPhone）

以 [muliaabdi/navil](https://github.com/muliaabdi/navil)（MIT 授權，見 LICENSE）v0.9.30 改成手環 10 版。

手環導航畫面有四頁，上下滑切換（參考 Apple Watch 的導航方式）：

1. 全程總覽：剩餘時間、里程、整條路線
2. 地圖：下一個轉彎、紅點位置、速限、時速、抵達時間（預設）
3. 下一個轉彎：大箭頭和距離，以及再下一個轉彎
4. 路線清單：接下來三個轉彎，按兩次「結束」可從手環結束導航

點一下地圖頁會到轉彎頁，再點一下回來。快轉彎時會自動換成滿版轉彎提示。震動分左右：左轉短震兩下，右轉短震三下，迴轉長震兩下，抵達長震一下。

手機可以鎖屏或切到別的 App，導航會繼續更新；但不要從多工畫面把「手環導航」滑掉。手環 10 秒沒收到更新時會顯示「位置未更新」。

偏離路線時會自動重算：轉錯路或離開路線約 3 秒、騎反方向約 6 秒。重算會優先順著目前的行進方向。手環顯示「重新規劃中」並短震一下；失敗會顯示「路線更新失敗」，4、8、15 秒後再試。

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
先把簽章放回 `band-app/sign/release/`（`private.pem`、`certificate.pem`）。沒放的話，編譯工具會改用內建的公用簽章，而且不報錯。

`cd band-app && npm install && npx aiot release`（改圖片或顏色先跑 `python3 scripts/make_assets.py`），再把 `dist/*.rpk` 複製成 `ios/Resources/navil.rpk`，用 `python3 band-app/scripts/check_rpk.py ios/Resources/navil.rpk` 檢查簽章和大小（上限 90 KB）。

## 限制
- 不是 Google 的路線。機車用 Valhalla，單車、汽車和步行用 OSRM，圖資是 OpenStreetMap，沒有即時路況；機車待轉、禁行機車請以現場標誌為準。
- 速限、測速照相、紅綠燈來自 OpenStreetMap，不是每條路都有標，也可能過期；請以現場標誌為準。紅綠燈只有位置，沒有燈號狀態。
- 尚未在手環 10 實機驗證，尤其是滑動換頁，以及「結束」回傳手機（訊息格式沒有公開文件）。
