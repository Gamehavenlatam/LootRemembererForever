-- Loot Rememberer - port para World of Warcraft: Forever (interfaz 16001, API moderna)
--
-- Recuerda tu eleccion (Necesidad / Codicia / Transmog / Pasar) para cada
-- objeto y la vuelve a aplicar automaticamente en el siguiente roll.
--
-- Este archivo contiene el "pegamento" del addon: base de datos, opciones,
-- icono de minimapa, hooks de los botones de roll, auto-roll y la ventana
-- principal con las pestanas de Registros e Historial.

local addonName = ...

local LibStub = LibStub
local AceGUI = LibStub("AceGUI-3.0")
local C_Item = C_Item
local C_Timer = C_Timer
local GameTooltip = GameTooltip
local DEFAULT_CHAT_FRAME = DEFAULT_CHAT_FRAME
local NUM_CHAT_WINDOWS = NUM_CHAT_WINDOWS
local issecretvalue = issecretvalue

local tinsert = table.insert
local tsort = table.sort
local ceil = math.ceil
local floor = math.floor
local max = math.max
local format = string.format
local strmatch = string.match
local strlower = string.lower
local gsub = string.gsub

-- Valores "secretos" (Forever hereda las restricciones de Midnight): no se
-- pueden comparar, usar como clave ni concatenar. Plain() los convierte en nil.
local function Plain(value)
    if issecretvalue and issecretvalue(value) then
        return nil
    end
    return value
end

local ROLL_PASS = 0
local ROLL_NEED = 1
local ROLL_GREED = 2
local ROLL_DISENCHANT = 3
local ROLL_TRANSMOG = 4

local ROLL_ICONS = {
    [ROLL_PASS] = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",
    [ROLL_NEED] = "Interface\\Buttons\\UI-GroupLoot-Dice-Up",
    [ROLL_GREED] = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
    [ROLL_DISENCHANT] = "Interface\\Buttons\\UI-GroupLoot-DE-Up",
    [ROLL_TRANSMOG] = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
}

local ROLL_NAMES = {
    [ROLL_PASS] = "Pasar",
    [ROLL_NEED] = "Necesidad",
    [ROLL_GREED] = "Codicia",
    [ROLL_DISENCHANT] = "Desencantar",
    [ROLL_TRANSMOG] = "Transmog",
}

local ROLL_OPTIONS = {
    [ROLL_NEED] = "Necesidad",
    [ROLL_GREED] = "Codicia",
    [ROLL_PASS] = "Pasar",
    [ROLL_DISENCHANT] = "Desencantar",
    [ROLL_TRANSMOG] = "Transmog",
}

local ROLL_OPTION_ORDER = {
    ROLL_NEED,
    ROLL_GREED,
    ROLL_PASS,
    ROLL_DISENCHANT,
    ROLL_TRANSMOG,
}

-- AceGUI Dropdown espera un mapa { valor = texto } y un orden opcional.
-- Acepta tambien listas del tipo { { text = ..., value = ... }, ... }.
local function NormalizeDropdownList(items)
    local map, order = {}, {}
    if type(items) ~= "table" then
        return map, order
    end

    if type(items[1]) == "table" then
        for _, entry in ipairs(items) do
            local value = entry.value
            if value == nil then
                value = entry.text
            end
            if value ~= nil then
                local text = entry.text
                if text == nil then
                    text = tostring(value)
                elseif type(text) ~= "string" and type(text) ~= "number" then
                    text = tostring(text)
                end
                map[value] = text
                tinsert(order, value)
            end
        end
        return map, order
    end

    local keys = {}
    for key in pairs(items) do
        tinsert(keys, key)
    end
    tsort(keys, function(a, b)
        if type(a) == type(b) then
            if type(a) == "number" then
                return a < b
            end
            return tostring(a) < tostring(b)
        end
        return type(a) == "number"
    end)
    for _, key in ipairs(keys) do
        local value = items[key]
        if type(value) ~= "string" and type(value) ~= "number" then
            value = tostring(value or key)
        end
        map[key] = value
        tinsert(order, key)
    end

    return map, order
end

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local DB_DEFAULTS = {
    profile = {
        records = {},
        history = {
            dungeons = {},
            raids = {},
            world = {},
        },
        settings = {
            enableHistory = true,
            historyAutoClearValue = 30,
            historyAutoClearUnit = "Days",
            showItemTooltipStats = false,
            historyQualityFilter = {
                [2] = true,
                [3] = true,
                [4] = true,
                [5] = true,
                [6] = true,
            },

            rollsWindowShown = false,
            rollsWindowLocked = false,
            rollsWindowCollapsed = false,
            rollsWindowSkin = "Modern",
            rollsWindowScale = 1,
            rollsWindowWidth = 330,
            rollsWindowHeight = 400,
            rollsWindowFadeOutEnabled = false,
            rollsWindowFadeOutSec = 120,
            liveRollsEnabled = true,
            liveRollsHoldSec = 6,
            rollsQualityFilter = {
                [2] = true,
                [3] = true,
                [4] = true,
                [5] = true,
                [6] = true,
            },
        },
    },
    global = {
        perCharacter = false,
        minimap = { hide = false },
        chatFrameName = "ChatFrame1",
    },
}

LootRememberer = LibStub("AceAddon-3.0"):NewAddon("LootRememberer", "AceConsole-3.0", "AceEvent-3.0", "AceHook-3.0")

-- ---------------------------------------------------------------------------
-- Helpers de objetos (API moderna: C_Item, sin GetItemInfo global)
-- ---------------------------------------------------------------------------

local function ItemIDFromLink(link)
    if type(link) ~= "string" then
        return nil
    end
    return tonumber(strmatch(link, "item:(%d+)"))
end

function LootRememberer:GetItemID(ref)
    if type(ref) == "number" then
        return ref
    end
    return ItemIDFromLink(ref)
end

function LootRememberer:GetItemIcon(itemID)
    if not itemID then
        return FALLBACK_ICON
    end
    local icon
    if C_Item.GetItemIconByID then
        icon = C_Item.GetItemIconByID(itemID)
    end
    if not icon then
        icon = select(5, C_Item.GetItemInfoInstant(itemID))
    end
    return icon or FALLBACK_ICON
end

-- name, quality, itemLevel, icon
function LootRememberer:GetItemDetails(itemID)
    if not itemID then
        return nil
    end

    local name, _, quality, itemLevel
    if C_Item.GetItemInfo then
        name, _, quality, itemLevel = C_Item.GetItemInfo(itemID)
    end
    if not name and C_Item.GetItemNameByID then
        name = C_Item.GetItemNameByID(itemID)
    end
    if not name and C_Item.RequestLoadItemDataByID then
        if not self.requestedItems[itemID] then
            self.requestedItems[itemID] = true
            C_Item.RequestLoadItemDataByID(itemID)
        end
    end

    return name, quality or 1, itemLevel or 0, self:GetItemIcon(itemID)
