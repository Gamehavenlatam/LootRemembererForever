-- Loot Rememberer - historial de sesiones y rolls (port a Forever)
--
-- Registra las sesiones (mazmorras, bandas y mundo) y los rolls que ocurren
-- en ellas leyendo los mensajes de chat del juego, y construye la pestana
-- "Historial" de la ventana principal.

local addonName = ...

local LootRememberer = LibStub("AceAddon-3.0"):GetAddon("LootRememberer")
local AceGUI = LibStub("AceGUI-3.0")
local C_Item = C_Item
local C_Timer = C_Timer
local GameTooltip = GameTooltip

local tinsert = table.insert
local tremove = table.remove
local tsort = table.sort
local floor = math.floor
local format = string.format
local strmatch = string.match
local strfind = string.find
local gsub = string.gsub
local strlower = string.lower
local strsub = string.sub
local strlen = string.len

local issecretvalue = issecretvalue

local function Plain(value)
    if issecretvalue and issecretvalue(value) then
        return nil
    end
    return value
end

AceGUI:RegisterLayout("LootRemembererRow", function(content, children)
    local headerBtn = children[1]
    local deleteBtn = children[2]

    local contentWidth = content:GetWidth() or 550
    if contentWidth < 50 then contentWidth = 550 end

    local deleteWidth = 18
    local padding = 10

    if deleteBtn then
        deleteBtn:SetWidth(deleteWidth)
        deleteBtn:SetHeight(deleteWidth)
        deleteBtn.frame:ClearAllPoints()
        deleteBtn.frame:SetPoint("RIGHT", content.obj.frame, "RIGHT", 0, 0)
    end

    if headerBtn then
        local labelWidth = contentWidth - deleteWidth - padding - 15
        headerBtn:SetWidth(labelWidth)
        headerBtn.frame:ClearAllPoints()
        headerBtn.frame:SetPoint("LEFT", content.obj.frame, "LEFT", 0, 0)
        headerBtn.frame:SetHeight(24)
    end

    content:SetHeight(24)
    if content.obj and content.obj.frame then
        content.obj.frame:SetHeight(24)
    end
end)

local History = {}
LibStub("AceEvent-3.0"):Embed(History)
LootRememberer.History = History

local CATEGORIES = { "dungeons", "raids", "world" }

-- Valores de /roll pendientes de asignar a una tirada. Se declara aqui para
-- poder limpiarlo al iniciar o borrar una sesion.
local pendingRolls = {}

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function ItemInfo(link)
    local itemID = type(link) == "string" and tonumber(strmatch(link, "item:(%d+)"))
    if not itemID then
        return nil, 1, nil
    end
    local name, _, quality = C_Item.GetItemInfo(itemID)
    if not name and C_Item.GetItemNameByID then
        name = C_Item.GetItemNameByID(itemID)
    end
    local icon
    if C_Item.GetItemIconByID then
        icon = C_Item.GetItemIconByID(itemID)
    end
    if not icon then
        icon = select(5, C_Item.GetItemInfoInstant(itemID))
    end
    return name, quality or 1, icon
end

local function NormalizePlayerName(name)
    name = Plain(name)
    if not name then
        return nil
    end
    name = gsub(name, "|c%x%x%x%x%x%x%x%x", "")
    name = gsub(name, "|r", "")
    name = strmatch(name, "^([^-]+)") or name
    name = gsub(name, "%s+$", "")
    if name == "You" or name == "Tu" then
        name = UnitName("player")
    end
    return name
end

local function GetGroupUnit(index)
    if IsInRaid() then
        return "raid" .. index
    end
    return "party" .. index
end

local function GroupMemberCount()
    local count = Plain(GetNumGroupMembers())
    return tonumber(count) or 0
end

-- Numero de unidades "raidN" o "partyN" que existen (sin contar al jugador).
local function GroupUnitCount()
    local count = GroupMemberCount()
    if not IsInRaid() and count > 0 then
        count = count - 1
    end
    return count
end

-- UnitName() necesita un token de unidad, no un nombre. Busca el token del
-- grupo que corresponde a un nombre concreto (sin reino).
local function FindGroupUnitByName(name)
    if not name then
        return nil
    end
    if NormalizePlayerName(UnitName("player")) == name then
        return "player"
    end
    local count = GroupUnitCount()
    for i = 1, count do
        local unit = GetGroupUnit(i)
        if NormalizePlayerName(UnitName(unit)) == name then
            return unit
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Inicializacion
-- ---------------------------------------------------------------------------

-- Une sesiones duplicadas que se crearon con segundos de diferencia (el evento
-- de cambio de zona puede dispararse varias veces en la misma partida).
-- Solo fusiona inicios casi simultaneos, asi que no toca partidas distintas.
function History:MergeDuplicateSessions()
    local h = LootRememberer:GetHistory()

    local function MergeInto(target, source)
        target.items = target.items or {}
        target.itemOrder = target.itemOrder or {}
        source.items = source.items or {}

        local sourceOrder = source.itemOrder
        if not sourceOrder or #sourceOrder == 0 then
            sourceOrder = {}
            for key in pairs(source.items) do
                tinsert(sourceOrder, key)
            end
        end

        for _, key in ipairs(sourceOrder) do
            local record = source.items[key]
            if record then
                local newKey = key
                local n = 1
                while target.items[newKey] do
                    n = n + 1
                    newKey = key .. "_" .. n
                end
                target.items[newKey] = record
                tinsert(target.itemOrder, newKey)
            end
        end
    end

    for _, category in ipairs(CATEGORIES) do
        local sessions = h[category]
        if sessions and #sessions > 1 then
            tsort(sessions, function(a, b)
                return (a.timestamp or 0) < (b.timestamp or 0)
            end)

            local i = 1
            while i < #sessions do
                local a, b = sessions[i], sessions[i + 1]
                local gap = (b.timestamp or 0) - (a.timestamp or 0)
                if a.name == b.name and gap >= 0 and gap <= 60 then
                    MergeInto(a, b)
                    if b.difficulty then
                        a.difficulty = b.difficulty
                    end
                    tremove(sessions, i + 1)
                else
                    i = i + 1
                end
            end
        end
    end
