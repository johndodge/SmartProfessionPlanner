-- Smart Profession Planner, scan\Auto.lua
-- Replaces the old Scan button (John, 2026-12-12).
-- If the auction house has been open 15 s, no addon has asked for a full scan during this
-- visit, and the player has not searched, bought or posted for 10 s, it asks for one itself.
-- Forever Companion scans after 10 s idle too, so when it is willing it always goes first;
-- this only fills the gaps. It tries at most once per visit and never inside 15 minutes of
-- any addon's request. /spp scan does the same by hand, without the 15 s and idle waits.
-- Each visit is written to SmartProfessionPlannerScan.autoLog, so tests can be read after /reload.

local ADDON, SPP = ...

local C = C_AuctionHouse
local st = SPP.state
local A = {}
SPP.Auto = A

local COOLDOWN = 900      -- seconds between full scans (Blizzard's limit, as other addons treat it)
local OPEN_WAIT = 15      -- seconds after the window opens
local IDLE_WAIT = 10      -- seconds with no search, buy or post
local ANSWER_WAIT = 180   -- how long we wait for the server's answer to a request we saw
local MAX_LOG = 20

-- Auction house calls that mean "the player (or an addon for them) is using the AH".
local ACTIVITY = {
    "SendBrowseQuery", "SendSearchQuery", "SendSellSearchQuery", "SearchForFavorites", "SearchForItemKeys",
    "PlaceBid", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "PostItem", "PostCommodity",
}

st.lastActivity = 0
local visit = nil          -- this auction house visit's record (goes to autoLog when the AH closes)
local hooked = 0
local lastTick = 0

local function round1(x) return math.floor(x * 10 + 0.5) / 10 end

local function markActive() st.lastActivity = GetTime() end

local function shown(f) return f ~= nil and f.IsShown ~= nil and f:IsShown() end

local function buyScreenShown()
    local f = _G.AuctionHouseFrame
    if not f then return false end
    return shown(f.CommoditiesBuyFrame) or shown(f.ItemBuyFrame)
end

local function buyFramesText()
    local f = _G.AuctionHouseFrame
    local a, b = f and f.CommoditiesBuyFrame, f and f.ItemBuyFrame
    if a and b then return "both found" end
    if a then return "only CommoditiesBuyFrame" end
    if b then return "only ItemBuyFrame" end
    return "none found"
end

local function ago(seconds)
    if seconds < 90 then return seconds .. " s" end
    return math.floor(seconds / 60 + 0.5) .. " min"
end

local function waitText(seconds)
    if seconds < 90 then return seconds .. " seconds" end
    return math.ceil(seconds / 60) .. " min"
end

-- The rules shared by the automatic and the manual scan.
-- Returns nil if a scan is allowed. Otherwise a plain sentence and a short code for the log.
local function blocked()
    if not st.ahOpen then return "the auction house is closed.", "auction house closed" end
    if st.phase == "reading" or st.phase == "building" then
        return "a scan is being read now.", "reading a scan"
    end
    local now = time()
    local last = SPP.db.lastRequest
    if last and now - last < COOLDOWN then
        local wait = waitText(COOLDOWN - (now - last))
        local lastRead = SPP.db.lastRead
        if lastRead and lastRead >= last - 5 then
            return string.format("scan data was saved %s ago. Available again in %s.", ago(now - lastRead), wait),
                "15-minute rule"
        end
        return string.format("a scan was requested %s ago. Available again in %s.", ago(now - last), wait),
            "15-minute rule"
    end
    if st.req and not st.handled and GetTime() - st.req.g < ANSWER_WAIT then
        return "waiting for the server to answer a scan request.", "waiting for an answer"
    end
    if C.IsThrottledMessageSystemReady and not C.IsThrottledMessageSystemReady() then
        return "the auction house is busy. Try again in a moment.", "auction house busy"
    end
    if buyScreenShown() then
        return "a buy screen is open. Close it first.", "buy screen open"
    end
    return nil
end

local function send(kind)
    st.mineNext = kind      -- the hook in Watch.lua labels the request with this
    local ok, err = pcall(C.ReplicateItems)
    if not ok then
        st.mineNext = nil
        SPP.print("could not start the scan: " .. tostring(err))
    end
    return ok
end

-- Text for /spp status.
function A.statusText()
    local on = SPP.db.opt.auto ~= false
    local last = SPP.db.lastRequest
    local nextText
    if last and time() - last < COOLDOWN then
        nextText = "Next scan allowed at " .. date("%H:%M", last + COOLDOWN) .. " (15-minute rule)."
    else
        nextText = "A scan is allowed now."
    end
    return "auto scan: " .. (on and "on" or "off") .. ". " .. nextText
end

function A.onShow()
    st.lastActivity = GetTime()
    lastTick = 0
    visit = {
        t = time(), g = GetTime(), seen = "", auto = "closed before 15 s",
        idleMax = 0, hooks = hooked .. " of " .. #ACTIVITY,
    }
end

function A.onClose()
    if not visit then return end
    visit.g = nil
    local log = SPP.db.autoLog
    log[#log + 1] = visit
    while #log > MAX_LOG do table.remove(log, 1) end
    visit = nil
end

-- Called by Watch.lua's hook whenever anyone asks for a full scan.
function A.onRequest(by)
    if not visit or visit.seenAt then return end
    visit.seen = by
    visit.seenAt = round1(GetTime() - visit.g)
    if visit.auto ~= "sent" then visit.auto = "not needed" end
end

-- Called about 4 times a second by Watch.lua while the auction house is open and nothing is being read.
function A.tick()
    if not visit then return end
    local now = GetTime()
    if now - lastTick < 1 then return end
    lastTick = now
    local idle = now - (st.lastActivity or visit.g)
    if idle > visit.idleMax then visit.idleMax = round1(idle) end
    if not visit.buyFrames and _G.AuctionHouseFrame then visit.buyFrames = buyFramesText() end
    if visit.auto == "sent" or visit.seenAt then return end
    if SPP.db.opt.auto == false then visit.auto = "turned off"; return end
    if now - visit.g < OPEN_WAIT then return end
    local _, code = blocked()
    if code then visit.auto = code; return end
    if idle < IDLE_WAIT then visit.auto = "waiting for 10 s idle"; return end
    visit.auto = "sent"
    visit.autoAt = round1(now - visit.g)
    if send("auto") then
        if SPP.db.opt.chat ~= false then SPP.print("no scan started in 15 s, so I started one.") end
    else
        visit.auto = "send failed"
    end
end

SPP.onLoad[#SPP.onLoad + 1] = function()
    if not (C and C.ReplicateItems) then return end
    for _, name in ipairs(ACTIVITY) do
        if type(C[name]) == "function" then
            hooksecurefunc(C, name, markActive)
            hooked = hooked + 1
        end
    end
end

SPP.cmds["scan"] = function()
    local why = blocked()
    if why then
        SPP.print("Scan is off: " .. why)
        return
    end
    if send(true) then SPP.print("full scan requested.") end
end

SPP.cmds["auto"] = function(rest)
    if rest == "on" then
        SPP.db.opt.auto = true
        SPP.print("auto scan is on: if no scan starts within 15 s of opening the auction house, I start one.")
    elseif rest == "off" then
        SPP.db.opt.auto = false
        SPP.print("auto scan is off. Scans by other addons are still saved.")
    else
        SPP.print("/spp auto on | off    (" .. A.statusText() .. ")")
    end
end
