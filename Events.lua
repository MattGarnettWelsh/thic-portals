-- Events.lua
local Config = _G.Config
local InviteTrade = _G.InviteTrade
local UI = _G.UI
local Utils = _G.Utils
local Compat = _G.Compat
local Events = {}

_G.Events = Events

Events.pendingInvites = {} -- Table to store pending invites with all relevant data
Events.uiInitialized = false -- Flag to track if UI has been created

-- Example structure:
-- Events.pendingInvites["PlayerName"] = {
--     name = "PlayerName",
--     fullName = "PlayerName-Realm",
--     class = "Warrior",
--     destination = "Darna",
--     hasJoined = false,
--     hasPaid = false,
--     ticketFrame = nil, -- Reference to the ticket frame for this player
--     targetted = false, -- Whether this player is currently targeted
--     guid = "Player-...", -- From the request message, matches the player whatever their name format
-- }

-- Collapses the spellings one player's name can arrive in into a single key.
-- Forever has no realms: "Cline-Gloomhaunt", "Cline Gloomhaunt" and UnitName's
-- separate "Cline", "Gloomhaunt" all name the same character.
local function nameKey(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    return (name:lower():gsub("[%s%-]+", " "))
end

-- Finds the customer behind a unit token such as "NPC" (the trade partner) or
-- "target". The GUID is tried first because it never depends on name format.
-- Returns: the pendingInvites key and its data, or nil
function Events.findInviteForUnit(unit)
    local guid = Compat.readable(UnitGUID(unit))
    if guid then
        for sender, inviteData in pairs(Events.pendingInvites) do
            if inviteData.guid == guid then
                return sender, inviteData
            end
        end
    end

    local firstName, lastName = UnitName(unit)
    firstName, lastName = Compat.readable(firstName), Compat.readable(lastName)
    if not firstName then
        return nil
    end

    local candidates = {[nameKey(firstName)] = true}
    if lastName and lastName ~= "" then
        candidates[nameKey(firstName .. " " .. lastName)] = true
    end

    for sender, inviteData in pairs(Events.pendingInvites) do
        if candidates[nameKey(inviteData.name)] or candidates[nameKey(inviteData.fullName)] then
            return sender, inviteData
        end
    end
end

-- Returns: the party or raid unit token for a customer, found by GUID, or nil
function Events.unitForInvite(inviteData)
    if not inviteData.guid then
        return nil
    end

    local prefix, count = "party", GetNumSubgroupMembers()
    if IsInRaid() then
        prefix, count = "raid", GetNumGroupMembers()
    end

    for index = 1, count do
        local unit = prefix .. index
        if Compat.readable(UnitGUID(unit)) == inviteData.guid then
            return unit
        end
    end
end

local function printEvent(event)
    if Config.Settings then
        Utils.debugPrint(event .. " event fired.")
    end
end

-- Function to initialize UI (called with delay to ensure spellbook is loaded)
function Events.initializeUI()
    if Events.uiInitialized then
        return -- Already initialized
    end

    -- Final verification that spellbook is readable
    local testSpell = Compat.getSpellBookItemName(1)
    if not testSpell then
        Utils.print("ERROR: Cannot initialize - spellbook not accessible!")
        return
    end

    -- Mark as initialized
    Events.uiInitialized = true

    Utils.print("Initializing UI with spellbook loaded...")

    -- Print gold info to the console
    Utils.printGoldInformation()

    -- Create the in-game toggle button for the addon
    UI.createToggleButton()

    -- Create the in-game options panel for the addon
    UI.createOptionsPanel()
    UI.hideOptionsPanel()

    -- Create the global interface options panel
    UI.createInterfaceOptionsPanel()

    Utils.print("UI initialization complete!")
end

-- Function to handle consecutive leaves without payment
local function handleConsecutiveLeavesWithoutPayment()
    Config.Settings.consecutiveLeavesWithoutPayment = Config.Settings.consecutiveLeavesWithoutPayment + 1
    Utils.print("Consecutive players who have left the party without payment: " ..
              Config.Settings.consecutiveLeavesWithoutPayment)

    if Config.Settings.consecutiveLeavesWithoutPayment >= Config.Settings.leaveWithoutPaymentThreshold then
        Utils.print("Two people in a row left without payment - you are likely AFK. Shutting down the addon.")
        if Config.Settings.addonEnabled then
            UI.toggleAddonEnabledState()
        end
    end
end

-- Event handler function
function Events.onEvent(self, event, ...)
    if event == "VARIABLES_LOADED" then
        printEvent(event)

        -- Initialize saved variables (doesn't need spellbook)
        Config.initializeSavedVariables()

        -- Reset daily gold if it's a new day
        Utils.resetDailyGoldIfNeeded()

        return
    end

    if event == "PLAYER_ENTERING_WORLD" or event == "SPELLS_CHANGED" then
        printEvent(event)

        -- Only initialize UI once, and only after spellbook is available
        if not Events.uiInitialized then
            -- Use a delayed initialization to ensure spellbook is fully loaded
            -- This is especially important on first login when client is freshly started
            C_Timer.After(2, function()
                if Events.uiInitialized then
                    return -- Already initialized
                end

                -- Verify spells are loaded by checking if we can read the spellbook
                local testSpell = Compat.getSpellBookItemName(1)
                if not testSpell then
                    -- Spellbook still not ready, try again with longer delay
                    Utils.print("Spellbook not ready yet, waiting...")
                    C_Timer.After(3, function()
                        Events.initializeUI()
                    end)
                    return
                end

                Events.initializeUI()
            end)
        end

        return
    end

    -- If the addon is disabled, don't do anything
    if not Config.Settings.addonEnabled then
        return
    end

    local checkGlobal = false

    if event == "CHAT_MSG_CHANNEL" then
        if not Config.Settings.disableGlobalChannels then
            checkGlobal = true
        else
            Utils.debugPrint("Global channels disabled. Skipping global channel message.")
        end
    end

    if event == "CHAT_MSG_SAY" or event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_YELL" or event == "CHAT_MSG_PARTY" or
        checkGlobal then
        -- The payload is secret during chat lockdown, so it cannot be parsed
        if Compat.inChatMessagingLockdown() then
            return
        end

        printEvent(event)

        local args = {...}

        if args[12] then
            local localizedClass, englishClass, localizedRace, englishRace, sex, name, realm = GetPlayerInfoByGUID(
                args[12])
            local message, nameAndServer = args[1], args[2]

            -- Check if addon is enabled
            if message and name then
                -- If name is not "Thicfury" or "Thic", return
                -- if not (name == "Thicfury" or name == "Thic") then
                --     Utils.debugPrint("Ignoring message from: " .. name)
                --     return
                -- end

                local destinationOnly = false

                -- If we are running approach mode, when we are handling say/whisper messages, we should evaluate destination only for a match
                if Config.Settings.ApproachMode and (event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_SAY") then
                    destinationOnly = true
                end

                -- Handle the invite and message logic
                InviteTrade.handleInviteAndMessage(nameAndServer, name, englishClass, message, destinationOnly,
                    args[12])
            end
        end

    elseif event == "GROUP_ROSTER_UPDATE" then
        printEvent(event)

        -- Collect senders to remove after iteration to avoid table modification during loop
        local toRemove = {}
        for sender, inviteData in pairs(Events.pendingInvites) do
            if UnitInParty(sender) and not inviteData.hasJoined then
                inviteData.hasJoined = true

                FlashClientIcon() -- Flash the WoW icon in the taskbar

                UI.showPaginatedTicketWindow(sender, inviteData.destination)

                if inviteData.destination then
                    local message = Utils.replacePlaceholders(Config.Settings.inviteMessage, inviteData.destination)
                    Compat.sendChatMessage(message, "WHISPER", nil, inviteData.fullName)
                else
                    Compat.sendChatMessage(Config.Settings.inviteMessageWithoutDestination, "WHISPER", nil, inviteData.fullName)
                end
                if Config.Settings.enableFoodWaterSupport then
                    InviteTrade.sendFoodAndWaterStockMessage(inviteData.name, inviteData.class)
                end

                InviteTrade.markSelfWithStar()
                InviteTrade.watchForPlayerProximity(sender)
            elseif not UnitInParty(sender) and inviteData.hasJoined then
                table.insert(toRemove, sender)
            end
        end

        -- Now process removals
        for _, sender in ipairs(toRemove) do
            local inviteData = Events.pendingInvites[sender]
            if inviteData and inviteData.ticketFrame then
                inviteData.ticketFrame:Hide()
            end
            Events.pendingInvites[sender] = nil
            Utils.debugPrint(sender .. " has left the party and has been removed from tracking.")
            if not (inviteData and inviteData.hasPaid) and not Config.Settings.disableAFKProtection then
                handleConsecutiveLeavesWithoutPayment()
            end
        end

        -- Update the ticket window after removals
        if UI and UI.ticketList then
            local numTickets = #UI.ticketList or 0

            UI.updateTicketList()

            if numTickets > 0 and UI.ticketFrame then
                -- If current index is out of bounds, move to next available
                if UI.currentTicketIndex > numTickets then
                    UI.currentTicketIndex = numTickets
                end

                UI.updateTicketFrame()

            elseif UI.ticketFrame then
                UI.ticketFrame:Hide()
            end
        end

    elseif event == "TRADE_SHOW" then
        printEvent(event)

        -- Reset the counter when a trade is initiated
        Events.resetConsecutiveLeavesWithoutPaymentCounter()

        -- Store the name of the player when the trade window is opened
        Events.storeCurrentTrader()

    elseif event == "TRADE_MONEY_CHANGED" then
        printEvent(event)

        Events.updateTradeMoney()

    elseif event == "TRADE_ACCEPT_UPDATE" then
        printEvent(event)

        Events.updateTradeMoney()

    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, _, spellID = ...
        if unit == "player" then
            local spellName = Compat.getSpellName(spellID)
            for _, portalName in ipairs(Config.Portals) do
                if spellName and spellName:lower() == portalName:lower() then
                    Utils.debugPrint("Portal to " .. spellName .. " successfully cast!")

                    Config.CurrentAlivePortals[spellName] = true

                    for spellName, cast in pairs(Config.CurrentAlivePortals or {}) do
                        print(" - " .. spellName .. ": " .. tostring(cast))
                    end

                    -- Redraw the ticket window
                    UI.updateTicketFrame()

                    -- Add a timer for a minute's time to remove the portal from the list
                    C_Timer.After(60, function()
                        Config.CurrentAlivePortals[spellName] = nil

                        Utils.debugPrint("Portal to " .. spellName ..
                                    " has been removed from the list of active portals.")
                    end)

                    break
                end
            end
        end

    elseif event == "UI_INFO_MESSAGE" then
        printEvent(event)

        local type, msg = ...
        if (msg == ERR_TRADE_COMPLETE) then
            Events.handleTradeComplete()
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        if UI.ticketFrame and UI.ticketFrame:IsShown() then
            -- Clear existing targetted flags
            for _, inviteData in pairs(Events.pendingInvites) do
                inviteData.targetted = false
            end

            -- Flag the customer we just targeted, if any
            local _, targetInvite = Events.findInviteForUnit("target")
            if targetInvite then
                targetInvite.targetted = true
                Utils.debugPrint("Target set to: " .. targetInvite.name)
            end

            -- Refresh the ticket frame in case we need to change the trade icon
            -- from "target" to "trade" or vice versa
            UI.updateTicketFrame()
        end
    end
end

-- Function to reset the consecutive leaves without payment counter
function Events.resetConsecutiveLeavesWithoutPaymentCounter()
    Config.Settings.consecutiveLeavesWithoutPayment = 0
    Utils.debugPrint("Trade initiated. Resetting consecutive leaves without payment counter.")
end

-- Function to store the current trader's information
function Events.storeCurrentTrader()
    -- Store the ticket's own key: on Forever UnitName splits first and last name,
    -- so the raw name may not match the key the ticket was stored under
    Config.currentTraderName = Events.findInviteForUnit("NPC")
    Utils.debugPrint("Current trader: " .. (Config.currentTraderName or "not a customer"))
end

-- Function to update trade money
function Events.updateTradeMoney()
    Config.currentTraderMoney = GetTargetTradeMoney()
    Utils.debugPrint("Current trade money: " .. (Config.currentTraderMoney or "Unknown"))
end

-- Function to handle trade completion
function Events.handleTradeComplete()
    if Config.currentTraderName then
        if Events.pendingInvites[Config.currentTraderName] then
            if InviteTrade.checkTradeTip() then
                -- Send them a thank you!
                local message = Utils.replacePlaceholders(Config.Settings.tipMessage,
                    Events.pendingInvites[Config.currentTraderName].destination)
                Compat.sendChatMessage(message, "WHISPER", nil, Events.pendingInvites[Config.currentTraderName].fullName)
            else
                local message = Utils.replacePlaceholders(Config.Settings.noTipMessage,
                    Events.pendingInvites[Config.currentTraderName].destination)
                Compat.sendChatMessage(message, "WHISPER", nil, Events.pendingInvites[Config.currentTraderName].fullName)
            end

            Events.pendingInvites[Config.currentTraderName].hasPaid = true
            Config.currentTraderName = nil
            Config.currentTraderMoney = nil
            Config.currentTraderRealm = nil
        else
            Utils.debugPrint("No pending invite found for current trader, ignoring transaction.")
        end
    else
        Utils.debugPrint("No current trader found.")
    end
end

return Events