end

function History:Initialize()
    self.currentSession = nil

    self:MergeDuplicateSessions()

    self:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    self:RegisterEvent("PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA")
    self:RegisterEvent("GROUP_ROSTER_UPDATE")
    self:RegisterEvent("CHAT_MSG_SYSTEM")
    self:RegisterEvent("CHAT_MSG_LOOT")
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:RegisterEvent("UPDATE_MOUSEOVER_UNIT")

    self:PruneOldSessions()
end

local function GetCacheData(unit)
    local n = NormalizePlayerName(UnitName(unit))
    if not n then
        return nil, nil
    end

    local locClass, classToken = UnitClass(unit)
    local _, raceToken = UnitRace(unit)
    local level = Plain(UnitLevel(unit))

    return n, {
        class = classToken or "UNKNOWN",
        race = raceToken or "UNKNOWN",
        level = level or "??",
        spec = locClass,
    }
end

local function IsWorldBossUnit(unit)
    if not UnitExists(unit) then
        return false
    end
    local classification = Plain(UnitClassification(unit))
    return classification == "worldboss"
end

local function ScanForWorldBoss()
    if IsInInstance() then
        return nil
    end

    for _, unit in ipairs({ "target", "mouseover" }) do
        if IsWorldBossUnit(unit) then
            return Plain(UnitName(unit))
        end
    end

    local count = GroupUnitCount()
    for i = 1, count do
        local unit = GetGroupUnit(i) .. "target"
        if IsWorldBossUnit(unit) then
            return Plain(UnitName(unit))
        end
    end

    return nil
end

local function CacheGroupRoster(session)
    session.roster = {}

    local n, data = GetCacheData("player")
    if n then
        session.roster[n] = data
    end

    local count = GroupUnitCount()
    for i = 1, count do
        n, data = GetCacheData(GetGroupUnit(i))
        if n then
            session.roster[n] = data
        end
    end
end

-- ---------------------------------------------------------------------------
-- Sesiones
-- ---------------------------------------------------------------------------

-- Nombre y dificultad de la sesion segun la instancia y el nivel del grupo.
local function UpdateSessionDifficulty(session)
    local _, _, _, difficultyName = GetInstanceInfo()
    if not difficultyName or difficultyName == "" then
        difficultyName = nil
    end
    session.difficulty = difficultyName

    if session.type ~= "dungeons" then
        return
    end

    local _, _, difficultyIndex = GetInstanceInfo()
    local diffName = "Normal"
    if difficultyIndex == 2 then
        diffName = "Heroico"
    elseif difficultyIndex == 3 then
        diffName = "Mitico"
    end

    local minLevel, maxLevel = 100, 0
    for _, info in pairs(session.roster or {}) do
        local level = tonumber(info.level)
        if level then
            minLevel = math.min(minLevel, level)
            maxLevel = math.max(maxLevel, level)
        end
    end

    if maxLevel <= 0 then
        return
    end

    local isLeveling = maxLevel < 60 or minLevel < maxLevel - 2
    if isLeveling then
        session.difficulty = "Subiendo de nivel"
    else
        session.difficulty = "Nivel " .. maxLevel .. " " .. diffName
    end
end

-- Si seguimos en la misma mazmorra/banda, no crear una sesion nueva:
-- ZONE_CHANGED_NEW_AREA puede dispararse varias veces en la misma partida.
local function IsSameActiveSession(current, sessionType, name)
    if not current then
        return false
    end
    if current.type ~= sessionType or current.name ~= name then
        return false
    end
    if sessionType == "world" then
        return true
    end
    return (time() - (current.timestamp or 0)) < 2 * 60 * 60
end

function History:StartSession(sessionType, name, data)
    local sessionName = name
    if sessionType == "world" and self.lastSeenWorldBoss
        and (time() - (self.lastSeenWorldBossTime or 0)) < 300 then
        sessionName = self.lastSeenWorldBoss
    end

    local current = self.currentSession
    if IsSameActiveSession(current, sessionType, sessionName) then
        CacheGroupRoster(current)
        UpdateSessionDifficulty(current)
        if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
            LootRemembererRollsFrame:UpdateList()
        end
        return
    end

    self.currentSession = {
        type = sessionType,
        name = sessionName,
        difficulty = nil,
        timestamp = time(),
        items = {},
        data = data or {},
        isLogged = false,
        roster = {},
    }

    wipe(pendingRolls)

    CacheGroupRoster(self.currentSession)
    UpdateSessionDifficulty(self.currentSession)

    if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
        LootRemembererRollsFrame:UpdateList()
    end
end

function History:ClearAll()
    local h = LootRememberer:GetHistory()
    h.dungeons = {}
    h.raids = {}
    h.world = {}
    self.currentSession = nil
    wipe(pendingRolls)

    if self.currentContainer and self.currentCategory
        and self.currentContainer.frame and self.currentContainer.frame:IsShown() then
        self:BuildAccordion(self.currentContainer, self.currentCategory)
    end
    if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
        LootRemembererRollsFrame:UpdateList()
    end
