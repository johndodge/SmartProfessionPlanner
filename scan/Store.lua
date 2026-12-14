-- Smart Profession Planner, scan\Store.lua
-- Checks a finished read, builds the saved item lines in small time slices, and replaces
-- the realm's snapshot in one go. A bad scan never overwrites a good one.
--
-- Item line:  "<total units>|<total auctions>|<largest stack>|<price:units:auctions,...>"
-- Price is copper per unit. Levels are listed cheapest first.

local ADDON, SPP = ...

local S = {}
SPP.Store = S

local SLICE_MS = 4
local MAX_LEVELS = 100      -- most price levels kept per item
local COVER_UNITS = 2000    -- stop adding levels once this many units are covered
local MAX_LOG = 20
local SMALL_FRACTION = 0.5  -- a scan smaller than this share of the last one is held back once
local MAX_NO_ITEM = 0.2     -- more than this share of rows without an item = bad scan

-- How long the bar should take: the average of the last 5 scans plus 10%.
-- With no history yet, a guess of 40 seconds (the first real scan measured about 30).
function SPP.expectedSeconds()
    local d = SPP.db.durations
    if not d or #d == 0 then return 40 * 1.1 end
    local sum = 0
    for i = 1, #d do sum = sum + d[i] end
    return (sum / #d) * 1.1
end

function S.log(entry)
    local log = SPP.db.log
    log[#log + 1] = entry
    while #log > MAX_LOG do table.remove(log, 1) end
end

local function reject(r, result)
    S.log({ t = r.t, rows = r.n, items = r.items, result = result })
    SPP.print("scan not saved: " .. result)
    SPP.state.read = nil
    SPP.state.build = nil
    SPP.state.phase = nil
    SPP.Panel.failed()
end

-- Checks, then start building. Called by the Reader when every row has been read.
function S.begin(r)
    local st = SPP.state
    st.read = nil
    if r.n == 0 then return reject(r, "empty answer") end
    if r.items == 0 then return reject(r, "no auctions with a buyout") end
    if r.noItem / r.n > MAX_NO_ITEM then
        return reject(r, "game returned rows without items (" .. r.noItem .. " of " .. r.n .. ")")
    end
    local key = SPP.realmKey()
    local realm = SPP.db.realms[key]
    local prev = realm and realm.scan
    if prev and prev.items and prev.read then
        local small = r.items < prev.items * SMALL_FRACTION or r.valid < prev.read * SMALL_FRACTION
        if small and not realm.smallStrike then
            realm.smallStrike = time()
            return reject(r, "much smaller than the last saved scan (" .. r.items .. " items, " .. r.valid ..
                " auctions). Kept the old one. If the next scan is also small, it will be saved.")
        end
    end
    local ids = {}
    for id in pairs(r.agg) do ids[#ids + 1] = id end
    st.build = { r = r, key = key, ids = ids, i = 0, out = {}, bytes = 0,
                 day = math.floor(r.t / 86400), oldHist = realm and realm.hist or {}, hist = {} }
    st.phase = "building"
end

local function buildLine(it)
    local prices = {}
    for p in pairs(it.u) do prices[#prices + 1] = p end
    table.sort(prices)
    local parts, covered = {}, 0
    for k = 1, #prices do
        if #parts >= MAX_LEVELS or covered >= COVER_UNITS then break end
        local p = prices[k]
        parts[#parts + 1] = p .. ":" .. it.u[p] .. ":" .. it.a[p]
        covered = covered + it.u[p]
    end
    return it.units .. "|" .. it.auc .. "|" .. it.max .. "|" .. table.concat(parts, ","), prices[1]
end

-- 7-day price history: "<day>:<lowest>,<day>:<lowest>,..." oldest first, day = floor(unix time / 86400).
-- Used in game for the cautious buy price (the higher of today's lowest and the 7-day average of daily lowests).
local HIST_DAYS = 7
S.HIST_DAYS = HIST_DAYS

function S.histAdd(old, day, low)
    local parts, done = {}, false
    if old then
        for d, p in old:gmatch("(%d+):(%d+)") do
            d, p = tonumber(d), tonumber(p)
            if d > day - HIST_DAYS then
                if d == day then
                    p = math.min(p, low)
                    done = true
                end
                parts[#parts + 1] = d .. ":" .. p
            end
        end
    end
    if not done and low then parts[#parts + 1] = day .. ":" .. low end
    return table.concat(parts, ",")
end

-- Lowest prices per day still inside the 7 days before `day` (inclusive) -> {[day] = low}
function S.histDays(s, day)
    local out = {}
    if not s then return out end
    for d, p in s:gmatch("(%d+):(%d+)") do
        d = tonumber(d)
        if d > day - HIST_DAYS and d <= day then out[d] = tonumber(p) end
    end
    return out
end

-- Called every frame while st.phase == "building".
function S.step()
    local st = SPP.state
    local b = st.build
    local stopAt = debugprofilestop() + SLICE_MS
    local ids, agg, out, hist, oldHist, day = b.ids, b.r.agg, b.out, b.hist, b.oldHist, b.day
    local i, n = b.i, #ids
    while i < n do
        i = i + 1
        local id = ids[i]
        local line, low = buildLine(agg[id])
        out[id] = line
        hist[id] = S.histAdd(oldHist[id], day, low)
        b.bytes = b.bytes + #line + 12
        if i % 50 == 0 and debugprofilestop() > stopAt then break end
    end
    b.i = i
    if i < n then return end

    -- done: replace the snapshot at once
    local r = b.r
    local realm = SPP.db.realms[b.key]
    if not realm then realm = {}; SPP.db.realms[b.key] = realm end
    realm.items = out
    -- items missing from this scan keep their history while it is less than 7 days old
    for id, s in pairs(b.oldHist) do
        if not b.hist[id] then
            local last = tonumber(s:match("(%d+):%d+$"))
            if last and last > b.day - HIST_DAYS then b.hist[id] = s end
        end
    end
    realm.hist = b.hist
    realm.smallStrike = nil
    realm.scan = {
        t = r.t,
        rows = r.n,
        read = r.valid,
        noItem = r.noItem,
        bidOnly = r.bidOnly,
        own = r.own,
        items = r.items,
        mine = (r.by:find("^SmartProfessionPlanner") ~= nil),
        by = r.by,
        char = r.char,
        bytes = b.bytes,
        readMs = r.readMs,
        rowsAtEnd = r.rowsAtEnd,
    }
    S.log({ t = r.t, rows = r.n, items = r.items, result = "saved", by = r.by })
    SPP.db.lastRead = r.t
    -- remember how long this scan took (request to saved), for the top-of-screen bar
    if r.requestG then
        local took = GetTime() - r.requestG
        if took > 1 and took < 600 then
            local d = SPP.db.durations
            d[#d + 1] = math.floor(took * 10 + 0.5) / 10
            while #d > 5 do table.remove(d, 1) end
        end
    end
    st.build = nil
    st.phase = nil
    SPP.Panel.saved()
    SPP.print(string.format("saved %d items from %d auctions (about %.1f MB). Type /reload to write the file.",
        r.items, r.valid, b.bytes / 1000000))
end
