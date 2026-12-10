-- Main startup / events for ArcheRage Wealth Tracker.
WEALTH = WEALTH or {}
local W = WEALTH

-- Explicit imports are required in the ArcheRage addon environment.
local apiNames = {"BAG", "BANK", "COFFER", "ITEM", "INTERACTION", "AUCTION", "CHAT"}
for _, name in ipairs(apiNames) do
  if ADDON and ADDON.ImportAPI and API_TYPE and API_TYPE[name] then
    pcall(function() ADDON:ImportAPI(API_TYPE[name].id) end)
  end
end
for _, name in ipairs({"WINDOW", "EMPTY_WIDGET", "LABEL", "BUTTON", "EDITBOX", "X2_EDITBOX", "COLOR_DRAWABLE", "ICON_DRAWABLE", "TEXT_STYLE"}) do
  if ADDON and ADDON.ImportObject and OBJECT_TYPE and OBJECT_TYPE[name] then
    pcall(function() ADDON:ImportObject(OBJECT_TYPE[name]) end)
  end
end

local initialized = false
local function startup()
  if initialized then return end
  initialized = true
  W.LoadAll()
  W.QueueTradeAudit()
  W.InitUI(true) -- launcher only; dashboard is lazy-loaded on first ATLAS click
  if W.EnsureAHListener then W.EnsureAHListener() end
  W.RebuildPriceQueue(false)
  W.scanTimers.bag = 1.0 -- settle the bag after entering world
  -- The always-visible launcher window owns OnUpdate (see wealth_ui.lua).
  -- No UIParent:CreateWidget runner: that method does not exist on this client.
  if not W.ui.launcher then
    W.Log("Launcher unavailable; background updates and price queue cannot run")
  end
  W.Log("Loaded. Open the Wealth Tracker window to view items and market value")
end

function W.Tick(dt)
  if dt < 0 or dt > 10 then dt = 0.1 end
  for source, delay in pairs(W.scanTimers) do
    if delay >= 0 then
      W.scanTimers[source] = delay - dt
      if W.scanTimers[source] < 0 then
        if source == "coffer" then
          -- Legacy timer unused: AutoChestTick verifies identity before write.
        else W.Scan(source, {autoSync=true}) end
      end
    end
  end
  W.CheckArmedChest(dt)
  if W.PocketTestTick then W.PocketTestTick(dt) end
  if W.PocketWatchManualTick then W.PocketWatchManualTick(dt) end
  if W.AutoChestTick then W.AutoChestTick(dt) end
  if W.AutoStoreTick then W.AutoStoreTick(dt) end
  if W.TickNativeIcons then W.TickNativeIcons(dt) end
  if W.TradeAuditStep then W.TradeAuditStep(dt) end
  -- Passive read-only watch works even if the client sends no AH UI event.
  if W.PollAHResults then W.PollAHResults(dt) end
  if W.CheckSingleAHSearch then W.CheckSingleAHSearch(dt) end
  if W.CheckAHBatch then W.CheckAHBatch(dt) end
  if W.CheckManualAHWatch then W.CheckManualAHWatch(dt) end
  W.priceTick = W.priceTick + dt
  if W.priceTick >= 0.70 then
    W.priceTick = 0
    W.PriceStep()
  end
end
local function schedule(source, wait)
  if not initialized then return end
  W.scanTimers[source] = tonumber(wait) or 0.65
end

local function onCofferStart()
  if not initialized then return end
  W.cofferOpen = true
  if W.PocketTestCofferOpened then W.PocketTestCofferOpened() end
  if W.PocketWatchManualEvent then W.PocketWatchManualEvent("COFFER_INTERACTION_START") end
  if W.AutoCofferOpened then W.AutoCofferOpened() end
  -- Manual arming remains available as a last-resort recovery path.
  if W.RefreshUI then W.RefreshUI() end
end
local function onCofferEnd()
  if W.PocketWatchManualEvent then W.PocketWatchManualEvent("COFFER_INTERACTION_END") end
  if W.AutoCofferClosed then W.AutoCofferClosed() end
  W.cofferOpen = false
  if W.AutoStoreStopForClose then W.AutoStoreStopForClose() end
  W.activeChest = nil
  W.scanTimers.coffer = -1