end

function History:PruneOldSessions()
    local settings = LootRememberer:GetSettings()
    local val = settings.historyAutoClearValue or 30
    local unit = settings.historyAutoClearUnit or "Days"

    local cutoffSeconds = val * 24 * 60 * 60
    if unit == "Weeks" then
        cutoffSeconds = val * 7 * 24 * 60 * 60
    elseif unit == "Months" then
        cutoffSeconds = val * 30 * 24 * 60 * 60
    end

    local threshold = time() - cutoffSeconds
    local h = LootRememberer:GetHistory()
    local removed = false

    for _, category in ipairs(CATEGORIES) do
        local sessions = h[category]
        if sessions then
            for i = #sessions, 1, -1 do
                if (sessions[i].timestamp or 0) < threshold then
                    tremove(sessions, i)
                    removed = true
                end
            end
        end
    end

    if removed then
        LootRememberer:GUIMarkCacheDirty()
    end
end

function History:ZONE_CHANGED_NEW_AREA()
    if LootRememberer:GetSettings().enableHistory == false then
        return
    end

    local inInstance, instanceType = IsInInstance()
    local zoneName = GetRealZoneText()

    if instanceType == "party" then
        self:StartSession("dungeons", zoneName)
    elseif instanceType == "raid" then
        self:StartSession("raids", zoneName)
    elseif instanceType == "none" then
        if GroupMemberCount() > 0 then
            if not self.currentSession or self.currentSession.type ~= "world" then
                self:StartSession("world", "Mundo - " .. (zoneName or ""))
            end
        else
            self.currentSession = nil
        end
    else
        self.currentSession = nil
    end
end

function History:GROUP_ROSTER_UPDATE()
    if LootRememberer:GetSettings().enableHistory == false then
        return
    end
    if not IsInInstance() then
        self:ZONE_CHANGED_NEW_AREA()
    end
end

local function OnWorldBossSeen(self)
    local bossName = ScanForWorldBoss()
    if not bossName then
        return
    end

    self.lastSeenWorldBoss = bossName
    self.lastSeenWorldBossTime = time()

    if self.currentSession and self.currentSession.type == "world" then
        self.currentSession.name = bossName
        if self.currentContainer and self.currentContainer:IsShown() then
            self:BuildAccordion(self.currentContainer, self.currentCategory)
        end
    end
end

function History:PLAYER_TARGET_CHANGED()
    OnWorldBossSeen(self)
end

function History:UPDATE_MOUSEOVER_UNIT()
    OnWorldBossSeen(self)
end

-- ---------------------------------------------------------------------------
-- Parseo de mensajes de chat
-- ---------------------------------------------------------------------------

local function EscapePattern(pattern)
    pattern = gsub(pattern, "%%s", "PLACEHOLDERS")
    pattern = gsub(pattern, "%%d", "PLACEHOLDERD")
    pattern = gsub(pattern, "(%p)", "%%%1")
    pattern = gsub(pattern, "PLACEHOLDERS", "(.-)")
    pattern = gsub(pattern, "PLACEHOLDERD", "(%%d+)")
    return "^" .. pattern .. "$"
end

local MATCH_NEED = EscapePattern(LOOT_ROLL_NEED or "%s has selected Need for: %s")
local MATCH_NEED_SELF = EscapePattern("You have selected Need for: %s")
local MATCH_GREED = EscapePattern(LOOT_ROLL_GREED or "%s has selected Greed for: %s")
local MATCH_GREED_SELF = EscapePattern("You have selected Greed for: %s")
local MATCH_PASS = EscapePattern(LOOT_ROLL_PASS or "%s passed on: %s")
local MATCH_PASS_SELF = EscapePattern("You passed on: %s")
local MATCH_ROLL = EscapePattern(RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)")
local MATCH_WON = EscapePattern(LOOT_ROLL_WON or "%s won: %s")
local MATCH_WON_SELF = EscapePattern(LOOT_ROLL_YOU_WON or "You won: %s")
local MATCH_DISENCHANT = EscapePattern(LOOT_ROLL_DISENCHANT or "%s has selected Disenchant for: %s")
local MATCH_DISENCHANT_SELF = EscapePattern("You have selected Disenchant for: %s")
local MATCH_TRANSMOG = EscapePattern(LOOT_ROLL_TRANSMOG or "%s has selected Transmog for: %s")
local MATCH_TRANSMOG_SELF = EscapePattern("You have selected Transmog for: %s")

local PENDING_ROLL_MAX_AGE = 60

local function PushPendingRoll(player, value)
    value = tonumber(value)
    if not player or not value then
        return
    end
    pendingRolls[player] = pendingRolls[player] or {}
    tinsert(pendingRolls[player], { value = value, timestamp = time() })
end

local function PopPendingRoll(player)
    local queue = pendingRolls[player]
    if not queue then
        return nil
    end

    local now = time()
    while #queue > 0 do
        local entry = tremove(queue, 1)
        if type(entry) == "table" then
            if now - (entry.timestamp or now) <= PENDING_ROLL_MAX_AGE then
                return entry.value
            end
        else
            -- Compatibilidad por si quedara algun valor antiguo en memoria.
            return entry
        end
    end

    pendingRolls[player] = nil
    return nil
end

