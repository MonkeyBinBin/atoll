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
- 2026-12-30（agent）：使用者同意改成一人一島。同 space 的小島共用一片潟湖；子 agent 以木橋接到派出它的 agent，閒置時收回主島並以 `+n` 標示；agent 互傳訊息以紙船、子 agent 完成以沿橋的燈籠表示，抵達時對方跳一下。超過 8 座島自動縮小一級。燈籠已由狀態變化觸發；紙船目前是 demo 定時播放，正式接上時要從收件者對話紀錄的 `<hc from="…">` 判斷。`ATOLL_DEMO_CREW=n` 在 demo 多加 n 個 agent（截圖用的預設 demo 不變）
- 2026-12-30（agent）：點角色改成角色開口說話（`TalkBubble.swift`）：米白對話泡泡、逐字說話、以選項清單回答權限與提問，可直接回話。要批准的內容一律完整、立即顯示。原面板保留在泡泡的「Terminal」按鈕（或 ⌘F）後面，Esc 退回泡泡，再按一次關閉
- 2026-12-30（agent）：完整面板改成獨立的像素復古電腦（`RetroComputer.swift`），不再是卡片：可拖曳、縮放並記住位置，點別處不關閉，Esc／⌘W／✕ 關閉；開著時點其他角色會切到該 agent。未送出的文字在關閉或切換後保留
- 2026-12-30（agent）：清單改成立在島旁的木製告示牌（`NoticeBoard.swift`），每個 agent 一張紙條，需要你的用黃紙，選取的那張展開細節；快捷鍵與清單相同。啟動表單與 Today 仍是沙色外框的深色卡片
- 2026-12-30（agent）：啟動表單改成招募卷軸，工具直接挑角色；Today 改成航海日誌（`PaperPanes.swift`）。啟動表單沿用 `LaunchFormView` 的邏輯，只換外觀。環礁模式已沒有沿用動態島深色卡片的窗格，只剩 hover 資訊卡是深色底
- 2026-12-30（agent）：使用者同意外觀，正式接上。
  - 不再限 demo：Settings › Display 與 menu bar 可切換；雙欄視窗（#68 的 Window，`MainWindow.swift` 與 `windowed` 分支）移除，存過 `window` 的設定改為環礁
  - 紙船：Herdr 不回報訊息，agent 開始新一輪時（`MessageTracker`）讀一次對話紀錄結尾，由 `<hc from="…">` 得知寄件者。只有環礁模式會讀；回合進行中送達的訊息不會觸發
  - hover 資訊卡改為米白像素樣式；提醒時角色會再冒一次泡泡
  - CPU：海面與角色分開重繪，角色靜置 4 秒後改為緩慢呼吸
