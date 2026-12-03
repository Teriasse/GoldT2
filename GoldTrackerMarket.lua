-- Merchant-window market context for GoldTrackerVendor.
-- Auctionator prices are estimates; this module never implies a sale is guaranteed.

local UPDATE_DELAY = 0.15
local DEFAULT_AH_COMMISSION = 5
local installedRows = setmetatable({}, { __mode = "k" })
local prices = {}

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

local function GetHistory(itemID)
    local snapshots = GoldTrackerDB and GoldTrackerDB.snap
    if type(snapshots) ~= "table" then return nil end

    local samples = {}
    for key, days in pairs(snapshots) do
        if KeyItemID(key) == itemID and type(days) == "table" then
            for day, sample in pairs(days) do
                local dayNumber = tonumber(day)
                local price = type(sample) == "table" and tonumber(sample.p) or nil
                if dayNumber and price and price > 0 then
                    samples[#samples + 1] = { day = dayNumber, price = price }
                end
            end
        end
    end
    if #samples == 0 then return nil end

    table.sort(samples, function(a, b) return a.day < b.day end)
    local pricesForMedian = {}
    for _, sample in ipairs(samples) do pricesForMedian[#pricesForMedian + 1] = sample.price end
    table.sort(pricesForMedian)
    local n = #pricesForMedian
    local median = n % 2 == 1
        and pricesForMedian[(n + 1) / 2]
        or (pricesForMedian[n / 2] + pricesForMedian[n / 2 + 1]) / 2

    return {
        samples = samples,
        count = n,
        median = median,
        latest = samples[n],
    }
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
    if not threshold and history and history.count >= 4 then
        local baseline = {}
        for i = 1, #history.samples - 1 do
            baseline[#baseline + 1] = history.samples[i].price
        end
        table.sort(baseline)
        local n = #baseline
        local median = n % 2 == 1
            and baseline[(n + 1) / 2]
            or (baseline[n / 2] + baseline[n / 2 + 1]) / 2
        if median >= 100 and currentPrice <= median * 0.7 then
            return "Prix estimé au moins 30 % sous la médiane précédente (" .. FormatMoney(median) .. ")."
        end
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
    local history = GetHistory(id)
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
    local alert = id and GetAlert(id, prices[id], GetHistory(id))
    if alert then
        button.gtAlertMark:SetText("|cffff3434!|r")
        button.gtAlertMark:Show()
    else
        button.gtAlertMark:Hide()
    end
end

local function InstallRow(button)
    if installedRows[button] then
        RefreshRow(button)
        return
    end
    installedRows[button] = true
    button:HookScript("OnEnter", AddMarketDetails)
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

local function RefreshMerchant()
    prices = BuildAuctionPriceIndex()
    local panel = _G.GoldTrackerVendorAssistant
    if not panel then return end

    for _, region in ipairs({ panel:GetRegions() }) do
        if region.GetText and region:GetText() == "Vert = PNJ • Orangé = lié/PNJ uniquement" then
            region:SetText("HDV = estimation locale, vente non garantie.")
            break
        end
    end
    Visit(panel, 0)
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "MERCHANT_SHOW", "BAG_UPDATE_DELAYED", "AUCTION_HOUSE_CLOSED", "GET_ITEM_INFO_RECEIVED" }) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_SHOW" or event == "AUCTION_HOUSE_CLOSED" then
        if C_Timer and C_Timer.After then
            C_Timer.After(UPDATE_DELAY, RefreshMerchant)
        else
            RefreshMerchant()
        end
    elseif MerchantFrame and MerchantFrame:IsShown() then
        RefreshMerchant()
    end
end)