end

function LootRememberer:GetItemQualityColor(quality)
    local r, g, b
    if C_Item.GetItemQualityColor then
        r, g, b = C_Item.GetItemQualityColor(quality or 1)
    end
    if not r then
        local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality or 1]
        if c then
            r, g, b = c.r, c.g, c.b
        end
    end
    return r or 1, g or 1, b or 1
end

function LootRememberer:GetItemLink(itemID, fallback)
    if type(fallback) == "string" and strmatch(fallback, "item:%d+") then
        return fallback
    end
    return "item:" .. tostring(itemID)
end

-- ---------------------------------------------------------------------------
-- Base de datos
-- ---------------------------------------------------------------------------

function LootRememberer:GetCharacterProfileKey()
    local name = Plain(UnitName("player")) or "Character"
    local realm = Plain(GetRealmName()) or "Realm"
    return name .. " - " .. realm
end

function LootRememberer:ApplyProfileFromSettings()
    if self.db.global.perCharacter then
        self.db:SetProfile(self:GetCharacterProfileKey())
    else
        self.db:SetProfile("Global")
    end
    self:GetRecords()
    self:GetSettings()
    self:GetHistory()
    self:MigrateOldRecords()
end

-- Migra registros antiguos guardados por enlace/al estilo "item:123".
function LootRememberer:MigrateOldRecords()
    local profile = self.db.profile
    local records = self:GetRecords()

    for key, value in pairs(profile) do
        if type(key) == "string" and key ~= "records" and key ~= "settings" and key ~= "history" then
            local itemID = ItemIDFromLink(key) or tonumber(key)
            if itemID and type(value) == "table" then
                if not records[itemID] then
                    records[itemID] = value
                end
                profile[key] = nil
            end
        end
    end

    -- Registros viejos con la clave "item:123" dentro de records.
    for key, value in pairs(records) do
        if type(key) == "string" then
            local itemID = ItemIDFromLink(key) or tonumber(key)
            if itemID and type(value) == "table" then
                if not records[itemID] then
                    records[itemID] = value
                end
                records[key] = nil
            end
        end
    end
end

function LootRememberer:GetRecords()
    local profile = self.db.profile
    if not profile.records then
        profile.records = {}
    end
    return profile.records
end

function LootRememberer:GetRecord(itemID)
    return self:GetRecords()[itemID]
end

function LootRememberer:GetSettings()
    if not self.db.profile.settings then
        self.db.profile.settings = {}
    end
    return self.db.profile.settings
end

function LootRememberer:GetHistory()
    local profile = self.db.profile
    if not profile.history then
        profile.history = {}
    end
    local history = profile.history
    history.dungeons = history.dungeons or {}
    history.raids = history.raids or {}
    history.world = history.world or {}
    history.manastorm = nil
    return history
end

function LootRememberer:OnInitialize()
    self.db = LibStub("AceDB-3.0"):New("LootRemembererDB", DB_DEFAULTS, true)
    self:ApplyProfileFromSettings()

    self.hookedButtons = {}
    self.autoRolled = {}
    self.requestedItems = {}
    self.itemRefreshQueued = false

    self:InitOptions()
    self:InitMinimapIcon()
end

-- ---------------------------------------------------------------------------
-- Chat / mensajes
-- ---------------------------------------------------------------------------

function LootRememberer:GetChatFrameOptions()
    local options = {}
    local count = NUM_CHAT_WINDOWS or 10
    for i = 1, count do
        local frame = _G["ChatFrame" .. i]
        if frame and frame:IsShown() then
            local name = GetChatWindowInfo(i)
            if not name or name == "" then
                name = "Chat Frame " .. i
            end
            options["ChatFrame" .. i] = name
        end
    end
    return options
end

function LootRememberer:GetChatFrame()
    local frame = _G[self.db.global.chatFrameName]
    if not frame or not frame:IsShown() then
        frame = DEFAULT_CHAT_FRAME
    end
    return frame
end

function LootRememberer:PrintToChat(message)
    local frame = self:GetChatFrame()
    if frame and frame.AddMessage then
        frame:AddMessage("|cff33ff99Loot Rememberer:|r " .. message)
    end
end

-- ---------------------------------------------------------------------------
-- Opciones (AceConfig)
-- ---------------------------------------------------------------------------

