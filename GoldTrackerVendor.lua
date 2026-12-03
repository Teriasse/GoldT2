-- GoldTracker vendor assistant.
-- Shows vendor sell prices alongside the latest local Auctionator scan estimate.
-- Double-click a row to sell that entire bag stack to the currently open merchant.

local DOUBLE_CLICK_SECONDS = 0.35
local ROW_HEIGHT = 31
local PANEL_HEIGHT = 372
local PANEL_WIDTH = 292
local VIEW_ROWS = 10
local DEFAULT_AH_COMMISSION = 5
local REFRESH_DELAY = 0.25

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

local function KeyItemID(key)
    local text = tostring(key)
    return tonumber(text:match("^(%d+)$"))
        or tonumber(text:match("^gr:(%d+):"))
        or tonumber(text:match("^item:(%d+)"))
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

local function BuildHistoryIndex()
    local result = {}
    local snapshots = GoldTrackerDB and GoldTrackerDB.snap
    if type(snapshots) ~= "table" then return result end

    for key, days in pairs(snapshots) do
        local id = KeyItemID(key)
        if id and type(days) == "table" then
            local record = result[id]
            if not record then record = { prices = {}, latestDay = nil }; result[id] = record end
            for day, sample in pairs(days) do
                local dayNumber = tonumber(day)
                local price = type(sample) == "table" and tonumber(sample.p) or nil
                if dayNumber and price and price > 0 then
                    record.prices[#record.prices + 1] = price
                    if not record.latestDay or dayNumber > record.latestDay then record.latestDay = dayNumber end
                end
            end
        end
    end

    for _, record in pairs(result) do
        table.sort(record.prices)
        local n = #record.prices
        if n > 0 then
            record.median = n % 2 == 1
                and record.prices[(n + 1) / 2]
                or (record.prices[n / 2] + record.prices[n / 2 + 1]) / 2
            record.count = n
        end
        record.prices = nil
    end
    return result
end

local function GetAHCommission()
    local options = GoldTrackerDB and GoldTrackerDB.opts
    local commission = options and tonumber(options.commission)
    if not commission or commission < 0 or commission > 100 then commission = DEFAULT_AH_COMMISSION end
    return commission
end

local function UseBagItem(bag, slot)
    if C_Container and C_Container.UseContainerItem then
        C_Container.UseContainerItem(bag, slot)
    elseif UseContainerItem then
        UseContainerItem(bag, slot)
    end
end

local auctionPrices = {}
local history = {}
local items = {}
local refreshQueued = false
local refreshRequired = true

local backdropTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
local panel = CreateFrame("Frame", "GoldTrackerVendorAssistant", MerchantFrame, backdropTemplate)
panel:SetSize(PANEL_WIDTH, PANEL_HEIGHT)
panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 8, -24)
panel:SetFrameStrata("DIALOG")
panel:SetFrameLevel((MerchantFrame:GetFrameLevel() or 1) + 10)
panel:EnableMouse(true)
panel:SetClampedToScreen(true)

if panel.SetBackdrop then
    panel:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
        tile = true, tileSize = 32, edgeSize = 24,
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
subtitle:SetText("Vert = PNJ • Orangé = lié/PNJ uniquement")

local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hint:SetPoint("BOTTOMLEFT", 15, 13)
hint:SetWidth(260)
hint:SetJustifyH("LEFT")
hint:SetText("Double-clique une pile pour la vendre au PNJ.")

local scroll = CreateFrame("ScrollFrame", nil, panel)
scroll:SetPoint("TOPLEFT", 10, -58)
scroll:SetPoint("BOTTOMRIGHT", -20, 34)
scroll:EnableMouseWheel(true)

local scrollList = CreateFrame("Frame", nil, scroll)
scrollList:SetWidth(262)
scroll:SetScrollChild(scrollList)

local track = panel:CreateTexture(nil, "ARTWORK")
track:SetPoint("TOPRIGHT", -10, -58)
track:SetPoint("BOTTOMRIGHT", -10, 34)
track:SetWidth(3)
track:SetTexture("Interface\\Buttons\\WHITE8X8")
track:SetVertexColor(1, 1, 1, 0.06)

