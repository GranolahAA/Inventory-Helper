-- Inventory Atlas for ArcheRage. Inventory data, auction quote and storage logic.
-- Pocket Chest v1.0.6: opt-in auto-deposit to the open coffer using AutoStore transfer logic.
WEALTH = WEALTH or {}
local W = WEALTH
W.version = "1.0.7"
W.snapshots = {}
W.prices = {}
W.freshPrices = {} -- quotes collected during this game session; cached quotes are marked older
W.ahAutoCapturePending = nil -- retained for backward compatibility with prior state
W.lastAHCaptureFingerprint = nil
-- Native AUCTION_ITEM_SEARCHED is not consistently dispatched to addon windows.
-- Observe read-only AH result accessors instead, after results have stabilized.
W.ahPollClock = 0
W.ahPollInitialized = false
W.ahObservedFingerprint = nil
W.ahCandidateFingerprint = nil
W.ahCandidateSamples = 0
W.ahAutoCaptureCount = 0
W.ahSearchCooldown = 0
W.ahSingleProbe = nil
W.ahManualWatch = nil -- diagnostic watch for a normal, player-initiated AH search
W.ahEventSubscriptions = 0
W.ahProbeVariant = 1 -- prior single-request diagnostics retained for troubleshooting
W.ahBatch = nil -- full inventory batch; explicit start only and saved checkpoints
W.ahBatchAttempted = {} -- legacy diagnostics only; full scan stores separate attempts
W.priceQueue = {}
W.priceCursor = 1
W.priceTick = 0
W.changed = false
W.selectedChest = 1
-- Number of *discovered* locations; zero on first install. Never preload
-- the publisher's chest layout. Versioned registry tracks IDs above legacy 20/10.
W.maxChests = 20 -- migration read limit only (pre-1.0 furniture slots)
W.housingCount = 0
W.pocketCount = 0
W.MAX_DISCOVERED_PER_KIND = 256
W.selectedStorageKind = "housing"
W.selectedHousing = 1
W.selectedPocket = 1
W.storageLabels = {}
W.sourceLastSeen = {}
W.lastChestMatch = nil
W.pendingChestConflict = nil
W.stacksRead = 0
-- Chest descriptions come from the game, or the player's own labels.
-- There is deliberately no assumed list of owned pocket-storage types.
W.pocketCatalog = {}
W.armedChest = nil
W.cofferOpen = false
W.activeChest = nil
W.armedBaseline = nil
W.cofferProbeTick = 0
W.lastChestMessage = "Inventory Atlas ready. Open a chest to recognize or register it."
W.autoChest = {source=nil, mode=nil, eventOpen=false, clock=0, syncClock=0,
  pendingSync=-1, fingerprint=nil, candidate=nil, candidateCount=0,
  eventAttempts=0, lastStatus=nil, registeredSession=false,
  newProbeSignature=nil, newProbeCount=0, announcedUnknown=nil,
  transitionProof=nil}

W.scanTimers = { bag = -1, bank = -1, coffer = -1 }
W.saveTick = -1
W.priceInProgress = false
W.lastPriceError = nil
W.priceOutcomes = {positive=0, zero=0, empty=0, unexpected=0, errors=0}
W.ahDebugRequest = nil
W.ahDebugQueue = {}
W.ahWatch = 0
W.ahEventReceived = false
W.priceEmptyStreak = 0
W.priceAutoPaused = true -- legacy GetLowestPrice consistently returns nil on this client
W.capturedQuotes = 0
W.ahCapturedPages = 0
W.unknownItemFields = false
W.stats = { scanned = 0, prices = 0 }
W.typeTradeCache = {} -- inspected type-level binding evidence for this login
W.tradeDebugShown = false
W.legacyBindingSources = {} -- pre-v0.2.3 snapshots did not distinguish bind-on-equip from bound-now
W.gradeFrames = {} -- verified client-supplied rarity border paths, keyed by actual grade

local unpackArgs = unpack or table.unpack
local PREFIX = "WT_v1_"
local PART_SIZE = 14 -- small records to avoid the observed SaveData 16KB limit

local function read(key)
  if not (ADDON and ADDON.LoadData) then return nil end
  local ok, result = pcall(function() return ADDON:LoadData(PREFIX .. key) end)
  if ok and type(result) == "table" then return result end
  return nil
end
local function write(key, value)
  if not (ADDON and ADDON.SaveData) then return false end
  return pcall(function() ADDON:SaveData(PREFIX .. key, value) end)
end
local function safeCall(api, method, ...)
  if not api or type(api[method]) ~= "function" then return nil end
  local args = {...}
  local ok, a, b, c = pcall(function() return api[method](api, unpackArgs(args)) end)
  if ok then return a, b, c end
  return nil
end
W.safeCall = safeCall
-- Grade paths must come from the permitted item's info records. Never synthesize
-- item_grade_12eternal.dds etc.; nonexistent assets show the brown X image.
-- GetItemGradeIconPath() exists in game internals but is NOT addon-allowed.
function W.LearnGradeFrame(grade, path)
  grade=tonumber(grade)
  if grade == 0 then grade=1 end
  if not grade or grade<1 or grade>12 or grade~=math.floor(grade) or
     type(path)~="string" or #path>256 then return false end
  local lower=path:lower()
  local assetGrade=tonumber(lower:match("item_grade_(%d+)[%a_]*%.dds$"))
  if assetGrade~=grade or not lower:find("ui/icon/",1,true) then return false end
  if W.gradeFrames[grade]==path then return true end
  W.gradeFrames[grade]=path
  -- Tiny independent record. Never touches inventory manifests or AH quote data.
  write("grade_frames_v1", {paths=W.gradeFrames})
  if W.ui and W.ui.gradeMeta then W.ui.gradeMeta={} end
  return true
end
function W.LearnGradeFrameFromInfo(info, grade)
  if type(info)~="table" then return false end
  return W.LearnGradeFrame(grade, info.gradeIcon or info.grade_icon)
end
function W.LoadGradeFrames()
  local data=read("grade_frames_v1")
  if type(data)~="table" or type(data.paths)~="table" then return end
  for k,path in pairs(data.paths) do
    local grade=tonumber(k)
    if grade and type(path)=="string" and #path<=256 then
      local v=tonumber(path:lower():match("item_grade_(%d+)[%a_]*%.dds$"))
      if v==grade and path:lower():find("ui/icon/",1,true) then
        W.gradeFrames[grade]=path
      end
    end
  end
end

function W.Log(message)
  local line = "[Wealth Tracker] " .. tostring(message)
  if ADDON and ADDON.ChatLog then pcall(function() ADDON:ChatLog(line) end) end
end
function W.SourceLabel(source)
  if source == "bag" then return "Bag" end
  if source == "bank" then return "Bank" end
  if W.storageLabels[source] and W.storageLabels[source] ~= "" then return W.storageLabels[source] end
  local n = tonumber(string.match(tostring(source), "^chest(%d+)$"))
  if n then
    return "Furniture " .. n
  end
  n = tonumber(string.match(tostring(source), "^pocket(%d+)$"))
  if n then
    local snap=W.snapshots[source]
    local reported=snap and snap.storageName
    return "Pocket " .. n .. (type(reported)=="string" and reported~="" and (" - "..reported) or "")
  end
  return tostring(source)
end
function W.ChestKey()
  if W.selectedStorageKind == "pocket" then return "pocket"..tostring(W.selectedPocket) end
  return "chest" .. tostring(W.selectedHousing)
end
function W.SelectStorageKind(kind)
  if kind ~= "housing" and kind ~= "pocket" then return end
  W.selectedStorageKind = kind
  W.pendingChestConflict = nil
  W.armedChest, W.armedBaseline = nil, nil
  W.SaveOptions()
  if W.RefreshUI then W.RefreshUI() end
