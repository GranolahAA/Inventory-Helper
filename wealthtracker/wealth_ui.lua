-- Wealth Tracker v0.3.14: unified per-tab action toolbars.
-- Keeps v0.3.12 native icon and grade-frame logic unchanged.
-- Public-release UI: load proven row-owned native item artwork automatically,
-- progressively when Atlas is first opened, never in one constructor burst.
-- Known-working AHExport idiom: CreateIconDrawable("artwork") followed by AddTexture(path).
-- Standalone UI, drawn with native ArcheRage widgets and client item textures.
-- No references to, or dependencies on, AHExport.
WEALTH = WEALTH or {}
local W=WEALTH
local UI={visible=false,tab="Inventory",page=1,pageSize=10,search="",selectedKey=nil,
  location="all",trade="all",sort="name",created=0,failed=0,
  icons={},meta={},rows={},rowKeys={},filters={},storageSelected=nil,buttonBackings={},
  deletePending=nil}
W.ui=UI
local G={
  bg={.041,.062,.088,.99}, panel={.064,.090,.124,.99}, panel2={.081,.115,.155,.99},
  head={.043,.071,.103,1}, gold={.81,.63,.33,1}, goldDim={.46,.36,.23,.94},
  white={.91,.94,.96,1}, muted={.56,.65,.73,1}, green={.33,.85,.55,1},
  red={.93,.42,.45,1}, blue={.40,.71,.98,1}, line={.17,.24,.31,1},
  rowA={.069,.100,.138,.96}, rowB={.061,.088,.122,.96}, active={.14,.19,.23,.96},
  flat={.12,.17,.22,1}, flatDark={.085,.123,.164,1}
}
-- Client-frame colours, used ONLY when no verified DDS asset was supplied.
-- These are approximations; a client-supplied native frame always takes priority.
local gradeColor={
  [0]={.66,.70,.75,1}, [1]={.80,.83,.86,1}, -- Basic / Crude
  [2]={.23,.79,.39,1},  -- Grand: green
  [3]={.24,.56,.94,1},  -- Rare: blue
  [4]={.74,.38,.88,1},  -- Arcane: pink-purple
  [5]={.96,.79,.29,1},  -- Heroic: yellow
  [6]={.97,.66,.40,1},  -- Unique: peach
  [7]={.91,.32,.69,1},  -- Celestial: magenta
  [8]={.85,.54,.28,1},  -- Divine: copper
  [9]={.78,.84,.91,1},  -- Epic: silver
  [10]={.95,.73,.22,1}, -- Legendary: gold
  [11]={.70,.18,.22,1}, -- Mythic: dark red
  [12]={.59,.35,.88,1}, -- Eternal: purple
}
local WIDTH,HEIGHT=1388,696
local function safe(fn) local ok,v=pcall(fn);if ok then return v end return nil end
local function log(msg) W.Log("Atlas UI: "..tostring(msg)) end
local function cut(s,n) s=tostring(s or "");if #s>n then return s:sub(1,n-2)..".." end return s end
local function fmt(n) n=tonumber(n) or 0; local s=tostring(math.floor(n));local q=s:reverse():gsub("(%d%d%d)","%1,"):reverse();if q:sub(1,1)=="," then q=q:sub(2) end return q end
local function gold(n) if not n then return "--" end;return W.FormatGold(n) end
local function newRoot(name)
  if not (UIParent and type(UIParent.CreateWidget)=="function") then log("UIParent missing") return nil end
  return safe(function() return UIParent:CreateWidget("window",name,"UIParent") end)
end
local function child(parent,kind,id)
  if not parent then return nil end
  local result=safe(function() return parent:CreateChildWidget(kind,id,0,kind=="button") end)
  if not result and parent.CreateChildWidgetByType and OBJECT_TYPE then
    local k=({label="LABEL",button="BUTTON",editbox="EDITBOX"})[kind]
    if k and OBJECT_TYPE[k] then
      result=safe(function() return parent:CreateChildWidgetByType(OBJECT_TYPE[k],id,0,kind=="button") end)
    end
  end
  if result then UI.created=UI.created+1 else UI.failed=UI.failed+1 end
  return result
end
local function place(w,x,y,wd,ht,par)
  if not w then return end
  safe(function() w:SetExtent(wd,ht);w:AddAnchor("TOPLEFT",par,x,y);w:Show(true) end)
end
local function set(w,t)
  if w and w.SetText then safe(function() w:SetText(tostring(t or "")) end) end
end
local function setColor(draw,col)
  if draw and draw.SetColor and col then safe(function() draw:SetColor(col[1],col[2],col[3],col[4]) end) end
end
local function rect(parent,x,y,wd,ht,c)
  if not parent or not parent.CreateColorDrawable then return end
  local d=safe(function() return parent:CreateColorDrawable(c[1],c[2],c[3],c[4],"background") end)
  if d then safe(function() d:AddAnchor("TOPLEFT",parent,x,y);d:SetExtent(wd,ht);d:Show(true) end) end
  return d
end
local function label(par,id,x,y,w,h,t,sz,c,align)
  local v=child(par,"label",id);place(v,x,y,w,h,par)
  if v and v.style then safe(function()
    v.style:SetFontSize(sz or 12)
    if align=="right" and type(ALIGN_RIGHT)=="number" then v.style:SetAlign(ALIGN_RIGHT)
    elseif align=="center" and type(ALIGN_CENTER)=="number" then v.style:SetAlign(ALIGN_CENTER)
    elseif type(ALIGN_LEFT)=="number" then v.style:SetAlign(ALIGN_LEFT) end
    if c and v.style.SetColor then v.style:SetColor(c[1],c[2],c[3],c[4])
    else v.style:SetColorByKey("white") end
  end) end
  set(v,t);return v
end
local function button(par,id,x,y,w,h,t,fn,subtle)
  -- Existing native CreateColorDrawable and transparent button colors only.
  -- Draw on the known-good window parent BEFORE the button (no child-on-button drawable).
  local bg=rect(par,x,y,w,h,subtle and G.flatDark or G.flat)
  local b=child(par,"button",id);place(b,x,y,w,h,par)
  -- The button and its separately drawn background must hide as a pair.
  -- Otherwise switching tabs leaves empty button rectangles in the toolbar.
  if b and bg then UI.buttonBackings[b]=bg end
  if b then
    safe(function()
      b:SetNormalColor(0,0,0,0)
      b:SetPushedColor(.18,.22,.25,.8)
      b:SetHighlightColor(.18,.22,.25,.7)
      b:SetNormalTextColor(1,1,1,1)
    end)
    set(b,t)
    safe(function() function b:OnClick() if fn then fn() end end;b:SetHandler("OnClick",b.OnClick) end)
  end
  return b
end
local function edit(par,id,x,y,w,h)
  -- Match the working AHExport X2 editbox rather than the generic unstyled
  -- editbox that can draw its text across neighbouring search controls.
  -- Use a protected fallback on clients without UOT_X2_EDITBOX.
  local e=nil
  local nativeType=UOT_X2_EDITBOX or (OBJECT_TYPE and OBJECT_TYPE.X2_EDITBOX)
  if nativeType and par and par.CreateChildWidgetByType then
    e=safe(function() return par:CreateChildWidgetByType(nativeType,id,0,true) end)
    if e then UI.created=UI.created+1 end
  end
  if not e then e=child(par,"editbox",id) end
  place(e,x,y,w,h,par)
  if e then
    safe(function() e:SetWidth(w);e:SetHeight(h) end)
    safe(function() e:SetInset(7,5,7,5) end)
    safe(function() e:SetMaxTextLength(120) end)
    safe(function() e:EnableFocus(true) end)
    safe(function() e:UseSelectAllWhenFocused(false) end)
    safe(function() e:SetReClickable(true) end)
    safe(function() e:ClearTextOnEnter(false) end)
    safe(function() e.style:SetAlign(ALIGN_LEFT);e.style:SetFontSize(14)
      e.style:SetColorByKey("title") end)
    -- Draw the background on the editbox itself, never on top of its text.
    rect(e,0,0,w,h,G.flatDark)
  end
  return e
end
local function showMany(arr,on)
  for _,v in ipairs(arr or {}) do
    if v then
      safe(function() v:Show(on) end)
      local backing=UI.buttonBackings[v]
      if backing then safe(function() backing:Show(on) end) end
    end
  end
