# 69: 浮在桌面上的環礁（原型）

**What to build:** Window 模式（#68）改成桌面擺飾：無框、背景透明、大小隨 agent 數量變化，取代左右雙欄視窗。先以 demo 模式的原型確認外觀，再決定是否正式接上。

- 每個 space 一座沙洲，位置不隨狀態變動；等你回覆／出錯的 agent 站到前面，腳下發光
- hover 顯示資訊卡，點角色開面板，點海面開清單，拖曳移動，右鍵選單調整大小與置頂
- 平時在桌面層，有 agent 需要你或卡片開著時升到最前，不搶焦點

**Blocked by:** 68

**Status:** ready-for-human

## Comments

- 2026-12-30（agent）：原型完成，只在 `ATOLL_DEMO=1` 開放（`DisplayStyle.ornament`）。場景以低解析度點陣圖繪製後整數倍放大（`OrnamentScene.swift`），視窗、卡片與滑鼠處理在 `OrnamentController.swift`。待使用者確認外觀。正式接上時要移除雙欄視窗（`MainWindow.swift` 與各窗格的 `windowed` 分支）
- 2026-12-30（agent）：使用者反映卡片與島的樣式不搭。卡片、泡泡、hover 卡改用同一套像素樣式（`PixelUI.swift`）：沙色階梯外框與指向角色的尾巴、像素按鈕／勾選框／輸入框。窗格共用的圓角改走 `PaneBox`，只有環礁模式切成像素邊角，Island 與 Window 外觀不變