end
function W.SelectStorageStep(step)
  local kind = W.selectedStorageKind
  local field = kind == "pocket" and "selectedPocket" or "selectedHousing"
  local total=kind=="pocket" and W.pocketCount or W.housingCount
  local active={}
  for i=1,total do
    if W.HasSnapshot((kind=="pocket" and "pocket" or "chest")..i) then
      active[#active+1]=i
    end
  end
  if #active==0 then W[field]=1
  else
    local at=1
    for i,n in ipairs(active) do if n==W[field] then at=i break end end
    W[field]=active[((at-1+step)%#active)+1]
  end
  W.pendingChestConflict = nil
  W.armedChest, W.armedBaseline = nil, nil
  W.SaveOptions()
  if W.RefreshUI then W.RefreshUI() end
end
function W.SetSourceLabel(source, label)
  local isChest = string.match(tostring(source), "^chest%d+$") or string.match(tostring(source), "^pocket%d+$")
  if not isChest then return false end
  label = tostring(label or ""):gsub("[\r\n]", " "):sub(1, 45)
  label = label:gsub("^%s+", ""):gsub("%s+$", "")
  W.storageLabels[source] = label ~= "" and label or nil
  W.SaveOptions()
  if W.RefreshUI then W.RefreshUI() end
  return true
end
function W.HasSnapshot(source)
  return W.snapshots[source] and W.snapshots[source].visited == true
end
function W.IsActiveSource(source)
  if source=="bag" or source=="bank" then return true end
  local n=tonumber(tostring(source):match("^chest(%d+)$"))
  if n then return n>=1 and n<=W.housingCount and W.HasSnapshot(source) end
  n=tonumber(tostring(source):match("^pocket(%d+)$"))
  if n then return n>=1 and n<=W.pocketCount and W.HasSnapshot(source) end
  return false
end
function W.ArchivedLegacyCount()
  return 0 -- Every migrated storage record remains active in v1.0.
end

local function registryCount(kind)
  return kind=="pocket" and W.pocketCount or W.housingCount
end
function W.NextStorageSource(kind)
  -- Reuse genuinely deleted slots before increasing the registry high-water mark.
  -- LoadSource ignores tombstones, so a deleted storage ID cannot reappear
  -- merely because old part records are still present on disk.
  local prefix=kind=="pocket" and "pocket" or "chest"
  for i=1,registryCount(kind) do
    if not W.HasSnapshot(prefix..i) then return prefix..i end
  end
  local n=registryCount(kind)+1
  if n>W.MAX_DISCOVERED_PER_KIND then return nil end
  return prefix..n
end
function W.RegisterStorageSource(source)
  local kind,n=tostring(source):match("^(chest)(%d+)$")
  if not kind then kind,n=tostring(source):match("^(pocket)(%d+)$") end
  n=tonumber(n)
  if not n or n<1 or n>W.MAX_DISCOVERED_PER_KIND then return false end
  if kind=="chest" then W.housingCount=math.max(W.housingCount,n)
  else W.pocketCount=math.max(W.pocketCount,n) end
  local ok=write("storage_registry_v1",{version=1,housing=W.housingCount,pocket=W.pocketCount})
  if not ok then W.Log("WARNING: New storage registry could not be saved") end
  return ok
end
function W.DetectStorageKind()
  local flag=safeCall(X2Coffer,"IsMyHouseCoffer")
  if flag==true then return "housing" end
  -- Some clients return nil for pocket containers. Keep last chosen kind only
  -- as a hint; when opening a chest with explicit type info trust that first.
  local name=safeCall(X2Coffer,"GetHouseCofferName")
  if type(name)=="string" and name~="" then
    -- These are CLASSIFICATION hints for common pocket chest names, not
    -- a declaration of what any particular player owns.
    local text=name:lower()
    for _,pattern in ipairs({"trunk","costume closet","gear chest","material chest",
      "necessities chest","adventurer's chest","farmer's large chest",
      "flutter vessel","artisan's chest","transport chest"}) do
      if text:find(pattern,1,true) then return "pocket" end
    end
  end
  if flag==false then return "pocket" end
  return W.selectedStorageKind or "housing"
end

-- Data saved per source, in several small records. This avoids the large-save
-- truncation seen in earlier ArcheRage addon tests.
-- Tradeability evidence, v0.2.3, calibrated from user's client on 2026-11-04.
-- Item instance: soul_bound=1 is BOUND NOW; soul_bound=0 is NOT bound now.
-- Item type: soul_bind="soulbound_equip" means BINDS ON EQUIP, not bound now.
-- In particular, the type lookup has NO soul_bound value, so never exclude
-- all instances of soulbound_equip from the AH. "sellable" is vendor selling.
local PERMANENTLY_UNTRADEABLE = { ["abyssal crystal"] = true }
-- No player-specific equipment assumptions: an item owned by one player
-- may be bound while a copy owned by another player is still tradeable.
local function normalizedItemName(name)
  return string.lower((tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")))
end
-- Returns (boundReason, checkedInstance): checkedInstance means the item's
-- current binding flag was actually readable, including an unbound=0 result.
local function bindingEvidence(info, isInstance)
  if type(info) ~= "table" then return nil, false end
  local current=isInstance and tonumber(info.soul_bound) or nil
  if current == 1 then return "soul_bound=1 (bound now)", true end
  for _, field in ipairs({"untradeable", "untradable", "isUntradeable",
      "isUntradable", "notTradeable", "isBound", "soulbound", "soulBound"}) do
    if info[field] == true then return field .. "=true", true end
  end
  for _, field in ipairs({"tradeable", "tradable", "isTradeable",
      "isTradable", "canTrade", "canTradeItem"}) do
    if info[field] == false then return field .. "=false", true end
  end
  for _, field in ipairs({"soul_bind", "bindText", "bindingText", "tradeStatus"}) do
    local raw = info[field]
    if type(raw) == "string" then
      local t = string.lower(raw)
      -- Bind on pickup is permanent when it is in the owner's inventory.
      if t == "soulbound_pickup" or t == "soulbound_on_pickup" then
        return field .. ":" .. raw, true
      end
      -- "soulbound_equip" is a POLICY, not an instance binding state.
      -- The explicit current flag above must decide that case.
      if t:find("untradeable",1,true) or t:find("untradable",1,true) or
        t:find("cannot trade",1,true) or t:find("can't trade",1,true) or
        t:find("not tradeable",1,true) or t:find("already bound",1,true) then
        return field .. ":" .. string.sub(raw,1,45), true
      end
    end
  end
  if current == 0 then return nil, true end
  return nil, false
end
W.BindingEvidence = bindingEvidence

-- Type-level metadata is useful ONLY for intrinsically bound items.
-- Bind-on-equip cannot be applied to every physical copy of that item.
local function typeBindingReason(id)
  id=tonumber(id)
  if not id or id<=0 then return nil end
  local cached=W.typeTradeCache[id]
  return cached and cached.reason or nil
end
W.tradeAuditQueue = {}
W.tradeAuditQueued = {}
W.tradeAuditCursor = 1
W.tradeAuditClock = 0
-- Avoid boot-time metadata lookups. Audit only when the interface is open;
-- spread API calls over time instead of resolving hundreds in a burst.
W.tradeAuditRefreshClock = 0
W.tradeAuditNeedsRefresh = false
function W.QueueTradeAudit()
  if not (X2Item and type(X2Item.GetItemInfoByType)=="function") then return end
  for _,e in pairs(W.AllItems()) do
    local id=tonumber(e.id)
    if id and not W.typeTradeCache[id] and not W.tradeAuditQueued[id] then
      W.tradeAuditQueued[id]=true
      W.tradeAuditQueue[#W.tradeAuditQueue+1]=id
    end
  end
end
function W.TradeAuditPending(id)
  return X2Item and type(X2Item.GetItemInfoByType)=="function" and
    not W.typeTradeCache[tonumber(id)]
end
-- v1.0.7: item-type lookups are potentially expensive native client calls.
-- Do not run hundreds of them while Atlas is hidden (including at login).
-- When open, do at most one lookup per 0.60 seconds, and coalesce redraws
-- into one refresh no more often than once every 3 seconds.
function W.TradeAuditStep(dt)
  if not (X2Item and type(X2Item.GetItemInfoByType)=="function") then return end
  if not (W.ui and W.ui.visible) then return end
  dt=tonumber(dt) or 0
  W.tradeAuditClock=W.tradeAuditClock+dt
  W.tradeAuditRefreshClock=W.tradeAuditRefreshClock+dt
  if W.tradeAuditClock>=0.60 then
    W.tradeAuditClock=0
    local id=W.tradeAuditQueue[W.tradeAuditCursor]
    if id then
      W.tradeAuditCursor=W.tradeAuditCursor+1
      local info=W.safeCall(X2Item, "GetItemInfoByType", id)
      local reason=bindingEvidence(info, false)
      W.typeTradeCache[id]={reason=reason,inspected=true}
      if reason then W.tradeAuditNeedsRefresh=true end
    end
  end
  if W.tradeAuditNeedsRefresh and W.tradeAuditRefreshClock>=3.0 then
    W.tradeAuditNeedsRefresh=false
    W.tradeAuditRefreshClock=0
    if W.RefreshUI then W.RefreshUI() end
  end
end
function W.TradeAuditProgress()
  return math.min(#W.tradeAuditQueue,W.tradeAuditCursor-1),#W.tradeAuditQueue
end
function W.TradeStatus(entry)
  if type(entry) ~= "table" then return 0, nil end
  local qty=math.max(0,tonumber(entry.qty) or 0)
  if qty==0 then return 0,nil end
  local n=normalizedItemName(entry.name)
  if PERMANENTLY_UNTRADEABLE[n] or n:match("^bound%s") or
    n:find("soulbound",1,true) then
    return qty,"intrinsically bound"
  end
  local typeReason=typeBindingReason(entry.id)
  if typeReason then return qty,"type "..typeReason end
  local bound=math.min(qty,math.max(0,tonumber(entry.untradeableQty) or 0))
  if bound>0 then return bound,"instance soul_bound=1" end
  return 0,nil
end
function W.TradeSummary()
  local excludedTypes, excludedUnits, partlyExcluded, excludedQuoted = 0, 0, 0, 0
  for key, e in pairs(W.AllItems()) do
    local excluded = W.TradeStatus(e)
    if excluded>0 then
      excludedUnits=excludedUnits+excluded
      if excluded>=e.qty then excludedTypes=excludedTypes+1
      else partlyExcluded=partlyExcluded+1 end
      if W.prices[key] and W.prices[key]>0 then excludedQuoted=excludedQuoted+1 end
    end
  end
  return excludedTypes,excludedUnits,partlyExcluded,excludedQuoted
end

function W.SaveSource(source)
  local snapshot = W.snapshots[source]
  if not snapshot or not snapshot.visited then return end
  local list = {}
  for _, entry in pairs(snapshot.items or {}) do
    list[#list + 1] = {id = entry.id, grade = entry.grade,
      qty = entry.qty, name = entry.name,
      untradeableQty = entry.untradeableQty,
      bindingVerifiedQty = entry.bindingVerifiedQty}
  end
  table.sort(list, function(a, b)
    if a.id == b.id then return a.grade < b.grade end
    return a.id < b.id
  end)
  local parts = math.ceil(#list / PART_SIZE)
  -- The original addon saved aggregate quantities only; v0.3 saves
  -- non-destructive per-slot records to identify genuinely split stacks.
  local stacks = snapshot.slotStacks or {}
  local slotparts = math.ceil(#stacks / PART_SIZE)
  local previous = read(source .. "_meta")
  local previousParts = previous and tonumber(previous.parts) or 0
  for part = 1, parts do
    local subset = {}
    local first = (part - 1) * PART_SIZE + 1
    for i = first, math.min(first + PART_SIZE - 1, #list) do
      subset[#subset + 1] = list[i]
    end
    if not write(source .. "_part" .. part, {entries=subset}) then
      W.Log("Storage save failed for "..W.SourceLabel(source).." part "..part..
        "; prior storage manifest retained")
      return false
    end
  end
  for part = 1, slotparts do
    local subset = {}
    for i = (part-1)*PART_SIZE+1, math.min(part*PART_SIZE, #stacks) do
      local t=stacks[i]
      subset[#subset+1]={id=t.id,grade=t.grade,qty=t.qty,slot=t.slot,
        bound=t.bound}
    end
    if not write(source.."_slots"..part,{entries=subset}) then
      W.Log("Could not persist stack locations for "..W.SourceLabel(source))
      slotparts=0
      break
    end
  end
  -- Preserve an old valid snapshot on interrupted/failed writes by updating
  -- the manifest only after item and stack parts have been written.
  if not write(source .. "_meta", { visited=true, parts=parts, count=#list,
    bindingSchema=2,slotparts=slotparts,capacity=snapshot.capacity,
    storageName=snapshot.storageName,storageKind=snapshot.storageKind,
    stackCount=#stacks }) then
    W.Log("Storage manifest save failed for "..W.SourceLabel(source))
    return false
  end
  if source:match("^chest%d+$") or source:match("^pocket%d+$") then
    W.RegisterStorageSource(source)
  end
  if previousParts > parts and ADDON and ADDON.ClearData then
    for part = parts + 1, previousParts do
      pcall(function() ADDON:ClearData(PREFIX .. source .. "_part" .. part) end)
    end
  end
  return true
end
-- Delete a SAVED Atlas record only. No game-side items or containers are
-- touched. A persisted tombstone MUST be committed before we change memory;
-- otherwise the old record would reappear after relogging.
function W.DeleteStorage(source)
  if type(source)~="string" or not (source:match("^chest%d+$") or
       source:match("^pocket%d+$")) then
    W.Log("Delete rejected: select a furniture or pocket chest; Bag and Bank cannot be deleted")
    return false
  end
  if not W.IsActiveSource(source) or not W.HasSnapshot(source) then
    W.Log("Delete rejected: that saved chest no longer exists")
    return false
  end
  local old=read(source.."_meta")
  if not old or old.visited~=true then
    W.Log("Delete rejected: could not verify the saved chest manifest")
    return false
  end
  local oldParts=math.max(0,math.min(100,tonumber(old.parts) or 0))
  local oldSlots=math.max(0,math.min(100,tonumber(old.slotparts) or 0))
  local displayName=W.SourceLabel(source)
  if not write(source.."_meta",{visited=false,deleted=true,version=1,
      parts=0,slotparts=0}) then
    W.Log("Delete failed: could not save deletion marker; original record retained")
    return false
  end
  local check=read(source.."_meta")
  if not check or check.visited~=false or check.deleted~=true then
    W.Log("Delete not confirmed on disk; original record retained")
    return false
  end
  -- Abort any active link or pending replacement that references this chest.
  -- A guard against its current content signature prevents an immediate
  -- automatic re-discovery before the player closes/changes chests.
  local state=W.autoChest
  if state then
    local probe=W.CofferProbe and W.CofferProbe() or nil
    if probe and probe.readable then state.deletedSignature=probe.signature end
    if state.source==source then
      state.source=nil;state.mode=nil;state.pendingSync=-1;state.syncClock=0
      state.registeredSession=false;state.transitionProof=nil
      state.newProbeSignature=nil;state.newProbeCount=0
      state.eventAttempts=0;state.announcedUnknown=nil
    end
  end
  if W.activeChest==source then W.activeChest=nil end
  if W.armedChest==source then W.armedChest=nil;W.armedBaseline=nil end
  local conflict=W.pendingChestConflict
  if conflict and (conflict.requested==source or conflict.proposed==source) then
    W.pendingChestConflict=nil
  end
  W.snapshots[source]=nil
  W.storageLabels[source]=nil
  W.sourceLastSeen[source]=nil
  W.legacyBindingSources[source]=nil
  -- Keep high-water registry IDs for backwards compatibility. Freshly
  -- discovered chests reuse unused numbers without renumbering other chests.
  local field=source:match("^pocket") and "selectedPocket" or "selectedHousing"
  local prefix=field=="selectedPocket" and "pocket" or "chest"
  local selected=tonumber(W[field]) or 1
  if prefix..selected==source then
    local count=field=="selectedPocket" and W.pocketCount or W.housingCount
    local replacement=1
    for i=1,count do
      if W.HasSnapshot(prefix..i) then replacement=i;break end
    end
    W[field]=replacement
  end
  W.SaveOptions()
  -- Clearing fragments is optional housekeeping. The verified tombstone
  -- prevents their reload even when this API is not exposed by the client.
  if ADDON and type(ADDON.ClearData)=="function" then
    for i=1,oldParts do
      pcall(function() ADDON:ClearData(PREFIX..source.."_part"..i) end)
    end
    for i=1,oldSlots do
      pcall(function() ADDON:ClearData(PREFIX..source.."_slots"..i) end)
    end
  end
  W.QueueTradeAudit()
  W.RebuildPriceQueue(false)
  W.lastChestMessage="Deleted saved "..displayName.." from Atlas (game chest untouched)."
  W.Log(W.lastChestMessage)
  if W.RefreshUI then W.RefreshUI() end
  return true
end

function W.LoadSource(source)
  local meta = read(source .. "_meta")
  if not meta or not meta.visited then return end
  local items = {}
  local parts = math.min(100, math.max(0, tonumber(meta.parts) or 0))
  local newSchema = tonumber(meta.bindingSchema) == 2
  if not newSchema then W.legacyBindingSources[source]=true end
  for part = 1, parts do
    local data = read(source .. "_part" .. part)
    if not data or type(data.entries) ~= "table" then
      W.Log("Saved " .. W.SourceLabel(source) .. " has a missing data part; scan it again")
      return
    end
    for _, entry in ipairs(data.entries) do
      local id, grade, qty = tonumber(entry.id), tonumber(entry.grade), tonumber(entry.qty)
      if id and id > 0 and grade and qty and qty > 0 then
        local key = tostring(id) .. ":" .. tostring(grade)
        items[key] = {id=id, grade=grade, qty=qty, name=tostring(entry.name or "Item " .. id),
          -- Legacy v0.2.2 flagged EVERY bind-on-equip copy as bound.
          -- Discard those ambiguous old booleans until this source is rescanned.
          untradeableQty=newSchema and math.max(0,tonumber(entry.untradeableQty) or 0) or 0,
          bindingVerifiedQty=newSchema and math.max(0,tonumber(entry.bindingVerifiedQty) or 0) or 0}
      end
    end
  end
  local stacks={}
  local slotparts=math.min(100,math.max(0,tonumber(meta.slotparts) or 0))
  local complete=true
  for part=1,slotparts do
    local chunk=read(source.."_slots"..part)
    if not chunk or type(chunk.entries)~="table" then complete=false break end
    for _,v in ipairs(chunk.entries) do
      local id,grade,qty,slot=tonumber(v.id),tonumber(v.grade),tonumber(v.qty),tonumber(v.slot)
      if id and grade and qty and qty>0 and slot then
        stacks[#stacks+1]={id=id,grade=grade,qty=qty,slot=slot,bound=tonumber(v.bound) or 0}
      end
    end
  end
  if not complete then stacks={} end -- source totals still usable
  W.snapshots[source] = {visited=true, items=items, slotStacks=stacks,
    capacity=tonumber(meta.capacity),storageName=meta.storageName,
    storageKind=meta.storageKind, stackDetail=complete and slotparts>0}
end
-- AH quotes use their own records; existing inventory/bank/chest saves are untouched.
-- These are approximate current ASK prices, not an authoritative gold balance.
-- Small records avoid the observed Addon:SaveData payload limit.
function W.SaveQuotes()
  local entries = {}
  for key, price in pairs(W.prices) do
    local id, grade = string.match(tostring(key), "^(%d+):(%d+)$")
    local number = tonumber(price)
    if id and grade and number and number > 0 and number < 1e16 then
      entries[#entries+1] = { id=tonumber(id), grade=tonumber(grade), unit=number }
    end
  end
  table.sort(entries, function(a,b)
    return a.id < b.id or (a.id == b.id and a.grade < b.grade)
  end)
  local parts = math.ceil(#entries / PART_SIZE)
  local previous = read("quotes_meta")
  local oldParts = previous and tonumber(previous.parts) or 0
  for part=1,parts do
    local chunk={}
    local first=(part-1)*PART_SIZE+1
    for i=first,math.min(first+PART_SIZE-1,#entries) do
      chunk[#chunk+1]=entries[i]
    end
    if not write("quotes_part" .. part,{entries=chunk}) then
      W.Log("Unable to save AH quotes (part " .. part .. "); previous quote cache retained")
      return false
    end
  end
  if not write("quotes_meta",{version=1,parts=parts,count=#entries}) then
    W.Log("Unable to update quote manifest; previous quote cache retained")
    return false
  end
  if oldParts>parts and ADDON and ADDON.ClearData then
    for part=parts+1,oldParts do
      pcall(function() ADDON:ClearData(PREFIX .. "quotes_part" .. part) end)
    end
  end
  return true
end
function W.LoadQuotes()
  local meta = read("quotes_meta")
  if not meta or tonumber(meta.version) ~= 1 then return end
  local parts = tonumber(meta.parts)
  if not parts or parts<0 or parts>150 then
    W.Log("Saved AH quote manifest invalid; leaving existing quotes untouched")
    return
  end
  local cached={}
  for part=1,parts do
    local data=read("quotes_part"..part)
    if not data or type(data.entries)~="table" then
      W.Log("Saved AH quote cache incomplete; skipping rather than showing a partial price set")
      return
    end
    for _, e in ipairs(data.entries) do
      local id,grade,unit=tonumber(e.id),tonumber(e.grade),tonumber(e.unit)
      if id and id>0 and grade and grade>=0 and unit and unit>0 and unit<1e16 then
        cached[tostring(id)..":"..tostring(grade)]=unit
      end
    end
  end
  W.prices=cached
  local n=0 for _ in pairs(cached) do n=n+1 end
  if n>0 then W.Log("Loaded " .. n .. " cached AH quotes. These may be stale: search items again to refresh prices") end
end
function W.QuoteCounts()
  local fresh, cached = 0, 0
  for key,e in pairs(W.AllItems()) do
    if W.prices[key] and W.prices[key]>0 and W.TradeStatus(e)<e.qty then
      if W.freshPrices[key] then fresh=fresh+1 else cached=cached+1 end
    end
  end
  return fresh,cached
end

function W.LoadAll()
  W.LoadGradeFrames()
  W.LoadSource("bag")
  W.LoadSource("bank")
  -- Read migration-compatible legacy slots, but only count ACTUALLY SAVED
  -- chests. No fabricated chest entries for a new public-install player.
  local registry=read("storage_registry_v1")
  local maxHousing=W.maxChests
  local maxPocket=10 -- only the old format's fixed scan range
  if registry and tonumber(registry.version)==1 then
    maxHousing=math.max(maxHousing,math.min(W.MAX_DISCOVERED_PER_KIND,tonumber(registry.housing) or 0))
    maxPocket=math.max(maxPocket,math.min(W.MAX_DISCOVERED_PER_KIND,tonumber(registry.pocket) or 0))
  end
  for i=1,maxHousing do
    local src="chest"..i
    W.LoadSource(src)
    if W.HasSnapshot(src) then W.housingCount=math.max(W.housingCount,i) end
  end
  for i=1,maxPocket do
    local src="pocket"..i
    W.LoadSource(src)
    if W.HasSnapshot(src) then W.pocketCount=math.max(W.pocketCount,i) end
  end
  W.LoadQuotes()
  if W.LoadFullScanCheckpoint then W.LoadFullScanCheckpoint() end
  local ui=read("options")
  if ui then
    W.selectedHousing=math.max(1,math.min(math.max(1,W.housingCount),tonumber(ui.selectedHousing) or tonumber(ui.selectedChest) or 1))
    W.selectedPocket=math.max(1,math.min(math.max(1,W.pocketCount),tonumber(ui.selectedPocket) or 1))
    W.selectedStorageKind=ui.selectedStorageKind=="pocket" and "pocket" or "housing"
    if type(ui.labels)=="table" then
      for source,label in pairs(ui.labels) do
        if type(source)=="string" and type(label)=="string" and #label<80 and
            (source:match("^chest%d+$") or source:match("^pocket%d+$")) then
          W.storageLabels[source]=label
        end
      end
    end
  end
  W.selectedChest=W.selectedHousing
  if registry==nil and (W.housingCount>0 or W.pocketCount>0) then
    write("storage_registry_v1",{version=1,housing=W.housingCount,pocket=W.pocketCount})
  end
  local old=0 for _ in pairs(W.legacyBindingSources) do old=old+1 end
  if old>0 then W.Log("Binding upgrade: "..old.." older inventory source(s) lack verified bound-now flags. "..
    "Rescan bag, bank and each chest to classify those instances. Existing items and AH quotes retained") end
end
function W.SaveOptions()
  write("options", {selectedChest=W.selectedHousing,
    selectedHousing=W.selectedHousing,selectedPocket=W.selectedPocket,
    selectedStorageKind=W.selectedStorageKind,labels=W.storageLabels})
end

-- Bag item info is client-version-dependent; supported builds return item tables
-- with the older (bagId, slot) signature: bagId=0. Bank and coffer already
-- work with (slot) and MUST retain that behavior.
local function getInfo(api, source, slot)
  if source == "bag" then
    local info = safeCall(api, "GetBagItemInfo", 0, slot)
    if type(info) == "table" and next(info) ~= nil then return info end
    -- Compatibility with clients exposing only the newer (slot) signature.
    return safeCall(api, "GetBagItemInfo", slot)
  end
  return safeCall(api, "GetBagItemInfo", slot)
end
local GRADE_NAMES = {
  basic=1, common=1, grand=2, rare=3, arcane=4, heroic=5,
  unique=6, celestial=7, divine=8, epic=9, legendary=10,
  mythic=11, eternal=12
}
local function identifier(info)
  if type(info) ~= "table" then return nil end
  local id = tonumber(info.itemType or info.item_type or info.itemId or
    info.itemID or info.item_id or info.id or info.type)
  if id and id > 0 then return id end
  return nil
end
local function itemGrade(info)
  -- Prefer the numeric item-grade fields if available. The UI also exposes
  -- a human-readable grade string such as 'Basic', which tonumber rejects.
  local fields = {"itemGrade", "item_grade", "gradeId", "gradeID", "gradeNum", "gradeType", "grade"}
  for _, key in ipairs(fields) do
    local grade = info[key]
    local n = tonumber(grade)
    if n and n >= 0 then return n end
    if type(grade) == "string" then
      local mapped = GRADE_NAMES[string.lower(grade)]
      if mapped then return mapped end
    end
  end
  return 0
end
local function identify(info, slot, api)
  local id = identifier(info)
  if not id then return nil end
  local grade = itemGrade(info)
  W.LearnGradeFrameFromInfo(info, grade)
  local quantity = tonumber(safeCall(api, "ItemStack", slot)) or
    tonumber(info.stackCount or info.stack or info.count or info.itemCount or
      info.quantity or info.amount) or 1
  if quantity <= 0 then return nil end
  local name = info.name or info.itemName or info.item_name or info.displayName
  if not name or name == "" then
    local extra = safeCall(X2Item, "GetItemInfoByType", id)
    if type(extra) == "table" then name = extra.name or extra.itemName end
  end
  if not name or name == "" then name = "Item " .. id end
  local boundReason, verified=bindingEvidence(info, true)
  return {id=id, grade=grade, qty=quantity, name=tostring(name),
    untradeableQty=boundReason and quantity or 0,
    bindingVerifiedQty=verified and quantity or 0}
end
local function getApi(source)
  if source == "bag" then return X2Bag end
  if source == "bank" then return X2Bank end
  if string.match(source, "^chest%d+$") or string.match(source,"^pocket%d+$") then
    return X2Coffer
  end
end
-- Storage recognition is based on a conservative overlap of distinct item keys.
-- It NEVER identifies empty containers or two near-identical containers.
-- No stable physical coffer instance ID has been demonstrated on this client.
local function overlapRatio(a,b)
  local shared,totalA,totalB=0,0,0
  for k,ea in pairs(a or {}) do
    local q=math.max(0,tonumber(ea.qty) or 0)
    if q>0 then
      totalA=totalA+1
      if b and b[k] and tonumber(b[k].qty)>0 then shared=shared+1 end
    end
  end
  for _,eb in pairs(b or {}) do if tonumber(eb.qty)>0 then totalB=totalB+1 end end
  if math.min(totalA,totalB)<4 then return 0,shared,totalA,totalB end
  -- Recall scores tolerate changes in stack size; at least 4 keys must match.
  local union=totalA+totalB-shared
  return union>0 and shared/union or 0,shared,totalA,totalB
end
W.OverlapRatio=overlapRatio
function W.ResolveStorageMatch(requested,items,capacity,storageName,options)
  options=options or {}
  if options.force then return requested,nil end
  local best,score,second,matched= nil,0,0,0
  local requestedKind=requested:match("^pocket") and "pocket" or "housing"
  if requestedKind=="pocket" then
    local isHousing=W.safeCall(X2Coffer,"IsMyHouseCoffer")
    if isHousing==true then
      return nil,"Client reports housing storage, not pocket storage"
    end
  end
  -- Prevent stale X2Coffer data from being misfiled as a pocket chest (or
  -- vice versa). The game has not exposed a unique container ID to us yet.
  for source,snap in pairs(W.snapshots) do
    if snap.visited and W.IsActiveSource(source) and
       source~="bag" and source~="bank" then
      local kind=source:match("^pocket") and "pocket" or "housing"
      if kind~=requestedKind and (not snap.capacity or snap.capacity==capacity) then
        local ratio,shared=overlapRatio(items,snap.items)
        if shared>=6 and ratio>=0.84 then
          return nil,"Read contents resemble "..W.SourceLabel(source)..
            " (wrong storage type or stale coffer data)"
        end
      end
    end
  end
  for source,snap in pairs(W.snapshots) do
    if snap.visited and W.IsActiveSource(source) and
       source~="bag" and source~="bank" then
      local otherKind=source:match("^pocket") and "pocket" or "housing"
      local capOK=not snap.capacity or not capacity or snap.capacity==capacity
      if otherKind==requestedKind and capOK then
        local similarity,common=overlapRatio(items,snap.items)
        if common>=4 and similarity>score then
          second=score;best=source;score=similarity;matched=common
        elseif similarity>second then second=similarity end
      end
    end
  end
  local requestedSnap=W.snapshots[requested]
  local selectedScore=0
  if requestedSnap and requestedSnap.visited then
    selectedScore=overlapRatio(items,requestedSnap.items)
  end
  -- A contents fingerprint is NOT a physical instance ID. Even a perfect
  -- match may be a separate new chest with identical contents. Never
  -- overwrite another storage source from a fingerprint alone.
  if best and best~=requested and matched>=5 and score>=0.72 and
     selectedScore<score-0.05 then
    if second>=score-0.18 then
      return nil,"Ambiguous: contents match several saved containers",score
    end
    return best,"Possible match: "..W.SourceLabel(best).." ("..math.floor(score*100)..
      "% overlap). Choose Use match or Confirm new slot",score
  end
  if requestedSnap and requestedSnap.visited and selectedScore<0.20 and
      (next(requestedSnap.items or {})~=nil) and next(items or {})~=nil then
    return nil,"This looks different from saved "..W.SourceLabel(requested).." ("..math.floor(selectedScore*100).."% overlap)",selectedScore
  end
  return requested,nil,selectedScore
end
function W.ConfirmStorageReplace(useExisting)
  local pending=W.pendingChestConflict
  if not pending then W.Log("No pending chest replacement") return false end
  if pending.requested~=W.ChestKey() then
    W.Log("Select "..W.SourceLabel(pending.requested).." to confirm this decision") return false
  end
  local source=useExisting and pending.proposed or pending.requested
  if not source then
    W.Log("No uniquely matching source identified; select the correct storage slot") return false
  end
  W.pendingChestConflict=nil
  W.snapshots[source]={visited=true,items=pending.items,slotStacks=pending.slotStacks,
    capacity=pending.capacity,storageName=pending.storageName,
    storageKind=source:match("^pocket") and "pocket" or "housing",stackDetail=true}
  W.legacyBindingSources[source]=nil
  W.stats.scanned=W.stats.scanned+1
  W.SaveSource(source)
  W.QueueTradeAudit(); W.RebuildPriceQueue(false)
  W.lastChestMessage=(useExisting and "Recognized " or "Saved ")..W.SourceLabel(source).." by explicit confirmation"
  W.armedChest,W.armedBaseline=nil,nil
  W.Log(W.lastChestMessage)
  if W.RefreshUI then W.RefreshUI() end
  return true
end
function W.StorageRecords()
  local result={}
  for _,src in ipairs({"bag","bank"}) do
    result[#result+1]={source=src,label=W.SourceLabel(src),
      visited=W.HasSnapshot(src),kind=src}
  end
  for i=1,W.housingCount do
    local src="chest"..i
    if W.HasSnapshot(src) then
      result[#result+1]={source=src,label=W.SourceLabel(src),visited=true,kind="housing"}
    end
  end
  for i=1,W.pocketCount do
    local src="pocket"..i
    if W.HasSnapshot(src) then
      result[#result+1]={source=src,label=W.SourceLabel(src),visited=true,kind="pocket"}
    end
  end
  return result
end
function W.StorageCoverage()
  local housing,pockets=0,0
  for i=1,W.housingCount do if W.HasSnapshot("chest"..i) then housing=housing+1 end end
  for i=1,W.pocketCount do if W.HasSnapshot("pocket"..i) then pockets=pockets+1 end end
  return housing,pockets
end
function W.LocationsFor(key)
  local positions={}
  for source,snap in pairs(W.snapshots) do
    if snap.visited and W.IsActiveSource(source) and snap.items and snap.items[key] then
      local item=snap.items[key]
      local stacks={}
      for _,v in ipairs(snap.slotStacks or {}) do
        if tostring(v.id)..":"..tostring(v.grade)==key then
          stacks[#stacks+1]={slot=v.slot,qty=v.qty,bound=v.bound}
        end
      end
      positions[#positions+1]={source=source,label=W.SourceLabel(source),
        qty=item.qty,stacks=stacks,hasSlotDetail=snap.stackDetail==true}
    end
  end
  table.sort(positions,function(a,b) return a.label<b.label end)
  return positions
end
function W.Duplicates()
  local out={}
  for key,e in pairs(W.AllItems()) do
    local positions=W.LocationsFor(key)
    local slots=0
    for _,where in ipairs(positions) do
      slots=slots+(where.hasSlotDetail and #where.stacks or 1)
    end
    -- A duplicate means the SAME item+grade appears in distinct storage
    -- locations. Multiple occupied slots in ONE inventory are normal for
    -- unstackable items and for stacks at the game's stack-size limit.
    -- Keep the real stackCount for display, but never use it to decide whether
    -- an item belongs on the Duplicates tab.
    if #positions>1 then
      out[#out+1]={key=key,name=e.name,grade=e.grade,qty=e.qty,
        locations=positions,locationCount=#positions,stackCount=slots,
        slotVerified=(function() for _,r in ipairs(positions) do if not r.hasSlotDetail then return false end end return true end)()}
    end
  end
  table.sort(out,function(a,b)
    if a.locationCount~=b.locationCount then return a.locationCount>b.locationCount end
    if a.stackCount~=b.stackCount then return a.stackCount>b.stackCount end
    return string.lower(a.name)<string.lower(b.name)
  end)
  return out
end
function W.InventoryRows(search,onlyDuplicates)
  search=string.lower(tostring(search or ""))
  local dupe={}
  if onlyDuplicates then for _,e in ipairs(W.Duplicates()) do dupe[e.key]=e end end
  local result={}
  for key,e in pairs(W.AllItems()) do
    if (not onlyDuplicates or dupe[key]) then
      local locations=W.LocationsFor(key)
      local matched=(search=="" or string.find(string.lower(e.name),search,1,true))
      if not matched then
        for _,r in ipairs(locations) do
          if string.find(string.lower(r.label),search,1,true) then matched=true break end
        end
      end
      if matched then
        local excluded=W.TradeStatus(e)
        local eligible=math.max(0,e.qty-excluded)
        result[#result+1]={key=key,id=e.id,name=e.name,grade=e.grade,qty=e.qty,
          locations=locations,locationCount=#locations,duplicate=dupe[key],
          eligibleQty=eligible,price=eligible>0 and W.prices[key] or nil}
      end
    end
  end
  table.sort(result,function(a,b)
    if a.name:lower()==b.name:lower() then return a.grade<b.grade end
    return a.name:lower()<b.name:lower()
  end)
  return result
end

-- Compare COMPLETE current reads to saved source before writing. In particular,
-- repeated polling must not rewrite hundreds of SaveData parts for unchanged items.
function W.SnapshotEqual(old, items, slotStacks, capacity)
  if not old or not old.visited then return false end
  if old.capacity and capacity and tonumber(old.capacity)~=tonumber(capacity) then return false end
  for k,e in pairs(items or {}) do
    local before=old.items and old.items[k]
    if not before or (tonumber(before.qty) or 0)~=(tonumber(e.qty) or 0) or
      (tonumber(before.untradeableQty) or 0)~=(tonumber(e.untradeableQty) or 0) or
      (tonumber(before.bindingVerifiedQty) or 0)~=(tonumber(e.bindingVerifiedQty) or 0) then return false end
  end
  for k in pairs(old.items or {}) do if not items[k] then return false end end
  if old.stackDetail and old.slotStacks then
    if #old.slotStacks~=#slotStacks then return false end
    local prev={}
    for _,v in ipairs(old.slotStacks) do
      prev[tostring(v.slot)..":"..tostring(v.id)..":"..tostring(v.grade)..":"..
        tostring(v.qty)..":"..tostring(v.bound or 0)]=true
    end
    for _,v in ipairs(slotStacks) do
      if not prev[tostring(v.slot)..":"..tostring(v.id)..":"..tostring(v.grade)..":"..
        tostring(v.qty)..":"..tostring(v.bound or 0)] then return false end
    end
  end
  return true
end
local function syncDelta(old, now)
  local changes={}
  local totals={}
  for k,e in pairs((old and old.items) or {}) do totals[k]=-(tonumber(e.qty) or 0) end
  for k,e in pairs(now or {}) do totals[k]=(totals[k] or 0)+(tonumber(e.qty) or 0) end
  for k,n in pairs(totals) do
    if n~=0 then
      local entry=now[k] or (old and old.items and old.items[k])
      changes[#changes+1]={name=entry and entry.name or k,delta=n}
    end
  end
  table.sort(changes,function(a,b) return math.abs(a.delta)>math.abs(b.delta) end)
  local pieces={}
  for i=1,math.min(3,#changes) do
    local c=changes[i]
    pieces[#pieces+1]=(c.delta>0 and "+" or "")..tostring(c.delta).." "..c.name
  end
  if #changes>3 then pieces[#pieces+1]="+"..tostring(#changes-3).." more types" end
  return #changes,table.concat(pieces, ", ")
end

-- A coffer-open event is not guaranteed to arrive on all housing chest UI variants.
-- In particular, the manual Scan chest button must never depend on the event.
-- Refuse to save an empty/unreadable chest when the API could be showing a closed
-- or stale container; this prevents accidentally erasing a correct snapshot.
function W.Scan(source, options)
  options = options or {}
  local isChest = (string.match(source, "^chest%d+$") or
    string.match(source,"^pocket%d+$")) ~= nil
  if isChest and not options.manual and not options.eventConfirmed then
    W.Log("Automatic chest scan requires a confirmed open event or data transition")
    return false
  end
  local api = getApi(source)
  if not api then W.Log("The API for " .. source .. " is not available") return false end
  local capacity = tonumber(safeCall(api, "Capacity"))
  if not capacity or capacity < 1 or capacity > 1000 then
    W.Log("Cannot read " .. W.SourceLabel(source) .. " capacity (" .. tostring(capacity) .. "). Is it open?")
    return false
  end
  local startIndex = identifier(getInfo(api, source, 0)) and 0 or 1
  local scanned = {}
  local slotStacks={}
  local validSlots = 0
  for slot = startIndex, startIndex + capacity - 1 do
    local info = getInfo(api, source, slot)
    local e = identify(info, slot, api)
    if e then
      validSlots = validSlots + 1
      local k = tostring(e.id) .. ":" .. tostring(e.grade)
      slotStacks[#slotStacks+1]={id=e.id,grade=e.grade,qty=e.qty,slot=slot,
        bound=e.untradeableQty or 0}
      if not scanned[k] then
        scanned[k] = e
      else
        scanned[k].qty = scanned[k].qty + e.qty
        scanned[k].untradeableQty = (scanned[k].untradeableQty or 0) + (e.untradeableQty or 0)
        scanned[k].bindingVerifiedQty = (scanned[k].bindingVerifiedQty or 0) + (e.bindingVerifiedQty or 0)
      end
    end
  end
  local count = tonumber(safeCall(api, "CountItems"))
  if options.autoSync and count and count>validSlots+1 then
    -- API may be in the middle of updating. Never persist a partial read.
    return false
  end
  if validSlots == 0 then
    if isChest and options.eventConfirmed and count == 0 then
      -- A real open event plus zero occupied slots confirms an empty chest.
    elseif isChest then
      W.lastChestMessage = "No readable items. Keep chest open; click Debug chest."
      W.Log(W.SourceLabel(source) .. " NOT saved: capacity=" .. tostring(capacity) ..
        ", occupied=" .. tostring(count) .. ", readable slots=0. Original snapshot preserved")
      if W.RefreshUI then W.RefreshUI() end
      return false
    elseif count and count > 0 then
      W.Log("Read " .. source .. " slots but decoded no items (" .. count .. " occupied). Use Debug to inspect field names")
      return false
    end
  end
  -- A named pocket-storage item in the bag is not its actual contents.
  -- Only data returned from an open X2Coffer can populate a pocket snapshot.
  local storageName=isChest and safeCall(X2Coffer,"GetHouseCofferName") or nil
  local storageKind=source:match("^pocket") and "pocket" or "housing"
  if isChest then
    local resolved,problem,confidence=W.ResolveStorageMatch(source,scanned,capacity,storageName,options)
    if problem then
      W.pendingChestConflict={requested=source,items=scanned,slotStacks=slotStacks,
        capacity=capacity,storageName=storageName,kind=storageKind,
        proposed=resolved,reason=problem}
      W.lastChestMessage=problem
      W.Log(problem..". Confirm new slot if this is DIFFERENT furniture, or Use match to update an existing chest")
      if W.RefreshUI then W.RefreshUI() end
      return false
    end
    if resolved and resolved~=source then
      W.Log("Storage recognized as "..W.SourceLabel(resolved).."; updating its existing record")
      source=resolved
      storageKind=source:match("^pocket") and "pocket" or "housing"
    end
  end
  W.pendingChestConflict=nil
  local old=W.snapshots[source]
  if options.autoSync and W.SnapshotEqual(old,scanned,slotStacks,capacity) then
    return true
  end
  local numChanges,summary=syncDelta(old,scanned)
  W.snapshots[source] = {visited=true, items=scanned,slotStacks=slotStacks,
    stackDetail=true,capacity=capacity,storageName=storageName,storageKind=storageKind}
  W.legacyBindingSources[source]=nil
  W.stats.scanned = W.stats.scanned + 1
  local saveOK=W.SaveSource(source)
  if saveOK==false then W.Log("WARNING: "..W.SourceLabel(source).." changed but persistence failed") end
  W.QueueTradeAudit()
  W.RebuildPriceQueue(false)
  if isChest then
    if options.autoSync then
      local deltaText=numChanges>0 and summary or "stack positions updated"
      W.lastChestMessage="Auto-sync "..W.SourceLabel(source)..": "..deltaText
      W.Log(W.lastChestMessage)
      -- A transfer often updates bag after coffer; debounce a bag rescan.
      W.scanTimers.bag=0.80
    else
      W.lastChestMessage = W.SourceLabel(source) .. " saved: " .. validSlots .. " stacks, " ..
        tostring(count or "?") .. " occupied slots"
      W.Log(W.lastChestMessage)
    end
    W.activeChest = source
    W.armedChest = nil
    W.armedBaseline = nil
  elseif options.manual or W.stats.scanned <= 3 then
    W.Log(W.SourceLabel(source) .. " saved: " .. tostring(validSlots) ..
      " readable slots, " .. tostring(count or "?") .. " occupied slots")
  end
  if W.RefreshUI then W.RefreshUI() end
  return true
end

-- Inventory Atlas v1.0.4: pocket-chest *activation diagnostic only*.
-- Item-type IDs provided by players. This catalog is NOT a chest ownership list,
-- cannot determine an open coffer's identity, and never changes stored snapshots.
-- Use a stable list of type IDs, not fixed bag positions (which move).
W.pocketChestCatalog = {
  [9002489]="100-Slot Costume Closet",
  [9004339]="100-Slot Design Chest",
  [9004014]="100-Slot Furniture Chest",
  [9004012]="100-Slot Music Chest",
  [9004352]="100-Slot Otherwordly Pet Hotel",
  [9004350]="100-Slot Rider's Trunk (Mounts)",
  [9003743]="100-Slot Shard Collector's Chest",
  [9002328]="30-Slot Shard Collector's Chest",
  [47389]="50-Slot Costume Closet",
  [47222]="50-Slot Flutter Vessel (Glider/Wings)",
  [52577]="50-Slot Instrument Chest",
  [8002821]="50-Slot Instrument Trunk",
  [47221]="50-Slot Rider's Trunk (Mounts)",
  [9002435]="50-Slot Shard Collector's Chest",
  [48068]="50-Slot Transport Trunk",
  [49451]="70-Slot Costume Closet",
  [49454]="70-Slot Flutter Vessel (Glider/Wings)",
  [52578]="70-Slot Instrument Chest",
  [8003452]="70-Slot Instrument Chest",
  [49456]="70-Slot Pets & Transport Trunk",
  [49453]="70-Slot Rider's Trunk (Mounts)",
  [9003742]="70-Slot Shard Collector's Chest",
  [9003195]="Adventurer's Chest",
  [9002085]="Alchemist's Chest",
  [9003579]="Builder's Chest",
  [47388]="Costume Closet",
  [9004236]="Dream Designer's Chest",
  [9001640]="Equipment Enhancement Chest",
  [9002035]="Farmer's Large Chest",
  [9003735]="Fisherman's Chest",
  [46158]="Flutter Vessel (Glider/Wings)",
  [9001803]="Gear Chest",
  [50796]="Instrument Trunk",
  [8002820]="Instrument Trunk",
  [9004156]="Librarian's Chest",
  [9002065]="Machine's Chest",
  [9001679]="Pet Collector's Trunk",
  [45872]="Rider's Trunk (Mounts)",
  [9002044]="Spacious Animal Breeder's Chest",
  [9002037]="Spacious Artisan's Chest",
  [48067]="Transport Trunk",
  [9002952]="Trash",
  [9001725]="Traveler Necessities Chest",
  [9003693]="Treasure Hunter's Chest",
  [9004044]="Trophy Hunter's Chest",
}
-- The supplied entry named "Trash" must never be activated in this diagnostic.
-- If its purpose changes or the source inventory differs, an attempted click
-- could be destructive. It remains visible but excluded from test actions.
W.pocketTest = {candidates={}, selected=1, state="idle", elapsed=0,
  eventSeen=false, startSignature=nil, status="Rescan your bag to list known chest items."}
local function pocketStatus(msg, chat)
  local pt=W.pocketTest
  pt.status=tostring(msg)
  if chat then W.Log("Pocket test: "..pt.status) end
  if W.RefreshPocketTestUI then W.RefreshPocketTestUI() end
end
function W.PocketScanCandidates()
  local pt=W.pocketTest
  if pt.state=="watching" then
    pocketStatus("Test running; finish before rescanning.",true)
    return pt.candidates
  end
  local previous=pt.candidates[pt.selected]
  local oldSlot=previous and previous.slot
  local oldID=previous and previous.id
  local found={}
  local api=X2Bag
  local capacity=tonumber(safeCall(api,"Capacity"))
  if not capacity or capacity<1 or capacity>1000 then
    pt.candidates={};pt.selected=1
    pocketStatus("Bag API/capacity unavailable. Open your bag and retry.",true)
    return found
  end
  -- Check the extra edge slot to support both zero-based and one-based
  -- inventory builds, without assuming that the first slot is occupied.
  for slot=0,capacity do
    local info=getInfo(api,"bag",slot)
    local id=identifier(info)
    if id and W.pocketChestCatalog[id] then
      found[#found+1]={slot=slot,id=id,name=W.pocketChestCatalog[id],
        excluded=(id==9002952)}
    end
  end
  table.sort(found,function(a,b)
    if a.name==b.name then return a.slot<b.slot end
    return a.name<b.name
  end)
  pt.candidates=found
  pt.selected=1
  for i,c in ipairs(found) do
    if c.slot==oldSlot and c.id==oldID then pt.selected=i;break end
  end
  pt.state="idle";pt.eventSeen=false
  pocketStatus("Found "..tostring(#found).." recognized item(s) in bag. Select one and Test Open.",true)
  return found
end
function W.PocketTestSelect(index)
  local pt=W.pocketTest
  if pt.state=="watching" then
    pocketStatus("Wait for the current test before changing selection.",false)
    return
  end
  index=math.floor(tonumber(index) or 1)
  if index<1 or index>#pt.candidates then return end
  pt.selected=index
  if W.RefreshPocketTestUI then W.RefreshPocketTestUI() end
end
function W.PocketTestOpen()
  local pt=W.pocketTest
  if pt.state=="watching" then
    pocketStatus("A test is already running. No second activation sent.",true)
    return false
  end
  local selected=pt.candidates[pt.selected]
  if not selected then pocketStatus("No item selected. Rescan your bag first.",true);return false end
  if selected.excluded then
    pocketStatus("Trash (9002952) is excluded from activation for safety.",true)
    return false
  end
  if W.cofferOpen then
    pocketStatus("Close the currently open coffer before testing a bag item.",true)
    return false
  end
  local api=X2Bag
  if not api or type(api.EquipBagItem)~="function" then
    pocketStatus("EquipBagItem is unavailable in this client; nothing attempted.",true)
    return false
  end
  -- The stored slot may have changed since scanning: verify its type AGAIN.
  local info=getInfo(api,"bag",selected.slot)
  if identifier(info)~=selected.id then
    pocketStatus("Item moved or changed slots. Rescan the bag; no activation attempted.",true)
    return false
  end
  local before=W.CofferProbe and W.CofferProbe() or nil
  pt.state="watching";pt.elapsed=0;pt.eventSeen=false
  pt.targetId=selected.id;pt.targetSlot=selected.slot
  pt.startSignature=before and before.signature or nil
  pocketStatus("Called test on slot "..selected.slot.." (ID "..selected.id.."). Watching for a chest-open event...",true)
  -- Exactly ONE opt-in action, no retries and no slot transfers.
  -- 'EquipBagItem' may equip rather than use a chest; outcome is unknown.
  local ok,reply=pcall(function() return api:EquipBagItem(selected.slot,false) end)
  pt.reply=reply
  if not ok then
    pt.state="error"
    pocketStatus("EquipBagItem error: "..tostring(reply)..". No retry was sent.",true)
    return false
  end
  W.Log("Pocket test: EquipBagItem returned "..tostring(reply).." (not proof of opening)")
  if W.RefreshPocketTestUI then W.RefreshPocketTestUI() end
  return true
end
function W.PocketTestCofferOpened()
  local pt=W.pocketTest
  if pt and pt.state=="watching" then
    pt.eventSeen=true
    W.Log("Pocket test: COFFER_INTERACTION_START observed after EquipBagItem attempt")
  end
end
function W.PocketTestTick(dt)
  local pt=W.pocketTest
  if not pt or pt.state~="watching" then return end
  pt.elapsed=pt.elapsed+(tonumber(dt) or 0)
  if pt.eventSeen then
    -- Event is proof of a coffer opening; we still cannot prove which item
    -- caused it without an exposed persistent physical-coffer identifier.
    local probe=W.CofferProbe and W.CofferProbe() or nil
    if probe and probe.capacity and tonumber(probe.capacity)>0 then
      pt.state="observed"
      pocketStatus("Coffer-open event + readable coffer observed. Activation is plausible; verify the opened chest in game.",true)
      return
    end
  end
  if pt.elapsed>=4 then
    pt.state="unverified"
    local probe=W.CofferProbe and W.CofferProbe() or nil
    if pt.eventSeen then
      pocketStatus("Open event seen, but coffer was unreadable. Result inconclusive.",true)
    elseif probe and probe.readable and probe.signature~=pt.startSignature then
      pocketStatus("Coffer data changed but no open event arrived. Possible opening, NOT confirmed.",true)
    else
      pocketStatus("No coffer-open event in 4 seconds. EquipBagItem has NOT been shown to open this chest.",true)
    end
  end
end

-- Inventory Atlas v1.0.5: read-only pocket-item-use API discovery.
-- NEVER enumerate and call unknown functions: only inspect selected method names
-- with a protected property read. Names are speculative until an official API
-- release documents them; "present" does NOT mean safe to invoke.
W.pocketDiscovery = { apiReport="No API probe yet", status="Run Scan APIs, then watch a manual chest opening.",
  watching=false, elapsed=0, duration=12, poll=0, eventCounts={},
  openSeen=false, readableSeen=false, signatureChanged=false, lastFingerprint=nil }
local discoveryGroups = {
  {title="X2Bag", globalName="X2Bag", candidates={
    "UseBagItem", "UseItem", "UseBagSlot", "UseItemBySlot", "UseBagItemBySlot", "UseBagItemBySlotId",
    "EquipBagItem", "GetBagItemInfo", "Capacity"}},
  {title="X2Item", globalName="X2Item", candidates={
    "UseItem", "UseItemByType", "UseBagItem", "UseItemFromBag", "ActivateItem", "GetItemInfoByType"}},
  {title="X2Interaction", globalName="X2Interaction", candidates={
    "Interact", "UseInteraction", "RequestInteraction", "ExecuteInteraction", "StartInteraction", "OpenInteraction"}},
  {title="X2Coffer", globalName="X2Coffer", candidates={
    "OpenCoffer", "Open", "RequestOpen", "UseCoffer", "ActivateCoffer", "Capacity", "CountItems"}}
}
local function discoveryNote(msg)
  W.pocketDiscovery.status=tostring(msg or "")
  W.Log("Pocket discovery: "..W.pocketDiscovery.status)
  if W.RefreshPocketTestUI then W.RefreshPocketTestUI() end
end
function W.PocketSurveyAPIs()
  if W.pocketDiscovery.watching or W.pocketTest.state=="watching" then
    discoveryNote("Another diagnostic is running. Try after it finishes.");return false
  end
  local foundUse = 0
  local foundBaseline = 0
  W.Log("Pocket discovery: v1.0.5 read-only method availability; NO candidate method will be invoked")
  local sources={X2Bag,X2Item,X2Interaction,X2Coffer}
  for groupIndex,group in ipairs(discoveryGroups) do
    local obj=sources[groupIndex]
    if obj == nil then
      W.Log("Pocket discovery: "..group.title.." API unavailable/not imported")
    else
      local found={}
      for _,name in ipairs(group.candidates) do
        local ok,value=pcall(function() return obj[name] end)
        local present=ok and type(value)=="function"
        if present then
          found[#found+1]=name
          if name=="EquipBagItem" or name=="GetBagItemInfo" or name=="Capacity" or
            name=="GetItemInfoByType" or name=="CountItems" then
            foundBaseline=foundBaseline+1
          else
            foundUse=foundUse+1
          end
        end
      end
      if #found==0 then
        W.Log("Pocket discovery: "..group.title.." present; none of the inspected names callable")
      else
        W.Log("Pocket discovery: "..group.title.." callable names = "..table.concat(found,", "))
      end
    end
  end
  W.pocketDiscovery.apiReport="Candidate methods: "..tostring(foundUse).."  |  Known/read APIs: "..tostring(foundBaseline)
  if foundUse==0 then
    discoveryNote("No new candidate use/open method found among inspected names. Read chat for complete list.")
  else
    discoveryNote(tostring(foundUse).." possible names present. DO NOT assume callable signature or safety; review chat.")
  end
  return true
end
function W.PocketWatchManualStart()
  local d=W.pocketDiscovery
  if d.watching then discoveryNote("Manual-open watch is already active; no duplicate watch started.");return false end
  if W.pocketTest.state=="watching" then discoveryNote("Wait for the legacy EquipBagItem test to finish.");return false end
  if W.cofferOpen then discoveryNote("Close any open coffer, then start manual watch.");return false end
  local before=W.CofferProbe and W.CofferProbe() or nil
  d.watching=true
  d.elapsed=0
  d.poll=0
  d.eventCounts={}
  d.openSeen=false
  d.readableSeen=false
  d.signatureChanged=false
  d.lastFingerprint=before and before.signature or nil
  discoveryNote("Manual watch armed (12s). RIGHT-CLICK ONE pocket chest yourself; no addon activation attempted.")
  return true
end
function W.PocketWatchManualEvent(name)
  local d=W.pocketDiscovery
  if not d or not d.watching then return end
  name=tostring(name)
  d.eventCounts[name]=(d.eventCounts[name] or 0)+1
  if name=="COFFER_INTERACTION_START" then d.openSeen=true end
  if d.eventCounts[name]==1 then W.Log("Pocket discovery: observed "..name.." during manual watch") end
end
function W.PocketWatchManualTick(dt)
  local d=W.pocketDiscovery
  if not d or not d.watching then return end
  dt=tonumber(dt) or 0
  if dt<0 then dt=0 end
  d.elapsed=d.elapsed+dt
  d.poll=d.poll+dt
  if d.poll >= 0.5 then
    d.poll=0
    local probe=W.CofferProbe and W.CofferProbe() or nil
    if probe and probe.readable then d.readableSeen=true end
    if probe and probe.readable and probe.signature and probe.signature~=d.lastFingerprint then
      d.signatureChanged=true
    end
  end
  if d.elapsed>=d.duration then W.PocketWatchManualStop(false) end
end
function W.PocketWatchManualStop(cancelled)
  local d=W.pocketDiscovery
  if not d or not d.watching then return end
  d.watching=false
  local events={}
  for _,name in ipairs({"COFFER_INTERACTION_START","COFFER_INTERACTION_END","COFFER_UPDATE","COFFER_TAB_SWITCHED"}) do
    events[#events+1]=name.."="..tostring(d.eventCounts[name] or 0)
  end
  W.Log("Pocket discovery: manual watch events: "..table.concat(events,", "))
  W.Log("Pocket discovery: readable-coffer="..tostring(d.readableSeen)..
    " fingerprint-changed="..tostring(d.signatureChanged))
  if cancelled then
    discoveryNote("Manual watch stopped; see chat for event counts.")
  elseif d.openSeen then
    discoveryNote("Manual opening emitted COFFER_INTERACTION_START; read chat for details.")
  elseif d.readableSeen or d.signatureChanged then
    discoveryNote("No open event, but coffer data was readable/changed. Event hook may not fire here.")
  else
    discoveryNote("No opening event or readable coffer transition. Repeat with a chest visibly opening.")
  end
end

-- Read a small fingerprint of the CURRENT coffer without modifying inventory.
-- This supports an automatic fallback even if COFFER_INTERACTION_START never
-- arrives. A changed fingerprint is only considered real when items are readable.
-- If the game caches a prior coffer unchanged after closing, a subsequent open
-- of that same coffer may not be observable; manual Scan chest still works.
function W.CofferProbe()
  local api = X2Coffer
  if not api then return { readable=false, signature="unavailable" } end
  local capacity = tonumber(safeCall(api, "Capacity"))
  local count = tonumber(safeCall(api, "CountItems"))
  if not capacity or capacity < 1 or capacity > 1000 then
    return { readable=false, capacity=capacity, count=count,
      signature="closed:" .. tostring(capacity) .. ":" .. tostring(count) }
  end
  local slots = {0,1,2,3,4,5,9,19,29,49,79,99,119,149}
  local parts = {tostring(capacity), tostring(count)}
  local seen = 0
  for _, slot in ipairs(slots) do
    if slot < capacity then
      local info = getInfo(api, "coffer", slot)
      if type(info) == "table" then
        local id = info.itemType or info.item_type or info.type or info.itemId or
          info.itemID or info.item_id or info.id
        if id ~= nil then
          seen = seen + 1
          local qty = info.stackCount or info.stack or info.count or
            info.itemCount or info.quantity or "?"
          parts[#parts + 1] = tostring(slot) .. ":" .. tostring(id) .. ":" .. tostring(qty)
        end
      end
    end
  end
  return { readable=seen>0, capacity=capacity, count=count,
    signature=table.concat(parts, "|"), sampleCount=seen }
end

function W.ArmChest(source)
  W.armedChest = source
  W.armedBaseline = W.CofferProbe()
  W.cofferProbeTick = 0
  W.lastChestMessage = "Armed " .. W.SourceLabel(source) .. "; open that chest now."
  W.Log(W.lastChestMessage)
  if W.RefreshUI then W.RefreshUI() end
end

function W.CheckArmedChest(dt)
  if not W.armedChest then return end
  W.cofferProbeTick = W.cofferProbeTick + dt
  if W.cofferProbeTick < 0.8 then return end
  W.cofferProbeTick = 0
  local current = W.CofferProbe()
  local baseline = W.armedBaseline
  if not current.readable then return end
  if baseline and baseline.readable and baseline.signature == current.signature then return end
  local source = W.armedChest
  W.Log("Detected a new coffer inventory; capturing " .. W.SourceLabel(source))
  if W.Scan(source, {manual=true, autoDetected=true}) then
    W.scanTimers.coffer = -1
  end
end

-- Read-only chest recognition experiment (v0.3.15).
-- It only observes X2Coffer's already permitted inventory accessors and
-- compares against existing saved records. It NEVER saves/renames/reassigns
-- a chest, triggers AH searches or assumes that contents are a permanent ID.
-- On some clients a closed coffer can return stale data: keep the actual
-- chest OPEN during this check and do not interpret a match as a UUID.
function W.IdentifyOpenChest(silent)
  local api=X2Coffer
  if not api then
    if not silent then W.lastChestMessage="Identify: coffer API unavailable" end
    if not silent then W.Log(W.lastChestMessage); if W.RefreshUI then W.RefreshUI() end end
    return nil
  end
  local capacity=tonumber(safeCall(api,"Capacity"))
  local occupied=tonumber(safeCall(api,"CountItems"))
  if not capacity or capacity<1 or capacity>1000 then
    if not silent then W.lastChestMessage="Identify: open a furniture or pocket chest first" end
    if not silent then W.Log(W.lastChestMessage); if W.RefreshUI then W.RefreshUI() end end
    return nil
  end
  local contents={}
  local readSlots=0
  local startIndex=identifier(getInfo(api,"coffer",0)) and 0 or 1
  for slot=startIndex,startIndex+capacity-1 do
    local info=getInfo(api,"coffer",slot)
    local id=identifier(info)
    if id then
      local grade=itemGrade(info)
      local qty=tonumber(safeCall(api,"ItemStack",slot)) or
        tonumber(info.stackCount or info.stack or info.count or info.itemCount or
          info.quantity or info.amount) or 1
      if qty>0 then
        local key=tostring(id)..":"..tostring(grade)
        contents[key]=(contents[key] or 0)+qty
        readSlots=readSlots+1
      end
    end
  end
  if readSlots==0 then
    if not silent then W.lastChestMessage="Identify: no readable items (empty chest cannot be identified by contents)" end
    if not silent then W.Log(W.lastChestMessage); if W.RefreshUI then W.RefreshUI() end end
    return nil
  end
  local frequency={}
  local candidates={}
  for source,snap in pairs(W.snapshots) do
    if W.IsActiveSource(source) and source~="bag" and source~="bank" and
       snap and snap.visited and type(snap.items)=="table" then
      local oldCapacity=tonumber(snap.capacity)
      if oldCapacity==nil or oldCapacity==capacity then
        candidates[#candidates+1]={source=source,snap=snap}
        for key,e in pairs(snap.items) do
          if (tonumber(e.qty) or 0)>0 then frequency[key]=(frequency[key] or 0)+1 end
        end
      end
    end
  end
  if #candidates==0 then
    if not silent then W.lastChestMessage="Identify: no saved chests of compatible capacity to compare" end
    if not silent then W.Log(W.lastChestMessage); if W.RefreshUI then W.RefreshUI() end end
    return nil
  end
  local cofferName=safeCall(api,"GetHouseCofferName")
  local houseFlag=safeCall(api,"IsMyHouseCoffer")
  local ranked={}
  for _,c in ipairs(candidates) do
    local source,snap=c.source,c.snap
    local old=snap.items
    local total,shared,keysMatched,liveCount=0,0,0,0
    local visited={}
    for key,qty in pairs(contents) do
      liveCount=liveCount+1
      visited[key]=true
      local weight=1+2/(frequency[key] or 1)
      total=total+weight
      if old[key] and (tonumber(old[key].qty) or 0)>0 then
        shared=shared+weight
        keysMatched=keysMatched+1
      end
    end
    for key,e in pairs(old) do
      if (tonumber(e.qty) or 0)>0 and not visited[key] then
        total=total+1+2/(frequency[key] or 1)
      end
    end
    local score=(total>0 and shared/total or 0)
    -- A fresh content scan is not proof of a specific chest. Capacity is a
    -- hard constraint; storage name and 'IsMyHouseCoffer' are only hints.
    local kind=source:match("^pocket") and "pocket" or "housing"
    if houseFlag==true and kind~="housing" then score=score*0.65 end
    if type(cofferName)=="string" and cofferName~="" and
       type(snap.storageName)=="string" and snap.storageName~="" and
       cofferName~=snap.storageName then
      score=score*0.85
    end
    ranked[#ranked+1]={source=source,score=score,shared=keysMatched,
      newKeys=liveCount,kind=kind}
  end
  table.sort(ranked,function(a,b)
    if a.score~=b.score then return a.score>b.score end
    return a.source<b.source
  end)
  local best,second=ranked[1],ranked[2]
  local nextScore=second and second.score or 0
  local highConfidence=best.shared>=5 and best.score>=0.78 and
    best.score-nextScore>=0.16
  local plausible=best.shared>=3 and best.score>=0.42
  local bestPct=math.floor(best.score*100+0.5)
  local other=second and ("; next "..W.SourceLabel(second.source).." "..
    math.floor(second.score*100+0.5).."%") or ""
  local prefix=highConfidence and "LIKELY" or (plausible and "POSSIBLE" or "UNKNOWN")
  if not silent then
    W.lastChestMessage="Identify "..prefix..": "..W.SourceLabel(best.source)..
      " ("..bestPct.."%, "..best.shared.." matching types)"..other
    W.Log(W.lastChestMessage)
    W.Log("Identity probe: "..readSlots.." readable stacks, capacity="..
      capacity..", occupied="..tostring(occupied)..", cofferName="..
      tostring(cofferName)..", houseFlag="..tostring(houseFlag)..
      "; NO saved inventory changes")
    if W.RefreshUI then W.RefreshUI() end
  end
  return {best=best,second=second,highConfidence=highConfidence,
    plausible=plausible,readSlots=readSlots,capacity=capacity,ranked=ranked}
end

-- Public v1.0: register a NEW, independently observed coffer without requiring
-- fixed housing/pocket indices. A live event OR a stable transition from a
-- different observed coffer is required. Merely seeing cached X2Coffer data
-- after login does not create storage entries.
local function readDiscoveryContents()
  local capacity=tonumber(safeCall(X2Coffer,"Capacity"))
  local occupied=tonumber(safeCall(X2Coffer,"CountItems"))
  if not capacity or capacity<1 or capacity>1000 then return nil end
  local items,stacks,valid={},{},0
  local startIndex=identifier(getInfo(X2Coffer,"coffer",0)) and 0 or 1
  for slot=startIndex,startIndex+capacity-1 do
    local info=getInfo(X2Coffer,"coffer",slot)
    local id=identifier(info)
    if id then
      local grade=itemGrade(info)
      local qty=tonumber(safeCall(X2Coffer,"ItemStack",slot)) or
        tonumber(info.stackCount or info.stack or info.count or info.quantity or info.amount) or 1
      if qty>0 then
        valid=valid+1
        local key=tostring(id)..":"..tostring(grade)
        items[key]=(items[key] or 0)+qty
        stacks[#stacks+1]={id=id,grade=grade,qty=qty,slot=slot}
      end
    end
  end
  if valid<1 or (occupied and occupied>valid+1) then return nil end
  return {capacity=capacity,occupied=occupied,items=items,stacks=stacks,valid=valid,
    name=safeCall(X2Coffer,"GetHouseCofferName")}
end
function W.NewCofferSafetyCheck(info,kind)
  if not info then return false,"Contents not ready or unreadable" end
  local matchedSource=nil
  for source,snap in pairs(W.snapshots) do
    if source~="bag" and source~="bank" and W.IsActiveSource(source) and snap.visited then
      local oldKind=source:match("^pocket") and "pocket" or "housing"
      if (not snap.capacity or snap.capacity==info.capacity) then
        local currentTypes,oldTypes,shared=0,0,0
        for k in pairs(info.items) do
          currentTypes=currentTypes+1
          if snap.items and snap.items[k] then shared=shared+1 end
        end
        for _ in pairs(snap.items or {}) do oldTypes=oldTypes+1 end
        -- Even ONE common key is suspicious when either chest is sparse.
        -- Do not duplicate already-known chests with only a handful of items.
        if (shared>=2 and shared>=math.min(currentTypes,oldTypes)*0.25) or
           (shared>=1 and math.min(currentTypes,oldTypes)<=3) then
          matchedSource=source
          break
        end
      end
    end
  end
  if matchedSource then
    return false,"Potential existing chest "..W.SourceLabel(matchedSource).."; no duplicate created"
  end
  return true,nil
end
function W.AutoRegisterNewChest(mode,signature)
  local state=W.autoChest
  if state.source then return false end
  local validProof=(mode=="event" and state.eventOpen) or mode=="transition"
  if not validProof then return false end
  local sig=signature
  if not sig or sig=="unreadable" then return false end
  -- A user-deleted chest must not pop back into the registry while the same
  -- contents remain visible in the coffer API cache.
  if state.deletedSignature and sig==state.deletedSignature then return false end
  if state.newProbeSignature==sig then
    state.newProbeCount=state.newProbeCount+1
  else
    state.newProbeSignature=sig;state.newProbeCount=1
  end
  -- Two independent stable observations, including the first event attempt.
  if state.newProbeCount<2 then return false end
  local info=readDiscoveryContents()
  if not info then return false end
  local kind=W.DetectStorageKind()
  local safe,reason=W.NewCofferSafetyCheck(info,kind)
  if not safe then
    if state.announcedUnknown~=sig then
      state.announcedUnknown=sig
      W.lastChestMessage=reason..". Use manual scan/confirmation if needed."
      W.Log(W.lastChestMessage)
      if W.RefreshUI then W.RefreshUI() end
    end
    return false
  end
  local source=W.NextStorageSource(kind)
  if not source then
    W.lastChestMessage="Storage registry limit reached; cannot create a new chest"
    W.Log(W.lastChestMessage)
    return false
  end
  if not W.Scan(source,{eventConfirmed=true,force=true,manual=false}) then return false end
  if not W.HasSnapshot(source) then return false end
  state.source=source
  state.transitionProof=nil
  state.mode=mode
  state.registeredSession=true
  state.syncClock=0;state.pendingSync=-1
  state.eventAttempts=0
  state.announcedUnknown=nil
  W.activeChest=source
  if kind=="pocket" then W.selectedPocket=tonumber(source:match("%d+"))
  else W.selectedHousing=tonumber(source:match("%d+")) end
  W.selectedStorageKind=kind
  W.SaveOptions()
  W.lastChestMessage="New "..(kind=="pocket" and "pocket" or "furniture")..
    " chest discovered: "..W.SourceLabel(source).." ("..info.valid.." stacks). Auto tracking enabled."
  W.Log(W.lastChestMessage)
  if W.RefreshUI then W.RefreshUI() end
  return true
end

-- v0.3.16: conservative, automatic, event-assisted chest-to-snapshot linking.
-- Never guess a new storage slot, overwrite another source on a weak match,
-- or pretend the coffer's cached item table is a stable world-object ID.
function W.AutoChestLink(mode)
  local result=W.IdentifyOpenChest(true)
  local state=W.autoChest
  if not result or not result.highConfidence or not result.best then
    return false
  end
  local best=result.best
  if best.shared<5 or not W.HasSnapshot(best.source) then return false end
  if state.source~=best.source then
    state.source=best.source
    state.transitionProof=nil
    state.registeredSession=false
    state.mode=mode or "poll"
    state.syncClock=0
    state.pendingSync=0.45
    W.activeChest=best.source
    W.lastChestMessage="Auto-linked "..W.SourceLabel(best.source).." ("..
      math.floor(best.score*100+0.5).."% identity match). Tracking changes."
    W.Log(W.lastChestMessage)
    if W.RefreshUI then W.RefreshUI() end
  end
  state.eventAttempts=0
  return true
end
function W.AutoLinkCurrentChest()
  local ok=W.AutoChestLink("manual")
  if not ok then
    W.IdentifyOpenChest(false)
    W.Log("Auto-link refused: uncertain identity. Select/confirm its storage slot if necessary.")
  else
    W.autoChest.pendingSync=0
  end
  return ok
end
function W.AutoCofferOpened()
  local state=W.autoChest
  -- A distinct user-driven open is allowed to discover a deleted chest again.
  state.deletedSignature=nil
  state.eventOpen=true
  state.source=nil;state.mode="event";state.eventAttempts=0
  state.pendingSync=-1;state.syncClock=0
  state.registeredSession=false;state.newProbeSignature=nil;state.newProbeCount=0
  state.announcedUnknown=nil;state.fingerprint=nil;state.transitionProof=nil
  state.candidate=nil;state.candidateCount=0
  -- Coffer item data may not be populated on the same frame as the event.
  -- Try again on subsequent update ticks rather than guessing from stale data.
  W.lastChestMessage="Chest opened: recognizing saved location..."
end
function W.AutoCofferClosed()
  local state=W.autoChest
  if state.eventOpen and state.source then
    -- Best effort final read ONLY while identity remains verified. Native
    -- coffer caches can retain stale data after the close animation.
    local confirmed=W.IdentifyOpenChest(true)
    if confirmed and confirmed.highConfidence and
        confirmed.best.source==state.source then
      W.Scan(state.source,{eventConfirmed=true,force=true,autoSync=true})
    end
  end
  state.deletedSignature=nil
  state.eventOpen=false;state.source=nil;state.mode=nil
  state.pendingSync=-1;state.syncClock=0;state.candidate=nil;state.candidateCount=0
  state.registeredSession=false;state.newProbeSignature=nil;state.newProbeCount=0
  state.announcedUnknown=nil;state.fingerprint=nil;state.transitionProof=nil
  W.activeChest=nil
  W.lastChestMessage="Chest closed. Auto tracking ready for next chest."
end
function W.AutoCofferUpdated()
  local state=W.autoChest
  if state.eventOpen and state.source then
    state.pendingSync=0.85 -- coalesce rapid coffer update events
  end
end
function W.AutoChestTick(dt)
  local state=W.autoChest
  state.clock=state.clock+(tonumber(dt) or 0)
  if state.clock<0.90 then return end
  local elapsed=state.clock
  state.clock=0
  local probe=W.CofferProbe()
  -- Keep the baseline even when no reliable close event is delivered. A
  -- changed result, observed twice, is a *hint* that another chest is open.
  local sig=probe.readable and probe.signature or nil
  if state.deletedSignature and sig~=state.deletedSignature then
    state.deletedSignature=nil
  end
  if state.fingerprint==nil then
    state.fingerprint=sig or "unreadable"
  elseif sig and sig~=state.fingerprint then
    if state.candidate==sig then state.candidateCount=state.candidateCount+1
    else state.candidate=sig;state.candidateCount=1 end
    if state.candidateCount>=2 then
      state.fingerprint=sig
      state.candidate=nil;state.candidateCount=0
      state.transitionProof=sig
      -- Recheck full contents, not just 14 sampled slots. If a chest changed
      -- or we visited another, the best candidate must remain unambiguous.
      local linked=W.AutoChestLink(state.eventOpen and "event" or "poll")
      if linked and state.source then
        state.registeredSession=false
        state.pendingSync=0.2 -- fingerprint settled; reconcile promptly
      else
        -- A true data transition is observable even where open events do not
        -- fire. Unlink a prior session before classifying a clearly novel box.
        if state.source and not (state.registeredSession and state.eventOpen) then
          -- Can happen when the client initially returns stale, cached coffer
          -- contents right after a new open event. Never write the old source.
          state.source=nil;state.pendingSync=-1
          state.registeredSession=false;W.activeChest=nil
        end
        if not state.source then
          W.AutoRegisterNewChest(state.eventOpen and "event" or "transition",sig)
        end
      end
    end
  else
    state.candidate=nil;state.candidateCount=0
    if not sig then state.fingerprint="unreadable" end
  end
  if not state.eventOpen and not state.source and probe.readable and
     state.transitionProof==sig then
    W.AutoRegisterNewChest("transition",sig)
  end
  if state.eventOpen and not state.source and probe.readable then
    state.eventAttempts=state.eventAttempts+1
    if state.eventAttempts<=10 then
      if not W.AutoChestLink("event") then W.AutoRegisterNewChest("event",sig) end
    end
  end
  if not state.source then return end
  if not probe.readable and not state.eventOpen then
    state.source=nil;state.pendingSync=-1;W.activeChest=nil
    return
  end
  state.syncClock=state.syncClock+elapsed
  local due=false
  if state.pendingSync>=0 then
    state.pendingSync=state.pendingSync-elapsed
    if state.pendingSync<=0 then due=true;state.pendingSync=-1 end
  end
  if not due and state.syncClock<3.0 then return end
  -- Before every automatic write, do a FULL fingerprint comparison. This
  -- prevents an inferred/polled session from updating the wrong saved chest.
  local verified=W.IdentifyOpenChest(true)
  -- For a newly registered chest in a CONFIRMED open-event session, an
  -- inventory transfer may leave too few item types to pass the usual
  -- five-item re-identification rule. The open session itself is the guard.
  local confirmedNewSession=state.registeredSession and state.eventOpen and
    W.HasSnapshot(state.source) and
    tonumber(probe.capacity)==tonumber(W.snapshots[state.source].capacity)
  if not confirmedNewSession and (not verified or not verified.highConfidence or
     verified.best.source~=state.source) then
    if not state.eventOpen then
      W.Log("Auto sync held: ambiguous or different chest; no saved records overwritten")
      state.source=nil;state.pendingSync=-1;W.activeChest=nil
      W.lastChestMessage="Auto sync paused: identity no longer verified."
      if W.RefreshUI then W.RefreshUI() end
    end
    return
  end
  state.syncClock=0;state.pendingSync=-1
  W.Scan(state.source,{eventConfirmed=true,force=true,autoSync=true})
end

function W.ManualScanChest()
  local state=W.autoChest
  -- An explicit selection in Storage is the user's override, not a guess.
  -- Never force-save into a remembered automatic link if the live chest's
  -- complete fingerprint no longer agrees with that previously saved chest.
  local selected=W.ui and W.ui.storageSelected
  if W.ui and W.ui.tab=="Storage" and type(selected)=="string" and W.HasSnapshot(selected) then
    return W.Scan(selected,{manual=true,force=true,eventConfirmed=state.eventOpen})
  end
  if state and state.source and W.HasSnapshot(state.source) then
    local current=W.IdentifyOpenChest(true)
    if current and current.highConfidence and current.best.source==state.source then
      return W.Scan(state.source,{manual=true,force=true})
    end
    state.source=nil;state.pendingSync=-1;W.activeChest=nil
  end
  local kind=W.DetectStorageKind()
  local source=W.NextStorageSource(kind)
  if not source then W.Log("Storage limit reached; cannot register another chest") return false end
  local index=tonumber(source:match("%d+")) or 1
  if kind=="pocket" then W.selectedPocket=index else W.selectedHousing=index end
  W.selectedStorageKind=kind
  -- A truly empty chest can only be captured after a confirmed open event.
  return W.Scan(source,{manual=true,eventConfirmed=state.eventOpen,recognize=true})
end

function W.AllItems()
  local totals = {}
  for source, snapshot in pairs(W.snapshots) do
    if snapshot.visited and W.IsActiveSource(source) then
      for key, e in pairs(snapshot.items or {}) do
        if not totals[key] then totals[key] = {id=e.id,grade=e.grade,name=e.name,qty=0,untradeableQty=0,bindingVerifiedQty=0,sources={}} end
        totals[key].qty = totals[key].qty + e.qty
        totals[key].untradeableQty = totals[key].untradeableQty +
          math.min(e.qty, math.max(0, tonumber(e.untradeableQty) or 0))
        totals[key].bindingVerifiedQty = totals[key].bindingVerifiedQty +
          math.min(e.qty, math.max(0, tonumber(e.bindingVerifiedQty) or 0))
        totals[key].sources[source] = (totals[key].sources[source] or 0) + e.qty
      end
    end
  end
  return totals
end
function W.GetTotals()
  local known, unknown, types, stacks = 0, 0, 0, 0
  for key, e in pairs(W.AllItems()) do
    types = types + 1
    stacks = stacks + e.qty
    local excluded = W.TradeStatus(e)
    local eligibleQty=math.max(0,e.qty-excluded)
    local price=W.prices[key]
    if eligibleQty>0 then
      if price and price>0 then known=known+eligibleQty*price
      else unknown=unknown+1 end
    end
  end
  return known, unknown, types, stacks
end
function W.FormatGold(copper)
  return string.format("%.2f g", math.floor((tonumber(copper) or 0) / 10000 * 100 + 0.5) / 100)
end

-- Debug formatting is intentionally bounded: never attempt to serialize the
-- complete game userdata or follow nested game tables recursively.
local function describe(value, depth)
  depth = depth or 0
  if value == nil then return "nil" end
  if type(value) ~= "table" then
    local s = tostring(value)
    if #s > 90 then return string.sub(s, 1, 87) .. "..." end
    return type(value) .. ":" .. s
  end
  local keys = {}
  for key in pairs(value) do keys[#keys+1] = key end
  table.sort(keys, function(a,b) return tostring(a)<tostring(b) end)
  local parts = {}
  for i=1, math.min(#keys, 15) do
    local key=keys[i]
    local val=value[key]
    parts[#parts+1] = tostring(key) .. "=" .. (depth >= 1 and (type(val) .. ":" .. tostring(val)) or describe(val, depth+1))
  end
  if #keys>15 then parts[#parts+1]="... (" .. tostring(#keys-15) .. " more)" end
  return "{" .. table.concat(parts, ", ") .. "}"
end
W.Describe = describe

-- GetLowestPrice has a 500ms cooldown. Call one item every 0.70 seconds.
-- Prices are assumed to be copper per unit, not prices for an entire lot.
local function numberFromResult(value)
  if type(value) == "number" and value > 0 then return math.floor(value) end
  if type(value) == "string" then
    local n = tonumber(value)
    if n and n > 0 then return math.floor(n) end
  end
  if type(value) == "table" then
    for _, field in ipairs({"lowestPrice","minPrice","price","directPrice","buyoutPrice","copper","amount"}) do
      local n = numberFromResult(value[field])
      if n then return n end
    end
  end
end
-- Known permanently bound inventory entries are not marketable.
-- These are intentionally skipped rather than treated as zero-price AH offers.
local function neverAuctionable(name)
  local n = string.lower(tostring(name or ""))
  return n == "abyssal crystal" or
    string.match(n, "^bound%s") ~= nil or
    string.find(n, "soulbound", 1, true) ~= nil
end
function W.RebuildPriceQueue(reset)
  if reset then W.prices = {} end
  W.priceQueue = {}
  for key, e in pairs(W.AllItems()) do
    if not W.prices[key] and not neverAuctionable(e.name) and W.TradeStatus(e)<e.qty then
      W.priceQueue[#W.priceQueue + 1] = {key=key,id=e.id,grade=e.grade}
    end
  end
  table.sort(W.priceQueue, function(a,b) return a.id < b.id or (a.id == b.id and a.grade < b.grade) end)
  W.priceCursor = 1
  W.priceTick = 0.7
end
function W.RefreshPrices()
  -- Legacy API is unreliable; never erase verified market quotes on a retry.
  W.RebuildPriceQueue(false)
  W.priceOutcomes = {positive=0, zero=0, empty=0, unexpected=0, errors=0}
  W.lastPriceError = nil
  W.priceEmptyStreak = 0
  W.priceAutoPaused = false
  W.Log("Refreshing AH quotes (one every 0.7 seconds). Unknown values stay unpriced")
  if W.RefreshUI then W.RefreshUI() end
end

-- Stone Brick is a tradeable test material. Never select Abyssal Crystal:
-- it is always bound and its nil AH result proves nothing about price lookup.
-- Resolve the item type from the current tracked snapshots (no hard-coded ID).
function W.DebugAH()
  if not (X2Auction and type(X2Auction.GetLowestPrice) == "function") then
    W.Log("AH debug: X2Auction:GetLowestPrice is unavailable")
    return
  end
  local candidate
  for key, e in pairs(W.AllItems()) do
    local name = string.lower(tostring(e.name or ""))
    -- Prefer the exact marketable item, not an adjective variant or bound item.
    if name == "stone brick" and not neverAuctionable(e.name) then
      candidate = {key=key, id=e.id, grade=e.grade, name=e.name}
      break
    end
  end
  if not candidate then
    W.Log("AH debug: Stone Brick isn't in tracked inventory/warehouse/chests. " ..
      "Put at least one Stone Brick in your bag, click Scan bag, then Debug AH. " ..
      "No bound-item substitute will be used.")
    return
  end
  W.ahDebugQueue = {}
  local seen = {}
  -- Check the item's stored grade and alternative grade conventions. Never
  -- apply an alternate grade's result as the stored item price.
  for _, g in ipairs({candidate.grade, 0, 1, 2, 3}) do
    if not seen[g] then
      W.ahDebugQueue[#W.ahDebugQueue + 1] = {
        key=candidate.key, id=candidate.id, grade=g, originalGrade=candidate.grade,
        name=candidate.name, diagnosticOnly=(g ~= candidate.grade)
      }
      seen[g] = true
    end
  end
  W.Log("AH Stone Brick probe queued: type=" .. tostring(candidate.id) ..
    ", stored grade=" .. tostring(candidate.grade) .. "; testing " ..
    tostring(#W.ahDebugQueue) .. " grades at 0.7s intervals. " ..
    "Check the same item in the live AH.")
end

function W.PriceStep()
  -- Avoid hundreds of fruitless API calls when the server consistently
  -- answers nil. Debuggers can still inspect the current AH results.
  local debug = W.ahDebugQueue and #W.ahDebugQueue > 0
  if W.priceAutoPaused and not debug then return end
  local q
  if debug then
    q = table.remove(W.ahDebugQueue, 1)
  else
    q = W.priceQueue[W.priceCursor]
    if not q then return end
    W.priceCursor = W.priceCursor + 1
  end
  if not (X2Auction and type(X2Auction.GetLowestPrice) == "function") then
    W.lastPriceError = "GetLowestPrice unavailable"
    if debug then W.Log("AH debug: " .. W.lastPriceError) end
    return
  end
  local ok, a, b, c = pcall(function() return X2Auction:GetLowestPrice(q.id, q.grade) end)
  if debug then
    if not ok then
      W.Log("AH debug ERROR: " .. tostring(a))
    else
      W.Log("AH debug raw reply for " .. tostring(q.name) ..
        " id=" .. tostring(q.id) .. " grade=" .. tostring(q.grade) ..
        ": a=" .. describe(a) .. " b=" .. describe(b) .. " c=" .. describe(c) ..
        (q.diagnosticOnly and " (comparison only; not saved)" or ""))
    end
  end
  if not ok then
    W.lastPriceError = tostring(a)
    W.priceOutcomes.errors = W.priceOutcomes.errors + 1
    if W.RefreshUI then W.RefreshUI() end
    return
  end
  local price = numberFromResult(a) or numberFromResult(b) or numberFromResult(c)
  if price and price > 0 then
    if not q.diagnosticOnly then
      if not W.prices[q.key] then W.stats.prices = W.stats.prices + 1 end
      W.prices[q.key] = price
    end
    W.priceOutcomes.positive = W.priceOutcomes.positive + 1
    if debug then W.Log("AH debug interpreted " .. tostring(price) ..
      " copper/unit (" .. W.FormatGold(price) .. "); compare against the AH listing") end
  elseif a == 0 or b == 0 or c == 0 then
    W.priceOutcomes.zero = W.priceOutcomes.zero + 1
  elseif a == nil and b == nil and c == nil then
    W.priceOutcomes.empty = W.priceOutcomes.empty + 1
  else
    W.priceOutcomes.unexpected = W.priceOutcomes.unexpected + 1
  end
  -- A run of nil replies most likely indicates an unpopulated market cache,
  -- no usable access to the endpoint, or an unsupported response pattern.
  -- Never silently call these 600 times on login.
  if not debug then
    if a == nil and b == nil and c == nil then
      W.priceEmptyStreak = W.priceEmptyStreak + 1
      if W.priceEmptyStreak >= 12 then
        W.priceAutoPaused = true
        W.Log("AH quote queue paused: 12 consecutive nil replies. " ..
          "Search Stone Brick in the normal AH, then click AH results. " ..
          "Use AH prices to restart quotes later.")
      end
    else
      W.priceEmptyStreak = 0
    end
  end
  if W.RefreshUI then W.RefreshUI() end
end

-- Read already-loaded Auction House search results. Unlike SearchAuctionArticle,
-- these accessors do not initiate an auction search or change the native AH UI.
-- We purposely do not calculate a gold price until we have confirmed the live
-- result schema, stack quantities, and whether a quoted price is per lot.
local function auctionRead(method, ...)
  if not X2Auction or type(X2Auction[method]) ~= "function" then
    return false, "unavailable"
  end
  local args = {...}
  local ok, value = pcall(function()
    return X2Auction[method](X2Auction, unpackArgs(args))
  end)
  return ok, value
end

function W.DebugAHListings(fromEvent, eventPayload)
  local methods = {"GetSearchedItemCount", "GetSearchedItemTotalCount", "GetSearchedItemPage"}
  local measurements = {}
  local count = nil
  for _, method in ipairs(methods) do
    local ok, value = auctionRead(method)
    measurements[#measurements + 1] = method .. "=" ..
      (ok and describe(value) or "ERROR:" .. tostring(value))
    if method == "GetSearchedItemCount" and ok then
      count = tonumber(value)
    end
  end
  W.Log("AH listings " .. (fromEvent and "(search event)" or "(current results)") ..
    ": " .. table.concat(measurements, " | "))

  -- Check both index conventions while only logging a handful of entries.
  -- An empty search can return nil at either index; avoid treating nil as 0g.
  local indices = {1, 0, 2, 3}
  local seenCount = 0
  for _, index in ipairs(indices) do
    local ok, info = auctionRead("GetSearchedItemInfo", index)
    if not ok then
      W.Log("AH listing index " .. index .. " ERROR: " .. tostring(info))
      break
    elseif info ~= nil then
      seenCount = seenCount + 1
      W.Log("AH listing index " .. index .. ": " .. describe(info))
    end
  end
  if seenCount == 0 then
    W.Log("AH listing details empty. Search 'Stone Brick' in the normal AH " ..
      "using the Search button, then click AH results again.")
  else
    W.Log("AH listing records visible: " .. seenCount ..
      ". Diagnostic only: no price has been assigned or saved.")
  end
  if not fromEvent then
    W.ahWatch = 2
    W.Log("AH event watch armed for the next two AH search updates. " ..
      "If no listings were shown, search Stone Brick again and review chat.")
  end
  if type(eventPayload) == "table" then
    W.Log("AH event payload type=table, shape=" .. describe(eventPayload))
    if type(eventPayload[1]) == "table" then
      W.Log("AH event first listing=" .. describe(eventPayload[1]))
    end
  elseif eventPayload ~= nil then
    W.Log("AH event payload=" .. describe(eventPayload))
  end
  return count, seenCount
end

-- SearchAuctionArticle is documented to deliver a table via this event;
-- it is NOT documented to replace the native GetSearchedItemInfo page.
-- Event handlers may prepend their widget to the returned arguments.
-- Inspect the event independently from the native AH screen and NEVER
-- write a market quote based on an unverified event schema.
function W.OnAHSearchEvent(origin, ...)
  if W.ahBatch and W.ahBatch.running and W.ahBatch.inflight then
    W.ahBatch.inflight.event=true
  end
  W.ahEventReceived = true
  W.ahPollClock = 0.45
  local probe = W.ahSingleProbe
  local args = select('#', ...)
  if probe then
    probe.eventCount = (probe.eventCount or 0) + 1
    if not probe.reportedEvent then
      probe.reportedEvent = true
      W.Log('Test search EVENT: received AUCTION_ITEM_SEARCHED at ' ..
        tostring(origin) .. ', args=' .. tostring(args) ..
        ' after ' .. string.format('%.1f', probe.time or 0) .. 's')
      for i = 1, math.min(args, 5) do
        local value = select(i, ...)
        local isWidget = W.ui and (value == W.ui.window or value == W.ui.launcher)
        if isWidget then
          W.Log('Test search EVENT arg' .. i .. ': widget (ignored)')
        elseif type(value) == 'table' then
          local summary = describe(value)
          if #summary > 470 then summary = string.sub(summary, 1, 470) .. '...' end
          W.Log('Test search EVENT arg' .. i .. ': table ' .. summary)
          -- Some event payloads wrap results as data/list/articles; inspect
          -- the first record only, without using its unknown fields as a quote.
          for _, field in ipairs({'items','data','list','articles','results'}) do
            if type(value[field]) == 'table' then
              local inner = value[field]
              local record = inner[1] or inner[0]
              if type(record) == 'table' then
                local s=describe(record)
                if #s>470 then s=string.sub(s,1,470)..'...' end
                W.Log('Test search EVENT ' .. field .. '[1]: ' .. s)
              end
            end
          end
          if type(value[1]) == 'table' or type(value[0]) == 'table' then
            local s = describe(value[1] or value[0])
            if #s > 470 then s=string.sub(s,1,470)..'...' end
            W.Log('Test search EVENT first row: ' .. s)
          end
        else
          W.Log('Test search EVENT arg' .. i .. ': ' .. describe(value))
        end
      end
      local okCount, nativeCount = auctionRead('GetSearchedItemCount')
      local okPage, nativePage = auctionRead('GetSearchedItemPage')
      local okFirst, nativeFirst = auctionRead('GetSearchedItemInfo', 1)
      local firstName = okFirst and type(nativeFirst)=='table' and
        (nativeFirst.name or nativeFirst.itemName or nativeFirst.item_name) or 'none'
      W.Log('Test search EVENT native: count=' ..
        (okCount and tostring(nativeCount) or '?') ..
        ', page=' .. (okPage and tostring(nativePage) or '?') ..
        ', first=' .. tostring(firstName))
      W.Log('Test search EVENT: boolean:false also occurs on successful manual searches; this event alone is not proof of query success')
    end
  elseif W.ahManualWatch then
    -- Observe a normal in-game AH search, without initiating one ourselves.
    -- This establishes whether a boolean:false payload also occurs when the
    -- player's ordinary AH search succeeds and lists Stone Bricks.
    local watch = W.ahManualWatch
    watch.events = (watch.events or 0) + 1
    if watch.events <= 3 then
      W.Log('Manual AH EVENT #' .. watch.events .. ': ' .. tostring(origin) ..
        ', args=' .. tostring(args) .. ', elapsed=' ..
        string.format('%.1fs', watch.time or 0))
      for i=1, math.min(args, 4) do
        local value=select(i,...)
        local s=describe(value)
        if #s>350 then s=string.sub(s,1,350)..'...' end
        W.Log('Manual AH EVENT arg' .. i .. ': ' .. s)
      end
      local ok, count=auctionRead('GetSearchedItemCount')
      W.Log('Manual AH EVENT native visible count=' ..
        (ok and tostring(count) or 'unavailable'))
    end
  elseif (W.ahWatch or 0) > 0 then
    W.ahWatch = W.ahWatch - 1
    local payload = nil
    for i = 1, args do
      local v=select(i,...)
      if type(v)=='table' and not (W.ui and
        (v==W.ui.window or v==W.ui.launcher)) then payload=v; break end
    end
    W.DebugAHListings(true, payload)
  end
end

-- v0.1.14: controlled read-only comparison with a normal UI AH search.
-- No request is sent; the user manually searches Stone Brick in the native AH.
function W.ArmAHManualWatch()
  if W.ahSingleProbe then
    W.Log('Manual AH watch unavailable during Test search; no request sent')
    return false
  end
  if W.ahManualWatch then
    W.Log('Manual AH watch already running. Search Stone Brick using the normal AH Search button')
    return false
  end
  if (W.ahEventSubscriptions or 0) < 1 and W.EnsureAHListener then
    W.EnsureAHListener()
  end
  if (W.ahEventSubscriptions or 0) < 1 then
    W.Log('Manual AH watch unavailable: event listener not registered')
    return false
  end
  local ok, count=auctionRead('GetSearchedItemCount')
  W.ahManualWatch={time=0, events=0, startingCount=ok and tostring(count) or '?'}
  W.Log('Manual AH watch ARMED for 15 seconds. In the normal Auction House, ' ..
    'search Stone Brick and click its own Search button. No addon request sent')
  return true
end

function W.CheckManualAHWatch(dt)
  local watch=W.ahManualWatch
  if not watch then return end
  watch.time=(watch.time or 0)+(tonumber(dt) or 0)
  if watch.time < 15 then return end
  local ok, count=auctionRead('GetSearchedItemCount')
  local firstName='none'
  if ok and tonumber(count) and tonumber(count)>0 then
    local firstOk,first=auctionRead('GetSearchedItemInfo',1)
    if firstOk and type(first)=='table' then
      firstName=tostring(first.name or first.itemName or first.item_name or first.itemType or 'fields unknown')
    end
  end
  W.Log('Manual AH watch DONE: event calls=' .. tostring(watch.events or 0) ..
    ', native counts=' .. tostring(watch.startingCount) .. ' -> ' ..
    (ok and tostring(count) or '?') .. ', first listing=' .. firstName ..
    '. Report this and any Manual AH EVENT lines')
  W.ahManualWatch=nil
end

-- Capture unit prices from the player's already-loaded, native AH search.
-- These are ASK prices on the visible page ONLY, not completed trades, not
-- exhaustive market quotes, and not a substitute for a server-side price API.
-- Deliberately never call SearchAuctionArticle or alter the native AH filters.
local function numericPositive(v)
  if type(v) == "number" then return v > 0 and v or nil end
  if type(v) == "string" then
    local n = tonumber((string.gsub(v, ",", "")))
    if n and n > 0 then return n end
  end
  return nil
end
local function firstPositive(t, fields)
  for _, field in ipairs(fields) do
    local v = numericPositive(t[field])
    if v then return v, field end
  end
  return nil
end
local function textName(s)
  return string.lower((tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")))
end
local function sameAuctionGrade(inventoryGrade, listing)
  local raw = listing.itemGrade or listing.gradeNum or listing.gradeId or listing.grade
  if raw == nil then return nil end -- unknown grade cannot be valued reliably
  local n = tonumber(raw)
  if n then
    -- The client may represent Basic as 0 in bags and 1 in AH results.
    if (n==0 or n==1) and (inventoryGrade==0 or inventoryGrade==1) then return true end
    return tonumber(inventoryGrade) == n
  end
  if type(raw) == "string" then
    local g = GRADE_NAMES[string.lower(raw)]
    if not g then return nil end
    -- Basic material grade is represented as 0 in the bag and "Basic" in AH.
    if g == 1 and (inventoryGrade == 0 or inventoryGrade == 1) then return true end
    return inventoryGrade == g
  end
  return nil
end
local function listingItemId(info)
  -- Never use category_id, auction articleId, or source identifiers as item ID.
  return tonumber(info.itemType or info.itemId or info.item_id or
    info.itemID or info.item_type)
end
local function listingItemName(info)
  return textName(info.name or info.itemName or info.item_name or info.category)
end
local LOT_FIELDS={"itemStack", "itemStackCount", "stackCount", "stackSize",
  "itemCount", "stack", "count", "quantity", "itemQuantity", "itemNum",
  "itemStackNum", "itemAmount", "amount", "itemQty", "stackNum",
  "partitionCount", "itemStackSize"}
local PRICE_FIELDS={"directPriceStr", "buyoutPrice", "directPrice", "buyoutPriceStr"}

function W.AHListingFields()
  local ok, info = auctionRead("GetSearchedItemInfo", 1)
  if not ok or type(info) ~= "table" then
    W.Log("AH fields: first listing unreadable; run a native AH search first")
    return
  end
  local keys = {}
  for key in pairs(info) do keys[#keys+1] = tostring(key) end
  table.sort(keys)
  for i=1, #keys, 11 do
    local slice={}
    for j=i, math.min(#keys,i+10) do slice[#slice+1]=keys[j] end
    W.Log("AH fields " .. tostring(i) .. "-" .. tostring(math.min(#keys,i+10)) ..
      " of " .. tostring(#keys) .. ": " .. table.concat(slice, ", "))
  end
  local price, pf=firstPositive(info, PRICE_FIELDS)
  local count, cf=firstPositive(info, LOT_FIELDS)
  W.Log("AH first listing: name=" .. tostring(listingItemName(info)) ..
    " itemType=" .. tostring(listingItemId(info)) ..
    " grade=" .. tostring(info.grade or info.itemGrade) ..
    " buyout=" .. tostring(price) .. " via " .. tostring(pf) ..
    " stack=" .. tostring(count) .. " via " .. tostring(cf))
end

local function currentAHFingerprint(count)
  local okFirst, first = auctionRead("GetSearchedItemInfo", 1)
  local okLast, last = auctionRead("GetSearchedItemInfo", count)
  local okPage,page = auctionRead("GetSearchedItemPage")
  if not okFirst or type(first)~="table" then return nil end
  if not okLast or type(last)~="table" then last=first end
  local function articleId(info)
    return tostring(info.articleId or info.auctionId or info.stringId or info.id or "?")
  end
  return tostring(okPage and page or "?") .. ":" .. count .. ":" .. articleId(first) ..
    ":" .. articleId(last) .. ":" .. tostring(first.directPriceStr or "?") .. ":" ..
    tostring(first.itemStack or first.count or "?")
end

function W.CaptureAHPrices(options)
  options=options or {}
  local ok, rawCount=auctionRead("GetSearchedItemCount")
  local count = ok and tonumber(rawCount) or nil
  if not count or count <= 0 or count > 100 then
    if not options.automatic then
      W.Log("AH capture: no readable current page. Open the native AH, " ..
        "search a specific tradeable item (e.g. Stone Brick), then try again")
    end
    return 0
  end
  local fingerprint=currentAHFingerprint(count)
  if options.automatic and not options.allowRepeat and fingerprint and fingerprint==W.lastAHCaptureFingerprint then
    return 0
  end
  -- Collect tracked items by both identity and name, no dependence on
  -- historical price data or manual screenshots.
  local inventory=W.AllItems()
  local indexByName={}
  local indexById={}
  for key,e in pairs(inventory) do
    local n=textName(e.name)
    if n ~= "" and not neverAuctionable(e.name) and W.TradeStatus(e)<e.qty then
      indexByName[n]=indexByName[n] or {}
      indexByName[n][#indexByName[n]+1]=key
      indexById[e.id]=indexById[e.id] or {}
      indexById[e.id][#indexById[e.id]+1]=key
    end
  end
  local proposals={}
  local matched=0
  local ignoredQty, ignoredPrice, ignoredGrade, ignoredIdentity=0,0,0,0
  local firstUnknownStack=nil
  local firstUnknownGrade=nil
  for idx=1,count do
    local okItem, info=auctionRead("GetSearchedItemInfo",idx)
    if okItem and type(info)=="table" then
      local id=listingItemId(info)
      local name=listingItemName(info)
      local candidateKeys = id and indexById[id] or indexByName[name]
      -- If both identifiers are available, they must agree. Avoid confusing
      -- similarly named equipment, grade variants and unrelated categories.
      if candidateKeys then
        if id and name ~= "" then
          local hasName=false
          for _,key in ipairs(candidateKeys) do
            if textName(inventory[key].name)==name then hasName=true end
          end
          if not hasName then candidateKeys=nil end
        end
      end
      if not candidateKeys then
        ignoredIdentity=ignoredIdentity+1
      else
        local price=firstPositive(info, PRICE_FIELDS)
        local lot=firstPositive(info, LOT_FIELDS)
        if not price then
          ignoredPrice=ignoredPrice+1
        elseif not lot or lot < 1 or lot ~= math.floor(lot) then
          ignoredQty=ignoredQty+1
          if not firstUnknownStack then firstUnknownStack=idx end
        else
          local foundGrade=false
          for _,key in ipairs(candidateKeys) do
            local e=inventory[key]
            local grade=sameAuctionGrade(e.grade, info)
            if grade and (not options.onlyKey or options.onlyKey==key) then
              foundGrade=true
              local unit=price/lot
              local p=proposals[key]
              if not p or unit<p.unit then
                proposals[key]={unit=unit, lot=lot, total=price, idx=idx}
              end
            end
          end
          if foundGrade then matched=matched+1
          else
            ignoredGrade=ignoredGrade+1
            if not firstUnknownGrade then firstUnknownGrade=idx end
          end
        end
      end
    end
  end
  local added=0
  for key, data in pairs(proposals) do
    W.prices[key]=data.unit
    W.freshPrices[key]=true
    added=added+1
    local e=inventory[key]
    if not options.quiet then
      W.Log("AH quote: " .. tostring(e.name) .. " x" .. tostring(e.qty) ..
        ": " .. W.FormatGold(data.unit) .. "/unit (listing " .. data.idx ..
        ", " .. math.floor(data.lot) .. " units, " .. W.FormatGold(data.total) ..
        " total). Current AH page only; asking price, not guaranteed sale")
    end
  end
  W.capturedQuotes=0
  for key in pairs(W.prices) do if inventory[key] then W.capturedQuotes=W.capturedQuotes+1 end end
  W.ahCapturedPages=W.ahCapturedPages+1
  if fingerprint then W.lastAHCaptureFingerprint=fingerprint end
  if added>0 then W.SaveQuotes() end
  if not options.quiet and (not options.automatic or added>0) then W.Log("AH capture: page listings=" .. count .. ", grade-matched=" .. matched ..
    ", priced item types=" .. added .. ", missing stack=" .. ignoredQty ..
    ", missing price=" .. ignoredPrice .. ", grade mismatch=" .. ignoredGrade ..
    ", untracked=" .. ignoredIdentity) end
  if firstUnknownStack and not options.automatic then
    W.Log("AH capture: listing " .. firstUnknownStack ..
      " has a buyout but unknown stack quantity. Click AH results to inspect all field names; NO estimated price saved for it")
  end
  if firstUnknownGrade and not options.automatic then
    W.Log("AH capture: listing " .. firstUnknownGrade ..
      " has unrecognized or mismatched grade; price skipped")
  end
  if added==0 and not options.automatic then
    W.Log("AH capture: no verified per-unit quotes saved. " ..
      "Use AH results to inspect the listing field names before changing the price parser")
  end
  W.RebuildPriceQueue(false)
  if W.RefreshUI then W.RefreshUI() end
  return added
end


-- v0.1.13: inspect the actual addon search event. The prior test only
-- waited for the *native* AH listing page to change, which is NOT the
-- documented result path for SearchAuctionArticle. No batch searches.
-- v0.1.16: User tested A/B/C. All emitted the AUCTION_ITEM_SEARCHED event,
-- but none yielded Stone Brick listings. A key unknown remains whether a
-- maximum-level filter of zero means unlimited or *level 0 only*.
-- Vary level range and page before changing grade/category. Each click sends
-- only ONE request. The value of boolean:false is not treated as failure.
local TEST_VARIANTS = {
  {label='D: page0 level0-100 all', page=0, minLevel=0, maxLevel=100, grade=0, category=0},
  {label='E: page1 level0-100 all', page=1, minLevel=0, maxLevel=100, grade=0, category=0},
  {label='F: page1 level0-100 Basic', page=1, minLevel=0, maxLevel=100, grade=1, category=0},
  {label='G: page1 level0-100 category25', page=1, minLevel=0, maxLevel=100, grade=0, category=25},
}
local function nativeAHProbeState()
  local okCount,count=auctionRead('GetSearchedItemCount')
  local okTotal,total=auctionRead('GetSearchedItemTotalCount')
  local okPage,page=auctionRead('GetSearchedItemPage')
  local firstName='none'
  if okCount and tonumber(count) and tonumber(count)>0 then
    local firstOK,first=auctionRead('GetSearchedItemInfo',1)
    if firstOK and type(first)=='table' then
      firstName=tostring(first.name or first.itemName or first.item_name or '?')
    end
  end
  return {count=okCount and tonumber(count) or nil,
    total=okTotal and tonumber(total) or nil,
    page=okPage and tonumber(page) or nil,
    first=firstName}
end
local function nativeStateText(s)
  return 'page=' .. tostring(s.page or '?') .. ', visible=' ..
    tostring(s.count or '?') .. ', total=' .. tostring(s.total or '?') ..
    ', first=' .. tostring(s.first)
end

-- v0.2.1: user-triggered full-market scan. No searches run on login.
-- The working 10.0-client query is page=1, levels 0-100, category=0,
-- exactMatch=false, buyout bounds empty. Basic uses grade 1. For higher-grade
-- items the stored numeric grade is submitted, but a price is ONLY accepted
-- when GetSearchedItemInfo independently confirms the same grade/identity.
-- Never write zero prices for no listings. Never automatically buy or list.
local FULL_GAP=2.75      -- longer than documented 1-second search cooldown
local FULL_TIMEOUT=8.5   -- stop waiting, do NOT retry silently
local FULL_EMPTY_WAIT=3  -- allow delayed server results after a zero-result event
local FULL_PART_SIZE=14
local FULL_MAX_ITEMS=2500

local function fullKey(e)
  return tostring(e.id)..':'..tostring(e.grade)
end
local function eligibleFullItem(e)
  if type(e)~='table' then return false end
  local id,grade,qty=tonumber(e.id),tonumber(e.grade),tonumber(e.qty)
  if not id or id<=0 or not grade or grade<0 or grade>12 or
    grade~=math.floor(grade) or not qty or qty<1 then return false end
  local name=textName(e.name)
  if name=='' or name:match('^item%s+%d+$') or neverAuctionable(name) or
    W.TradeStatus(e)>=qty then return false end
  return true
end

W.fullScanRecords=W.fullScanRecords or {}
W.fullScanLoaded=false
W.fullScanWarning=nil
W.fullScanLastState='READY'

-- Checkpoint records are divided into the same small (14-item) part size as
-- inventory snapshots. One completed search rewrites ONLY its own part.
-- This avoids serializing hundreds of results on every market request.
function W.LoadFullScanCheckpoint()
  if W.fullScanLoaded then return end
  W.fullScanLoaded=true
  local manifest=read('fullscan_meta')
  if not manifest or tonumber(manifest.version)~=1 then return end
  local count=tonumber(manifest.count) or 0
  local parts=tonumber(manifest.parts) or 0
  if count<0 or count>FULL_MAX_ITEMS or parts<0 or parts>200 or
    parts~=math.ceil(count/FULL_PART_SIZE) then
    W.Log('Full AH checkpoint manifest invalid. Existing inventory/quotes untouched')
    return
  end
  local loaded={}
  for p=1,parts do
    local data=read('fullscan_part'..p)
    if not data or type(data.entries)~='table' then
      W.Log('Full AH checkpoint incomplete; ignoring progress (quotes remain intact)')
      return
    end
    for _,entry in ipairs(data.entries) do
      if type(entry)=='table' and tonumber(entry.id) and tonumber(entry.grade) then
        local id,grade=tonumber(entry.id),tonumber(entry.grade)
        local state=entry.state
        if state~='Q' and state~='M' and state~='E' and state~='B' then state='P' end
        loaded[#loaded+1]={id=id,grade=grade,key=tostring(id)..':'..tostring(grade),
          name=tostring(entry.name or ('Item '..id)),qty=tonumber(entry.qty) or 1,
          state=state}
      end
    end
  end
  if #loaded~=count then
    W.Log('Full AH checkpoint item-count mismatch; leaving it unused')
    return
  end
  W.fullScanRecords=loaded
  W.Log('Full AH checkpoint restored: '..#loaded..' candidate records; press Full scan to resume. No searches started')
end

local function saveFullMeta()
  local size=#W.fullScanRecords
  return write('fullscan_meta',{version=1,count=size,parts=math.ceil(size/FULL_PART_SIZE)})
end
local function saveFullPart(i)
  local start=math.floor((i-1)/FULL_PART_SIZE)*FULL_PART_SIZE+1
  local chunk={}
  for k=start,math.min(start+FULL_PART_SIZE-1,#W.fullScanRecords) do
    local e=W.fullScanRecords[k]
    chunk[#chunk+1]={id=e.id,grade=e.grade,name=e.name,qty=e.qty,state=e.state}
  end
  local ok=write('fullscan_part'..math.ceil(i/FULL_PART_SIZE),{entries=chunk})
  if not ok and not W.fullScanWarning then
    W.fullScanWarning=true
    W.Log('WARNING: Full AH checkpoint could not be saved. Previously saved quotes remain intact')
  end
  return ok
end
local function saveFullAll()
  for i=1,#W.fullScanRecords,FULL_PART_SIZE do
    if not saveFullPart(i) then return false end
  end
  if not saveFullMeta() then
    W.Log('WARNING: Full AH checkpoint manifest could not be saved')
    return false
  end
  return true
end

-- Build / merge a reproducible worklist from all currently saved sources.
-- Saved success/fail outcomes are kept across restarts so a resumed scan
-- doesn't repeat requests already sent. A new pass is opt-in after completion.
function W.PrepareFullScan(resetMisses)
  W.LoadFullScanCheckpoint()
  local all=W.AllItems()
  local byKey={}
  local eligible={}
  local idsByName={}
  for key,e in pairs(all) do
    if eligibleFullItem(e) then
      local name=textName(e.name)
      idsByName[name]=idsByName[name] or {}
      idsByName[name][e.id]=true
      eligible[#eligible+1]={key=key,id=e.id,grade=e.grade,qty=e.qty,name=e.name}
    end
  end
  local ambiguous={}
  for name,ids in pairs(idsByName) do
    local count=0 for _ in pairs(ids) do count=count+1 end
    if count>1 then ambiguous[name]=true end
  end
  local filtered={}
  local skipped=0
  for _,e in ipairs(eligible) do
    if not ambiguous[textName(e.name)] then filtered[#filtered+1]=e
    else skipped=skipped+1 end
  end
  table.sort(filtered,function(a,b)
    if a.qty~=b.qty then return a.qty>b.qty end
    if textName(a.name)~=textName(b.name) then return textName(a.name)<textName(b.name) end
    return a.key<b.key
  end)
  local records=W.fullScanRecords
  for i,e in ipairs(records) do byKey[e.key]=i end
  local changed=false
  for _,e in ipairs(filtered) do
    local i=byKey[e.key]
    if i then
      local record=records[i]
      record.name=tostring(e.name);record.qty=e.qty
      if W.prices[e.key] and W.prices[e.key]>0 then record.state='Q' end
      if record.state=='B' then record.state='P' end
      if resetMisses and (record.state=='M' or record.state=='E') then record.state='P' end
    else
      if #records<FULL_MAX_ITEMS then
        records[#records+1]={id=e.id,grade=e.grade,key=e.key,name=tostring(e.name),
          qty=e.qty,state=W.prices[e.key] and 'Q' or 'P'}
        byKey[e.key]=#records; changed=true
      else skipped=skipped+1 end
    end
  end
  -- Re-save a merged snapshot at the explicit start only, NOT per item.
  -- This captures new items and updated quantities after manual scans.
  if #records>0 and not saveFullAll() then
    return nil,#filtered,skipped
  end
  local work={}
  local available={}
  for _,e in ipairs(filtered) do available[e.key]=true end
  W.fullScanAvailable=available
  for i,e in ipairs(records) do
    if available[e.key] and e.state=='P' and not W.prices[e.key] then
      work[#work+1]={index=i,key=e.key,id=e.id,grade=e.grade,name=e.name,qty=e.qty}
    end
  end
  return work,#filtered,skipped
end

local function fullCounts()
  local all=W.AllItems();local eligible=0;local quoted=0;local missed=0;local errors=0
  for _,e in ipairs(W.fullScanRecords or {}) do
    if all[e.key] and eligibleFullItem(all[e.key]) and
      (not W.fullScanAvailable or W.fullScanAvailable[e.key]) then
      eligible=eligible+1
      if W.prices[e.key] and W.prices[e.key]>0 then quoted=quoted+1
      elseif e.state=='M' then missed=missed+1
      elseif e.state=='E' then errors=errors+1 end
    end
  end
  return eligible,quoted,missed,errors
end
function W.FullScanProgress()
  local eligible,quoted,missed,errors=fullCounts()
  local remaining=math.max(0,eligible-quoted-missed-errors)
  local b=W.ahBatch
  local state='READY'
  if b then
    state=b.stopped and 'STOPPED' or b.done and 'DONE' or b.paused and 'PAUSED' or 'RUNNING'
  elseif W.fullScanLastState then state=W.fullScanLastState end
  return {state=state,total=eligible,quoted=quoted,missed=missed,errors=errors,
    remaining=remaining,active=b and not (b.done or b.stopped) or false}
end
local function batchSummary(b)
  local p=W.FullScanProgress()
  return 'checked '..tostring(p.total-p.remaining)..'/'..p.total..
    ', priced '..p.quoted..', no listing '..p.missed..', errors '..p.errors..
    ', remaining '..p.remaining
end

function W.StartAHBatch()
  local b=W.ahBatch
  if b and not b.done and not b.stopped then
    if b.paused then
      b.paused=false
      b.noPriceStreak=0
      W.Log('Full AH scan RESUMED: '..batchSummary(b))
    else W.Log('Full AH scan is already running; use Pause or Stop') end
    if W.RefreshUI then W.RefreshUI() end
    return true
  end
  if W.ahSingleProbe or W.ahManualWatch then
    W.Log('Full AH scan blocked: finish diagnostic search/watch first')
    return false
  end
  if not (X2Auction and type(X2Auction.SearchAuctionArticle)=='function') then
    W.Log('Full AH scan blocked: SearchAuctionArticle unavailable')
    return false
  end
  if (W.ahEventSubscriptions or 0)<1 and W.EnsureAHListener then W.EnsureAHListener() end
  if (W.ahEventSubscriptions or 0)<1 then
    W.Log('Full AH scan blocked: AUCTION_ITEM_SEARCHED listener unavailable')
    return false
  end
  -- A completed or stopped scan may be resumed from the checkpoint. When no
  -- pending work exists, a second user click explicitly retries missing items.
  local work,eligible,skipped=W.PrepareFullScan(false)
  if work==nil then
    W.Log('Full AH scan blocked: failed to save checkpoint. No market requests sent')
    return false
  end
  if #work==0 then
    local progress=W.FullScanProgress()
    if progress.missed+progress.errors>0 then
      W.Log('No pending items. Full scan clicked again: explicitly retrying '..
        (progress.missed+progress.errors)..' previously unpriced/failed items')
      work,eligible,skipped=W.PrepareFullScan(true)
      if work==nil then
        W.Log('Full AH scan blocked: checkpoint save failed. No requests sent')
        return false
      end
    end
  end
  if #work==0 then
    W.Log('Full AH scan: nothing eligible remains. Already priced, bound, '
      ..'unidentifiable or ambiguous items are skipped')
    if W.RefreshUI then W.RefreshUI() end
    return false
  end
  b={items=work,index=1,running=true,paused=false,done=false,stopped=false,
     processed=0,priced=0,missed=0,errors=0,noPriceStreak=0,inflight=nil,
     wait=math.max(FULL_GAP,W.ahSearchCooldown or 0)}
  W.ahBatch=b
  W.fullScanLastState='RUNNING'
  W.Log('Full AH scan STARTED: '..#work..' queued, '..eligible..
    ' eligible unique item/grade records, '..skipped..' ambiguous skipped. '
    ..'Native AH must stay OPEN. Queries use at least 2.75s spacing. '
    ..'Saved quotes stay intact; Pause / Stop anytime')
  W.Log('Basic and higher-grade searches are grade-validated; '
    ..'higher grades are experimental. No match never means zero value')
  if W.RefreshUI then W.RefreshUI() end
  return true
end

function W.PauseAHBatch()
  local b=W.ahBatch
  if not b or b.done or b.stopped then W.Log('Full AH scan: nothing active to pause'); return end
  b.paused=true; W.fullScanLastState='PAUSED'
  W.Log('Full AH scan PAUSED. No further requests; click Resume to continue')
  if W.RefreshUI then W.RefreshUI() end
end

function W.StopAHBatch()
  local b=W.ahBatch
  if not b or b.done or b.stopped then W.Log('Full AH scan: nothing active to stop'); return end
  b.stopped=true;b.running=false;b.inflight=nil
  W.fullScanLastState='STOPPED'
  W.Log('Full AH scan STOPPED. Progress already saved; Full scan can resume later. '..batchSummary(b))
  if W.RefreshUI then W.RefreshUI() end
end

local function batchHasVerifiedListing(item)
  local ok,rawCount=auctionRead('GetSearchedItemCount')
  local count=ok and tonumber(rawCount) or 0
  if count<1 or count>100 then return false,nil,count end
  local fingerprint=currentAHFingerprint(count)
  if not fingerprint then return false,nil,count end
  for i=1,count do
    local good,listing=auctionRead('GetSearchedItemInfo',i)
    if good and type(listing)=='table' then
      local id=listingItemId(listing)
      local name=listingItemName(listing)
      if name==textName(item.name) and (not id or id==item.id) and
         sameAuctionGrade(item.grade,listing) and
         firstPositive(listing,PRICE_FIELDS) and firstPositive(listing,LOT_FIELDS) then
        return true,fingerprint,count
      end
    end
  end
  return false,fingerprint,count
end

local function advanceFull(b,result,reason)
  local item=b.items[b.index]
  if not item then return end
  local record=W.fullScanRecords[item.index]
  if record and record.key==item.key then
    record.state=result
    saveFullPart(item.index)
  end
  b.processed=b.processed+1
  if result=='Q' then b.priced=b.priced+1;b.noPriceStreak=0
  elseif result=='M' then b.missed=b.missed+1;b.noPriceStreak=(b.noPriceStreak or 0)+1
  else b.errors=b.errors+1;b.noPriceStreak=(b.noPriceStreak or 0)+1 end
  if result=='Q' or result=='E' or b.processed%10==0 then
    W.Log('Full AH '..b.processed..'/'..#b.items..': '..item.name..
      ' -> '..(result=='Q' and 'PRICED' or result=='M' and 'NO VERIFIED LISTING' or 'ERROR')..
      (reason and (' ('..reason..')') or ''))
  end
  b.index=b.index+1
  b.inflight=nil
  b.wait=FULL_GAP
  if b.index>#b.items then
    b.done=true;b.running=false;W.fullScanLastState='DONE'
    W.Log('Full AH scan FINISHED: '..batchSummary(b)..
      '. Previously saved prices kept; Full scan again to retry missing items')
  elseif (b.noPriceStreak or 0)>=25 then
    -- Common signs of a closed AH window or unsupported grade/filters.
    -- Do not burn through hundreds of zero-result searches unattended.
    b.paused=true;W.fullScanLastState='PAUSED'
    W.Log('Full AH scan AUTO-PAUSED after 25 consecutive unpriced searches. '..
      'Check the native AH and item/grade filters; click Resume to continue')
  elseif b.processed%10==0 then
    W.Log('Full AH progress: '..batchSummary(b))
  end
  if W.RefreshUI then W.RefreshUI() end
end

function W.CheckAHBatch(dt)
  local b=W.ahBatch
  if not b or b.done or b.stopped or b.paused then return end
  local elapsed=tonumber(dt) or 0
  if b.inflight then
    local flight=b.inflight
    flight.age=flight.age+elapsed
    if flight.event and flight.age>=0.8 then
      flight.sampleClock=(flight.sampleClock or 0)+elapsed
      if flight.sampleClock>=0.5 then
        flight.sampleClock=0
        local item=b.items[b.index]
        local found,fingerprint,count=batchHasVerifiedListing(item)
        -- Require two consistent observations AFTER event delivery.
        -- If searching the same item twice, a matching stable page is fine;
        -- don't require the results fingerprint to differ from before.
        if found and fingerprint and flight.lastFingerprint==fingerprint then
          flight.stable=(flight.stable or 0)+1
        elseif found and fingerprint then
          flight.lastFingerprint=fingerprint; flight.stable=1
        else
          flight.lastFingerprint=nil;flight.stable=0
        end
        if flight.stable>=2 then
          W.CaptureAHPrices({automatic=true,allowRepeat=true,quiet=true,onlyKey=item.key})
          local unit=W.prices[item.key]
          if unit and unit>0 then
            advanceFull(b,'Q',W.FormatGold(unit)..'/unit')
          else
            advanceFull(b,'E','valid listing but price could not be captured')
          end
          return
        end
        if count==0 then
          flight.emptyAge=(flight.emptyAge or 0)+0.5
          if flight.age>=FULL_EMPTY_WAIT and flight.emptyAge>=1.0 then
            advanceFull(b,'M','no visible listing for requested item/grade')
            return
          end
        else
          flight.emptyAge=0
        end
      end
    end
    if flight.age>=FULL_TIMEOUT then
      if flight.event then
        advanceFull(b,'M','no verified matching listing; search result unpriced')
      else
        advanceFull(b,'E','no search-result event; AH may be closed')
        b.paused=true; W.fullScanLastState='PAUSED'
        W.Log('Full AH scan AUTO-PAUSED: no AH response. Check that native AH is open; click Resume')
      end
    end
    return
  end
  b.wait=math.max(0,(b.wait or 0)-elapsed)
  if b.wait>0 or (W.ahSearchCooldown or 0)>0 then return end
  local item=b.items[b.index]
  if not item then b.done=true;b.running=false;return end
  if W.prices[item.key] and W.prices[item.key]>0 then
    advanceFull(b,'Q','already priced by another search')
    return
  end
  local live=W.AllItems()[item.key]
  if W.TradeAuditPending(item.id) then return end
  if live and W.TradeStatus(live)>=live.qty then
    -- Never send an AH query after fresh item metadata establishes binding.
    -- Mark as completed in the checkpoint without claiming a real listing.
    local rec=W.fullScanRecords[item.index]
    if rec then rec.state='B'; saveFullPart(item.index) end
    b.processed=b.processed+1
    b.index=b.index+1;b.wait=FULL_GAP;b.inflight=nil
    W.Log('Full AH SKIPPED untradeable: '..item.name)
    if b.index>#b.items then
      b.done=true;b.running=false;W.fullScanLastState='DONE'
      W.Log('Full AH scan FINISHED: '..batchSummary(b))
    end
    if W.RefreshUI then W.RefreshUI() end
    return
  end
  -- An available native AH window is required based on the live Test F.
  -- API has no verified IsAuctionWindowOpen, so don't attempt to infer it.
  b.inflight={age=0,event=false,lastFingerprint=nil,stable=0,sampleClock=0,emptyAge=0}
  local grade=item.grade<=1 and 1 or item.grade
  local ok,ret=pcall(function()
    return X2Auction:SearchAuctionArticle(1,0,100,grade,0,false,item.name,'','')
  end)
  if not ok then
    advanceFull(b,'E','request error: '..tostring(ret))
    return
  end
  W.ahSearchCooldown=FULL_GAP
  if b.index==1 or b.index%10==0 then
    W.Log('Full AH SEARCH '..b.index..'/'..#b.items..': '..item.name..
      ' (grade '..grade..', page 1)')
  end
  if W.RefreshUI then W.RefreshUI() end
end

function W.TestSingleAHSearch()
  if W.ahBatch and W.ahBatch.running then
    W.Log('Test search unavailable while AH batch is active')
    return false
  end
  if W.ahSingleProbe then
    W.Log('Test search: prior request still being observed; no request sent')
    return false
  end
  if (W.ahSearchCooldown or 0)>0 then
    W.Log('Test search: cooldown ' .. math.ceil(W.ahSearchCooldown) .. ' seconds')
    return false
  end
  if not (X2Auction and type(X2Auction.SearchAuctionArticle)=='function') then
    W.Log('Test search: SearchAuctionArticle unavailable; no request sent')
    return false
  end
  if (W.ahEventSubscriptions or 0)<1 and W.EnsureAHListener then
    W.EnsureAHListener()
  end
  if (W.ahEventSubscriptions or 0)<1 then
    W.Log('Test search STOPPED: AUCTION_ITEM_SEARCHED listener not registered')
    return false
  end
  local i=W.ahProbeVariant or 1
  local cfg=TEST_VARIANTS[i]
  W.ahProbeVariant=(i % #TEST_VARIANTS)+1
  local before=nativeAHProbeState()
  -- Keep the new request isolated from any previously loaded AH results.
  W.ahSearchCooldown=3.0
  W.ahSingleProbe={name='Stone Brick', page=cfg.page, variant=cfg.label,
    time=0, eventCount=0, reportedEvent=false, before=before}
  local ok,a,b,c=pcall(function()
    return X2Auction:SearchAuctionArticle(cfg.page,cfg.minLevel,cfg.maxLevel,
      cfg.grade,cfg.category,false,'Stone Brick','','')
  end)
  if not ok then
    W.ahSingleProbe=nil
    W.Log('Test search ERROR ['..cfg.label..']: '..tostring(a))
    return false
  end
  W.Log('Test search SENT ['..cfg.label..'] for Stone Brick, one request. ' ..
    'Before: '..nativeStateText(before)..'. Direct types='..type(a)..'/'..type(b)..'/'..type(c))
  return true
end
function W.CheckSingleAHSearch(dt)
  W.ahSearchCooldown=math.max(0,(W.ahSearchCooldown or 0)-(tonumber(dt) or 0))
  local probe=W.ahSingleProbe
  if not probe then return end
  probe.time=probe.time+(tonumber(dt) or 0)
  if probe.time<8 then return end
  local after=nativeAHProbeState()
  local before=probe.before or {}
  local updated=after.count~=before.count or after.total~=before.total or
    after.page~=before.page or after.first~=before.first
  local found=after.count and after.count>0 and after.first and
    string.lower(after.first)=='stone brick'
  W.Log('Test search RESULT ['..tostring(probe.variant)..']: events='..tostring(probe.eventCount or 0)..
    ', Stone Brick found='..(found and 'YES' or 'no')..
    ', native changed='..(updated and 'yes' or 'no')..
    '. After: '..nativeStateText(after)..
    '. No automatic retry. Search result boolean is NOT a success indicator')
  W.ahSingleProbe=nil
end

-- Observe changes to the native AH search results without initiating a search.
-- Some clients do not dispatch AUCTION_ITEM_SEARCHED to addon-owned widgets;
-- GetSearchedItemInfo still works, so this fallback polls only the first and
-- last listing every 0.5s. It waits for 3 identical observations (~1s) before
-- capture, to avoid half-loaded pages and stale data during a new search.
function W.PollAHResults(dt)
  if W.ahBatch and W.ahBatch.running then return end
  W.ahPollClock = (W.ahPollClock or 0) + (tonumber(dt) or 0)
  if W.ahPollClock < 0.50 then return end
  W.ahPollClock = 0
  local ok, rawCount = auctionRead("GetSearchedItemCount")
  local count = ok and tonumber(rawCount) or nil
  local fingerprint
  if count and count > 0 and count <= 100 then
    fingerprint = currentAHFingerprint(count)
  end
  -- Establish the initial result state as a baseline. Without this check a
  -- previously loaded search might be mislabeled as a fresh market quote.
  if not W.ahPollInitialized then
    W.ahPollInitialized = true
    W.ahObservedFingerprint = fingerprint
    return
  end
  if fingerprint ~= W.ahObservedFingerprint then
    W.ahObservedFingerprint = fingerprint
    W.ahCandidateFingerprint = fingerprint
    W.ahCandidateSamples = fingerprint and 1 or 0
    return
  end
  if not fingerprint or W.ahCandidateFingerprint ~= fingerprint then return end
  W.ahCandidateSamples = (W.ahCandidateSamples or 0) + 1
  if W.ahCandidateSamples < 3 then return end
  W.ahCandidateFingerprint = nil
  W.ahCandidateSamples = 0
  if fingerprint == W.lastAHCaptureFingerprint then return end
  local added = W.CaptureAHPrices({automatic=true})
  if added > 0 then
    W.ahAutoCaptureCount = (W.ahAutoCaptureCount or 0) + 1
    W.Log("Auto AH: captured " .. tostring(added) ..
      " tracked item type(s) from the new search results; saved quotes")
  end
end

-- Explicitly compare item-info flags for a known Untradeable tooltip and
-- a known tradeable reference. Does not rely on tooltip OCR or vendor price.
function W.DebugTradeability()
  local samples={}
  local count=0
  local cap=tonumber(W.safeCall(X2Bag,"Capacity")) or 150
  cap=math.min(150, math.max(1, cap))
  for slot=0,cap do
    local info=getInfo(X2Bag,"bag",slot)
    local id=identifier(info)
    if id then
      local n=normalizedItemName(info.name or info.itemName)
      if n:find("dragon wings",1,true) or n=="stone brick" or
         n:find("glider",1,true) then
        samples[#samples+1]={label=(info.name or info.itemName or tostring(id)),id=id,slot=slot,info=info}
      end
    end
  end
  local candidates={"legendary dragon wings","stone brick"}
  local seen={}
  for _,sample in ipairs(samples) do
    if count>=6 then break end
    count=count+1;seen[normalizedItemName(sample.label)]=true
    local v=sample.info
    W.Log('TRADE debug BAG slot '..sample.slot..' '..sample.label..' id='..sample.id..
      ' soul_bind='..tostring(v.soul_bind)..' soul_bound='..tostring(v.soul_bound)..
      ' soul_bind_type='..tostring(v.soul_bind_type)..
      ' sellable='..tostring(v.sellable)..' canTrade='..tostring(v.canTrade)..
      ' untradeable='..tostring(v.untradeable)..
      ' evidence='..tostring(bindingEvidence(v,true) or 'not explicit'))
    local template=W.safeCall(X2Item,'GetItemInfoByType',sample.id)
    if type(template)=='table' then
      W.Log('TRADE debug TYPE '..sample.id..' soul_bind='..tostring(template.soul_bind)..
        ' soul_bound='..tostring(template.soul_bound)..
        ' soul_bind_type='..tostring(template.soul_bind_type)..
        ' sellable='..tostring(template.sellable)..
        ' evidence='..tostring(bindingEvidence(template,false) or 'not explicit'))
    else W.Log('TRADE debug TYPE '..sample.id..': GetItemInfoByType returned no table') end
  end
  if count==0 then W.Log('TRADE debug: no Dragon Wings, glider, or Stone Brick in accessible bag slots; scan or move a sample into bag to compare') end
  local blocked,units,mixed,quoted=W.TradeSummary()
  W.Log('TRADE summary: '..blocked..' fully excluded types, '..units..
    ' excluded units, '..mixed..' partly excluded types, '..quoted..
    ' affected cached quotes (quotes retained but excluded from AH total)')
  W.Log('TRADE calibration: soul_bound=1 bound now; soul_bound=0 not bound; ' ..
    'soulbound_equip alone is NOT proof of a bound instance')
end

-- Print the raw item-info shape before guessing fields; a bag can be fully
-- occupied yet return a different schema than a coffer. Both documented bag
-- signatures are inspected (slot) and (bagId, slot) but neither moves items.
function W.Debug(source)
  local api = getApi(source)
  if not api then W.Log("Debug: missing API for " .. tostring(source)) return end
  local capacity = safeCall(api, "Capacity")
  local count = safeCall(api, "CountItems")
  W.Log("Debug " .. W.SourceLabel(source) ..
    ": capacity=" .. tostring(capacity) .. ", occupied=" .. tostring(count))
  local maxslot = math.min(math.max(tonumber(capacity) or 20, 20), 150)
  local found = false
  for slot = 0, maxslot do
    local info = getInfo(api, source, slot)
    if type(info)=="table" and next(info) ~= nil then
      W.Log("Debug " .. source .. " slot " .. slot .. " (one argument)=" .. describe(info))
      W.Log("Debug " .. source .. " ItemStack(" .. slot .. ")=" .. describe(safeCall(api,"ItemStack",slot)))
      found = true
      break
    end
  end
  if not found then W.Log("Debug " .. source .. ": no nonempty one-argument item tables") end
  if source == "bag" then
    local twoFound=false
    for slot=0, maxslot do
      local info=safeCall(api,"GetBagItemInfo",0,slot)
      if type(info)=="table" and next(info) ~= nil then
        W.Log("Debug bag two-argument (bagId=0, slot=" .. slot .. ")=" .. describe(info))
        W.Log("Debug bag decoded: id=" .. tostring(identifier(info)) ..
          " grade=" .. tostring(itemGrade(info)) ..
          " qty=" .. tostring(safeCall(api,"ItemStack",slot)) ..
          " name=" .. tostring(info.name or info.itemName or info.item_name or info.displayName) ..
          " raw itemType=" .. tostring(info.itemType) ..
          " raw item_id=" .. tostring(info.item_id) ..
          " raw type=" .. tostring(info.type))
        twoFound=true
        break
      end
    end
    if not twoFound then W.Log("Debug bag: no nonempty (0,slot) item tables") end
  end
end