function LootRememberer:InitOptions()
    local options = {
        type = "group",
        name = "Loot Rememberer",
        args = {
            perCharacter = {
                type = "toggle",
                order = 1,
                name = "Configuracion y lista por personaje",
                desc = "Si esta activado, cada personaje tiene su propia lista de decisiones. Si esta desactivado, la lista se comparte entre todos los personajes de la cuenta.",
                width = "full",
                get = function() return self.db.global.perCharacter end,
                set = function(_, value)
                    self.db.global.perCharacter = value
                    self:ApplyProfileFromSettings()
                    self:GUIRefreshPagination()
                end,
            },
            minimapIcon = {
                type = "toggle",
                order = 2,
                name = "Mostrar boton de minimapa",
                desc = "Muestra u oculta el boton de Loot Rememberer en el minimapa.",
                width = "full",
                get = function() return not self.db.global.minimap.hide end,
                set = function(_, value)
                    self.db.global.minimap.hide = not value
                    if value then
                        LibStub("LibDBIcon-1.0"):Show("LootRememberer")
                    else
                        LibStub("LibDBIcon-1.0"):Hide("LootRememberer")
                    end
                end,
            },
            openList = {
                type = "execute",
                order = 3,
                name = "Abrir ventana de registros",
                desc = "Abre la ventana principal de Loot Rememberer.",
                func = function() self:ShowRecords() end,
            },
            openRolls = {
                type = "execute",
                order = 4,
                name = "Abrir ventana de rolls",
                desc = "Abre la ventana que muestra los rolls de la sesion actual.",
                func = function() self:ToggleRollsWindow() end,
            },
            chatFrame = {
                type = "select",
                order = 5,
                name = "Ventana de chat para los mensajes",
                desc = "Elige a que ventana de chat se envian los mensajes del addon.",
                width = "full",
                values = function() return self:GetChatFrameOptions() end,
                get = function() return self.db.global.chatFrameName end,
                set = function(_, value)
                    self.db.global.chatFrameName = value
                    self:PrintToChat("Los mensajes ahora se mostraran en esta ventana.")
                end,
            },
            historyGroup = {
                type = "group",
                order = 10,
                name = "Historial",
                inline = true,
                args = {
                    enableHistory = {
                        type = "toggle",
                        order = 1,
                        name = "Guardar historial de rolls",
                        desc = "Guarda las sesiones de mazmorras, bandas y mundo con sus rolls.",
                        width = "full",
                        get = function() return self:GetSettings().enableHistory ~= false end,
                        set = function(_, value)
                            self:GetSettings().enableHistory = value
                        end,
                    },
                    autoClearValue = {
                        type = "range",
                        order = 2,
                        name = "Borrar historial antiguo cada",
                        min = 1,
                        max = 365,
                        step = 1,
                        get = function() return self:GetSettings().historyAutoClearValue or 30 end,
                        set = function(_, value)
                            self:GetSettings().historyAutoClearValue = value
                        end,
                    },
                    autoClearUnit = {
                        type = "select",
                        order = 3,
                        name = "Unidad",
                        values = { Days = "Dias", Weeks = "Semanas", Months = "Meses" },
                        get = function() return self:GetSettings().historyAutoClearUnit or "Days" end,
                        set = function(_, value)
                            self:GetSettings().historyAutoClearUnit = value
                        end,
                    },
                    clearHistory = {
                        type = "execute",
                        order = 4,
                        name = "Borrar historial",
                        confirm = function() return "Seguro que quieres borrar todo el historial?" end,
                        func = function() self.History:ClearAll() end,
                    },
                    tooltipStats = {
                        type = "toggle",
                        order = 5,
                        name = "Mostrar detalles en el tooltip",
                        desc = "Al pasar el raton por un objeto del historial, muestra cuantas veces ha caido, cuantas has ganado y en que sitios.",
                        width = "full",
                        get = function() return self:GetSettings().showItemTooltipStats == true end,
                        set = function(_, value)
                            self:GetSettings().showItemTooltipStats = value
                            self:GUIMarkCacheDirty()
                        end,
                    },
                },
            },
            rollsGroup = {
                type = "group",
                order = 20,
                name = "Ventana de rolls",
                inline = true,
                args = {
                    showRolls = {
                        type = "toggle",
                        order = 1,
                        name = "Mostrar ventana de rolls",
                        width = "full",
                        get = function() return self:GetSettings().rollsWindowShown and true or false end,
                        set = function(_, value)
                            local settings = self:GetSettings()
                            settings.rollsWindowShown = value
                            if LootRemembererRollsFrame then
                                if value then
                                    LootRemembererRollsFrame:Show()
                                else
                                    LootRemembererRollsFrame:Hide()
                                end
                            end
                        end,
                    },
                    locked = {
                        type = "toggle",
                        order = 2,
                        name = "Bloquear ventana",
                        width = "full",
                        get = function() return self:GetSettings().rollsWindowLocked and true or false end,
                        set = function(_, value)
                            self:GetSettings().rollsWindowLocked = value
                            if LootRemembererRollsFrame and LootRemembererRollsFrame.UpdateLockIcon then
                                LootRemembererRollsFrame.UpdateLockIcon()
                            end
                        end,
                    },
                    skin = {
                        type = "select",
                        order = 3,
                        name = "Estilo",
                        values = { Modern = "Moderno", Classic = "Clasico" },
                        get = function() return self:GetSettings().rollsWindowSkin or "Modern" end,
                        set = function(_, value)
                            self:GetSettings().rollsWindowSkin = value
                            self:ApplyRollsWindowSkin()
                        end,
                    },
                    fadeOut = {
                        type = "toggle",
                        order = 4,
                        name = "Ocultar rolls antiguos",
                        width = "full",
                        get = function() return self:GetSettings().rollsWindowFadeOutEnabled and true or false end,
                        set = function(_, value)
                            self:GetSettings().rollsWindowFadeOutEnabled = value
                            if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
                                LootRemembererRollsFrame:UpdateList()
                            end
                        end,
                    },
                    fadeOutSec = {
                        type = "range",
                        order = 5,
                        name = "Ocultar tras (segundos)",
                        min = 10,
                        max = 600,
                        step = 5,
                        get = function() return self:GetSettings().rollsWindowFadeOutSec or 120 end,
                        set = function(_, value)
                            self:GetSettings().rollsWindowFadeOutSec = value
                        end,
                    },
                },
            },
            recordsGroup = {
                type = "group",
                order = 30,
                name = "Registros",
                inline = true,
                args = {
                    clearRecords = {
                        type = "execute",
                        order = 1,
                        name = "Borrar todos los registros",
                        confirm = function() return "Seguro que quieres borrar todas las decisiones guardadas?" end,
                        func = function()
                            wipe(self:GetRecords())
                            self:GUIRefreshPagination()
                            self:PrintToChat("Todos los registros han sido borrados.")
                        end,
                    },
                },
            },
        },
    }

    LibStub("AceConfig-3.0"):RegisterOptionsTable("LootRememberer", options)
    self.optionsFrame = LibStub("AceConfigDialog-3.0"):AddToBlizOptions("LootRememberer", "Loot Rememberer")
end

-- ---------------------------------------------------------------------------
-- Icono de minimapa
-- ---------------------------------------------------------------------------

function LootRememberer:InitMinimapIcon()
    local ldb = LibStub("LibDataBroker-1.1"):NewDataObject("LootRememberer", {
        type = "launcher",
        text = "Loot Rememberer",
        icon = "Interface\\Icons\\INV_Misc_Bag_10_Blue",
        OnClick = function(_, button)
            if button == "RightButton" then
                self:ShowRecords()
                self:SelectTab("options")
            elseif self.guiContainer and self.guiContainer:IsVisible() then
                self.guiContainer:Hide()
            else
                self:ShowRecords()
            end
        end,
        OnTooltipShow = function(tooltip)
            tooltip:AddLine("Loot Rememberer")
            tooltip:AddLine("Click izquierdo: abrir registros")
            tooltip:AddLine("Click derecho: abrir configuracion")
        end,
    })

    LibStub("LibDBIcon-1.0"):Register("LootRememberer", ldb, self.db.global.minimap)
end

-- ---------------------------------------------------------------------------
-- Ciclo de vida
-- ---------------------------------------------------------------------------

local stockUIHooked = false

