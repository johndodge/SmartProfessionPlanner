-- Smart Profession Planner, planner\Planner.lua
-- The route maths, ported from the retired web page's JavaScript planner (Dec 2026).
-- This is the second copy of the planner (Python, Lua). Any change to routing, costs, craft counts,
-- the shopping list or resale must be made in both, and the parity tests must pass. Exception, game only: items
-- you already have count at 80% of their price (Planner.OWN_VALUE).
-- Pure Lua (no frames). It takes the static data (SPP_DATA) and a prices object (planner\Prices.lua).
--
-- Options o: { conf = 0.95, wo = 0..5, charLevel = number or nil, src = { trainer = true, ah = true, vendor = true } }
-- If o.yield is set, it is called now and then during long loops (the window runs the plan in a coroutine).

local ADDON, SPP = ...
SPP = SPP or {}

local Planner = {}
Planner.__index = Planner
SPP.Planner = Planner

local floor, ceil, min, max, huge = math.floor, math.ceil, math.min, math.max, math.huge
local SOURCES = { "trainer", "ah", "vendor" }
Planner.SOURCES = SOURCES
Planner.SOURCE_NAMES = { trainer = "Standard trainer", ah = "Auction house", vendor = "Vendor" }

-- Recipe records for one profession, built once from the static data:
-- r = { id, name, learn, yellow, green, grey, out, oc, rg = {{item, qty}}, tools, acq, item, station, tb }
function Planner.prof(data, pid)
    data._profs = data._profs or {}
    local P = data._profs[pid]
    if P then return P end
    local src = data.profs[pid]
    if not src then return nil end
    local recs, producers = {}, {}
    for i, a in ipairs(src.recipes) do
        local acq = {}
        for j, o in ipairs(a[11]) do
            acq[j] = { cost = o[1], how = o[2], kind = o[3], lvl = o[4], flags = o[5] }
        end
        local r = { id = a[1], name = a[2], learn = a[3], yellow = a[4], green = a[5], grey = a[6], out = a[7],
                    oc = a[8], rg = a[9], tools = a[10], acq = acq, item = a[12] or "", station = a[13] or 0,
                    tb = a[14] or 0 }
        recs[i] = r
        if r.out ~= 0 then
            local l = producers[r.out]
            if not l then l = {}; producers[r.out] = l end
            l[#l + 1] = r
        end
    end
    P = { pid = pid, name = src.name, recipes = recs, producers = producers }
    data._profs[pid] = P
    return P
end

function Planner.new(data, prices, pid, o)
    local self = setmetatable({ data = data, prices = prices, pid = pid, o = o, P = Planner.prof(data, pid),
                                acqCache = {}, unitCache = {}, c = data.consts }, Planner)
    return self
end

function Planner:tick()
    if self.o.yield then self.o.yield() end
end

function Planner:chance(r, k)
    if k < r.learn or k >= r.grey then return 0 end
    if k < r.yellow or r.grey <= r.yellow then return 1 end
    return min(1, (r.grey - k) / (r.grey - r.yellow) + self.c.woPerRank * self.o.wo)
end

-- Every way to learn a recipe: the static ones, plus the auction house if the recipe item has a price
-- (the cautious price, as for materials: John's choice, Dec 9, 2026)
function Planner:options(r)
    local opts = r.acq
    if r.tb and r.tb ~= 0 then
        local a = self.prices:cautious(r.tb)
        if a then
            local how = "Auction house"
            if a.listed then
                how = how .. " (" .. a.listed .. " listed at any price"
                if a.age and a.age > 0 then
                    how = how .. ", seen " .. a.age .. " day" .. (a.age > 1 and "s" or "") .. " ago)"
                else
                    how = how .. ")"
                end
            end
            local all = {}
            for i = 1, #opts do all[i] = opts[i] end
            all[#all + 1] = { cost = a.buy, how = how, kind = "ah", lvl = 0,
                              flags = (a.listed == 0) and { "none listed in latest scan" } or {} }
            opts = all
        end
    end
    return opts
end

-- Cheapest way to learn with the allowed sources. Recipes known when you learn the profession are always allowed.
function Planner.choose(opts, src, charLevel)
    local best
    for _, a in ipairs(opts) do
        if a.kind == "known" or src[a.kind] then
            local flags = {}
            for i = 1, #a.flags do flags[i] = a.flags[i] end
            if a.lvl and a.lvl ~= 0 and charLevel and a.lvl > charLevel + 10 then
                flags[#flags + 1] = "vendor is level " .. a.lvl .. " - zone may be dangerous at level " .. charLevel
            end
            local c = { cost = a.cost, how = a.how, kind = a.kind, lvl = a.lvl, flags = flags }
            if not best or c.cost < best.cost or (c.cost == best.cost and #c.flags < #best.flags) then best = c end
        end
    end
    return best
end

function Planner:acquire(r)
    local hit = self.acqCache[r.id]
    if hit ~= nil then return hit or nil end
    local best = Planner.choose(self:options(r), self.o.src, self.o.charLevel)
    local pr = self.prices
    if pr.knows and pr:knows(r.id) then
        -- you already know it (John, Dec 14, 2026): nothing to pay
        best = { cost = 0, how = "You already know it", kind = "known", lvl = 0, flags = {} }
    elseif r.tb and r.tb ~= 0 and pr.owned and pr:owned(r.tb) >= 1 then
        -- you have the recipe item (John, Dec 14, 2026): free if it can't be sold, else 80% of its price
        local bop = pr.isBound and pr:isBound(r.tb)
        best = { cost = bop and 0 or ((best and best.cost or 0) * Planner.OWN_VALUE), kind = "known", lvl = 0,
                 flags = {}, own = true,
                 how = bop and "You have the recipe (it can't be sold, so it's free)"
                     or ("You have the recipe (counts at " .. floor(Planner.OWN_VALUE * 100 + 0.5) .. "% of its price)") }
    end
    self.acqCache[r.id] = best or false
    return best
end

-- Items you already have (bags, bank, mailbox) count at this share of what they would cost you otherwise
-- (John, Dec 13, 2026: selling them isn't worth the bother, so using them is a little better than buying).
-- Game only: the Python planner has no bags, and the parity tests run with nothing owned.
Planner.OWN_VALUE = 0.8

-- How many of an item you have (0 when the prices object doesn't know: the parity tests' fixed prices)
local function owned(prices, id)
    return prices.owned and prices:owned(id) or 0
end

-- Price of one unit of an item, buying or crafting (up to 3 levels deep) -> { cost, how = "buy"|"craft", b | r }.
-- mkt = true: this item at the market price (what more of it costs once yours are used up; its materials still count
-- what you have). mkt = "pure": no owned item anywhere (what an item you have is worth). Without mkt, the items you
-- have make the price cheaper, as if about 100 were used (the same amount the price ladder is read at).
function Planner:unit(item, skill, depth, seen, mkt)
    depth = depth or 0
    if not mkt then
        local m = self:unit(item, skill, depth, seen, true)
        local n = m and owned(self.prices, item) or 0
        if n <= 0 then return m end
        local key = item .. "|" .. skill .. "|own"
        local hit = self.unitCache[key]
        if hit then return hit end
        local q = self.c.depthRef
        local t = min(n, q)
        hit = { cost = m.cost * (1 - (1 - Planner.OWN_VALUE) * t / q), how = m.how, b = m.b, r = m.r, own = n }
        self.unitCache[key] = hit
        return hit
    end
    local key = item .. "|" .. skill .. (mkt == "pure" and "|pure" or "")
    local hit = self.unitCache[key]
    if hit ~= nil then return hit or nil end
    local best
    local b = self.prices:buy(item)
    if b then best = { cost = b.price, how = "buy", b = b } end
    local inSeen = false
    if seen then for i = 1, #seen do if seen[i] == item then inSeen = true end end end
    if depth < 3 and not inSeen then
        for _, r in ipairs(self.P.producers[item] or {}) do
            if r.learn <= skill then
                local a = self:acquire(r)
                if a and (a.kind == "known" or a.kind == "trainer") then
                    local total, ok = 0, true
                    local seen2 = {}
                    if seen then for i = 1, #seen do seen2[i] = seen[i] end end
                    seen2[#seen2 + 1] = item
                    for _, g in ipairs(r.rg) do
                        local u = self:unit(g[1], skill, depth + 1, seen2, mkt == "pure" and "pure" or nil)
                        if not u then ok = false; break end
                        total = total + u.cost * g[2]
                    end
                    if ok then
                        local per = total / r.oc
                        if not best or per < best.cost - 0.5 then best = { cost = per, how = "craft", r = r } end
                    end
                end
            end
        end
    end
    self.unitCache[key] = best or false
    return best
end

function Planner:craftCost(r, skill)
    local t = 0
    for _, g in ipairs(r.rg) do
        local u = self:unit(g[1], skill)
        if not u then return nil end
        t = t + u.cost * g[2]
    end
    return t
end

function Planner:expected(r, a, b)
    local e = 0
    for k = a, b - 1 do e = e + 1 / self:chance(r, k) end
    return e
end

local function probsOf(self, r, a, b)
    local probs, all = {}, true
    for k = a, b - 1 do
        local p = self:chance(r, k)
        probs[#probs + 1] = p
        if p < 1 then all = false end
    end
    return probs, all
end

-- One more craft: the chance of being at each skill point. dist[1] = still at a, dist[#dist] = reached b.
local function stepDist(dist, probs)
    local n = #dist
    local nw = {}
    for i = 1, n do nw[i] = 0 end
    nw[n] = dist[n]
    for i = 1, #probs do
        local d = dist[i]
        if d ~= 0 then
            nw[i + 1] = nw[i + 1] + d * probs[i]
            nw[i] = nw[i] + d * (1 - probs[i])
        end
    end
    return nw
end

-- Chance of getting from a to b within n crafts
function Planner:finishChance(r, a, b, n)
    local probs, all = probsOf(self, r, a, b)
    if all then return n >= b - a and 1 or 0 end
    local dist = {}
    for i = 1, b - a + 1 do dist[i] = 0 end
    dist[1] = 1
    for _ = 1, n do dist = stepDist(dist, probs) end
    return dist[#dist]
end

-- Crafts needed to get from a to b with the given chance
function Planner:craftsFor(r, a, b, conf)
    local probs, all = probsOf(self, r, a, b)
    if all then return b - a end
    local dist = {}
    for i = 1, b - a + 1 do dist[i] = 0 end
    dist[1] = 1
    local exp = 0
    for i = 1, #probs do exp = exp + 1 / probs[i] end
    local n = 0
    while dist[#dist] < conf and n < 50 * exp + 100 do
        dist = stepDist(dist, probs)
        n = n + 1
    end
    return n
end

-- The cheapest path from start to target -> { steps } or { error, reached }
function Planner:plan(start, target)
    local entries = {}
    for _, r in ipairs(self.P.recipes) do
        if not (r.grey <= start or r.learn >= target) then
            local acq = self:acquire(r)
            if acq then
                local lo = max(r.learn, start)
                local cost = self:craftCost(r, lo)
                if cost then
                    local cum = { 0 }
                    for k = lo, min(r.grey, target) - 1 do cum[#cum + 1] = cum[#cum] + 1 / self:chance(r, k) end
                    entries[#entries + 1] = { r = r, acq = acq, cost = cost, lo = lo, cum = cum }
                end
            end
        end
    end
    self:tick()
    local active = {}
    for _, e in ipairs(entries) do
        for k = e.lo, min(e.r.grey, target) - 1 do
            local l = active[k]
            if not l then l = {}; active[k] = l end
            l[#l + 1] = e
        end
    end
    local best, back = { [start] = 0 }, {}
    for a = start, target - 1 do
        local ba = best[a]
        if ba then
            for _, e in ipairs(active[a] or {}) do
                local base, ea, top = ba + e.acq.cost, e.cum[a - e.lo + 1], min(target, e.r.grey)
                for b = a + 1, top do
                    local c = base + e.cost * (e.cum[b - e.lo + 1] - ea)
                    local cur = best[b] or huge
                    if c < cur - 1e-6 then
                        best[b] = c
                        back[b] = { a = a, e = e }
                    end
                end
            end
            if a % 10 == 0 then self:tick() end
        end
    end
    if not best[target] then
        local reached = start
        for k in pairs(best) do if k > reached then reached = k end end
        return { reached = reached, error = "No affordable recipe found past skill " .. reached ..
            ". Missing prices or recipe sources around that skill." }
    end
    local rev, k = {}, target
    while k ~= start do
        local bk = back[k]
        local last = rev[#rev]
        if last and last.r == bk.e.r and last.a == k then
            last.a = bk.a
        else
            rev[#rev + 1] = { r = bk.e.r, a = bk.a, b = k, acq = bk.e.acq, unitCost = bk.e.cost }
        end
        k = bk.a
    end
    -- each step that crosses a rank cap is split into "before training" and "after training" (Python split_at_caps)
    local steps = {}
    for i = #rev, 1, -1 do
        local s = rev[i]
        local a = s.a
        for _, cut in ipairs({ 75, 150, 225, s.b }) do
            if cut > a and cut <= s.b then
                steps[#steps + 1] = { r = s.r, a = a, b = cut, acq = s.acq, unitCost = s.unitCost }
                a = cut
            end
            if a == s.b then break end
        end
    end
    for _, s in ipairs(steps) do
        s.exp = self:expected(s.r, s.a, s.b)
        s.n90 = self:craftsFor(s.r, s.a, s.b, self.o.conf)
        local m = 1
        for k2 = s.a, s.b - 1 do m = min(m, self:chance(s.r, k2)) end
        s.minP = m
        self:tick()
    end
    return { steps = steps }
end

-- A route as a shopping list. mode "p90" buys for the success chance, "exp" for average luck.
-- Returns buy (+ buyOrder), inv (leftovers), sub (recipes crafted for materials, + subOrder), made (items made),
-- and stepSub: for each step, the materials to craft before it ({ {r, n}, ... }, deepest first). stepSub is for the
-- game's craft list only (John, Dec 12, 2026: craft the bolts a step needs); it changes no total.
function Planner:shopping(steps, mode)
    local inv, buy, buyOrder, sub, subOrder, made, placed = {}, {}, {}, {}, {}, {}, {}
    local stepSub, curStep = {}, 0
    local own, ownUsed, ownCost, ownOrder = {}, {}, {}, {}    -- what you have, and how much of it the route uses
    local get
    local function station(r, skill, depth)       -- one of each camp station the route needs
        local st = r.station
        if st and st ~= 0 and not placed[st] and self:unit(st, skill) then
            placed[st] = true
            get(st, 1, skill, depth + 1)
        end
    end
    get = function(item, qty, skill, depth)
        depth = depth or 0
        local have = inv[item] or 0
        local take = min(have, qty)
        inv[item] = have - take
        qty = qty - take
        if qty <= 1e-9 then return end
        local mine = own[item]
        if mine == nil then mine = owned(self.prices, item) end
        if mine > 0 then
            local m = self:unit(item, skill, 0, nil, "pure")
            local t = min(mine, qty)
            own[item] = mine - t
            if not ownUsed[item] then ownOrder[#ownOrder + 1] = item end
            ownUsed[item] = (ownUsed[item] or 0) + t
            ownCost[item] = (ownCost[item] or 0) + t * (m and m.cost or 0) * Planner.OWN_VALUE
            qty = qty - t
            if qty <= 1e-9 then return end
        else
            own[item] = 0
        end
        local u = self:unit(item, skill, 0, nil, true)
        if u and u.how == "craft" and depth < 4 then
            local r = u.r
            local n = ceil(qty / r.oc)
            local cur = sub[r.id]
            if not cur then
                cur = { r = r, n = 0 }
                sub[r.id] = cur
                subOrder[#subOrder + 1] = r.id
            end
            cur.n = cur.n + n
            station(r, skill, depth)
            for _, g in ipairs(r.rg) do get(g[1], g[2] * n, skill, depth + 1) end
            inv[item] = (inv[item] or 0) + n * r.oc - qty
            local list = stepSub[curStep] or {}           -- after its own materials, so the deepest come first
            stepSub[curStep] = list
            local e
            for _, x in ipairs(list) do if x.r == r then e = x end end
            if e then e.n = e.n + n else list[#list + 1] = { r = r, n = n } end
        else
            if not buy[item] then buyOrder[#buyOrder + 1] = item end
            buy[item] = (buy[item] or 0) + qty
        end
    end
    for si, s in ipairs(steps) do
        curStep = si
        local r = s.r
        local n = (mode == "p90") and s.n90 or ceil(s.exp)
        station(r, s.a, 0)
        for _, g in ipairs(r.rg) do get(g[1], g[2] * n, s.a) end
        if r.out ~= 0 then
            inv[r.out] = (inv[r.out] or 0) + n * r.oc
            made[r.out] = true
        end
    end
    return { buy = buy, buyOrder = buyOrder, inv = inv, sub = sub, subOrder = subOrder, made = made, stepSub = stepSub,
             ownUsed = ownUsed, ownCost = ownCost, ownOrder = ownOrder }
end

function Planner:tools(recipes, made)
    local seen, names = {}, {}
    for _, r in ipairs(recipes) do
        for _, t in ipairs(r.tools) do
            if not seen[t] then seen[t] = true; names[#names + 1] = t end
        end
    end
    table.sort(names)
    local out = {}
    for i, t in ipairs(names) do
        local d = self.data.tools[t] or { 0, "price unknown" }
        local iid, note = d[1], d[2]
        local u = (iid ~= 0) and self:unit(iid, 300, 0, nil, true) or nil
        if iid ~= 0 and made[iid] then
            out[i] = { name = t, cost = 0, how = "made while leveling" }
        elseif u and owned(self.prices, iid) >= 1 then        -- yours: worth 80% of its pure market price
            out[i] = { name = t, cost = self:unit(iid, 300, 0, nil, "pure").cost * Planner.OWN_VALUE, own = true,
                       how = "you have one (counts at " .. floor(Planner.OWN_VALUE * 100 + 0.5) .. "% of its price)" }
        elseif not u then
            out[i] = { name = t, cost = nil, how = note }
        elseif u.how == "buy" then
            out[i] = { name = t, cost = u.cost, how = u.b.src .. ((u.b.note ~= "") and (" - " .. u.b.note) or "") }
        else
            out[i] = { name = t, cost = u.cost, how = "craft it (" .. u.r.name .. ")" }
        end
    end
    return out
end

-- The whole result: route, two shopping lists, recipes to learn, tools, totals and resale
function Planner:evaluate(start, target)
    local pl = self:plan(start, target)
    if pl.error then return pl end
    local res = { start = start, target = target, steps = pl.steps }
    for _, mode in ipairs({ "p90", "exp" }) do
        local sh = self:shopping(pl.steps, mode)
        local lines, total, ownTotal = {}, 0, 0
        local order = {}
        for _, item in ipairs(sh.ownOrder) do order[#order + 1] = item end
        for _, item in ipairs(sh.buyOrder) do if not sh.ownUsed[item] then order[#order + 1] = item end end
        for _, item in ipairs(order) do
            local q = sh.buy[item] and ceil(sh.buy[item] - 1e-9) or 0     -- to buy
            local mine = sh.ownUsed[item] and ceil(sh.ownUsed[item] - 1e-9) or 0
            local b = self.prices:buy(item)
            local notes = {}
            local cost, price, src = 0, b and b.price or 0, b and b.src or "Have"
            if q > 0 and not b then          -- rare: a craft-only item deeper than crafting is followed
                notes[#notes + 1] = "no price in your data - craft it or find it"
                src = "none"
            elseif q > 0 then
                cost = b.price * q
                if b.ladder then      -- real listings: price the real quantity, not the 100 used to pick the route
                    local c, short = SPP.Prices.depthCost(b.ladder, b.listed, q)
                    cost, price = c, c / q
                    if short > 0 then
                        notes[#notes + 1] = "only " .. b.listed .. " listed, you need " .. q ..
                            " - the missing " .. short .. " are priced higher"
                    end
                elseif b.src == "AH" and b.listed and q > b.listed then
                    notes[#notes + 1] = "only " .. b.listed .. " listed - expect to pay more"
                end
            end
            local oc = sh.ownCost[item] or 0
            if q == 0 and mine > 0 then price = oc / mine / Planner.OWN_VALUE end    -- the price yours are counted from
            if mine > 0 then
                local pctOwn = floor(Planner.OWN_VALUE * 100 + 0.5)
                notes[#notes + 1] = (q > 0 and ("uses " .. mine .. " you have, buy " .. q .. " more")
                    or ("uses " .. mine .. " you have, nothing to buy")) .. " - yours count at " .. pctOwn ..
                    "% of the price"
            end
            total = total + cost + oc
            ownTotal = ownTotal + oc
            if b and b.note and b.note ~= "" and q > 0 then notes[#notes + 1] = b.note end
            lines[#lines + 1] = { item = item, qty = q + mine, buy = q, own = mine, ownCost = oc, price = price,
                                  low = b and b.low, src = src, cost = cost + oc, listed = b and b.listed,
                                  notes = notes, depth = q > 0 and b ~= nil and b.ladder ~= nil }
        end
        table.sort(lines, function(x, y) return x.cost > y.cost end)
        res[mode] = { lines = lines, materials = total, own = ownTotal, sub = sh.sub, subOrder = sh.subOrder, leftover = sh.inv,
                      made = sh.made, stepSub = sh.stepSub }
        self:tick()
    end
    local learn, seen = {}, {}
    for _, s in ipairs(pl.steps) do
        if not seen[s.r.id] then seen[s.r.id] = true; learn[#learn + 1] = { r = s.r, acq = s.acq } end
    end
    local subRecipes = {}
    for _, id in ipairs(res.p90.subOrder) do
        local r = res.p90.sub[id].r
        subRecipes[#subRecipes + 1] = r
        if not seen[r.id] then seen[r.id] = true; learn[#learn + 1] = { r = r, acq = self:acquire(r) } end
    end
    res.learn = learn
    local lc = 0
    local lown = 0
    for _, l in ipairs(learn) do
        lc = lc + (l.acq and l.acq.cost or 0)
        if l.acq and l.acq.own then lown = lown + l.acq.cost end
    end
    res.learnCost, res.learnOwn = lc, lown
    local recs = {}
    for _, s in ipairs(pl.steps) do recs[#recs + 1] = s.r end
    for _, r in ipairs(subRecipes) do recs[#recs + 1] = r end
    res.tools = self:tools(recs, res.p90.made)
    local tc, towned = 0, 0
    for _, t in ipairs(res.tools) do
        tc = tc + (t.cost or 0)
        if t.own then towned = towned + (t.cost or 0) end
    end
    res.toolsCost, res.toolsOwn = tc, towned
    for _, m in ipairs({ "p90", "exp" }) do res[m].total = res[m].materials + res.learnCost + res.toolsCost end
    local resale, rl = 0, {}
    for item, qty0 in pairs(res.exp.leftover) do
        local qty = floor(qty0 + 1e-9)
        if qty > 0 then
            local a = self.prices:ah(item)
            if a and a.low and a.low > 0 then
                local sell = a.low * (1 - self.c.undercut)
                local v = qty * sell * (1 - self.c.ahCut)
                resale = resale + v
                rl[#rl + 1] = { item = item, qty = qty, price = sell, low = a.low, value = v, listed = a.listed }
            end
        end
    end
    table.sort(rl, function(x, y) return x.value > y.value end)
    res.resale, res.resaleLines = resale, rl
    -- chance the whole route finishes with the crafts bought (steps treated as separate: a lower bound)
    local all = 1
    for _, s in ipairs(pl.steps) do all = all * self:finishChance(s.r, s.a, s.b, s.n90) end
    res.routeChance = all
    return res
end

-- Plan, and if a recipe source is unticked, also what it would cost with all three ticked (openAlt)
function Planner.run(data, prices, pid, start, target, o)
    local res = Planner.new(data, prices, pid, o):evaluate(start, target)
    local off = {}
    for _, k in ipairs(SOURCES) do if not o.src[k] then off[#off + 1] = Planner.SOURCE_NAMES[k] end end
    if #off > 0 then
        local o2 = {}
        for k, v in pairs(o) do o2[k] = v end
        o2.src = { trainer = true, ah = true, vendor = true }
        local open = Planner.new(data, prices, pid, o2):evaluate(start, target)
        if not open.error and (res.error or open.exp.total < res.exp.total - 5000) then
            res.openAlt = { p90 = open.p90.total, exp = open.exp.total, off = off }
        end
    end
    return res
end

-- Major cooldown crafts: where to learn, materials cost, what the result sells for, profit (Python cooldown_crafts)
function Planner.cooldownCrafts(data, prices, pid)
    local out = {}
    local function iname(id) local it = data.items[id]; return it and it[1] or ("item " .. id) end
    for _, c in ipairs(data.cdcrafts[pid] or {}) do
        local e = { name = c.name, learn = c.learn, hours = c.hours, item = c.item, flags = {} }
        for i, f in ipairs(c.flags or {}) do e.flags[i] = f end
        if c.salt then
            local b = prices:buy(c.salt)
            e.how = "Engineering item: " .. (b and b.src or "not on the AH in your data - ask an engineer")
            e.cost = b and b.price or nil
        else
            local fake = { acq = {}, tb = c.tb }
            for i, o in ipairs(c.acq) do
                fake.acq[i] = { cost = o[1], how = o[2], kind = o[3], lvl = o[4], flags = o[5] }
            end
            local opts = Planner.options({ prices = prices }, fake)
            local best = Planner.choose(opts, { trainer = true, ah = true, vendor = true }, nil)
            e.how = best and best.how or "no source found in your data (not sold by a vendor or seen on the AH)"
            e.cost = best and best.cost or nil
            if best then for _, f in ipairs(best.flags) do e.flags[#e.flags + 1] = f end end
        end
        local parts, inCost = {}, 0
        for i, g in ipairs(c.ins) do
            local b = prices:buy(g[1])
            parts[i] = { iname(g[1]), g[2], b and b.price or nil }
            if inCost and b then inCost = inCost + b.price * g[2] else inCost = nil end
        end
        local a = prices:ah(c.out)
        e.ins, e.inCost, e.out, e.outQty = parts, inCost, iname(c.out), c.outQty
        e.sell = (a and a.low and a.low > 0) and prices:sell(a.low) or nil
        e.outValue = e.sell and e.sell * c.outQty or nil
        e.profit = (e.outValue and inCost) and (e.outValue - inCost) or nil
        e.listed = a and a.listed         -- nil when the price came from Auctionator (no count)
        e.age = a and a.age or nil
        out[#out + 1] = e
    end
    table.sort(out, function(x, y)
        if x.learn ~= y.learn then return x.learn < y.learn end
        local px = (x.profit and x.profit ~= 0) and x.profit or -1e12      -- as Python's (profit or -1e12)
        local py = (y.profit and y.profit ~= 0) and y.profit or -1e12
        return px > py
    end)
    return out
end

-- Rank-ups with their cost at today's prices (Python rank_ups)
function Planner.rankUps(data, prices, pid)
    local out = {}
    for i, rk in ipairs(data.ranks[pid] or {}) do
        local r = {}
        for k, v in pairs(rk) do r[k] = v end
        r.costNote = ""
        if rk.costKind == "book" then
            local b = prices:buy(rk.costItems[1][1])
            r.cost = b and b.price or nil
            r.costNote = "book, " .. ((b and b.src == "Vendor") and "vendor" or "auction house") .. " price"
        elseif rk.costKind == "quest" then
            local sum = 0
            for _, g in ipairs(rk.costItems) do
                local b = prices:buy(g[1])
                if not b then sum = nil; break end
                sum = sum + b.price * g[2]
            end
            if sum then r.cost, r.costNote = sum, "quest items" end
        end
        out[i] = r
    end
    return out
end
