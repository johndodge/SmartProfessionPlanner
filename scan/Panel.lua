-- Smart Profession Planner, scan\Panel.lua
-- A thin bar along the very top edge of the game screen that shows a scan is happening.
--   It fills from empty to full over the usual scan time (average of the last 5 scans + 10%).
--   If the scan takes longer, it waits at 98% until the scan is done.
--   Green and fading = saved.   Red and fading = not saved.
-- It cannot be clicked, and it is hidden when nothing is happening.
-- /spp bar on|off|test

local ADDON, SPP = ...

local P = {}
SPP.Panel = P

local HEIGHT = 4
local HOLD = 0.98           -- the bar waits here if the scan is slower than usual
local GIVE_UP_FACTOR = 4    -- hide if nothing happened after this many times the usual time
local RUN_COLOR = { 0.25, 0.65, 1.00 }
local SAVED_COLOR = { 0.30, 0.90, 0.40 }
local FAILED_COLOR = { 1.00, 0.30, 0.30 }
local FADE_SECONDS = { saved = 3, failed = 4 }

local f, bg, fill
local mode = nil            -- nil, "running", "saved", "failed"
local t0, expected, shown = 0, 40, 0
local demo = nil

local function setColor(tex, r, g, b, a)
    if tex.SetColorTexture then tex:SetColorTexture(r, g, b, a) else tex:SetTexture(r, g, b, a) end
end

local function enabled()
    return SPP.db and SPP.db.opt.indicator ~= false
end

local function place(width)
    fill:ClearAllPoints()
    if width <= 0 then fill:Hide(); return end
    fill:Show()
    fill:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    fill:SetWidth(width)
end

local function hide()
    mode = nil
    demo = nil
    if f then f:Hide() end
end

local function onUpdate()
    local now = GetTime()
    local w = f:GetWidth()
    if demo and now - demo > 7 then
        P.saved()                    -- while demo is still set, so it turns green even with the bar off
        demo = nil
    end
    if mode == "running" then
        local e = now - t0
        if e > expected * GIVE_UP_FACTOR then hide(); return end
        local x = e / expected
        if x > HOLD then x = HOLD end
        shown = x
        fill:SetAlpha(1)
        place(w * x)
    elseif mode == "saved" or mode == "failed" then
        local dur = FADE_SECONDS[mode]
        local e = now - t0
        if e > dur then hide(); return end
        local a = 1
        if e > dur * 0.5 then a = 1 - (e - dur * 0.5) / (dur * 0.5) end
        fill:SetAlpha(a)
        -- saved fills to the end; failed stays where it stopped
        place(w * (mode == "saved" and 1 or shown))
    end
end

local function ensure()
    if f then return end
    f = CreateFrame("Frame", nil, UIParent)
    f:SetFrameStrata("TOOLTIP")
    f:SetHeight(HEIGHT)
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    f:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", 0, 0)
    f:EnableMouse(false)
    bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(f)
    setColor(bg, 0, 0, 0, 0.35)
    fill = f:CreateTexture(nil, "ARTWORK")
    fill:SetHeight(HEIGHT)
    f:Hide()
    f:SetScript("OnUpdate", onUpdate)
end

local function setMode(m, color)
    ensure()
    mode = m
    t0 = GetTime()
    setColor(fill, color[1], color[2], color[3], 1)
    f:Show()   -- a hidden frame never runs its update, so always show it
end

-- A scan was requested: start filling.
function P.start()
    if not enabled() then return end
    expected = SPP.expectedSeconds and SPP.expectedSeconds() or 44
    shown = 0
    setMode("running", RUN_COLOR)
end

-- Reading began without a request being seen (rare): start the bar now if it is not running.
function P.ensureRunning()
    if mode ~= "running" then P.start() end
end

function P.saved()
    if not enabled() and not demo then return end
    setMode("saved", SAVED_COLOR)
end

function P.failed()
    if not enabled() then return end
    setMode("failed", FAILED_COLOR)
end

-- The auction house closed before any data was read: drop the bar.
function P.cancel()
    if mode == "running" then hide() end
end

SPP.cmds["bar"] = function(rest)
    if rest == "off" then
        SPP.db.opt.indicator = false
        hide()
        SPP.print("top-of-screen bar is off.")
    elseif rest == "on" then
        SPP.db.opt.indicator = true
        SPP.print("top-of-screen bar is on.")
    elseif rest == "test" then
        expected = 6
        shown = 0
        demo = GetTime()
        setMode("running", RUN_COLOR)
        SPP.print("showing a 7 second demo along the top edge of the screen.")
    else
        SPP.print("/spp bar on | off | test    (now " .. (enabled() and "on" or "off") .. ")")
    end
end
