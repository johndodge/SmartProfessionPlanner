-- Smart Profession Planner, scan\Watch.lua
-- Listens for full auction house scans started by ANY addon (or by Auto.lua) and starts the
-- Reader when the data has arrived.
-- The event handler must stay tiny: the event can fire 100,000+ times after a scan.

local ADDON, SPP = ...

local C = C_AuctionHouse
local START_DELAY = 1     -- seconds after the first "data arrived" event
local SETTLE = 3          -- fallback: seconds without events before reading unseen data

local st = SPP.state
st.ahOpen = false
st.req = nil          -- last request seen: { g, t, by }
st.firstEv = nil      -- GetTime() of the first event after the request
st.lastEv = 0
st.evSinceRead = 0
st.handled = false    -- true once the data for st.req has been read
st.lastReadRows = nil

local function addonsInStack(stack)
    local seen, list = {}, {}
    for a in stack:gmatch("AddOns[\\/]([^\\/]+)[\\/]") do
        if a ~= ADDON and not seen[a] then
            seen[a] = true
            list[#list + 1] = a
        end
    end
    return list
end

-- Runs right after anyone calls C_AuctionHouse.ReplicateItems (the full scan request).
local function onRequest()
    local by = addonsInStack(debugstack(1, 8, 0) or "")
    local byText = table.concat(by, ",")
    if st.mineNext then
        byText = (st.mineNext == "auto") and "SmartProfessionPlanner (auto)" or "SmartProfessionPlanner"
        st.mineNext = nil
    end
    if byText == "" then byText = "unknown" end
    st.req = { g = GetTime(), t = time(), by = byText }
    st.firstEv = nil
    st.handled = false
    SPP.db.lastRequest = st.req.t
    if st.ahOpen then SPP.Panel.start() end
    SPP.Auto.onRequest(byText)
end

local function onEvent(_, event)
    if event == "REPLICATE_ITEM_LIST_UPDATE" then
        local now = GetTime()
        st.lastEv = now
        st.evSinceRead = st.evSinceRead + 1
        if not st.firstEv then st.firstEv = now end
    elseif event == "AUCTION_HOUSE_SHOW" then
        st.ahOpen = true
        st.openedAt = GetTime()
        SPP.Auto.onShow()
    elseif event == "AUCTION_HOUSE_CLOSED" then
        st.ahOpen = false
        SPP.Auto.onClose()
        SPP.Panel.cancel()
        if st.phase == "reading" then
            SPP.Reader.abort("auction house closed")
        elseif st.req and not st.handled and not st.phase then
            -- closed after the request but before the data arrived: give this request up, so data
            -- that shows up later is not read by mistake, and record it in the scan log
            st.handled = true
            SPP.Store.log({ t = st.req.t, rows = 0, items = 0, by = st.req.by,
                result = "auction house closed before the data arrived. Nothing saved, the old scan was kept." })
        end
    end
end

local function startRead(by, requestTime, requestG)
    st.lastBy, st.lastReadAt = by, GetTime()
    st.handled = true
    st.evSinceRead = 0
    st.lastReadRows = C.GetNumReplicateItems() or 0
    SPP.Reader.start({ by = by, requestTime = requestTime, requestG = requestG })
end

local sinceTick = 0
local function onUpdate(_, elapsed)
    if st.phase == "reading" then SPP.Reader.step(); return end
    if st.phase == "building" then SPP.Store.step(); return end

    sinceTick = sinceTick + elapsed
    if sinceTick < 0.25 then return end
    sinceTick = 0
    if not st.ahOpen then return end
    SPP.Auto.tick()

    local now = GetTime()
    -- Normal path: we saw the request, and the first "data arrived" event came.
    if st.req and not st.handled and st.firstEv and (now - st.firstEv) >= START_DELAY then
        if (C.GetNumReplicateItems() or 0) > 0 then
            startRead(st.req.by ~= "" and st.req.by or "unknown", st.req.t, st.req.g)
        end
        return
    end
    -- Fallback: new data arrived but we never saw the request (an addon kept its own copy of
    -- the function). Needs events since the last read, quiet for SETTLE seconds, and a new row count.
    if st.evSinceRead > 0 and (now - st.lastEv) >= SETTLE then
        local n = C.GetNumReplicateItems() or 0
        if n > 0 and n ~= st.lastReadRows then
            -- more rows came in during a read we just did: read again, and keep who asked for that scan
            local again = st.lastReadAt and (now - st.lastReadAt) < 60 and st.lastBy
            startRead(again or "unseen", nil)
        end
    end
end

SPP.onLoad[#SPP.onLoad + 1] = function()
    if not (C and C.ReplicateItems and C.GetReplicateItemInfo) then
        SPP.print("this game has no full auction house scan function. Nothing will be saved.")
        return
    end
    hooksecurefunc(C, "ReplicateItems", onRequest)
    local f = CreateFrame("Frame")
    f:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    f:RegisterEvent("AUCTION_HOUSE_SHOW")
    f:RegisterEvent("AUCTION_HOUSE_CLOSED")
    f:SetScript("OnEvent", onEvent)
    f:SetScript("OnUpdate", onUpdate)
end
