-- Captures /gt command output and presents it in a readable, scrollable window.
-- The slash handler used by the addon menu is wrapped too, so both entry points
-- share exactly the same presentation.

local WINDOW_WIDTH = 560
local WINDOW_HEIGHT = 430
local MAX_LINES = 500
local CAPTURE_SECONDS = 2.0

local lines = {}
local captureUntil = 0
local captureToken = 0
local originalPrint = _G.print
local resultText
local resultScroll
local frame

local function StripColors(text)
    text = tostring(text or "")
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return text
end

local function UpdateText()
    if not resultText then return end
    resultText:SetText(table.concat(lines, "\n"))
    if resultText.GetStringHeight then
        local height = math.max(resultScroll:GetHeight(), resultText:GetStringHeight() + 12)
        resultText:SetHeight(height)
    end
    resultScroll:SetVerticalScroll(resultScroll:GetVerticalScrollRange() or 0)
end

local function AddLine(text)
    lines[#lines + 1] = StripColors(text)
    while #lines > MAX_LINES do table.remove(lines, 1) end
    UpdateText()
end

local function ShowResults(command)
    if not frame then return end
    lines = {
        "GoldTracker  |  Résultat de : /gt " .. (command ~= "" and command or "(commande)"),
        "────────────────────────────────────────────────────────",
    }
    frame:Show()
    UpdateText()
end

local function IsGoldTrackerPrint()
    if not debugstack then return true end
    local ok, stack = pcall(debugstack, 3, 12, 12)
    return ok and type(stack) == "string" and stack:find("GoldTracker.lua", 1, true) ~= nil
end

_G.print = function(...)
    if GetTime and GetTime() <= captureUntil and IsGoldTrackerPrint() then
        local parts = {}
        for i = 1, select("#", ...) do
            parts[#parts + 1] = tostring(select(i, ...))
        end
        AddLine(table.concat(parts, " "))
        return
    end
    return originalPrint(...)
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
        self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScroll() - delta * 36, self:GetVerticalScrollRange())))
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

local function WrapCommandHandler()
    local previous = SlashCmdList and SlashCmdList.GOLDTRACKER
    if type(previous) ~= "function" or previous.gtResultsWrapped then return end

    local wrapped = function(input)
        local command = tostring(input or ""):match("^%s*(.-)%s*$") or ""
        captureToken = captureToken + 1
        local token = captureToken
        captureUntil = GetTime() + CAPTURE_SECONDS
        ShowResults(command)

        local ok, err = pcall(previous, input)
        if not ok then
            AddLine("Erreur pendant l'exécution : " .. tostring(err))
        end

        if C_Timer and C_Timer.After then
            C_Timer.After(CAPTURE_SECONDS + 0.1, function()
                if token == captureToken then
                    captureUntil = 0
                    if #lines <= 2 then AddLine("Commande exécutée, sans sortie texte.") end
                end
            end)
        else
            captureUntil = 0
            if #lines <= 2 then AddLine("Commande exécutée, sans sortie texte.") end
        end
    end
    wrapped.gtResultsWrapped = true
    SlashCmdList.GOLDTRACKER = wrapped
end

WrapCommandHandler()
