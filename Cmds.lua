-- Smart Profession Planner, Cmds.lua
-- The /spp commands: status, item, log, clear.

local ADDON, SPP = ...

local function ago(t)
    local s = time() - t
    if s < 90 then return s .. " s ago" end
    if s < 5400 then return math.floor(s / 60) .. " min ago" end
    if s < 172800 then return string.format("%.1f h ago", s / 3600) end
    return math.floor(s / 86400) .. " days ago"
end

local function itemIdFrom(arg)
    if arg == "" then return nil end
    local n = tonumber(arg)
    if n then return n end
    local id = arg:match("item:(%d+)")
    if id then return tonumber(id) end
    if GetItemInfoInstant then
        local found = GetItemInfoInstant(arg)
        if found then return found end
    end
    return nil
end

local function parseLine(line)
    local units, auc, stack, levels = line:match("^(%d+)|(%d+)|(%d+)|(.*)$")
    if not units then return nil end
    local list = {}
    for p, u, a in levels:gmatch("(%d+):(%d+):(%d+)") do
        list[#list + 1] = { tonumber(p), tonumber(u), tonumber(a) }
    end
    return { units = tonumber(units), auctions = tonumber(auc), stack = tonumber(stack), levels = list }
end

-- Cost of buying `want` units, cheapest first. Returns total copper, units found.
local function walk(levels, want)
    local left, total = want, 0
    for _, lv in ipairs(levels) do
        if left <= 0 then break end
        local take = math.min(left, lv[2])
        total = total + take * lv[1]
        left = left - take
    end
    return total, want - left
end

SPP.cmds["status"] = function()
    local key = SPP.realmKey()
    local realm = SPP.db.realms[key]
    SPP.print("auction house: " .. key)
    SPP.print(SPP.Auto.statusText())
    if not realm or not realm.scan then
        SPP.print("no scan saved yet. Open the auction house and wait for a full scan.")
        return
    end
    local s = realm.scan
    SPP.print(string.format("last saved scan: %s (%s). %d items, %d auctions, about %.1f MB.",
        date("%Y-%m-%d %H:%M", s.t), ago(s.t), s.items, s.read, (s.bytes or 0) / 1000000))
    SPP.print(string.format("skipped: %d without an item, %d bid only, %d yours. Scan started by: %s.",
        s.noItem or 0, s.bidOnly or 0, s.own or 0, tostring(s.by)))
    if SPP.db.lastRequest then
        SPP.print("last full scan request by any addon: " .. ago(SPP.db.lastRequest))
    end
    SPP.print("Type /reload to write the latest data to the saved file.")
end

SPP.cmds["item"] = function(rest)
    local id = itemIdFrom(rest)
    if not id then
        SPP.print("give an item id or shift-click an item link, e.g. /spp item 14047")
        return
    end
    local key = SPP.realmKey()
    local realm = SPP.db.realms[key]
    local name = GetItemInfo(id) or ("item " .. id)
    if not realm or not realm.items then
        SPP.print("no scan saved yet.")
        return
    end
    local line = realm.items[id]
    if not line then
        SPP.print(name .. " (" .. id .. "): not in the last scan.")
        return
    end
    local d = parseLine(line)
    if not d then SPP.print("could not read the saved line for " .. id); return end
    SPP.print(string.format("%s (%d): %d units in %d auctions, largest stack %d.", name, id, d.units, d.auctions, d.stack))
    for k = 1, math.min(10, #d.levels) do
        local lv = d.levels[k]
        SPP.print(string.format("  %d at %s each (%d auctions)", lv[2], SPP.money(lv[1]), lv[3]))
    end
    local costs = {}
    for _, want in ipairs({ 20, 100, 500 }) do
        local total, got = walk(d.levels, want)
        if got < want then
            costs[#costs + 1] = want .. ": " .. SPP.money(total) .. " for " .. got .. " (not enough saved)"
        else
            costs[#costs + 1] = want .. ": " .. SPP.money(total)
        end
    end
    SPP.print("cost to buy " .. table.concat(costs, "; "))
    -- keep the lookup in the saved file too, so it can be checked after /reload
    local lk = SPP.db.lookups
    lk[#lk + 1] = { t = time(), id = id, line = line }
    while #lk > 10 do table.remove(lk, 1) end
end

SPP.cmds["log"] = function()
    local log = SPP.db.log
    if #log == 0 then SPP.print("no scan attempts yet."); return end
    for k = math.max(1, #log - 9), #log do
        local e = log[k]
        SPP.print(string.format("%s: %d rows, %d items: %s", date("%H:%M:%S", e.t), e.rows or 0, e.items or 0, tostring(e.result)))
    end
end

SPP.cmds["clear"] = function(rest)
    if rest ~= "yes" then
        SPP.print("this deletes the saved scan for this auction house. Type /spp clear yes to confirm.")
        return
    end
    SPP.db.realms[SPP.realmKey()] = nil
    SPP.print("saved scan deleted.")
end
