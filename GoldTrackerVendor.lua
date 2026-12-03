-- GoldTracker vendor assistant.
-- Lists bag items with vendor value and a local Auctionator scan estimate.
-- Auction House prices are estimates from local scan data, never guaranteed live prices.

local DOUBLE_CLICK_SECONDS = 0.35
local ROW_HEIGHT = 31
local ROWS_PER_PAGE = 12
local DEFAULT_AH_COMMISSION = 5

local function GetBagItemInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then
            local link = info.hyperlink
            if not link and C_Container.GetContainerItemLink then
                link = C_Container.GetContainerItemLink(bag, slot)
            end
            return info.iconFileID, info.stackCount or 1, link, info.isLocked, info
        end
        return nil
    end
    if not GetContainerItemInfo then return nil end
    local icon, count, _, _, _, _, link, _, _, _, _, _, _, _, locked = GetContainerItemInfo(bag, slot)
    if not link and GetContainerItemLink then link = GetContainerItemLink(bag, slot) end
    return icon, count or 1, link, locked, nil
end

local function IsItemBound(bag, slot, info)
    if info and type(info.isBound) == "boolean" then return info.isBound end
    if C_Item and C_Item.IsBound and ItemLocation and ItemLocation.CreateFromBagAndSlot then
        local ok, bound = pcall(C_Item.IsBound, ItemLocation:CreateFromBagAndSlot(bag, slot))
        if ok and type(bound) == "boolean" then return bound end
    end
    return false
end

local function GetItemSellPrice(link)
    if not link then return 0 end
    local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not info then return 0 end
    -- pcall adds a success flag; sellPrice is GetItemInfo's 11th return value.
    local result = { pcall(info, link) }
    if not result[1] then return 0 end
    return tonumber(result[12]) or 0
end

local function RequestItemData(itemID)
    if not itemID then return end
    if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, itemID)
    elseif RequestLoadItemDataByID then
        pcall(RequestLoadItemDataByID, itemID)
    end
end

local function ItemID(link)
    return tonumber(tostring(link or ""):match("item:(%d+)"))
end

local function EntryPrice(entry)
    if type(entry) ~= "table" then return nil end
    return tonumber(entry.m) or tonumber(entry.minBuyout) or tonumber(entry.minBuyoutPrice)
end

local function FindItemPrice(items, wantedID)
    if type(items) ~= "table" then return nil end
    local best
    for key, entry in pairs(items) do
        local keyText = tostring(key)
        local id = tonumber(keyText:match("^(%d+)$"))
            or tonumber(keyText:match("^gr:(%d+):"))
            or tonumber(keyText:match("^item:(%d+)"))
        if id == wantedID then
            local price = EntryPrice(entry)
            if price and price > 0 and (not best or price < best) then best = price end
        end
    end
    return best
end

local function GetAuctionPrice(itemID)
    if not itemID or type(AUCTIONATOR_PRICE_DATABASE) ~= "table" then return nil end
    local source = AUCTIONATOR_PRICE_DATABASE
    local realm = (GetRealmName and GetRealmName()) or ""

    for key, items in pairs(source) do
        if type(items) == "table" and realm ~= "" and tostring(key):find(realm, 1, true) then
            local price = FindItemPrice(items, itemID)
            if price then return price end
        end
    end

    local price = FindItemPrice(source, itemID)
    if price then return price end
    for _, items in pairs(source) do
        if type(items) == "table" then
            price = FindItemPrice(items, itemID)
            if price then return price end
        end
    end
    return nil
end