local function GetItemRecord(self, itemLink, operation, playerForDeduplication)
    if not itemLink then return nil end
    if not self.currentSession then return nil end

    local baseKey = itemLink
    local index = 1

    if operation == "ADD_ROLL" then
        while true do
            local key = (index == 1) and baseKey or (baseKey .. "_" .. index)
            local record = self.currentSession.items[key]
            if not record then
                self.currentSession.items[key] = { link = itemLink, rolls = {}, winner = nil, timestamp = time() }
                self.currentSession.itemOrder = self.currentSession.itemOrder or {}
                tinsert(self.currentSession.itemOrder, key)

                LootRememberer:GUIMarkCacheDirty()

                if not self.currentSession.isLogged then
                    self.currentSession.isLogged = true
                    local h = LootRememberer:GetHistory()
                    h[self.currentSession.type] = h[self.currentSession.type] or {}
                    tinsert(h[self.currentSession.type], self.currentSession)
                    self:PruneOldSessions()
                end
                return self.currentSession.items[key]
            end

            local playerExists = false
            for _, r in ipairs(record.rolls) do
                if r.player == playerForDeduplication then
                    playerExists = true
                    break
                end
            end
            if not playerExists then
                return record
            end
            index = index + 1
        end

    elseif operation == "UPDATE_VALUE" then
        while true do
            local key = (index == 1) and baseKey or (baseKey .. "_" .. index)
            local record = self.currentSession.items[key]
            if not record then
                return self.currentSession.items[baseKey]
            end
            for _, r in ipairs(record.rolls) do
                if r.player == playerForDeduplication and r.value == 0 then
                    return record
                end
            end
            index = index + 1
        end

    elseif operation == "SET_WINNER" then
        while true do
            local key = (index == 1) and baseKey or (baseKey .. "_" .. index)
            local record = self.currentSession.items[key]
            if not record then
                local fallbackKey = (index == 2) and baseKey or (baseKey .. "_" .. (index - 1))
                return self.currentSession.items[fallbackKey]
            end
            if not record.winner then
                return record
            end
            index = index + 1
        end
    end

    return self.currentSession.items[baseKey]
end

local function FormatRace(race)
    if not race then return "" end
    if race == "BloodElf" or race == "Bloodelf" then return "Elfo de sangre" end
    if race == "NightElf" or race == "Nightelf" then return "Elfo de la noche" end
    if race == "Scourge" then return "Renegado" end
    return gsub(race, "^%l", string.upper)
end

local function FormatClass(class)
    if not class then return "" end
    return strsub(class, 1, 1):upper() .. strsub(class, 2):lower()
end

local function GetPlayerInfo(self, playerName)
    if self.currentSession and self.currentSession.roster then
        local cached = self.currentSession.roster[playerName]
        local unit = FindGroupUnitByName(playerName)
        local n, data = nil, nil
        if unit then
            n, data = GetCacheData(unit)
        end

        if n and data then
            if cached then
                if data.spec and cached.spec and strlen(data.spec) > strlen(cached.spec) then
                    self.currentSession.roster[playerName] = data
                    cached = data
                end
            else
                self.currentSession.roster[playerName] = data
                cached = data
            end
        end
        if cached then
            return cached
        end
    end
    return { class = "UNKNOWN", race = "UNKNOWN", level = "??" }
end

function History:TriggerUpdate()
    if self.currentContainer and self.currentContainer:IsShown() then
        self:BuildAccordion(self.currentContainer, self.currentCategory)
    end
    if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
        LootRemembererRollsFrame:UpdateList()
    end
end

function History:CHAT_MSG_SYSTEM(_, text)
    if LootRememberer:GetSettings().enableHistory == false then return end
    if not self.currentSession then return end

    text = Plain(text)
    if not text then return end

    local roller, roll, minRoll, maxRoll = strmatch(text, MATCH_ROLL)
    if roller and roll and minRoll == "1" and maxRoll == "100" then
        roller = NormalizePlayerName(roller)
        if not roller then return end

        PushPendingRoll(roller, roll)

        for _, record in pairs(self.currentSession.items) do
            for _, r in ipairs(record.rolls) do
                if r.player == roller and r.value == 0
                    and (r.type == "Need" or r.type == "Greed" or r.type == "Disenchant" or r.type == "Transmog") then
                    r.value = PopPendingRoll(roller) or 0
                    self:TriggerUpdate()
                    return
                end
            end
        end
    end
end

local function TryAddRoll(self, player, itemLink, rollType)
    if not player or not itemLink then return false end

    player = NormalizePlayerName(player)
    if not player then return false end

    local record = GetItemRecord(self, itemLink, "ADD_ROLL", player)
    if not record then return false end

    local val = 0
    if pendingRolls[player] and #pendingRolls[player] > 0 then
        val = PopPendingRoll(player) or 0
    end

    tinsert(record.rolls, { player = player, info = GetPlayerInfo(self, player), type = rollType, value = val })
    record.timestamp = time()

    LootRememberer:GUIMarkCacheDirty()
    self:TriggerUpdate()
    return true
end

