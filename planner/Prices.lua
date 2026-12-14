-- Smart Profession Planner, planner\Prices.lua
-- Live prices for the in-game planner, with the same rules as Planner.buy() in forever_prof_planner.py.
-- Pure Lua (no frames), so the tests run it: everything it reads is passed in to Prices.new().
--
--   scan     this realm's saved scan: { items = {[id] = "units|auctions|largest stack|price:units:auctions,..."},
--            hist = {[id] = "day:low,..."}, scan = { t = unix time } }, or nil
--   auc      function(id) -> lowest price, age in days (Auctionator), or nil
--   data     SPP_DATA (items: {name, vendor price, vendor, "also sold by" note}; consts)
--   now      unix time
--   own      function(id) -> how many you have (bags, bank, mailbox), or nil. Game only: they count at 80% of their
--            price in the planner (John, Dec 13, 2026). Leave it out and nothing is owned (the parity tests).

local ADDON, SPP = ...
SPP = SPP or {}

local Prices = {}
Prices.__index = Prices
SPP.Prices = Prices

local floor, min, max = math.floor, math.min, math.max

-- Cost of qty units off a price ladder (cheapest rung first). Same sum as depth_cost() in the Python planner.
-- levels: { {price, units}, ... }, total: all units listed (can be more than the rungs saved).
function Prices.depthCost(levels, total, qty)
    local need, cost, got = qty, 0, 0
    for i = 1, #levels do
        local p, u = levels[i][1], levels[i][2]
        local t = min(u, need)
        cost = cost + p * t
        need = need - t
        got = got + u
        if need <= 0 then return cost, 0 end
    end
    local last = levels[#levels][1]
    local t = min(need, max(0, total - got))
    cost = cost + last * t
    need = need - t
    if need > 0 then cost = cost + need * last * (1 + need / qty) end
    return cost, need
end

-- "units|auctions|largest stack|p:u:a,..." -> { total, stack, levels }
function Prices.parseLine(line)
    local units, _, stack, rest = line:match("^(%d+)|(%d+)|(%d+)|(.*)$")
    if not units then return nil end
    local levels = {}
    for p, u in rest:gmatch("(%d+):(%d+):%d+") do levels[#levels + 1] = { tonumber(p), tonumber(u) } end
    if #levels == 0 then return nil end
    return { total = tonumber(units), stack = tonumber(stack), levels = levels }
end

-- extra (game only, optional): { known = function(recipeId), bound = function(itemId) } for recipes you know and
-- recipe items that can't be sold (bind when picked up)
function Prices.new(scan, auc, data, now, own, extra)
    local c = data.consts
    local self = setmetatable({ scan = scan, auc = auc, data = data, now = now, c = c, own = own, ownCache = {},
                                 extra = extra,
                                 cache = {}, ahCache = {}, counts = { scan = 0, auctionator = 0, vendor = 0 } }, Prices)
    local t = scan and scan.scan and scan.scan.t
    self.scanAge = t and (now - t) or nil
    self.fresh = scan and scan.items and t and (now - t) <= c.maxDepthHours * 3600 or false
    self.today = floor(now / 86400)
    return self
end

-- Average of the daily lowest prices over the last 7 days (the addon's own scans), or nil
function Prices:avg7(id)
    local s = self.scan and self.scan.hist and self.scan.hist[id]
    if not s then return nil end
    local sum, n, today, days = 0, 0, self.today, self.c.avgDays
    for d, p in s:gmatch("(%d+):(%d+)") do
        d = tonumber(d)
        if d > today - days and d <= today then
            sum = sum + tonumber(p)
            n = n + 1
        end
    end
    return n > 0 and sum / n or nil
end

-- Today's auction house price -> { low, listed, age, line } or nil
function Prices:ah(id)
    local hit = self.ahCache[id]
    if hit ~= nil then return hit or nil end
    local res
    local raw = self.fresh and self.scan.items[id]
    local line = raw and Prices.parseLine(raw)
    if line then
        res = { low = line.levels[1][1], listed = line.total, age = 0, line = line, from = "scan" }
    elseif self.auc and not self.fresh then
        -- A fresh full scan that doesn't list the item means none are for sale now (John, Dec 14, 2026): don't
        -- fall back to Auctionator's older price as if it could be bought.
        local price, age = self.auc(id)
        if price and price > 0 and (age or 0) <= self.c.maxPriceAge then
            res = { low = price, listed = nil, age = age or 0, from = "auctionator" }
        end
    end
    self.ahCache[id] = res or false
    return res
end

-- The cautious price: the higher of today's lowest and the 7-day average -> { buy, low, listed, age } or nil
function Prices:cautious(id)
    local a = self:ah(id)
    if not a or not a.low or a.low <= 0 then return nil end
    local avg = self:avg7(id)
    return { buy = avg and max(a.low, avg) or a.low, low = a.low, listed = a.listed, age = a.age }
end

-- Cheapest way to buy one unit -> { price, low, src, listed, note, ladder } or nil (same rules as Python buy())
function Prices:buy(id)
    local hit = self.cache[id]
    if hit ~= nil then return hit or nil end
    local st = self.data.items[id]
    local best
    local a = self:ah(id)
    if a and a.line and a.line.stack > 1 then
        -- real listings: price about 100 units off the ladder (the shopping list re-prices the real quantity)
        local ref = self.c.depthRef
        local cost = Prices.depthCost(a.line.levels, a.line.total, ref)
        best = { price = cost / ref, low = a.low, src = "AH", listed = a.line.total, note = "", ladder = a.line.levels }
    elseif a then
        local cz = self:cautious(id)
        if cz then
            local note = ""
            if cz.age and cz.age > 0 then note = "last seen " .. cz.age .. " day(s) ago" end
            best = { price = cz.buy, low = cz.low, src = "AH", listed = cz.listed, note = note }
        end
    end
    if st and st[2] then
        local v = { price = st[2], src = "Vendor", note = st[3] or "vendor" }
        if not best or v.price <= best.price then best = v end      -- a tie goes to the vendor
    end
    if best and best.src == "AH" and st and st[4] and st[4] ~= "" then
        best.note = (best.note ~= "" and (best.note .. "; ") or "") .. st[4]
    end
    if best then
        local k = best.src == "Vendor" and "vendor" or (a and a.from) or "auctionator"
        self.counts[k] = self.counts[k] + 1
    end
    self.cache[id] = best or false
    return best
end

-- Does this character already know the recipe? (false when the planner isn't told)
function Prices:knows(recipeId)
    return self.extra and self.extra.known and self.extra.known(recipeId) and true or false
end

-- Is the item bound when picked up (so it can't be sold)?
function Prices:isBound(itemId)
    return self.extra and self.extra.bound and self.extra.bound(itemId) and true or false
end

-- How many of an item you have (0 when the planner isn't told)
function Prices:owned(id)
    local n = self.ownCache[id]
    if n == nil then
        n = self.own and tonumber(self.own(id)) or 0
        if n < 0 then n = 0 end
        self.ownCache[id] = n
    end
    return n
end

-- What one unit brings in: list it under today's lowest, then the auction house takes its cut
function Prices:sell(low)
    return low * (1 - self.c.undercut) * (1 - self.c.ahCut)
end

local function ago(sec)
    if sec < 3600 then return floor(sec / 60) .. " min ago" end
    if sec < 172800 then return floor(sec / 3600) .. " h ago" end
    return floor(sec / 86400) .. " days ago"
end

-- One line for the window: where the prices come from
function Prices:dataTime()
    if self.fresh then
        return "Prices: full scan " .. ago(self.scanAge) .. ". Items not in it use Auctionator."
    end
    if self.scanAge then
        return "Your last full scan is " .. ago(self.scanAge) .. ": prices use Auctionator's cautious estimate. " ..
            "Open the auction house for a fresh scan."
    end
    return "No full scan saved yet: prices use Auctionator's cautious estimate. Open the auction house for a scan."
end