local function GetHistory(itemID)
    local snapshots = GoldTrackerDB and GoldTrackerDB.snap
    if not itemID or type(snapshots) ~= "table" then return nil end
    local prices, latestDay = {}, nil
    for key, days in pairs(snapshots) do
        local keyText = tostring(key)
        local id = tonumber(keyText:match("^(%d+)"))
            or tonumber(keyText:match("^gr:(%d+):"))
            or tonumber(keyText:match("^item:(%d+)"))
        if id == itemID and type(days) == "table" then
            for day, sample in pairs(days) do
                local dayNumber = tonumber(day)
                local price = type(sample) == "table" and tonumber(sample.p) or nil
                if dayNumber and price and price > 0 then
                    prices[#prices + 1] = price
                    if not latestDay or dayNumber > latestDay then latestDay = dayNumber end
                end
            end
        end
    end
    if #prices == 0 then return nil end
    table.sort(prices)
    local n = #prices
    local median = n % 2 == 1 and prices[(n + 1) / 2] or (prices[n / 2] + prices[n / 2 + 1]) / 2
    return median, n, latestDay
end

local function GetAHCommission()
    local options = GoldTrackerDB and GoldTrackerDB.opts
    local commission = options and tonumber(options.commission)
    if not commission or commission < 0 or commission > 100 then
        commission = DEFAULT_AH_COMMISSION
    end
    return commission
end

local function UseBagItem(bag, slot)
    if C_Container and C_Container.UseContainerItem then
        C_Container.UseContainerItem(bag, slot)
    elseif UseContainerItem then
        UseContainerItem(bag, slot)
    end
end

local backdropTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
local panel = CreateFrame("Frame", "GoldTrackerVendorAssistant", MerchantFrame, backdropTemplate)
panel:SetSize(292, ROWS_PER_PAGE * ROW_HEIGHT + 94)
panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 8, -24)
panel:SetFrameStrata("DIALOG")
panel:SetFrameLevel((MerchantFrame:GetFrameLevel() or 1) + 10)

if panel.SetBackdrop then
    panel:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
        tile = true,
        tileSize = 32,
        edgeSize = 24,
        insets = { left = 8, right = 8, top = 8, bottom = 8 },
    })
    panel:SetBackdropColor(0.06, 0.07, 0.10, 0.96)
end

local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", 16, -14)
title:SetText("GoldTracker — marchand")
title:SetTextColor(1, 0.82, 0.18)

local subtitle = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
subtitle:SetWidth(258)
subtitle:SetJustifyH("LEFT")
subtitle:SetText("Vert = PNJ plus rentable • Orangé = objet lié, vente PNJ uniquement")

local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hint:SetPoint("BOTTOMLEFT", 15, 13)
hint:SetWidth(260)
hint:SetJustifyH("LEFT")
hint:SetText("Double-clique une pile pour la vendre au PNJ.")

local rows = {}
local lastClick = { bag = nil, slot = nil, time = 0 }
local refreshQueued = false

