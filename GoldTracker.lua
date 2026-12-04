-- GoldTracker v0.1
-- 1) Or gagne / heure + valeur (prix marchand) du loot, en direct
-- 2) Lit la base de prix d'Auctionator, garde un historique quotidien et classe :
--      /gt volatils  -> objets dont le prix varie le plus
--      /gt vendus    -> objets dont le stock baisse le plus (estimation des ventes)

GoldTrackerDB = GoldTrackerDB or {}
local DB

-- Compatibilité : sur les clients récents, GetItemInfo se trouve dans C_Item
-- Réglages de vente à l'hôtel des ventes (modifiables dans Options > Addons > GoldTracker > Vente à l'HDV)
local OPT_DEFAULTS = { duree = 24, commission = 5, depot2 = 5, depot8 = 32, depot24 = 60 }
local function Opt(k)
    local v = DB and DB.opts and DB.opts[k]
    if v == nil then v = OPT_DEFAULTS[k] end
    return v
end
local function SetOpt(k, v)
    if DB then DB.opts = DB.opts or {}; DB.opts[k] = v end
end

local GetItemInfo = GetItemInfo or (C_Item and C_Item.GetItemInfo) or function() return nil end

local startMoney, startTime = 0, 0
local lootValue = 0
local lastMoney = 0
local busy = false      -- vrai quand marchand / hôtel des ventes / courrier / échange est ouvert
local farm = nil        -- farm en cours : { name, t0, coin, loot }

------------------------------------------------------------
-- Utilitaires
------------------------------------------------------------
local function Fmt(copper)
    copper = math.floor(copper or 0)
    local sign = ""
    if copper < 0 then sign = "-"; copper = -copper end
    local g = math.floor(copper / 10000)
    local sv = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local out = ""
    if g > 0 then out = out .. "|cffffd700" .. g .. "g|r " end
    if g > 0 or sv > 0 then out = out .. "|cffc7c7cf" .. sv .. "s|r " end
    out = out .. "|cffeda55f" .. c .. "c|r"
    return sign .. out
end

local function Today() return math.floor(time() / 86400) end

local muted = false
local function Out(...)
    if muted then return end

    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring(select(i, ...))
    end

    local results = _G.GoldTrackerCommandResultsAPI
    if results and type(results.AddLine) == "function" then
        pcall(results.AddLine, table.concat(parts, "\t"))
    end
end

local function After(sec, fn)
    if C_Timer and C_Timer.After then C_Timer.After(sec, fn) else fn() end
end

-- Exécute un affichage deux fois : la 1re passe, muette, demande au jeu de charger les noms
-- d'objets ; la 2e, 1 seconde plus tard, les affiche.
local function Run(fn)
    muted = true
    pcall(fn)
    muted = false
    After(1.2, fn)
end

local function Say(msg) Out("|cffffd100[GoldTracker]|r " .. msg) end

local function Escape(s) return (s:gsub("[%(%)%.%%%+%-%*%?%[%]%^%$]", "%%%1")) end
local function ToPattern(fmt)
    local p = Escape(fmt):gsub("%%%%s", "(.+)"):gsub("%%%%d", "(%%d+)")
    return "^" .. p .. "$"
end