function LootRememberer:OnEnable()
    self:RegisterEvent("START_LOOT_ROLL", "OnStartLootRoll")
    self:RegisterEvent("ITEM_DATA_LOAD_RESULT", "OnItemDataLoadResult")
    self:RegisterEvent("PLAYER_ENTERING_WORLD", "CheckStockUI")

    self:RegisterChatCommand("lootrememberer", "SlashProcessor")
    self:RegisterChatCommand("lr", "SlashProcessor")

    self:GUIPrepare()
    self:CheckStockUI()

    if self.History and self.History.Initialize then
        self.History:Initialize()
    end
    if self.InitRollsWindow then
        self:InitRollsWindow()
    end
    if self.LiveRolls then
        self.LiveRolls:Initialize()
    end
end

function LootRememberer:OnDisable()
    self:UnregisterAllEvents()
    if self.History and self.History.UnregisterAllEvents then
        self.History:UnregisterAllEvents()
    end
    self:UnhookAll()

    self.hookedButtons = {}
    stockUIHooked = false

    if self.guiContainer then
        self.guiContainer:Hide()
    end
    if LootRemembererRollsFrame then
        LootRemembererRollsFrame:Hide()
    end
    if self.LiveRolls then
        self.LiveRolls:Shutdown()
    end
end