function History:CHAT_MSG_LOOT(_, text)
    if LootRememberer:GetSettings().enableHistory == false then return end
    if not self.currentSession then return end

    text = Plain(text)
    if not text then return end

    -- Formato de roll directo de algunos servidores: "Need Roll 87 for [item] by Nombre"
    local rType, rValue, itemLink, player = strmatch(text, "([%a]+) Roll .- (%d+) for (.-) by (.*)")
    if rType and rValue and itemLink and player then
        player = NormalizePlayerName(player)
        local record = GetItemRecord(self, itemLink, "UPDATE_VALUE", player)
        if record then
            local updated = false
            for _, r in ipairs(record.rolls) do
                if r.player == player then
                    if r.value == 0 or tonumber(rValue) > 0 then
                        r.value = tonumber(rValue)
                        r.type = rType
                    end
                    updated = true
                    break
                end
            end
            if not updated then
                tinsert(record.rolls, {
                    player = player,
                    info = GetPlayerInfo(self, player),
                    type = rType,
                    value = tonumber(rValue),
                })
            end
            record.timestamp = time()
            LootRememberer:GUIMarkCacheDirty()
            self:TriggerUpdate()
        end
        return
    end

    local matchPlayer, matchItem = strmatch(text, MATCH_NEED)
    if not matchPlayer then
        matchItem = strmatch(text, MATCH_NEED_SELF)
        matchPlayer = UnitName("player")
    end
    if TryAddRoll(self, matchPlayer, matchItem, "Need") then return end

    matchPlayer, matchItem = strmatch(text, MATCH_GREED)
    if not matchPlayer then
        matchItem = strmatch(text, MATCH_GREED_SELF)
        matchPlayer = UnitName("player")
    end
    if TryAddRoll(self, matchPlayer, matchItem, "Greed") then return end

    matchPlayer, matchItem = strmatch(text, MATCH_DISENCHANT)
    if not matchPlayer then
        matchItem = strmatch(text, MATCH_DISENCHANT_SELF)
        matchPlayer = UnitName("player")
    end
    if TryAddRoll(self, matchPlayer, matchItem, "Disenchant") then return end

    matchPlayer, matchItem = strmatch(text, MATCH_TRANSMOG)
    if not matchPlayer then
        matchItem = strmatch(text, MATCH_TRANSMOG_SELF)
        matchPlayer = UnitName("player")
    end
    if TryAddRoll(self, matchPlayer, matchItem, "Transmog") then return end

    matchItem = strmatch(text, MATCH_PASS_SELF)
    if matchItem then
        matchPlayer = UnitName("player")
    else
        matchPlayer, matchItem = strmatch(text, MATCH_PASS)
    end
    if TryAddRoll(self, matchPlayer, matchItem, "Pass") then return end

    local wonPlayer, wonItem = strmatch(text, MATCH_WON)
    if wonPlayer == "You" then
        wonPlayer = UnitName("player")
    elseif not wonPlayer then
        wonItem = strmatch(text, MATCH_WON_SELF)
        if wonItem then
            wonPlayer = UnitName("player")
        end
    end
    if wonPlayer and wonItem then
        wonPlayer = NormalizePlayerName(wonPlayer)
        local record = GetItemRecord(self, wonItem, "SET_WINNER")
        if record then
            record.winner = wonPlayer
            record.timestamp = time()
        end
        self:TriggerUpdate()
    end
end

-- ---------------------------------------------------------------------------
-- Interfaz: pestana de historial
-- ---------------------------------------------------------------------------

function LootRememberer:GUIBuildHistoryTab(container)
    self.History:BuildUI(container)
end

local CATEGORY_TABS = {
    { text = "Mazmorras", value = "dungeons" },
    { text = "Bandas", value = "raids" },
    { text = "Mundo", value = "world" },
}

local CATEGORY_ICONS = {
    ["dungeons"] = "|TInterface\\Icons\\INV_Misc_Bone_Skull_02:16|t ",
    ["raids"] = "|TInterface\\Icons\\Achievement_Boss_Ragnaros:16|t ",
    ["world"] = "|TInterface\\Icons\\Achievement_Zone_ArathiHighlands_01:16|t ",
}

local ITEM_QUALITIES = {
    [2] = { name = "Poco comun", hex = "1eff00" },
    [3] = { name = "Raro", hex = "0070dd" },
    [4] = { name = "Epico", hex = "a335ee" },
    [5] = { name = "Legendario", hex = "ff8000" },
    [6] = { name = "Reliquia", hex = "e6cc80" },
}
local ITEM_QUALITY_ORDER = { 2, 3, 4, 5, 6 }

local function GetRelativeTime(timestamp)
    local diff = time() - (timestamp or time())
    if diff < 60 then return diff .. " s" end
    if diff < 3600 then return floor(diff / 60) .. " min" end
    if diff < 86400 then return floor(diff / 3600) .. " h" end
    return floor(diff / 86400) .. " d"
end

function History:BuildUI(container)
    container:SetLayout("Fill")

    local tabs = AceGUI:Create("TabGroup")
    tabs:SetFullWidth(true)
    tabs:SetFullHeight(true)
    tabs:SetLayout("Fill")
    tabs:SetTabs(CATEGORY_TABS)
    tabs:SetCallback("OnGroupSelected", function(c, _, group)
        self.currentContainer = c
        self.currentCategory = group
        self:BuildAccordion(c, group)
    end)
    container:AddChild(tabs)

    local settings = LootRememberer:GetSettings()
    if type(settings.historyQualityFilter) ~= "table" then
        settings.historyQualityFilter = {
            [2] = true,
            [3] = true,
            [4] = true,
            [5] = true,
            [6] = true,
        }
    end
    self.qualityFilters = settings.historyQualityFilter

    tabs:SelectTab("dungeons")
end

