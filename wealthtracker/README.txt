PERFORMANCE (v1.0.7)
- At login only the small ATLAS launcher is created; click ATLAS to initialize
  the complete interface for that session. The first open may still stutter
  briefly as client UI widgets are created. Later opens reuse the window.
- Item binding metadata is checked gradually while Atlas is visible rather
  than in the background; tradeability type-level verification may take longer
  to finish after opening Atlas.
- The Auto Deposit modes are still mutually exclusive, start OFF each login,
  and never programmatically open pocket chests.
- Saved storage, inventory and price data from v1.0.6 are unchanged.

INVENTORY ATLAS v1.0.6  |  ArcheRage Addon
==========================================

A standalone, native in-game inventory and storage organizer. No AHExport
installation is required; this addon does not change AHExport or share data
with it.

INSTALL / UPGRADE
-----------------
1. Back up your existing wealthtracker directory and the game's saved addon
   data before replacing anything.
2. Unzip this archive to your normal ArcheRage addon directory. The folder
   should be named wealthtracker and contain toc.g and the Lua files.
3. Enable the addon using your normal ArcheRage addon workflow. Reload/login.
4. Click ATLAS to open the interface. Item artwork initializes automatically,
   progressively; there is no two-click icon setup step.
5. Open your Bag and Bank and scan them if they did not populate automatically.
   Open each storage chest normally to register it and begin automatic tracking.

AUTO DEPOSIT / AUTO SORT (1.0.6)
------------------------------
Open ATLAS -> Storage. The left sidebar has TWO ON/OFF switches:

* Store all: OFF / ON - deposits every eligible, unpinned bag item into the
  CURRENTLY OPEN chest using X2Bag:MoveToEmptyCofferSlot(slot).
* Match stacks: OFF / ON - deposits only bag items whose itemType already
  appears in the CURRENTLY OPEN chest (same item-type match as AutoStore).

The switches are mutually exclusive. Clicking an ON switch turns it OFF.
Both start OFF after each game login (intentionally not persisted) so an
upgrade or restart cannot unexpectedly deposit items. Enabling a switch
while a chest is open starts a pass; leaving it ON starts a new pass when
another chest is manually opened. To repeat on the same open chest, toggle
it OFF then ON. You can change tabs without stopping an in-progress pass.

The feature uses AutoStore's permitted transfer function, an interval of
300 ms (slower than the source addon's 200 ms floor), and at most 3 attempts
per stubborn slot. It skips pinned/locked items, container item_impl="bag"
items and known portable-chest item IDs, and stops on coffer close, full
coffer, or unexpected bag/coffer state. The game's native coffer window
MUST be visibly open; stale X2Coffer cache values alone do NOT enable
transfers. No chest is ever opened automatically. AutoStore's item-category
filters are NOT part of this first pass. In Store all mode, the game may
reject items not compatible with a specialty chest; repeated failures are
bounded and reported in chat. Please test first with a few disposable items.

The prior API Discovery / Pocket chest test panel remains available from
Storage -> API lab (at upper-right of the Atlas panel). Its activation
experiment is separate from auto deposit.

POCKET CHEST API DISCOVERY / MANUAL OPEN WATCH (1.0.5)
----------------------------------------------------
Open ATLAS -> Storage -> Pocket chest test. The window is now a diagnostic
panel with three independent operations:

A) Scan APIs (read-only): checks selected CANDIDATE method names on X2Bag,
   X2Item, X2Interaction and X2Coffer, using protected Lua property reads.
   It reports names that appear callable in chat. These names are hypothetical
   probes, NOT proof a method is officially allowed, safe or takes a slot.
   NO discovered candidate is executed. Presence of EquipBagItem is expected.

B) Watch Manual Open (12s): first close existing coffer, start watch, then
   manually right-click ONE pocket chest in the ordinary game bag. Atlas logs
   event counts (COFFER_INTERACTION_START, END, UPDATE and TAB_SWITCHED) and
   whether its read-only coffer fingerprint changes. This helps distinguish
   an unobserved game event from a failed API attempt. No item-use call sent.
   Use Stop Manual Watch to cancel; chat still receives a summary.

C) Legacy Equip Test: the 1.0.4 Test Open Once action is retained as an
   explicit opt-in comparison, with a rechecked known pocket chest bag slot.
   Prior tests returned nil with no opening for Adventurer's Chest and
   Costume Closet; it is not a proven chest-opening method.

IMPORTANT: The entry named Trash (ID 9002952) is always excluded from the
legacy activation test. No item transfers, auto-retries, stack moves, trades,
item deletion or AH purchases are performed. No saved data schema changed.
Send the complete in-game chat messages prefixed 'Pocket discovery:' and,
if possible, a screenshot of the manually opened coffer UI.

POCKET CHEST ACTIVATION DIAGNOSTIC (1.0.4)
-------------------------------------------
This release adds a safe-to-observe but EXPERIMENTAL, opt-in diagnostic to
Storage -> Pocket chest test. It is NOT automatic inventory sorting.

