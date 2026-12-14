-- Smart Profession Planner, ui\Content.lua
-- Turns a plan into rows of text for each tab of the window. Ported from the page's JavaScript render().
-- Pure Lua (no frames), so the tests run it. ui\Window.lua draws the rows.
--
-- A row: { kind = "title"|"head"|"row"|"text"|"small"|"cards"|"stop"|"cdtitle"|"cdhead"|"cd"|"toggle"|"total"|"button",
--          cells = { text, ... }, widths = { px, ... } (nil = one full-width cell), right = { [col] = true },
--          item = item id for a tooltip, itemCol = its column (default 1),
--          rank = rank name and done = bool (stop rows), toggle = key (toggle rows), action = key (button rows),
--          have = true (shopping rows: you have enough of it),
--          craft = { id = recipe spell id, name, a, b = skill range, n = buy-for crafts } (craft list steps) }

local ADDON, SPP = ...
SPP = SPP or {}

local C = {}
SPP.Content = C

local floor, abs, max, min = math.floor, math.abs, math.max, math.min
local W = 680                         -- width of the scrolling area
C.WIDTH = W
local GOLD, ORANGE, GREY, GREEN, RED, WHITE, E =
    "|cffffd100", "|cffff9933", "|cffaaaaaa", "|cff33dd33", "|cffff5555", "|cffffffff", "|r"
C.SHARED_CD_NOTE = "All transmutes share one cooldown: you can make only one of these at a time."
C.TABS = {
    { key = "summary", label = "Summary" }, { key = "craft", label = "Craft list" },
    { key = "recipes", label = "Recipes" }, { key = "ranks", label = "Expert and Artisan" },
    { key = "tools", label = "Tools" }, { key = "shopping", label = "Shopping list" },
    { key = "resale", label = "What you could sell" }, { key = "how", label = "How this works" },
}