local function BuildQualityFilter(self, scroll)
    local group = AceGUI:Create("SimpleGroup")
    group:SetFullWidth(true)
    group:SetLayout("Flow")
    group:SetHeight(30)

    local dropdown = AceGUI:Create("Dropdown")
    dropdown:SetMultiselect(true)
    dropdown:SetLabel("Calidad:")
    dropdown:SetWidth(240)

    local list = {}
    for _, quality in ipairs(ITEM_QUALITY_ORDER) do
        local q = ITEM_QUALITIES[quality]
        list[quality] = "|cff" .. q.hex .. q.name .. "|r"
    end
    dropdown:SetList(list)

    for quality, enabled in pairs(self.qualityFilters) do
        dropdown:SetItemValue(quality, enabled)
    end

    dropdown:SetCallback("OnValueChanged", function(_, _, key, checked)
        self.qualityFilters[key] = checked
        C_Timer.After(0, function()
            if LootRememberer.guiState and LootRememberer.guiState.selectedTab == "history"
                and self.currentContainer and self.currentCategory then
                self:BuildAccordion(self.currentContainer, self.currentCategory)
            end
        end)
    end)

    group:AddChild(dropdown)
    scroll:AddChild(group)
end

-- Cuenta, para cada objeto, cuantas veces ha caido y cuantas has ganado tu.
function History:GetItemStats()
    local stats = {}
    local h = LootRememberer:GetHistory()
    local player = NormalizePlayerName(UnitName("player"))

    for _, category in ipairs(CATEGORIES) do
        for _, session in ipairs(h[category] or {}) do
            local sessionName = session.name or "?"
            for _, item in pairs(session.items or {}) do
                local itemID = type(item.link) == "string"
                    and tonumber(strmatch(item.link, "item:(%d+)"))
                if itemID then
                    local s = stats[itemID]
                    if not s then
                        s = { drops = 0, wins = 0, places = {} }
                        stats[itemID] = s
                    end
                    s.drops = s.drops + 1
                    if player and item.winner == player then
                        s.wins = s.wins + 1
                    end
                    s.places[sessionName] = (s.places[sessionName] or 0) + 1
                end
            end
        end
    end

    return stats
end

