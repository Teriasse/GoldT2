-- Merchant-window market context for GoldTrackerVendor.
-- Auctionator prices are estimates; this module never implies a sale is guaranteed.

local UPDATE_DELAY = 0.15
local installedRows = setmetatable({}, { __mode = "k" })
local prices = {}
local historyByItem = {}
local subtitleUpdated = false

local function ItemID(link)
    return tonumber(tostring(link or ""):match("item:(%d+)"))
end

local function KeyItemID(key)
    local text = tostring(key)
    return tonumber(text:match("^(%d+)$"))
        or tonumber(text:match("^gr:(%d+):"))
        or tonumber(text:match("^item:(%d+)"))
end

local function FormatMoney(value)
    value = math.floor(tonumber(value) or 0)
    if GetMoneyString then return GetMoneyString(value, true) end
    return tostring(value) .. "c"
end

local function PriceEntry(entry)
    if type(entry) ~= "table" then return nil end
    local price = tonumber(entry.m) or tonumber(entry.minBuyout) or tonumber(entry.minBuyoutPrice)
    return price and price > 0 and price or nil
end

-- Only rebuild these indexes when opening the merchant or after an AH scan.
-- In particular, bag updates must not rescan Auctionator's entire price database.
local function BuildAuctionPriceIndex()
    local result = {}
    local source = AUCTIONATOR_PRICE_DATABASE
    if type(source) ~= "table" then return result end

    local function addTable(items, onlyMissing)
        if type(items) ~= "table" then return end
        for key, entry in pairs(items) do
            local id = KeyItemID(key)
            if id and (not onlyMissing or not result[id]) then
                local price = PriceEntry(entry)
                if price then result[id] = price end
            end
        end
    end

    local realm = (GetRealmName and GetRealmName()) or ""
    if realm ~= "" then
        for key, items in pairs(source) do
            if type(items) == "table" and tostring(key):find(realm, 1, true) then
                addTable(items, false)
            end
        end
    end
    addTable(source, true)
    for _, items in pairs(source) do addTable(items, true) end
    return result
end