local thumb = panel:CreateTexture(nil, "OVERLAY")
thumb:SetWidth(3)
thumb:SetTexture("Interface\\Buttons\\WHITE8X8")
thumb:SetVertexColor(0.85, 0.68, 0.25, 0.90)

local currentOffset = 0
local function Clamp(value, low, high)
    value = tonumber(value) or low
    if value < low then return low end
    if value > high then return high end
    return value
end

local function SetScrollOffset(offset)
    local viewHeight = scroll:GetHeight() or (PANEL_HEIGHT - 92)
    local totalHeight = scrollList:GetHeight() or 0
    local maxOffset = math.max(0, totalHeight - viewHeight)
    currentOffset = Clamp(offset, 0, maxOffset)
    scroll:SetVerticalScroll(currentOffset)

    if maxOffset <= 0 then
        track:Hide()
        thumb:Hide()
        return
    end

    track:Show()
    thumb:Show()
    local thumbHeight = math.max(24, viewHeight * viewHeight / totalHeight)
    thumb:ClearAllPoints()
    thumb:SetHeight(thumbHeight)
    thumb:SetPoint("TOPRIGHT", track, "TOPRIGHT", 0, -(viewHeight - thumbHeight) * currentOffset / maxOffset)
end

scroll:SetScript("OnMouseWheel", function(_, delta)
    SetScrollOffset(currentOffset - delta * ROW_HEIGHT * 3)
end)

local rows = {}
local lastClick = { bag = nil, slot = nil, time = 0 }

local function FormatMoney(copper)
    copper = math.floor(tonumber(copper) or 0)
    if GetMoneyString then return GetMoneyString(copper, true) end
    return tostring(copper) .. "c"
end

