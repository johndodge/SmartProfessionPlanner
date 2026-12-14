-- Smart Profession Planner, cooldowns/Cooldowns.lua (Phase B)
-- Records every crafting cooldown: which character, which craft, when it was used and when it is ready again.
-- Nothing is shown on screen. /spp cd prints the list; tools\cooldowns.py reads it outside the game.
-- Saved in SmartProfessionPlannerCooldowns (format: docs\DATA_FORMATS.md).
--
-- Four ways it finds a cooldown:
--   cast    the player finishes a crafting spell; its cooldown is read half a second later
--   window  a profession window lists a recipe with time left (catches uses from before this addon)
--   item    the Salt Shaker (an item, not a spell) gets a cooldown
--   login   5 s after login each saved cooldown is read again and corrected
-- Which game functions exist on Forever is unverified, so every one is optional and checked before use.
-- The functions found are saved in .api at each login, and the last 20 findings in .diag, for checking.

local ADDON, SPP = ...

local CD = {}
SPP.CD = CD

local MIN_CD = 60          -- shorter cooldowns are the global cooldown, not a crafting cooldown
local SAME = 600           -- a ready time within 10 min of the saved one is the same use, not a new one
local SHARED = 60          -- crafts whose ready times are this close share one cooldown
local MAX_LOG = 200
local MAX_DIAG = 20
local SALT = 15846         -- Salt Shaker (item). Used by leatherworkers
local SALT_KEY = "item:15846"