function History:BuildAccordion(container, category)
    local oldScroll = 0
    if self.lastBuiltCategory == category and self.accordionGroup and self.accordionGroup.localstatus then
        oldScroll = self.accordionGroup.localstatus.scrollvalue or 0
    end
    self.lastBuiltCategory = category

    container:ReleaseChildren()
    local scroll = AceGUI:Create("ScrollFrame")
    scroll:SetFullWidth(true)
    scroll:SetFullHeight(true)
    scroll:SetLayout("Flow")
    container:AddChild(scroll)
    self.accordionGroup = scroll

    BuildQualityFilter(self, scroll)

    local sessions = LootRememberer:GetHistory()[category] or {}

    local player = NormalizePlayerName(UnitName("player"))

    local sortedSessions = {}
    if player then
        for _, s in ipairs(sessions) do
            local mine = false
            for _, item in pairs(s.items or {}) do
                if item.winner == player then
                    mine = true
                    break
                end
            end
            if mine then
                tinsert(sortedSessions, s)
            end
        end
    end

    if #sortedSessions == 0 then
        local empty = AceGUI:Create("Label")
        empty:SetText("Todavia no has ganado ningun objeto aqui.")
        empty:SetFullWidth(true)
        scroll:AddChild(empty)
        return
    end

    self.expandedSessions = self.expandedSessions or {}
    self.expandedItems = self.expandedItems or {}
    self.expandedDays = self.expandedDays or {}

    local itemStats = self:GetItemStats()

    tsort(sortedSessions, function(a, b)
        return (a.timestamp or 0) > (b.timestamp or 0)
    end)

    local function IsToday(timestamp)
        return date("%Y-%m-%d", timestamp) == date("%Y-%m-%d", time())
    end

    local todaySessions = {}
    local pastDays = {}
    local pastDaysMap = {}

    for _, s in ipairs(sortedSessions) do
        if IsToday(s.timestamp or time()) then
            tinsert(todaySessions, s)
        else
            local dayLabel = date("%d/%m/%Y", s.timestamp or time())
            if not pastDaysMap[dayLabel] then
                local dayGroup = { dayLabel = dayLabel, timestamp = s.timestamp, sessions = {} }
                tinsert(pastDays, dayGroup)
                pastDaysMap[dayLabel] = dayGroup
            end
            tinsert(pastDaysMap[dayLabel].sessions, s)
        end
    end

    local function RenderSession(session, isFromDayCategory)
        local timeStr = GetRelativeTime(session.timestamp)
        local diffStr = session.difficulty and (" |cff00ccff(" .. session.difficulty .. ")|r") or ""
        local titleText = "|cffffd100" .. (session.name or "?") .. "|r" .. diffStr ..
            " |cffaaaaaa(" .. timeStr .. ")|r"

        local headerGroup = AceGUI:Create("SimpleGroup")
        headerGroup:SetFullWidth(true)
        headerGroup:SetHeight(24)
        if headerGroup.frame.SetBackdrop then
            headerGroup.frame:SetBackdrop(nil)
        end
        if headerGroup.frame.backdrop then
            headerGroup.frame.backdrop:Hide()
        end
        headerGroup:SetLayout("LootRemembererRow")

        local headerBtn = AceGUI:Create("InteractiveLabel")
        headerBtn:SetFontObject(GameFontNormalHuge)
        if headerBtn.label then
            headerBtn.label:SetFont("Fonts\\ARIALN.TTF", 18)
        end
        local isExpanded = self.expandedSessions[session.timestamp]

        local media = "Interface\\AddOns\\LootRememberer\\Media\\ElvUI\\"
        local expandIcon = isExpanded and (media .. "MinusButton") or (media .. "PlusButton")
        local indent = isFromDayCategory and "    " or ""
        headerBtn:SetText(format("%s|T%s:16|t %s", indent, expandIcon, titleText))
        headerBtn:SetCallback("OnClick", function()
            self.expandedSessions[session.timestamp] = not isExpanded
            if isExpanded then
                for link in pairs(session.items or {}) do
                    self.expandedItems[session.timestamp .. link] = nil
                end
            end
            self:BuildAccordion(container, category)
        end)
        headerBtn:SetCallback("OnEnter", function(widget)
            GameTooltip:SetOwner(widget.frame, "ANCHOR_TOPRIGHT")
            GameTooltip:ClearLines()
            GameTooltip:SetText(session.name or "?", 1, 0.82, 0)
            local dateStr = date("%d/%m/%Y %H:%M", session.timestamp or time())
            GameTooltip:AddLine("Fecha: " .. dateStr, 1, 1, 1)
            if session.difficulty then
                GameTooltip:AddLine("Dificultad: " .. session.difficulty, 0, 0.8, 1)
            end
            GameTooltip:Show()
        end)
        headerBtn:SetCallback("OnLeave", function()
            GameTooltip:Hide()
        end)

        local deleteBtn = AceGUI:Create("Icon")
        deleteBtn:SetImageSize(18, 18)
        deleteBtn:SetImage(media .. "close")
        deleteBtn:SetWidth(18)
        deleteBtn:SetHeight(18)
        deleteBtn:SetCallback("OnClick", function()
            StaticPopupDialogs["LOOTREMEMBERER_DELETE_SESSION"] = {
                text = "Seguro que quieres borrar el historial de " .. (session.name or "?") .. "?",
                button1 = "Si",
                button2 = "No",
                OnAccept = function()
                    local h = LootRememberer:GetHistory()
                    local originalIndex = nil
                    for idx, s in ipairs(h[category] or {}) do
                        if s == session then
                            originalIndex = idx
                            break
                        end
                    end
                    if originalIndex then
                        tremove(h[category], originalIndex)
                    end
                    self:BuildAccordion(container, category)
                end,
                timeout = 0,
                whileDead = true,
                hideOnEscape = true,
                preferredIndex = 3,
            }
            StaticPopup_Show("LOOTREMEMBERER_DELETE_SESSION")
        end)

        headerGroup:AddChild(headerBtn)
        headerGroup:AddChild(deleteBtn)
        scroll:AddChild(headerGroup)

        if isExpanded then
            local orderedItems = session.itemOrder or {}
            if #orderedItems == 0 then
                for link in pairs(session.items or {}) do
                    tinsert(orderedItems, link)
                end
            end

            for _, link in ipairs(orderedItems) do
                local item = session.items[link]
                if item and item.winner == player then
                    local itemName, quality, icon = ItemInfo(item.link or link)
                    local showItem = true
                    if quality and self.qualityFilters and self.qualityFilters[quality] == false then
                        showItem = false
                    end

                    if showItem then
                        local itemID = type(item.link) == "string"
                            and tonumber(strmatch(item.link, "item:(%d+)"))
                        local itemStat = itemID and itemStats[itemID]

                        local itemTitle = "|T" .. (icon or "") .. ":16|t " .. (item.link or link)
                        if itemStat then
                            itemTitle = itemTitle .. format(
                                " |cffaaaaaa(%d %s · %d %s)|r",
                                itemStat.drops,
                                itemStat.drops == 1 and "caida" or "caidas",
                                itemStat.wins,
                                itemStat.wins == 1 and "ganada" or "ganadas")
                        end

                        local itemHeader = AceGUI:Create("InteractiveLabel")
                        itemHeader:SetFontObject(GameFontNormalLarge)
                        if itemHeader.label then
                            itemHeader.label:SetFont("Fonts\\ARIALN.TTF", 14)
                        end
                        local isItemExpanded = self.expandedItems[session.timestamp .. link]

                        local itemExpandIcon = isItemExpanded and (media .. "MinusButton") or (media .. "PlusButton")
                        local itemIndent = isFromDayCategory and "        " or "    "
                        itemHeader:SetText(format("%s|T%s:16|t %s", itemIndent, itemExpandIcon, itemTitle))
                        itemHeader:SetFullWidth(true)
                        itemHeader:SetCallback("OnClick", function()
                            self.expandedItems[session.timestamp .. link] = not isItemExpanded
                            self:BuildAccordion(container, category)
                        end)
                        itemHeader:SetCallback("OnEnter", function(widget)
                            GameTooltip:SetOwner(widget.frame, "ANCHOR_TOPRIGHT")
                            local tooltipID = type(item.link) == "string"
                                and tonumber(strmatch(item.link, "item:(%d+)"))
                            if tooltipID and GameTooltip.SetItemByID then
                                GameTooltip:SetItemByID(tooltipID)
                            elseif item.link then
                                GameTooltip:SetHyperlink(item.link)
                            end
                            if itemStat and LootRememberer:GetSettings().showItemTooltipStats == true then
                                GameTooltip:AddLine(" ")
                                GameTooltip:AddLine(format("Ha caido %d %s. Has ganado %d.",
                                    itemStat.drops,
                                    itemStat.drops == 1 and "vez" or "veces",
                                    itemStat.wins), 1, 1, 1, true)
                                local places = {}
                                for name, count in pairs(itemStat.places) do
                                    tinsert(places, { name = name, count = count })
                                end
                                tsort(places, function(a, b) return a.name < b.name end)
                                for _, place in ipairs(places) do
                                    GameTooltip:AddLine(format("   %s x%d", place.name, place.count),
                                        0.8, 0.8, 0.8)
                                end
                            end
                            GameTooltip:Show()
                        end)
                        itemHeader:SetCallback("OnLeave", function()
                            GameTooltip:Hide()
                        end)
                        scroll:AddChild(itemHeader)

                        if isItemExpanded then
                            local rolls = {}
                            for _, r in ipairs(item.rolls) do
                                tinsert(rolls, r)
                            end

                            local PRIO = { ["Need"] = 4, ["Greed"] = 3, ["Disenchant"] = 3, ["Transmog"] = 3, ["Pass"] = 1 }
                            tsort(rolls, function(a, b)
                                local aWin = (a.player == item.winner)
                                local bWin = (b.player == item.winner)
                                if aWin and not bWin then return true end
                                if bWin and not aWin then return false end

                                local aPrio = PRIO[a.type] or 0
                                local bPrio = PRIO[b.type] or 0
                                if aPrio ~= bPrio then return aPrio > bPrio end

                                local valA, valB = a.value or 0, b.value or 0
                                if valA ~= valB then return valA > valB end

                                return a.player < b.player
                            end)

                            if #rolls == 0 then
                                local label = AceGUI:Create("Label")
                                label:SetFontObject(GameFontNormal)
                                if label.label then
                                    label.label:SetFont("Fonts\\ARIALN.TTF", 12)
                                end
                                local noRollsIndent = isFromDayCategory and "                " or "            "
                                label:SetText(noRollsIndent .. "|cffaaaaaaSin rolls registrados.|r")
                                label:SetFullWidth(true)
                                scroll:AddChild(label)
                            end

                            for _, r in ipairs(rolls) do
                                local label = AceGUI:Create("Label")
                                label:SetFontObject(GameFontNormal)
                                if label.label then
                                    label.label:SetFont("Fonts\\ARIALN.TTF", 12)
                                end

                                local pClass = r.info and r.info.class or "UNKNOWN"
                                local pSpec = r.info and r.info.spec or pClass

                                local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[pClass] or { r = 1, g = 1, b = 1 }
                                local hex = format("%02x%02x%02x",
                                    floor((c.r or 1) * 255),
                                    floor((c.g or 1) * 255),
                                    floor((c.b or 1) * 255))

                                local infoStr = ""
                                if pClass ~= "UNKNOWN" then
                                    infoStr = format(" |cff888888(Niv %s %s %s)|r",
                                        tostring(r.info.level or "?"),
                                        FormatRace(r.info.race or ""),
                                        pSpec or FormatClass(pClass))
                                end

                                local iconPaths = {
                                    ["Need"] = "Interface\\Buttons\\UI-GroupLoot-Dice-Up",
                                    ["Greed"] = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
                                    ["Disenchant"] = "Interface\\Buttons\\UI-GroupLoot-DE-Up",
                                    ["Transmog"] = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
                                    ["Pass"] = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",
                                }
                                local iconPath = iconPaths[r.type] or "Interface\\Buttons\\UI-GroupLoot-Pass-Up"

                                local val = r.value or 0
                                local valStr = (val > 0) and (val .. " - ") or ""

                                local text = format("|T%s:16|t %s|cff%s%s|r%s", iconPath, valStr, hex, r.player, infoStr)
                                local rollIndent = isFromDayCategory and "                " or "            "

                                if r.player == item.winner then
                                    text = format("|T%s:16|t |cff00ff00Ganador:|r %s|cff%s%s|r%s", iconPath, valStr, hex, r.player, infoStr)
                                    label:SetFontObject(GameFontNormalLarge)
                                    if label.label then
                                        label.label:SetFont("Fonts\\ARIALN.TTF", 14)
                                    end
                                    rollIndent = isFromDayCategory and "              " or "          "
                                end

                                label:SetText(rollIndent .. text)
                                label:SetFullWidth(true)
                                scroll:AddChild(label)
                            end
                        end
                    end
                end
            end
        end
    end

    for _, session in ipairs(todaySessions) do
        RenderSession(session, false)
    end

    if #todaySessions > 0 and #pastDays > 0 then
        local separator = AceGUI:Create("Heading")
        separator:SetText("")
        separator:SetFullWidth(true)
        scroll:AddChild(separator)
    end

    for _, dayGroup in ipairs(pastDays) do
        local isDayExpanded = self.expandedDays[dayGroup.dayLabel]
        local media = "Interface\\AddOns\\LootRememberer\\Media\\ElvUI\\"
        local dayExpandIcon = isDayExpanded and (media .. "MinusButton") or (media .. "PlusButton")

        local dayHeader = AceGUI:Create("InteractiveLabel")
        dayHeader:SetFontObject(GameFontNormalHuge)
        if dayHeader.label then
            dayHeader.label:SetFont("Fonts\\ARIALN.TTF", 18)
        end
        dayHeader:SetText(format("|T%s:16|t |cff00ccff%s|r |cffaaaaaa(%d sesiones)|r",
            dayExpandIcon, dayGroup.dayLabel, #dayGroup.sessions))
        dayHeader:SetFullWidth(true)
        dayHeader:SetCallback("OnClick", function()
            self.expandedDays[dayGroup.dayLabel] = not isDayExpanded
            self:BuildAccordion(container, category)
        end)
        scroll:AddChild(dayHeader)

        if isDayExpanded then
            for _, session in ipairs(dayGroup.sessions) do
                RenderSession(session, true)
            end
        end
    end

    if oldScroll > 0 then
        C_Timer.After(0, function()
            if scroll.SetScroll then
                scroll:SetScroll(oldScroll)
            end
        end)
    end
end
