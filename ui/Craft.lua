-- Smart Profession Planner, ui\Craft.lua
-- Crafting from the craft list: the big green Craft button at the top of the planner window.
--
-- The button is a secure action button (the game's own button type that may cast spells), as Forever's own addons
-- use. While the profession's window is closed, a button casts the profession (for example "Tailoring"), which opens
-- the window; then you press again (only a click can craft: the game blocks an addon crafting by itself). While the
-- window is open, the button crafts at once with C_TradeSkillUI.CraftRecipe. Attributes can't change in combat, so the buttons are set up again after it.
-- Every try is logged in SmartProfessionPlannerDB.craftLog (last 20), so Claude can read what happened after /reload,
-- and every message also shows in the middle of the screen.

local ADDON, SPP = ...

local K = {}
SPP.Craft = K

local min = math.min
K.batch = nil     -- the running "All": { id, prof, b, name, left, total, stopAt, mats }
K.openName = nil  -- name of the profession whose window is open (true = open, name unknown), nil = closed
K.queued = nil    -- a craft waiting for the window to open: { c, all, prof, untilT }
K.buttons = {}    -- every Craft button
K.timing = {}     -- how long a craft takes: { id, last = time of the last one, spc = seconds per craft, cast }

local function api() return C_TradeSkillUI end

local function stamp()
    if date then return date("%m-%d %H:%M:%S") end
    return tostring(time and time() or 0)
end

function K.log(msg)
    local db = SPP.UI and SPP.UI.db
    if not db then return end
    db.craftLog = db.craftLog or {}
    table.insert(db.craftLog, stamp() .. " " .. msg)
    while #db.craftLog > 20 do table.remove(db.craftLog, 1) end
end

-- Sounds (John, Dec 13, 2026): a happy one when you finish the step you are on, a "failed" one when crafting goes
-- wrong (no materials, a stop with crafts left, the last try of a step gave no skill point, a refusal). The game's
-- named sounds if it has them, else their usual numbers (Guess for Forever: the log says which were used).
local SOUNDS = { good = { "IG_QUEST_LIST_COMPLETE", 878 }, bad = { "IG_QUEST_FAILED", 847 } }
function K.sound(kind)
    local s = SOUNDS[kind]
    if not (s and PlaySound) then return end
    local id = (SOUNDKIT and SOUNDKIT[s[1]]) or s[2]
    local ok = pcall(PlaySound, id, "Master")
    K.log("sound " .. kind .. " " .. tostring(id) .. (ok and "" or " failed"))
end

local say
local function fail(msg)
    K.sound("bad")
    return say(msg)
end

function say(msg)
    K.log("said: " .. msg)
    local UI = SPP.UI
    if UI then
        UI.note = msg
        UI.render()
    end
    if UIErrorsFrame and UIErrorsFrame.AddMessage then UIErrorsFrame:AddMessage(msg, 1, 0.82, 0) end
    return msg
end

-- Your skill, the profession's skill line and the most skill your rank allows (75, 150, 225 or 300), by the
-- profession's name; nil if you don't have it
function K.skill(profName)
    if not (GetProfessions and GetProfessionInfo) then return nil end
    local ids = { GetProfessions() }
    for i = 1, 6 do
        local idx = ids[i]
        if idx then
            local name, _, level, max, _, _, line = GetProfessionInfo(idx)
            if name == profName then return level, line, tonumber(max) end
        end
    end
    return nil
end

-- At your rank's cap (for example 75/75) below the step's end: crafting gains no skill until you train.
-- Returns the message to show, or nil.
function K.capped(profName, skill, max, b)
    if not (max and max > 0 and skill >= max and skill < b) then return nil end
    local rank
    for pid, p in pairs(SPP_DATA and SPP_DATA.profs or {}) do
        if p.name == profName then
            for _, R in ipairs(SPP_DATA.ranks and SPP_DATA.ranks[pid] or {}) do
                if R.cap == max then rank = R.name end
            end
        end
    end
    return "You're at " .. skill .. "/" .. max .. " " .. profName .. ", the most you can reach without training. " ..
        "Get " .. (rank and (rank .. " " .. profName) or "the next rank") .. " from a " .. profName .. " trainer, " ..
        "then craft again."
end

-- Levels left before the rank cap or the step's end, whichever comes first
function K.room(skill, max, b)
    local stop = b
    if max and max < stop then stop = max end
    return stop - skill
end

-- Seconds one craft of a recipe takes (measured between crafts, else its cast time plus a little), or nil
function K.secsPerCraft(id)
    local t = K.timing
    if t.id == id and t.spc then return t.spc end
    if t.cast then return t.cast + 0.5 end
    return nil
end

-- Seconds left for a number of crafts, counting down since the last one finished
function K.timeLeft(id, crafts)
    local spc = K.secsPerCraft(id)
    if not spc then return nil end
    local since = (K.timing.id == id and K.timing.last) and (GetTime() - K.timing.last) or 0
    if since > spc then since = spc end
    local s = crafts * spc - since
    return (s > 0) and s or 0
end

-- Is the profession's window open?
function K.isOpen(profName)
    return K.openName == true or (K.openName ~= nil and K.openName == profName)
end

-- How many crafts of a recipe the materials in your BAGS allow (the game only crafts from bags, but its own
-- "numAvailable" can count the bank too: John's Azure Silk Hoods stopped at 10 of 20, Dec 14, 2026).
-- Returns crafts, the name of the material that runs out first, how many of it are elsewhere (bank, mail), how many
-- of it one craft uses, and how many you have in your bags.
function K.bagCapacity(id)
    local D = _G.SPP_DATA
    if not (D and D.profs and GetItemCount) then return nil end
    local rec
    for _, prof in pairs(D.profs) do
        for _, r in ipairs(prof.recipes) do
            if r[1] == id then rec = r; break end
        end
        if rec then break end
    end
    if not rec then return nil end
    local best, what, elsewhere, per, got
    for _, g in ipairs(rec[9]) do
        local ok, have = pcall(GetItemCount, g[1], false)
        have = ok and tonumber(have) or nil
        if have and g[2] > 0 then
            local can = math.floor(have / g[2])
            if not best or can < best then
                best, per, got = can, g[2], have
                local it = D.items and D.items[g[1]]
                what = (it and it[1]) or ("item " .. g[1])
                local okAll, all = pcall(GetItemCount, g[1], true)
                elsewhere = okAll and tonumber(all) and math.max(0, tonumber(all) - have) or 0
            end
        end
    end
    return best, what, elsewhere, per, got
end

-- Has this character NOT learned the recipe? Only known while that profession's window is open (else false).
-- The game's spell book says so too (a recipe's id is its spell id): after you learn a recipe, the profession window's
-- own "learned" can lag behind or be wrong (John learned Formal White Shirt and the button still asked for it, Dec 14).
function K.knowsSpell(id)
    for _, name in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
        local f = _G[name]
        if type(f) == "function" then
            local ok, v = pcall(f, id)
            if ok and v then return true end
        end
    end
    return false
end

-- Open the profession's own window next to the planner (John, Dec 14, 2026). Tries the game's own call; it may be
-- refused (protected), then you open it with the Craft button or the profession as usual. Returns true if tried.
function K.openProfession(profName)
    if (InCombatLockdown and InCombatLockdown()) or not profName or K.isOpen(profName) then return false end
    local T = api()
    local _, line = K.skill(profName)
    if not (T and T.OpenTradeSkill and line) then return false end
    local ok, err = pcall(T.OpenTradeSkill, line)
    K.log("open " .. profName .. " window with the planner: " .. tostring(ok) .. " " .. tostring(err))
    return ok
end

function K.notLearned(id)
    local T = api()
    if not (T and T.GetRecipeInfo) then return false end
    -- the recipe list needs a moment after the window opens; before then the game says "not learned" for
    -- everything (John, Dec 14, 2026: the button said so right after opening the window)
    if K.shownAt and GetTime() - K.shownAt < 1.5 then return false end
    local UI0 = SPP.UI
    local d = UI0 and UI0.db and UI0.db.known and UI0.db.known[UI0.charKey and UI0.charKey() or ""]
    if d and d[id] then return false end
    local ok, info = pcall(T.GetRecipeInfo, id)
    if not (ok and type(info) == "table" and info.learned == false) then return false end
    if K.knowsSpell(id) then return false end
    local UI = SPP.UI
    if UI and UI.db then      -- remember what the game said, to see why a recipe is thought unlearned
        UI.db.notLearnedSeen = UI.db.notLearnedSeen or {}
        if not UI.db.notLearnedSeen[id] then
            local keys = {}
            for k, v in pairs(info) do keys[#keys + 1] = tostring(k) .. "=" .. tostring(v) end
            table.sort(keys)
            UI.db.notLearnedSeen[id] = table.concat(keys, " ")
        end
    end
    return true
end

-- "Get 20 more Blue Dye ... when the bags can't make `crafts` of a recipe, else nil (John, Dec 14, 2026)
function K.needText(id, crafts)
    local can, what, elsewhere, per, got = K.bagCapacity(id)
    if not (can and per) or can >= crafts then return nil, can end
    local want = per * math.max(1, crafts)
    local text = "Get " .. (want - got) .. " more " .. what .. " (you have " .. got .. " in your bags, " .. want ..
        " needed for " .. crafts .. " craft" .. (crafts == 1 and "" or "s") .. ")"
    if (elsewhere or 0) > 0 then text = text .. ". " .. elsewhere .. " more are in your bank or mail" end
    return text, can
end

-- c = a craft list step { id, name, a, b, n }; all = craft as many as you can (up to n, stopping at skill b).
-- c.mats = a "Make first" row: materials for the steps still to come ({ id, name, n = how many still to make, need }); no
-- skill limits, and "All" makes only what is missing.
-- Returns true when the craft was sent to the game.
function K.craft(c, all, profName)
    local T = api()
    if not (T and T.CraftRecipe) then
        K.log("no C_TradeSkillUI.CraftRecipe")
        fail("This game version doesn't let addons craft. Craft " .. c.name .. " in your profession window.")
        return false
    end
    local skill, _, max = K.skill(profName)
    if not skill then
        say("You haven't learned " .. profName .. " on this character.")
        return false
    end
    if all and not c.mats and skill >= c.b then
        fail("Your " .. profName .. " skill is " .. skill .. ", past the end of this step (" .. c.b ..
            "). Use the step you're on (the gold row).")
        return false
    end
    local cap = (not c.mats) and K.capped(profName, skill, max, c.b)
    if cap then
        fail(cap)
        return false
    end
    if not K.isOpen(profName) then
        say("Open your " .. profName .. " window first, then press the button again.")
        return false
    end
    local info
    if T.GetRecipeInfo then
        local ok, i = pcall(T.GetRecipeInfo, c.id)
        if ok and type(i) == "table" then info = i end
    end
    if not info then
        K.log(string.format("craft %d %s: no recipe info (window: %s)", c.id, c.name, tostring(K.openName)))
        say("Your " .. profName .. " window isn't ready yet. Press the button again in a moment.")
        return false
    end
    if info.learned == false then
        K.log(string.format("craft %d %s: not learned", c.id, c.name))
        fail("You haven't learned " .. c.name .. " yet. See How to learn on that row.")
        return false
    end
    local avail = tonumber(info.numAvailable)
    if avail and avail < 1 then
        fail("You don't have the materials for " .. c.name .. ". See the Shopping list tab.")
        return false
    end
    local n = 1
    if all and c.mats and c.n < 1 then
        say("You already have enough " .. c.name .. " for the rest of the plan.")
        return false
    end
    if all then n = avail and min(avail, c.n) or c.n end
    local limitNote = ""
    local can, short, elsewhere = K.bagCapacity(c.id)
    if can and can < 1 then
        fail((K.needText(c.id, all and n or 1)) .. ".")
        return false
    end
    if all and can and can < n then
        n = can
        limitNote = " Your bags only hold " .. short .. " for " .. can .. " crafts" ..
            ((elsewhere or 0) > 0 and (" (" .. elsewhere .. " more are in your bank or mail)") or "") .. "."
    end
    -- The game starts the next craft before it reports a skill point, so a stop always lets 1 more craft finish
    -- (at 75/75 that craft is wasted, Dec 12, 2026). John's rule (Dec 13, 2026, second version): queue them all and
    -- stop when the skill reaches the step's end; 1 extra craft is fine. Except when the goal is the rank cap (75/75,
    -- 150/150, 225/225, 300/300 from the game's maximum skill): there the extra craft is wasted, so it stops at 1
    -- level short (the craft still going can give the last point), and from 1 short each press makes 1 craft.
    local first, stopAt, atCap = n, nil, false
    if all and not c.mats then
        atCap = max and max > 0 and c.b >= max or false
        if atCap then
            local room = K.room(skill, max, c.b)
            if room <= 1 then first = 1 else stopAt = skill + room - 1 end
        end
    end
    local ok, err = pcall(T.CraftRecipe, c.id, first)
    K.log(string.format("craft %d %s x%d of %d: %s", c.id, c.name, first, n, ok and "sent" or tostring(err)))
    if not ok then
        fail("The game refused to craft " .. c.name .. ": " .. tostring(err))
        return false
    end
    K.batch = (first > 1) and { id = c.id, prof = profName, b = c.b, name = c.name, left = first, total = first,
                                stopAt = stopAt, mats = c.mats,
                                nextBy = GetTime() + (K.secsPerCraft(c.id) or 5) + 2 } or nil   -- must start by then
    -- a single try 1 short of the goal: if it gives no skill point, say so (with the "failed" sound)
    K.lastTry = (atCap and first == 1) and { id = c.id, name = c.name, goal = skill + 1, prof = profName,
                                                          untilT = GetTime() + 30 } or nil
    if limitNote ~= "" then K.log("limited by bags:" .. limitNote) end
    if c.mats then
        say("Crafting " .. first .. " x " .. c.name .. ": materials for the rest of the plan." .. limitNote)
    elseif stopAt then
        say("Crafting up to " .. first .. " x " .. c.name .. ". " .. (stopAt + 1) .. " is your rank's cap, so it stops " ..
            "at skill " .. stopAt .. ", one short of " .. (stopAt + 1) .. ": no craft is wasted.")
    elseif all and not c.mats and not atCap then
        say("Crafting up to " .. first .. " x " .. c.name .. ". It stops when your skill reaches " .. c.b ..
            " (one more craft may finish after that)." .. limitNote)
    else
        say("Crafting 1 x " .. c.name .. (all and (" (one at a time for the last level before " ..
            min(c.b, max or c.b) .. ").") or "."))
    end
    return true
end

-- ---------------------------------------------------------------- the secure buttons

local function inCombat() return InCombatLockdown and InCombatLockdown() end

-- Window closed: the button casts the profession (opens its window). Open: the button only runs PostClick.
-- Where the recipe item for a recipe you haven't learned is: "bags" (a click can read it), "mail", "way" (bought, on
-- its way to the mailbox) or "bank" (John, Dec 14, 2026). Nil if you don't have it.
function K.recipeItemWhere(tb)
    if not tb or tb == 0 or not GetItemCount then return nil end
    local okB, bags = pcall(GetItemCount, tb)
    bags = okB and tonumber(bags) or 0
    if bags > 0 then return "bags" end
    local M = SPP.Mail
    if M and M.count and M.count(tb) > 0 then
        local scanned = M.count(tb) - (M.onTheWay and M.onTheWay(tb) or 0)
        return scanned > 0 and "mail" or "way"
    end
    local okT, total = pcall(GetItemCount, tb, true)
    if okT and (tonumber(total) or 0) > bags then return "bank" end
    return nil
end

function K.arm(b, profName)
    if inCombat() then K.needArm = true; return end
    if type(b.useItem) == "number" then
        b:SetAttribute("type", "macro")                 -- reads the recipe item in your bags
        b:SetAttribute("macrotext", "/use item:" .. b.useItem)
        b:SetAttribute("spell", nil)
        return
    end
    b:SetAttribute("macrotext", nil)
    if not profName or b.blocked or K.isOpen(profName) then
        b:SetAttribute("type", nil)
        b:SetAttribute("spell", nil)
    else
        b:SetAttribute("type", "spell")
        b:SetAttribute("spell", profName)
    end
end

local function planProf()
    local UI = SPP.UI
    local pid = UI and UI.done and UI.done.inp.pid
    return pid and SPP_DATA.profs[pid] and SPP_DATA.profs[pid].name or nil
end

function K.armAll()
    local prof = planProf()
    for _, b in ipairs(K.buttons) do K.arm(b, prof) end
end

-- A click on a Craft button. The secure part has already run (cast the profession if the window was closed).
function K.click(b, all, down)
    local useDown = GetCVarBool and GetCVarBool("ActionButtonUseKeyDown") or false
    if (down and true or false) ~= (useDown and true or false) then return end   -- act once, with the secure part
    local prof = planProf()
    if not (prof and b.craft) then return end
    if type(b.useItem) == "number" then                                  -- the secure part used the recipe item from your bags
        K.log(string.format("read recipe item %d for %d %s", b.useItem, b.craft.id, b.craft.name))
        say("Reading the recipe...")
        return
    end
    if b.blocked then                                  -- no recipe or no materials: say what to get, do nothing else
        fail(b.blockText or ("You can't craft " .. b.craft.name .. " yet."))
        return
    end
    if b:GetAttribute("type") == "spell" then
        K.queued = { c = b.craft, all = all, prof = prof, untilT = GetTime() + 6 }
        K.log(string.format("open %s for %d %s", prof, b.craft.id, b.craft.name))
        say("Opening your " .. prof .. " window...")
    else
        K.craft(b.craft, all, prof)
    end
end

-- Which profession's window is open now
local function refreshOpen(open)
    if not open then K.openName = nil; return end
    local name
    local T = api()
    if T and T.GetBaseProfessionInfo then
        local ok, info = pcall(T.GetBaseProfessionInfo)
        if ok and type(info) == "table" and type(info.professionName) == "string" and info.professionName ~= "" then
            name = info.professionName
        end
    end
    K.openName = name or true
end

-- The window a click opened is ready. Only a click can craft (the game blocks an addon crafting by itself: John saw
-- ADDON_ACTION_BLOCKED, Dec 12, 2026), so ask for a second press instead of crafting.
local function runQueued()
    local q = K.queued
    if not q then return end
    if not K.isOpen(q.prof) then return end
    K.queued = nil
    K.log(string.format("window open for %d %s", q.c.id, q.c.name))
    say("Your " .. q.prof .. " window is open. Press Craft again to make " .. q.c.name .. ".")
end

-- Your skill went up: stop an "All" batch at the cap or the end of its step
function K.onSkill()
    local b = K.batch
    if not b or b.mats then return end                     -- materials: no skill limits
    local skill, _, max = K.skill(b.prof)
    local cap = skill and K.capped(b.prof, skill, max, b.b)
    if cap then                                            -- 75/75 and so on: stop, and say why
        K.batch = nil
        local T = api()
        local ok = T and T.StopRecipeRepeat and pcall(T.StopRecipeRepeat)
        K.log(string.format("capped at %d: stop %s", skill, ok and "sent" or "not available"))
        fail((ok and "Stopped crafting. " or "Press Escape to stop crafting. ") .. cap)
        return
    end
    if skill and skill >= b.b then
        K.batch = nil
        local T = api()
        local ok = T and T.StopRecipeRepeat and pcall(T.StopRecipeRepeat)
        K.log(string.format("reached %d: stop %s", b.b, ok and "sent" or "not available"))
        say("Your skill reached " .. b.b .. ": " .. (ok and "stopped crafting " .. b.name .. "." or
            "press Escape to stop crafting " .. b.name .. ".") .. " Go on with the next step.")
        return
    end
    if b.stopAt and skill and skill >= b.stopAt then          -- 1 short: the craft still going can give the last point
        K.batch = nil
        local T = api()
        local ok = T and T.StopRecipeRepeat and pcall(T.StopRecipeRepeat)
        K.log(string.format("one short at %d: stop %s", skill, ok and "sent" or "not available"))
        -- the craft still going is the last try: watch whether it gives the point
        local spc = K.secsPerCraft(b.id) or 5
        K.lastTry = { id = b.id, name = b.name, goal = b.stopAt + 1, prof = b.prof, untilT = GetTime() + spc + 3 }
        say("Skill " .. skill .. ": " .. (ok and "stopped" or "press Escape to stop") .. " one short of " ..
            (b.stopAt + 1) .. ", so no craft is wasted. The craft still going can give the last point; if it " ..
            "doesn't, press Craft again (one craft per press from here).")
    end
end

-- ---------------------------------------------------------------- the planner button in the profession window

-- A small icon at the top right of the game's profession window; a click opens or closes the planner window.
-- Forever Companion uses ProfessionsFrame (loaded on demand by Blizzard_Professions); TradeSkillFrame is the older
-- name. The button goes on whichever of them is showing, and moves if the other one shows instead.
local PROF_FRAMES = { "ProfessionsFrame", "TradeSkillFrame" }

local function shownFrame()
    local first
    for _, name in ipairs(PROF_FRAMES) do
        local f = rawget(_G, name)
        if type(f) == "table" and f.IsShown then
            first = first or f
            local ok, shown = pcall(f.IsShown, f)
            if ok and shown then return f end
        end
    end
    return first
end

local function placeButton(b, pf)
    b:SetParent(pf)
    b:ClearAllPoints()
    local anchor = pf.MaximizeMinimize or pf.CloseButton
    -- above the window's border art: the game said the first button was shown, but John couldn't see it (Dec 12, 2026)
    local lvl = (pf.GetFrameLevel and pf:GetFrameLevel()) or 1
    if type(anchor) == "table" and anchor.GetFrameLevel then lvl = math.max(lvl, anchor:GetFrameLevel() or 1) end
    if b.SetFrameStrata and pf.GetFrameStrata then b:SetFrameStrata(pf:GetFrameStrata() or "MEDIUM") end
    b:SetFrameLevel(lvl + 20)
    if type(anchor) == "table" and anchor.IsShown and anchor:IsShown() then
        b:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
        K.profAnchor = pf.MaximizeMinimize and "MaximizeMinimize" or "CloseButton"
    else
        b:SetPoint("TOPRIGHT", pf, "TOPRIGHT", -60, -3)
        K.profAnchor = "TOPRIGHT"
    end
    b:Show()
    K.profParent = pf
end

function K.addProfButton()
    local pf = shownFrame()
    if not pf then return nil end
    local b = K.profButton
    if b then
        if K.profParent ~= pf then placeButton(b, pf) end
        return b
    end
    -- a small gold-edged "SPP" button in the planner's own flat style: plain colours always draw, a picture might not
    b = CreateFrame("Button", nil, pf)
    b:SetSize(34, 18)
    local edge = b:CreateTexture(nil, "BACKGROUND")
    edge:SetAllPoints()
    edge:SetColorTexture(1, 0.82, 0, 1)
    local bg = b:CreateTexture(nil, "BORDER")
    bg:SetPoint("TOPLEFT", b, "TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -1, 1)
    bg:SetColorTexture(0.10, 0.10, 0.12, 1)
    local label = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER", b, "CENTER", 0, 0)
    label:SetText("SPP")
    b.label = label
    b:SetScript("OnMouseDown", function() bg:SetColorTexture(0.30, 0.23, 0.06, 1) end)
    b:SetScript("OnMouseUp", function() bg:SetColorTexture(0.10, 0.10, 0.12, 1) end)
    b:SetScript("OnClick", function() SPP.UI.toggle() end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Smart Profession Planner", 1, 0.82, 0)
        GameTooltip:AddLine("Open or close your leveling plan (/spp).", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    K.profButton = b
    placeButton(b, pf)
    return b
end

-- What the game shows when the profession window opens, saved in craftLog for Claude (the button wasn't seen in
-- game on Dec 12, 2026): the two known windows, any other shown window named like a profession window, the button.
function K.checkProfButton()
    local ok, err = pcall(K.addProfButton)
    local parts = {}
    for _, name in ipairs(PROF_FRAMES) do
        local f = rawget(_G, name)
        local st = "none"
        if type(f) == "table" and f.IsShown then st = f:IsShown() and "shown" or "hidden" end
        parts[#parts + 1] = name .. "=" .. st
    end
    local others = {}
    for k, v in pairs(_G) do
        if type(k) == "string" and type(v) == "table" and #others < 8 and (k:find("Profession") or k:find("TradeSkill"))
            and not k:find("^SPP") and type(v.IsShown) == "function" then
            local okS, shown = pcall(v.IsShown, v)
            if okS and shown and k ~= "ProfessionsFrame" and k ~= "TradeSkillFrame" then others[#others + 1] = k end
        end
    end
    local b = K.profButton
    local bs = "none"
    if b then
        local pn = K.profParent and K.profParent.GetName and K.profParent:GetName()
        local l, tp = b.GetLeft and b:GetLeft(), b.GetTop and b:GetTop()
        bs = string.format("on %s by %s, shown=%s visible=%s at %s,%s", tostring(pn), tostring(K.profAnchor),
            tostring(b:IsShown()), tostring(b.IsVisible and b:IsVisible()), tostring(l and math.floor(l)),
            tostring(tp and math.floor(tp)))
    end
    K.log("button: " .. (ok and "" or ("error " .. tostring(err) .. "; ")) .. table.concat(parts, " ") ..
        "; other shown: " .. (#others > 0 and table.concat(others, ",") or "none") .. "; button " .. bs)
end
-- The profession's window stays open but invisible while the planner is shown (John, Dec 14, 2026: "we never need
-- both"). Crafting needs it open, not seen. It is made fully transparent and sent to the back; closing the
-- planner puts both back and closes it. (A first version also shrank it to 1% size: afterwards the Create buttons
-- stretched across the screen, so the size is never touched, John, Dec 14, 2026.) In a fight it waits.
local cover = {}      -- frame -> what it looked like before
-- Its invisible buttons would still take clicks, so the mouse is switched off on the window and everything inside it
-- (John, Dec 14, 2026; Opus's idea): clicks then pass through to the game world, so vendors and NPCs can be
-- clicked there. Each frame's old settings are kept here (not on the game's frames) and put back afterwards.
local mouseSaved = {}     -- frame -> { click, motion, wheel, enabled }
local function getFlag(f, name)
    local fn = f[name]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, f)
    if ok then return v and true or false end
    return nil
end
local function mouseOff(f)
    if mouseSaved[f] then return 0 end
    local s = { click = getFlag(f, "IsMouseClickEnabled"), motion = getFlag(f, "IsMouseMotionEnabled"),
                wheel = getFlag(f, "IsMouseWheelEnabled"), enabled = getFlag(f, "IsMouseEnabled") }
    mouseSaved[f] = s
    if type(f.SetMouseClickEnabled) == "function" then
        pcall(f.SetMouseClickEnabled, f, false)
        if f.SetMouseMotionEnabled then pcall(f.SetMouseMotionEnabled, f, false) end
    elseif f.EnableMouse then
        pcall(f.EnableMouse, f, false)
    end
    if f.EnableMouseWheel then pcall(f.EnableMouseWheel, f, false) end
    return 1
end
local function sweepMouse(f, depth)
    local n = mouseOff(f)
    if (depth or 0) < 12 and f.GetChildren then
        local ok, kids = pcall(function() return { f:GetChildren() } end)
        if ok then
            for _, c in ipairs(kids) do n = n + sweepMouse(c, (depth or 0) + 1) end
        end
    end
    return n
end
local function mouseBack()
    for f, s in pairs(mouseSaved) do
        if s.click ~= nil and type(f.SetMouseClickEnabled) == "function" then
            pcall(f.SetMouseClickEnabled, f, s.click)
            if s.motion ~= nil and f.SetMouseMotionEnabled then pcall(f.SetMouseMotionEnabled, f, s.motion) end
        elseif s.enabled ~= nil and f.EnableMouse then
            pcall(f.EnableMouse, f, s.enabled)
        end
        if s.wheel ~= nil and f.EnableMouseWheel then pcall(f.EnableMouseWheel, f, s.wheel) end
        mouseSaved[f] = nil
    end
end

-- Go over the covered windows again: the game adds recipe rows and buttons as the list changes
function K.sweepCover()
    if inCombat() then return end
    local n = 0
    for f in pairs(cover) do n = n + sweepMouse(f) end
    if n > 0 then K.log("mouse switched off on " .. n .. " more frames") end
end

local function uncover()
    mouseBack()
    local any = false
    for f, s in pairs(cover) do
        pcall(f.SetAlpha, f, s.alpha)
        pcall(f.SetFrameStrata, f, s.strata)
        cover[f] = nil
        any = true
    end
    return any
end

function K.coverProf(on)
    if inCombat() then K.coverPending = on and true or false; return end
    K.coverPending = nil
    K.covering = on and true or false
    if on then
        K.sweepCover()
        for _, name in ipairs(PROF_FRAMES) do
            local f = _G[name]
            if f and f.IsShown and f:IsShown() and not cover[f] then
                cover[f] = { alpha = f:GetAlpha() or 1, strata = f:GetFrameStrata() }
                pcall(f.SetFrameStrata, f, "BACKGROUND")
                pcall(f.SetAlpha, f, 0)
                local n = sweepMouse(f)
                K.log("profession window covered: " .. name .. ", mouse off on " .. n .. " frames")
            end
        end
    else
        if uncover() then
            local T = api()
            local ok = T and T.CloseTradeSkill and pcall(T.CloseTradeSkill)
            if not ok then
                for _, name in ipairs(PROF_FRAMES) do
                    local f = _G[name]
                    if f and f.IsShown and f:IsShown() then
                        if HideUIPanel then pcall(HideUIPanel, f) else pcall(f.Hide, f) end
                    end
                end
            end
            K.log("profession window uncovered and closed")
        end
    end
end

local watch = CreateFrame("Frame")
for _, e in ipairs({ "SKILL_LINES_CHANGED", "CHAT_MSG_SKILL", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_START",
                     "UNIT_SPELLCAST_SENT", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_CLOSE",
                     "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
                     "PLAYER_REGEN_ENABLED", "ADDON_LOADED", "PLAYER_LOGIN",
                     "NEW_RECIPE_LEARNED", "LEARNED_SPELL_IN_TAB", "SPELLS_CHANGED", "TRAINER_CLOSED" }) do
    pcall(watch.RegisterEvent, watch, e)
end
-- Your skill went up: a happy sound when you pass the end of the step you are on (the plan's rows still show it)
local function stepDone()
    local prof = planProf()
    local skill = prof and K.skill(prof)
    if not skill then return end
    local prev = K.lastSkill
    K.lastSkill = skill
    if not prev or skill <= prev then return end
    local cur = SPP.UI and SPP.UI.content and SPP.UI.content.cur
    if cur and cur.b and prev < cur.b and skill >= cur.b then
        K.lastTry = nil
        K.sound("good")
        K.log(string.format("step done: %d", cur.b))
    end
    local lt = K.lastTry
    if lt and skill >= lt.goal then K.lastTry = nil end
end
K.stepDone = stepDone

-- One more craft of the step you are on (from the Craft button or the profession window). What you bought for the
-- step lasts until that many are made (John, Dec 13, 2026). Saved with the plan: kept after /reload, reset by
-- Recalculate.
function K.countStepCraft(id)
    local UI = SPP.UI
    local cur = UI and UI.content and UI.content.cur
    local plan = UI and UI.db and UI.db.plan
    if not (cur and cur.key and cur.id == id and plan) then return end
    plan.stepCrafts = plan.stepCrafts or {}
    plan.stepCrafts[cur.key] = (plan.stepCrafts[cur.key] or 0) + 1
    UI.bagsAt = GetTime() + 0.3                      -- redo the rows
end

watch:SetScript("OnEvent", function(_, event, unit, a2, a3, a4)
    if event == "ADDON_LOADED" or event == "PLAYER_LOGIN" then
        pcall(K.addProfButton)
        return
    end
    if event:find("^UNIT_SPELLCAST") then
        if unit ~= "player" then return end
        local spellID = (event == "UNIT_SPELLCAST_SENT") and a4 or a3
        local b = K.batch
        local t = K.timing
        if b and spellID == b.id and (event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED") then
            K.batch = nil                            -- moving, combat and so on stop the game's crafting
            K.log(string.format("%s %d with %d left", event, spellID, b.left))
            fail("Crafting " .. b.name .. " stopped with " .. b.left .. " left. Press Craft to go on.")
            return
        end
        if event == "UNIT_SPELLCAST_START" and b and spellID == b.id then b.nextBy = nil end
        if event == "UNIT_SPELLCAST_SUCCEEDED" then K.countStepCraft(spellID) end
        local lt = K.lastTry
        if event == "UNIT_SPELLCAST_SUCCEEDED" and lt and spellID == lt.id and not b then
            lt.checkAt = GetTime() + 1.2             -- wait a moment for the skill point
        end
        if event == "UNIT_SPELLCAST_START" and b and spellID == b.id and UnitCastingInfo then
            local ok, _, _, _, st, en = pcall(UnitCastingInfo, "player")
            if ok and tonumber(st) and tonumber(en) and en > st then t.cast = (en - st) / 1000 end
        end
        if event == "UNIT_SPELLCAST_SUCCEEDED" and b and spellID == b.id then
            local now = GetTime()                    -- time between crafts, cast and gap together
            if t.id == spellID and t.last and now - t.last < 30 then
                local d = now - t.last
                t.spc = t.spc and (t.spc * 0.7 + d * 0.3) or d
            elseif t.id ~= spellID then
                t.spc = nil
            end
            t.id, t.last = spellID, now
            b.left = b.left - 1
            if b.left <= 0 then K.batch = nil
            else b.nextBy = now + (K.secsPerCraft(b.id) or 5) + 2 end   -- the next craft must start by then
        end
        return
    end
    if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" then
        if event == "TRADE_SKILL_SHOW" or K.openName then refreshOpen(true) end   -- an update alone doesn't open it
        if event == "TRADE_SKILL_SHOW" then
            K.shownAt = GetTime()
            if K.covering then
                K.coverProf(true)
                if C_Timer and C_Timer.After then C_Timer.After(0.3, function() if K.covering then K.coverProf(true) end end) end
            end
            if C_Timer and C_Timer.After then
                C_Timer.After(1.6, function() if SPP.UI and SPP.UI.paintCraft then pcall(SPP.UI.paintCraft) end end)
            end
            if C_Timer and C_Timer.After then C_Timer.After(0.3, K.checkProfButton) else K.checkProfButton() end
        end
        if event == "TRADE_SKILL_LIST_UPDATE" and K.covering then K.sweepCover() end
        if SPP.UI and SPP.UI.recordKnown then pcall(SPP.UI.recordKnown) end      -- which recipes you know
        if SPP.UI and SPP.UI.paintCraft then pcall(SPP.UI.paintCraft) end         -- the button: recipe known now?
        K.armAll()
        runQueued()
        return
    end
    if event == "TRADE_SKILL_CLOSE" then
        if not inCombat() then uncover() end          -- it closed by itself: back to normal for next time
        refreshOpen(false)
        K.batch = nil
        if SPP.UI and SPP.UI.paintCraft then pcall(SPP.UI.paintCraft) end
        K.armAll()
        return
    end
    if event == "NEW_RECIPE_LEARNED" or event == "LEARNED_SPELL_IN_TAB" or event == "SPELLS_CHANGED" or
       event == "TRAINER_CLOSED" then
        -- you learned something: look at the Craft button again once the game has updated its lists
        local function again()
            if SPP.UI and SPP.UI.recordKnown then pcall(SPP.UI.recordKnown) end
            if SPP.UI and SPP.UI.paintCraft then pcall(SPP.UI.paintCraft) end
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.5, again) else again() end
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        if K.needArm then K.needArm = nil; K.armAll() end
        if K.coverPending ~= nil then K.coverProf(K.coverPending) end
        return
    end
    K.onSkill()
    stepDone()
    if SPP.UI and SPP.UI.skillChanged then SPP.UI.skillChanged() end
end)

-- Timeouts: the window never opened; crafting stopped by itself with crafts left (out of materials); the last try
-- of a step gave no skill point
watch:SetScript("OnUpdate", function()
    local now = GetTime()
    local b = K.batch
    if b and b.nextBy and now > b.nextBy then
        K.batch = nil
        K.log(string.format("stopped by itself: %d %s, %d left", b.id, b.name, b.left))
        local T = api()
        local ok, i = pcall(T.GetRecipeInfo, b.id)
        local avail = ok and type(i) == "table" and tonumber(i.numAvailable)
        local can, short, elsewhere = K.bagCapacity(b.id)
        K.log(string.format("  game says %s available; bags allow %s (%s), %s elsewhere", tostring(avail), tostring(can),
            tostring(short), tostring(elsewhere)))
        if can and can < 1 then
            fail("Crafting " .. b.name .. " stopped with " .. b.left .. " left: you ran out of " .. short ..
                " in your bags" .. ((elsewhere or 0) > 0 and (" (" .. elsewhere .. " more are in your bank or mail)") or "") ..
                ". See the Shopping list tab.")
        else
            fail("Crafting " .. b.name .. " stopped with " .. b.left .. " left" ..
                ((avail == 0) and ": you ran out of materials. See the Shopping list tab." or ". Press Craft to go on."))
        end
    end
    local lt = K.lastTry
    if lt and lt.checkAt and now > lt.checkAt then
        K.lastTry = nil
        local skill = K.skill(lt.prof)
        if skill and skill < lt.goal then
            K.log(string.format("no point: %d %s at %d", lt.id, lt.name, skill))
            fail("No skill point from that " .. lt.name .. " (still " .. skill .. "). Press Craft to try again.")
        end
    elseif lt and not lt.checkAt and now > lt.untilT then
        K.lastTry = nil
    end
    local q = K.queued
    if q and now > q.untilT then
        K.queued = nil
        K.log("window didn't open: " .. q.prof)
        say("Your " .. q.prof .. " window didn't open. Open it yourself, then press the button again.")
    end
end)