local function MakeRow(index)
    local button = CreateFrame("Button", nil, scrollList)
    button:SetSize(262, ROW_HEIGHT - 2)
    button:SetPoint("TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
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
        if not self.link then return end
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

for i = 1, 50 do rows[i] = MakeRow(i) end

local function RebuildRows()
    local totalHeight = #items * ROW_HEIGHT
    scrollList:SetHeight(math.max(scroll:GetHeight() or 1, totalHeight))

    for i, button in ipairs(rows) do
        local item = items[i]
        if item then
            button.bag, button.slot, button.link, button.locked = item.bag, item.slot, item.link, item.locked
            button.isBound = item.bound
            button.vendorUnitText = item.vendorUnit > 0 and FormatMoney(item.vendorUnit) or "chargement…"
            button.auctionUnitText = item.auctionUnit and FormatMoney(item.auctionUnit) or nil
            button.auctionNetText = item.auctionNet and FormatMoney(item.auctionNet) or nil
            button.historyText = item.historyText
            button.icon:SetTexture(item.icon)

            if item.bound then
                button.background:SetColorTexture(0.34, 0.19, 0.06, 0.78)
                button.label:SetTextColor(1, 0.72, 0.28)
                button.label:SetText(item.link .. " |cffffaa33LIÉ • PNJ|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.vendorBetter then
                button.background:SetColorTexture(0.08, 0.30, 0.12, 0.72)
                button.label:SetTextColor(0.45, 1, 0.45)
                button.label:SetText(item.link .. " |cff66ff66PNJ +" .. FormatMoney(item.advantage) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.auctionNet and item.vendorUnit > 0 then
                button.background:SetColorTexture(0.10, 0.13, 0.22, 0.55)
                button.label:SetTextColor(0.75, 0.82, 1)
                button.label:SetText(item.link .. " |cff9bbcffHDV +" .. FormatMoney(item.auctionNet - item.vendorUnit) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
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

    SetScrollOffset(currentOffset)

    if #items == 0 then
        hint:SetText("Aucun objet trouvé dans les sacs.")
    else
        hint:SetText(#items .. " objet(s) vendable(s). Molette pour parcourir la liste.")
    end
end

local function RefreshIndexes()
    auctionPrices = BuildAuctionPriceIndex()
    history = BuildHistoryIndex()
end

local function RefreshVendorList()
    if not MerchantFrame or not MerchantFrame:IsShown() then return end

    if refreshRequired then
        RefreshIndexes()
        refreshRequired = false
    end

    local newItems = {}
    local bagCount = NUM_BAG_SLOTS or 4
    local bagIndices = {}
    for bag = 0, bagCount do bagIndices[#bagIndices + 1] = bag end

    -- The reagent/crafting bag is a separate container after the regular bag slots.
    local reagentBag = Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag
    if type(reagentBag) ~= "number" then reagentBag = bagCount + 1 end
    if reagentBag > bagCount then bagIndices[#bagIndices + 1] = reagentBag end

    local commission = GetAHCommission()

    for _, bag in ipairs(bagIndices) do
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
                local id = ItemID(link)
                local bound = IsItemBound(bag, slot, info)
                local vendorUnit = GetItemSellPrice(link)
                if vendorUnit <= 0 and id then RequestItemData(id) end

                local auctionUnit = not bound and id and auctionPrices[id] or nil
                local auctionNet = auctionUnit and math.floor(auctionUnit * (100 - commission) / 100) or nil
                local vendorBetter = not bound and vendorUnit > 0 and auctionNet and vendorUnit > auctionNet or false

                local historyText = "Pas encore d'historique GoldTracker multi-jours pour cet objet."
                local hist = id and history[id]
                if hist and hist.median then
                    local ageDays = hist.latestDay
                        and math.max(0, math.floor(time() / 86400) - hist.latestDay)
                        or 0
                    historyText = "Historique GoldTracker : médiane " .. FormatMoney(hist.median)
                        .. " sur " .. hist.count .. " jour(s), dernier relevé il y a " .. ageDays .. " jour(s)."
                end

                newItems[#newItems + 1] = {
                    bag = bag, slot = slot, icon = icon, count = count, link = link,
                    locked = locked, bound = bound, vendorUnit = vendorUnit,
                    vendorTotal = vendorUnit * count, auctionUnit = auctionUnit,
                    auctionNet = auctionNet,
                    advantage = auctionNet and vendorUnit - auctionNet or nil,
                    vendorBetter = vendorBetter, historyText = historyText,
                }
            end
        end
    end

    table.sort(newItems, function(a, b)
        if a.bound ~= b.bound then return a.bound end
        if a.vendorBetter ~= b.vendorBetter then return a.vendorBetter end
        if a.vendorBetter and b.vendorBetter and a.advantage ~= b.advantage then
            return a.advantage > b.advantage
        end
        return a.vendorTotal > b.vendorTotal
    end)

    items = newItems
    RebuildRows()
end

local function QueueRefresh(delay, rebuildIndexes)
    if rebuildIndexes then refreshRequired = true end
    if refreshQueued then return end
    refreshQueued = true
    local function run()
        refreshQueued = false
        RefreshVendorList()
    end
    if C_Timer and C_Timer.After then C_Timer.After(delay or REFRESH_DELAY, run) else run() end
end

panel:Hide()

local events = CreateFrame("Frame")
for _, event in ipairs({
    "MERCHANT_SHOW", "MERCHANT_CLOSED", "BAG_UPDATE", "BAG_UPDATE_DELAYED",
    "GET_ITEM_INFO_RECEIVED", "PLAYER_ENTERING_WORLD", "AUCTION_HOUSE_CLOSED"
}) do
    pcall(events.RegisterEvent, events, event)
end
if C_Item and C_Item.RequestLoadItemDataByID then
    pcall(events.RegisterEvent, events, "ITEM_DATA_LOAD_RESULT")
end

events:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_SHOW" then
        refreshRequired = true
        panel:Show()
        QueueRefresh(0.10)
    elseif event == "MERCHANT_CLOSED" then
        panel:Hide()
        lastClick.bag, lastClick.slot, lastClick.time = nil, nil, 0
    elseif event == "AUCTION_HOUSE_CLOSED" then
        refreshRequired = true
        QueueRefresh(0.25)
    elseif event == "PLAYER_ENTERING_WORLD" then
        if MerchantFrame and MerchantFrame:IsShown() then
            refreshRequired = true
            QueueRefresh(0.10)
        end
    else
        QueueRefresh(REFRESH_DELAY)
    end
end)
