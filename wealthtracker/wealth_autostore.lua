-- Inventory Atlas v1.0.6: opt-in AutoStore-style deposits to the CURRENT open coffer.
-- No item activation, chest switching, bank operations, or inventory-wide search.
-- Both switches start OFF at each login; only one deposit mode can be enabled.
-- Adapted from the separately provided AutoStore addon: existing itemType filter,
-- skip pinned/container items, MoveToEmptyCofferSlot and bounded retries.
WEALTH = WEALTH or {}
local W = WEALTH

local S = {
  mode = "off", status = "OFF - open a chest, then enable a mode",
  clock = 0, cooldown = 0.30, visible = false, stable = 0,
  running = false, finished = false, nextSlot = 1,
  lastSlot = 0, bagCapacity = 0, cofferCapacity = 0,
  existing = {}, anchors = {}, inFlight = nil, failures = 0,
  moved = 0, skipped = 0, rejected = 0,
  lastReport = nil, session = 0, forceStart = false
}
W.autoStore = S

local function log(message)
  if W.Log then W.Log("Auto deposit: " .. tostring(message)) end
end
local function query(api, method, ...)
  if not api or type(api[method]) ~= "function" then return nil end
  local args = {...}
  local unp = unpack or table.unpack
  local ok, ret = pcall(function() return api[method](api, unp(args)) end)
  if ok then return ret end
  return nil
end
local function validInfo(info)
  return type(info)=="table" and (tonumber(info.itemType or info.item_type or
    info.itemId or info.itemID or info.id or info.type) or 0) > 0
end
local function bagInfo(slot)
  -- AutoStore explicitly uses bagId=1. Some Atlas client builds expose 0.
  -- Do not override X2Bag:GetBagItemInfo globally (unlike AutoStore).
  local a=query(X2Bag,"GetBagItemInfo",1,slot)
  if validInfo(a) then return a end
  a=query(X2Bag,"GetBagItemInfo",0,slot)
  if validInfo(a) then return a end
  a=query(X2Bag,"GetBagItemInfo",slot)
  if validInfo(a) then return a end
  return nil
end
local function cofferInfo(slot)
  return query(X2Coffer,"GetBagItemInfo",slot)
end
local function itemType(info)
  if not validInfo(info) then return nil end
  return tonumber(info.itemType or info.item_type or info.itemId or
    info.itemID or info.id or info.type)
end
local function quantity(info)
  if type(info)~="table" then return 0 end
  return tonumber(info.stack or info.stackCount or info.count or info.quantity or info.amount) or 1
end
local function isTrue(x) return x==true or x==1 end
local function available()
  -- Critical: coffer capacity and saved-data fingerprints stay readable even
  -- after the window closes. Native WINDOW VISIBILITY is mandatory to deposit.
  if not (ADDON and type(ADDON.GetContentMainScriptPosVis)=="function" and
          UIC_COFFER~=nil) then return false end
  local ok,_,_,_,_,vis=pcall(function()
    return ADDON:GetContentMainScriptPosVis(UIC_COFFER)
  end)
  if not ok or not vis then return false end
  if UIC_BANK~=nil then
    local okBank,_,_,_,_,bankVis=pcall(function()
      return ADDON:GetContentMainScriptPosVis(UIC_BANK)
    end)
    if okBank and bankVis then return false end
  end
  return true
end
local function status(message, announce)
  S.status=message
  if announce then log(message) end
  if W.RefreshAutoStoreUI then W.RefreshAutoStoreUI() end
end
local function endRun(message)
  S.running=false
  S.inFlight=nil
  S.finished=true
  status(message, true)
end
function W.SetAutoStoreMode(mode)
  if mode~="all" and mode~="matching" then mode="off" end
  -- Re-clicking the enabled button switches everything OFF.
  if S.mode==mode then mode="off" end
  S.mode=mode
  S.running=false;S.inFlight=nil;S.finished=false
  S.forceStart=mode~="off"
  S.stable=0;S.clock=0
  if mode=="off" then status("OFF - no items will move",true)
  elseif mode=="all" then status("STORE ALL ON - waiting for an open coffer",true)
  else status("MATCH STACKS ON - waiting for an open coffer",true) end
end
local function beginRun()
  if S.mode=="off" or not available() then return end
  if not (X2Bag and type(X2Bag.MoveToEmptyCofferSlot)=="function") then
    endRun("Transfer function unavailable; no items moved")
    return
  end
  local bagCap=tonumber(query(X2Bag,"Capacity"))
  local cofferCap=tonumber(query(X2Coffer,"Capacity"))
  if not bagCap or bagCap<1 or bagCap>1000 or
     not cofferCap or cofferCap<1 or cofferCap>1000 then
    endRun("No readable bag/coffer capacity; transfers blocked")
    return
  end
  local existing={}
  local anchors={}
  -- Track a few original occupied slots to detect a chest swap that the
  -- game never reports through COFFER_INTERACTION_END. Original item types
  -- should remain at those slots during a pure DEPOSIT operation.
  for slot=1,cofferCap do
    local id=itemType(cofferInfo(slot))
    if id and #anchors<4 then anchors[#anchors+1]={slot=slot,id=id} end
  end
  if S.mode=="matching" then
    -- Match the SAME itemType as an item already in the currently-open chest,
    -- just as AutoStore's onlyTransferExistingItems checkbox does.
    for slot=1,cofferCap do
      local id=itemType(cofferInfo(slot))
      if id then existing[id]=true end
    end
    if next(existing)==nil then
      endRun("Matching stacks: chest has no readable item types; moved 0")
      return
    end
  end
  S.session=S.session+1
  S.running=true;S.finished=false;S.forceStart=false
  S.bagCapacity=bagCap;S.cofferCapacity=cofferCap
  S.existing=existing;S.anchors=anchors;S.nextSlot=1;S.inFlight=nil
  S.moved=0;S.skipped=0;S.rejected=0;S.clock=0
  status(S.mode=="all" and "Storing eligible bag items..." or
    "Storing items already found in chest...",true)