1. Leave combat and close any open furniture/pocket coffer window.
2. Open ATLAS -> Storage -> Pocket chest test -> Rescan bag.
3. Select a pocket-chest item recognized from the supplied item-type catalog.
   The diagnostic shows its live bag slot and item-type ID, not an assumed
   ownership list. Duplicate catalog entries were removed (45 unique IDs).
4. Click Test Open Once. This makes ONE call to:
       X2Bag:EquipBagItem(slot, false)
   where slot was rechecked immediately before calling. It is UNKNOWN whether
   this equipment-related API can activate a chest rather than just equip.
5. Read the status and in-game chat. A real COFFER_INTERACTION_START event
   plus readable coffer data will be reported as an observed opening. A data
   change without the event is explicitly inconclusive; neither necessarily
   proves the selected item caused the open. Please report screenshots.

IMPORTANT: The named item 'Trash' (ID 9002952) is displayed but explicitly
blocked from activation. No deposit/withdraw, auto-retry, batch opening,
crafting, item deletion or AH trading is performed. If the API rejects the
call, times out, or is unavailable, the addon reports it and stops. The test
may fail on some client versions and should only be used outside combat.

Auto chest discovery and existing live storage synchronization still work as
before; the test does not change save keys, saved snapshots, or quote caches.
To test another item, choose it explicitly and click Test Open Once again.

PUBLIC 1.0 FEATURES
-------------------
* No preconfigured chest layout or ownership list. Storage starts with
  zero discovered chests on a fresh install and grows with each player.
* Unknown furniture and pocket/coffer storage can be registered on verified
  open events, or after a stable, demonstrable content transition where the
  client does not emit coffer-open events. New locations receive stable local
  numeric IDs and may be renamed under Storage.
* Saved storage indexes (including slots used by pre-1.0 builds), item counts,
  recorded binding status, market quote cache and per-slot stacks survive
  ordinary addon upgrades. Do NOT delete WT_v1_* game-saved data.
* Existing strongly identified storage containers are automatically linked
  and updated as their contents change. Bag refresh is debounced after transfers.
* Search and locate items across Bag, Bank, Furniture and Pocket storage.
* Find items stored in MORE THAN ONE inventory location (bag, bank or
  different chests). Multiple instances or full stacks within a single
  inventory do not count as duplicates. Inspect tradeability and view
  last-captured auction asking values; they are not confirmed sale prices.
* Native icons and rarity borders load automatically on first opening Atlas.
* Storage tab: select a saved furniture/pocket chest row, click Delete chest,
  then Confirm delete. This removes ONLY the local Atlas snapshot, label and
  location index. It cannot destroy game furniture or move/delete game items.
  Bag and Bank cannot be deleted. Deletion persists across game restarts;
  the same physical chest may be registered again if reopened later.
* Deleted storage identifiers can be reused for subsequently discovered chests.
* The other AHExport / Market Dashboard addon remains completely separate.

IMPORTANT STORAGE LIMITATIONS
-----------------------------
ArcheRage's allowed addon APIs have not exposed a trustworthy, persistent
physical chest ID. The addon can infer identity using contents, capacity and
available storage metadata, but identical/empty chests or substantially
reorganized contents may be impossible to distinguish unambiguously.

To protect stored inventory, ambiguous matches never automatically overwrite
another known chest. Very similar or completely empty new chests may require
manual registration. You can choose a specific Storage row and click Scan chest
for an explicit update; take care to select the correct chest. A genuinely new
empty chest requires a reliable open event and manual scanning.

If the client returns stale coffer data after closing a chest, automatic
recognition may not trigger until the contents change or the chest is reopened.
A chest accessed by another character while Atlas is offline may need a rescan.
Because no physical ID exists, a chest whose entire contents are replaced could
be interpreted as another new chest; verify the Storage list before relying on
the combined totals.

STABILITY / PERFORMANCE
-----------------------
* Artwork is created one row at a time rather than all in one frame.
* Automatic chest snapshots save only when changed; incomplete reads rejected.
* Large AH requests are manual/opt-in; AH query scans are NOT started at login.
* Item movement occurs ONLY when the new opt-in Auto Deposit switch is ON
  and the native coffer window is visibly open. No automatic purchases,
  item-use activation, or client memory access is performed.
* A limit of 256 discovered furniture and 256 discovered pocket records exists
  to prevent unbounded local storage growth.

TROUBLESHOOTING
---------------
* If a known chest is not linked, leave it open for several seconds. Try the
  Storage view's Auto-link chest (requires a strong match), or explicitly select
  a saved Storage row before clicking Scan chest.
* If a NEW chest was not automatically registered, try opening another chest
  and returning, or use Scan chest. The addon does not treat an uncertain
  cached coffer read as evidence of a newly opened container.
* If icons are missing, reopen ATLAS. The item fallback textures should remain
  usable even when native icon construction is unsupported by a client build.
* Always keep a backup of game-saved addon data before updating old versions.

RELEASE: 1.0.4
