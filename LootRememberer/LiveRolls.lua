-- Loot Rememberer - ventana de roll en vivo
--
-- Replica el diseno de la captura: marcos apilados con borde del color de
-- calidad, icono y nombre del objeto, estado de cada jugador, botones
-- Need / Greed / Pass (y Desencantar / Transmog cuando estan disponibles),
-- cuenta atras y barra de tiempo.
--
-- El addon sigue guardando la decision con clic derecho y el auto-roll de
-- Core.lua sigue funcionando: esta ventana solo sustituye visualmente al
-- GroupLootFrame nativo.

local addonName = ...
local LootRememberer = LibStub("AceAddon-3.0"):GetAddon("LootRememberer")

local CreateFrame = CreateFrame
local UIParent = UIParent
local GameTooltip = GameTooltip
local C_Timer = C_Timer
local GetTime = GetTime
local time = time
local tinsert = table.insert
local tremove = table.remove
local wipe = table.wipe
local tsort = table.sort
local strmatch = string.match
local format = string.format
local ceil = math.ceil
local min = math.min
local max = math.max
local floor = math.floor
local issecretvalue = issecretvalue

local ROLL_PASS = 0
local ROLL_NEED = 1
local ROLL_GREED = 2
local ROLL_DISENCHANT = 3
local ROLL_TRANSMOG = 4

local ROLL_NAMES = {
    [ROLL_PASS] = "Pass",
    [ROLL_NEED] = "Need",
    [ROLL_GREED] = "Greed",
    [ROLL_DISENCHANT] = "Disenchant",
    [ROLL_TRANSMOG] = "Transmog",
}

local ROLL_COLORS = {
    [ROLL_PASS] = { 0.65, 0.65, 0.68 },
    [ROLL_NEED] = { 1.00, 0.32, 0.32 },
    [ROLL_GREED] = { 0.35, 0.68, 1.00 },
    [ROLL_DISENCHANT] = { 0.78, 0.46, 0.95 },
    [ROLL_TRANSMOG] = { 0.35, 0.92, 0.82 },
}

local BUTTON_LABELS = {
    [ROLL_NEED] = "Need",
    [ROLL_GREED] = "Greed",
    [ROLL_PASS] = "Pass",
    [ROLL_DISENCHANT] = "Disenchant",
    [ROLL_TRANSMOG] = "Transmog",
}

local BUTTON_ORDER = { ROLL_NEED, ROLL_GREED, ROLL_PASS, ROLL_DISENCHANT, ROLL_TRANSMOG }

local FRAME_WIDTH = 340
local PAD = 8
local ICON_SIZE = 34
local BAR_HEIGHT = 6
local STATUS_LINE_HEIGHT = 14
local MAX_STATUS_LINES = 7
local BUTTON_HEIGHT = 22
local FRAME_GAP = 8

local FONT = "Fonts\\ARIALN.TTF"
local FONT_SMALL = "Fonts\\FRIZQT__.TTF"

local function Plain(value)
    if issecretvalue and issecretvalue(value) then
        return nil
    end
    return value
end

local function NormalizePlayerName(name)
    name = Plain(name)
    if not name then
        return nil
    end
    if Ambiguate then
        local short = Plain(Ambiguate(name, "short"))
        if short then
            return short
        end
    end
    return name
end

local function ItemIDFromLink(link)
    if type(link) ~= "string" then
        return nil
    end
    return tonumber(strmatch(link, "item:(%d+)"))
end