end
-- The documented ImageDrawable supports SetCoords in addition to SetTexture.
-- This uses the exact image constructor already exercised safely by v0.3.1/3.3/3.4;
-- no CreateIconDrawable and no new native object types.
local function setImageFile(d,path)
  if not d or type(path)~="string" or path=="" then return false end
  local ok=pcall(function() d:SetTexture(path) end)
  if not ok then return false end
  -- Source rectangles are required by some client builds even for standalone DDS icons.
  -- In client versions where GetTextureSize fails or is not implemented, 32x32
  -- is the standard source region used by the in-game item icons.
  if d.SetCoords then
    local tw,th=32,32
    if d.GetTextureSize then
      local got,w,h=pcall(function() return d:GetTextureSize() end)
      if got and type(w)=="number" and type(h)=="number" and
        w>=16 and h>=16 and w<=256 and h<=256 then tw=w;th=h end
    end
    pcall(function() d:SetCoords(0,0,tw,th) end)
  end
  if d.SetColor then pcall(function() d:SetColor(1,1,1,1) end) end
  return true
end
local function drawImage(par,x,y,wd,ht,path)
  if not (par and par.CreateImageDrawable and type(path)=="string" and path~="") then return nil end
  local d=safe(function() return par:CreateImageDrawable(path,"artwork") end)
  if not d then return nil end
  setImageFile(d,path)
  safe(function() d:AddAnchor("TOPLEFT",par,x,y);d:SetExtent(wd,ht);d:Show(true) end)
  return d
end
local function gradeTint(g) return gradeColor[tonumber(g) or 0] or G.muted end
local function iconPath(item)
  if not item or not item.id then return nil end
  local id=tonumber(item.id)
  if not id then return nil end
  if UI.meta[id] then return UI.meta[id]~="" and UI.meta[id] or nil end
  local info=safe(function() return X2Item:GetItemInfoByType(id) end)
  local path=type(info)=="table" and (info.icon or info.iconPath or info.icon_path or info.iconFileName or info.iconName) or nil
  -- The client supplies paths such as Game/ui/icon/icon_item_3051.dds.
  if type(path)~="string" or path=="" then path="" end
  UI.meta[id]=path
  return path~="" and path or nil
end
local function itemIcon(par,i,x,y)
  local entry=UI.rows[i]
  rect(par,x,y,27,27,G.line)
  local border=rect(par,x+1,y+1,25,25,G.muted)
  local img=drawImage(par,x+3,y+3,21,21,"Game/ui/icon/icon_item_3051.dds")
  local fallback=label(par,"AT31iconFallback"..i,x+5,y+3,20,19,"?",13,G.muted,"center")
  UI.icons[i]={border=border,image=img,fallback=fallback,path=""}
end
local function refreshIcon(i,item)
  local obj=UI.icons[i];if not obj then return end
  setColor(obj.border,item and gradeTint(item.grade) or G.line)
  local path=item and iconPath(item) or nil
  if obj.image and path then
    if path~=obj.path then
      if setImageFile(obj.image,path) then obj.path=path end
    end
    safe(function() obj.image:Show(true) end)
    safe(function() obj.fallback:Show(false) end)
  else
    if obj.image then safe(function() obj.image:Show(false) end) end
    if obj.fallback then safe(function() obj.fallback:Show(item~=nil) end) end
  end
end
-- v0.3.8: Native item icons adapted from the ACTUAL uploaded AHExport 5.4.7 source.
-- AHExport dashboard creates its icon drawables on the TOP-LEVEL window:
--   dashboardWindow:CreateIconDrawable("artwork"), SetExtent, AddAnchor,
--   ClearAllTextures, AddTexture(path), SetVisible.
-- In 0.3.2 Wealth passed a DDS filename as the constructor's FIRST argument;
-- that is not the AHExport constructor signature and caused a client crash.
-- v0.3.8 proved that detail artwork works. Row artwork was hidden because
-- drawables belonged to the top-level window while the clickable row widgets
-- and their full-row backgrounds were composited on top of them.
-- v0.3.9 attaches each row's native drawables to its OWN row widget,
-- AFTER its background/labels exist, so artwork is in the same widget layer.
-- Native constructors are initialized progressively on first window display,
-- never in one update burst. No click-to-enable test stages are required.
UI.nativeStage=0 -- 0=pending, 1=partially initialized, 2=ready, -1=disabled
UI.nativePairs={}
UI.gradeMeta={}
-- A GetItemInfoByType() gradeIcon can be the item's original TEMPLATE grade,
-- not the upgraded grade in a storage snapshot. A mismatch MUST NOT show that
-- (wrong) base border. Use native paths learned from instance info or other
-- matching-grade templates; otherwise use the tinted, texture-free fallback.
UI.nativeStage=UI.nativeStage or 0
local function getGradeIconPath(item)
  if not item or not tonumber(item.id) then return nil end
  local id=tonumber(item.id)
  local actual=tonumber(item.grade)
  if not actual or actual<1 then actual=1 end
  -- Prefer learned, client-supplied grade assets even if a prior lookup failed.
  if W.gradeFrames and W.gradeFrames[actual] then return W.gradeFrames[actual] end
  local cacheKey=tostring(id)..":"..tostring(actual)
  local cached=UI.gradeMeta[cacheKey]
  if cached and cached~=false then return cached end
  local info=safe(function() return X2Item:GetItemInfoByType(id) end)
  local result=nil
  if type(info)=="table" then
    local path=info.gradeIcon or info.grade_icon
    -- Only trust the grade encoded in the actual returned asset path.
    local pathGrade=type(path)=="string" and
      tonumber(path:lower():match("item_grade_(%d+)[%a_]*%.dds$")) or nil
    if pathGrade==actual then
      result=path
      if W.LearnGradeFrame then W.LearnGradeFrame(actual,path) end
    elseif pathGrade and W.LearnGradeFrame then
      -- Learn the template grade for OTHER rows, never display it on this one.
      W.LearnGradeFrame(pathGrade,path)
    end
  end
  -- Don't negative-cache misses: a fresh bag/coffer scan may teach us this
  -- grade frame later without requiring a reload or reselecting the row.
  if result then UI.gradeMeta[cacheKey]=result end
  return result or (W.gradeFrames and W.gradeFrames[actual]) or nil