-- Build a single history index. The former per-row lookup walked every saved
-- snapshot repeatedly, which became expensive with a large scan history.
local function BuildHistoryIndex()
    local result = {}
    local snapshots = GoldTrackerDB and GoldTrackerDB.snap
    if type(snapshots) ~= "table" then return result end

    for key, days in pairs(snapshots) do
        local id = KeyItemID(key)
        if id and type(days) == "table" then
            local record = result[id]
            if not record then
                record = { byDay = {} }
                result[id] = record
            end
            for day, sample in pairs(days) do
                local dayNumber = tonumber(day)
                local price = type(sample) == "table" and tonumber(sample.p) or nil
                if dayNumber and price and price > 0 then
                    record.byDay[dayNumber] = price
                end
            end
        end
    end

    for _, record in pairs(result) do
        local samples = {}
        for day, price in pairs(record.byDay) do
            samples[#samples + 1] = { day = day, price = price }
        end
        table.sort(samples, function(a, b) return a.day < b.day end)
        record.byDay = nil
        record.samples = samples
        record.count = #samples

        local values = {}
        for i, sample in ipairs(samples) do values[i] = sample.price end
        table.sort(values)
        local n = #values
        if n > 0 then
            record.median = n % 2 == 1 and values[(n + 1) / 2]
                or (values[n / 2] + values[n / 2 + 1]) / 2
        end
        if n > 1 then
            local previousCount = n - 1
            record.previousMedian = previousCount % 2 == 1
                and values[(previousCount + 1) / 2]
                or (values[previousCount / 2] + values[previousCount / 2 + 1]) / 2
        end
        record.latest = samples[n]
    end
    return result
end

local function GetWatch(itemID)
    local watch = GoldTrackerDB and GoldTrackerDB.watch
    if type(watch) ~= "table" then return nil end
    return watch[itemID] or watch[tostring(itemID)]
end

local function GetAlert(itemID, currentPrice, history)
    local watch = GetWatch(itemID)
    if not watch or not currentPrice then return nil end
    local threshold = tonumber(watch.seuil)
    if threshold and currentPrice <= threshold then
        return "Prix estimé sous le seuil suivi (" .. FormatMoney(threshold) .. ")."
    end
    local baseline = history and history.previousMedian
    if not threshold and history and history.count >= 4 and baseline and baseline >= 100
        and currentPrice <= baseline * 0.7 then
        return "Prix estimé au moins 30 % sous la médiane précédente (" .. FormatMoney(baseline) .. ")."
    end
    return nil
end

local function AgeDescription(day)
    local today = math.floor(time() / 86400)
    local age = math.max(0, today - day)
    if age == 0 then return "aujourd'hui (date seulement; heure inconnue)" end
    if age == 1 then return "hier (date seulement; heure inconnue)" end
    return "il y a " .. age .. " jours (date seulement)"
end

local function AddMarketDetails(button)
    if not button or not button.link or not GameTooltip:IsShown() then return end
    local id = ItemID(button.link)
    if not id then return end

    local current = prices[id]
    local history = historyByItem[id]
    local alert = GetAlert(id, current, history)

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Marché — estimation, pas une garantie de vente", 1, 0.82, 0.2, true)
    if current then
        GameTooltip:AddLine("Estimation Auctionator chargée : " .. FormatMoney(current), 0.55, 0.8, 1)
        GameTooltip:AddLine("Horodatage du scan Auctionator non fourni par la donnée locale.", 0.75, 0.75, 0.75, true)
    else
        GameTooltip:AddLine("Aucune estimation Auctionator trouvée dans la base locale.", 0.75, 0.75, 0.75, true)
    end

    if history then
        GameTooltip:AddLine("GoldTracker : " .. history.count .. " relevé(s) journalier(s), médiane " .. FormatMoney(history.median), 0.8, 0.75, 0.5, true)
        GameTooltip:AddLine("Dernier relevé GoldTracker : " .. AgeDescription(history.latest.day) .. " — " .. FormatMoney(history.latest.price), 0.8, 0.75, 0.5, true)
        GameTooltip:AddLine("L'historique conserve au plus un relevé par jour; ce n'est pas un historique de ventes.", 0.7, 0.7, 0.7, true)
    else
        GameTooltip:AddLine("Pas encore de relevé GoldTracker pour cet objet.", 0.75, 0.75, 0.75, true)
    end

    if GetWatch(id) then
        if alert then
            GameTooltip:AddLine("ALERTE de suivi : " .. alert, 1, 0.35, 0.25, true)
        else
            GameTooltip:AddLine("Objet suivi : aucun seuil d'alerte atteint avec l'estimation actuelle.", 0.65, 0.85, 1, true)
        end
    end
    GameTooltip:Show()
end

local function RefreshRow(button)
    if not button then return end
    if not button.gtAlertMark then
        button.gtAlertMark = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        button.gtAlertMark:SetPoint("TOPRIGHT", button, "TOPRIGHT", -3, -1)
    end

    local id = ItemID(button.link)
    local alert = id and GetAlert(id, prices[id], historyByItem[id])
    if alert then
        button.gtAlertMark:SetText("|cffff3434!|r")
        button.gtAlertMark:Show()
    else
        button.gtAlertMark:Hide()
    end
end

local function InstallRow(button)
    if installedRows[button] then return end
    installedRows[button] = true
    button:HookScript("OnEnter", function(self)
        RefreshRow(self)
        AddMarketDetails(self)
    end)
    button:HookScript("OnShow", function(self) RefreshRow(self) end)
    RefreshRow(button)
end

local function Visit(parent, depth)
    if not parent or depth > 3 or not parent.GetChildren then return end
    local children = { parent:GetChildren() }
    for _, child in ipairs(children) do
        if child.label and child.icon then InstallRow(child) end
        Visit(child, depth + 1)
    end
end

local function RefreshMerchant(rebuildIndexes)
    if rebuildIndexes then
        prices = BuildAuctionPriceIndex()
        historyByItem = BuildHistoryIndex()
    end

    local panel = _G.GoldTrackerVendorAssistant
    if not panel then return end

    if not subtitleUpdated then
        for _, region in ipairs({ panel:GetRegions() }) do
            if region.GetText and region:GetText() == "Vert = PNJ • Orangé = lié/PNJ uniquement" then
                region:SetText("HDV = estimation locale, vente non garantie.")
                subtitleUpdated = true
                break
            end
        end
    end
    Visit(panel, 0)
end

local function QueueRefresh(rebuildIndexes)
    if C_Timer and C_Timer.After then
        C_Timer.After(UPDATE_DELAY, function() RefreshMerchant(rebuildIndexes) end)
    else
        RefreshMerchant(rebuildIndexes)
    end
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "MERCHANT_SHOW", "AUCTION_HOUSE_CLOSED" }) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event)
    -- Bag contents are already refreshed by GoldTrackerVendor. Row marks are
    -- checked lazily on show/hover, avoiding work on every bag-update event.
    if event == "MERCHANT_SHOW" or event == "AUCTION_HOUSE_CLOSED" then
        QueueRefresh(true)
    end
end)
