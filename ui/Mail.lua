-- Smart Profession Planner, ui\Mail.lua
-- Counts the items waiting in your mailbox, for the shopping list's "Have" column.
-- The game only shows mail while the mailbox is open, so each visit is counted and saved per character in
-- SmartProfessionPlannerDB.mail; the count is "as of your last mailbox visit". Cash-on-delivery mail is left out
-- (it isn't yours until you pay). Taking an item out updates the count at once.
-- Items you BUY at the auction house are added at once as "on the way" (John, Dec 14, 2026), so the count is right
-- before you open the mailbox. The next mailbox visit replaces them with what the mail really holds, so nothing is
-- counted twice. Unverified on Forever: the purchase events (the commodity ones are what Auctionator uses there).

local ADDON, SPP = ...

local M = {}
SPP.Mail = M

local function charKey()
    return (UnitName and UnitName("player") or "?") .. " - " .. (SPP.realmKey and SPP.realmKey() or "")
end

local function db()
    local d = SPP.UI and SPP.UI.db
    if not d then return nil end
    d.mail = d.mail or {}
    return d.mail
end

-- Read the open mailbox into the saved counts
function M.scan()
    local d = db()
    if not (d and GetInboxNumItems and GetInboxItem) then return end
    local shown, total = GetInboxNumItems()
    shown = shown or 0
    local items = {}
    local slots = ATTACHMENTS_MAX_RECEIVE or 16
    for i = 1, shown do
        local cod, hasItem = 0, true
        if GetInboxHeaderInfo then
            local _, _, _, _, _, c, _, h = GetInboxHeaderInfo(i)
            cod, hasItem = c or 0, h
        end
        if hasItem and cod == 0 then
            for a = 1, slots do
                local name, id, _, count = GetInboxItem(i, a)
                if name then
                    if not id and GetInboxItemLink then
                        local link = GetInboxItemLink(i, a)
                        id = link and tonumber(link:match("item:(%d+)"))
                    end
                    if id then items[id] = (items[id] or 0) + (count or 1) end
                end
            end
        end
    end
    d[charKey()] = { t = time(), letters = shown, total = total or shown, items = items }   -- also clears "on the way"
    local UI = SPP.UI
    if UI and UI.frame and UI.frame:IsShown() and UI.done then UI.bagsAt = GetTime() + 0.3 end
end

-- How many of an item wait in this character's mailbox (as of the last visit)
function M.count(id)
    local d = db()
    local e = d and d[charKey()]
    if not e then return 0 end
    return (e.items and e.items[id] or 0) + M.onTheWay(id)
end

-- Items bought at the auction house since your last mailbox visit (saved per character, forgotten after 30 days)
function M.onTheWay(id)
    local d = db()
    local e = d and d[charKey()]
    local w = e and e.way
    local n = 0
    local now = time and time() or 0
    if w then
        for _, x in ipairs(w) do
            if x[1] == id and now - x[3] < 30 * 86400 then n = n + x[2] end
        end
    end
    return n
end

-- A purchase: add it to this character's "on the way" list
function M.bought(id, qty)
    local d = db()
    if not (d and id and qty and qty > 0) then return end
    local k = charKey()
    d[k] = d[k] or { t = 0, letters = 0, total = 0, items = {} }
    d[k].way = d[k].way or {}
    d[k].way[#d[k].way + 1] = { id, qty, time and time() or 0 }
    local log = SPP.UI and SPP.UI.db
    if log then log.mailLog = (log.mailLog or "") .. string.format("%s bought %d x %d\n", date and date("%H:%M:%S") or "", id, qty) end
    local UI = SPP.UI
    if UI and UI.frame and UI.frame:IsShown() and UI.done then UI.bagsAt = GetTime() + 0.3 end
end

local inflight, lastBought = nil, {}
local bids, lastBid = {}, 0      -- single-item purchases being placed: { id, qty, time }

local function note(msg)
    local d = SPP.UI and SPP.UI.db
    if d then d.mailLog = ((d.mailLog or "") .. (date and date("%H:%M:%S") or "") .. " " .. msg .. "\n"):sub(-4000) end
end

-- What a bid is for, so a bought recipe counts with its real quantity: the modern auction house by auction id,
-- the older one by list position. Each is tried safely; nothing here is verified on Forever.
local function bidItem(auctionID)
    if C_AuctionHouse and C_AuctionHouse.GetAuctionInfoByID then
        local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
        if ok and type(info) == "table" then
            local id = info.itemKey and info.itemKey.itemID
            if not id and info.itemLink then id = tonumber(tostring(info.itemLink):match("item:(%d+)")) end
            return id, info.quantity or 1
        end
    end
end
local function legacyBidItem(index)
    if GetAuctionItemInfo then
        local ok, _, _, count, _, _, _, _, _, _, _, _, _, _, _, _, _, id = pcall(GetAuctionItemInfo, "list", index)
        if ok and tonumber(id) then return tonumber(id), tonumber(count) or 1 end
    end
    if GetAuctionItemLink then
        local ok, link = pcall(GetAuctionItemLink, "list", index)
        if ok and link then return tonumber(tostring(link):match("item:(%d+)")), 1 end
    end
end
local function noteBid(id, qty, how, auctionID)
    lastBid = GetTime()
    note("bid placed (" .. how .. "): item " .. tostring(id) .. " x " .. tostring(qty))
    if id then bids[#bids + 1] = { id, qty or 1, GetTime(), auctionID } end
end
pcall(function()
    if C_AuctionHouse and type(C_AuctionHouse.PlaceBid) == "function" then
        hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, price)
            local id, qty = bidItem(auctionID)
            noteBid(id, qty, "modern", auctionID)
        end)
    end
end)
pcall(function()
    if type(PlaceAuctionBid) == "function" then
        hooksecurefunc("PlaceAuctionBid", function(kind, index, price)
            local id, qty = legacyBidItem(index)
            noteBid(id, qty, "legacy")
        end)
    end
end)
pcall(function()
    if type(C_AuctionHouse.ConfirmCommoditiesPurchase) ~= "function" then return end
    hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(id, qty)
        inflight = { id = id, qty = qty, t = GetTime() }
    end)
end)