end
-- Non-textured, colored rarity outline. Uses proven ColorDrawable rather
-- than a guessed texture when the client cannot supply an exact grade frame.
local function makeGradeOutline(parent,x,y,size)
  if not (parent and parent.CreateColorDrawable) then return {} end
  local lines={
    {x,y,size,2},{x,y+size-2,size,2},
    {x,y+2,2,size-4},{x+size-2,y+2,2,size-4}}
  local result={}
  for _,a in ipairs(lines) do
    local d=safe(function() return parent:CreateColorDrawable(.5,.5,.5,1,"artwork") end)
    if d then
      local ok=pcall(function()
        d:SetExtent(a[3],a[4]);d:AddAnchor("TOPLEFT",parent,a[1],a[2]);d:Show(false)
      end)
      if ok then result[#result+1]=d end
    end
  end
  return result
end
local function setGradeOutline(outline,item,show)
  local tint=gradeTint(item and item.grade or 1)
  for _,d in ipairs(outline or {}) do
    if d then
      setColor(d,tint)
      safe(function() d:Show(show and true or false) end)
    end
  end
end
local function makeNativePair(parent,x,y,size,name)
  if not (parent and parent.CreateIconDrawable) then return nil end
  local ok,ico=pcall(function() return parent:CreateIconDrawable("artwork") end)
  if not ok or not ico then log("Native icon constructor failed for "..tostring(name));return nil end
  local ok2=pcall(function()
    ico:SetExtent(size,size)
    ico:AddAnchor("TOPLEFT",parent,x,y)
    ico:SetVisible(false)
  end)
  if not ok2 then log("Native icon positioning failed for "..tostring(name));return nil end
  local frame
  -- AHExport grade borders are independently created IconDrawable objects
  -- anchored to the item icon's center.
  local frameOK,gd=pcall(function() return parent:CreateIconDrawable("artwork") end)
  if frameOK and gd then
    local ok3=pcall(function()
      gd:SetExtent(size,size)
      gd:AddAnchor("CENTER",ico,0,0)
      gd:SetVisible(false)
    end)
    if ok3 then frame=gd end
  end
  local outline=makeGradeOutline(parent,x,y,size)
  return {icon=ico,frame=frame,outline=outline,path=nil,gradePath=nil}
end
local function updateNativePair(pair,item)
  if not pair then return false end
  local path=item and iconPath(item) or nil
  if not path then
    safe(function() pair.icon:SetVisible(false) end)
    if pair.frame then safe(function() pair.frame:SetVisible(false) end) end
    setGradeOutline(pair.outline,nil,false)
    return false
  end
  local ok=pcall(function()
    if pair.path~=path then
      pair.icon:ClearAllTextures()
      pair.icon:AddTexture(path)
      pair.path=path
    end
    pair.icon:SetVisible(true)
  end)
  if not ok then
    log("Native AddTexture failed for "..cut(path,90))
    safe(function() pair.icon:SetVisible(false) end)
    setGradeOutline(pair.outline,nil,false)
    return false
  end
  local shownFrame=false
  if pair.frame then
    local gradePath=getGradeIconPath(item)
    if gradePath then
      pcall(function()
        if pair.gradePath~=gradePath then
          pair.frame:ClearAllTextures()
          pair.frame:AddTexture(gradePath)
          pair.gradePath=gradePath
        end
        pair.frame:SetVisible(true)
        shownFrame=true
      end)
      if not shownFrame then safe(function() pair.frame:SetVisible(false) end) end
    else safe(function() pair.frame:SetVisible(false) end) end
  end
  setGradeOutline(pair.outline,item,not shownFrame)
  return true
end
local function renderNativeRows()
  if UI.nativeStage<1 or not UI.window then return end
  for i=1,UI.pageSize do
    local pair=UI.nativePairs[i]
    if pair then
      local e=UI.currentRows and UI.currentRows[i] or nil
      local valid=(UI.tab~="Storage" and e~=nil)
      local did=updateNativePair(pair,valid and e or nil)
      local v=UI.icons[i]
      if v and v.border then safe(function() v.border:Show(not did) end) end
      if v and v.image then safe(function() v.image:Show(false) end) end
      if v and v.fallback then safe(function() v.fallback:Show(not did and valid) end) end
    end
  end
end
local function renderNativeDetail(item)
  if UI.nativeStage<1 or not UI.nativeDetail then return false end
  local did=updateNativePair(UI.nativeDetail,item)
  if UI.detailIcon then safe(function() UI.detailIcon:Show(false) end) end
  if UI.detailIconFallback then safe(function() UI.detailIconFallback:Show(not did and item~=nil) end) end
  return did
end
local function sourceMatches(e)
  if UI.location=="all" then return true end
  for _,loc in ipairs(e.locations or {}) do
    local source=tostring(loc.source or "")
    if UI.location=="bag" and source=="bag" then return true end
    if UI.location=="bank" and source=="bank" then return true end
    if UI.location=="housing" and source:match("^chest") then return true end
    if UI.location=="pocket" and source:match("^pocket") then return true end
  end
  return false
end
local function rowTrade(e)
  if not e or not e.qty then return "Unknown" end
  local eligible=tonumber(e.eligibleQty) or 0
  if eligible<=0 then return "No" end
  if eligible<e.qty then return "Mixed" end
  return "Yes"
end
local function stackCount(e)
  local count=0
  for _,loc in ipairs(e.locations or {}) do
    if loc.hasSlotDetail and #(loc.stacks or {})>0 then count=count+#loc.stacks
    else count=count+1 end
  end
  return count
end
local function locNames(e)
  local names={}
  for _,loc in ipairs(e.locations or {}) do names[#names+1]=cut(loc.label,20) end
  return table.concat(names,", ")
end
local function buildItems()
  local all={}
  local filter=UI.search:lower()
  local list=W.InventoryRows(filter,UI.tab=="Duplicates")
  for _,e in ipairs(list) do
    e.stackCount=stackCount(e)
    e.value=e.price and e.price*math.max(0,e.eligibleQty or 0) or nil
    if sourceMatches(e) then
      local trade=rowTrade(e)
      if UI.trade=="all" or (UI.trade=="yes" and (trade=="Yes" or trade=="Mixed")) or
        (UI.trade=="no" and (trade=="No" or trade=="Mixed")) then
        if UI.tab~="AH Values" or e.price then all[#all+1]=e end
      end
    end
  end
  table.sort(all,function(a,b)
    if UI.sort=="qty" and a.qty~=b.qty then return a.qty>b.qty end
    if UI.sort=="value" and (a.value or -1)~=(b.value or -1) then return (a.value or -1)>(b.value or -1) end
    if UI.sort=="stacks" and a.stackCount~=b.stackCount then return a.stackCount>b.stackCount end
    local na=(a.name or ""):lower();local nb=(b.name or ""):lower()
    if na==nb then return (a.grade or 0)>(b.grade or 0) end
    return na<nb
  end)
  return all
end
local function buildStorage()
  local rows={}
  for _,r in ipairs(W.StorageRecords()) do
    if W.IsActiveSource(r.source) then
      local snap=W.snapshots[r.source]
      local qty,types,stacks=0,0,0
      for _,e in pairs(snap and snap.items or {}) do qty=qty+(e.qty or 0);types=types+1 end
      stacks=snap and snap.slotStacks and #snap.slotStacks or 0
      rows[#rows+1]={key=r.source,name=r.label,qty=qty,types=types,stackCount=stacks,
        visited=r.visited,capacity=snap and snap.capacity or 0,kind=r.kind,source=r.source}
    end
  end
  return rows
end
local function filterName()
  return ({all="All locations",bag="Bag",bank="Bank",housing="Furniture",pocket="Pocket"})[UI.location]
end
local function doSearch()
  if UI.searchEdit then
    local v=safe(function() return UI.searchEdit:GetText() end)
    if v~=nil then UI.search=tostring(v) end
  end
  UI.page=1;W.RefreshUI()
end
local function chooseTab(t)
  UI.deletePending=nil
  UI.tab=t;UI.page=1;UI.selectedKey=nil;W.RefreshUI()
end
local function chooseItem(key)
  UI.selectedKey=key;W.RefreshUI()
end
local function chooseLocation(which)
  UI.location=which;UI.page=1;W.RefreshUI()
end
-- Diagnoses an item icon without allocating a new image/icon drawable.
-- The 0.3.2 CreateIconDrawable constructor hard-crashed the actual client.
local function debugSelectedIcon()
  local key=UI.selectedKey
  if not key then
    for i=1,UI.pageSize do if UI.rowKeys[i] then key=UI.rowKeys[i]; break end end
  end
  if not key then log("Icon info: select an inventory row first") return end
  local sample=nil
  for _,r in ipairs(W.InventoryRows("",false)) do
    if r.key==key then sample=r;break end
  end
  if not sample then log("Icon info: selected row is not an item; switch to Inventory") return end
  local id=tonumber(sample.id)
  if not id then log("Icon info: item has no numeric type ID") return end
  local ok,info=pcall(function() return X2Item:GetItemInfoByType(id) end)
  log("Icon info: "..cut(sample.name,38).." id="..id.." grade="..tostring(sample.grade).." info="..(ok and type(info) or "API ERROR"))
  if not ok or type(info)~="table" then return end
  local names={"icon","iconPath","icon_path","iconFileName","iconName","icon_file_name","icon_id","iconId","iconInfo","name","grade"}
  local shown={};local count=0
  for _,field in ipairs(names) do
    if info[field]~=nil then
      log("Icon field "..field.." ("..type(info[field])..") = "..cut(tostring(info[field]),145))
      shown[field]=true; count=count+1
    end
  end
  local other={}
  for field,value in pairs(info) do
    if type(field)=="string" and not shown[field] and (field:lower():find("icon",1,true) or field:lower():find("texture",1,true) or field:lower():find("image",1,true)) then
      other[#other+1]=field.."="..cut(tostring(value),72)
    end
  end
  table.sort(other)
  for i=1,math.min(#other,5) do log("Other image field "..other[i]) end
  if count==0 and #other==0 then log("Icon info: NO recognized icon fields in this returned table") end
  log("Atlas native icon="..tostring(iconPath(sample)).."; template grade frame="..
    tostring(info.gradeIcon or info.grade_icon).."; selected grade="..tostring(sample.grade)..
    "; native grade frame="..tostring(getGradeIconPath(sample)).." (nil = color outline)")
  local img=UI.detailIcon
  if img then
    local got,w,h=pcall(function() return img:GetTextureSize() end)
    log("Detail image: drawable="..tostring(type(img)).." textureSize="..(got and (tostring(w).."x"..tostring(h)) or "unavailable").." coords=0,0,32x32 fallback")
  else log("Detail image: renderer returned nil drawable") end
end
-- Opt-in visual diagnostic. All probes use only CreateImageDrawable (known not to crash
-- the live client). We never call CreateIconDrawable; that constructor hard-crashed 0.3.2.
-- The comparison makes no claims about GetTextureSize: that optional API may return nil
-- even when an image draws correctly. Only visible pixels are considered a success.
local function showIconLab()
  debugSelectedIcon()
  if UI.labWindow then
    safe(function() UI.labWindow:Show(true) end)
    log("Icon lab already open. Close it before trying another selected item.")
    return
  end
  local path="Game/ui/icon/icon_item_0283.dds"
  local gradePath="Game/ui/icon/item_grade_1common.dds"
  local itemName="Stone Brick"
  local key=UI.selectedKey or UI.rowKeys[1]
  if key then
    for _,r in ipairs(W.InventoryRows("",false)) do
      if r.key==key and type(r.id)=="number" then
        itemName=tostring(r.name or "Selected item")
        path=iconPath(r) or path
        break
      end
    end
  end
  local lab=newRoot("WealthTrackerSafeIconLab")
  if not lab then log("Icon lab: could not create comparison window") return end
  UI.labWindow=lab
  safe(function()
    lab:SetExtent(780,392)
    lab:AddAnchor("CENTER","UIParent",0,0)
    lab:Enable(true)
    lab:Show(true)
  end)
  rect(lab,0,0,780,392,G.goldDim)
  rect(lab,2,2,776,388,G.bg)
  rect(lab,3,3,774,40,G.head)
  label(lab,"AT36labTitle",15,7,570,29,"ICON RENDER TEST  /  "..cut(itemName,31),19,G.gold)
  button(lab,"AT36labClose",735,9,30,26,"X",function()
    safe(function() lab:Show(false) end)
    -- Keep the native objects alive; discarding widget objects during a client
    -- session has caused instability in unrelated addons.
  end)
  label(lab,"AT36labNote",19,48,739,41,
    "Which labeled tile, if any, shows the actual item picture?  All eight use the same safe image constructor.",12,G.white)
  local shortened=path:gsub("^[Gg]ame/","")
  local cases={
    {"A  Original / artwork",path,"artwork",32,false,false},
    {"B  Original / background",path,"background",32,false,false},
    {"C  Original / overlay",path,"overlay",32,false,false},
    {"D  Short path / artwork",shortened,"artwork",32,false,false},
    {"E  Original / no coords",path,"artwork",nil,false,false},
    {"F  Original / 64px region",path,"artwork",64,false,false},
    {"G  Grade border source",gradePath,"artwork",32,false,false},
    {"H  Deferred SetTexture",path,"artwork",32,true,false}
  }
  UI.labImages={}
  local errors=0
  for i,case in ipairs(cases) do
    local x=15+((i-1)%4)*188
    local y=100+math.floor((i-1)/4)*126
    rect(lab,x,y,179,116,G.panel2)
    label(lab,"AT36labLabel"..i,x+7,y+6,167,22,case[1],12,G.white)
    rect(lab,x+61,y+30,56,56,{.25,.31,.36,1})
    local pth,layer,region,deferred=case[2],case[3],case[4],case[5]
    local constructPath=deferred and "Game/ui/icon/icon_item_3051.dds" or pth
    local im=safe(function() return lab:CreateImageDrawable(constructPath,layer) end)
    if im then
      -- For the no-coords test, do not set source coordinates at any stage.
      local ok=pcall(function()
        if not deferred then im:SetTexture(pth) else im:SetTexture(pth) end
        if region then im:SetCoords(0,0,region,region) end
        im:SetColor(1,1,1,1)
        im:AddAnchor("TOPLEFT",lab,x+66,y+35)
        im:SetExtent(46,46)
        im:Show(true)
      end)
      if not ok then errors=errors+1 end
      UI.labImages[i]=im
    else
      errors=errors+1
      label(lab,"AT36labMissing"..i,x+65,y+45,99,25,"DRAW FAIL",12,G.red)
    end
  end
  label(lab,"AT36labFooter",20,357,738,24,
    "Send a screenshot of A-H.  None visible? We need a proven AHExport renderer before another change.",12,G.muted)
  log("Icon lab ready: "..#cases.." safe CreateImageDrawable variants; setup failures="..errors..". Screenshot tiles A-H.")
end
-- V0.3.7. One native drawable is created ONLY after the user explicitly presses
-- "Render one icon". The 0.3.2 crash happened during startup after using the
-- incompatible CreateIconDrawable(path, "artwork") + SetTexture(path) idiom.
-- We do not call either native constructor or AddTexture while loading the addon.
local function showNativeProbe()
  if UI.nativeProbeWindow then
    safe(function() UI.nativeProbeWindow:Show(true) end)
    return
  end
  local path="Game/ui/icon/icon_item_0283.dds"
  local name="Stone Brick"
  local selected=UI.selectedKey or UI.rowKeys[1]
  if selected then
    for _,r in ipairs(W.InventoryRows("",false)) do
      if r.key==selected and type(r.id)=="number" then
        local p=iconPath(r)
        if p then path=p;name=tostring(r.name or name) end
        break
      end
    end
  end
  local win=newRoot("WealthTrackerNativeIconProbe")
  if not win then log("Native probe window could not be created") return end
  UI.nativeProbeWindow=win
  safe(function()
    win:SetExtent(550,280)
    win:AddAnchor("CENTER","UIParent",0,0)
    win:Enable(true)
    win:Show(true)
  end)
  rect(win,0,0,550,280,G.goldDim)
  rect(win,2,2,546,276,G.bg)
  rect(win,3,3,544,42,G.head)
  label(win,"AT37title",15,9,470,25,"NATIVE ICON PROBE  /  "..cut(name,23),17,G.gold)
  button(win,"AT37close",512,10,28,25,"X",function() safe(function() win:Show(false) end) end)
  label(win,"AT37notes",20,54,504,45,
    "Optional experiment. Uses the earlier AH Export icon sequence; a native client crash is still possible.",12,G.white)
  rect(win,27,112,87,87,G.panel2)
  rect(win,39,124,63,63,G.line)
  UI.nativeProbeStatus=label(win,"AT37status",140,109,380,87,
    "No native icon has been created yet. Click below once to try.",12,G.muted)
  local attempted=false
  button(win,"AT37renderOne",20,213,148,32,"Render one icon",function()
    if attempted then log("Native probe: already attempted; no repeat") return end
    attempted=true
    log("Native probe stage 1: CreateIconDrawable('artwork') about to run; item="..cut(name,45))
    if not win.CreateIconDrawable then
      set(UI.nativeProbeStatus,"Native icon constructor is not exposed by this client")
      log("Native probe: CreateIconDrawable unavailable")
      return
    end
    local ok,d=pcall(function() return win:CreateIconDrawable("artwork") end)
    if not ok or not d then
      set(UI.nativeProbeStatus,"Constructor returned an error (see chat)")
      log("Native probe: constructor failed: "..cut(tostring(d),120))
      return
    end
    UI.nativeDrawable=d
    log("Native probe stage 2: constructor returned; AddTexture about to run")
    local added,err=pcall(function()
      d:SetExtent(58,58)
      d:AddTexture(path)
      d:AddAnchor("TOPLEFT",win,42,127)
      d:Show(true)
    end)
    if added then
      set(UI.nativeProbeStatus,"Calls completed. Is actual icon artwork visible in the square on the left?")
      log("Native probe DONE: AddTexture completed for "..cut(path,110)..". Please inspect visible pixels.")
    else
      set(UI.nativeProbeStatus,"AddTexture or drawing failed. Read chat log.")
      log("Native probe: AddTexture/draw error "..cut(tostring(err),180))
    end
  end)
  label(win,"AT37footer",184,213,350,38,
    "No bulk row icons are touched. Existing inventory and AH data remain unchanged.",11,G.muted)
  log("Native probe READY. Source="..cut(path,130)..". No native icon is constructed until Render one icon is clicked.")
end

local function chooseStorage(src)
  UI.deletePending=nil
  UI.storageSelected=src
  local num=tonumber(src:match("^chest(%d+)$") or src:match("^pocket(%d+)$"))
  if src:match("^pocket") and num then W.selectedPocket=num;W.selectedStorageKind="pocket"
  elseif src:match("^chest") and num and num<=W.housingCount then
    W.selectedHousing=num;W.selectedStorageKind="housing" end
  if UI.renameEdit then set(UI.renameEdit,W.storageLabels[src] or "") end
  if W.SaveOptions then W.SaveOptions() end
  W.RefreshUI()
end
-- Two-click delete: first click arms confirmation for the SELECTED storage row,
-- second click deletes only that saved record. Changing rows/tabs cancels it.
-- Never call this for Bag or Bank. Nothing is removed from the actual game.
local function deleteSelectedChest()
  local src=UI.storageSelected
  if UI.tab~="Storage" or type(src)~="string" or
      not (src:match("^chest%d+$") or src:match("^pocket%d+$")) or
      not W.HasSnapshot(src) then
    UI.deletePending=nil
    W.lastChestMessage="Select a saved furniture/pocket chest row before deleting. Bag and Bank are protected."
    W.Log(W.lastChestMessage)
    W.RefreshUI()
    return
  end
  if UI.deletePending~=src then
    UI.deletePending=src
    W.lastChestMessage="Confirm delete "..W.SourceLabel(src)..
      ": click Confirm delete again. Removes Atlas data ONLY, not game items."
    W.Log(W.lastChestMessage)
    W.RefreshUI()
    return
  end
  UI.deletePending=nil
  local ok=W.DeleteStorage(src)
  if ok then
    UI.storageSelected=nil
    UI.page=1
    set(UI.renameEdit,"")
  end
  W.RefreshUI()
end
local function cycleSort()
  local s={"name","qty","value","stacks"};for i,v in ipairs(s) do if v==UI.sort then UI.sort=s[(i%#s)+1];break end end
  UI.page=1;W.RefreshUI()
end
local function cycleTrade()
  UI.trade=({all="yes",yes="no",no="all"})[UI.trade] or "all"
  UI.page=1;W.RefreshUI()
end
local function showDetailArtwork(e, mode)
  local item=(e and mode~="storage") and e or nil
  setColor(UI.detailIconBorder,item and gradeTint(item.grade) or G.line)
  if UI.nativeStage>=1 and UI.nativeDetail then
    local nativeOK=renderNativeDetail(item)
    if UI.detailIconBorder then safe(function() UI.detailIconBorder:Show(not nativeOK) end) end
    return
  end
  local path=item and iconPath(item) or nil
  if UI.detailIcon and path then
    if UI.detailIconPath~=path then
      if setImageFile(UI.detailIcon,path) then UI.detailIconPath=path end
    end
    safe(function() UI.detailIcon:Show(true) end)
    safe(function() UI.detailIconFallback:Show(false) end)
  else
    if UI.detailIcon then safe(function() UI.detailIcon:Show(false) end) end
    if UI.detailIconFallback then
      set(UI.detailIconFallback,mode=="storage" and "#" or "?")
      safe(function() UI.detailIconFallback:Show(true) end)
    end
  end
end
local function showDetail(e,mode)
  showDetailArtwork(e,mode)
  if not e then
    set(UI.detailTitle,"SELECT AN ITEM")
    set(UI.detailSub,"Choose a row to inspect locations")
    set(UI.detailLine1,"Item quantity, grade and binding")
    set(UI.detailLine2,"Known asking price and total value")
    set(UI.detailLine3,"Exact saved storage positions")
    for i=1,5 do set(UI.detailLocations[i],"") end
    return
  end
  if mode=="storage" then
    set(UI.detailTitle,cut(e.name,24));set(UI.detailSub,cut(e.kind or "Storage",26))
    set(UI.detailLine1,"Status: "..(e.visited and "Scanned" or "Not scanned"))
    set(UI.detailLine2,"Item types: "..fmt(e.types).."  Units: "..fmt(e.qty))
    set(UI.detailLine3,"Occupied stacks: "..fmt(e.stackCount))
    for i=1,5 do set(UI.detailLocations[i],"") end
    return
  end
  set(UI.detailTitle,cut(e.name,25));set(UI.detailSub,"")
  set(UI.detailLine1,"Quantity  "..fmt(e.qty).."     "..rowTrade(e))
  set(UI.detailLine2,"Unit ask  "..gold(e.price))
  set(UI.detailLine3,"Total ask  "..gold(e.value))
  for i=1,5 do
    local loc=e.locations and e.locations[i]
    set(UI.detailLocations[i],loc and (cut(loc.label,21).."  x"..fmt(loc.qty)) or "")
  end
  set(UI.detailFoot,fmt(e.stackCount).." stacks  |  "..fmt(#(e.locations or {})).." locations")
end
function W.RefreshAutoStoreUI()
  local store=W.autoStore
  if not store then return end
  if UI.storeAllButton then
    local yes=store.mode=="all"
    set(UI.storeAllButton,"Store all: "..(yes and "ON" or "OFF"))
    safe(function() UI.storeAllButton:SetNormalTextColor(
      yes and .36 or .91,yes and .90 or .94,yes and .54 or .96,1) end)
  end
  if UI.storeMatchButton then
    local yes=store.mode=="matching"
    set(UI.storeMatchButton,"Match stacks: "..(yes and "ON" or "OFF"))
    safe(function() UI.storeMatchButton:SetNormalTextColor(
      yes and .36 or .91,yes and .90 or .94,yes and .54 or .96,1) end)
  end
  if UI.storeStatus then
    local msg=store.status or "Off"
    set(UI.storeStatus,cut(msg,28))
  end
end
function W.RefreshUI()
  -- Hidden Atlas windows must never rebuild the 1,000+ item table.
  -- The current state is rendered when the user next opens the window.
  if not UI.window or not UI.visible then return end
  local total,unknown,types,units=W.GetTotals()
  local housed,pocket=W.StorageCoverage()
  local bound,boundUnits=W.TradeSummary()
  set(UI.value, gold(total));set(UI.stats,"ITEMS "..fmt(types).."   |   UNITS "..fmt(units).."   |   BOUND TYPES "..fmt(bound))
  set(UI.coverage,"BAG "..(W.HasSnapshot("bag") and "OK" or "--").."   BANK "..(W.HasSnapshot("bank") and "OK" or "--")..
    "   FURNITURE "..housed.."   POCKET "..pocket)
  set(UI.sourceButton,W.selectedStorageKind=="pocket" and "Pocket" or "Furniture")
  set(UI.sourceLabel,cut(W.SourceLabel(W.ChestKey()),24))
  set(UI.armButton,W.armedChest and "Disarm" or "Arm open")
  set(UI.matchButton,W.pendingChestConflict and W.pendingChestConflict.proposed and "Use match" or "No match")
  if UI.deleteButton then
    set(UI.deleteButton,UI.deletePending and UI.deletePending==UI.storageSelected and
      "Confirm delete" or "Delete chest")
  end
  set(UI.filterLocation,filterName())
  if UI.savedSummary then
    set(UI.savedSummary,tostring(housed+pocket+(W.HasSnapshot("bag") and 1 or 0)+(W.HasSnapshot("bank") and 1 or 0))..
      " known locations  •  saved data")
  end
  set(UI.filterTrade,"Trade: "..({all="All",yes="Yes",no="No"})[UI.trade])
  set(UI.filterSort,"Sort: "..UI.sort)
  W.RefreshAutoStoreUI()
  for name,widget in pairs(UI.tabButtons) do
    if widget and widget.SetTextColor then
      local c=name==UI.tab and G.gold or G.muted
      safe(function() widget:SetTextColor(c[1],c[2],c[3],c[4]) end)
    end
  end
  for name,w in pairs(UI.locationButtons) do
    local t=({all="All locations",bag="Bag",bank="Bank",housing="Furniture ("..housed..")",pocket="Pocket ("..pocket..")"})[name]
    set(w,(name==UI.location and "> " or "   ")..t)
  end
  local isItem=UI.tab~="Storage"
  local all=isItem and buildItems() or buildStorage()
  local pages=math.max(1,math.ceil(#all/UI.pageSize))
  if UI.page>pages then UI.page=pages end
  set(UI.pageLabel,"Page "..UI.page.." / "..pages.."    •    "..#all.." records")
  -- Column headings are individually positioned, not aligned with spaces.
  set(UI.colTitle,"")
  local inventoryCols={"ITEM", "QTY", "TRADE", "LOCATION(S)", "STACKS", "UNIT ASK", "TOTAL"}
  local storageCols={"LOCATION", "STATUS", "", "ITEM TYPES", "STACKS", "", "TOTAL UNITS"}
  for i,h in ipairs(UI.tableHeaders or {}) do
    set(h,isItem and inventoryCols[i] or storageCols[i])
  end
  local start=(UI.page-1)*UI.pageSize
  local current=nil
  UI.currentRows={}
  for i=1,UI.pageSize do
    local e=all[start+i];UI.rowKeys[i]=e and (e.key or e.source) or nil
    UI.currentRows[i]=e
    local row=UI.rows[i];if not row then break end
    if e then
      if e.key==UI.selectedKey or e.source==UI.storageSelected then setColor(row.bg,G.active)
      else setColor(row.bg,i%2==0 and G.rowB or G.rowA) end
      if isItem then
        set(row.name,cut(e.name,34))
        set(row.qty,fmt(e.qty))
        local tradeStatus=rowTrade(e)
        set(row.trade,tradeStatus)
        -- Color the tradeability text itself (not the item rarity frame).
        -- Reset on each page refresh because the same row widgets are reused.
        local tradeColor=tradeStatus=="No" and G.red or
          (tradeStatus=="Mixed" and G.gold or
          (tradeStatus=="Unknown" and G.muted or G.green))
        if row.trade and row.trade.style then
          safe(function() row.trade.style:SetColor(
            tradeColor[1],tradeColor[2],tradeColor[3],tradeColor[4]) end)
        end
        set(row.loc,cut(locNames(e),31))
        set(row.stacks,fmt(e.stackCount))
        set(row.unit,gold(e.price))
        set(row.total,gold(e.value))
        refreshIcon(i,e)
      else
        set(row.name,cut(e.name,35))
        set(row.qty,e.visited and "Saved" or "Missing");set(row.trade,"")
        set(row.loc,fmt(e.types or 0).." types")
        set(row.stacks,fmt(e.stackCount or 0));set(row.unit,"");set(row.total,fmt(e.qty))
        refreshIcon(i,nil)
      end
      safe(function() row.group:Show(true) end)
      if (e.key and e.key==UI.selectedKey) or (e.source and e.source==UI.storageSelected) then current=e end
    else
      safe(function() row.group:Show(false) end)
    end
  end
  if not current then
    if UI.tab=="Overview" and #all>0 then current=all[1]
    elseif UI.tab=="Storage" and #all>0 then current=all[1]
    elseif #all>0 and not UI.selectedKey then current=all[1] end
  end
  showDetail(current,isItem and "item" or "storage")
  renderNativeRows()
  set(UI.nativeButton,UI.tab=="Storage" and "API lab" or "Icon info")
  set(UI.message,cut(W.lastChestMessage or "Native item artwork and prices are read from this standalone addon.",156))
  showMany(UI.storageControls,UI.tab=="Storage")
  showMany(UI.pricingControls,UI.tab=="AH Values")
  -- AH-pricing controls occupy this same toolbar: never overlap the search edit.
  showMany(UI.searchControls,UI.tab~="Storage" and UI.tab~="AH Values")
end
function W.ToggleUI()
  -- Construct the heavyweight dashboard on demand, not during game login.
  -- The lightweight launcher exists from startup and owns the OnUpdate loop.
  if not UI.window and W.InitUI then W.InitUI(false) end
  if not UI.window then log("Window unavailable") return end
  UI.visible=not UI.visible
  safe(function() UI.window:Show(UI.visible) end)
  if not UI.visible and UI.pocketWindow then
    safe(function() UI.pocketWindow:Show(false) end)
    UI.pocketVisible=false
  end
  if UI.visible then
    W.RefreshUI() -- automatic artwork bootstrap begins on the next UI update
  end
end
-- Incremental icon bootstrap. The native constructor is the exact method
-- already proved safe by prior builds. This runs ONLY when Atlas is visible.
-- One row per tick avoids creating 22+ native images in a single frame.
UI.nativeBootstrapClock=0
function W.TickNativeIcons(dt)
  if not UI.window or not UI.visible or UI.nativeStage==2 or UI.nativeStage==-1 then return end
  UI.nativeBootstrapClock=UI.nativeBootstrapClock+(tonumber(dt) or 0)
  if UI.nativeBootstrapClock<0.13 then return end
  UI.nativeBootstrapClock=0
  if UI.nativeStage==0 then
    UI.nativeDetail=UI.nativeDetail or makeNativePair(UI.window,1100,216,37,"selected detail")
    if not UI.nativeDetail then
      UI.nativeStage=-1
      log("Native icon constructor unavailable. Using safe image fallback.")
      return
    end
    UI.nativeStage=1
  end
  local nextIndex=nil
  for i=1,UI.pageSize do if not UI.nativePairs[i] then nextIndex=i;break end end
  if nextIndex then
    local row=UI.rows[nextIndex]
    local pair=row and row.group and makeNativePair(row.group,5,2,26,"row "..nextIndex)
    if not pair then
      UI.nativeStage=-1
      log("Automatic artwork stopped at row "..nextIndex.."; fallback textures remain available")
      return
    end
    UI.nativePairs[nextIndex]=pair
  else
    UI.nativeStage=2
    log("Item artwork ready ("..tostring(UI.pageSize).." row icons); no manual activation needed")
  end
  W.RefreshUI()
end

-- Pocket Chest Test is a separate, opt-in diagnostic window. It does not
-- alter any of the existing six Atlas tabs or their saved inventory records.
UI.pocketPage=1
UI.pocketRows={}
function W.RefreshPocketTestUI()
  local pt=W.pocketTest
  if not (pt and UI.pocketWindow) then return end
  local count=#(pt.candidates or {})
  local pages=math.max(1,math.ceil(count/7))
  if UI.pocketPage>pages then UI.pocketPage=pages end
  set(UI.pocketCount,tostring(count).." recognized item(s)  |  Page "..UI.pocketPage.." / "..pages)
  for i=1,7 do
    local idx=(UI.pocketPage-1)*7+i
    local e=pt.candidates[idx]
    local b=UI.pocketRows[i]
    if e then
      local prefix=idx==pt.selected and "> " or "  "
      set(b,prefix..cut(e.name,34).."  ["..tostring(e.slot).."]")
      if b then safe(function() b:Show(true) end) end
      if UI.buttonBackings[b] then safe(function() UI.buttonBackings[b]:Show(true) end) end
    else
      if b then safe(function() b:Show(false) end) end
      if UI.buttonBackings[b] then safe(function() UI.buttonBackings[b]:Show(false) end) end
    end
  end
  local chosen=pt.candidates[pt.selected]
  set(UI.pocketName,chosen and cut(chosen.name,39) or "No known chest item found")
  set(UI.pocketID,chosen and "Item type ID: "..tostring(chosen.id) or "Item type ID: --")
  set(UI.pocketSlot,chosen and "Bag slot: "..tostring(chosen.slot) or "Bag slot: --")
  set(UI.pocketRisk,chosen and (chosen.excluded and
    "Excluded: Trash item will NEVER be activated" or
    "Only this exact type and slot will be tested") or "Open your bag and press Rescan bag")
  set(UI.pocketStatus,cut(pt.status or "Idle",95))
  set(UI.pocketAction,pt.state=="watching" and "WATCHING..." or "Legacy Equip Test")
  local d=W.pocketDiscovery
  if d then
    set(UI.pocketAPIStatus,cut(d.apiReport or "No API survey yet",104))
    set(UI.pocketWatchStatus,cut(d.status or "Run Scan APIs, then watch a manual open.",116))
    set(UI.pocketManualAction,d.watching and "WATCHING..." or "Watch Manual Open (12s)")
  end
end
function W.TogglePocketTestUI()
  if not UI.pocketWindow then
    local win=newRoot("InventoryAtlasPocketTestWindow")
    UI.pocketWindow=win
    if not win then log("Could not construct Pocket Test window") return end
    safe(function() win:SetExtent(820,643);win:AddAnchor("CENTER","UIParent",0,0);win:Enable(true) end)
    rect(win,0,0,820,643,G.goldDim)
    rect(win,2,2,816,639,G.bg)
    rect(win,3,3,814,47,G.head)
    label(win,"AT104PTtitle",19,12,500,32,"INVENTORY ATLAS  /  API DISCOVERY",21,G.gold)
    button(win,"AT104PTclose",781,10,26,27,"X",function()
      safe(function() UI.pocketWindow:Show(false) end)
      UI.pocketVisible=false
    end)
    label(win,"AT104PTnotice",21,57,770,26,
      "Read-only API survey and manual-open watch. Legacy Equip Test is opt-in; no transfers.",13,G.muted)
    button(win,"AT104PTscan",20,90,143,30,"Rescan bag",function()
      W.PocketScanCandidates()
      UI.pocketPage=1
      W.RefreshPocketTestUI()
    end)
    UI.pocketCount=label(win,"AT104PTcount",181,94,410,24,"",13,G.muted)
    button(win,"AT104PTprev",657,91,59,29,"<",function()
      UI.pocketPage=math.max(1,UI.pocketPage-1)
      W.RefreshPocketTestUI()
    end,true)
    button(win,"AT104PTnext",726,91,65,29,">",function()
      UI.pocketPage=UI.pocketPage+1
      W.RefreshPocketTestUI()
    end,true)
    rect(win,18,133,475,266,G.panel)
    rect(win,500,133,300,266,G.panel)
    label(win,"AT104PTfound",28,140,440,23,"RECOGNIZED ITEMS IN YOUR BAG",13,G.gold)
    for i=1,7 do
      local idx=i
      UI.pocketRows[i]=button(win,"AT104PTrow"..i,27,170+(i-1)*31,454,29,"",function()
        W.PocketTestSelect((UI.pocketPage-1)*7+idx)
      end,true)
    end
    label(win,"AT104PTselection",512,143,260,22,"SELECTED CHEST",13,G.gold)
    UI.pocketName=label(win,"AT104PTname",512,175,278,50,"",15,G.white)
    UI.pocketID=label(win,"AT104PTitemid",512,228,278,22,"",12,G.muted)
    UI.pocketSlot=label(win,"AT104PTslot",512,257,278,22,"",12,G.muted)
    UI.pocketRisk=label(win,"AT104PTrisk",512,294,279,35,"",12,G.gold)
    UI.pocketAction=button(win,"AT104PTactivate",512,346,278,35,
      "Legacy Equip Test",function() W.PocketTestOpen() end)
    rect(win,20,410,779,1,G.line)
    button(win,"AT105APIscan",24,420,219,32,"Scan APIs (read-only)",function()
      W.PocketSurveyAPIs()
    end)
    UI.pocketManualAction=button(win,"AT105ManualWatch",252,420,262,32,
      "Watch Manual Open (12s)",function()
        W.PocketWatchManualStart()
      end)
    button(win,"AT105ManualStop",525,420,270,32,"Stop Manual Watch",function()
      W.PocketWatchManualStop(true)
    end,true)
    UI.pocketAPIStatus=label(win,"AT105APIstatus",24,460,766,23,"",13,G.muted)
    rect(win,20,488,779,1,G.line)
    label(win,"AT104PTstatusLabel",24,495,125,24,"LEGACY TEST",13,G.gold)
    UI.pocketStatus=label(win,"AT104PTstatus",144,495,652,38,"",12,G.white)
    rect(win,20,537,779,1,G.line)
    label(win,"AT105WatchLabel",24,544,130,24,"WATCH STATUS",13,G.gold)
    UI.pocketWatchStatus=label(win,"AT105WatchStatus",155,543,642,44,"",12,G.white)
    label(win,"AT104PTwarning",24,603,770,22,
      "Unknown methods are only inspected, NEVER executed. Copy chat findings for the next build.",12,G.muted)
    safe(function() win:EnableDrag(true)
      function win:OnDragStart() self:StartMoving() end
      function win:OnDragStop() self:StopMovingOrSizing() end
      win:SetHandler("OnDragStart",win.OnDragStart)
      win:SetHandler("OnDragStop",win.OnDragStop)
    end)
    safe(function() win:Show(false) end)
  end
  UI.pocketVisible=not UI.pocketVisible
  if UI.pocketVisible then
    UI.pocketPage=1
    W.PocketScanCandidates()
    W.RefreshPocketTestUI()
  end
  safe(function() UI.pocketWindow:Show(UI.pocketVisible) end)
end

function W.InitUI(launcherOnly)
  if launcherOnly and UI.launcher then return end
  if not launcherOnly and UI.window then return end
  local w
  if not launcherOnly then
    w=newRoot("WealthTrackerWindow");UI.window=w
  end
  if w then
    safe(function() w:SetExtent(WIDTH,HEIGHT);w:AddAnchor("CENTER","UIParent",0,0);w:Enable(true) end)
    -- Flat dark dashboard, thin champagne-gold keyline, alternated row fills.
    rect(w,0,0,WIDTH,HEIGHT,G.goldDim);rect(w,2,2,WIDTH-4,HEIGHT-4,G.bg)
    rect(w,3,3,WIDTH-6,48,G.head);rect(w,3,51,WIDTH-6,2,G.goldDim)
    rect(w,3,55,WIDTH-6,43,G.head);rect(w,3,100,WIDTH-6,50,G.panel)
    rect(w,12,159,203,444,G.panel)
    rect(w,223,159,852,444,G.panel)
    rect(w,1082,159,293,444,G.panel)
    rect(w,12,610,1363,74,G.head)
    label(w,"AT31brand",20,11,490,31,"WEALTH  /  INVENTORY ATLAS",24,G.gold)
    label(w,"AT31version",515,18,120,21,"v"..W.version,12,G.muted)
    button(w,"AT31close",1341,12,27,25,"X",W.ToggleUI)
    UI.coverage=label(w,"AT31coverage",700,17,620,22,"",12,G.muted,"right")
    local tabs={{"Overview",18},{"Inventory",192},{"Duplicates",366},{"Storage",540},{"Search",714},{"AH Values",888}}
    UI.tabButtons={}
    for _,p in ipairs(tabs) do
      local nm,x=p[1],p[2]
      UI.tabButtons[nm]=button(w,"AT31nav"..nm:gsub(" ",""),x,60,165,31,nm,function()
        if nm=="Search" then chooseTab("Inventory")
          if UI.searchEdit then safe(function() UI.searchEdit:SetFocus() end) end
        else chooseTab(nm) end
      end)
    end
    rect(w,20,108,312,33,G.rowA)
    label(w,"AT31valueLabel",27,114,95,19,"AH ASK",12,G.muted)
    UI.value=label(w,"AT31value",116,109,208,28,"",19,G.gold)
    UI.stats=label(w,"AT31stats",355,112,620,20,"",14,G.white)
    label(w,"AT31subStats",996,117,365,18,"DISCOVER STORAGE BY OPENING CHESTS",11,G.muted)
    label(w,"AT31locations",22,168,179,21,"STORAGE FILTERS",13,G.gold)
    UI.locationButtons={}
    for i,p in ipairs({{"all",198},{"bag",229},{"bank",260},{"housing",291},{"pocket",322}}) do
      local name,y=p[1],p[2]
      UI.locationButtons[name]=button(w,"AT31loc"..name,22,y,178,26,"",function() chooseLocation(name) end,true)
    end
    rect(w,28,360,170,1,G.line)
    label(w,"AT31quick",22,373,175,20,"QUICK FILTERS",13,G.gold)
    UI.filterTrade=button(w,"AT31filterTrade",24,405,177,30,"Trade: All",cycleTrade)
    UI.filterSort=button(w,"AT31filterSort",24,443,177,30,"Sort: name",cycleSort)
    -- No grade button: native item frames already indicate rarity. No sidebar
    -- helper paragraph: this client does not reliably clip/wrap label text.
    -- Every tab uses the same horizontal action strip (y=164, h=30).
    -- Child widgets AND their parent-owned drawable backgrounds are shown
    -- and hidden together, so inactive tabs leave no empty button ghosts.
    -- SEARCH: [label] [wide native edit] [Find] [Clear] [location].
    UI.searchControls={}
    UI.searchTitle=label(w,"AT31searchTitle",242,169,96,20,"ITEM SEARCH",12,G.gold)
    table.insert(UI.searchControls,UI.searchTitle)
    UI.searchEdit=edit(w,"AT31search",347,164,390,30)
    table.insert(UI.searchControls,UI.searchEdit)
    table.insert(UI.searchControls,button(w,"AT31go",746,164,84,30,"Find",doSearch))
    table.insert(UI.searchControls,button(w,"AT31clear",840,164,84,30,"Clear",function()
      UI.search="";set(UI.searchEdit,"");UI.page=1;W.RefreshUI() end))
    UI.filterLocation=label(w,"AT31locSummary",937,169,124,20,"",11,G.muted)
    table.insert(UI.searchControls,UI.filterLocation)
    if UI.searchEdit then
      safe(function() function UI.searchEdit:OnEnterPressed() doSearch() end
        UI.searchEdit:SetHandler("OnEnterPressed",UI.searchEdit.OnEnterPressed) end)
    end
    -- STORAGE: [label] [name] [Rename] [Auto-link] [Debug] [Delete].
    UI.storageControls={}
    UI.renameTitle=label(w,"AT314renameLabel",242,169,96,20,"CHEST NAME",12,G.gold)
    table.insert(UI.storageControls,UI.renameTitle)
    UI.renameEdit=edit(w,"AT31rename",347,164,238,30)
    table.insert(UI.storageControls,UI.renameEdit)
    table.insert(UI.storageControls,button(w,"AT31saveName",594,164,84,30,"Rename",function()
      local src=UI.storageSelected or W.ChestKey()
      local nm=UI.renameEdit and safe(function() return UI.renameEdit:GetText() end)
      if nm~=nil then W.SetSourceLabel(src,nm) end end))
    table.insert(UI.storageControls,button(w,"AT315identify",687,164,127,30,"Auto-link chest",function()
      W.AutoLinkCurrentChest() end))
    table.insert(UI.storageControls,button(w,"AT31debugChest",823,164,106,30,"Debug chest",function()
      W.Debug(UI.storageSelected or W.ChestKey()) end))
    UI.deleteButton=button(w,"AT103deleteChest",938,164,127,30,"Delete chest",deleteSelectedChest,true)
    table.insert(UI.storageControls,UI.deleteButton)
    if UI.deleteButton then safe(function()
      UI.deleteButton:SetNormalTextColor(.98,.42,.43,1)
    end) end
    -- AutoStore-style opt-in modes. Exactly one can be ON; both default OFF.
    -- Keep all of this inside the Storage sidebar, not on top of list controls.
    UI.storeTitle=label(w,"AT106storeTitle",24,485,174,19,"AUTO DEPOSIT",13,G.gold)
    table.insert(UI.storageControls,UI.storeTitle)
    UI.storeAllButton=button(w,"AT106storeAll",24,510,177,29,"Store all: OFF",function()
      W.SetAutoStoreMode("all") end)
    table.insert(UI.storageControls,UI.storeAllButton)
    UI.storeMatchButton=button(w,"AT106storeMatch",24,544,177,29,"Match stacks: OFF",function()
      W.SetAutoStoreMode("matching") end)
    table.insert(UI.storageControls,UI.storeMatchButton)
    UI.storeStatus=label(w,"AT106storeStatus",24,579,178,18,"OFF",10,G.muted)
    table.insert(UI.storageControls,UI.storeStatus)
    -- AH VALUES: [label] [Full AH] [Pause] [Stop] [Capture].
    -- These actions affect only the Wealth Tracker's own quote collection.
    UI.pricingControls={}
    UI.pricingTitle=label(w,"AT314pricingLabel",242,169,96,20,"AH PRICING",12,G.gold)
    table.insert(UI.pricingControls,UI.pricingTitle)
    table.insert(UI.pricingControls,button(w,"AT31fullScan",347,164,145,30,"Full AH scan",function()
      W.StartAHBatch() end))
    table.insert(UI.pricingControls,button(w,"AT31pauseAH",501,164,102,30,"Pause AH",W.PauseAHBatch))
    table.insert(UI.pricingControls,button(w,"AT31stopAH",612,164,94,30,"Stop AH",W.StopAHBatch))
    table.insert(UI.pricingControls,button(w,"AT31captureAH",715,164,132,30,"Capture AH",function()
      W.CaptureAHPrices() end))
    rect(w,232,202,833,27,G.head)
    UI.colTitle=label(w,"AT31columns",245,206,812,20,"",12,G.muted)
    -- Aligned with row-local table fields. The grade-name column is gone;
    -- rarity is represented by the item icon's native grade border.
    UI.tableHeaders={}
    local headCols={{"ITEM",274,265},{"QTY",545,70},{"TRADE",628,51},
      {"LOCATION(S)",683,177},{"STACKS",874,49},
      {"UNIT ASK",926,75},{"TOTAL",1000,61}}
    for i,c in ipairs(headCols) do
      UI.tableHeaders[i]=label(w,"AT310head"..i,c[2],206,c[3],20,c[1],11,G.muted)
    end
    UI.rows={};UI.rowKeys={}
    for i=1,UI.pageSize do
      local y=234+(i-1)*32
      local rowParent=child(w,"button","AT31click"..i)
      place(rowParent,234,y,830,31,w)
      if rowParent then
        safe(function() rowParent:SetNormalColor(0,0,0,0);rowParent:SetPushedColor(0,0,0,0)
          rowParent:SetHighlightColor(0,0,0,0) end)
        local idx=i
        safe(function() function rowParent:OnClick()
          local key=UI.rowKeys[idx];if not key then return end
          if UI.tab=="Storage" then chooseStorage(key) else chooseItem(key) end
        end;rowParent:SetHandler("OnClick",rowParent.OnClick) end)
        local bg=rect(rowParent,0,0,830,31,i%2==0 and G.rowB or G.rowA)
        -- Item artwork is attached to row widget and uses native client icon paths.
        itemIcon(rowParent,i,5,2)
        UI.rows[i]={group=rowParent,bg=bg,
          name=label(rowParent,"AT31nm"..i,40,6,265,21,"",14,G.white),
          qty=label(rowParent,"AT31qty"..i,310,6,75,21,"",13,G.white,"right"),
          trade=label(rowParent,"AT31trade"..i,394,6,46,21,"",12,G.green,"center"),
          loc=label(rowParent,"AT31locs"..i,450,6,185,21,"",12,G.muted),
          stacks=label(rowParent,"AT31st"..i,640,6,45,21,"",12,G.muted,"right"),
          unit=label(rowParent,"AT31unit"..i,692,6,68,21,"",12,G.white,"right"),
          total=label(rowParent,"AT31tot"..i,764,6,62,21,"",12,G.gold,"right")}
      end
    end
    button(w,"AT31previous",240,567,70,24,"< Prev",function()
      UI.page=math.max(1,UI.page-1);UI.selectedKey=nil;W.RefreshUI() end)
    UI.pageLabel=label(w,"AT31page",337,569,510,19,"",12,G.muted,"center")
    button(w,"AT31next",995,567,68,24,"Next >",function() UI.page=UI.page+1;UI.selectedKey=nil;W.RefreshUI() end)
    label(w,"AT31detailsLabel",1096,171,260,21,"ITEM DETAILS",15,G.gold)
    UI.nativeButton=button(w,"AT38nativeArtwork",1234,168,125,27,"Icon info",function()
      if UI.tab=="Storage" then W.TogglePocketTestUI()
      else debugSelectedIcon() end
    end,true)
    rect(w,1094,200,269,1,G.goldDim)
    UI.detailIconBorder=rect(w,1097,213,43,43,G.goldDim)
    UI.detailIcon=drawImage(w,1100,216,37,37,"Game/ui/icon/icon_item_3051.dds")
    UI.detailIconFallback=label(w,"AT31itemFallback",1103,221,31,26,"?",17,G.muted,"center")
    UI.detailTitle=label(w,"AT31itemName",1149,213,210,43,"SELECT AN ITEM",15,G.white)
    UI.detailSub=label(w,"AT31gradeName",1149,253,209,21,"",13,G.gold)
    rect(w,1094,286,269,1,G.line)
    UI.detailLine1=label(w,"AT31detail1",1097,299,260,26,"",12,G.white)
    UI.detailLine2=label(w,"AT31detail2",1097,331,260,26,"",12,G.muted)
    UI.detailLine3=label(w,"AT31detail3",1097,364,260,26,"",12,G.gold)
    rect(w,1094,406,269,1,G.line)
    label(w,"AT31where",1097,418,260,22,"SAVED LOCATIONS",13,G.gold)
    UI.detailLocations={}
    for i=1,5 do UI.detailLocations[i]=label(w,"AT31where"..i,1101,447+(i-1)*25,258,22,"",11,G.white) end
    UI.detailFoot=label(w,"AT31detailFoot",1097,581,258,20,"",11,G.muted)
    -- Bottom scan/control strip. Preserves existing furniture/pocket workflow.
    button(w,"AT31bag",22,617,97,28,"Scan bag",function() W.Scan("bag",{manual=true}) end)
    button(w,"AT31bank",124,617,100,28,"Scan bank",function() W.Scan("bank",{manual=true}) end)
    UI.sourceButton=button(w,"AT31sourceKind",244,617,99,28,"Furniture",function()
      W.SelectStorageKind(W.selectedStorageKind=="housing" and "pocket" or "housing") end)
    button(w,"AT31prevSource",349,617,30,28,"<",function() W.SelectStorageStep(-1) end)
    button(w,"AT31nextSource",384,617,30,28,">",function() W.SelectStorageStep(1) end)
    UI.sourceLabel=label(w,"AT31sourceName",421,622,236,20,"",12,G.white)
    UI.armButton=button(w,"AT31arm",662,617,93,28,"Arm open",function()
      if W.armedChest then W.armedChest=nil;W.armedBaseline=nil;W.lastChestMessage="Arm cancelled"
      else W.ArmChest(W.ChestKey()) end
      W.RefreshUI() end)
    button(w,"AT31scanChest",761,617,105,28,"Scan chest",W.ManualScanChest)
    button(w,"AT31confirm",872,617,114,28,"Confirm slot",function() W.ConfirmStorageReplace(false) end)
    UI.matchButton=button(w,"AT31match",992,617,99,28,"Use match",function() W.ConfirmStorageReplace(true) end)
    UI.savedSummary=label(w,"AT31saved",1107,623,259,22,"No storage discovered yet",11,G.gold)
    UI.message=label(w,"AT31message",23,655,1326,23,"",11,G.muted)
    safe(function() w:EnableDrag(true);function w:OnDragStart() self:StartMoving() end
      function w:OnDragStop() self:StopMovingOrSizing() end
      w:SetHandler("OnDragStart",w.OnDragStart);w:SetHandler("OnDragStop",w.OnDragStop) end)
    safe(function() w:Show(false) end)
  end
  local launch
  if not UI.launcher then
    launch=newRoot("WealthTrackerLauncher");UI.launcher=launch
  end
  if launch then
    safe(function() launch:SetExtent(100,40);launch:AddAnchor("TOPLEFT","UIParent",20,145);launch:Enable(true) end)
    rect(launch,0,0,100,40,G.goldDim);rect(launch,2,2,96,36,G.bg)
    button(launch,"AT31launcher",4,4,92,31,"ATLAS",W.ToggleUI)
    safe(function() launch:EnableDrag(true);function launch:OnDragStart() self:StartMoving() end
      function launch:OnDragStop() self:StopMovingOrSizing() end
      launch:SetHandler("OnDragStart",launch.OnDragStart);launch:SetHandler("OnDragStop",launch.OnDragStop) end)
    if W.RegisterChestEvents then W.RegisterChestEvents(launch) end
    local ok,err=pcall(function()
      function launch:OnUpdate(dt)
        local elapsed=tonumber(dt) or 16;if elapsed>=1 then elapsed=elapsed/1000 end
        if W.Tick then W.Tick(elapsed) end
      end
      launch:SetHandler("OnUpdate",launch.OnUpdate)
    end)
    if not ok then log("Update handler "..tostring(err)) end
    safe(function() launch:Show(true) end)
  end
  -- The main panel is intentionally not drawn during startup. Clicking ATLAS
  -- creates it once, then the existing ToggleUI path performs the first draw.
  if launcherOnly then
    log("Launcher "..(launch and "OK" or "FAILED").."; dashboard deferred until first open")
  else
    log("Window "..(w and "OK" or "FAILED")..", launcher "..(UI.launcher and "OK" or "FAILED")..
      ", controls "..UI.created..", failed "..UI.failed)
  end
end
