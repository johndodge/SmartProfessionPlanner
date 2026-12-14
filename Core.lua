-- Smart Profession Planner, Core.lua
-- Sets up the saved data, chat printing, the realm key and the /spp command router.
-- WoW runs Lua 5.1: no goto, no // operator.
-- The scan code came from the SPP Scanner addon (deprecated 2026-12-12, merged in here).

local ADDON, SPP = ...

SPP.name = ADDON
SPP.version = "3.3.0"   -- keep the same as ## Version in SmartProfessionPlanner.toc
SPP.cmds = {}      -- slash command name -> function(rest)
SPP.onLoad = {}    -- functions run once after the saved data exists
SPP.onLogin = {}   -- functions run at PLAYER_LOGIN
SPP.state = {}     -- live (not saved) state shared by the files

function SPP.print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffSPP:|r " .. tostring(msg))
end

-- Money as g/s/c text, e.g. 14845 -> "1g 48s 45c".
function SPP.money(c)
    c = math.floor((c or 0) + 0.5)
    local g = math.floor(c / 10000)
    local s = math.floor((c % 10000) / 100)
    local cc = c % 100
    local out = {}
    if g > 0 then out[#out + 1] = g .. "g" end
    if s > 0 or g > 0 then out[#out + 1] = s .. "s" end
    out[#out + 1] = cc .. "c"
    return table.concat(out, " ")
end

-- The key that says which auction house the data belongs to, e.g. "PvP Alliance".
-- On Forever the realm name is empty; the auction house is grouped by ruleset and faction.
function SPP.realmKey()
    local faction = UnitFactionGroup("player") or ""
    if RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() and C_GameRules and Enum and Enum.GameRule then
        local function on(rule)
            return rule ~= nil and C_GameRules.IsGameRuleActive(rule)
        end
        local g = Enum.GameRule
        local ruleset
        if on(g.PvPRuleset) and on(g.RPRuleset) then ruleset = "RPPvP"
        elseif on(g.PvPRuleset) then ruleset = "PvP"
        elseif on(g.RPRuleset) then ruleset = "RP"
        elseif on(g.HardcoreRuleset) then ruleset = "HC"
        else ruleset = "PvE" end
        return ruleset .. " " .. faction
    end
    return (GetRealmName() or "") .. " " .. faction
end

-- SmartProfessionPlannerScan holds the auction data (same shape as the old SPPScannerDB).
local function setupDB()
    if type(SmartProfessionPlannerScan) ~= "table" then SmartProfessionPlannerScan = {} end
    local db = SmartProfessionPlannerScan
    db.v = db.v or 1
    db.realms = db.realms or {}
    db.log = db.log or {}
    db.opt = db.opt or { chat = true }
    if db.opt.auto == nil then db.opt.auto = true end
    db.lookups = db.lookups or {}
    db.durations = db.durations or {}   -- seconds the last 5 scans took, request to saved
    db.autoLog = db.autoLog or {}       -- one line per auction house visit: did the automatic scan run, and why not
    db.layout = nil                     -- the old Scan button's measurements are no longer needed
    db.probe = nil
    SPP.db = db
end

local function runList(list)
    for i = 1, #list do
        local ok, err = pcall(list[i])
        if not ok then SPP.print("error: " .. tostring(err)) end
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        setupDB()
        runList(SPP.onLoad)
    elseif event == "PLAYER_LOGIN" then
        runList(SPP.onLogin)
        SPP.print("loaded (" .. SPP.version .. "). Type /spp help for commands.")
    end
end)

local function help()
    SPP.print("Commands:")
    SPP.print("/spp                 open or close the planner window")
    SPP.print("/spp dump            save the current plan to the file, for checking (then /reload)")
    SPP.print("/spp status          last saved scan, and whether a scan is allowed now")
    SPP.print("/spp item <id or shift-click link>   price levels and cost for one item")
    SPP.print("/spp scan            start a full scan now (refuses if any addon scanned in the last 15 min)")
    SPP.print("/spp auto on|off     start a scan by itself if none starts within 15 s of opening the auction house")
    SPP.print("/spp log             the last scan attempts")
    SPP.print("/spp bar on|off|test   top-of-screen scan indicator (test shows a 7 s demo)")
    SPP.print("/spp cd              crafting cooldowns for every character")
    SPP.print("/spp clear           delete this auction house's saved scan (type 'clear yes')")
end

SLASH_SMARTPROFESSIONPLANNER1 = "/spp"
SlashCmdList["SMARTPROFESSIONPLANNER"] = function(msg)
    msg = msg or ""
    local name, rest = msg:match("^%s*(%S*)%s*(.-)%s*$")
    name = (name or ""):lower()
    if name == "" then name = "show" end
    local fn = SPP.cmds[name]
    if name == "help" or not fn then
        help()
        return
    end
    local ok, err = pcall(fn, rest)
    if not ok then SPP.print("error: " .. tostring(err)) end
end
