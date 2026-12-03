-- GoldTracker vendor assistant
-- Double-click a row to sell that entire bag stack to the currently open merchant.
-- This is a local vendor-price display; it does not claim to provide live AH prices.

local DOUBLE_CLICK_SECONDS = 0.35
local ROW_HEIGHT = 28
local ROWS_PER_PAGE = 12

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
    local info = C_Item and C_Item.GetItemInfo or GetItemInfo
    if not info then return 0 end
    local ok, _, _, _, _, _, _, _, _, _, price = pcall(info, link)
    return ok and tonumber(price) or 0
end

local function UseBagItem(bag, slot)
    if C_Container and C_Container.UseContainerItem then
        C_Container.UseContainerItem(bag, slot)
    elseif UseContainerItem then
        UseContainerItem(bag, slot)
    end
end

local panel = CreateFrame("Frame", "GoldTrackerVendorAssistant", MerchantFrame)
panel:SetSize(250, ROWS_PER_PAGE * ROW_HEIGHT + 72)
panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 8, -32)
panel:SetFrameStrata("DIALOG")

if panel.SetBackdrop then
    panel:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
end

local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -10)
title:SetText("GoldTracker — vente marchand")

local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hint:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
hint:SetWidth(230)
hint:SetJustifyH("LEFT")
hint:SetText("Double-clique un objet pour vendre toute la pile.")

local rows = {}
local lastClick = { bag = nil, slot = nil, time = 0 }

local function MakeRow(index)
    local button = CreateFrame("Button", nil, panel)
    button:SetSize(230, ROW_HEIGHT)
    button:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -48 - (index - 1) * ROW_HEIGHT)
    button:RegisterForClicks("LeftButtonUp")

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(22, 22)
    icon:SetPoint("LEFT", 1, 0)
    button.icon = icon

    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    label:SetWidth(195)
    label:SetJustifyH("LEFT")
    button.label = label

    button:SetScript("OnEnter", function(self)
        if self.link then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink(self.link)
            GameTooltip:AddLine("Double-clique pour vendre toute la pile", 1, 0.82, 0)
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
            hint:SetText("Pile envoyée au marchand. La liste se met à jour automatiquement.")
        else
            lastClick.bag, lastClick.slot, lastClick.time = self.bag, self.slot, now
            hint:SetText("Clique encore rapidement sur le même objet pour vendre toute la pile.")
        end
    end)
    return button
end

for i = 1, ROWS_PER_PAGE do rows[i] = MakeRow(i) end

local function RefreshVendorList()
    if not panel or not MerchantFrame or not MerchantFrame:IsShown() then return end
    local items = {}
    local bagCount = NUM_BAG_SLOTS or 4
    for bag = 0, bagCount do
        local slots = C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerNumSlots(bag) or GetContainerNumSlots(bag) or 0
        for slot = 1, slots do
            local icon, count, link, locked = GetBagItemInfo(bag, slot)
            if link and not locked then
                local price = GetItemSellPrice(link)
                if price > 0 then
                    items[#items + 1] = {
                        bag = bag,
                        slot = slot,
                        icon = icon,
                        count = count,
                        link = link,
                        price = price * count,
                    }
                end
            end
        end
    end
    table.sort(items, function(a, b) return a.price > b.price end)

    for i, button in ipairs(rows) do
        local item = items[i]
        if item then
            button.bag, button.slot, button.link, button.locked = item.bag, item.slot, item.link, false
            button.icon:SetTexture(item.icon)
            button.label:SetText(item.link .. " |cffaaaaaa×" .. item.count .. "|r")
            button:Show()
        else
            button.bag, button.slot, button.link = nil, nil, nil
            button:Hide()
        end
    end

    if #items == 0 then
        hint:SetText("Aucun objet vendable trouvé dans les sacs.")
    elseif #items > ROWS_PER_PAGE then
        hint:SetText("Double-clique pour vendre toute la pile. Affichage des " .. ROWS_PER_PAGE .. " piles de plus grande valeur.")
    else
        hint:SetText("Double-clique un objet pour vendre toute la pile.")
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