local lootPatterns = {}
for _, g in ipairs({ "LOOT_ITEM_SELF_MULTIPLE", "LOOT_ITEM_PUSHED_SELF_MULTIPLE", "LOOT_ITEM_SELF", "LOOT_ITEM_PUSHED_SELF" }) do
    if _G[g] then lootPatterns[#lootPatterns + 1] = ToPattern(_G[g]) end
end

------------------------------------------------------------
-- Fenetre d'affichage
------------------------------------------------------------
local f = CreateFrame("Frame", "GoldTrackerFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
f:SetSize(270, 84)
f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 20, -200)
f:SetMovable(true)
f:EnableMouse(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", f.StopMovingOrSizing)
if f.SetBackdrop then
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
end

local text = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
text:SetPoint("TOPLEFT", 8, -8)
text:SetJustifyH("LEFT")

local elapsed = 0
f:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed < 1 then return end
    elapsed = 0
    local hours = math.max((GetTime() - startTime) / 3600, 1 / 3600)
    local gained = GetMoney() - startMoney
    local extra = ""
    if farm then
        local fh = math.max((GetTime() - farm.t0) / 3600, 1 / 3600)
        extra = "\nFarm « " .. farm.name .. " » : " .. Fmt((farm.coin + farm.loot) / fh) .. " /h"
    end
    text:SetText(
        "Session : " .. Fmt(gained) .. "\n" ..
        "Or par heure : " .. Fmt(gained / hours) .. "\n" ..
        "Butin (prix PNJ) : " .. Fmt(lootValue) .. extra
    )
end)

------------------------------------------------------------
-- Lecture de la base d'Auctionator + historique quotidien
------------------------------------------------------------
local function ScanItems(items, day)
    local n = 0
    for key, e in pairs(items) do
        if type(e) == "table" and tonumber(e.m) then
            local s = DB.snap[key]
            if not s then s = {}; DB.snap[key] = s end
            s[day] = { p = tonumber(e.m), q = tonumber(e.a) or 0 }
            n = n + 1
        end
    end
    return n
end

local function Snapshot()
    local src = AUCTIONATOR_PRICE_DATABASE
    if type(src) ~= "table" then
        Say("Auctionator introuvable (ou pas encore de scan). Fais un scan à l'hôtel des ventes.")
        return 0
    end
    local day, realm, n = Today(), GetRealmName(), 0

    -- 1) royaume courant ; 2) sinon tous les sous-tableaux ; 3) sinon la table elle-meme
    for k, v in pairs(src) do
        if type(v) == "table" and tostring(k):find(realm, 1, true) then n = n + ScanItems(v, day) end
    end
    if n == 0 then
        for _, v in pairs(src) do
            if type(v) == "table" then n = n + ScanItems(v, day) end
        end
    end
    if n == 0 then n = ScanItems(src, day) end

    -- purge de l'historique > 21 jours
    for key, s in pairs(DB.snap) do
        for d in pairs(s) do if d < day - 21 then s[d] = nil end end
        if next(s) == nil then DB.snap[key] = nil end
    end
    return n
end

------------------------------------------------------------
-- Classements
------------------------------------------------------------
local function ItemLabel(key)
    local id = tonumber(tostring(key):match("^(%d+)"))
    if id then
        local name, link = GetItemInfo(id)
        if link then return link end
        if name then return name end
        if C_Item and C_Item.RequestLoadItemDataByID then
            pcall(C_Item.RequestLoadItemDataByID, id)
        elseif RequestLoadItemDataByID then
            pcall(RequestLoadItemDataByID, id)
        end
        return "Objet #" .. id
    end
    return tostring(key)
end

