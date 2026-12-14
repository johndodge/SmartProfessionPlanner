-- Smart Profession Planner, ui\Window.lua
-- The planner window (/spp): inputs at the top, tabs down the left, one scrolling list of rows on the right.
-- Plans run in a coroutine for up to 8 ms a frame, 0.3 s after the last change. ui\Content.lua makes the rows.
-- Also /spp dump: writes the current plan into SmartProfessionPlannerDB.dump for checking after /reload.

local ADDON, SPP = ...

local UI = {}
SPP.UI = UI

-- The window holds the secure Craft button, so the game doesn't let an addon show, hide or move it in a fight.
-- (Defined here, above everything that uses it: a local defined lower down isn't visible to code above it.)
local function inCombat() return InCombatLockdown and InCombatLockdown() end
UI.inCombat = inCombat

local C = SPP.Content
local floor, max, min = math.floor, math.max, math.min
local FRAME_W, FRAME_H, TAB_W, TOP_H, TITLE_H, FOOT_H = 866, 646, 140, 162, 24, 30
local CRAFT_Y = -116                   -- the strip with the big green Craft button, under the inputs
local PROFS = { "alchemy", "blacksmithing", "cooking", "enchanting", "engineering", "first-aid", "leatherworking",
                "tailoring" }
local CALLER = "SmartProfessionPlanner"

table.insert(SPP.onLoad, function()
    if type(SmartProfessionPlannerDB) ~= "table" then SmartProfessionPlannerDB = {} end
    local db = SmartProfessionPlannerDB
    db.last = db.last or {}
    db.ranks = db.ranks or {}
    db.cdOpen = db.cdOpen or {}
    db.tab = db.tab or "summary"
    UI.db = db
end)

-- ---------------------------------------------------------------- prices and inputs

local function auctionator()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

-- Auctionator's price and its age in days, or nil (not loaded, never seen, or no age). Prices.lua ignores
-- prices older than 7 days (consts.maxPriceAge).
local function aucPrice(id)
    local api = auctionator()
    if not api or not api.GetAuctionPriceByItemID then return nil end
    local ok, price = pcall(api.GetAuctionPriceByItemID, CALLER, id)
    if not ok or not price then return nil end
    local ok2, age = pcall(api.GetAuctionAgeByItemID, CALLER, id)
    if not ok2 or age == nil then return nil end
    return price, age
end

function UI.makePrices()
    local realm = SPP.db and SPP.db.realms and SPP.db.realms[SPP.realmKey()]
    return SPP.Prices.new(realm, aucPrice, SPP_DATA, time())
end

local function defaultTarget(pid, start)
    for _, c in ipairs(SPP_DATA.cooldowns) do
        if c[1] == pid and start < c[2] then return c[2] end
    end
    return 300
end

-- The inputs, from the window if it exists, else from the last saved ones
function UI.inputs()
    local last = UI.db and UI.db.last or {}
    local pid = last.pid or "tailoring"
    if not SPP_DATA.profs[pid] then pid = "tailoring" end
    local start = last.start or 1
    local inp = { pid = pid, start = start, target = last.target or defaultTarget(pid, start),
                  succ = last.succ or 95, wo = last.wo or 0, lvl = last.lvl,
                  src = last.src or { trainer = true, ah = true, vendor = true } }
    if inp.lvl == nil then inp.lvl = UnitLevel and UnitLevel("player") or nil end
    if inp.lvl == false then inp.lvl = nil end
    return inp
end

local function options(inp)
    local conf = (inp.succ and inp.succ >= 50 and inp.succ < 100) and inp.succ / 100 or 0.95
    return { conf = conf, wo = min(5, max(0, inp.wo or 0)), charLevel = inp.lvl,
             src = { trainer = inp.src.trainer and true or false, ah = inp.src.ah and true or false,
                     vendor = inp.src.vendor and true or false } }
end
UI.options = options

local function valid(inp)
    return inp.start and inp.target and inp.start >= 1 and inp.start <= 299 and inp.target >= 2 and
        inp.target <= 300 and inp.target > inp.start
end

-- ---------------------------------------------------------------- warnings line

local function addonVersion(name)
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    if not get then return nil end
    local ok, v = pcall(get, name, "Version")
    return ok and v or nil
end

function UI.infoText(prices)
    local parts = { prices:dataTime() }
    local meta = SPP_DATA.meta or {}
    local fc = addonVersion("ForeverCompanion")
    if fc and meta.fc and meta.fc ~= "" and fc ~= meta.fc then
        parts[#parts + 1] = "|cffff9933Forever Companion has updated (recipe data built from " .. meta.fc .. ", now " ..
            fc .. "). On the PC run: py forever_prof_planner.py --addon-data|r"
    end
    local mine = (UnitFactionGroup and UnitFactionGroup("player") == "Horde") and "H" or "A"
    if SPP_DATA.faction ~= "" and SPP_DATA.faction ~= mine then
        parts[#parts + 1] = "|cffff9933Recipe data was built for the " ..
            (SPP_DATA.faction == "H" and "Horde" or "Alliance") .. " side: vendor checks may be wrong here.|r"
    end
    if UI.note then parts[#parts + 1] = "|cff66ccff" .. UI.note .. "|r" end
    return table.concat(parts, "  ")
end

-- ---------------------------------------------------------------- planning
--
-- The plan stays as it is until you press Recalculate (John, Dec 12, 2026), even after /reload: the window keeps a
-- snapshot of every price the plan read (SmartProfessionPlannerDB.plan) and plans again from it, which gives the
-- same craft list. Recalculate takes a new snapshot from today's prices. The button flashes when your inputs differ
-- from the plan's, a newer full scan is saved, Auctionator's prices changed, or the recipe data was rebuilt.

UI.pendingAt = nil   -- GetTime() when the next plan starts
UI.pendingFresh = nil -- true: a new plan from today's prices; false: the saved plan again
UI.job = nil         -- the running coroutine
UI.dataNew = nil     -- why the prices are newer than the plan's, or nil

-- Plan again from today's prices (the Recalculate button)
function UI.replan(now)
    UI.pendingAt = GetTime() + (now and 0 or 0.3)
    UI.pendingFresh = true
end

-- Show the saved plan again (opening the window after /reload)
function UI.restore()
    UI.pendingAt = GetTime()
    UI.pendingFresh = false
end

local function copyInputs(inp)
    return { pid = inp.pid, start = inp.start, target = inp.target, succ = inp.succ, wo = inp.wo, lvl = inp.lvl,
             src = { trainer = inp.src.trainer, ah = inp.src.ah, vendor = inp.src.vendor } }
end

local function liveRealm()
    return SPP.db and SPP.db.realms and SPP.db.realms[SPP.realmKey()]
end

-- A new, empty price snapshot: it fills in as the planner reads prices
local function newSnap()
    local realm = liveRealm()
    local hasScan = realm and realm.items and realm.scan and realm.scan.t and true or false
    return { now = time(), hasScan = hasScan, scanT = hasScan and realm.scan.t or 0, items = {}, hist = {}, auc = {},
             own = {}, known = {}, bound = {} }
end

-- Prices that read the snapshot first. Anything not in it yet is read live and added, so the same plan reads
-- the same numbers next time.
function UI.snapPrices(snap)
    local realm = liveRealm()
    local function keep(part, live)
        return setmetatable({}, { __index = function(_, id)
            local v = snap[part][id]
            if v == nil then
                v = (live and live[id]) or false
                snap[part][id] = v
            end
            return v or nil
        end })
    end
    local scan
    if snap.hasScan then
        scan = { scan = { t = snap.scanT }, items = keep("items", realm and realm.items),
                 hist = keep("hist", realm and realm.hist) }
    end
    local function auc(id)
        local v = snap.auc[id]
        if v == nil then
            local p, age = aucPrice(id)
            v = p and { p, age } or false
            snap.auc[id] = v
        end
        if v then return v[1], v[2] end
    end
    -- What you have (bags, bank, mailbox) when the plan was made: it counts at 80% of its price (John, Dec 13,
    -- 2026). Kept with the plan, so crafting (which uses it up) doesn't change the plan. A plan saved before this
    -- has no counts and stays as it was.
    local own
    if snap.own then
        own = function(id)
            local v = snap.own[id]
            if v == nil then
                v = UI.itemCount(id) or 0
                snap.own[id] = v
            end
            return v
        end
    end
    -- Recipes you know and recipe items that can't be sold (John, Dec 14, 2026), kept with the plan the same way
    local extra
    if snap.known then
        extra = {
            known = function(id)
                local v = snap.known[id]
                if v == nil then v = UI.recipeKnown(id) and true or false; snap.known[id] = v end
                return v
            end,
            bound = function(id)
                local v = snap.bound[id]
                if v == nil then v = UI.itemBound(id) and true or false; snap.bound[id] = v end
                return v
            end,
        }
    end
    return SPP.Prices.new(scan, auc, SPP_DATA, snap.now, own, extra)
end

local function charKey()
    return (UnitName and UnitName("player") or "?") .. " - " .. (SPP.realmKey and SPP.realmKey() or "")
end
UI.charKey = charKey

-- Does this character know the recipe? The game says so only while that profession's window is open, so what it
-- said is saved per character (UI.recordKnown).
function UI.recipeKnown(id)
    local d = UI.db and UI.db.known and UI.db.known[charKey()]
    if d and d[id] then return true end
    if C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
        local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, id)
        if ok and type(info) == "table" and info.learned then return true end
    end
    return SPP.Craft and SPP.Craft.knowsSpell(id) or false
end

-- Called when a profession window opens or updates: save which of its recipes this character knows
function UI.recordKnown()
    if not (SPP_DATA and UI.db and C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo and SPP.Craft) then return end
    UI.db.known = UI.db.known or {}
    local k = charKey()
    UI.db.known[k] = UI.db.known[k] or {}
    for pid, prof in pairs(SPP_DATA.profs) do
        if SPP.Craft.isOpen(prof.name) then
            for _, r in ipairs(prof.recipes) do
                local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, r[1])
                if (ok and type(info) == "table" and info.learned) or SPP.Craft.knowsSpell(r[1]) then
                    UI.db.known[k][r[1]] = true
                end
            end
        end
    end
end

-- Does the item bind when picked up (so it can't be sold)? Unknown counts as can be sold.
function UI.itemBound(id)
    local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not f then return false end
    local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(f, id)
    return ok and bindType == 1
end

local function startPlan()
    local plan = UI.db.plan
    local fresh = UI.pendingFresh
    if not (plan and plan.inp and plan.snap) then fresh = true end
    local inp
    if fresh then
        inp = UI.readInputs()
        UI.saveInputs(inp)
    else
        inp = copyInputs(plan.inp)
    end
    if not valid(inp) then
        UI.res, UI.content, UI.done = nil, nil, nil
        UI.message = "Enter a current skill from 1 to 299 and a target skill above it, up to 300."
        UI.render()
        return
    end
    UI.message = nil
    local snap = fresh and newSnap() or plan.snap
    local o = options(inp)
    o.yield = function()
        if debugprofilestop() > UI.deadline then coroutine.yield() end
    end
    local co = coroutine.create(function()
        local prices = UI.snapPrices(snap)
        local res = SPP.Planner.run(SPP_DATA, prices, inp.pid, inp.start, inp.target, o)
        return prices, res
    end)
    UI.job = { co = co, inp = inp, o = o, snap = snap, fresh = fresh }
    UI.planning = true
    UI.render()
end

-- How many of an item you have in your bags, bank and mailbox (nil if the game can't say), and how many of
-- those are in the mailbox (as of your last visit, ui\Mail.lua)
function UI.itemCount(id)
    local f = (C_Item and C_Item.GetItemCount) or GetItemCount
    if not f then return nil end
    local ok, n = pcall(f, id, true)
    n = ok and tonumber(n) or nil
    if not n then return nil end
    local m = SPP.Mail and SPP.Mail.count(id) or 0
    return n + m, m
end

function UI.buildContent()
    local job = UI.done
    if not job then return end
    local live, liveMax
    if SPP.Craft then live, _, liveMax = SPP.Craft.skill(SPP_DATA.profs[job.inp.pid].name) end
    -- Rank-ups you have, from the most skill the game lets you reach (150 means Journeyman, and so on). Only for a
    -- profession this character has; else the "I have it" ticks (John, Dec 12, 2026).
    local rankAuto
    if liveMax and liveMax > 0 then
        rankAuto = {}
        for _, R in ipairs(SPP_DATA.ranks[job.inp.pid] or {}) do rankAuto[R.name] = liveMax > R.cap end
    end
    UI.content = C.build({ data = SPP_DATA, prices = job.prices, pid = job.inp.pid, start = job.inp.start,
                           target = job.inp.target, o = job.o, res = job.res, live = live, rankAuto = rankAuto,
                           rankDone = UI.db.ranks[job.inp.pid] or {}, cdOpen = UI.db.cdOpen, have = UI.itemCount,
                           stepCrafts = UI.db.plan and UI.db.plan.stepCrafts })
    UI.syncStart(live)
    if SPP.Craft and live and not SPP.Craft.lastSkill then SPP.Craft.lastSkill = live end   -- for the step-done sound
    UI.paintCraft()
end

-- The big green Craft button: what it makes next (UI.content.next), and a line saying so
function UI.paintCraft()
    local fr = UI.frame
    local cb = fr and fr.craftBtn
    if not cb then return end
    local c = UI.content and UI.content.next or nil
    cb.craft = c or false
    -- No materials in your bags for even one craft: the button doesn't work and says what to get (John, Dec 14, 2026)
    local blockText, partText, useItem
    if c then
        if SPP.Craft.notLearned(c.id) then
            blockText = c.learn or ("You haven't learned " .. c.name .. " yet.")
            cb.blockLabel = "Learn the recipe"
            -- You already have the recipe item: say where it is, and a click reads it if it's in your bags
            local where = SPP.Craft.recipeItemWhere(c.tb)
            local nm = (c.item and c.item ~= "") and c.item or "the recipe"
            if where == "bags" then
                blockText = "You have " .. nm .. " in your bags. Click to read it and learn " .. c.name .. "."
                cb.blockLabel = "Read the recipe"
                useItem = c.tb
            elseif where == "mail" then
                blockText = "You have " .. nm .. " in your mailbox. Open your mailbox and take it, then click to read it."
            elseif where == "way" then
                blockText = "You bought " .. nm .. ". It is on its way to your mailbox. Take it, then click to read it."
            elseif where == "bank" then
                blockText = "You have " .. nm .. " in your bank. Take it out, then click to read it."
            end
        else
            local text, can = SPP.Craft.needText(c.id, c.n > 0 and c.n or 1)
            if text and can and can < 1 then blockText = text; cb.blockLabel = "Need materials"
            elseif text then partText = text end
        end
    end
    cb.blocked, cb.blockText = blockText and true or false, blockText
    cb.useItem = useItem or false
    if blockText then
        cb.label:SetText(cb.blockLabel or "Need materials")
        fr.craftInfo:SetText("|cffff8040" .. blockText .. "|r")
    elseif not c then
        cb.label:SetText("Nothing to craft")
        local why = "Plan first."
        if UI.done and UI.done.res and UI.done.res.error then why = "No craft list: see the Summary tab."
        elseif UI.done then why = "This plan is finished." end
        fr.craftInfo:SetText("|cffaaaaaa" .. why .. "|r")
    elseif c.mats then
        cb.label:SetText("Craft " .. c.name)
        fr.craftInfo:SetText("Materials first: make |cffffffff" .. c.n .. "|r more for the steps still to come " ..
            "|cffaaaaaa(they need " .. c.need .. ")|r")
    else
        cb.label:SetText("Craft " .. c.name)
        local _, _, max = SPP.Craft.skill(SPP_DATA.profs[UI.done.inp.pid].name)
        local why = (max and max > 0 and c.b >= max)
            and ("stops one point short of " .. max .. ", your rank's cap, so no craft is wasted")
            or ("stops when your skill reaches " .. c.b)
        fr.craftInfo:SetText("Step " .. c.a .. " -> " .. c.b .. ": up to |cffffffff" .. c.n .. "|r crafts " ..
            "|cffaaaaaa(" .. why .. ")|r")
    end
    if partText and not blockText then
        fr.craftInfo:SetText(fr.craftInfo:GetText() .. "\n|cffff8040" .. partText .. "|r")
    end
    cb:paint()
    local pid = UI.done and UI.done.inp.pid
    SPP.Craft.arm(cb, (pid and not blockText) and SPP_DATA.profs[pid].name or nil)
end

-- ---------------------------------------------------------------- is there something new to plan from?

local function sameInputs(a, b)
    if not (a and b) then return false end
    for _, k in ipairs({ "pid", "start", "target", "succ", "wo", "lvl" }) do
        if a[k] ~= b[k] then return false end
    end
    for _, k in ipairs({ "trainer", "ah", "vendor" }) do
        if (a.src[k] and true or false) ~= (b.src[k] and true or false) then return false end
    end
    return true
end

-- Why the plan is out of date, or nil
function UI.stale()
    if not UI.frame then return nil end
    if not UI.done then return UI.message and "Check the skill numbers" or nil end
    local inp = UI.readInputs()
    if UI.startLive and inp.start == UI.startLive then inp.start = UI.done.inp.start end   -- following your skill
    if not sameInputs(inp, UI.done.inp) then return "Your inputs changed" end
    return UI.dataNew
end

-- Look for newer prices or recipe data than the plan's. deep = also compare Auctionator's prices.
function UI.checkNew(deep)
    local job = UI.done
    if not job then return end
    local snap = job.snap
    local realm = liveRealm()
    local t = realm and realm.items and realm.scan and realm.scan.t
    if t and t > (snap.scanT or 0) then
        UI.dataNew = "New auction house scan"
    elseif UI.db.plan and (SPP_DATA.meta and SPP_DATA.meta.built) ~= UI.db.plan.built then
        UI.dataNew = "Recipe data was rebuilt"
    elseif deep and not UI.dataNew then
        for id, v in pairs(snap.auc) do
            local p = aucPrice(id)
            if (v and v[1] or nil) ~= p then
                UI.dataNew = "New Auctionator prices"
                break
            end
        end
    end
    UI.paintRecalc()
end

local function stepPlan()
    local job = UI.job
    UI.deadline = debugprofilestop() + 8
    local ok, prices, res = coroutine.resume(job.co)
    if not ok then
        UI.job, UI.planning = nil, false
        UI.message = "Planning failed: " .. tostring(prices)
        SPP.print("planner error: " .. tostring(prices))
        UI.render()
        return
    end
    if coroutine.status(job.co) == "dead" then
        UI.job, UI.planning = nil, false
        UI.done = { prices = prices, res = res, inp = job.inp, o = job.o, snap = job.snap }
        UI.res, UI.prices = res, prices
        if job.fresh then
            UI.db.plan = { inp = copyInputs(job.inp), snap = job.snap, at = time(),
                           built = SPP_DATA.meta and SPP_DATA.meta.built }
            UI.dataNew = nil
        end
        local ok2, err = pcall(UI.buildContent)
        if not ok2 then
            UI.content = nil
            UI.message = "Could not show the plan: " .. tostring(err)
            SPP.print("planner error: " .. tostring(err))
        end
        UI.render()
        if not job.fresh then UI.checkNew(true) end
    end
end

-- Bags or bank changed: redo the rows (not the plan) shortly after, so "Have" and "Materials" stay right. While the
-- window is closed nothing is redone; opening it redoes the rows at once (John bought thread at a vendor with the
-- window closed and it wasn't counted, Dec 12, 2026).
UI.bagsAt, UI.renderAt, UI.aucAt, UI.nextCheck = nil, nil, nil, 0
local bagWatch = CreateFrame("Frame")
for _, e in ipairs({ "BAG_UPDATE_DELAYED", "BAG_UPDATE", "BANKFRAME_OPENED", "PLAYERBANKSLOTS_CHANGED" }) do
    pcall(bagWatch.RegisterEvent, bagWatch, e)
end
bagWatch:SetScript("OnEvent", function()
    if UI.frame and UI.frame:IsShown() and UI.done and not UI.bagsAt then UI.bagsAt = GetTime() + 0.2 end
end)

-- Your skill changed (ui\Craft.lua): move the gold "you are here" row
-- Your skill changed: rebuild the rows (live progress) and move "Current skill" along
function UI.skillChanged()
    if UI.frame and UI.frame:IsShown() then UI.bagsAt = GetTime() + 0.3 end
end

-- "Current skill" follows your live skill while it shows the plan's start or the last live value (never while you
-- type, and never another profession); UI.stale() doesn't count that as a change (John, Dec 12, 2026)
function UI.syncStart(live)
    local fr, job = UI.frame, UI.done
    if not (fr and job and live and fr.start) then return end
    if fr.pid ~= job.inp.pid or live <= job.inp.start then return end
    if fr.start.HasFocus and fr.start:HasFocus() then return end
    local cur = tonumber(fr.start:GetText() or "")
    if cur == job.inp.start or cur == UI.startLive then
        UI.startLive = live
        if cur ~= live then fr.start:SetText(tostring(live)) end
    end
end

-- Auctionator says its prices changed: compare them with the plan's a second later
local aucHooked = false
function UI.hookAuctionator()
    if aucHooked then return end
    local a = auctionator()
    if a and a.RegisterForDBUpdate then
        aucHooked = pcall(a.RegisterForDBUpdate, CALLER, function() UI.aucAt = GetTime() + 1 end)
    end
end

local ticker = CreateFrame("Frame")
-- an error with where it happened (the error handler for xpcall; see "errors, saved for Claude" below)
local function withStack(e)
    return tostring(e) .. ((debugstack and ("\n" .. debugstack(2, 8, 0))) or "")
end

-- m:ss (or h:mm:ss)
local function clock(s)
    s = floor(s + 0.5)
    local h, m = floor(s / 3600), floor(s % 3600 / 60)
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s % 60) end
    return string.format("%d:%02d", m, s % 60)
end

-- How far the craft being cast is, 0 to 1 (0 between crafts)
local function castDone()
    if not UnitCastingInfo then return 0 end
    local ok, _, _, _, st, en = pcall(UnitCastingInfo, "player")
    st, en = ok and tonumber(st), ok and tonumber(en)
    if not (st and en and en > st) then return 0 end
    return math.max(0, math.min(1, (GetTime() * 1000 - st) / (en - st)))
end

-- The title bar: how far you are through the step you are on. While the Craft button's batch runs, it fills with
-- the batch instead, smoothly through each craft (John, Dec 13, 2026), with the time left.
function UI.paintProgress()
    local fr = UI.frame
    if not (fr and fr.fill) then return end
    local cur = UI.content and UI.content.cur
    local K = SPP.Craft
    local b = K and K.batch
    local frac, text
    if b and b.total then                                 -- crafting: the batch, smoothly
        local done = b.total - b.left
        frac = (done + castDone()) / b.total
        if b.mats then
            text = "Making " .. b.name .. ": " .. done .. " of " .. b.total
        else
            text = b.name .. ": " .. done .. " of " .. b.total .. " crafted"
            if cur and cur.id == b.id then
                text = text .. "  |cffffffff(skill " .. cur.live .. ", step ends at " .. cur.b .. ")|r"
            end
        end
        local s = K.timeLeft(b.id, b.mats and b.left or (cur and cur.id == b.id and cur.crafts or b.left))
        if s then text = text .. "  |cffffffffabout " .. clock(s) .. (b.mats and "" or (" to " .. b.b)) .. "|r" end
    elseif cur and cur.done then
        frac, text = 1, "Plan finished"
    elseif cur then
        frac = (cur.live - cur.a) / (cur.b - cur.a)
        text = "Step " .. cur.a .. " -> " .. cur.b .. ": " .. (cur.live - cur.a) .. " of " .. (cur.b - cur.a) .. " levels"
    end
    UI.progFrac = frac
    -- the bottom strip: the craft being cast, full once per craft
    local cf = castDone()
    UI.castFrac = cf
    if b and b.total then fr.stripTrack:Show() else fr.stripTrack:Hide() end
    local sw = floor((FRAME_W - 2) * cf)
    if sw >= 1 then fr.fillStrip:SetWidth(sw); fr.fillStrip:Show() else fr.fillStrip:Hide() end
    if not frac then
        fr.fill:Hide(); fr.fillEdge:Hide()
        fr.prog:SetText("")
        return
    end
    local w = floor((FRAME_W - 2) * math.max(0, math.min(1, frac)))
    if w < 1 then
        fr.fill:Hide(); fr.fillEdge:Hide()
    else
        fr.fill:SetWidth(w); fr.fill:Show(); fr.fillEdge:Show()
    end
    fr.prog:SetText(text)
end

local tick
ticker:SetScript("OnUpdate", function()
    local ok, err = xpcall(tick, withStack)
    if not ok then
        UI.job, UI.planning = nil, false              -- don't repeat a failing step every frame
        UI.saveError("timer", err)
    end
end)

function tick()
    local now = GetTime()
    if UI.pendingAt and now >= UI.pendingAt then
        UI.pendingAt = nil
        startPlan()
    end
    if UI.job then stepPlan() end
    local shown = UI.frame and UI.frame:IsShown()
    if UI.bagsAt and now >= UI.bagsAt then
        UI.bagsAt = nil
        if not UI.job and UI.done and pcall(UI.buildContent) then UI.render() end
    end
    if UI.renderAt and now >= UI.renderAt then
        UI.renderAt = nil
        UI.render()
    end
    if UI.aucAt and now >= UI.aucAt and not UI.job then
        UI.aucAt = nil
        UI.checkNew(true)
    end
    if shown and not UI.job and now >= UI.nextCheck then
        UI.nextCheck = now + 2
        UI.checkNew(false)
    end
    if shown and now >= (UI.progAt or 0) then
        UI.progAt = now + ((SPP.Craft and SPP.Craft.batch) and 0 or 0.25)   -- every frame while crafting: smooth
        UI.paintProgress()
    end
    if shown and UI.frame.recalc and UI.frame.recalc.flashing then
        local a = 0.5 + 0.5 * math.sin(now * 7)
        UI.frame.recalc.glow:SetAlpha(a)
    end
end

-- ---------------------------------------------------------------- the look: flat dark panels, thin borders

local COL = {
    bg = { 0.06, 0.06, 0.07, 0.97 }, edge = { 0.24, 0.24, 0.27, 1 }, bar = { 0.10, 0.10, 0.12, 1 },
    side = { 0.08, 0.08, 0.095, 1 }, line = { 0.18, 0.18, 0.21, 1 },
    btn = { 0.15, 0.15, 0.17, 1 }, over = { 0.22, 0.22, 0.26, 1 }, on = { 0.30, 0.23, 0.06, 1 },
    none = { 0, 0, 0, 0 }, input = { 0.02, 0.02, 0.025, 1 }, gold = { 1, 0.82, 0, 1 },
}

-- A 1-pixel border on all four sides of f
local function addBorder(f, c)
    local function line(p1, p2, w, h)
        local t = f:CreateTexture(nil, "BORDER")
        t:SetColorTexture(unpack(c))
        t:SetPoint(p1)
        t:SetPoint(p2)
        if w then t:SetWidth(w) end
        if h then t:SetHeight(h) end
    end
    line("TOPLEFT", "TOPRIGHT", nil, 1)
    line("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
    line("TOPLEFT", "BOTTOMLEFT", 1, nil)
    line("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

local function paintBtn(b)
    local c = b.on and COL.on or (b.over and COL.over or (b.tab and COL.none or COL.btn))
    b.bg:SetColorTexture(unpack(c))
    if b.on then b.label:SetTextColor(1, 0.82, 0) else b.label:SetTextColor(0.88, 0.88, 0.88) end
    if b.mark then if b.on then b.mark:Show() else b.mark:Hide() end end
end

-- A flat button. style "tab": text on the left, no fill until hovered, a gold bar on the left when chosen.
-- template: "SecureActionButtonTemplate" for the Craft buttons (then pass no onClick: the template owns OnClick)
local function flatButton(parent, text, w, h, onClick, style, template)
    local b = CreateFrame("Button", nil, parent, template)
    b:SetSize(w or 80, h or 20)
    b.on, b.over, b.tab, b.mark = false, false, false, false
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.label = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    if style == "tab" then
        b.tab = true
        b.label:SetPoint("LEFT", b, "LEFT", 10, 0)
        b.label:SetJustifyH("LEFT")
        b.mark = b:CreateTexture(nil, "ARTWORK")
        b.mark:SetColorTexture(unpack(COL.gold))
        b.mark:SetPoint("TOPLEFT")
        b.mark:SetPoint("BOTTOMLEFT")
        b.mark:SetWidth(2)
    else
        b.label:SetPoint("CENTER")
    end
    b.SetText = function(self, s) self.label:SetText(s) end
    b.textWidth = function(self) return self.label:GetStringWidth() or 60 end
    b.SetOn = function(self, on) self.on = on and true or false; paintBtn(self) end
    b:SetScript("OnEnter", function(self) self.over = true; paintBtn(self) end)
    b:SetScript("OnLeave", function(self) self.over = false; paintBtn(self) end)
    if onClick then b:SetScript("OnClick", onClick) end
    b:SetText(text or "")
    paintBtn(b)
    return b
end

-- A small square tick box with its label. GetChecked/SetChecked as usual; the tick is drawn by sync().
local function check(parent, text, onClick)
    local c = CreateFrame("CheckButton", nil, parent)
    c:SetSize(12, 12)
    local bg = c:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(unpack(COL.input))
    addBorder(c, COL.edge)
    c.tick = c:CreateTexture(nil, "ARTWORK")
    c.tick:SetPoint("TOPLEFT", 3, -3)
    c.tick:SetPoint("BOTTOMRIGHT", -3, 3)
    c.tick:SetColorTexture(unpack(COL.gold))
    c.label = c:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    c.label:SetPoint("LEFT", c, "RIGHT", 5, 0)
    c.label:SetText(text)
    c.sync = function(self) if self:GetChecked() then self.tick:Show() else self.tick:Hide() end end
    if c.SetHitRectInsets then c:SetHitRectInsets(-3, -((c.label:GetStringWidth() or 60) + 8), -4, -4) end
    c:SetScript("OnClick", function(self) self:sync(); if onClick then onClick(self) end end)
    c:sync()
    return c
end

local function setCheck(c, v)
    c:SetChecked(v and true or false)
    c:sync()
end

-- ---------------------------------------------------------------- drawing rows

local rows = {}   -- pooled row frames

local BG = {
    head = { 0.15, 0.15, 0.17, 1 }, total = { 0.12, 0.12, 0.14, 1 }, cards = { 0.10, 0.10, 0.13, 1 },
    stop = { 0.38, 0.06, 0.06, 0.65 }, stopDone = { 0.07, 0.24, 0.09, 0.6 },
    cdtitle = { 0.24, 0.19, 0.06, 0.8 }, cdhead = { 0.20, 0.16, 0.05, 0.8 }, cd = { 0.14, 0.12, 0.05, 0.8 },
    toggle = { 0.14, 0.12, 0.05, 0.8 }, stripe = { 1, 1, 1, 0.025 }, mats = { 0.06, 0.12, 0.22, 0.6 }, have = { 0.08, 0.30, 0.10, 0.55 },
    here = { 0.36, 0.28, 0.05, 0.75 },
}
local FONT = { title = "GameFontNormal", head = "GameFontNormalSmall", cdhead = "GameFontNormalSmall",
               total = "GameFontNormalSmall", cards = "GameFontHighlight" }
local PAD_X, PAD_Y, GAP = 4, 3, 1

local function newRow(parent)
    local f = CreateFrame("Frame", nil, parent)
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.fs = {}
    for c = 1, 9 do
        local fs = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        fs:SetJustifyV("TOP")
        if fs.SetWordWrap then fs:SetWordWrap(true) end
        f.fs[c] = fs
    end
    f.hover = CreateFrame("Button", nil, f)
    f.hover:SetScript("OnEnter", function(self)
        if not self.item then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local ok = GameTooltip.SetItemByID and pcall(GameTooltip.SetItemByID, GameTooltip, self.item)
        if not ok then pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. self.item) end
        GameTooltip:Show()
    end)
    f.hover:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetSize(20, 20)
    f.icon:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -5)
    f.pulse = f.icon:CreateAnimationGroup()
    if f.pulse then
        local a = f.pulse:CreateAnimation("Alpha")
        if a then
            if a.SetFromAlpha then a:SetFromAlpha(1); a:SetToAlpha(0.3) elseif a.SetChange then a:SetChange(-0.7) end
            a:SetDuration(0.6)
        end
        f.pulse:SetLooping("BOUNCE")
    end
    f.check = check(f, "I have it", function(self) UI.setRank(self.rank, self:GetChecked() and true or false) end)
    f.check:SetPoint("TOPRIGHT", f, "TOPRIGHT", -70, -9)
    f.btn = flatButton(f, "", 240, 20, function(self) UI.action(self.action) end)
    f.btn:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -2)
    return f
end

local function layoutRow(f, row, i)
    local kind = row.kind
    for c = 1, 9 do f.fs[c]:Hide() end
    f.icon:Hide()
    if f.pulse then f.pulse:Stop() end
    f.check:Hide()
    f.check.label:Hide()
    f.btn:Hide()
    f.hover:Hide()
    f:SetWidth(C.WIDTH)
    if kind == "button" or kind == "toggle" then
        local text, action = row.cells[1], row.action
        if kind == "toggle" then action = "toggle:" .. row.toggle end
        if action == "auclist" and not (auctionator() and auctionator().CreateShoppingList) then
            text = nil
        end
        f.bg:SetColorTexture(unpack(kind == "toggle" and BG.toggle or COL.none))
        if not text then
            f.fs[1]:SetFontObject(GameFontHighlightSmall)
            f.fs[1]:ClearAllPoints()
            f.fs[1]:SetPoint("TOPLEFT", f, "TOPLEFT", PAD_X, -6)
            f.fs[1]:SetWidth(C.WIDTH - 2 * PAD_X)
            f.fs[1]:SetText("|cffaaaaaa(Auctionator isn't loaded: no shopping list button.)|r")
            f.fs[1]:Show()
            f:SetHeight(20)
            return 20
        end
        f.btn:SetText(text)
        f.btn:SetWidth(max(140, f.btn:textWidth() + 24))
        f.btn.action = action
        f.btn:Show()
        f:SetHeight(24)
        return 24
    end
    local x0, reserve = 0, 0
    if kind == "stop" then
        x0, reserve = 32, 100
        f.icon:SetTexture(row.done and "Interface\\RaidFrame\\ReadyCheck-Ready" or "Interface\\RaidFrame\\ReadyCheck-NotReady")
        f.icon:Show()
        if not row.done and f.pulse then f.pulse:Play() end
        if not row.auto then                       -- the game says whether you have it: no tick box
            f.check.rank = row.rank
            setCheck(f.check, row.done)
            f.check:Show()
            f.check.label:Show()
        end
    end
    local widths = row.widths or { C.WIDTH - x0 - reserve }
    local right = row.right or {}
    local font = _G[FONT[kind] or "GameFontHighlightSmall"]
    local x, h = x0, 0
    local colX, colW = 0, 0
    for c, text in ipairs(row.cells) do
        local fs = f.fs[c]
        if not fs then break end
        local w = widths[c] or 100
        fs:SetFontObject(font)
        fs:ClearAllPoints()
        fs:SetPoint("TOPLEFT", f, "TOPLEFT", x + PAD_X, -PAD_Y - (kind == "title" and 2 or 0))
        fs:SetWidth(w - 2 * PAD_X)
        fs:SetJustifyH(right[c] and "RIGHT" or (kind == "cards" and "CENTER" or "LEFT"))
        fs:SetText(text)
        fs:Show()
        h = max(h, (fs:GetStringHeight() or 12))
        if c == (row.itemCol or 1) then colX, colW = x, w end
        x = x + w
    end
    local height = floor(h + 2 * PAD_Y + (kind == "title" and 4 or 0) + 0.5)
    if kind == "stop" then height = max(height + 4, 30) end
    if kind == "cards" then height = height + 6 end
    local bg = BG[kind]
    if kind == "stop" and row.done then bg = BG.stopDone end
    if row.have then bg = BG.have end
    local cr = row.craft
    if cr then
        local sk = UI.liveSkill
        if sk and cr.a and sk >= cr.a and sk < cr.b then bg = BG.here end
        if cr.mats and not row.have then bg = BG.mats end
    end
    if not bg and kind == "row" and i % 2 == 0 then bg = BG.stripe end
    f.bg:SetColorTexture(unpack(bg or COL.none))
    if row.item then
        f.hover:ClearAllPoints()
        f.hover:SetPoint("TOPLEFT", f, "TOPLEFT", colX, 0)
        f.hover:SetSize(colW, height)
        f.hover.item = row.item
        f.hover:Show()
    end
    f:SetHeight(height)
    return height
end

-- Scroll to y (clamped), keeping the thin scroll bar in step
function UI.scrollTo(y)
    local fr = UI.frame
    local range = max(0, (fr.child:GetHeight() or 0) - (fr.scroll:GetHeight() or 0))
    y = min(range, max(0, y or 0))
    fr.scroll:SetVerticalScroll(y)
    fr.bar.busy = true
    fr.bar:SetValue(y)
    fr.bar.busy = false
end

local function updateBar(fr, contentH)
    local viewH = fr.scroll:GetHeight() or 0
    local range = max(0, contentH - viewH)
    fr.bar:SetMinMaxValues(0, range)
    if range > 0 and viewH > 0 then
        fr.thumb:SetHeight(max(24, viewH * viewH / contentH))
        fr.bar:Show()
    else
        fr.bar:Hide()
    end
    UI.scrollTo(fr.scroll:GetVerticalScroll() or 0)
end

-- ---------------------------------------------------------------- errors, saved for Claude
-- John saw the window stuck on "Planning..." (Dec 12, 2026): drawing failed with no message. Errors in drawing and in
-- the window's timer are now caught, shown in red at the bottom of the window, printed once, and saved in
-- SmartProfessionPlannerDB.errors (last 10, with where they happened) for Claude to read after /reload.
function UI.saveError(where, err)
    local db = UI.db
    local first = tostring(err):match("^[^\n]*") or "?"
    if db then
        db.errors = db.errors or {}
        local last = db.errors[#db.errors]
        if last and last.err == err then
            last.n = (last.n or 1) + 1
        else
            table.insert(db.errors, { at = date and date("%m-%d %H:%M:%S") or "", where = where, err = err, n = 1 })
            while #db.errors > 10 do table.remove(db.errors, 1) end
            SPP.print("error (saved for Claude, type /reload to save it): " .. first)
        end
    end
    local fr = UI.frame
    if fr and fr.info then pcall(fr.info.SetText, fr.info, "|cffff5555Error: " .. first .. "|r") end
end

local renderNow
function UI.render()
    local ok, err = xpcall(renderNow, withStack)
    if not ok then UI.saveError("render", err) end
end

function renderNow()
    local fr = UI.frame
    if not fr or not fr:IsShown() then return end
    fr.info:SetText(UI.prices and UI.infoText(UI.prices) or "")
    local list
    if UI.message then
        list = { { kind = "text", cells = { "|cffff5555" .. UI.message .. "|r" } } }
    elseif not UI.content then
        list = { { kind = "text", cells = { "Planning..." } } }
    else
        list = UI.content[UI.db.tab] or {}
        if UI.planning then
            list = { { kind = "small", cells = { "|cffaaaaaaPlanning...|r" } }, unpack(list) }
        end
    end
    for _, t in ipairs(fr.tabs) do t:SetOn(t.key == UI.db.tab) end
    UI.liveSkill = UI.done and SPP.Craft and SPP.Craft.skill(SPP_DATA.profs[UI.done.inp.pid].name) or nil
    UI.paintRecalc()
    local child = fr.child
    local y = 0
    for i, row in ipairs(list) do
        local f = rows[i]
        if not f then f = newRow(child); rows[i] = f end
        local h = layoutRow(f, row, i)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -y)
        f:Show()
        y = y + h + GAP
    end
    for i = #list + 1, #rows do rows[i]:Hide() end
    child:SetHeight(max(y, 1))
    updateBar(fr, y)
    if fr.title then fr.title:SetText("Smart Profession Planner" ..
        (UI.content and UI.content.title and ("|cffaaaaaa  -  " .. UI.content.title .. "|r") or "")) end
end

-- ---------------------------------------------------------------- actions

function UI.setRank(name, checked)
    local pid = UI.done and UI.done.inp.pid
    if not pid or not name then return end
    UI.db.ranks[pid] = UI.db.ranks[pid] or {}
    UI.db.ranks[pid][name] = checked or nil
    UI.buildContent()
    UI.render()
end

function UI.auctionatorList()
    local api = auctionator()
    if not api or not api.CreateShoppingList then UI.note = "Auctionator isn't loaded."; UI.render(); return end
    local job = UI.done
    if not job or job.res.error then return end
    local strings = {}
    local prof = SPP_DATA.profs[job.inp.pid].name
    local live = SPP.Craft and SPP.Craft.skill and SPP.Craft.skill(prof)
    local ok0, rem, remIds = pcall(C.remaining, SPP_DATA, job.prices, job.inp.pid, job.o, job.res, live,
                                   function(id) return (UI.itemCount(id)) or 0 end)
    if not ok0 then rem, remIds = nil, nil end
    for _, t in ipairs(C.shoppingTerms(SPP_DATA, job.res, UI.itemCount, UI.recipeKnown, rem, remIds)) do
        local ok, s = pcall(api.ConvertToSearchString, CALLER, t)
        if ok and s then strings[#strings + 1] = s end
    end
    local name = "SPP " .. SPP_DATA.profs[job.inp.pid].name .. " " .. job.inp.start .. "-" .. job.inp.target
    local ok, err = pcall(api.CreateShoppingList, CALLER, name, strings)
    UI.note = ok and ("Auctionator list \"" .. name .. "\" made with " .. #strings ..
        " items: see Auctionator's Shopping tab.") or ("Could not make the Auctionator list: " .. tostring(err))
    UI.render()
end

function UI.action(key)
    if not key then return end
    if key == "auclist" then return UI.auctionatorList() end
    local cd = key:match("^toggle:(.+)$")
    if cd then
        UI.db.cdOpen[cd] = not UI.db.cdOpen[cd] or nil
        UI.buildContent()
        UI.render()
    end
end

-- The character's skill in the chosen profession
function UI.mySkill()
    local fr = UI.frame
    local pid = fr.pid
    local want = SPP_DATA.profs[pid].name
    if not (GetProfessions and GetProfessionInfo) then
        UI.note = "This game version can't tell the addon your skill."
        UI.render()
        return
    end
    local ids = { GetProfessions() }
    for i = 1, 6 do
        local idx = ids[i]
        if idx then
            local name, _, level = GetProfessionInfo(idx)
            if name == want then
                local start = min(299, level or 1)
                fr.start:SetText(tostring(start))
                local target = tonumber(fr.target:GetText())
                if not target or target <= start then fr.target:SetText(tostring(defaultTarget(pid, start))) end
                UI.note = "Current skill set to " .. start .. ". Press Recalculate to plan from it."
                UI.render()
                return
            end
        end
    end
    UI.note = "You haven't learned " .. want .. " on this character."
    UI.render()
end

-- ---------------------------------------------------------------- the Recalculate button

function UI.paintRecalc()
    local rb = UI.frame and UI.frame.recalc
    if not rb then return end
    local reason = (not (UI.job or UI.pendingAt)) and UI.stale() or nil
    if UI.job or UI.pendingAt then
        rb.label:SetText("Calculating...")
        rb.label:SetTextColor(0.8, 0.8, 0.8)
        rb.sub:SetText("")
    elseif reason then
        rb.label:SetText("RECALCULATE")
        rb.label:SetTextColor(1, 1, 1)
        rb.sub:SetText(reason)
    else
        rb.label:SetText("Plan up to date")
        rb.label:SetTextColor(0.55, 0.55, 0.55)
        local at = UI.db.plan and UI.db.plan.at
        rb.sub:SetText(at and date and ("|cff888888made " .. date("%b %d, %H:%M", at) .. "|r") or "")
    end
    rb.flashing = reason and true or false
    if reason then
        rb.bg:SetColorTexture(0.35, 0.14, 0, 1)
        rb.glow:Show()
    else
        rb.bg:SetColorTexture(unpack(COL.btn))
        rb.glow:Hide()
    end
end
-- ---------------------------------------------------------------- the frame

local function label(parent, text, font)
    local fs = parent:CreateFontString(nil, "ARTWORK", font or "GameFontHighlightSmall")
    fs:SetText(text)
    if not font then fs:SetTextColor(0.72, 0.72, 0.72) end
    return fs
end

-- Put f just right of prev (same middle line), or at x, y in the window when prev is nil
local function place(f, prev, gap, x, y)
    f:ClearAllPoints()
    if prev then f:SetPoint("LEFT", prev, "RIGHT", gap or 6, 0)
    else f:SetPoint("TOPLEFT", UI.frame, "TOPLEFT", x, y) end
    return f
end

local function editBox(parent, w, numeric)
    local e = CreateFrame("EditBox", nil, parent)
    e:SetSize(w, 18)
    e:SetAutoFocus(false)
    e:SetMaxLetters(5)
    e:SetFontObject(GameFontHighlightSmall)
    e:SetJustifyH("CENTER")
    e:SetTextInsets(3, 3, 0, 0)
    local bg = e:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(unpack(COL.input))
    addBorder(e, COL.edge)
    if numeric and e.SetNumeric then e:SetNumeric(true) end
    e:SetScript("OnTextChanged", function(_, user) if user then UI.note = nil; UI.paintRecalc() end end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return e
end

-- A flat button sized to its text
local function textButton(parent, text, onClick, minW)
    local b = flatButton(parent, text, 60, 20, onClick)
    b:SetWidth(max(minW or 0, b:textWidth() + 16))
    return b
end

function UI.readInputs()
    local fr = UI.frame
    local src = { trainer = fr.srcTrainer:GetChecked() and true or false, ah = fr.srcAh:GetChecked() and true or false,
                  vendor = fr.srcVendor:GetChecked() and true or false }
    local lvl = tonumber(fr.lvl:GetText() or "")
    return { pid = fr.pid, start = tonumber(fr.start:GetText() or ""), target = tonumber(fr.target:GetText() or ""),
             succ = tonumber(fr.succ:GetText() or ""), wo = tonumber(fr.wo:GetText() or "") or 0,
             lvl = lvl, lvlCleared = (lvl == nil), src = src }
end

function UI.saveInputs(inp)
    local lvl = inp.lvl                      -- false = you cleared the box (no level warnings); nil = never set
    if inp.lvlCleared then lvl = false end
    UI.db.last = { pid = inp.pid, start = inp.start, target = inp.target, succ = inp.succ, wo = inp.wo,
                   lvl = lvl, src = inp.src }
end

local function setQuick(fr)
    for _, b in ipairs(fr.quick) do b:Hide() end
    local list = {}
    for _, c in ipairs(SPP_DATA.cooldowns) do
        if c[1] == fr.pid then list[#list + 1] = { c[2], "To " .. c[2] .. " (" .. c[3] .. ")" } end
    end
    list[#list + 1] = { 300, "To 300" }
    local prev = fr.useSkill
    for i, q in ipairs(list) do
        local b = fr.quick[i]
        if not b then
            b = flatButton(fr, "", 60, 20, function(self) fr.target:SetText(tostring(self.t)); UI.paintRecalc() end)
            fr.quick[i] = b
        end
        b.t = q[1]
        b:SetText(q[2])
        b:SetWidth(b:textWidth() + 16)
        place(b, prev, i == 1 and 10 or 2)
        b:Show()
        prev = b
    end
end

local function selectProf(fr, pid)
    fr.pid = pid
    for _, b in ipairs(fr.profBtns) do b:SetOn(b.pid == pid) end
    setQuick(fr)
end

local function hline(fr, y)
    local t = fr:CreateTexture(nil, "BORDER")
    t:SetColorTexture(unpack(COL.line))
    t:SetHeight(1)
    t:SetPoint("TOPLEFT", fr, "TOPLEFT", 1, y)
    t:SetPoint("TOPRIGHT", fr, "TOPRIGHT", -1, y)
    return t
end

local function build()
    local fr = CreateFrame("Frame", "SPPPlannerFrame", UIParent)
    fr:Hide()        -- a new frame starts shown: hide it so UI.toggle's Show runs OnShow, which starts the plan
    UI.frame = fr
    fr:SetSize(FRAME_W, FRAME_H)
    local pos = UI.db.pos
    if pos and pos[1] then
        fr:SetPoint(pos[1], UIParent, pos[2] or pos[1], pos[3] or 0, pos[4] or 0)
    else
        fr:SetPoint("CENTER")
    end
    fr:SetFrameStrata("HIGH")
    fr:SetToplevel(true)
    fr:SetClampedToScreen(true)
    fr:SetMovable(true)
    fr:EnableMouse(true)
    fr:RegisterForDrag("LeftButton")
    fr:SetScript("OnDragStart", function(self) if not inCombat() then self:StartMoving() end end)
    fr:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        UI.db.pos = { p, rp, x, y }
    end)
    local bg = fr:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(unpack(COL.bg))
    addBorder(fr, COL.edge)
    tinsert(UISpecialFrames, "SPPPlannerFrame")       -- Escape closes it, except in a fight (see below)
    -- In a fight Escape would try to hide the protected window and the game would block it: take it off the
    -- Escape list until the fight ends.
    local cw = CreateFrame("Frame")
    pcall(cw.RegisterEvent, cw, "PLAYER_REGEN_DISABLED")
    pcall(cw.RegisterEvent, cw, "PLAYER_REGEN_ENABLED")
    cw:SetScript("OnEvent", function(_, event)
        for i = #UISpecialFrames, 1, -1 do
            if UISpecialFrames[i] == "SPPPlannerFrame" then table.remove(UISpecialFrames, i) end
        end
        if event == "PLAYER_REGEN_ENABLED" then tinsert(UISpecialFrames, "SPPPlannerFrame") end
    end)

    -- title bar
    local bar = fr:CreateTexture(nil, "BACKGROUND", nil, 1)
    bar:SetColorTexture(unpack(COL.bar))
    bar:SetPoint("TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", -1, -1)
    bar:SetHeight(TITLE_H)
    hline(fr, -TITLE_H - 1)
    -- progress on the step you are on fills the title bar; a timer shows while All is crafting (John, Dec 13, 2026)
    fr.fill = fr:CreateTexture(nil, "BACKGROUND", nil, 2)
    -- vivid orange-gold, with a bright strip along the bottom and a bright leading edge (John, Dec 14, 2026: "more
    -- vibrant and obvious"); the title and progress text are white so they read on top of it
    fr.fill:SetColorTexture(1.0, 0.62, 0.0, 0.9)
    fr.fill:SetPoint("TOPLEFT", 1, -1)
    fr.fill:SetHeight(TITLE_H)
    fr.fill:Hide()
    -- the thin strip along the bottom is the craft being made: it fills fully for every craft, so 8 crafts fill
    -- it 8 times (John, Dec 14, 2026); a dark track shows behind it while a batch runs
    fr.stripTrack = fr:CreateTexture(nil, "BACKGROUND", nil, 3)
    fr.stripTrack:SetColorTexture(0.25, 0.14, 0.0, 0.9)
    fr.stripTrack:SetPoint("BOTTOMLEFT", fr, "TOPLEFT", 1, -TITLE_H - 1)
    fr.stripTrack:SetPoint("BOTTOMRIGHT", fr, "TOPRIGHT", -1, -TITLE_H - 1)
    fr.stripTrack:SetHeight(4)
    fr.stripTrack:Hide()
    fr.fillStrip = fr:CreateTexture(nil, "BACKGROUND", nil, 4)
    fr.fillStrip:SetColorTexture(1.0, 0.95, 0.5, 1)
    fr.fillStrip:SetPoint("BOTTOMLEFT", fr, "TOPLEFT", 1, -TITLE_H - 1)
    fr.fillStrip:SetHeight(4)
    fr.fillStrip:Hide()
    fr.fillEdge = fr:CreateTexture(nil, "BACKGROUND", nil, 3)
    fr.fillEdge:SetColorTexture(1, 1, 0.85, 1)
    fr.fillEdge:SetPoint("TOPRIGHT", fr.fill, "TOPRIGHT", 0, 0)
    fr.fillEdge:SetPoint("BOTTOMRIGHT", fr.fill, "BOTTOMRIGHT", 0, 0)
    fr.fillEdge:SetWidth(2)
    fr.fillEdge:Hide()
    fr.title = label(fr, "Smart Profession Planner", "GameFontNormal")
    fr.title:SetTextColor(1, 1, 1)
    fr.title:SetPoint("LEFT", fr, "TOPLEFT", 10, -TITLE_H / 2 - 1)
    fr.prog = label(fr, "", "GameFontHighlightSmall")
    fr.prog:SetPoint("RIGHT", fr, "TOPRIGHT", -32, -TITLE_H / 2 - 1)
    local close = flatButton(fr, "x", 20, 18, function() if not inCombat() then fr:Hide() end end)
    close:SetPoint("TOPRIGHT", fr, "TOPRIGHT", -4, -4)

    -- row 1: professions and the cooldown "?"
    local y1, y2, y3 = -TITLE_H - 8, -TITLE_H - 34, -TITLE_H - 60
    fr.profBtns = {}
    local prev
    for _, pid in ipairs(PROFS) do
        if SPP_DATA.profs[pid] then
            local b = textButton(fr, SPP_DATA.profs[pid].name, function(self)
                selectProf(fr, self.pid)
                fr.target:SetText(tostring(defaultTarget(self.pid, tonumber(fr.start:GetText()) or 1)))
                UI.note = nil
                UI.paintRecalc()
            end, 70)
            b.pid = pid
            place(b, prev, 2, 10, y1)
            fr.profBtns[#fr.profBtns + 1] = b
            prev = b
        end
    end
    local q = flatButton(fr, "|cffffd100?|r", 20, 20)
    place(q, prev, 8)
    q:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local ok, lines = pcall(C.cdTip, SPP_DATA, UI.prices or UI.makePrices())
        if ok then
            for _, l in ipairs(lines) do GameTooltip:AddLine(l[1], l[2], l[3], l[4], true) end
        else
            GameTooltip:AddLine("Could not work out cooldown profits.", 1, 0.3, 0.3)
        end
        GameTooltip:Show()
    end)
    q:HookScript("OnLeave", function() GameTooltip:Hide() end)

    -- the Recalculate button (top right): dim while the plan is up to date, flashing orange when it isn't
    local rb = CreateFrame("Button", nil, fr)
    rb:SetSize(160, 46)
    rb:SetPoint("TOPRIGHT", fr, "TOPRIGHT", -10, -TITLE_H - 8)
    rb.bg = rb:CreateTexture(nil, "BACKGROUND")
    rb.bg:SetAllPoints()
    rb.glow = rb:CreateTexture(nil, "BACKGROUND", nil, 1)
    rb.glow:SetAllPoints()
    rb.glow:SetColorTexture(1, 0.45, 0, 1)
    addBorder(rb, COL.edge)
    rb.label = rb:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    rb.label:SetPoint("CENTER", rb, "CENTER", 0, 7)
    rb.sub = rb:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    rb.sub:SetPoint("CENTER", rb, "CENTER", 0, -9)
    rb.sub:SetWidth(152)
    rb.flashing = false
    rb:SetScript("OnClick", function()
        if UI.job then return end
        UI.note = nil
        UI.replan(true)
        UI.paintRecalc()
    end)
    fr.recalc = rb

    -- row 2: skills and quick buttons
    local l = place(label(fr, "Current skill"), nil, nil, 12, y2 - 3)
    fr.start = place(editBox(fr, 34, true), l, 6)
    l = place(label(fr, "Target skill"), fr.start, 14)
    fr.target = place(editBox(fr, 34, true), l, 6)
    fr.useSkill = place(textButton(fr, "Use my skill", function() UI.mySkill() end), fr.target, 10)
    fr.quick = {}

    -- row 3: options and recipe sources
    l = place(label(fr, "Success chance per step (%)"), nil, nil, 12, y3 - 3)
    fr.succ = place(editBox(fr, 32, false), l, 6)
    l = place(label(fr, "Working Overtime ranks"), fr.succ, 14)
    fr.wo = place(editBox(fr, 22, true), l, 6)
    l = place(label(fr, "Character level"), fr.wo, 14)
    fr.lvl = place(editBox(fr, 28, true), l, 6)
    l = place(label(fr, "Recipes from:"), fr.lvl, 18)
    local replan = function() UI.paintRecalc() end
    fr.srcTrainer = place(check(fr, "Standard trainer", replan), l, 8)
    fr.srcAh = place(check(fr, "Auction house", replan), fr.srcTrainer.label, 12)
    fr.srcVendor = place(check(fr, "Vendor", replan), fr.srcAh.label, 12)
    hline(fr, CRAFT_Y + 6)

    -- the big green Craft button (John, Dec 13, 2026): one button for what to make next, in place of the buttons on
    -- each row. A secure button: with the profession window closed, a click opens it (then press again).
    local cb = CreateFrame("Button", "SPPCraftButton", fr, "SecureActionButtonTemplate")
    cb:SetSize(300, 34)
    cb:SetPoint("TOPLEFT", fr, "TOPLEFT", 12, CRAFT_Y - 2)
    cb.bg = cb:CreateTexture(nil, "BACKGROUND")
    cb.bg:SetAllPoints()
    addBorder(cb, { 0.55, 1, 0.55, 1 })
    cb.label = cb:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    cb.label:SetPoint("CENTER")
    cb.label:SetWidth(290)
    cb.label:SetTextColor(1, 1, 1)
    cb.paint = function(self)
        if not self.craft or self.blocked then self.bg:SetColorTexture(0.18, 0.22, 0.18, 1)
        elseif self.over then self.bg:SetColorTexture(0.25, 0.95, 0.3, 1)
        else self.bg:SetColorTexture(0.10, 0.75, 0.18, 1) end
    end
    cb:RegisterForClicks("AnyUp", "AnyDown")          -- the secure part acts on one of them (ActionButtonUseKeyDown)
    cb:SetScript("PostClick", function(self, _, down) SPP.Craft.click(self, true, down) end)
    cb:SetScript("OnEnter", function(self)
        self.over = true
        self:paint()
        local c = self.craft
        if not c then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        if c.mats then
            GameTooltip:AddLine("Make the " .. c.name .. " the rest of the plan still needs", 1, 1, 1, true)
            GameTooltip:AddLine(c.n .. " more (it needs " .. c.need .. "), as many as your materials allow.",
                0.7, 0.7, 0.7, true)
        else
            GameTooltip:AddLine("Craft " .. c.name .. " as many times as your materials allow", 1, 1, 1, true)
            GameTooltip:AddLine("Up to " .. c.n .. " (this step's Buy for). Stops by itself when your skill reaches " ..
                c.b .. "; one more craft may finish after that. At your rank's cap (75/75 and so on) it stops one " ..
                "point short instead, so no craft is wasted, and from there each press makes 1.",
                0.7, 0.7, 0.7, true)
        end
        GameTooltip:AddLine("If your profession window is closed, this opens it; then press again.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    cb:SetScript("OnLeave", function(self) self.over = false; self:paint(); GameTooltip:Hide() end)
    cb.craft, cb.over = false, false
    SPP.Craft.buttons[#SPP.Craft.buttons + 1] = cb
    fr.craftBtn = cb
    fr.craftInfo = label(fr, "", "GameFontHighlight")
    fr.craftInfo:SetPoint("LEFT", cb, "RIGHT", 14, 0)
    fr.craftInfo:SetWidth(FRAME_W - 340)
    fr.craftInfo:SetJustifyH("LEFT")
    UI.paintCraft()
    hline(fr, -TOP_H + 6)

    -- tabs down the left, on a slightly lighter strip
    local side = fr:CreateTexture(nil, "BACKGROUND", nil, 1)
    side:SetColorTexture(unpack(COL.side))
    side:SetPoint("TOPLEFT", fr, "TOPLEFT", 1, -TOP_H + 5)
    side:SetPoint("BOTTOMLEFT", fr, "BOTTOMLEFT", 1, FOOT_H)
    side:SetWidth(TAB_W)
    fr.tabs = {}
    for i, t in ipairs(C.TABS) do
        local b = flatButton(fr, t.label, TAB_W - 8, 22, function(self)
            UI.db.tab = self.key
            UI.scrollTo(0)
            UI.render()
        end, "tab")
        b:SetPoint("TOPLEFT", fr, "TOPLEFT", 5, -TOP_H - (i - 1) * 23)
        b.key = t.key
        fr.tabs[#fr.tabs + 1] = b
    end

    -- the scrolling area, with a thin scroll bar and the mouse wheel
    local sc = CreateFrame("ScrollFrame", nil, fr)
    sc:SetPoint("TOPLEFT", fr, "TOPLEFT", TAB_W + 10, -TOP_H)
    sc:SetPoint("BOTTOMRIGHT", fr, "BOTTOMRIGHT", -16, FOOT_H + 4)
    local child = CreateFrame("Frame", nil, sc)
    child:SetSize(C.WIDTH, 1)
    sc:SetScrollChild(child)
    sc:EnableMouseWheel(true)
    sc:SetScript("OnMouseWheel", function(self, delta) UI.scrollTo((self:GetVerticalScroll() or 0) - delta * 48) end)
    fr.scroll, fr.child = sc, child
    local sb = CreateFrame("Slider", nil, fr)
    sb.busy = false
    sb:SetOrientation("VERTICAL")
    sb:SetWidth(5)
    sb:SetPoint("TOPRIGHT", fr, "TOPRIGHT", -6, -TOP_H)
    sb:SetPoint("BOTTOMRIGHT", fr, "BOTTOMRIGHT", -6, FOOT_H + 4)
    local track = sb:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints()
    track:SetColorTexture(1, 1, 1, 0.04)
    fr.thumb = sb:CreateTexture(nil, "OVERLAY")
    fr.thumb:SetColorTexture(0.5, 0.5, 0.55, 0.9)
    fr.thumb:SetSize(5, 40)
    sb:SetThumbTexture(fr.thumb)
    sb:SetMinMaxValues(0, 0)
    sb:SetValue(0)
    sb:EnableMouse(true)
    sb:SetScript("OnValueChanged", function(self, v) if not self.busy then sc:SetVerticalScroll(v) end end)
    fr.bar = sb

    -- footer: where the prices come from, and warnings
    local foot = hline(fr, 0)
    foot:ClearAllPoints()
    foot:SetPoint("BOTTOMLEFT", fr, "BOTTOMLEFT", 1, FOOT_H)
    foot:SetPoint("BOTTOMRIGHT", fr, "BOTTOMRIGHT", -1, FOOT_H)
    fr.info = fr:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    fr.info:SetPoint("BOTTOMLEFT", fr, "BOTTOMLEFT", 10, 6)
    fr.info:SetWidth(FRAME_W - 20)
    fr.info:SetHeight(FOOT_H - 10)
    fr.info:SetJustifyH("LEFT")
    fr.info:SetJustifyV("MIDDLE")
    fr.info:SetTextColor(0.72, 0.72, 0.72)

    -- fill in the last inputs
    local inp = UI.inputs()
    selectProf(fr, inp.pid)
    fr.start:SetText(tostring(inp.start))
    fr.target:SetText(tostring(inp.target))
    fr.succ:SetText(tostring(inp.succ))
    fr.wo:SetText(tostring(inp.wo))
    fr.lvl:SetText(inp.lvl and tostring(inp.lvl) or "")
    setCheck(fr.srcTrainer, inp.src.trainer)
    setCheck(fr.srcAh, inp.src.ah)
    setCheck(fr.srcVendor, inp.src.vendor)
    fr:SetScript("OnHide", function()
        if SPP.Craft and SPP.Craft.coverProf then pcall(SPP.Craft.coverProf, false) end   -- put the profession window back and close it
    end)
    fr:SetScript("OnShow", function()
        if SPP.Craft and SPP.Craft.coverProf then pcall(SPP.Craft.coverProf, true) end    -- it stays open, unseen
        UI.hookAuctionator()
        if UI.done and not UI.job then UI.bagsAt = GetTime() end      -- recount bags and skill now
        if not UI.done and not UI.job and not UI.pendingAt then UI.restore() else UI.checkNew(true) end
    end)
    return fr
end


function UI.toggle()
    if inCombat() then
        SPP.print("the planner window can't open or close during a fight (the game protects its Craft button). " ..
            "Try again after the fight.")
        return
    end
    if not SPP_DATA then
        SPP.print("recipe data missing (planner\\Data.lua). On the PC run: py forever_prof_planner.py --addon-data")
        return
    end
    local opening = not (UI.frame and UI.frame:IsShown())
    if not UI.frame then
        build()
        UI.frame:Show()
    elseif UI.frame:IsShown() then UI.frame:Hide()
    else UI.frame:Show() end
    -- the profession's own window opens too, behind the planner (John, Dec 14, 2026)
    if opening and SPP.Craft and SPP.Craft.openProfession then
        local pid = UI.done and UI.done.inp and UI.done.inp.pid or UI.inputs().pid
        local p = SPP_DATA.profs[pid]
        if p then pcall(SPP.Craft.openProfession, p.name) end
    end
end

SPP.cmds["show"] = function() UI.toggle() end

-- /spp dump: a fresh plan for the inputs from today's live prices, without the items you have, written to the
-- saved file for checking against the Python planner (it is not the window's saved plan)
SPP.cmds["dump"] = function()
    if not SPP_DATA then SPP.print("recipe data missing."); return end
    local inp = UI.frame and UI.readInputs() or UI.inputs()
    if not valid(inp) then SPP.print("enter a current and target skill first."); return end
    local o = options(inp)
    local prices = UI.makePrices()
    local t0 = debugprofilestop()
    local res = SPP.Planner.run(SPP_DATA, prices, inp.pid, inp.start, inp.target, o)
    local d = { t = time(), ms = floor(debugprofilestop() - t0), pid = inp.pid, start = inp.start,
                target = inp.target, conf = o.conf, wo = o.wo, charLevel = o.charLevel, src = o.src,
                prices = prices:dataTime(), counts = prices.counts, error = res.error }
    if not res.error then
        d.p90, d.exp, d.resale = res.p90.total, res.exp.total, res.resale
        d.learnCost, d.toolsCost, d.routeChance = res.learnCost, res.toolsCost, res.routeChance
        d.steps = {}
        for i, s in ipairs(res.steps) do
            d.steps[i] = string.format("%d|%s|%d|%d|%.1f|%d|%.0f", s.r.id, s.r.name, s.a, s.b, s.exp, s.n90, s.unitCost)
        end
        d.lines = {}
        for i, L in ipairs(res.p90.lines) do
            d.lines[i] = string.format("%d|%d|%.0f|%s|%.0f", L.item, L.qty, L.price, L.src, L.cost)
        end
    end
    UI.db.dump = d
    SPP.print(string.format("plan saved for checking (%s %d to %d, %d ms). Type /reload to write it to the file.",
        SPP_DATA.profs[inp.pid].name, inp.start, inp.target, d.ms))
end