local function commas(n)
    local s = tostring(floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end
C.commas = commas

-- Money as g/s/c, as the page shows it: gold amounts drop the copper. 14845 -> "1g 48s", 4845 -> "48s 45c"
function C.money(c)
    if c == nil or c ~= c then return "?" end
    c = floor(c + 0.5)
    local neg = c < 0
    c = abs(c)
    local gd, s, cp = floor(c / 10000), floor((c % 10000) / 100), c % 100
    local p = {}
    if gd > 0 then p[#p + 1] = commas(gd) .. "g" end
    if s > 0 or (gd > 0 and cp > 0) then p[#p + 1] = s .. "s" end
    if cp > 0 and gd == 0 then p[#p + 1] = cp .. "c" end
    return (neg and "-" or "") .. (#p > 0 and table.concat(p, " ") or "0c")
end

-- Large amounts in gold with one decimal: 1234567 -> "123.5g"
function C.gold(c)
    if c == nil then return "?" end
    local neg = c < 0
    local t = floor(abs(c) / 1000 + 0.5)          -- tenths of a gold
    return (neg and "-" or "") .. commas(floor(t / 10)) .. "." .. (t % 10) .. "g"
end

local function grey(s) return GREY .. s .. E end
local function orange(s) return ORANGE .. s .. E end
local function green(s) return GREEN .. s .. E end
local function flagLines(flags)
    local out = {}
    for _, f in ipairs(flags or {}) do out[#out + 1] = "\n" .. orange(f) end
    return table.concat(out)
end
local function plural(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end

local function colorOf(r, k)
    if k < r.yellow then return "orange" end
    if k < r.green then return "yellow" end
    if k < r.grey then return "green" end
    return "grey"
end

local function pctText(p)
    if p >= 0.995 then return "100%" end
    if p < 0.01 then return "under 1%" end
    return floor(p * 100 + 0.5) .. "%"
end

-- a recipe you buy as an item (vendor or auction house)
local function bought(r, acq)
    return r.item ~= "" and acq and (acq.kind == "ah" or acq.kind == "vendor" or acq.own)
end

-- a recipe is named exactly as its item; say what it teaches when that name differs
local function recipeLabel(r)
    if r.item == "" then return r.name end
    local function norm(x)
        x = x:lower()
        for _, w in ipairs({ "recipe", "pattern", "plans", "schematic", "formula", "manual", "blueprint" }) do
            x = x:gsub("^" .. w .. "%s*:%s*", "")
        end
        return (x:gsub("[^a-z0-9]", ""))
    end
    if norm(r.item) == norm(r.name) then return r.item end
    return r.item .. "\n" .. grey("teaches " .. r.name)
end

local function sideOrder(faction)
    return faction == "H" and { "H", "A" } or { "A", "H" }
end
local SIDE = { A = "Alliance", H = "Horde" }

local function sides(w, faction)
    local out = {}
    for _, f in ipairs(sideOrder(faction)) do
        if w[f] then out[#out + 1] = GOLD .. SIDE[f] .. ":" .. E .. " " .. w[f] .. "." end
    end
    return table.concat(out, " ")
end

local function iname(data, id)
    local it = data.items[id]
    if it then return it[1] end
    return (GetItemInfo and GetItemInfo(id)) or ("item " .. id)
end
C.iname = iname

-- The "How this works" tab
function C.howRows()
    local rows = {}
    local function add(head, body)
        rows[#rows + 1] = { kind = "text", cells = { GOLD .. head .. E .. " " .. body } }
    end
    add("Skill-up odds.", "Orange recipes always give a point. Yellow and green ones give a point with chance " ..
        "(grey skill - your skill) / (grey skill - yellow skill); grey ones never do. Working Overtime adds 4 " ..
        "percentage points per rank (a community estimate; Blizzard hasn't published the exact number).")
    add("Cheapest craft list.", "For every skill point it tries every recipe you could use there and picks the " ..
        "combination with the lowest total: material cost x average number of crafts, plus the one-time cost of " ..
        "learning each recipe.")
    add("Cooldown crafts.", "Transmutes, Mooncloth and the Salt Shaker can only be made every day or every few days, " ..
        "so they're never used for leveling. The craft list shows a gold box where you can first learn them, with " ..
        "where to learn each one, its cost and the profit per craft at today's prices.")
    add("Camp stations.", "Some crafts only work with a camp station placed nearby, for example Viridian Dye needs a " ..
        "Fermenter. The craft list marks those crafts, and one of each station goes on the shopping list. A station " ..
        "must be placed near a campfire.")
    add("Buying enough.", "For each step it works out how many crafts give your \"success chance per step\" (default " ..
        "95%), and the shopping list covers that many. With average luck you'll have materials left over. Every step " ..
        "has to succeed, so the chance of finishing the whole craft list is lower: the Summary shows it.")
    add("Buy prices.", "Herbs, cloth and other stackable goods are priced from the real listings in this addon's last " ..
        "full scan, if it is less than 48 hours old. Other items cost the higher of today's lowest listing and the " ..
        "average lowest price over the last 7 days of this addon's scans. Items missing from the scan use " ..
        "Auctionator's price. A vendor price wins if it's cheaper. If crafting an ingredient yourself is cheaper, it " ..
        "crafts it. Recipes bought on the auction house are priced the same cautious way.")
    add("Sell prices.", "5% under today's lowest listing (to undercut), minus the 5% auction house cut.")
    add("Recipes.", "Three sources, each with its own tick box: Standard trainer, Auction house (only recipes " ..
        "someone is selling there) and Vendor (vendors on your side, not reputation vendors). Vendors in high-level " ..
        "zones are included and get a warning. Recipes you know when you learn the profession are always used. " ..
        "Recipes from special trainers, cooldown crafts and specialization recipes are never used.")
    add("Rank-ups.", "You stop gaining skill at 75, 150 and 225 until you get the next rank (Journeyman, Expert, " ..
        "Artisan). The craft list shows a stop sign where each one is due; it turns green once your character has the rank (for a profession this character doesn't have, tick \"I have it\"). The " ..
        "Expert and Artisan tab lists where to get them on both sides.")
    add("Recipe data.", "The recipes and vendors come from Forever Companion and Questie, checked by the planner " ..
        "script on the PC (py forever_prof_planner.py --addon-data). Run it again after those addons update.")
    add("Limits.", "Buy prices are estimates: big buys can still cost more than shown (watch the \"only N listed\" " ..
        "notes). Rank training fees aren't included.")
    return rows
end

-- The "Expert and Artisan" tab (the page's rankTable)
local function rankRows(ranks, faction, pname)
    local rows = {}
    local order = sideOrder(faction)
    local list = {}
    for _, R in ipairs(ranks) do
        if R.cap >= 150 and (R.where.A or R.where.H) then list[#list + 1] = R end
    end
    if #list == 0 then
        rows[1] = { kind = "text", cells = { "Any " .. pname .. " trainer teaches every rank." } }
        return rows
    end
    rows[#rows + 1] = { kind = "head", cells = { "Rank", SIDE[order[1]] .. " (your side)", SIDE[order[2]] },
                        widths = { 180, 250, 250 } }
    for _, R in ipairs(list) do
        local lvl = R.lvl and (", level " .. R.lvl) or ""
        rows[#rows + 1] = { kind = "row", widths = { 180, 250, 250 }, cells = {
            GOLD .. R.name .. E .. "\n" .. grey("needed past " .. R.cap .. "; get it at skill " .. R.at .. lvl),
            R.where[order[1]] or "?", R.where[order[2]] or "?" } }
    end
    rows[#rows + 1] = { kind = "small", cells = { grey("Any " .. pname .. " trainer teaches Journeyman. " ..
        "Training fees aren't included in the totals.") } }
    return rows
end

-- Cooldown crafts for the "?" next to Profession: each profession's 2 most profitable a day (profitable ones only)
function C.cdTip(data, prices)
    local function perDay(c) return c.profit * 24 / c.hours end   -- ranked by profit per day (John, Dec 12, 2026)
    local groups = {}
    for pid in pairs(data.cdcrafts) do
        local list = {}
        for _, c in ipairs(SPP.Planner.cooldownCrafts(data, prices, pid)) do
            if c.profit and c.profit > 0 then list[#list + 1] = c end
        end
        table.sort(list, function(x, y) return perDay(x) > perDay(y) end)
        if #list > 0 then
            groups[#groups + 1] = { name = data.profs[pid].name, list = { list[1], list[2] } }
        end
    end
    table.sort(groups, function(x, y) return perDay(x.list[1]) > perDay(y.list[1]) end)
    local lines = { { "Most profitable cooldown crafts", 1, 0.82, 0 } }
    if #groups == 0 then lines[2] = { "No cooldown craft makes a profit at today's prices.", 1, 1, 1 } end
    for _, g in ipairs(groups) do
        lines[#lines + 1] = { g.name, 1, 0.82, 0 }
        local trans = false
        for _, c in ipairs(g.list) do
            if c.name:find("^Transmute") then trans = true end
            lines[#lines + 1] = { c.name .. " (learn at " .. c.learn .. "): about " .. GREEN ..
                C.money(c.profit * 24 / c.hours) .. " a day" .. E .. " (" .. C.money(c.profit) .. " a craft)", 1, 1, 1 }
        end
        if trans then lines[#lines + 1] = { C.SHARED_CD_NOTE, 0.67, 0.67, 0.67 } end
    end
    lines[#lines + 1] = { "Profit is what the result sells for after undercutting and the AH cut, minus buying " ..
        "the materials. The recipe cost isn't taken off.", 0.67, 0.67, 0.67 }
    return lines
end

local CD_W = { 110, 170, 170, 130, 100 }

local function cdRows(rows, list, start, pid, cdOpen)
    local lv = list[1].learn
    local now = start >= lv
    local sorted = {}
    for i, c in ipairs(list) do sorted[i] = c end
    local function worth(c) return c.profit and c.profit / c.hours or -1e300 end   -- per day, as the "?" tip (John, Dec 14, 2026)
    table.sort(sorted, function(x, y) return worth(x) > worth(y) end)
    local trans = false
    for _, c in ipairs(list) do if c.name:find("^Transmute") then trans = true end end
    local more = #sorted - 3
    local title = now and ("Cooldown crafts you can learn now (skill " .. lv .. ")")
        or ("From skill " .. lv .. ": cooldown crafts you can learn")
    local note = "Not used for leveling." .. (more > 0 and " The 3 most profitable are shown first." or "") ..
        " Shown by profit a day. Profit is per craft: what the result sells for after undercutting and the AH cut, minus buying the " ..
        "materials. The recipe cost isn't taken off."
    rows[#rows + 1] = { kind = "cdtitle", cells = { GOLD .. title .. E ..
        (trans and ("\n" .. WHITE .. C.SHARED_CD_NOTE .. E) or "") .. "\n" .. grey(note) } }
    rows[#rows + 1] = { kind = "cdhead", widths = CD_W, right = { [5] = true },
                        cells = { "Craft", "Where to learn, and cost", "Materials", "Makes", "Profit per craft" } }
    local function row(c)
        local ins = {}
        for _, g in ipairs(c.ins) do
            ins[#ins + 1] = g[2] .. " " .. g[1] .. " (" .. (g[3] and C.money(g[3] * g[2]) or "no price") .. ")"
        end
        local profit, perDay = "?", ""
        if c.profit then
            local s = (c.profit < 0 and "-" or "") .. C.money(abs(c.profit))
            profit = (c.profit < 0 and RED or GREEN) .. s .. E
            perDay = "\n" .. grey("about " .. (c.profit < 0 and "-" or "") .. C.money(abs(c.profit) * 24 / c.hours) ..
                " a day")
        end
        local sells
        if not c.sell then
            sells = "not on the AH"
        else
            sells = "sells for " .. C.money(c.outValue) .. " after the AH cut (" ..
                (c.listed and (c.listed .. " listed") or "listed") ..
                ((c.age and c.age > 0) and (", seen " .. plural(c.age, "day") .. " ago") or " now") .. ")"
        end
        local hours = c.hours >= 47 and ("every " .. floor(c.hours / 24 + 0.5) .. " days") or "once a day"
        return { kind = "cd", widths = CD_W, right = { [5] = true }, cells = {
            c.name .. "\n" .. grey(hours),
            GOLD .. (c.item ~= "" and c.item or c.name) .. E .. "\n" .. c.how ..
                (c.cost and (" - " .. C.money(c.cost)) or "") .. flagLines(c.flags),
            table.concat(ins, " + ") .. "\n" .. grey("total " .. C.money(c.inCost)),
            c.outQty .. " " .. c.out .. "\n" .. grey(sells),
            profit .. perDay } }
    end
    for i = 1, min(3, #sorted) do rows[#rows + 1] = row(sorted[i]) end
    if more > 0 then
        local key = pid .. "-" .. lv
        local open = cdOpen and cdOpen[key]
        rows[#rows + 1] = { kind = "toggle", toggle = key, cells = {
            (open and "Hide " or "Show ") .. plural(more, "more cooldown craft") .. " (less profitable)" } }
        if open then
            for i = 4, #sorted do rows[#rows + 1] = row(sorted[i]) end
        end
    end
end

-- Everything for the tabs. ctx = { data, prices, pid, start, target, o, res, rankDone = {[name]=true}, cdOpen = {},
--   have = function(item id) -> count in bags, bank and mailbox (or nil), count in the mailbox
--          (optional: the shopping list's "Have" column) }
function C.build(ctx)
    local data, prices, pid, start, target, o, res = ctx.data, ctx.prices, ctx.pid, ctx.start, ctx.target, ctx.o,
        ctx.res
    local Pl = SPP.Planner
    local P = Pl.prof(data, pid)
    local pname = P.name
    local pct = floor(o.conf * 1000 + 0.5) / 10
    pct = (pct == floor(pct)) and tostring(floor(pct)) or tostring(pct)
    local T = { summary = {}, craft = {}, recipes = {}, ranks = {}, tools = {}, shopping = {}, resale = {},
                how = C.howRows() }
    local function add(tab, row) T[tab][#T[tab] + 1] = row end
    local rankDone = ctx.rankDone or {}
    local auto = ctx.rankAuto              -- from the game (a profession this character has), else the ticks
    local function has(R)
        if auto then return auto[R.name] and true or false end
        return rankDone[R.name] and true or false
    end
    local ranks = Pl.rankUps(data, prices, pid)
    T.ranks = rankRows(ranks, data.faction, pname)
    T.title = pname .. " " .. start .. " to " .. target
    add("summary", { kind = "title", cells = { T.title } })
    local off = {}
    for _, k in ipairs(Pl.SOURCES) do
        if not o.src[k] then off[#off + 1] = "\"" .. Pl.SOURCE_NAMES[k] .. "\"" end
    end
    if res.error then
        local hint = ""
        if res.openAlt then
            hint = " With every recipe source ticked, it's about " .. C.gold(res.openAlt.p90) .. " (tick " ..
                table.concat(off, " and ") .. ")."
        end
        local msg = (#off > 0 and res.reached) and
            ("With the recipe sources you've ticked, you can only get to skill " .. res.reached .. " here.") or res.error
        add("summary", { kind = "text", cells = { RED .. msg .. E .. hint } })
        for _, tab in ipairs({ "craft", "recipes", "tools", "shopping", "resale" }) do
            add(tab, { kind = "text", cells = { "No craft list: see the Summary tab." } })
        end
        return T
    end
    -- Summary
    local crafts = 0
    for _, s in ipairs(res.steps) do crafts = crafts + s.n90 end
    local routePct = pctText(res.routeChance)
    local cw = { 136, 136, 136, 136, 136 }
    local function card(big, label) return GOLD .. big .. E .. "\n" .. label end
    add("summary", { kind = "cards", widths = cw, cells = {
        card(routePct, "Chance the whole craft list finishes with what you buy"),
        card(C.gold(res.p90.total), "Shopping list total (" .. pct .. "% per step)"),
        card(C.gold(res.exp.total), "Typical cost (average luck)"),
        card(C.gold(res.exp.total - res.resale), "Typical cost if you sell your crafts"),
        card(commas(crafts), "Crafts (safe count)") } })
    local ownAll = (res.p90.own or 0) + (res.toolsOwn or 0) + (res.learnOwn or 0)
    if ownAll > 0 then
        add("summary", { kind = "text", cells = { "The totals use items you already have, worth " .. GOLD ..
            C.gold(ownAll) .. E .. " (they count at " .. floor(SPP.Planner.OWN_VALUE * 100 + 0.5) ..
            "% of their price, as selling them would bring in less). Gold to spend: about " .. GOLD ..
            C.gold(res.p90.total - ownAll) .. E .. "." } })
    end
    add("summary", { kind = "small", cells = { grey("Each of the " .. #res.steps .. " steps finishes at least " .. pct ..
        "% of the time with the shopping list. All of them must, so the whole craft list finishes " ..
        (routePct == "100%" and "every time" or ("about " .. routePct .. " of the time")) ..
        ". That counts each step on its own: craft any leftovers from a lucky step before starting the next recipe " ..
        "and your chance is a bit higher. If you run short, it's usually by a few crafts.") } })
    if #off > 0 then
        local s = "Not using recipes from " .. table.concat(off, " or ") .. "."
        if res.openAlt then
            s = s .. " With every source ticked it would cost about " .. GOLD .. C.gold(res.openAlt.p90) .. E ..
                " to buy (" .. C.gold(res.openAlt.exp) .. " typical), saving about " ..
                C.gold(res.exp.total - res.openAlt.exp) .. " with average luck."
        else
            s = s .. " Ticking them wouldn't save anything meaningful here."
        end
        add("summary", { kind = "text", cells = { s } })
    end
    local rks = {}
    local nextTier = true
    for _, R in ipairs(ranks) do
        if target > R.cap and start <= R.cap then
            rks[#rks + 1] = R
        elseif nextTier and start <= R.cap and target <= R.cap then
            -- The plan ends at or below this rank's cap: still train the next tier once you can (John, Dec 14,
            -- 2026), unless your character level (the box) is too low for it.
            nextTier = false
            if R.at <= target and not (R.lvl and o.charLevel and o.charLevel < R.lvl) then
                R.after = true
                rks[#rks + 1] = R
            end
        end
    end
    if #rks > 0 then
        local parts, extra = {}, 0
        for _, R in ipairs(rks) do
            parts[#parts + 1] = has(R) and grey(R.name .. " at " .. R.at .. " (done)")
                or (ORANGE .. R.name .. " at " .. R.at .. (R.after and " (after this plan)" or "") .. E)
            extra = extra + (R.cost or 0)
        end
        add("summary", { kind = "text", cells = { GOLD .. "Rank-ups you need:" .. E .. " " ..
            table.concat(parts, " -> ") .. "\n" .. grey("Without each one you stop gaining skill at its cap " ..
            "(75, 150, 225). The craft list shows a stop sign where each is due." ..
            (extra > 0 and (" Books and quest items for these cost about " .. C.gold(extra) ..
                " (not in the totals above).") or "") .. " Trainer fees aren't included.") } })
    end
    -- Craft list
    local steps = res.steps
    -- Where to get a recipe, for the Craft button when you haven't learned it (John, Dec 14, 2026)
    local acqOf = {}
    for _, L in ipairs(res.learn or {}) do acqOf[L.r.id] = L.acq end
    local function howToLearn(r, acq)
        acq = acq or acqOf[r.id]
        local text = "Learn " .. r.name .. " first"
        if not acq then return text .. " (from skill " .. r.learn .. ")." end
        local item = (r.item ~= "" and (acq.kind == "ah" or acq.kind == "vendor")) and (r.item .. ": ") or ""
        text = text .. ". Get " .. (item ~= "" and ("the recipe " .. item) or "it from ") ..
            acq.how .. ((acq.cost and acq.cost > 0) and (" - " .. C.money(acq.cost)) or "") .. "."
        if acq.kind == "trainer" then
            -- John, Dec 14, 2026: the trainer for your rank may not teach it (Formal White Shirt came from the
            -- Expert trainer while the player still had Journeyman)
            text = text .. " If your current trainer doesn't teach it, you may need the trainer for the next rank " ..
                "(Expert, then Artisan): see the Expert and Artisan tab."
        end
        return text
    end
    local alertAt = {}
    for _, R in ipairs(rks) do
        local i                     -- at the cap, between the "before training" and "after training" parts
        if R.after then
            i = #steps + 1          -- the plan ends before the cap: the rank comes after the last step
        else
            for si, s in ipairs(steps) do if s.a >= R.cap then i = si; break end end
            i = i or #steps
        end
        alertAt[i] = alertAt[i] or {}
        table.insert(alertAt[i], R)
    end
    local function rankAlert(R, s)
        local now = start >= R.cap
        local title = now and ("Get " .. R.name .. " " .. pname .. " before you start")
            or ("Stop at skill " .. R.cap .. ": get " .. R.name .. " " .. pname)
        local sub
        if R.after then
            title = "Next: get " .. R.name .. " " .. pname
            sub = "Your plan ends at skill " .. target .. (target < R.cap and (", below the cap of " .. R.cap) or ", the cap") ..
                ". You can't gain skill past " .. R.cap .. " without this rank. You can learn it from skill " .. R.at ..
                (start >= R.at and ", so you can get it now" or "") .. "."
        elseif now then
            sub = "You're at " .. R.cap .. ", the cap: you won't gain any more skill until you have it."
        else
            sub = "You can't gain skill past " .. R.cap .. " without it." .. (R.at < R.cap and
                (" You can learn it from skill " .. R.at .. (start >= R.at and ", so you can get it now" or "") .. ".")
                or "")
        end
        local how = ((R.where.A or R.where.H) and ("Where: " .. sides(R.where, data.faction)) or ("How: " .. R.how .. "."))
        if R.kind ~= "trainer" and R.how and (R.where.A or R.where.H) then how = how .. " " .. grey("(" .. R.how .. ")") end
        if R.lvl then how = how .. " Needs character level " .. R.lvl .. "." end
        if R.cost then
            local q = R.costNote == "quest items"
            how = how .. " " .. (q and "Quest items cost" or "The book costs") .. " about " .. C.money(R.cost) ..
                (R.costNote:find("^book") and (" (" .. R.costNote:sub(7) .. ")") or "") .. "."
        end
        local warn = ""
        if R.lvl and o.charLevel and o.charLevel < R.lvl then
            warn = "\n" .. orange("Your character level is set to " .. o.charLevel ..
                " (in the Character level box): you need " .. R.lvl .. " for this.")
        end
        local done = has(R)
        if auto then
            sub = sub .. "\n" .. (done and green("Your character has " .. R.name .. " " .. pname .. ".")
                or grey("This turns green by itself once your character has trained it."))
        end
        return { kind = "stop", rank = R.name, done = done, auto = auto and true or nil,
                 cells = { (done and GREEN or RED) .. title .. E .. "\n" .. sub .. "\n" .. how .. warn } }
    end
    local cds = {}
    for _, c in ipairs(Pl.cooldownCrafts(data, prices, pid)) do
        if c.learn <= target then cds[#cds + 1] = c end
    end
    local cdAt = {}
    for _, c in ipairs(cds) do
        local i
        if start >= c.learn then
            i = 1
        else
            for si, s in ipairs(steps) do if s.b > c.learn then i = si; break end end
            i = i or (#steps + 1)
        end
        cdAt[i] = cdAt[i] or {}
        table.insert(cdAt[i], c)
    end
    local craft = T.craft
    local function cdHere(i)
        local here = cdAt[i]
        if not here then return end
        local levels, seen = {}, {}
        for _, c in ipairs(here) do
            if not seen[c.learn] then seen[c.learn] = true; levels[#levels + 1] = c.learn end
        end
        for _, lv in ipairs(levels) do
            local list = {}
            for _, c in ipairs(here) do if c.learn == lv then list[#list + 1] = c end end
            cdRows(craft, list, start, pid, ctx.cdOpen)
        end
    end
    -- the 8th column says whether you have the step's materials (game only); the 9th holds the Craft buttons
    local CW = { 52, 140, 46, 44, 44, 58, 112, 184 }
    local RIGHT = { [3] = true, [4] = true, [5] = true, [6] = true }
    add("craft", { kind = "head", widths = CW, right = RIGHT,
                   cells = { "Skill", "Craft", "Typical crafts", "Buy for", "Worst odds", "Cost per craft", "How to learn",
                             "Materials" } })
    -- Materials for a whole step (its Buy for), against what you have: green = all of them, orange = enough of at
    -- least one, red = not enough of any (John, Dec 12, 2026)
    local function matsCell(r, n)
        local have = ctx.have
        if not have or #r.rg == 0 then return "" end
        local lines, full = {}, 0
        for _, g in ipairs(r.rg) do
            local need = g[2] * n
            local got = have(g[1]) or 0
            if got >= need then full = full + 1 end
            lines[#lines + 1] = ((got >= need) and GREEN or GREY) .. commas(got) .. "/" .. commas(need) .. E .. " " ..
                grey(iname(data, g[1]))
        end
        local head = (full == #r.rg) and (GREEN .. "Have all" .. E) or (full > 0 and (ORANGE .. "Have some" .. E))
            or (RED .. "Not enough" .. E)
        return head .. "\n" .. table.concat(lines, "\n")
    end
    -- recipes on the route or crafted for materials that need a camp station
    local allRecipes = {}
    for _, s in ipairs(steps) do allRecipes[#allRecipes + 1] = s.r end
    for _, id in ipairs(res.p90.subOrder) do allRecipes[#allRecipes + 1] = res.p90.sub[id].r end
    local onList = {}
    for _, L in ipairs(res.p90.lines) do onList[L.item] = true end
    -- Live progress (game only, John, Dec 12, 2026): ctx.live is your skill now. The plan itself never changes;
    -- steps you have passed are greyed, and the step you are on counts only what is left of it.
    local live = ctx.live
    local liveP
    local function left(s)                               -- typical crafts and Buy for, from your skill to the step's end
        liveP = liveP or Pl.new(data, prices, pid, setmetatable({ yield = false }, { __index = o }))
        return liveP:expected(s.r, live, s.b), liveP:craftsFor(s.r, live, s.b, o.conf)
    end
    if live and live > start then
        local total = target - start
        local done = math.min(live, target) - start
        add("craft", { kind = "small", cells = { (live >= target)
            and (GREEN .. "You reached " .. target .. ": this plan is finished." .. E)
            or (GOLD .. "Your skill: " .. live .. E .. grey(" - " .. done .. " of " .. total .. " levels done (" ..
                floor(done * 100 / total) .. "%). Passed steps are grey; the step you're on shows what's left of it.")) } })
    end
    -- Materials the plan crafts (Bolt of Linen Cloth for Linen Belt): one "Make first" row per material, before the
    -- first step still to come that uses it, for every step still to come (John: make all 300 bolts before the
    -- items, Dec 12, 2026). It counts what you already have.
    local stepN, matNeed, matFirst, matSteps = {}, {}, {}, {}
    -- every material the plan crafts: a step whose share is covered by what you had (or by leftovers) still counts
    local crafted = {}
    for _, id in ipairs(res.p90.subOrder or {}) do
        local x = res.p90.sub[id]
        if x and x.r.out ~= 0 then crafted[x.r.out] = x.r end
    end
    for si, s in ipairs(steps) do
        local passed = live and live >= s.b
        local n, expN = s.n90, s.exp
        if live and live > s.a and live < s.b then expN, n = left(s) end
        local made, usedUp = 0, false
        if live and live >= s.a and live < s.b then
            -- What you bought for this step lasts until you have made that many crafts (John, Dec 13, 2026): a
            -- failed craft doesn't ask for more. Once they are all made, it counts again from your skill.
            made = ctx.stepCrafts and ctx.stepCrafts[C.stepKey(s)] or 0
            local budget = s.n90 - made
            if budget > 0 then n = min(n, budget) else usedUp = made > 0 end
        end
        stepN[si] = { n = n, exp = expN, made = made, usedUp = usedUp }
        if not passed then
            local direct, counted = {}, {}
            for _, g in ipairs(s.r.rg) do direct[g[1]] = (direct[g[1]] or 0) + g[2] * n end
            local function count(xr, amount)
                local id = xr.id
                counted[id] = true
                if not matNeed[id] then
                    matNeed[id], matSteps[id] = 0, 0
                    matFirst[si] = matFirst[si] or {}
                    table.insert(matFirst[si], xr)
                end
                matNeed[id] = matNeed[id] + amount
                matSteps[id] = matSteps[id] + 1
            end
            for _, x in ipairs(res.p90.stepSub and res.p90.stepSub[si] or {}) do
                -- deeper materials (made for another crafted material) scale with the crafts left of the step
                count(x.r, direct[x.r.out] or math.ceil(x.n * x.r.oc * n / max(1, s.n90) - 1e-9))
            end
            for _, g in ipairs(s.r.rg) do
                local xr = crafted[g[1]]
                if xr and not counted[xr.id] then count(xr, direct[g[1]]) end
            end
        end
    end
    -- the step you are on, for the progress bar in the window's title bar
    if live and live >= target then
        T.cur = { done = true }
    elseif live then
        for si, s in ipairs(steps) do
            if live >= s.a and live < s.b then
                T.cur = { a = s.a, b = s.b, live = live, id = s.r.id, name = s.r.name, crafts = stepN[si].exp,
                          key = C.stepKey(s) }
                break
            end
        end
    end
    local function makeOf(xr)                    -- what you have of a crafted material, and how many crafts are missing
        local out, need = xr.out, matNeed[xr.id]
        local got = (ctx.have and out ~= 0) and (ctx.have(out) or 0) or 0
        return need, got, math.ceil(math.max(0, need - got) / xr.oc)
    end
    -- what the big green Craft button makes next (John, Dec 13, 2026): the first step not passed yet, after any
    -- materials it lists first that you still need to make
    for si, s in ipairs(steps) do
        if not (live and live >= s.b) then
            for _, xr in ipairs(matFirst[si] or {}) do
                local need, _, make = makeOf(xr)
                if make > 0 then
                    T.next = { id = xr.id, name = xr.name, n = make, mats = true, need = need, learn = howToLearn(xr), tb = xr.tb, item = xr.item }
                    break
                end
            end
            T.next = T.next or { id = s.r.id, name = s.r.name, a = s.a, b = s.b, n = stepN[si].n,
                                 learn = howToLearn(s.r, s.acq), tb = s.r.tb, item = s.r.item }
            break
        end
    end
    for si, s in ipairs(steps) do
        for _, R in ipairs(alertAt[si] or {}) do add("craft", rankAlert(R, s)) end
        cdHere(si)
        local r = s.r
        local passed = live and live >= s.b
        local made = stepN[si].made or 0
        local here = live and live >= s.a and live < s.b and (live > s.a or made > 0)
        local n, expN = stepN[si].n, stepN[si].exp
        for _, xr in ipairs(matFirst[si] or {}) do
            local out = xr.out
            local need, got, make = makeOf(xr)
            local enough = got >= need
            local many = matSteps[xr.id] > 1
            add("craft", { kind = "row", widths = CW, right = RIGHT, item = (out ~= 0) and out or nil, itemCol = 2,
                           mats = true, have = (ctx.have and enough) and true or nil,
                           craft = { id = xr.id, name = xr.name, n = make, mats = true, need = need },
                           cells = { grey("first"),
                                     "Make " .. xr.name .. "\n" .. grey("materials for " ..
                                         (many and ("the " .. matSteps[xr.id] .. " steps still to come that use it")
                                             or "the next step") .. ": " .. (many and "they need " or "it needs ") ..
                                         commas(need) .. (ctx.have and (", you have " .. commas(got)) or "")),
                                     "", WHITE .. make .. E, "", "", grey("for materials"), matsCell(xr, make) } })
        end
        local capHit = ""
        for _, R in ipairs(rks) do
            if s.a == R.cap then capHit = capHit .. "\n" .. orange("after you train " .. R.name) end
        end
        local cols, seenCol = {}, {}
        for k = s.a, s.b - 1 do
            local c = colorOf(r, k)
            if not seenCol[c] then seenCol[c] = true; cols[#cols + 1] = c end
        end
        local station = ""
        if r.station ~= 0 then
            local st = iname(data, r.station)
            station = "\n" .. orange("needs a " .. st .. " placed nearby (the " .. st .. " must be near a campfire). " ..
                (onList[r.station] and ("1 " .. st .. " is on the shopping list.")
                    or ("No price for a " .. st .. " in your data - get one before this step.")))
        end
        local learn = (bought(r, s.acq) and (GOLD .. r.item .. E .. "\n") or "") ..
            ((s.acq.cost and s.acq.cost ~= 0) and (s.acq.how .. " - " .. C.money(s.acq.cost)) or s.acq.how) ..
            flagLines(s.acq.flags)
        if passed then
            add("craft", { kind = "row", widths = CW, right = RIGHT, item = (r.out ~= 0) and r.out or nil, itemCol = 2,
                           passed = true,
                           cells = { grey(s.a .. " -> " .. s.b), grey(r.name .. "\n" .. "done"), grey(tostring(floor(s.exp + 0.5))),
                                     grey(tostring(s.n90)), "", "", "", "" } })
        else
            add("craft", { kind = "row", widths = CW, right = RIGHT, item = (r.out ~= 0) and r.out or nil, itemCol = 2,
                           craft = { id = r.id, name = r.name, a = s.a, b = s.b, n = n },
                           cells = { (here and (GOLD .. live .. E .. " -> " .. s.b .. "\n" .. grey("from " .. s.a ..
                                         (made > 0 and (", " .. made .. " made") or "")))
                                         or (s.a .. " -> " .. s.b)) .. capHit ..
                                         (stepN[si].usedUp and ("\n" .. orange("the crafts bought for this step are " ..
                                             "used up: Buy for is what you need from here")) or ""),
                                     r.name .. "\n" .. grey(table.concat(cols, ", ") .. "; makes " ..
                                         (r.out ~= 0 and iname(data, r.out) or "(enchant, nothing to sell)")) .. station,
                                     tostring(floor(expN + 0.5)) .. (here and ("\n" .. grey("of " .. floor(s.exp + 0.5))) or ""),
                                     WHITE .. n .. E .. (here and ("\n" .. grey("of " .. s.n90)) or ""),
                                     floor(s.minP * 100 + 0.5) .. "%", C.money(s.unitCost), learn, matsCell(r, n) } })
        end
    end
    for _, R in ipairs(alertAt[#steps + 1] or {}) do add("craft", rankAlert(R)) end
    cdHere(#steps + 1)
    if #res.p90.subOrder > 0 then
        local parts = {}
        for _, id in ipairs(res.p90.subOrder) do
            local x = res.p90.sub[id]
            parts[#parts + 1] = x.n .. "x " .. x.r.name
        end
        add("craft", { kind = "small", cells = { grey("Also craft for materials (cheaper than buying them): " ..
            table.concat(parts, ", ") .. ".") } })
    end
    -- Recipes
    local learnSorted = {}
    for i, L in ipairs(res.learn) do learnSorted[i] = L end
    table.sort(learnSorted, function(x, y)
        if x.r.learn ~= y.r.learn then return x.r.learn < y.r.learn end
        return x.r.id < y.r.id
    end)
    local RW = { 220, 60, 300, 100 }
    add("recipes", { kind = "head", widths = RW, right = { [2] = true, [4] = true },
                     cells = { "Recipe", "Learn at", "Where", "Cost" } })
    for _, L in ipairs(learnSorted) do
        local a = L.acq or { how = "?", flags = {} }
        add("recipes", { kind = "row", widths = RW, right = { [2] = true, [4] = true },
                         cells = { recipeLabel(L.r), tostring(L.r.learn), a.how .. flagLines(a.flags), C.money(a.cost) } })
    end
    add("recipes", { kind = "total", widths = RW, right = { [2] = true, [4] = true },
                     cells = { "Recipes total", "", "", C.money(res.learnCost) } })
    -- Tools
    if #res.tools == 0 then
        add("tools", { kind = "text", cells = { "No tools needed for this craft list." } })
    else
        local TW = { 200, 380, 100 }
        add("tools", { kind = "head", widths = TW, right = { [3] = true }, cells = { "Tool", "How", "Cost" } })
        for _, t in ipairs(res.tools) do
            add("tools", { kind = "row", widths = TW, right = { [3] = true }, cells = { t.name, t.how, C.money(t.cost) } })
        end
    end
    -- Shopping list
    local SW = { 170, 45, 45, 85, 70, 85, 180 }
    local SR = { [2] = true, [3] = true, [4] = true, [6] = true }
    local haveFn = ctx.have
    -- "Have" cell and whether it covers the need (nil when the game can't count)
    local function haveCell(id, qty)
        local n, m
        if haveFn and id and id ~= 0 then n, m = haveFn(id) end
        if not n then return "", false end
        local mail = (m and m > 0) and ("\n" .. grey(commas(m) .. " mail")) or ""
        if n >= qty then return GREEN .. commas(n) .. E .. mail, true end
        return (n > 0 and commas(n) or grey("0")) .. mail, false
    end
    add("shopping", { kind = "small", cells = { grey("Enough for a " .. pct .. "% chance on each step." ..
        (haveFn and (" Have = in your bags, bank and mailbox (mailbox as of your last visit; cash-on-delivery " ..
        "mail not counted). A green row means you have enough.") or "") ..
        (((res.p90.own or 0) > 0) and (" What you had when the plan was made is used first, at " ..
        floor(SPP.Planner.OWN_VALUE * 100 + 0.5) .. "% of its price; Total includes it.") or "")) } })
    add("shopping", { kind = "head", widths = SW, right = SR,
                      cells = { "Item", "Qty", "Have", "Each", "From", "Total", "Notes" } })
    for _, L in ipairs(res.p90.lines) do
        local uses, seenU = {}, {}
        for _, r in ipairs(allRecipes) do
            if r.station == L.item and not seenU[r.name] then seenU[r.name] = true; uses[#uses + 1] = r.name end
        end
        local notes = {}
        if #uses > 0 then
            notes[#notes + 1] = grey("camp station: place it near a campfire to craft " .. table.concat(uses, ", "))
        end
        for _, n in ipairs(L.notes) do
            notes[#notes + 1] = (n:find("only") or n:find("unknown")) and orange(n) or grey(n)
        end
        local hv, enough = haveCell(L.item, L.qty)
        add("shopping", { kind = "row", widths = SW, right = SR, item = L.item, have = enough, cells = {
            iname(data, L.item), commas(L.qty), hv,
            C.money(L.price) .. ((L.low and L.low < L.price) and ("\n" .. grey("lowest now " .. C.money(L.low))) or ""),
            (L.buy == 0 and "Yours" or (L.src .. (L.depth and ("\n" .. grey("real listings")) or ""))),
            C.money(L.cost), table.concat(notes, "\n") } })
    end
    add("shopping", { kind = "total", widths = SW, right = SR,
                      cells = { "Materials total", "", "", "", "", C.money(res.p90.materials), "" } })
    local buyRec = {}
    for _, L in ipairs(learnSorted) do
        if L.acq and bought(L.r, L.acq) then buyRec[#buyRec + 1] = L end
    end
    if #buyRec > 0 then
        add("shopping", { kind = "head", cells = { "Recipes to buy" } })
        local rt = 0
        for _, L in ipairs(buyRec) do
            rt = rt + L.acq.cost
            local hv, enough = haveCell(L.r.tb, 1)
            add("shopping", { kind = "row", widths = SW, right = SR, have = enough,
                item = (L.r.tb and L.r.tb ~= 0) and L.r.tb or nil, cells = {
                L.r.item .. "\n" .. grey("teaches " .. L.r.name .. ", learn at " .. L.r.learn), "1", hv,
                C.money(L.acq.cost), L.acq.kind == "ah" and "AH" or L.acq.how, C.money(L.acq.cost),
                (flagLines(L.acq.flags):gsub("^\n", "")) } })
        end
        add("shopping", { kind = "total", widths = SW, right = SR,
                          cells = { "Recipes to buy total", "", "", "", "", C.money(rt), "" } })
        add("shopping", { kind = "total", widths = SW, right = SR,
                          cells = { "Shopping list total", "", "", "", "", C.money(res.p90.materials + rt),
                                    grey("trainer fees and tools are in their own tabs") } })
    end
    add("shopping", { kind = "button", action = "auclist", cells = { "Make Auctionator list" } })
    -- What you could sell afterwards
    if #res.resaleLines == 0 then
        add("resale", { kind = "text", cells = { "Nothing left over that sells on the auction house." } })
    else
        local VW = { 200, 70, 100, 100, 80, 130 }
        local VR = { [2] = true, [3] = true, [4] = true, [5] = true, [6] = true }
        add("resale", { kind = "small", cells = { grey("About " .. C.gold(res.resale) .. " with average luck.") } })
        add("resale", { kind = "head", widths = VW, right = VR,
                        cells = { "Item", "Qty left", "Lowest now", "You list at", "Listed now", "You get" } })
        for i = 1, min(40, #res.resaleLines) do
            local L = res.resaleLines[i]
            add("resale", { kind = "row", widths = VW, right = VR, item = L.item, cells = {
                iname(data, L.item), tostring(L.qty), C.money(L.low), C.money(L.price),
                L.listed and tostring(L.listed) or "?", C.money(L.value) } })
        end
        add("resale", { kind = "small", cells = { grey("\"You list at\" is " .. floor(data.consts.undercut * 100 + 0.5) ..
            "% under today's lowest price, to undercut. \"You get\" is after the " ..
            floor(data.consts.ahCut * 100 + 0.5) .. "% auction house cut. Still optimistic for big piles.") } })
    end
    return T
end

-- Which step a craft count belongs to (the plan's stepCrafts): recipe, start and end
function C.stepKey(s)
    return s.r.id .. ":" .. s.a .. ":" .. s.b
end

-- Search terms for an Auctionator shopping list: exact name and quantity of each material, then each recipe
-- bought at the auction house
-- What is still to buy for the steps you have not passed (John, Dec 14, 2026), with what you have now used first.
-- Returns the planner's shopping result for those steps, and the recipe ids they use.
function C.remaining(data, prices, pid, o, res, live, ownedFn)
    local proxy = setmetatable({ owned = function(_, id) return ownedFn and ownedFn(id) or 0 end },
                               { __index = prices })
    local p = SPP.Planner.new(data, proxy, pid, o)
    local rem, ids = {}, {}
    for _, s in ipairs(res.steps) do
        if not live or live < s.b then
            local a = live and math.max(live, s.a) or s.a
            rem[#rem + 1] = setmetatable({ a = a, n90 = p:craftsFor(s.r, a, s.b, o.conf) }, { __index = s })
            ids[s.r.id] = true
        end
    end
    local sh = p:shopping(rem, "p90")
    for id in pairs(sh.sub) do ids[id] = true end
    return sh, ids
end

function C.shoppingTerms(data, res, have, knows, rem, remIds)
    local out = {}
    if res.error then return out end
    for _, L in ipairs(res.p90.lines) do
        local q = L.buy or L.qty                  -- only what you still need to buy
        -- John, Dec 14, 2026: count what you have NOW (bags, bank, mailbox, bought but not collected), not what you
        -- had when the plan was made
        if rem then q = math.ceil((rem.buy[L.item] or 0) - 1e-9)
        elseif have then q = L.qty - (have(L.item) or 0) end
        if L.src == "AH" and q > 0 then
            out[#out + 1] = { searchString = iname(data, L.item), isExact = true, quantity = q }
        end
    end
    -- the recipes to buy at the auction house (John, Dec 14, 2026), unless you already have the recipe item
    for _, L in ipairs(res.learn or {}) do
        local a, r = L.acq, L.r
        local passed = remIds and r and r.id and not remIds[r.id]
        local haveIt = passed or have and r and r.tb and r.tb ~= 0 and (have(r.tb) or 0) >= 1
        local known = knows and r and r.id and knows(r.id)
        if a and r and a.kind == "ah" and not a.own and not haveIt and not known and r.item and r.item ~= "" then
            out[#out + 1] = { searchString = r.item, isExact = true, quantity = 1 }
        end
    end
    return out
end
