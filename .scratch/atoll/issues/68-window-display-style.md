# 68: 可切換成一般桌面視窗的顯示方式

**What to build:** 目前只能以動態島呈現。加上顯示方式設定，讓 Atoll 也能像一般應用程式顯示在桌面。

- Settings › Display「Show Atoll as」：Island（預設）／Window；menu bar 選單可直接切換，立即生效並記住
- Window：標準視窗（可縮放、最小化、全螢幕、記住位置），左邊清單、右邊面板／啟動表單／Today；有 Dock 圖示與應用程式選單
- 關閉視窗不結束 Atoll；Dock 圖示、menu bar、全域快捷鍵、通知都能叫回視窗
- 一次只有一種顯示方式，Island 的行為不變

**Blocked by:** None

**Status:** resolved

## Comments

- 2026-12-30（agent）：實作。
  - `AppSettings.displayStyle`（UserDefaults `displayStyle`）；`IslandModel.windowed`。`mode` 由兩種顯示方式共用，Window 不會進入 `.collapsed`，收合一律回到 `.list`
  - `IslandView` 在 Window 模式不渲染任何窗格：否則隱藏的動態島裡會有第二份面板，同一個 quick reply／queue 請求會送出兩次
  - 按鍵處理從 `IslandController` 抽到 `KeyCommands`，兩邊共用
  - space 篩選在 Island 只影響收合列，在 Window 沒有收合列，改為篩選清單（需要注意的 agent 仍會顯示）
  - Window 模式沒有對話泡泡、hover card 與 Decorations
  - activation policy 在執行中切換（`.accessory`／`.regular`），`LSUIElement` 不變
- 2026-12-30（agent）：清單選取原本記 index，清單自動重排後 `⌘Y`／`⌘N` 可能回應到換進該列的另一個 agent（Island 原有，Window 的清單長時間開著更容易發生）。改記 agent 位址；選取的 agent 離開清單後不選任何列，按方向鍵才重新選取
- 2026-12-30（agent）：Window 由浮動環礁取代並移除，見 #69