end
local function eligible(info)
  local id=itemType(info)
  if not id then return false end
  -- Pocket-chest items should never be accidentally put into another chest.
  -- AutoStore also excludes bag implementations and pinned items.
  if (W.pocketChestCatalog and W.pocketChestCatalog[id]) or
     info.item_impl=="bag" or isTrue(info.pinned) or
     isTrue(info.locked) then return false end
  if S.mode=="matching" and not S.existing[id] then return false end
  return true
end
local function tryMove(slot, info)
  -- Explicitly avoid changing the game state if the native coffer window is
  -- no longer visible. A stale coffer cache must never trigger a transfer.
  if not available() then endRun("Coffer closed: auto deposit stopped") return end
  local ok,err=pcall(function() X2Bag:MoveToEmptyCofferSlot(slot) end)
  if not ok then
    S.rejected=S.rejected+1
    S.nextSlot=slot+1
    S.inFlight=nil
    if S.rejected<=3 then log("Transfer error at bag slot "..slot..": "..tostring(err)) end
    return
  end
  S.inFlight={slot=slot,id=itemType(info),qty=quantity(info),failures=0}
end
function W.AutoStoreTick(dt)
  -- OFF really means no per-frame scanning or coffer-window UI API probes.
  if S.mode=="off" then return end
  S.clock=S.clock+(tonumber(dt) or 0)
  if S.clock<S.cooldown then return end
  S.clock=0
  local visible=available()
  if not visible then
    if S.visible and S.running then
      S.running=false;S.inFlight=nil
      status("Chest closed - stopped after "..S.moved.." transfers",true)
    end
    S.visible=false;S.stable=0;S.finished=false
    return
  end
  if not S.visible then
    S.visible=true;S.stable=0
  end
  S.stable=S.stable+1
  if S.mode=="off" then return end
  if not S.running and not S.finished and S.stable>=2 then
    beginRun()
  end
  if not S.running then return end
  if not available() then endRun("Coffer closed: auto deposit stopped") return end
  if tonumber(query(X2Coffer,"Capacity"))~=S.cofferCapacity then
    endRun("Coffer capacity changed: stopped for safety") return
  end
  if tonumber(query(X2Bag,"Capacity"))~=S.bagCapacity then
    endRun("Bag capacity changed: stopped for safety") return
  end
  for _,anchor in ipairs(S.anchors) do
    if itemType(cofferInfo(anchor.slot))~=anchor.id then
      endRun("Original chest contents changed: stopped for safety")
      return
    end
  end
  if S.inFlight then
    local prior=S.inFlight
    local current=bagInfo(prior.slot)
    local same=itemType(current)==prior.id
    if not same or quantity(current)<prior.qty then
      S.moved=S.moved+1
      S.inFlight=nil
      S.nextSlot=prior.slot+(same and 0 or 1)
      -- Let the existing Atlas snapshot syncing observe normal inventory
      -- changes; never fabricate or write coffer snapshots here.
      if W.scanTimers then W.scanTimers.bag=0.80 end
      if W.autoChest and W.autoChest.source then
        W.autoChest.pendingSync=0.85
      end
    else
      prior.failures=prior.failures+1
      if prior.failures>=3 then
        S.rejected=S.rejected+1
        S.nextSlot=prior.slot+1
        S.inFlight=nil
      else
        tryMove(prior.slot,current)
        if S.inFlight then S.inFlight.failures=prior.failures end
        return
      end
    end
  end
  if not S.running then return end
  -- AutoStore defaults to stopping when no empty coffer slots remain;
  -- the native MoveToEmptyCofferSlot API needs a free target slot.
  local filled=tonumber(query(X2Coffer,"CountItems"))
  if filled and filled>=S.cofferCapacity then
    endRun("Coffer full. "..S.moved.." transfers, "..S.rejected.." rejected")
    return
  end
  for slot=S.nextSlot,S.bagCapacity do
    local info=bagInfo(slot)
    if info and eligible(info) then
      S.nextSlot=slot
      tryMove(slot,info)
      return
    end
    S.skipped=S.skipped+1
  end
  endRun("Finished: "..S.moved.." transferred, "..S.rejected.." rejected")
end
function W.AutoStoreStopForClose()
  S.running=false;S.inFlight=nil;S.visible=false;S.stable=0;S.finished=false
  if S.mode~="off" then status("Coffer closed - waiting for next chest") end
end