local function Rank(mode)
    local out = {}
    for key, s in pairs(DB.snap) do
        local days = {}
        for d in pairs(s) do days[#days + 1] = d end
        table.sort(days)
        if #days >= 2 then
            if mode == "vol" then
                local lo, hi = math.huge, 0
                for _, d in ipairs(days) do
                    local p = s[d].p
                    if p < lo then lo = p end
                    if p > hi then hi = p end
                end
                if lo >= 100 then
                    out[#out + 1] = { key = key, score = (hi - lo) / lo, lo = lo, hi = hi }
                end
            else
                local sold = 0
                for i = 2, #days do
                    local drop = s[days[i - 1]].q - s[days[i]].q
                    if drop > 0 and days[i] - days[i - 1] <= 2 then sold = sold + drop end
                end
                if sold > 0 then
                    out[#out + 1] = { key = key, score = sold, price = s[days[#days]].p }
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.score > b.score end)
    return out
end

local function ShowRank(mode)
    Snapshot()
    local list = Rank(mode)
    if #list == 0 then
        Say("Pas assez de données : il faut au moins 2 jours de scans différents.")
        return
    end
    Say(mode == "vol" and "Objets les plus volatils (écart min/max) :" or "Objets dont le stock baisse le plus (ventes estimées) :")
    for i = 1, math.min(10, #list) do
        local r = list[i]
        if mode == "vol" then
            Out(string.format("%d. %s  +%d%%  (%s -> %s)", i, ItemLabel(r.key), r.score * 100, Fmt(r.lo), Fmt(r.hi)))
        else
            Out(string.format("%d. %s  ~%d vendus  (prix %s)", i, ItemLabel(r.key), r.score, Fmt(r.price)))
        end
    end
end

------------------------------------------------------------
-- Infobulle : prix PNJ et prix HDV affiches separement
------------------------------------------------------------
local function AHPrice(id)
    local src = AUCTIONATOR_PRICE_DATABASE
    if type(src) == "table" then
        local realm = GetRealmName()
        local function try(items)
            if type(items) ~= "table" then return nil end
            local e = items[tostring(id)] or items[id]
            if type(e) == "table" and tonumber(e.m) then return tonumber(e.m) end
            return nil
        end
        for k, v in pairs(src) do
            if type(v) == "table" and tostring(k):find(realm, 1, true) then
                local price = try(v)
                if price then return price end
            end
        end
        local price = try(src)
        if price then return price end
        for _, v in pairs(src) do
            price = try(v)
            if price then return price end
        end
    end
    local s = DB and DB.snap and (DB.snap[tostring(id)] or DB.snap[id])
    if s then
        local last
        for d in pairs(s) do if not last or d > last then last = d end end
        if last then return s[last].p end
    end
    return nil
end

local function AddPrices(tooltip, link)
    if not link or tooltip.gtDone then return end
    local id = tonumber(tostring(link):match("item:(%d+)"))
    if not id then return end
    tooltip.gtDone = true

    local sell = select(11, GetItemInfo(link)) or 0
    local ah = AHPrice(id)

    local com, hrs = Opt("commission"), Opt("duree")
    local dep = Opt("depot" .. hrs) or 0
    local net = ah and (ah - math.floor(ah * com / 100)) or nil
    local deposit = sell > 0 and math.floor(sell * (dep / 100)) or 0

    tooltip:AddLine(" ")
    tooltip:AddDoubleLine("Prix PNJ (unité) :", sell > 0 and Fmt(sell) or "aucun", 1, 0.82, 0, 1, 1, 1)
    tooltip:AddDoubleLine("Prix HDV brut (unité) :", ah and Fmt(ah) or "inconnu", 0.4, 0.8, 1, 1, 1, 1)
    if net then
        tooltip:AddDoubleLine("HDV net (après " .. com .. " %) :", Fmt(net), 0.4, 0.8, 1, 1, 1, 1)
    end
    if ah and deposit > 0 then
        tooltip:AddDoubleLine("Dépôt " .. hrs .. " h :", Fmt(deposit) .. " (perdu si expiré ou annulé)", 0.6, 0.6, 0.6, 0.8, 0.8, 0.8)
    end
    if ah and deposit > 0 then
        local function Dep(h) return math.floor(sell * ((Opt("depot" .. h) or 0) / 100)) end
        tooltip:AddDoubleLine("Réajuster (annuler) coûte :", Fmt(deposit), 1, 0.5, 0.5, 1, 0.8, 0.8)
        tooltip:AddLine("Selon la durée : 2 h " .. Fmt(Dep(2)) .. " | 8 h " .. Fmt(Dep(8)) .. " | 24 h " .. Fmt(Dep(24)), 0.6, 0.6, 0.6, true)
        if net and net > sell then
            local n = math.floor((net - sell) / deposit)
            if n >= 1 then
                tooltip:AddLine("Marge nette sur le PNJ : +" .. Fmt(net - sell) .. " : " .. n .. " réajustement(s) possible(s) avant que le PNJ rapporte plus.", 0.8, 0.8, 0.4, true)
            else
                tooltip:AddLine("Un seul réajustement te ferait perdre face au PNJ.", 1, 0.5, 0.2, true)
            end
        end
    end
    if net and sell > 0 then
        if net > sell then
            tooltip:AddLine("Mieux vaut vendre à l'HDV (+" .. Fmt(net - sell) .. " net)", 0.2, 1, 0.2)
        elseif sell > net then
            tooltip:AddLine("Mieux vaut vendre au PNJ (+" .. Fmt(sell - net) .. ")", 1, 0.5, 0.2)
        end
    end
    local itemName = (GetItemInfo(link))
    if DB and DB.ventes and itemName then
        local cnt, sum = 0, 0
        for _, v in ipairs(DB.ventes) do
            if v.n == itemName then cnt = cnt + v.c; sum = sum + v.p end
        end
        if cnt > 0 then
            tooltip:AddDoubleLine("Tes ventes :", cnt .. " vendu(s), ~" .. Fmt(sum / cnt) .. " pièce", 0.8, 0.6, 1, 1, 1, 1)
        end
    end
    tooltip:Show()
end

for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tt then
        tt:HookScript("OnTooltipCleared", function(self) self.gtDone = nil end)
        if not (TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall) then
            tt:HookScript("OnTooltipSetItem", function(self)
                local _, link = self:GetItem()
                AddPrices(self, link)
            end)
        end
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
        if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
        local link
        if data and data.id then
            link = "item:" .. data.id
        elseif tt.GetItem then
            local _, l = tt:GetItem()
            link = l
        end
        AddPrices(tt, link)
    end)
end

------------------------------------------------------------
-- Farms, arbitrage PNJ, bonnes affaires
------------------------------------------------------------
local FarmStop

local function FarmStart(name)
    if farm then FarmStop() end
    farm = { name = name, t0 = GetTime(), coin = 0, loot = 0 }
    Say("Farm « " .. name .. " » démarré. Tape /gt fin pour l'arrêter et l'enregistrer.")
end

function FarmStop()
    if not farm then Say("Aucun farm en cours.") return end
    local secs = GetTime() - farm.t0
    local total = farm.coin + farm.loot
    if secs < 60 then
        Say("Farm trop court (moins d'une minute) : non enregistré.")
    else
        local run = { name = farm.name, dur = secs, total = total, day = Today() }
        local list = DB.farms
        list[#list + 1] = run
        while #list > 200 do table.remove(list, 1) end
        Say(string.format("Farm « %s » enregistré : %s en %d min, soit %s /h.",
            farm.name, Fmt(total), math.floor(secs / 60), Fmt(total / (secs / 3600))))
    end
    farm = nil
end

local function FarmsRank()
    local agg = {}
    for _, r in ipairs(DB.farms) do
        local a = agg[r.name]
        if not a then a = { name = r.name, total = 0, dur = 0, runs = 0, best = 0 }; agg[r.name] = a end
        a.total = a.total + r.total
        a.dur = a.dur + r.dur
        a.runs = a.runs + 1
        local g = r.total / (r.dur / 3600)
        if g > a.best then a.best = g end
    end
    local out = {}
    for _, a in pairs(agg) do a.gph = a.total / (a.dur / 3600); out[#out + 1] = a end
    if #out == 0 then Say("Aucun farm enregistré. Démarre-en un avec /gt farm <nom>.") return end
    table.sort(out, function(x, y) return x.gph > y.gph end)
    Say("Classement des farms (or par heure moyen) :")
    for i, a in ipairs(out) do
        Out(string.format("%d. %s  %s /h  (%d sessions, meilleure : %s /h)", i, a.name, Fmt(a.gph), a.runs, Fmt(a.best)))
    end
end

local function LastDay(s)
    local last
    for d in pairs(s) do if not last or d > last then last = d end end
    return last
end

local function Arbitrage()
    Snapshot()
    local out = {}
    for key, s in pairs(DB.snap) do
        local id = tonumber(tostring(key):match("^(%d+)"))
        local last = LastDay(s)
        if id and last then
            local e = s[last]
            local sell = select(11, GetItemInfo(id)) or 0
            if sell > 0 and e.p > 0 and sell > e.p then
                out[#out + 1] = { key = key, gain = sell - e.p, p = e.p, sell = sell, q = e.q }
            end
        end
    end
    if #out == 0 then Say("Aucune affaire PNJ trouvée (ou objets pas encore en cache : survole-les d'abord).") return end
    table.sort(out, function(a, b) return a.gain > b.gain end)
    Say("Achat à l'HDV puis revente au PNJ (gain par unité, hors disponibilité réelle) :")
    for i = 1, math.min(10, #out) do
        local r = out[i]
        Out(string.format("%d. %s  achat %s -> PNJ %s  (+%s)%s", i, ItemLabel(r.key), Fmt(r.p), Fmt(r.sell), Fmt(r.gain),
            r.q > 0 and ("  x" .. r.q .. " dispo") or ""))
    end
end

local function Median(t)
    table.sort(t)
    local n = #t
    if n % 2 == 1 then return t[(n + 1) / 2] end
    return (t[n / 2] + t[n / 2 + 1]) / 2
end

local function Deals()
    Snapshot()
    local cheap, dear = {}, {}
    for key, s in pairs(DB.snap) do
        local days = {}
        for d in pairs(s) do days[#days + 1] = d end
        table.sort(days)
        if #days >= 3 then
            local prices = {}
            for i = 1, #days - 1 do prices[#prices + 1] = s[days[i]].p end
            local med = Median(prices)
            local cur = s[days[#days]].p
            if med >= 100 then
                local ratio = cur / med
                if ratio <= 0.7 then cheap[#cheap + 1] = { key = key, ratio = ratio, cur = cur, med = med }
                elseif ratio >= 1.3 then dear[#dear + 1] = { key = key, ratio = ratio, cur = cur, med = med } end
            end
        end
    end
    if #cheap == 0 and #dear == 0 then Say("Pas d'écart notable (il faut au moins 3 jours de scans).") return end
    table.sort(cheap, function(a, b) return a.ratio < b.ratio end)
    table.sort(dear, function(a, b) return a.ratio > b.ratio end)
    if #cheap > 0 then
        Say("À acheter (prix nettement sous la médiane) :")
        for i = 1, math.min(5, #cheap) do
            local r = cheap[i]
            Out(string.format("%d. %s  %s  (médiane %s, %d%%)", i, ItemLabel(r.key), Fmt(r.cur), Fmt(r.med), (r.ratio - 1) * 100))
        end
    end
    if #dear > 0 then
        Say("À vendre (prix nettement au-dessus de la médiane) :")
        for i = 1, math.min(5, #dear) do
            local r = dear[i]
            Out(string.format("%d. %s  %s  (médiane %s, +%d%%)", i, ItemLabel(r.key), Fmt(r.cur), Fmt(r.med), (r.ratio - 1) * 100))
        end
    end
end

------------------------------------------------------------
-- Liste de surveillance et alertes de prix
------------------------------------------------------------
local function CheckWatch()
    if not (DB and DB.watch) then return end
    local hits = 0
    for id, w in pairs(DB.watch) do
        local cur = AHPrice(id)
        if cur then
            local med
            local sn = DB.snap[tostring(id)] or DB.snap[id]
            if sn then
                local days = {}
                for d in pairs(sn) do days[#days + 1] = d end
                table.sort(days)
                if #days >= 4 then
                    local prices = {}
                    for i = 1, #days - 1 do prices[#prices + 1] = sn[days[i]].p end
                    med = Median(prices)
                end
            end
            local reason
            if w.seuil then
                if cur <= w.seuil then reason = "sous ton seuil de " .. Fmt(w.seuil) end
            elseif med and med >= 100 and cur <= med * 0.7 then
                reason = "30 % sous la médiane (" .. Fmt(med) .. ")"
            end
            if reason then
                hits = hits + 1
                Out("|cff00ff00[GoldTracker] Alerte :|r " .. ItemLabel(id) .. " à " .. Fmt(cur) .. " — " .. reason)
            end
        end
    end
    return hits
end

local function ParseItemArg(rest)
    local id = tonumber(rest:match("item:(%d+)"))
    local tail
    if id then
        tail = rest:gsub("|c%x+|H.-|h.-|h|r", "")
    else
        id = tonumber(rest:match("^%s*(%d+)"))
        tail = rest:gsub("^%s*%d+", "")
    end
    tail = tail:gsub(",", ".")
    local pa = tonumber(tail:match("[%d%.]+"))
    return id, pa and math.floor(pa * 100 + 0.5) or nil
end

local function Follow(rest)
    local id, seuil = ParseItemArg(rest or "")
    if not id then Say("Utilisation : /gt suivre [lien de l'objet] [seuil en pièces d'argent]") return end
    DB.watch[id] = { seuil = seuil }
    Say("Objet suivi : " .. ItemLabel(id) .. (seuil and (" — alerte sous " .. Fmt(seuil)) or " — alerte à 30 % sous la médiane"))
end

local function Unfollow(rest)
    local id = ParseItemArg(rest or "")
    if not id or not DB.watch[id] then Say("Cet objet n'est pas dans ta liste.") return end
    DB.watch[id] = nil
    Say("Objet retiré de la liste : " .. ItemLabel(id))
end

local function WatchList()
    local n = 0
    for id, w in pairs(DB.watch) do
        n = n + 1
        local cur = AHPrice(id)
        Out(string.format("%d. %s  actuel : %s  seuil : %s", n, ItemLabel(id), cur and Fmt(cur) or "inconnu", w.seuil and Fmt(w.seuil) or "-30 % médiane"))
    end
    if n == 0 then Say("Liste vide. Ajoute un objet avec /gt suivre [lien de l'objet] [seuil en pa].") end
end

------------------------------------------------------------
-- Suivi des ventes réelles (lues dans le courrier de l'hôtel des ventes)
------------------------------------------------------------
local fnHeader  = GetInboxHeaderInfo  or (C_Mail and C_Mail.GetInboxHeaderInfo)
local fnInvoice = GetInboxInvoiceInfo or (C_Mail and C_Mail.GetInboxInvoiceInfo)
local lastSale = { key = nil, t = 0 }

local function MailSale(index)
    if not (fnHeader and fnInvoice) then return nil end
    local r = { pcall(fnHeader, index) }
    if not r[1] then return nil end
    local money
    if type(r[2]) == "table" then money = r[2].money else money = r[6] end
    local q = { pcall(fnInvoice, index) }
    if not q[1] then return nil end
    local kind, name, deposit, consign, count
    if type(q[2]) == "table" then
        local i = q[2]
        kind, name, deposit, consign, count = i.invoiceType, i.itemName, i.deposit, i.consignment, i.count
    else
        kind, name, deposit, consign, count = q[2], q[3], q[7], q[8], q[12]
    end
    money, deposit, consign = tonumber(money), tonumber(deposit), tonumber(consign)
    if kind ~= "seller" or not (money and deposit and consign and name) then return nil end
    return { n = name, c = tonumber(count) or 1, p = money - deposit + consign, f = consign, t = time() }
end

local function OnTakeMail(index)
    if not (DB and DB.ventes) then return end
    local ok, sale = pcall(MailSale, index)
    if not ok or not sale then return end
    local key = tostring(index) .. sale.n .. sale.p
    if lastSale.key == key and (time() - lastSale.t) < 3 then return end
    lastSale.key, lastSale.t = key, time()
    local list = DB.ventes
    list[#list + 1] = sale
    while #list > 500 do table.remove(list, 1) end
    Say(string.format("Vente enregistrée : %s pour %s (commission %s).", sale.n, Fmt(sale.p), Fmt(sale.f)))
end

for _, fname in ipairs({ "TakeInboxMoney", "AutoLootMailItem" }) do
    if C_Mail and C_Mail[fname] then pcall(hooksecurefunc, C_Mail, fname, OnTakeMail) end
    if _G[fname] then pcall(hooksecurefunc, fname, OnTakeMail) end
end

local function Ventes()
    local list = DB.ventes
    if #list == 0 then
        Say("Aucune vente enregistrée. Elles sont notées automatiquement quand tu récupères l'or d'une vente dans le courrier.")
        return
    end
    local now = time()
    local tot = {
        { "24 h", now - 86400, 0, 0, 0 },
        { "7 jours", now - 7 * 86400, 0, 0, 0 },
        { "Total", 0, 0, 0, 0 },
    }
    local agg = {}
    for _, v in ipairs(list) do
        local net = v.p - v.f
        for _, t in ipairs(tot) do
            if v.t >= t[2] then t[3] = t[3] + v.c; t[4] = t[4] + net; t[5] = t[5] + v.f end
        end
        local a = agg[v.n]
        if not a then a = { name = v.n, c = 0, net = 0 }; agg[v.n] = a end
        a.c = a.c + v.c
        a.net = a.net + net
    end
    Say("Tes ventes (net = prix de vente moins commission, dépôt rendu non compté) :")
    for _, t in ipairs(tot) do
        Out(string.format("%s : %d objet(s), net %s, commissions %s", t[1], t[3], Fmt(t[4]), Fmt(t[5])))
    end
    local out = {}
    for _, a in pairs(agg) do out[#out + 1] = a end
    table.sort(out, function(x, y) return x.net > y.net end)
    Out("Objets les plus rentables :")
    for i = 1, math.min(8, #out) do
        local a = out[i]
        Out(string.format("%d. %s  %d vendu(s), net %s (%s l'unité)", i, a.name, a.c, Fmt(a.net), Fmt(a.net / a.c)))
    end
end

------------------------------------------------------------
-- Commandes
------------------------------------------------------------
SLASH_GOLDTRACKER1 = "/gt"
SlashCmdList["GOLDTRACKER"] = function(input)
    local arg, rest = (input or ""):match("^(%S*)%s*(.-)%s*$")
    arg = (arg or ""):lower()
    if arg == "volatils" then Run(function() ShowRank("vol") end)
    elseif arg == "vendus" then Run(function() ShowRank("sold") end)
    elseif arg == "scanner" or arg == "scan" then Say(Snapshot() .. " objets enregistrés.")
    elseif arg == "raz" or arg == "reset" then
        startMoney, startTime, lootValue = GetMoney(), GetTime(), 0
        Say("Session remise à zéro.")
    elseif arg == "diagnostic" or arg == "debug" then
        local src = AUCTIONATOR_PRICE_DATABASE
        if type(src) ~= "table" then Say("Base de données d'Auctionator absente.") return end
        for k, v in pairs(src) do
            Say("clé : " .. tostring(k) .. " (" .. type(v) .. ")")
            if type(v) == "table" then
                local ik, iv = next(v)
                if type(iv) == "table" then
                    for fk, fv in pairs(iv) do Out("   " .. tostring(ik) .. "." .. tostring(fk) .. " = " .. type(fv)) end
                end
            end
        end
    elseif arg == "farm" then
        if rest == "" then Say("Donne un nom : /gt farm Mortemines") else FarmStart(rest) end
    elseif arg == "fin" or arg == "stop" then FarmStop()
    elseif arg == "farms" then FarmsRank()
    elseif arg == "arbitrage" then Run(Arbitrage)
    elseif arg == "affaires" then Run(Deals)
    elseif arg == "zones" then Recommend(tonumber(rest))
    elseif arg == "suivre" then Follow(rest)
    elseif arg == "oublier" then Unfollow(rest)
    elseif arg == "liste" then Run(WatchList)
    elseif arg == "ventes" then Ventes()
    elseif arg == "options" or arg == "aide" then OpenOptions()
    elseif arg == "cacher" then f:Hide()
    elseif arg == "afficher" then f:Show()
    else
        Say("Commandes : /gt zones | volatils | vendus | affaires | arbitrage | suivre | oublier | liste | ventes | farm <nom> | fin | farms | scanner | raz | cacher | afficher | options | diagnostic")
    end
end