-- Cooldown crafts known without Forever Companion (same list as the planner's COOLDOWN_CRAFTS)
local BUILTIN = {
    [17187] = { prof = "Alchemy", name = "Transmute: Arcanite" },
    [1317279] = { prof = "Alchemy", name = "Transmute: Legionite" },
    [17559] = { prof = "Alchemy" }, [17560] = { prof = "Alchemy" }, [17561] = { prof = "Alchemy" },
    [17562] = { prof = "Alchemy" }, [17563] = { prof = "Alchemy" }, [17564] = { prof = "Alchemy" },
    [17565] = { prof = "Alchemy" }, [17566] = { prof = "Alchemy" },
    [18560] = { prof = "Tailoring", name = "Mooncloth" },
}

local db
local st = { lastWin = 0, winQueued = false, saltStart = nil, recent = {}, timers = {} }
local map, byName                  -- recipe id -> {name, prof}; recipe name -> id

---------------------------------------------------------------------------- small helpers

local timerFrame = CreateFrame("Frame")
timerFrame:Hide()
timerFrame:SetScript("OnUpdate", function(self)
    local now, due = GetTime(), st.timers
    st.timers = {}
    for _, t in ipairs(due) do
        if t.at <= now then pcall(t.fn) else st.timers[#st.timers + 1] = t end
    end
    if #st.timers == 0 then self:Hide() end
end)

local function after(sec, fn)
    st.timers[#st.timers + 1] = { at = GetTime() + sec, fn = fn }
    timerFrame:Show()
end

local function charKey()
    return (UnitName("player") or "?") .. " - " .. SPP.realmKey()
end

local function diag(text)
    local d = db.diag
    d[#d + 1] = date("%m-%d %H:%M:%S", time()) .. " " .. text
    while #d > MAX_DIAG do table.remove(d, 1) end
end

local function buildMap()
    if map then return map, byName end
    map, byName = {}, {}
    for id, info in pairs(BUILTIN) do map[id] = { name = info.name, prof = info.prof } end
    local fc = ForeverCompanionData and ForeverCompanionData.professions
    if type(fc) == "table" then
        for _, p in ipairs(fc) do
            for _, c in ipairs(p.c or {}) do
                for _, r in ipairs(c.r or {}) do
                    if r.id then
                        map[r.id] = { name = r.n, prof = p.n }
                        if r.n then byName[r.n] = r.id end
                    end
                end
            end
        end
    end
    return map, byName
end

local function spellName(id)
    local m = buildMap()
    if m[id] and m[id].name then return m[id].name end
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, id)
        if ok and type(info) == "table" and info.name then return info.name end
    end
    if GetSpellInfo then
        local ok, name = pcall(GetSpellInfo, id)
        if ok and name then return name end
    end
    return "spell " .. id
end

-- start, duration on the GetTime() clock, or nil if no function could tell
local function spellCD(id)
    if C_Spell and C_Spell.GetSpellCooldown then
        local ok, info = pcall(C_Spell.GetSpellCooldown, id)
        if ok and type(info) == "table" and info.startTime then return info.startTime, info.duration or 0 end
    end
    if GetSpellCooldown then
        local ok, s, d = pcall(GetSpellCooldown, id)
        if ok and s then return s, d or 0 end
    end
    return nil
end

local function itemCD(id)
    local f = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
    if not f then return nil end
    local ok, s, d = pcall(f, id)
    if ok and s then return s, d or 0 end
    return nil
end

-- The game keeps a cooldown's start as a 32-bit count of milliseconds. After a PC restart, a cooldown begun before it
-- reports a start about 49.7 days in the future (seen 2026-12-14: "used" 2027-01-31). Undo the wrap, then refuse
-- anything that still can't be true: a start in the future, or an end further away than the cooldown is long.
local WRAP = 4294967.296
local function sane(s, d)
    local now = GetTime()
    if s > now + 5 then s = s - WRAP end
    if s > now + 5 or s < now - 366 * 86400 then return nil end
    if s + d - now > d + 5 then return nil end
    return s
end

local function unixOf(gameTime)
    return math.floor(time() + (gameTime - GetTime()) + 0.5)
end

-- A saved line: "name|profession|used at|ready at|how"
function CD.parse(line)
    local n, p, u, r, h = line:match("^([^|]*)|([^|]*)|(%d+)|(%d+)|([^|]*)$")
    if not n then return nil end
    return { name = n, prof = p, usedAt = tonumber(u), readyAt = tonumber(r), how = h }
end

-- Crafts that share one cooldown (on Forever all transmutes do, checked 2026-12-12) end at the same moment.
-- One use of a shared cooldown is logged once: skip the log line if this character already has one ending then.
local function alreadyLogged(ck, readyAt)
    for i = #db.log, math.max(1, #db.log - 40), -1 do
        local c, r = db.log[i]:match("^[^|]*|([^|]*)|[^|]*|[^|]*|([^|]*)|")
        if c == ck and tonumber(r) and math.abs(tonumber(r) - readyAt) <= SHARED then return true end
    end
    return false
end

-- Save one finding. A ready time close to the saved one only corrects it; anything else is a new use and is logged.
local function record(key, name, prof, usedAt, readyAt, how)
    local ck = charKey()
    db.chars[ck] = db.chars[ck] or {}
    local list = db.chars[ck]
    local old = list[key] and CD.parse(list[key])
    if old and math.abs(old.readyAt - readyAt) <= SAME then
        local p = (old.prof ~= "" and old.prof) or prof or ""      -- fill in a profession saved blank
        list[key] = table.concat({ old.name, p, old.usedAt, readyAt, old.how }, "|")
        return false
    end
    list[key] = table.concat({ name, prof or "", usedAt or 0, readyAt, how }, "|")
    if alreadyLogged(ck, readyAt) then return true end
    db.log[#db.log + 1] = table.concat({ usedAt or 0, ck, tostring(key), name, readyAt, how }, "|")
    while #db.log > MAX_LOG do table.remove(db.log, 1) end
    return true
end

---------------------------------------------------------------------------- the four ways

local function checkSpell(id, how)
    local s, d = spellCD(id)
    local info = buildMap()[id] or {}
    if s == nil then
        diag(how .. " " .. id .. ": no cooldown function answered")
        return
    end
    diag(string.format("%s %d %s: start %.1f, duration %.0f", how, id, spellName(id), s, d))
    if s > 0 and d >= MIN_CD then
        local fixed = sane(s, d)
        if not fixed then
            diag(how .. " " .. id .. ": start " .. s .. " can't be true, not saved")
            return
        end
        s = fixed
        record(id, spellName(id), info.prof, unixOf(s), unixOf(s + d), how)
    end
end

local function onCast(unit, ...)
    if unit ~= "player" then return end
    local m = buildMap()
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "number" and m[v] then
            st.recent[v] = time()
            after(0.5, function() checkSpell(v, "cast") end)
            return
        end
    end
end

-- Profession name of the open window. Forever has no GetTradeSkillLine (checked 2026-12-12), so the fallback is the
-- profession most of the window's recipes belong to in Forever Companion's data.
local function windowProfession(rows)
    if GetTradeSkillLine then
        local ok, a, b = pcall(GetTradeSkillLine)
        if ok then
            if type(a) == "string" then return a end
            if type(b) == "string" then return b end
        end
    end
    local T = C_TradeSkillUI
    if T and T.GetBaseProfessionInfo then
        local ok, info = pcall(T.GetBaseProfessionInfo)
        if ok and type(info) == "table" and type(info.professionName) == "string" and info.professionName ~= "" then
            return info.professionName
        end
    end
    local m, count, best, most = buildMap(), {}, "", 0
    for _, r in ipairs(rows) do
        local p = r.id and m[r.id] and m[r.id].prof
        if p then
            count[p] = (count[p] or 0) + 1
            if count[p] > most then best, most = p, count[p] end
        end
    end
    return best
end

-- Every recipe row in the open window: {id, name, left (seconds)}
local function windowRows()
    local rows, m, names = {}, buildMap()
    if GetNumTradeSkills and GetTradeSkillInfo then
        local n = GetNumTradeSkills() or 0
        for i = 1, n do
            local name, kind = GetTradeSkillInfo(i)
            if name and kind ~= "header" and kind ~= "subheader" then
                local left = GetTradeSkillCooldown and GetTradeSkillCooldown(i) or 0
                local id
                if GetTradeSkillRecipeLink then
                    local link = GetTradeSkillRecipeLink(i)
                    id = link and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
                end
                rows[#rows + 1] = { id = id or names[name], name = name, left = left or 0 }
            end
        end
        return rows, "old"
    end
    local T = C_TradeSkillUI
    if T and T.GetAllRecipeIDs and T.GetRecipeCooldown then
        for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
            local left = T.GetRecipeCooldown(id)
            rows[#rows + 1] = { id = id, name = (m[id] and m[id].name) or spellName(id), left = left or 0 }
        end
        return rows, "C_TradeSkillUI"
    end
    return rows, "none"
end

local function scanWindow()
    st.lastWin, st.winQueued = GetTime(), false
    local rows, api = windowRows()
    local prof = windowProfession(rows)
    local m = buildMap()
    local ck = charKey()
    local list = db.chars[ck] or {}
    local withCD, now = 0, time()
    for _, r in ipairs(rows) do
        local key = r.id or ("name:" .. r.name)
        if r.left > 0 then
            withCD = withCD + 1
            local used = r.id and st.recent[r.id]
            if used and now - used > 30 then used = nil end
            local p = (r.id and m[r.id] and m[r.id].prof) or prof
            record(key, r.name, p, used or 0, now + math.floor(r.left + 0.5), used and "cast" or "window")
        elseif list[key] then
            local e = CD.parse(list[key])        -- ready now: pull a later saved ready time back to now
            if e and e.readyAt > now then
                list[key] = table.concat({ e.name, e.prof, e.usedAt, now, e.how }, "|")
            end
        end
    end
    diag(string.format("window %s (%s): %d recipes, %d with a cooldown", prof, api, #rows, withCD))
end

local function onWindow()
    if st.winQueued then return end
    local wait = 2 - (GetTime() - st.lastWin)
    if wait <= 0 then
        scanWindow()
    else
        st.winQueued = true
        after(wait, scanWindow)
    end
end

local function checkSalt(how)
    if not GetItemCount or (GetItemCount(SALT) or 0) == 0 then return end
    local s, d = itemCD(SALT)
    if not s or s <= 0 or d < MIN_CD or s == st.saltStart then return end
    st.saltStart = s
    s = sane(s, d)
    if not s then diag(how .. " Salt Shaker: start can't be true, not saved") return end
    local name = (GetItemInfo and GetItemInfo(SALT)) or "Salt Shaker"
    record(SALT_KEY, name, "Leatherworking", unixOf(s), unixOf(s + d), how)
    diag(string.format("%s Salt Shaker: start %.1f, duration %.0f", how, s, d))
end

local function loginCheck()
    local list = db.chars[charKey()] or {}
    local ids = {}
    for key in pairs(list) do if type(key) == "number" then ids[key] = true end end
    for id in pairs(BUILTIN) do ids[id] = true end
    for id in pairs(ids) do
        local s, d = spellCD(id)
        if s and s > 0 and d >= MIN_CD then
            record(id, spellName(id), (buildMap()[id] or {}).prof, unixOf(s), unixOf(s + d), "login")
        end
    end
    checkSalt("login")
    diag("login check done")
end

---------------------------------------------------------------------------- set-up

local API_NAMES = {
    "GetTradeSkillCooldown", "GetNumTradeSkills", "GetTradeSkillInfo", "GetTradeSkillRecipeLink", "GetTradeSkillLine",
    "GetSpellCooldown", "GetItemCooldown", "GetSpellInfo", "GetItemCount", "GetProfessions", "GetProfessionInfo",
    "GetNumSkillLines", "GetSkillLineInfo", "IsSpellKnown",
    "C_TradeSkillUI.GetAllRecipeIDs", "C_TradeSkillUI.GetRecipeCooldown", "C_Spell.GetSpellCooldown",
    "C_Spell.GetSpellInfo", "C_Container.GetItemCooldown", "C_Timer.After", "C_TradeSkillUI.GetBaseProfessionInfo",
    "C_TradeSkillUI.GetTradeSkillLine", "C_TradeSkillUI.GetProfessionInfoBySkillLineID",
    -- for the planner window (crafting from the craft list, the shopping list's "Have" column)
    "C_TradeSkillUI.CraftRecipe", "C_TradeSkillUI.GetRecipeInfo", "C_TradeSkillUI.OpenTradeSkill",
    "C_TradeSkillUI.StopRecipeRepeat", "C_TradeSkillUI.IsTradeSkillReady", "C_Item.GetItemCount",
    "GetInboxNumItems", "GetInboxItem", "GetInboxHeaderInfo", "GetInboxItemLink", "InCombatLockdown", "GetCVarBool",
}

local function exists(name)
    local t, f = name:match("^(.-)%.(.+)$")
    if t then
        local tbl = _G[t]
        return type(tbl) == "table" and type(tbl[f]) == "function"
    end
    return type(_G[name]) == "function"
end

table.insert(SPP.onLoad, function()
    if type(SmartProfessionPlannerCooldowns) ~= "table" then SmartProfessionPlannerCooldowns = {} end
    db = SmartProfessionPlannerCooldowns
    db.v = db.v or 1
    db.chars = db.chars or {}
    db.log = db.log or {}
    db.diag = db.diag or {}
    CD.db = db
end)

table.insert(SPP.onLogin, function()
    local api = {}
    for _, n in ipairs(API_NAMES) do api[n] = exists(n) end
    db.api = api
    after(5, function()
        local ok, err = pcall(loginCheck)
        if not ok then diag("login check error: " .. tostring(err)) end
    end)
end)

local frame = CreateFrame("Frame")
local handlers = {
    UNIT_SPELLCAST_SUCCEEDED = onCast,
    TRADE_SKILL_SHOW = onWindow,
    TRADE_SKILL_UPDATE = onWindow,
    TRADE_SKILL_LIST_UPDATE = onWindow,
    BAG_UPDATE_COOLDOWN = function() checkSalt("item") end,
}
for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end   -- an unknown event name is skipped
frame:SetScript("OnEvent", function(_, event, ...)
    if not db then return end
    local ok, err = pcall(handlers[event], ...)
    if not ok then diag(event .. " error: " .. tostring(err)) end
end)

---------------------------------------------------------------------------- /spp cd

local function left(sec)
    if sec <= 0 then return "ready now" end
    local h, m = math.floor(sec / 3600), math.floor((sec % 3600) / 60)
    if h >= 1 then return string.format("ready in %d h %d min", h, m) end
    return string.format("ready in %d min", math.max(1, m))
end

-- One line per character and cooldown. Crafts ending within a minute of each other share one cooldown and are
-- shown together: the one recorded by a cast first, else the first by name.
function CD.groups(list, now)
    local items = {}
    for _, line in pairs(list) do
        local e = CD.parse(line)
        if e then items[#items + 1] = e end
    end
    table.sort(items, function(a, b)
        if a.readyAt ~= b.readyAt then return a.readyAt < b.readyAt end
        if (a.how == "cast") ~= (b.how == "cast") then return a.how == "cast" end
        return a.name < b.name
    end)
    local groups = {}
    for _, e in ipairs(items) do
        local g = groups[#groups]
        local ready = e.readyAt > now
        if g and ready and g.ready and math.abs(e.readyAt - g.first.readyAt) <= SHARED then
            g.others[#g.others + 1] = e
        else
            groups[#groups + 1] = { first = e, others = {}, ready = ready }
        end
    end
    -- the line's label: a craft seen being made keeps its name; otherwise a group with transmutes is "Transmutes"
    for _, g in ipairs(groups) do
        local all = { g.first }
        for _, o in ipairs(g.others) do all[#all + 1] = o end
        table.sort(all, function(a, b)
            if (a.how == "cast") ~= (b.how == "cast") then return a.how == "cast" end
            if (a.usedAt == 0) ~= (b.usedAt == 0) then return a.usedAt ~= 0 end
            return a.name < b.name
        end)
        local transmute = false
        for _, e in ipairs(all) do if e.name:find("^Transmute") then transmute = true end end
        g.first, g.others = all[1], {}
        for k = 2, #all do g.others[#g.others + 1] = all[k] end
        if #all > 1 and all[1].how ~= "cast" and transmute then
            g.first = { name = "Transmutes", prof = "Alchemy", usedAt = all[1].usedAt, readyAt = all[1].readyAt, how = all[1].how }
            g.others = all
        end
    end
    return groups
end

SPP.cmds["cd"] = function()
    local now, chars, any = time(), {}, false
    for ck in pairs(db.chars) do chars[#chars + 1] = ck end
    table.sort(chars)
    for _, ck in ipairs(chars) do
        local who = ck:match("^(.-) %- ") or ck
        for _, g in ipairs(CD.groups(db.chars[ck], now)) do
            any = true
            local extra = ""
            if #g.others > 0 then
                extra = string.format(" (%d crafts share this cooldown)", #g.others + (g.first.name == "Transmutes" and 0 or 1))
            end
            SPP.print(string.format("%s: %s %s%s", who, g.first.name, left(g.first.readyAt - now), extra))
        end
    end
    if not any then
        SPP.print("no crafting cooldowns recorded yet. Open a profession window, or use a cooldown craft.")
    end
end