local function MakeRow(index)
    local button = CreateFrame("Button", nil, panel)
    button:SetSize(262, ROW_HEIGHT - 2)
    button:SetPoint("TOPLEFT", panel, "TOPLEFT", 15, -59 - (index - 1) * ROW_HEIGHT)
    button:RegisterForClicks("LeftButtonUp")

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(0.12, 0.14, 0.17, 0.55)
    button.background = background

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(25, 25)
    icon:SetPoint("LEFT", 2, 0)
    button.icon = icon

    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    label:SetWidth(225)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    button.label = label

    button:SetScript("OnEnter", function(self)
        if self.link then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink(self.link)
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Prix marchand : " .. (self.vendorUnitText or "inconnu"), 1, 0.82, 0.2)
            if self.isBound then
                GameTooltip:AddLine("Objet lié : ne peut pas être vendu à l'hôtel des ventes.", 1, 0.65, 0.2, true)
            elseif self.auctionUnitText then
                GameTooltip:AddLine("Prix HDV estimé (dernier scan) : " .. self.auctionUnitText, 0.55, 0.8, 1)
                GameTooltip:AddLine("Net HDV estimé après commission : " .. self.auctionNetText, 0.55, 0.8, 1)
            else
                GameTooltip:AddLine("Prix HDV inconnu : aucun prix trouvé dans le scan local.", 0.75, 0.75, 0.75, true)
            end
            if self.historyText then GameTooltip:AddLine(self.historyText, 0.8, 0.75, 0.5, true) end
            GameTooltip:AddLine("Double-clique pour vendre toute la pile au marchand.", 1, 0.82, 0)
            GameTooltip:Show()
        end
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    button:SetScript("OnClick", function(self)
        if not self.bag or not self.slot or self.locked then return end
        local now = GetTime()
        if lastClick.bag == self.bag and lastClick.slot == self.slot and now - lastClick.time <= DOUBLE_CLICK_SECONDS then
            lastClick.bag, lastClick.slot, lastClick.time = nil, nil, 0
            UseBagItem(self.bag, self.slot)
            hint:SetText("Pile envoyée au marchand. La liste s'actualise ensuite.")
        else
            lastClick.bag, lastClick.slot, lastClick.time = self.bag, self.slot, now
            hint:SetText("Clique encore rapidement sur cette pile pour confirmer la vente.")
        end
    end)
    return button
end

for i = 1, ROWS_PER_PAGE do rows[i] = MakeRow(i) end

local function FormatMoney(copper)
    copper = math.floor(tonumber(copper) or 0)
    if GetMoneyString then return GetMoneyString(copper, true) end
    return tostring(copper) .. "c"
end

local function RefreshVendorList()
    if not MerchantFrame or not MerchantFrame:IsShown() then return end

    local items = {}
    local bagCount = NUM_BAG_SLOTS or 4
    local commission = GetAHCommission()
    for bag = 0, bagCount do
        local slots
        if C_Container and C_Container.GetContainerNumSlots then
            slots = C_Container.GetContainerNumSlots(bag)
        elseif GetContainerNumSlots then
            slots = GetContainerNumSlots(bag)
        else
            slots = 0
        end
        for slot = 1, slots or 0 do
            local icon, count, link, locked, info = GetBagItemInfo(bag, slot)
            if link then
                local itemID = ItemID(link)
                local bound = IsItemBound(bag, slot, info)
                local vendorUnit = GetItemSellPrice(link)
                if vendorUnit <= 0 and itemID then RequestItemData(itemID) end
                local auctionUnit = bound and nil or GetAuctionPrice(itemID)
                local auctionNetUnit = auctionUnit and math.floor(auctionUnit * (100 - commission) / 100) or nil
                local vendorBetter = not bound and vendorUnit > 0 and auctionNetUnit and vendorUnit > auctionNetUnit or false
                local historyMedian, historyCount, historyDay = GetHistory(itemID)
                local ageDays = historyDay and math.max(0, math.floor(time() / 86400) - historyDay) or nil
                items[#items + 1] = {
                    bag = bag, slot = slot, icon = icon, count = count, link = link,
                    locked = locked, bound = bound, vendorUnit = vendorUnit,
                    vendorTotal = vendorUnit * count, auctionUnit = auctionUnit,
                    auctionNetUnit = auctionNetUnit,
                    advantage = auctionNetUnit and (vendorUnit - auctionNetUnit) or nil,
                    vendorBetter = vendorBetter, historyMedian = historyMedian,
                    historyCount = historyCount, historyAge = ageDays,
                }
            end
        end
    end

    table.sort(items, function(a, b)
        if a.bound ~= b.bound then return a.bound end
        if a.vendorBetter ~= b.vendorBetter then return a.vendorBetter end
        if a.vendorBetter and b.vendorBetter and a.advantage ~= b.advantage then
            return a.advantage > b.advantage
        end
        return a.vendorTotal > b.vendorTotal
    end)

    for i, button in ipairs(rows) do
        local item = items[i]
        if item then
            button.bag, button.slot, button.link, button.locked = item.bag, item.slot, item.link, item.locked
            button.isBound = item.bound
            button.vendorUnitText = item.vendorUnit > 0 and FormatMoney(item.vendorUnit) or "chargement…"
            button.auctionUnitText = item.auctionUnit and FormatMoney(item.auctionUnit) or nil
            button.auctionNetText = item.auctionNetUnit and FormatMoney(item.auctionNetUnit) or nil
            if item.historyMedian then
                button.historyText = "Historique GoldTracker : médiane " .. FormatMoney(item.historyMedian) ..
                    " sur " .. item.historyCount .. " jour(s), dernier relevé il y a " .. item.historyAge .. " jour(s)."
            else
                button.historyText = "Pas encore d'historique GoldTracker multi-jours pour cet objet."
            end
            button.icon:SetTexture(item.icon)

            if item.bound then
                -- Orangé/ambre, comme l'indication de liaison du jeu : distinct du vert de rentabilité.
                button.background:SetColorTexture(0.34, 0.19, 0.06, 0.78)
                button.label:SetTextColor(1, 0.72, 0.28)
                button.label:SetText(item.link .. " |cffffaa33LIÉ • PNJ|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.vendorBetter then
                button.background:SetColorTexture(0.08, 0.30, 0.12, 0.72)
                button.label:SetTextColor(0.45, 1, 0.45)
                button.label:SetText(item.link .. " |cff66ff66PNJ +" .. FormatMoney(item.advantage) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.auctionNetUnit and item.vendorUnit > 0 then
                button.background:SetColorTexture(0.10, 0.13, 0.22, 0.55)
                button.label:SetTextColor(0.75, 0.82, 1)
                button.label:SetText(item.link .. " |cff9bbcffHDV +" .. FormatMoney(item.auctionNetUnit - item.vendorUnit) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.vendorUnit > 0 then
                button.background:SetColorTexture(0.12, 0.14, 0.17, 0.55)
                button.label:SetTextColor(1, 1, 1)
                button.label:SetText(item.link .. " |cffaaaaaaPNJ " .. FormatMoney(item.vendorUnit) .. "/u ×" .. item.count .. "|r")
            else
                button.background:SetColorTexture(0.22, 0.16, 0.07, 0.55)
                button.label:SetTextColor(1, 0.82, 0.45)
                button.label:SetText(item.link .. " |cffffcc66prix en chargement|r  |cffaaaaaa×" .. item.count .. "|r")
            end
            button:Show()
        else
            button.bag, button.slot, button.link, button.isBound = nil, nil, nil, nil
            button:Hide()
        end
    end

    if #items == 0 then
        hint:SetText("Aucun objet trouvé dans les sacs.")
    elseif #items > ROWS_PER_PAGE then
        hint:SetText("Orangé = lié/PNJ uniquement • vert = PNJ plus rentable. " .. ROWS_PER_PAGE .. " piles affichées.")
    else
        hint:SetText("Orangé = lié/PNJ uniquement • vert = PNJ plus rentable.")
    end
end

local function QueueRefresh()
    if refreshQueued then return end
    refreshQueued = true
    local function run()
        refreshQueued = false
        RefreshVendorList()
    end
    if C_Timer and C_Timer.After then C_Timer.After(0, run) else run() end
end

local function RefreshAfterMerchantOpens()
    QueueRefresh()
    if C_Timer and C_Timer.After then
        C_Timer.After(0.15, QueueRefresh)
        C_Timer.After(0.6, QueueRefresh)
        C_Timer.After(1.5, QueueRefresh)
    end
end

panel:Hide()

local events = CreateFrame("Frame")
for _, event in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "BAG_UPDATE", "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED", "PLAYER_ENTERING_WORLD" }) do
    pcall(events.RegisterEvent, events, event)
end
if C_Item and C_Item.RequestLoadItemDataByID then
    pcall(events.RegisterEvent, events, "ITEM_DATA_LOAD_RESULT")
end
events:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_SHOW" then
        panel:Show()
        RefreshAfterMerchantOpens()
    elseif event == "MERCHANT_CLOSED" then
        panel:Hide()
        lastClick.bag, lastClick.slot, lastClick.time = nil, nil, 0
    elseif event == "PLAYER_ENTERING_WORLD" then
        if MerchantFrame and MerchantFrame:IsShown() then RefreshAfterMerchantOpens() end
    else
        QueueRefresh()
    end
end)