end
local function onCofferUpdate()
  if W.PocketWatchManualEvent then W.PocketWatchManualEvent("COFFER_UPDATE") end
  if W.AutoCofferUpdated then W.AutoCofferUpdated() end
end
local function onBankUpdate()
  schedule("bank", 0.8)
end
local function onBagUpdate()
  schedule("bag", 0.75)
end
local function register(name, fn)
  if UIParent and UIParent.SetEventHandler and UIEVENT_TYPE and UIEVENT_TYPE[name] then
    pcall(function() UIParent:SetEventHandler(UIEVENT_TYPE[name], fn) end)
    if UIParent.RegisterEvent then
      pcall(function() UIParent:RegisterEvent(UIEVENT_TYPE[name]) end)
    end
  end
end
register("ENTERED_WORLD", startup)
register("BAG_UPDATE", onBagUpdate)
register("BANK_UPDATE", onBankUpdate)
-- Register coffer events on the addon's own window rather than overwriting
-- handlers on the shared UIParent, where other addons can clobber them.
function W.RegisterChestEvents(widget)
  if not widget or not widget.SetEventHandler or not UIEVENT_TYPE then return end
  local events = {
    COFFER_INTERACTION_START = onCofferStart,
    COFFER_INTERACTION_END = onCofferEnd,
    COFFER_UPDATE = onCofferUpdate,
    COFFER_TAB_SWITCHED = function(...)
      if W.PocketWatchManualEvent then W.PocketWatchManualEvent("COFFER_TAB_SWITCHED") end
      return onCofferUpdate(...)
    end,
  }
  for name, handler in pairs(events) do
    local event = UIEVENT_TYPE[name]
    if event then
      local ok, err = pcall(function()
        widget:SetEventHandler(event, handler)
        if widget.RegisterEvent then widget:RegisterEvent(event) end
      end)
      if not ok then W.Log("Unable to register " .. name .. ": " .. tostring(err)) end
    end
  end
end

-- Some ArcheRage clients load addons after ENTERED_WORLD. A small immediate
-- initialization is attempted only if a UIParent is already available.
-- Event-based startup remains the primary path.

-- Event registration for SearchAuctionArticle's asynchronous response.
-- In this 10.0 client the native top-level "window" objects do NOT expose
-- RegisterEvent(), which caused v0.1.12 to refuse every search. The game's
-- UIParent:SetEventHandler API is the documented registration path and is
-- already used by this addon for world/bag/bank events. It does not require
-- UIParent:RegisterEvent to be present.
--
-- Do not make a search unless registration itself succeeds. The listener
-- response is diagnostic ONLY; it must not write unverified market prices.
function W.EnsureAHListener()
  if (W.ahEventSubscriptions or 0) > 0 then return true end
  if W.ahListenerAttempted then return false end
  W.ahListenerAttempted = true
  local event = UIEVENT_TYPE and UIEVENT_TYPE.AUCTION_ITEM_SEARCHED or 'AUCTION_ITEM_SEARCHED'
  if not (UIParent and type(UIParent.SetEventHandler) == 'function') then
    W.Log('AH listener FAILED: UIParent:SetEventHandler is unavailable; no search requests allowed')
    return false
  end
  W.ahEventCallback = function(...)
    if W.OnAHSearchEvent then W.OnAHSearchEvent('UIParent', ...) end
  end
  local ok, result = pcall(function()
    return UIParent:SetEventHandler(event, W.ahEventCallback)
  end)
  if ok and result ~= false then
    W.ahEventSubscriptions = 1
    W.Log('AH listener REGISTERED via UIParent:SetEventHandler(' .. tostring(event) ..
      '); awaiting live event-delivery verification')
    return true
  end
  W.Log('AH listener FAILED: ' .. tostring(result) .. '; no search requests allowed')
  W.ahEventCallback = nil
  return false
end
