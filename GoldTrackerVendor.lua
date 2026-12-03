-- GoldTracker vendor assistant.
-- Shows vendor sell prices alongside the latest local Auctionator scan estimate.
-- Double-click a row to sell that entire bag stack to the currently open merchant.

local DOUBLE_CLICK_SECONDS = 0.35
local ROW_HEIGHT = 31
local ROWS_PER_PAGE = 12
local DEFAULT_AH_COMMISSION = 5

local function GetBagItemInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then
            return info.iconFileID, info.stackCount or 1, info.hyperlink, info.isLocked
        end
        return nil
    end
    local icon, count, _, _, _, _, link, _, _, _, _, _, _, _, locked = GetContainerItemInfo(bag, slot)
    return icon, count or 1, link, locked
end

local function GetItemSellPrice(link)
    if not link then return 0 end
    local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not info then return 0 end
    local ok, _, _, _, _, _, _, _, _, _, price = pcall(info, link)
    return ok and tonumber(price) or 0
end

local function ItemID(link)
    return tonumber(tostring(link or ""):match("item:(%d+)"))
end

local function EntryPrice(entry)
    if type(entry) ~= "table" then return nil end
    -- Auctionator scan database records commonly store minimum buyout in `m`.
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

    -- Prefer the current realm's local scan if the database is realm-indexed.
    for key, items in pairs(source) do
        if type(items) == "table" and realm ~= "" and tostring(key):find(realm, 1, true) then
            local price = FindItemPrice(items, itemID)
            if price then return price end
        end
    end

    -- Support databases stored directly at the root and older/unscoped layouts.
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
subtitle:SetText("PNJ comparé au dernier scan Auctionator (commission déduite).")

local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hint:SetPoint("BOTTOMLEFT", 15, 13)
hint:SetWidth(260)
hint:SetJustifyH("LEFT")
hint:SetText("Double-clique une pile pour la vendre au PNJ.")

local rows = {}
local lastClick = { bag = nil, slot = nil, time = 0 }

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
            if self.auctionUnitText then
                GameTooltip:AddLine("Prix HDV estimé (dernier scan) : " .. self.auctionUnitText, 0.55, 0.8, 1)
                GameTooltip:AddLine("Net HDV estimé après commission : " .. self.auctionNetText, 0.55, 0.8, 1)
            else
                GameTooltip:AddLine("Prix HDV inconnu : aucun prix trouvé dans le scan local.", 0.75, 0.75, 0.75, true)
            end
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
            local icon, count, link, locked = GetBagItemInfo(bag, slot)
            if link and not locked then
                local itemID = ItemID(link)
                local vendorUnit = GetItemSellPrice(link)
                if vendorUnit > 0 then
                    local auctionUnit = GetAuctionPrice(itemID)
                    local auctionNetUnit = auctionUnit and math.floor(auctionUnit * (100 - commission) / 100) or nil
                    local isVendorBetter = auctionNetUnit and vendorUnit > auctionNetUnit
                    items[#items + 1] = {
                        bag = bag,
                        slot = slot,
                        icon = icon,
                        count = count,
                        link = link,
                        vendorUnit = vendorUnit,
                        vendorTotal = vendorUnit * count,
                        auctionUnit = auctionUnit,
                        auctionNetUnit = auctionNetUnit,
                        advantage = auctionNetUnit and (vendorUnit - auctionNetUnit) or nil,
                        vendorBetter = isVendorBetter,
                    }
                end
            end
        end
    end

    table.sort(items, function(a, b)
        if a.vendorBetter ~= b.vendorBetter then return a.vendorBetter end
        if a.vendorBetter and b.vendorBetter and a.advantage ~= b.advantage then
            return a.advantage > b.advantage
        end
        return a.vendorTotal > b.vendorTotal
    end)

    for i, button in ipairs(rows) do
        local item = items[i]
        if item then
            button.bag, button.slot, button.link, button.locked = item.bag, item.slot, item.link, false
            button.vendorUnitText = FormatMoney(item.vendorUnit)
            button.auctionUnitText = item.auctionUnit and FormatMoney(item.auctionUnit) or nil
            button.auctionNetText = item.auctionNetUnit and FormatMoney(item.auctionNetUnit) or nil
            button.icon:SetTexture(item.icon)

            if item.vendorBetter then
                button.background:SetColorTexture(0.08, 0.30, 0.12, 0.72)
                button.label:SetTextColor(0.45, 1, 0.45)
                button.label:SetText(item.link .. " |cff66ff66PNJ +" .. FormatMoney(item.advantage) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
            elseif item.auctionNetUnit then
                button.background:SetColorTexture(0.10, 0.13, 0.22, 0.55)
                button.label:SetTextColor(0.75, 0.82, 1)
                button.label:SetText(item.link .. " |cff9bbcffHDV +" .. FormatMoney(item.auctionNetUnit - item.vendorUnit) .. "/u|r  |cffaaaaaa×" .. item.count .. "|r")
            else
                button.background:SetColorTexture(0.12, 0.14, 0.17, 0.55)
                button.label:SetTextColor(1, 1, 1)
                button.label:SetText(item.link .. " |cffaaaaaaPNJ " .. FormatMoney(item.vendorUnit) .. "/u ×" .. item.count .. "|r")
            end
            button:Show()
        else
            button.bag, button.slot, button.link = nil, nil, nil
            button:Hide()
        end
    end

    if #items == 0 then
        hint:SetText("Aucun objet vendable trouvé dans les sacs.")
    elseif #items > ROWS_PER_PAGE then
        hint:SetText("Vert = PNJ plus rentable. Affichage des " .. ROWS_PER_PAGE .. " piles prioritaires.")
    else
        hint:SetText("Vert = PNJ plus rentable. Double-clique une pile pour la vendre.")
    end
end

panel:Hide()

local events = CreateFrame("Frame")
events:RegisterEvent("MERCHANT_SHOW")
events:RegisterEvent("MERCHANT_CLOSED")
events:RegisterEvent("BAG_UPDATE_DELAYED")
events:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_SHOW" then
        panel:Show()
        RefreshVendorList()
    elseif event == "MERCHANT_CLOSED" then
        panel:Hide()
        lastClick.bag, lastClick.slot, lastClick.time = nil, nil, 0
    elseif event == "BAG_UPDATE_DELAYED" then
        RefreshVendorList()
    end
end)
