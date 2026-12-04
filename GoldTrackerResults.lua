-- GoldTrackerResults.lua
-- Replacement command presentation for GoldTracker.
-- It avoids interception of the global print function and captures command
-- output through the GoldTracker Out/Say functions that are shared by both
-- slash commands and addon menu buttons.

local WINDOW_WIDTH = 560
local WINDOW_HEIGHT = 430
local MAX_LINES = 500

local lines = {}
local resultText
local resultScroll
local frame

local function StripColors(text)
    text = tostring(text or "")
    text = text:gsub("|c%x%x%x%x%x%x%x%x", "")
        :gsub("|r", "")
        :gsub("|H.-|h(.-)|h", "%1")
    return text
end

local function UpdateText()
    if not resultText or not resultScroll then return end
    resultText:SetText(table.concat(lines, "\n"))
    local height = math.max(resultScroll:GetHeight() or 1, (resultText:GetStringHeight() or 12) + 12)
    resultText:SetHeight(height)
    resultScroll:SetVerticalScroll(resultScroll:GetVerticalScrollRange() or 0)
end

local function ResetAndShow(command)
    lines = {
        "GoldTracker  |  Résultat de : /gt " .. (command ~= "" and command or "(commande)"),
        "────────────────────────────────────────────────────────",
    }
    if frame then frame:Show() end
    UpdateText()
end

local function AddLine(text)
    lines[#lines + 1] = StripColors(text)
    while #lines > MAX_LINES do table.remove(lines, 1) end
    UpdateText()
end

local function BuildWindow()
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    frame = CreateFrame("Frame", "GoldTrackerCommandResults", UIParent, template)
    frame:SetSize(WINDOW_WIDTH, WINDOW_HEIGHT)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    frame:SetFrameStrata("DIALOG")
    frame:SetFrameLevel(100)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetClampedToScreen(true)
    frame:Hide()

    if frame.SetBackdrop then
        frame:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
            tile = true, tileSize = 32, edgeSize = 24,
            insets = { left = 8, right = 8, top = 8, bottom = 8 },
        })
        frame:SetBackdropColor(0.04, 0.06, 0.10, 0.97)
    end

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 18, -15)
    title:SetText("GoldTracker — résultats")
    title:SetTextColor(1, 0.82, 0.2)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -5, -5)
    close:SetScript("OnClick", function() frame:Hide() end)

    resultScroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    resultScroll:SetPoint("TOPLEFT", 18, -48)
    resultScroll:SetPoint("BOTTOMRIGHT", -34, 43)
    resultScroll:EnableMouseWheel(true)
    resultScroll:SetScript("OnMouseWheel", function(self, delta)
        local range = self:GetVerticalScrollRange() or 0
        self:SetVerticalScroll(math.max(0, math.min((self:GetVerticalScroll() or 0) - delta * 36, range)))
    end)

    local child = CreateFrame("Frame", nil, resultScroll)
    child:SetWidth(WINDOW_WIDTH - 72)
    child:SetHeight(1)
    resultScroll:SetScrollChild(child)

    resultText = child:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    resultText:SetPoint("TOPLEFT", 0, 0)
    resultText:SetWidth(WINDOW_WIDTH - 78)
    resultText:SetJustifyH("LEFT")
    resultText:SetJustifyV("TOP")
    resultText:SetWordWrap(true)

    local note = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    note:SetPoint("BOTTOMLEFT", 18, 16)
    note:SetText("Les prix HDV affichés sont des estimations, pas une garantie de vente.")
end

BuildWindow()

_G.GoldTrackerCommandResultsAPI = {
    AddLine = AddLine,
    ResetAndShow = ResetAndShow,
}

-- Wrap the slash handler after GoldTracker.lua has created it.
-- Lua functions cannot be indexed for marker fields; track the wrapped handler separately.
local previous = SlashCmdList and SlashCmdList.GOLDTRACKER
if type(previous) == "function" and previous ~= _G.GoldTrackerResultsWrappedHandler then
    local wrapped = function(input)
        local command = tostring(input or ""):match("^%s*(.-)%s*$") or ""
        ResetAndShow(command)
        local ok, err = pcall(previous, input)
        if not ok then
            AddLine("Erreur pendant l'exécution : " .. tostring(err))
        elseif #lines <= 2 then
            if C_Timer and C_Timer.After then
                C_Timer.After(0.4, function()
                    if #lines <= 2 then AddLine("Commande exécutée, sans sortie texte.") end
                end)
            else
                AddLine("Commande exécutée, sans sortie texte.")
            end
        end
    end
    _G.GoldTrackerResultsWrappedHandler = wrapped
    SlashCmdList.GOLDTRACKER = wrapped
end