function LootRememberer:OnItemDataLoadResult(_, itemID, success)
    if success == false or success == 0 or success == nil then
        return
    end
    if self.itemRefreshQueued then
        return
    end
    self.itemRefreshQueued = true
    C_Timer.After(0.2, function()
        self.itemRefreshQueued = false
        if self.guiContainer and self.guiContainer:IsVisible() then
            self:GUIRefreshPagination()
        end
        if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
            LootRemembererRollsFrame:UpdateList()
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Hooks de los botones de roll (UI del juego)
-- ---------------------------------------------------------------------------

local BUTTON_SPECS = {
    { key = "PassButton", rollMode = ROLL_PASS },
    { key = "NeedButton", rollMode = ROLL_NEED },
    { key = "GreedButton", rollMode = ROLL_GREED },
    { key = "TransmogButton", rollMode = ROLL_TRANSMOG },
}

function LootRememberer:CheckStockUI(attempt)
    if stockUIHooked then
        return
    end
    if not _G["GroupLootFrame1"] then
        if type(attempt) ~= "number" then
            attempt = 0
        end
        if attempt < 60 then
            C_Timer.After(0.5, function()
                self:CheckStockUI(attempt + 1)
            end)
        end
        return
    end

    stockUIHooked = true
    for index = 1, 4 do
        local lootFrame = _G["GroupLootFrame" .. index]
        local container = lootFrame and lootFrame.LootButtonContainer
        if container then
            for _, spec in ipairs(BUTTON_SPECS) do
                local button = container[spec.key]
                self:HookInto(button, lootFrame, spec.rollMode)
            end
        end
    end
end

function LootRememberer:HookInto(button, lootFrame, rollMode)
    if not button or self.hookedButtons[button] then
        return
    end
    self.hookedButtons[button] = true

    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    self:RawHookScript(button, "OnClick", function(clickedButton, mouseButton)
        local original = LootRememberer.hooks[button] and LootRememberer.hooks[button].OnClick

        if mouseButton ~= "RightButton" then
            if original then
                original(clickedButton, mouseButton)
            end
            return
        end

        local rollID = lootFrame.rollID
        if not rollID then
            return
        end

        if self:RecordLootRoll(rollID, rollMode) then
            RollOnLoot(rollID, rollMode)
        elseif original then
            original(clickedButton, mouseButton)
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Guardar / aplicar decisiones
-- ---------------------------------------------------------------------------

function LootRememberer:RecordLootRoll(rollID, rollMode)
    local itemLink = Plain(GetLootRollItemLink(rollID))
    local itemID = ItemIDFromLink(itemLink)

    if not itemID then
        return false
    end

    local _, rollName, itemCount = GetLootRollItemInfo(rollID)
    itemCount = Plain(itemCount) or 1

    local _, _, itemLevel = self:GetItemDetails(itemID)

    local records = self:GetRecords()
    local record = records[itemID]

    if record == nil then
        record = { itemCount, max(1, itemLevel or 1), rollMode }
    else
        record[1] = max(record[1] or 1, itemCount)
        record[2] = max(record[2] or 1, itemLevel or 1)
        record[3] = rollMode
    end

    record.link = itemLink
    record.name = Plain(rollName) or record.name

    records[itemID] = record

    local displayName = record.name or ("objeto " .. itemID)
    self:PrintToChat("[" .. displayName .. "] -> " .. (ROLL_NAMES[rollMode] or "?") .. " (guardado)")

    self:GUIRefreshPagination()
    return true
end

function LootRememberer:DeleteRecordedLootRoll(itemID)
    if not itemID then
        return
    end
    self:GetRecords()[itemID] = nil
    self:GUIRefreshPagination()
end

-- Agrega (o modifica) un registro escribiendo el ID del objeto a mano.
function LootRememberer:AddManualRecord(itemID, rollMode)
    itemID = tonumber(itemID)
    if not itemID or itemID <= 0 then
        return
    end
    rollMode = rollMode or ROLL_NEED

    local records = self:GetRecords()
    local record = records[itemID]

    local name, _, itemLevel = self:GetItemDetails(itemID)

    if record == nil then
        record = { 1, max(1, itemLevel or 1), rollMode }
        records[itemID] = record
    else
        record[2] = max(record[2] or 1, itemLevel or 1)
        record[3] = rollMode
    end

    record.name = name or record.name
    record.link = self:GetItemLink(itemID, record.link)

    local displayName = name or ("objeto " .. itemID)
    self:PrintToChat("[" .. displayName .. "] -> " .. (ROLL_NAMES[rollMode] or "?") .. " (agregado a mano)")

    self:GUIRefreshPagination()
end

local function NormalizeRollMode(recordedMode, canNeed, canGreed, canDisenchant, canTransmog)
    if recordedMode == ROLL_PASS then
        return ROLL_PASS
    elseif recordedMode == ROLL_NEED then
        if canNeed then return ROLL_NEED end
        if canGreed and not canTransmog then return ROLL_GREED end
        if canTransmog then return ROLL_TRANSMOG end
        if canGreed then return ROLL_GREED end
        return nil
    elseif recordedMode == ROLL_TRANSMOG then
        if canTransmog then return ROLL_TRANSMOG end
        if canGreed then return ROLL_GREED end
        return nil
    elseif recordedMode == ROLL_DISENCHANT then
        if canDisenchant then return ROLL_DISENCHANT end
        if canGreed and not canTransmog then return ROLL_GREED end
        if canTransmog then return ROLL_TRANSMOG end
        return nil
    elseif recordedMode == ROLL_GREED then
        if canGreed and not canTransmog then return ROLL_GREED end
        if canTransmog then return ROLL_TRANSMOG end
        if canGreed then return ROLL_GREED end
        return nil
    end
    return recordedMode
end

function LootRememberer:OnStartLootRoll(_, rollID)
    if not rollID then
        return
    end

    if self.autoRolled[rollID] then
        return
    end

    local attempt = 0
    local function TryAutoRoll()
        if self.autoRolled[rollID] then
            return
        end

        local itemLink = Plain(GetLootRollItemLink(rollID))
        local itemID = ItemIDFromLink(itemLink)

        if not itemID then
            attempt = attempt + 1
            if attempt <= 20 then
                C_Timer.After(0.05, TryAutoRoll)
            end
            return
        end

        local record = self:GetRecord(itemID)
        if not record then
            return
        end

        local timeLeft = Plain(GetLootRollTimeLeft(rollID))
        if timeLeft and timeLeft <= 0 then
            return
        end

        local _, rollName, itemCount, _, _, canNeed, canGreed, canDisenchant,
            _, _, _, _, canTransmog = GetLootRollItemInfo(rollID)

        itemCount = Plain(itemCount) or 1

        -- No volver a rollear si el objeto ha cambiado (mas cantidad o mas nivel).
        local recordedItemCount = record[1] or 1
        local recordedItemLevel = record[2] or 0
        local _, _, itemLevel = self:GetItemDetails(itemID)
        itemLevel = itemLevel or 0

        if itemCount > recordedItemCount then
            return
        end
        if recordedItemLevel > 1 and itemLevel > recordedItemLevel then
            return
        end

        local recordedMode = record[3]
        local rollMode = NormalizeRollMode(recordedMode,
            Plain(canNeed), Plain(canGreed), Plain(canDisenchant), Plain(canTransmog))

        if not rollMode then
            self:PrintToChat("[" .. (record.name or ("objeto " .. itemID)) ..
                "] no se puede aplicar automaticamente (" .. (ROLL_NAMES[recordedMode] or "?") .. ").")
            return
        end

        self.autoRolled[rollID] = true
        RollOnLoot(rollID, rollMode)

        local displayName = Plain(rollName) or record.name or ("objeto " .. itemID)
        self:PrintToChat("[" .. displayName .. "] -> " .. (ROLL_NAMES[rollMode] or "?") .. " (automatico)")
    end

    C_Timer.After(0, TryAutoRoll)
end

-- ---------------------------------------------------------------------------
-- Comandos
-- ---------------------------------------------------------------------------

function LootRememberer:ToggleRecordsWindow()
    if not self.guiContainer then
        return
    end
    if self.guiContainer:IsVisible() then
        self.guiContainer:Hide()
    else
        self.guiContainer:Show()
    end
end

function LootRememberer:ShowRecords()
    if self.guiContainer then
        self.guiContainer:Show()
        self:SelectTab("records")
    end
end

function LootRememberer:ToggleRollsWindow()
    if not LootRemembererRollsFrame then
        return
    end
    if LootRemembererRollsFrame:IsShown() then
        LootRemembererRollsFrame:Hide()
    else
        LootRemembererRollsFrame:Show()
    end
end

function LootRememberer:SlashProcessor(input)
    input = input and strlower(strtrim(input)) or ""

    if input == "config" or input == "opciones" then
        self:ShowRecords()
        self:SelectTab("options")
        return
    end
    if input == "rolls" then
        self:ToggleRollsWindow()
        return
    end
    if input == "history" or input == "historial" then
        self:ShowRecords()
        self:SelectTab("history")
        return
    end
    if input == "live" or input == "envivo" then
        local newValue = self:GetSettings().liveRollsEnabled == false
        if self.LiveRolls then
            self.LiveRolls:SetEnabled(newValue)
        end
        self:PrintToChat(newValue and "Ventana de roll en vivo activada." or "Ventana de roll en vivo desactivada.")
        return
    end

    self:ToggleRecordsWindow()
end

-- ---------------------------------------------------------------------------
-- Ventana principal con pestanas
-- ---------------------------------------------------------------------------

function LootRememberer:GUIPrepare()
    if self.guiContainer then
        return
    end

    self.guiState = {
        filter = "",
        page = 1,
        lastPage = 1,
        total = 0,
        selectedTab = "records",
    }

    local window = AceGUI:Create("Frame")
    self.guiContainer = window
    window:SetTitle("Loot Rememberer")
    window:SetStatusText("Desplegable: cambiar decision. X: borrar registro")
    window:SetLayout("Fill")
    window:SetWidth(660)
    window:SetHeight(540)
    window:SetAutoAdjustHeight(false)
    window:EnableResize(true)
    window:Hide()
    window:SetCallback("OnClose", function(widget)
        widget:Hide()
    end)
    window:SetCallback("OnShow", function()
        self:GUIRefreshPagination()
    end)

    local tabs = AceGUI:Create("TabGroup")
    self.mainTabs = tabs
    tabs:SetFullWidth(true)
    tabs:SetFullHeight(true)
    tabs:SetLayout("Fill")
    tabs:SetTabs({
        { text = "Registros", value = "records" },
        { text = "Historial", value = "history" },
        { text = "Opciones", value = "options" },
    })
    tabs:SetCallback("OnGroupSelected", function(container, _, group)
        self.guiState.selectedTab = group
        container:ReleaseChildren()

        -- Al salir de Registros, AceGUI libera las filas: hay que olvidarlas
        -- para no tocar widgets reciclados desde los refrescos diferidos.
        self.recordRows = nil
        self.recordList = nil
        self.pageLabel = nil
        self.searchInput = nil
        self.manualIDInput = nil
        self.manualModeSelect = nil

        -- Al salir de Historial su contenedor tambien queda liberado.
        if group ~= "history" and self.History then
            self.History.currentContainer = nil
            self.History.accordionGroup = nil
        end

        if group == "history" then
            if self.History and self.History.BuildUI then
                self.History:BuildUI(container)
            end
        elseif group == "options" then
            self:GUIBuildOptionsTab(container)
        else
            self:GUIBuildRecordsTab(container)
        end
    end)
    window:AddChild(tabs)
    tabs:SelectTab("records")
end

function LootRememberer:SelectTab(value)
    if not self.mainTabs then
        return
    end

    local group = value
    if value == 1 then
        group = "records"
    elseif value == 2 then
        group = "history"
    elseif value == 3 then
        group = "options"
    end

    self.mainTabs:SelectTab(group or "records")
end

function LootRememberer:GUIBuildRecordsTab(container)
    container:SetLayout("List")

    local toolbar = AceGUI:Create("SimpleGroup")
    toolbar:SetFullWidth(true)
    toolbar:SetLayout("Flow")
    toolbar:SetHeight(40)

    local searchInput = AceGUI:Create("EditBox")
    searchInput:SetLabel("Filtrar:")
    searchInput:SetWidth(210)
    searchInput:SetText(self.guiState.filter)
    searchInput:SetCallback("OnEnterPressed", function(_, _, text)
        self:SetFilter(text)
    end)
    toolbar:AddChild(searchInput)
    self.searchInput = searchInput

    local spacer = AceGUI:Create("SimpleGroup")
    spacer:SetWidth(10)
    spacer:SetLayout("Flow")
    toolbar:AddChild(spacer)

    local firstButton = AceGUI:Create("Button")
    firstButton:SetText("<<")
    firstButton:SetWidth(42)
    firstButton:SetCallback("OnClick", function() self:GUIChangeToPage(1) end)
    toolbar:AddChild(firstButton)

    local previousButton = AceGUI:Create("Button")
    previousButton:SetText("<")
    previousButton:SetWidth(42)
    previousButton:SetCallback("OnClick", function() self:GUIChangeToPage(self.guiState.page - 1) end)
    toolbar:AddChild(previousButton)

    local spacer2 = AceGUI:Create("SimpleGroup")
    spacer2:SetWidth(8)
    spacer2:SetLayout("Flow")
    toolbar:AddChild(spacer2)

    self.pageLabel = AceGUI:Create("Label")
    self.pageLabel:SetText("1 / 1")
    self.pageLabel:SetWidth(56)
    toolbar:AddChild(self.pageLabel)

    local nextButton = AceGUI:Create("Button")
    nextButton:SetText(">")
    nextButton:SetWidth(42)
    nextButton:SetCallback("OnClick", function() self:GUIChangeToPage(self.guiState.page + 1) end)
    toolbar:AddChild(nextButton)

    local lastButton = AceGUI:Create("Button")
    lastButton:SetText(">>")
    lastButton:SetWidth(42)
    lastButton:SetCallback("OnClick", function() self:GUIChangeToPage(self.guiState.lastPage) end)
    toolbar:AddChild(lastButton)

    container:AddChild(toolbar)

    -- Agregar un registro manualmente por ID de objeto
    local addGroup = AceGUI:Create("SimpleGroup")
    addGroup:SetFullWidth(true)
    addGroup:SetLayout("Flow")
    addGroup:SetHeight(40)

    local idInput = AceGUI:Create("EditBox")
    idInput:SetLabel("ID de objeto:")
    idInput:SetWidth(140)
    addGroup:AddChild(idInput)
    self.manualIDInput = idInput

    local modeSelect = AceGUI:Create("Dropdown")
    modeSelect:SetLabel("Decision:")
    modeSelect:SetWidth(150)
    modeSelect:SetList(ROLL_OPTIONS, ROLL_OPTION_ORDER)
    modeSelect:SetValue(ROLL_NEED)
    addGroup:AddChild(modeSelect)
    self.manualModeSelect = modeSelect

    local addButton = AceGUI:Create("Button")
    addButton:SetText("Anadir")
    addButton:SetWidth(90)

    local function DoAddManual()
        local itemID = tonumber(strtrim(idInput:GetText() or ""))
        if not itemID or itemID <= 0 then
            self:PrintToChat("ID de objeto no valido.")
            return
        end
        self:AddManualRecord(itemID, modeSelect:GetValue() or ROLL_NEED)
        idInput:SetText("")
    end

    idInput:SetCallback("OnEnterPressed", DoAddManual)
    addButton:SetCallback("OnClick", DoAddManual)
    addGroup:AddChild(addButton)

    container:AddChild(addGroup)

    local list = AceGUI:Create("SimpleGroup")
    list:SetFullWidth(true)
    list:SetLayout("List")
    container:AddChild(list)
    self.recordList = list

    self.recordRows = {}
    for i = 1, 10 do
        local row = AceGUI:Create("SimpleGroup")
        row:SetHeight(30)
        row:SetFullWidth(true)
        row:SetAutoAdjustHeight(false)
        row:SetLayout("Flow")

        local icon = AceGUI:Create("Icon")
        icon:SetWidth(20)
        icon:SetHeight(20)
        icon:SetImageSize(18, 18)
        row:AddChild(icon)

        local countLabel = AceGUI:Create("Label")
        countLabel:SetWidth(30)
        row:AddChild(countLabel)

        local itemLabel = AceGUI:Create("InteractiveLabel")
        itemLabel:SetWidth(388)
        row:AddChild(itemLabel)

        local modeDropdown = AceGUI:Create("Dropdown")
        modeDropdown:SetWidth(120)
        modeDropdown:SetList(ROLL_OPTIONS, ROLL_OPTION_ORDER)
        row:AddChild(modeDropdown)

        local deleteButton = AceGUI:Create("Button")
        deleteButton:SetText("X")
        deleteButton:SetWidth(22)
        row:AddChild(deleteButton)

        row.icon = icon
        row.countLabel = countLabel
        row.itemLabel = itemLabel
        row.modeDropdown = modeDropdown
        row.deleteButton = deleteButton
        row.itemID = nil

        list:AddChild(row)
        self.recordRows[i] = row
    end

    self:GUIRefreshPagination()
end

-- ---------------------------------------------------------------------------
-- Pestana de opciones (ajustes rapidos dentro de la ventana)
-- ---------------------------------------------------------------------------

local function RegisterConfirmDialog(key, text, onAccept)
    StaticPopupDialogs[key] = {
        text = text,
        button1 = "Si",
        button2 = "No",
        OnAccept = onAccept,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
end

function LootRememberer:AddOptionCheckBox(parent, label, desc, getter, setter)
    local checkbox = AceGUI:Create("CheckBox")
    checkbox:SetLabel(label)
    if desc then
        checkbox:SetDescription(desc)
    end
    checkbox:SetFullWidth(true)
    checkbox:SetValue(getter() and true or false)
    checkbox:SetCallback("OnValueChanged", function(_, _, value)
        setter(value and true or false)
    end)
    parent:AddChild(checkbox)
    return checkbox
end

function LootRememberer:AddOptionSlider(parent, label, minValue, maxValue, step, getter, setter)
    local slider = AceGUI:Create("Slider")
    slider:SetLabel(label)
    slider:SetSliderValues(minValue, maxValue, step)
    slider:SetValue(getter())
    slider:SetFullWidth(true)
    slider:SetCallback("OnValueChanged", function(_, _, value)
        setter(value)
    end)
    parent:AddChild(slider)
    return slider
end

function LootRememberer:AddOptionDropdown(parent, label, items, getter, setter)
    local dropdown = AceGUI:Create("Dropdown")
    dropdown:SetLabel(label)
    local listMap, listOrder = NormalizeDropdownList(items)
    dropdown:SetList(listMap, listOrder)
    dropdown:SetValue(getter())
    dropdown:SetFullWidth(true)
    dropdown:SetCallback("OnValueChanged", function(_, _, value)
        setter(value)
    end)
    parent:AddChild(dropdown)
    return dropdown
end

function LootRememberer:GUIBuildOptionsTab(container)
    container:SetLayout("Fill")

    local scroll = AceGUI:Create("ScrollFrame")
    scroll:SetLayout("List")
    scroll:SetFullWidth(true)
    scroll:SetFullHeight(true)
    container:AddChild(scroll)

    -- No guardar la tabla en una variable: al alternar entre perfil por
    -- personaje y global, esa tabla deja de ser la activa.
    local function Settings()
        return self:GetSettings()
    end

    local function AddHeading(text)
        local heading = AceGUI:Create("Heading")
        heading:SetText(text)
        heading:SetFullWidth(true)
        scroll:AddChild(heading)
    end

    local function AddButton(text, onClick, width)
        local button = AceGUI:Create("Button")
        button:SetText(text)
        button:SetWidth(width or 220)
        button:SetCallback("OnClick", onClick)
        scroll:AddChild(button)
        return button
    end

    -- General
    self:AddOptionCheckBox(scroll,
        "Configuracion y lista por personaje",
        "Si esta desactivado, la lista se comparte entre todos los personajes.",
        function() return self.db.global.perCharacter end,
        function(value)
            self.db.global.perCharacter = value
            self:ApplyProfileFromSettings()
            self:GUIRefreshPagination()
        end)

    self:AddOptionCheckBox(scroll,
        "Mostrar boton de minimapa",
        nil,
        function() return not self.db.global.minimap.hide end,
        function(value)
            self.db.global.minimap.hide = not value
            if value then
                LibStub("LibDBIcon-1.0"):Show("LootRememberer")
            else
                LibStub("LibDBIcon-1.0"):Hide("LootRememberer")
            end
        end)

    self:AddOptionDropdown(scroll,
        "Ventana de chat para los mensajes",
        self:GetChatFrameOptions(),
        function() return self.db.global.chatFrameName end,
        function(value)
            self.db.global.chatFrameName = value
        end)

    -- Historial
    AddHeading("Historial")

    self:AddOptionCheckBox(scroll,
        "Guardar historial de rolls",
        "Guarda las sesiones de mazmorras, bandas y mundo.",
        function() return Settings().enableHistory ~= false end,
        function(value)
            Settings().enableHistory = value
        end)

    self:AddOptionSlider(scroll,
        "Borrar historial mas antiguo que",
        1, 365, 1,
        function() return Settings().historyAutoClearValue or 30 end,
        function(value)
            Settings().historyAutoClearValue = value
        end)

    self:AddOptionDropdown(scroll,
        "Unidad de borrado del historial",
        {
            { text = "Dias", value = "Days" },
            { text = "Semanas", value = "Weeks" },
            { text = "Meses", value = "Months" },
        },
        function() return Settings().historyAutoClearUnit or "Days" end,
        function(value)
            Settings().historyAutoClearUnit = value
        end)

    self:AddOptionCheckBox(scroll,
        "Mostrar detalles en el tooltip",
        "Al pasar el raton por un objeto: caidas, ganadas y sitios.",
        function() return Settings().showItemTooltipStats == true end,
        function(value)
            Settings().showItemTooltipStats = value
            self:GUIMarkCacheDirty()
        end)

    RegisterConfirmDialog("LOOTREMEMBERER_CLEAR_HISTORY_OPT",
        "Seguro que quieres borrar todo el historial?",
        function()
            self.History:ClearAll()
        end)

    AddButton("Borrar historial", function()
        StaticPopup_Show("LOOTREMEMBERER_CLEAR_HISTORY_OPT")
    end)

    -- Ventana de rolls
    AddHeading("Ventana de rolls")

    self:AddOptionCheckBox(scroll,
        "Mostrar ventana de rolls",
        nil,
        function() return Settings().rollsWindowShown and true or false end,
        function(value)
            Settings().rollsWindowShown = value
            if LootRemembererRollsFrame then
                if value then
                    LootRemembererRollsFrame:Show()
                else
                    LootRemembererRollsFrame:Hide()
                end
            end
        end)

    self:AddOptionCheckBox(scroll,
        "Bloquear ventana de rolls",
        nil,
        function() return Settings().rollsWindowLocked and true or false end,
        function(value)
            Settings().rollsWindowLocked = value
            if LootRemembererRollsFrame and LootRemembererRollsFrame.UpdateLockIcon then
                LootRemembererRollsFrame.UpdateLockIcon()
            end
        end)

    self:AddOptionDropdown(scroll,
        "Estilo de la ventana de rolls",
        {
            { text = "Moderno", value = "Modern" },
            { text = "Clasico", value = "Classic" },
        },
        function() return Settings().rollsWindowSkin or "Modern" end,
        function(value)
            Settings().rollsWindowSkin = value
            self:ApplyRollsWindowSkin()
        end)

    self:AddOptionCheckBox(scroll,
        "Ocultar rolls antiguos",
        nil,
        function() return Settings().rollsWindowFadeOutEnabled and true or false end,
        function(value)
            Settings().rollsWindowFadeOutEnabled = value
            if LootRemembererRollsFrame and LootRemembererRollsFrame:IsShown() then
                LootRemembererRollsFrame:UpdateList()
            end
        end)

    self:AddOptionSlider(scroll,
        "Ocultar rolls tras (segundos)",
        10, 600, 5,
        function() return Settings().rollsWindowFadeOutSec or 120 end,
        function(value)
            Settings().rollsWindowFadeOutSec = value
        end)

    -- Roll en vivo
    AddHeading("Roll en vivo")

    self:AddOptionCheckBox(scroll,
        "Usar ventana de roll en vivo",
        "Sustituye el marco de roll del juego por una ventana propia con el estilo de la captura. El clic derecho y el auto-roll siguen funcionando.",
        function() return Settings().liveRollsEnabled ~= false end,
        function(value)
            if self.LiveRolls then
                self.LiveRolls:SetEnabled(value)
            else
                Settings().liveRollsEnabled = value
            end
        end)

    self:AddOptionSlider(scroll,
        "Mantener el resultado visible (segundos)",
        1, 30, 1,
        function() return Settings().liveRollsHoldSec or 6 end,
        function(value)
            Settings().liveRollsHoldSec = value
        end)

    -- Registros
    AddHeading("Registros")

    RegisterConfirmDialog("LOOTREMEMBERER_CLEAR_RECORDS_OPT",
        "Seguro que quieres borrar todas las decisiones guardadas?",
        function()
            wipe(self:GetRecords())
            self:GUIRefreshPagination()
            self:PrintToChat("Todos los registros han sido borrados.")
        end)

    AddButton("Borrar todos los registros", function()
        StaticPopup_Show("LOOTREMEMBERER_CLEAR_RECORDS_OPT")
    end)

    AddButton("Abrir configuracion completa", function()
        LibStub("AceConfigDialog-3.0"):Open("LootRememberer")
    end, 260)
end

-- Lista ordenada de itemIDs que pasan el filtro.
function LootRememberer:GetFilteredRecordIDs()
    local records = self:GetRecords()
    local rows = {}

    for itemID, record in pairs(records) do
        if type(itemID) == "number" and type(record) == "table" then
            local name = record.name or self:GetItemDetails(itemID) or ""
            rows[#rows + 1] = { id = itemID, name = name }
        end
    end

    local filter = self.guiState.filter or ""

    local filtered = {}
    for _, row in ipairs(rows) do
        if filter == "" or strfind(strlower(row.name), filter, 1, true)
            or strfind(tostring(row.id), filter, 1, true) then
            filtered[#filtered + 1] = row
        end
    end

    tsort(filtered, function(a, b)
        if a.name == b.name then
            return a.id < b.id
        end
        return a.name < b.name
    end)

    return filtered
end

function LootRememberer:GUIRefreshPagination()
    if not self.recordRows or not self.pageLabel then
        return
    end
    if self.guiState and self.guiState.selectedTab ~= "records" then
        return
    end

    local filtered = self:GetFilteredRecordIDs()
    local total = #filtered
    self.guiState.total = total
    self.guiState.lastPage = max(1, ceil(total / 10))

    if self.guiState.page > self.guiState.lastPage then
        self.guiState.page = self.guiState.lastPage
    end
    if self.guiState.page < 1 then
        self.guiState.page = 1
    end

    local firstIndex = (self.guiState.page - 1) * 10 + 1
    local lastIndex = firstIndex + 9

    for i, row in ipairs(self.recordRows) do
        local recordIndex = firstIndex + i - 1
        local entry = filtered[recordIndex]
        if entry and recordIndex <= lastIndex then
            self:UpdateRecordRow(row, entry.id)
        else
            self:ClearRecordRow(row)
        end
    end

    self.pageLabel:SetText(self.guiState.page .. " / " .. self.guiState.lastPage)
end

function LootRememberer:UpdateRecordRow(row, itemID)
    local record = self:GetRecord(itemID)
    if not record then
        self:ClearRecordRow(row)
        return
    end

    row.itemID = itemID

    local name, quality, _, icon = self:GetItemDetails(itemID)
    name = name or record.name or ("Objeto " .. itemID)
    local link = self:GetItemLink(itemID, record.link)

    local rollMode = record[3]
    row.icon:SetImage(ROLL_ICONS[rollMode] or ROLL_ICONS[ROLL_PASS])

    row.modeDropdown.frame:Show()
    -- Si AceGUI reciclo el desplegable para otro widget, su lista puede ser
    -- otra (o nil): solo vale si sigue siendo exactamente ROLL_OPTIONS.
    if row.modeDropdown.list ~= ROLL_OPTIONS then
        row.modeDropdown:SetList(ROLL_OPTIONS, ROLL_OPTION_ORDER)
    end
    row.modeDropdown:SetValue(rollMode)
    row.modeDropdown:SetCallback("OnValueChanged", function(_, _, value)
        local current = self:GetRecord(itemID)
        if not current then
            return
        end
        current[3] = value
        row.icon:SetImage(ROLL_ICONS[value] or ROLL_ICONS[ROLL_PASS])
        self:PrintToChat("[" .. name .. "] -> " .. (ROLL_NAMES[value] or "?") .. " (actualizado)")
    end)

    row.deleteButton.frame:Show()
    row.deleteButton:SetCallback("OnClick", function()
        self:DeleteRecordedLootRoll(itemID)
        self:PrintToChat("[" .. name .. "] eliminado de los registros.")
    end)

    local count = record[1] or 1
    row.countLabel:SetText(count > 1 and ("(" .. count .. ")") or "")

    local r, g, b = self:GetItemQualityColor(quality)
    row.itemLabel:SetText("[" .. name .. "]")
    row.itemLabel:SetColor(r, g, b)
    row.itemLabel:SetImage(icon)
    row.itemLabel:SetImageSize(16, 16)

    local function ShowTooltip()
        GameTooltip:SetOwner(row.itemLabel.frame, "ANCHOR_TOPLEFT")
        if GameTooltip.SetItemByID then
            GameTooltip:SetItemByID(itemID)
        else
            GameTooltip:SetHyperlink(link)
        end
        GameTooltip:Show()
    end

    row.itemLabel:SetCallback("OnEnter", ShowTooltip)
    row.itemLabel:SetCallback("OnLeave", function()
        GameTooltip:Hide()
    end)
end

function LootRememberer:ClearRecordRow(row)
    row.itemID = nil
    row.icon:SetImage(nil)
    row.countLabel:SetText("")
    row.itemLabel:SetText("")
    row.itemLabel:SetImage(nil)
    row.itemLabel:SetCallback("OnClick", nil)
    row.itemLabel:SetCallback("OnEnter", nil)
    row.itemLabel:SetCallback("OnLeave", nil)
    row.modeDropdown:SetCallback("OnValueChanged", nil)
    row.modeDropdown.frame:Hide()
    row.deleteButton:SetCallback("OnClick", nil)
    row.deleteButton.frame:Hide()
end

function LootRememberer:SetFilter(text)
    self.guiState.filter = strlower(text or "")
    self.guiState.page = 1
    self:GUIRefreshPagination()
end

function LootRememberer:GUIChangeToPage(page)
    self.guiState.page = page
    self:GUIRefreshPagination()
end

-- Llamado desde History.lua cuando cambian los datos del historial.
function LootRememberer:GUIMarkCacheDirty()
    if self.guiContainer and self.guiContainer:IsVisible()
        and self.guiState and self.guiState.selectedTab == "history"
        and self.History and self.History.currentContainer then
        self.History:BuildAccordion(self.History.currentContainer, self.History.currentCategory)
    end
end