-- A purchase of one item is confirmed (by the "You won" chat line or the game's auction notification)
local function won(id, how)
    if inflight or (lastBought[id] and GetTime() - lastBought[id] < 10) then return end
    local qty = 1
    for i, b in ipairs(bids) do                     -- the bid we saw placed gives the real quantity
        if b[1] == id and GetTime() - b[3] < 60 then qty = b[2]; table.remove(bids, i); break end
    end
    lastBought[id] = GetTime()
    note("counted " .. qty .. " x " .. id .. " (" .. how .. ")")
    M.bought(id, qty)
end

-- For checking on the real game: every call to a buying function of the auction house is logged with its
-- arguments, and so is every auction event that follows a bid (John's recipe buys were not counted, Dec 14, 2026)
pcall(function()
    for name, f in pairs(C_AuctionHouse or {}) do
        if type(f) == "function" and type(name) == "string" and
           (name:find("Bid") or name:find("Buy") or name:find("Purchase") or name:find("Buyout")) then
            hooksecurefunc(C_AuctionHouse, name, function(...)
                lastBid = GetTime()
                note("call " .. name .. "(" .. table.concat({ tostringall and tostringall(...) or tostring((...)) }, ", ") .. ")")
            end)
        end
    end
end)

local watch = CreateFrame("Frame")
local SEEN = { "AUCTION_HOUSE_SHOW_NOTIFICATION", "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION",
               "AUCTION_HOUSE_PURCHASE_COMPLETED", "ITEM_PURCHASED", "AUCTION_BIDDER_LIST_UPDATE",
               "BID_ADDED", "AUCTION_ITEM_LIST_UPDATE", "UPDATE_PENDING_MAIL", "UI_ERROR_MESSAGE",
               "AUCTION_HOUSE_BROWSE_FAILURE", "AUCTION_HOUSE_NEW_RESULTS_RECEIVED" }
local seenSet = {}
for _, e in ipairs(SEEN) do seenSet[e] = true end
for _, e in ipairs({ "MAIL_SHOW", "MAIL_INBOX_UPDATE", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
                     "CHAT_MSG_SYSTEM" }) do pcall(watch.RegisterEvent, watch, e) end
for _, e in ipairs(SEEN) do pcall(watch.RegisterEvent, watch, e) end
watch:SetScript("OnEvent", function(_, event, msg, a2, a3)
    if seenSet[event] and event ~= "AUCTION_HOUSE_NEW_RESULTS_RECEIVED" and event ~= "AUCTION_ITEM_LIST_UPDATE" and
       GetTime() - lastBid < 30 then
        note("event " .. event .. " " .. tostring(msg) .. " " .. tostring(a2) .. " " .. tostring(a3))
    end
    if event == "COMMODITY_PURCHASE_SUCCEEDED" then
        if inflight and GetTime() - inflight.t < 30 then
            M.bought(inflight.id, inflight.qty)
            lastBought[inflight.id] = GetTime()
        end
        inflight = nil
    elseif event == "COMMODITY_PURCHASE_FAILED" then
        inflight = nil
    elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
        -- seen on Forever (Dec 14, 2026): the one reliable sign of a bought single item; its argument is the
        -- auction id of the bid we saw placed (there is no "You won" chat line)
        for _, b in ipairs(bids) do
            if b[4] == msg and GetTime() - b[3] < 60 then won(b[1], "purchase completed"); break end
        end
    elseif event == "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION" or event == "AUCTION_HOUSE_SHOW_NOTIFICATION" then
        -- the game's own notice that an auction was won (the arguments are a guess; the log above records them)
        local won_ = Enum and Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionWon
        if won_ ~= nil and msg == won_ then
            local link = a2 or a3
            local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
            if id then won(id, "notification") end
        end
    elseif event == "CHAT_MSG_SYSTEM" then
        if GetTime() - lastBid < 30 then note("chat after a bid: " .. tostring(msg)) end
        local pat = _G.ERR_AUCTION_WON_S
        local link = pat and type(msg) == "string" and msg:match("^" .. pat:gsub("%%s", "(.+)") .. "$")
        local id = link and tonumber(link:match("item:(%d+)"))
        if id then won(id, "chat") end
    elseif not seenSet[event] then
        M.scan()
    end
end)
