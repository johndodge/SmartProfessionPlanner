-- Smart Profession Planner, scan\Reader.lua
-- Reads the full-scan rows in small time slices and adds them up per item and per price.
-- Field positions in GetReplicateItemInfo (checked in phase 0):
--   3 = stack size, 10 = buyout of the WHOLE stack (copper), 14 = seller (filled only for
--   your own auctions), 17 = item id.

local ADDON, SPP = ...

local C = C_AuctionHouse
local R = {}
SPP.Reader = R

local SLICE_MS = 4

-- Start reading. `info` = { by = "addon names", requestTime = unix seconds or nil }
function R.start(info)
    local st = SPP.state
    local n = C.GetNumReplicateItems() or 0
    local me = UnitName("player") or ""
    st.read = {
        n = n, i = 0, me = me, agg = {},
        items = 0, valid = 0, noItem = 0, bidOnly = 0, own = 0,
        t = time(), g0 = GetTime(), p0 = debugprofilestop(), frames = 0,
        by = info.by or "unseen", requestTime = info.requestTime, requestG = info.requestG,
        char = me,
    }
    st.phase = "reading"
    SPP.Panel.ensureRunning()
    if SPP.db.opt.chat then SPP.print("reading " .. n .. " auctions...") end
end

function R.abort(reason)
    local st = SPP.state
    local r = st.read
    if not r then return end
    local pct = r.n > 0 and math.floor(100 * r.i / r.n) or 0
    SPP.Store.log({ t = r.t, rows = r.n, items = 0, result = "cut short at " .. pct .. "% (" .. (reason or "auction house closed") .. ")" })
    SPP.print("scan not saved: cut short at " .. pct .. "%. Keep the auction house open until it says saved.")
    st.read = nil
    st.phase = nil
    SPP.Panel.failed()
end

-- Called every frame while st.phase == "reading".
function R.step()
    local st = SPP.state
    local r = st.read
    r.frames = r.frames + 1
    local stopAt = debugprofilestop() + SLICE_MS
    local agg, me = r.agg, r.me
    local meLen = #me
    local i, n = r.i, r.n
    local floor = math.floor
    while i < n do
        local _, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, ownerFull, _, itemID =
            C.GetReplicateItemInfo(i)
        if not itemID or not count or count < 1 then
            r.noItem = r.noItem + 1
        elseif not buyout or buyout <= 0 then
            r.bidOnly = r.bidOnly + 1
        elseif owner and owner ~= "" and (owner == me or (ownerFull and ownerFull:sub(1, meLen) == me)) then
            r.own = r.own + 1
        else
            local unit = floor(buyout / count + 0.5)
            if unit < 1 then unit = 1 end
            local it = agg[itemID]
            if not it then
                it = { u = {}, a = {}, units = 0, auc = 0, max = 0 }
                agg[itemID] = it
                r.items = r.items + 1
            end
            it.u[unit] = (it.u[unit] or 0) + count
            it.a[unit] = (it.a[unit] or 0) + 1
            it.units = it.units + count
            it.auc = it.auc + 1
            if count > it.max then it.max = count end
            r.valid = r.valid + 1
        end
        i = i + 1
        if i % 200 == 0 and debugprofilestop() > stopAt then break end
    end
    r.i = i
    if i >= n then
        r.rowsAtEnd = C.GetNumReplicateItems() or 0
        r.readMs = floor(debugprofilestop() - r.p0)
        SPP.Store.begin(r)
    end
end