local function EscapePattern(pattern)
    return (pattern:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

local MATCH_NEED = EscapePattern(LOOT_ROLL_NEED or "%s has selected Need for: %s")
local MATCH_NEED_SELF = EscapePattern("You have selected Need for: %s")
local MATCH_GREED = EscapePattern(LOOT_ROLL_GREED or "%s has selected Greed for: %s")
local MATCH_GREED_SELF = EscapePattern("You have selected Greed for: %s")
local MATCH_PASS = EscapePattern(LOOT_ROLL_PASS or "%s passed on: %s")
local MATCH_PASS_SELF = EscapePattern("You passed on: %s")
local MATCH_DISENCHANT = EscapePattern(LOOT_ROLL_DISENCHANT or "%s has selected Disenchant for: %s")
local MATCH_DISENCHANT_SELF = EscapePattern("You have selected Disenchant for: %s")
local MATCH_TRANSMOG = EscapePattern(LOOT_ROLL_TRANSMOG or "%s has selected Transmog for: %s")
local MATCH_TRANSMOG_SELF = EscapePattern("You have selected Transmog for: %s")
local MATCH_ROLL = EscapePattern(RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)")
local MATCH_WON = EscapePattern(LOOT_ROLL_WON or "%s won: %s")
local MATCH_WON_SELF = EscapePattern(LOOT_ROLL_YOU_WON or "You won: %s")

local PENDING_MAX_AGE = 60

local LiveRolls = {}
LootRememberer.LiveRolls = LiveRolls

LiveRolls.rolls = {}
LiveRolls.order = {}
LiveRolls.pool = {}
LiveRolls.pendingRolls = {}
LiveRolls.looter = nil
LiveRolls.looterTime = 0

-- ---------------------------------------------------------------------------
-- Utilidades de tiempo y API
-- ---------------------------------------------------------------------------

local function ToSeconds(value)
    if type(value) ~= "number" then
        return nil
    end
    if value > 300 then
        return value / 1000
    end
    return value
end

local function GetRollItemInfo(rollID)
    if not GetLootRollItemInfo then
        return nil
    end
    local ok, texture, name, count, quality, bindOnPickUp, canNeed, canGreed,
        canDisenchant, reasonNeed, reasonGreed, reasonDisenchant, deSkillRequired,
        canTransmog = pcall(GetLootRollItemInfo, rollID)
    if not ok then
        return nil
    end
    return Plain(texture), Plain(name), Plain(count), Plain(quality),
        Plain(bindOnPickUp), Plain(canNeed), Plain(canGreed), Plain(canDisenchant),
        Plain(reasonNeed), Plain(reasonGreed), Plain(reasonDisenchant),
        Plain(deSkillRequired), Plain(canTransmog)
end

local function GetRollItemLink(rollID)
    if not GetLootRollItemLink then
        return nil
    end
    local ok, link = pcall(GetLootRollItemLink, rollID)
    if not ok then
        return nil
    end
    return Plain(link)
end

local function GetRollTimeLeft(rollID)
    if not GetLootRollTimeLeft then
        return nil
    end
    local ok, value = pcall(GetLootRollTimeLeft, rollID)
    if not ok then
        return nil
    end
    return Plain(value)
end

-- ---------------------------------------------------------------------------
-- Cola de valores de /roll
-- ---------------------------------------------------------------------------

local function PushPendingRoll(player, value)
    value = tonumber(value)
    if not player or not value then
        return
    end
    LiveRolls.pendingRolls[player] = LiveRolls.pendingRolls[player] or {}
    tinsert(LiveRolls.pendingRolls[player], { value = value, timestamp = time() })
end

local function PopPendingRoll(player)
    local queue = LiveRolls.pendingRolls[player]
    if not queue then
        return nil
    end

    local now = time()
    while #queue > 0 do
        local entry = tremove(queue, 1)
        if type(entry) == "table" then
            if now - (entry.timestamp or now) <= PENDING_MAX_AGE then
                return entry.value
            end
        else
            return entry
        end
    end

    LiveRolls.pendingRolls[player] = nil
    return nil
end

-- ---------------------------------------------------------------------------
-- Creacion de marcos
-- ---------------------------------------------------------------------------

local function CreateActionButton(frame)
    local btn = CreateFrame("Button", nil, frame)
    btn:SetHeight(BUTTON_HEIGHT)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()
    btn.bg:SetColorTexture(0.14, 0.14, 0.17, 1)

    btn.highlight = btn:CreateTexture(nil, "HIGHLIGHT")
    btn.highlight:SetAllPoints()
    btn.highlight:SetColorTexture(1, 1, 1, 0.14)

    btn.label = btn:CreateFontString(nil, "OVERLAY")
    btn.label:SetFont(FONT, 12, "OUTLINE")
    btn.label:SetPoint("CENTER", 0, 0)

    btn:SetScript("OnEnter", function(self)
        if not self.tooltipText then
            return
        end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.tooltipText, 1, 1, 1)
        GameTooltip:AddLine("Clic derecho: guardar esta decision", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    return btn
end

local function CreateRollFrame()
    local frame = CreateFrame("Frame", nil, LiveRolls.container)
    frame:SetSize(FRAME_WIDTH, 140)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)

    -- Borde exterior con el color de calidad del objeto.
    frame.border = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
    frame.border:SetPoint("TOPLEFT", -2, 2)
    frame.border:SetPoint("BOTTOMRIGHT", 2, -2)
    frame.border:SetColorTexture(0.3, 0.3, 0.3, 1)

    -- Fondo oscuro.
    frame.bg = frame:CreateTexture(nil, "BACKGROUND", nil, -7)
    frame.bg:SetAllPoints()
    frame.bg:SetColorTexture(0.045, 0.045, 0.06, 0.94)

    -- Icono del objeto.
    frame.iconBorder = frame:CreateTexture(nil, "ARTWORK", nil, -1)
    frame.iconBorder:SetSize(ICON_SIZE + 2, ICON_SIZE + 2)
    frame.iconBorder:SetPoint("TOPLEFT", PAD - 1, -(PAD - 1))
    frame.iconBorder:SetColorTexture(0.3, 0.3, 0.3, 1)

    frame.icon = frame:CreateTexture(nil, "ARTWORK")
    frame.icon:SetSize(ICON_SIZE, ICON_SIZE)
    frame.icon:SetPoint("TOPLEFT", PAD, -PAD)
    frame.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    -- Nombre del objeto.
    frame.name = frame:CreateFontString(nil, "OVERLAY")
    frame.name:SetFont(FONT, 14, "OUTLINE")
    frame.name:SetJustifyH("LEFT")
    frame.name:SetWordWrap(false)
    frame.name:SetPoint("TOPLEFT", PAD + ICON_SIZE + 8, -PAD)
    frame.name:SetPoint("TOPRIGHT", -(PAD + 46), -PAD)

    -- Linea "Looted by ...".
    frame.lootedBy = frame:CreateFontString(nil, "OVERLAY")
    frame.lootedBy:SetFont(FONT_SMALL, 10)
    frame.lootedBy:SetJustifyH("LEFT")
    frame.lootedBy:SetPoint("TOPLEFT", frame.name, "BOTTOMLEFT", 0, -3)
    frame.lootedBy:SetTextColor(0.65, 0.65, 0.68)

    -- Etiqueta BoP.
    frame.bop = frame:CreateFontString(nil, "OVERLAY")
    frame.bop:SetFont(FONT_SMALL, 10)
    frame.bop:SetPoint("LEFT", frame.lootedBy, "RIGHT", 6, 0)
    frame.bop:SetTextColor(1, 0.6, 0.2)
    frame.bop:SetText("")

    -- Cuenta atras.
    frame.timer = frame:CreateFontString(nil, "OVERLAY")
    frame.timer:SetFont(FONT, 22, "OUTLINE")
    frame.timer:SetPoint("TOPRIGHT", -PAD, -PAD)
    frame.timer:SetWidth(44)
    frame.timer:SetJustifyH("RIGHT")
    frame.timer:SetTextColor(1, 0.82, 0)

    -- Barra de tiempo.
    frame.barBg = frame:CreateTexture(nil, "ARTWORK")
    frame.barBg:SetPoint("TOPLEFT", PAD, -(PAD + ICON_SIZE + 8))
    frame.barBg:SetPoint("TOPRIGHT", -PAD, -(PAD + ICON_SIZE + 8))
    frame.barBg:SetHeight(BAR_HEIGHT)
    frame.barBg:SetColorTexture(0.13, 0.13, 0.16, 1)

    frame.bar = frame:CreateTexture(nil, "ARTWORK", nil, 1)
    frame.bar:SetPoint("TOPLEFT", frame.barBg, 0, 0)
    frame.bar:SetPoint("BOTTOMLEFT", frame.barBg, 0, 0)
    frame.bar:SetWidth(1)
    frame.bar:SetColorTexture(0.29, 0.87, 0.4, 1)

    -- Lineas de estado de los jugadores.
    frame.statusLines = {}

    -- Pie: origen del botin.
    frame.source = frame:CreateFontString(nil, "OVERLAY")
    frame.source:SetFont(FONT_SMALL, 10)
    frame.source:SetJustifyH("LEFT")
    frame.source:SetWordWrap(false)
    frame.source:SetTextColor(0.55, 0.55, 0.58)

    -- Botones.
    frame.buttons = {}
    for _, mode in ipairs(BUTTON_ORDER) do
        local btn = CreateActionButton(frame)
        btn.rollMode = mode
        btn.rollFrame = frame
        btn.label:SetText(BUTTON_LABELS[mode])
        local color = ROLL_COLORS[mode]
        btn.label:SetTextColor(color[1], color[2], color[3])
        btn.tooltipText = BUTTON_LABELS[mode]
        btn:SetScript("OnClick", function(self, mouseButton)
            LiveRolls:OnButtonClick(self, mouseButton)
        end)
        frame.buttons[mode] = btn
    end

    frame.updateElapsed = 0
    frame:SetScript("OnUpdate", function(self, elapsed)
        local ok, err = pcall(LiveRolls.OnUpdateRoll, LiveRolls, self, elapsed)
        if not ok then
            self:SetScript("OnUpdate", nil)
            self:Hide()
            LiveRolls:EmergencyDisable(err)
        end
    end)

    return frame
end

local function EnsureStatusLine(frame, index)
    local line = frame.statusLines[index]
    if not line then
        line = frame:CreateFontString(nil, "OVERLAY")
        line:SetFont(FONT_SMALL, 11)
        line:SetJustifyH("LEFT")
        line:SetWordWrap(false)
        line:SetPoint("TOPLEFT", PAD, -(PAD + ICON_SIZE + 8 + BAR_HEIGHT + 8 + (index - 1) * STATUS_LINE_HEIGHT))
        line:SetPoint("TOPRIGHT", -PAD, -(PAD + ICON_SIZE + 8 + BAR_HEIGHT + 8 + (index - 1) * STATUS_LINE_HEIGHT))
        frame.statusLines[index] = line
    end
    return line
end

-- ---------------------------------------------------------------------------
-- Estado de los jugadores
-- ---------------------------------------------------------------------------

function LiveRolls:RefreshStatuses(frame)
    for _, line in ipairs(frame.statusLines) do
        line:Hide()
    end

    local count = #frame.statusList
    local shown = min(count, MAX_STATUS_LINES)

    for i = 1, shown do
        local status = frame.statusList[i]
        local line = EnsureStatusLine(frame, i)
        local color = ROLL_COLORS[status.type] or ROLL_COLORS[ROLL_PASS]
        local text

        if i == MAX_STATUS_LINES and count > MAX_STATUS_LINES then
            color = { 0.65, 0.65, 0.68 }
            text = format("+%d mas...", count - MAX_STATUS_LINES + 1)
        elseif status.type == ROLL_PASS then
            text = status.player .. "  Pass"
        else
            local value = status.value or 0
            local valueText = value > 0 and (" " .. tostring(value)) or ""
            text = status.player .. "  " .. (ROLL_NAMES[status.type] or "?") .. valueText
        end

        if status.winner then
            color = { 1, 0.82, 0 }
            text = text .. "  (won)"
        end

        line:SetText(text)
        line:SetTextColor(color[1], color[2], color[3])
        line:Show()
    end
end

function LiveRolls:SetStatus(frame, player, rollType, value, isSelf)
    player = NormalizePlayerName(player)
    if not player or not rollType then
        return
    end

    local status = frame.statusByPlayer[player]
    if not status then
        status = {
            player = player,
            type = rollType,
            value = value or 0,
            isSelf = isSelf,
        }
        frame.statusByPlayer[player] = status
        tinsert(frame.statusList, status)
    else
        status.type = rollType
        if value ~= nil then
            status.value = value
        end
        if isSelf then
            status.isSelf = true
        end
    end

    if (not status.value or status.value == 0) and rollType ~= ROLL_PASS then
        status.value = PopPendingRoll(player) or status.value or 0
    end

    self:RefreshStatuses(frame)
    self:UpdateFrameSize(frame)
    self:Relayout()
end

function LiveRolls:SetWinner(player, itemLink)
    player = NormalizePlayerName(player)
    if not player then
        return
    end
    local frame = self:FindFrameForItem(itemLink)
    if not frame then
        return
    end
    frame.winner = player
    local status = frame.statusByPlayer[player]
    if status then
        status.winner = true
        self:RefreshStatuses(frame)
    end
end

-- ---------------------------------------------------------------------------
-- Tamano y colocacion
-- ---------------------------------------------------------------------------

function LiveRolls:VisibleStatusCount(frame)
    local count = #frame.statusList
    return max(1, min(count, MAX_STATUS_LINES))
end

function LiveRolls:UpdateFrameSize(frame)
    local statusCount = self:VisibleStatusCount(frame)
    local statusArea = statusCount * STATUS_LINE_HEIGHT
    local height = PAD + ICON_SIZE + 8 + BAR_HEIGHT + 8 + statusArea + 4 + 12 + 6 + BUTTON_HEIGHT + PAD
    frame:SetHeight(height)

    frame.source:ClearAllPoints()
    frame.source:SetPoint("BOTTOMLEFT", PAD, PAD + BUTTON_HEIGHT + 6)
    frame.source:SetPoint("BOTTOMRIGHT", -PAD, PAD + BUTTON_HEIGHT + 6)
end

function LiveRolls:Relayout()
    local y = 0
    for _, frame in ipairs(self.order) do
        if frame:IsShown() then
            frame:ClearAllPoints()
            frame:SetPoint("TOPLEFT", self.container, "TOPLEFT", 0, -y)
            y = y + frame:GetHeight() + FRAME_GAP
        end
    end
    self.container:SetSize(FRAME_WIDTH, max(1, y - FRAME_GAP))
end

-- ---------------------------------------------------------------------------
-- Botones
-- ---------------------------------------------------------------------------

local function ButtonAvailable(frame, mode)
    if mode == ROLL_PASS then
        return true
    end
    if frame.nameText == nil then
        -- Datos aun cargando: permitir el roll para no bloquear al jugador.
        return true
    end
    if mode == ROLL_NEED then
        return frame.canNeed ~= nil and frame.canNeed ~= 0 and frame.canNeed ~= false
    elseif mode == ROLL_GREED then
        return frame.canGreed ~= nil and frame.canGreed ~= 0 and frame.canGreed ~= false
    elseif mode == ROLL_DISENCHANT then
        return frame.canDisenchant ~= nil and frame.canDisenchant ~= 0 and frame.canDisenchant ~= false
    elseif mode == ROLL_TRANSMOG then
        return frame.canTransmog ~= nil and frame.canTransmog ~= 0 and frame.canTransmog ~= false
    end
    return false
end

function LiveRolls:UpdateButtons(frame)
    local visible = {}
    for _, mode in ipairs(BUTTON_ORDER) do
        local btn = frame.buttons[mode]
        if mode == ROLL_NEED or mode == ROLL_GREED or mode == ROLL_PASS then
            tinsert(visible, mode)
        elseif frame.nameText and ButtonAvailable(frame, mode) then
            tinsert(visible, mode)
        end
    end

    for _, mode in ipairs(BUTTON_ORDER) do
        local btn = frame.buttons[mode]
        local isVisible = false
        for _, visibleMode in ipairs(visible) do
            if visibleMode == mode then
                isVisible = true
                break
            end
        end

        if isVisible then
            local enabled = (not frame.voted) and ButtonAvailable(frame, mode) and not frame.finished
            btn.enabled = enabled
            btn:Show()
            btn:SetAlpha(enabled and 1 or 0.35)
        else
            btn.enabled = false
            btn:Hide()
        end
    end

    local count = #visible
    if count == 0 then
        return
    end
    local gap = 4
    local totalGap = gap * (count - 1)
    local width = floor((FRAME_WIDTH - PAD * 2 - totalGap) / count)
    local x = PAD
    for _, mode in ipairs(visible) do
        local btn = frame.buttons[mode]
        btn:ClearAllPoints()
        btn:SetPoint("BOTTOMLEFT", x, PAD)
        btn:SetWidth(width)
        x = x + width + gap
    end
end

function LiveRolls:OnButtonClick(btn, mouseButton)
    local frame = btn.rollFrame
    if not frame or not btn.enabled or frame.finished or frame.voted then
        return
    end

    local rollID = frame.rollID
    if not rollID then
        return
    end

    if mouseButton == "RightButton" then
        LootRememberer:RecordLootRoll(rollID, btn.rollMode)
    end

    if RollOnLoot then
        RollOnLoot(rollID, btn.rollMode)
    end

    frame.voted = true
    self:SetStatus(frame, UnitName("player"), btn.rollMode, nil, true)
    self:UpdateButtons(frame)
end

-- ---------------------------------------------------------------------------
-- Datos del objeto
-- ---------------------------------------------------------------------------

function LiveRolls:RefreshRollData(frame)
    local rollID = frame.rollID
    if not rollID then
        return
    end

    local texture, name, count, quality, bindOnPickUp, canNeed, canGreed,
        canDisenchant, _, _, _, _, canTransmog = GetRollItemInfo(rollID)

    if texture then
        frame.icon:SetTexture(texture)
    end
    if name then
        frame.nameText = name
        if count and count > 1 then
            frame.name:SetText(format("%s  x%d", name, count))
        else
            frame.name:SetText(name)
        end
    end

    quality = quality or 1
    frame.quality = quality
    local r, g, b = LootRememberer:GetItemQualityColor(quality)
    frame.border:SetColorTexture(r, g, b, 1)
    frame.iconBorder:SetColorTexture(r, g, b, 1)
    frame.name:SetTextColor(r, g, b)

    frame.count = count or 1
    frame.canNeed = canNeed
    frame.canGreed = canGreed
    frame.canDisenchant = canDisenchant
    frame.canTransmog = canTransmog

    frame.bop:SetText(bindOnPickUp and "BoP" or "")
    frame.lootedBy:SetText(frame.looter and ("Looted by " .. frame.looter) or "Group loot")

    local itemLink = GetRollItemLink(rollID)
    if itemLink then
        frame.itemLink = itemLink
        frame.itemID = ItemIDFromLink(itemLink)
    end

    self:UpdateButtons(frame)
    return name ~= nil
end

-- ---------------------------------------------------------------------------
-- Eventos
-- ---------------------------------------------------------------------------

local function ResetFrame(frame)
    frame.rollID = nil
    frame.itemID = nil
    frame.itemLink = nil
    frame.nameText = nil
    frame.quality = 1
    frame.count = 1
    frame.canNeed = nil
    frame.canGreed = nil
    frame.canDisenchant = nil
    frame.canTransmog = nil
    frame.looter = nil
    frame.winner = nil
    frame.voted = false
    frame.finished = false
    frame.totalSecs = 60
    frame.timeUnit = "s"
    frame.secs = 0
    frame.updateElapsed = 0
    frame.statusList = {}
    frame.statusByPlayer = {}
    frame.sourceText = nil
end

function LiveRolls:OnStartLootRoll(rollID, rollTime)
    if LootRememberer:GetSettings().liveRollsEnabled == false then
        return
    end
    rollID = Plain(rollID)
    if not rollID then
        return
    end

    local frame = self.rolls[rollID]
    if not frame then
        frame = tremove(self.pool)
        if not frame then
            frame = CreateRollFrame()
        end
        ResetFrame(frame)
        self.rolls[rollID] = frame
        tinsert(self.order, frame)

        -- Como el marco nativo, no mostrar mas de cuatro rolls a la vez.
        while #self.order > 4 do
            local oldest = self.order[1]
            if oldest == frame then
                break
            end
            self:RemoveRoll(oldest)
        end
    end

    frame.rollID = rollID
    frame.startTime = GetTime()

    local rawTime = GetRollTimeLeft(rollID)
    local total = ToSeconds(Plain(rollTime))
    if not total or total <= 0 then
        total = ToSeconds(rawTime)
    end
    frame.totalSecs = total or 60
    frame.timeUnit = (type(rawTime) == "number" and rawTime > 300) and "ms" or "s"

    frame.timer:SetText(tostring(ceil(frame.totalSecs)))
    frame.timer:SetTextColor(0.29, 0.87, 0.40)
    frame.bar:SetColorTexture(0.29, 0.87, 0.40, 1)
    frame.bar:SetWidth(FRAME_WIDTH - PAD * 2)

    if GetTime() - (self.looterTime or 0) < 30 then
        frame.looter = self.looter
    end

    local target = UnitName("target")
    if target and UnitExists("target") and UnitIsDead("target") then
        frame.sourceText = format("In %s's corpse  -  the winner loots it", target)
    else
        frame.sourceText = "The winner takes the item"
    end
    frame.source:SetText(frame.sourceText)

    self:RefreshRollData(frame)
    self:RefreshStatuses(frame)
    self:UpdateFrameSize(frame)
    self:UpdateButtons(frame)

    self.container:Show()
    frame:Show()
    self:Relayout()

    -- El marco nativo puede haberse mostrado antes de que crearamos el nuestro.
    for index = 1, 4 do
        local nativeFrame = _G["GroupLootFrame" .. index]
        if nativeFrame and nativeFrame.rollID == rollID then
            nativeFrame:Hide()
        end
    end

    -- Los datos del objeto pueden tardar en llegar; reintentar unas cuantas veces.
    local attempts = 0
    local function RefreshWhenReady()
        if self.rolls[rollID] ~= frame then
            return
        end
        attempts = attempts + 1
        local ready = self:RefreshRollData(frame)
        if not ready and attempts <= 20 then
            C_Timer.After(0.1, RefreshWhenReady)
        end
    end
    if not frame.nameText then
        C_Timer.After(0, RefreshWhenReady)
    end
end

function LiveRolls:CANCEL_LOOT_ROLL(rollID)
    rollID = Plain(rollID)
    local frame = rollID and self.rolls[rollID]
    if not frame then
        return
    end
    -- El evento tambien se dispara al terminar el roll. Mantener el marco
    -- unos segundos para poder mostrar el ganador y los resultados.
    C_Timer.After(0.3, function()
        if self.rolls[rollID] == frame then
            self:FinishRoll(frame)
        end
    end)
end

local function FindFrameForItem(self, itemLink)
    if type(itemLink) ~= "string" then
        return nil
    end
    local itemID = ItemIDFromLink(itemLink)
    if not itemID then
        return nil
    end

    local best
    for _, frame in ipairs(self.order) do
        if frame:IsShown() and not frame.finished and frame.itemID == itemID then
            if not best or (frame.startTime or 0) < (best.startTime or 0) then
                best = frame
            end
        end
    end
    return best
end

function LiveRolls:FindFrameForItem(itemLink)
    return FindFrameForItem(self, itemLink)
end

function LiveRolls:AddChatStatus(player, itemLink, rollType)
    local frame = FindFrameForItem(self, itemLink)
    if not frame then
        return false
    end
    self:SetStatus(frame, player, rollType, nil, false)
    return true
end

function LiveRolls:CHAT_MSG_LOOT(text)
    if LootRememberer:GetSettings().liveRollsEnabled == false then
        return
    end
    text = Plain(text)
    if not text or #self.order == 0 then
        return
    end

    local player, item = strmatch(text, MATCH_NEED)
    if not player then
        item = strmatch(text, MATCH_NEED_SELF)
        player = UnitName("player")
    end
    if player and item then
        self:AddChatStatus(player, item, ROLL_NEED)
        return
    end

    player, item = strmatch(text, MATCH_GREED)
    if not player then
        item = strmatch(text, MATCH_GREED_SELF)
        player = UnitName("player")
    end
    if player and item then
        self:AddChatStatus(player, item, ROLL_GREED)
        return
    end

    player, item = strmatch(text, MATCH_DISENCHANT)
    if not player then
        item = strmatch(text, MATCH_DISENCHANT_SELF)
        player = UnitName("player")
    end
    if player and item then
        self:AddChatStatus(player, item, ROLL_DISENCHANT)
        return
    end

    player, item = strmatch(text, MATCH_TRANSMOG)
    if not player then
        item = strmatch(text, MATCH_TRANSMOG_SELF)
        player = UnitName("player")
    end
    if player and item then
        self:AddChatStatus(player, item, ROLL_TRANSMOG)
        return
    end

    player, item = strmatch(text, MATCH_PASS_SELF)
    if player then
        item = player
        player = UnitName("player")
    end
    if not player then
        player, item = strmatch(text, MATCH_PASS)
    end
    if player and item then
        self:AddChatStatus(player, item, ROLL_PASS)
        return
    end

    player, item = strmatch(text, MATCH_WON_SELF)
    if player then
        item = player
        player = UnitName("player")
    end
    if not player then
        player, item = strmatch(text, MATCH_WON)
    end
    if player and item then
        self:SetWinner(player, item)
    end
end

function LiveRolls:CHAT_MSG_SYSTEM(text)
    if LootRememberer:GetSettings().liveRollsEnabled == false then
        return
    end
    text = Plain(text)
    if not text or #self.order == 0 then
        return
    end

    local roller, value, minRoll, maxRoll = strmatch(text, MATCH_ROLL)
    if not roller or not value or minRoll ~= "1" or maxRoll ~= "100" then
        return
    end
    roller = NormalizePlayerName(roller)
    if not roller then
        return
    end

    PushPendingRoll(roller, value)

    -- Asignar el numero al roll mas antiguo de ese jugador que aun no lo tenga.
    local best
    for _, frame in ipairs(self.order) do
        if frame:IsShown() and not frame.finished then
            local status = frame.statusByPlayer[roller]
            if status and (status.value == 0 or status.value == nil) and status.type ~= ROLL_PASS then
                if not best or (frame.startTime or 0) < (best.startTime or 0) then
                    best = frame
                end
            end
        end
    end

    if best then
        local status = best.statusByPlayer[roller]
        status.value = PopPendingRoll(roller) or 0
        self:RefreshStatuses(best)
    end
end

function LiveRolls:LOOT_OPENED()
    self.looter = NormalizePlayerName(UnitName("player"))
    self.looterTime = GetTime()
    for _, frame in ipairs(self.order) do
        if not frame.looter and self.looter then
            frame.looter = self.looter
            frame.lootedBy:SetText("Looted by " .. self.looter)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Temporizador
-- ---------------------------------------------------------------------------

function LiveRolls:FinishRoll(frame)
    if frame.finished then
        return
    end
    frame.finished = true
    frame.timer:SetText("0")
    frame.bar:SetWidth(1)
    self:UpdateButtons(frame)

    local rollID = frame.rollID
    local hold = LootRememberer:GetSettings().liveRollsHoldSec or 6
    C_Timer.After(hold, function()
        if self.rolls[rollID] == frame then
            self:RemoveRoll(frame)
        end
    end)
end

function LiveRolls:OnUpdateRoll(frame, elapsed)
    if frame.finished or not frame.rollID then
        return
    end

    frame.updateElapsed = frame.updateElapsed + elapsed
    if frame.updateElapsed < 0.1 then
        return
    end
    frame.updateElapsed = 0

    local raw = GetRollTimeLeft(frame.rollID)
    local secs = 0
    if type(raw) == "number" then
        -- Algunos clientes devuelven milisegundos y otros segundos.
        -- Corregir sobre la marcha si el valor es claramente milisegundos.
        if raw > 300 and frame.timeUnit ~= "ms" then
            frame.timeUnit = "ms"
        end
        if frame.timeUnit == "ms" then
            secs = raw / 1000
        else
            secs = raw
        end
    end
    if secs < 0 then
        secs = 0
    end
    frame.secs = secs

    local total = frame.totalSecs or 60
    if total <= 0 then
        total = 60
    end
    local fraction = secs / total
    if fraction < 0 then
        fraction = 0
    elseif fraction > 1 then
        fraction = 1
    end

    local available = FRAME_WIDTH - PAD * 2
    frame.bar:SetWidth(max(1, floor(available * fraction)))

    local r, g, b
    if fraction > 0.5 then
        r, g, b = 0.29, 0.87, 0.40
    elseif fraction > 0.2 then
        r, g, b = 1.00, 0.82, 0.20
    else
        r, g, b = 0.90, 0.20, 0.20
    end
    frame.bar:SetColorTexture(r, g, b, 1)
    frame.timer:SetTextColor(r, g, b)
    frame.timer:SetText(tostring(ceil(secs)))

    if secs <= 0 then
        self:FinishRoll(frame)
    end
end

-- ---------------------------------------------------------------------------
-- Limpieza
-- ---------------------------------------------------------------------------

function LiveRolls:RemoveRoll(frame)
    if not frame then
        return
    end

    local rollID = frame.rollID
    if rollID and self.rolls[rollID] == frame then
        self.rolls[rollID] = nil
    end

    for i, entry in ipairs(self.order) do
        if entry == frame then
            tremove(self.order, i)
            break
        end
    end

    frame:Hide()
    ResetFrame(frame)
    tinsert(self.pool, frame)

    if #self.order == 0 then
        self.container:Hide()
    end
    self:Relayout()
end

function LiveRolls:RemoveAll()
    for _, frame in ipairs(self.order) do
        frame:Hide()
        ResetFrame(frame)
        tinsert(self.pool, frame)
    end
    wipe(self.rolls)
    wipe(self.order)
    wipe(self.pendingRolls)
    if self.container then
        self.container:Hide()
    end
end

function LiveRolls:Shutdown()
    self.active = false
    self:RemoveAll()
end

-- ---------------------------------------------------------------------------
-- Integracion con el addon
-- ---------------------------------------------------------------------------

function LiveRolls:SetEnabled(enabled)
    local settings = LootRememberer:GetSettings()
    settings.liveRollsEnabled = enabled and true or false

    if settings.liveRollsEnabled then
        self.active = true
        self.emergency = false
    end

    if not settings.liveRollsEnabled then
        local activeIDs = {}
        for rollID in pairs(self.rolls) do
            activeIDs[rollID] = true
        end
        self:RemoveAll()
        -- Devolver los marcos nativos de los rolls que sigan activos.
        for index = 1, 4 do
            local lootFrame = _G["GroupLootFrame" .. index]
            if lootFrame and lootFrame.rollID and activeIDs[lootFrame.rollID] then
                lootFrame:Show()
            end
        end
    elseif self.container then
        -- Ocultar los marcos nativos que esten visibles ahora mismo.
        for index = 1, 4 do
            local lootFrame = _G["GroupLootFrame" .. index]
            if lootFrame then
                lootFrame:Hide()
            end
        end
    end
end

function LiveRolls:EmergencyDisable(message)
    if self.emergency then
        return
    end
    self.emergency = true

    local activeIDs = {}
    for rollID in pairs(self.rolls) do
        activeIDs[rollID] = true
    end

    LootRememberer:GetSettings().liveRollsEnabled = false
    self:RemoveAll()
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff5555Loot Rememberer:|r ventana de roll en vivo desactivada por un error: " .. tostring(message))
        DEFAULT_CHAT_FRAME:AddMessage("|cffffff00Usa /lr live para volver a intentarlo.|r")
    end
    for index = 1, 4 do
        local lootFrame = _G["GroupLootFrame" .. index]
        if lootFrame and lootFrame.rollID and activeIDs[lootFrame.rollID] then
            lootFrame:Show()
        end
    end
end

local function SetupNativeFrames(self)
    for index = 1, 4 do
        local lootFrame = _G["GroupLootFrame" .. index]
        if lootFrame and not lootFrame.lootRemembererHooked then
            lootFrame.lootRemembererHooked = true
            lootFrame:HookScript("OnShow", function(frame)
                if LootRememberer.LiveRolls.active and LootRememberer:GetSettings().liveRollsEnabled ~= false then
                    frame:Hide()
                end
            end)
        end
        if lootFrame and LootRememberer.LiveRolls.active and LootRememberer:GetSettings().liveRollsEnabled ~= false then
            lootFrame:Hide()
        end
    end
end

function LiveRolls:Initialize()
    if self.initialized then
        self:SetEnabled(LootRememberer:GetSettings().liveRollsEnabled ~= false)
        SetupNativeFrames(self)
        return
    end
    self.initialized = true
    self.active = true

    self.container = CreateFrame("Frame", "LootRemembererLiveRolls", UIParent)
    self.container:SetSize(FRAME_WIDTH, 1)
    self.container:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
    self.container:SetFrameStrata("MEDIUM")
    self.container:Hide()

    local eventFrame = CreateFrame("Frame")
    self.eventFrame = eventFrame
    eventFrame:RegisterEvent("START_LOOT_ROLL")
    eventFrame:RegisterEvent("CANCEL_LOOT_ROLL")
    eventFrame:RegisterEvent("CHAT_MSG_LOOT")
    eventFrame:RegisterEvent("CHAT_MSG_SYSTEM")
    eventFrame:RegisterEvent("LOOT_OPENED")
    eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

    eventFrame:SetScript("OnEvent", function(_, event, ...)
        if not self.active then
            return
        end
        if event == "PLAYER_ENTERING_WORLD" then
            SetupNativeFrames(self)
            return
        end
        if LootRememberer:GetSettings().liveRollsEnabled == false then
            return
        end
        local handler = self[event]
        if handler then
            local ok, err = pcall(handler, self, ...)
            if not ok then
                self:EmergencyDisable(err)
            end
        end
    end)

    -- Reflejar tambien los rolls hechos por el auto-roll de Core.lua.
    if RollOnLoot and hooksecurefunc then
        hooksecurefunc("RollOnLoot", function(rollID, rollType)
            rollID = Plain(rollID)
            local frame = rollID and LiveRolls.rolls[rollID]
            if not frame then
                return
            end
            frame.voted = true
            LiveRolls:SetStatus(frame, UnitName("player"), rollType or ROLL_PASS, nil, true)
            LiveRolls:UpdateButtons(frame)
        end)
    end

    self:SetEnabled(LootRememberer:GetSettings().liveRollsEnabled ~= false)
    SetupNativeFrames(self)
end
