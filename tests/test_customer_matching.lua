local scriptPath = debug.getinfo(1, "S").source:sub(2)
local scriptDirectory = scriptPath:match("^(.*[/\\])") or "./"
local addonDirectory = scriptDirectory .. ".."

-- Simulated units: token -> {guid, firstName, lastName}. Forever's UnitName
-- returns the last name where the realm used to be.
local units = {}
local secretValues = {}

_G.issecretvalue = function(value)
    return secretValues[value] == true
end
_G.UnitGUID = function(unit)
    return units[unit] and units[unit].guid
end
_G.UnitName = function(unit)
    local data = units[unit]
    if not data then
        return nil
    end
    return data.firstName, data.lastName
end
_G.IsInRaid = function()
    return false
end
_G.GetNumSubgroupMembers = function()
    local count = 0
    for index = 1, 4 do
        if units["party" .. index] then
            count = index
        end
    end
    return count
end
_G.GetNumGroupMembers = _G.GetNumSubgroupMembers

_G.WOW_PROJECT_CAMELOT = 18
_G.WOW_PROJECT_ID = 18
local Compat = dofile(addonDirectory .. "/Compat.lua")
assert(Compat.raidTargetNeedsClick, "Forever must route the star through a secure click")

_G.Config = {Settings = {}}
_G.InviteTrade = {}
_G.UI = {}
_G.Utils = {debugPrint = function() end}
local Events = dofile(addonDirectory .. "/Events.lua")

-- A Forever ticket keyed by first name, and one keyed by the full name
Events.pendingInvites = {
    Cline = {name = "Cline", fullName = "Cline-Gloomhaunt", guid = "Player-1"},
    ["Mira Ashvale"] = {name = "Mira Ashvale", fullName = "Mira-Ashvale"}
}

-- The trade partner is found by GUID, even though UnitName splits the name
units.NPC = {guid = "Player-1", firstName = "Cline", lastName = "Gloomhaunt"}
assert(Events.findInviteForUnit("NPC") == "Cline", "trade partner must match by GUID")

-- Without a GUID on the ticket, the split name still finds the full-name key
units.NPC = {guid = "Player-2", firstName = "Mira", lastName = "Ashvale"}
assert(Events.findInviteForUnit("NPC") == "Mira Ashvale", "split first and last name must match the full name")

-- A secret GUID falls back to the name instead of erroring
secretValues["Player-1"] = true
units.target = {guid = "Player-1", firstName = "Cline", lastName = "Gloomhaunt"}
local sender, inviteData = Events.findInviteForUnit("target")
assert(sender == "Cline" and inviteData.name == "Cline", "secret GUIDs must fall back to the name")
secretValues["Player-1"] = nil

-- Strangers and an empty target match nothing
units.target = {guid = "Player-9", firstName = "Someone", lastName = "Else"}
assert(Events.findInviteForUnit("target") == nil)
units.target = nil
assert(Events.findInviteForUnit("target") == nil)

-- Classic Era: the second UnitName value is a realm, matched against "Name-Realm"
Events.pendingInvites = {Thic = {name = "Thic", fullName = "Thic-Ashbringer"}}
units.NPC = {guid = "Player-3", firstName = "Thic", lastName = "Ashbringer"}
assert(Events.findInviteForUnit("NPC") == "Thic", "cross-realm Era names must still match")
units.NPC = {guid = "Player-3", firstName = "Thic", lastName = ""}
assert(Events.findInviteForUnit("NPC") == "Thic", "same-realm Era names must still match")

-- The target button resolves the customer's party slot by GUID
units.party1 = {guid = "Player-5"}
units.party2 = {guid = "Player-1"}
assert(Events.unitForInvite({guid = "Player-1"}) == "party2")
assert(Events.unitForInvite({guid = "Player-7"}) == nil)
assert(Events.unitForInvite({}) == nil)

-- Classic Era keeps the automatic star
_G.WOW_PROJECT_CAMELOT = nil
_G.WOW_PROJECT_ID = 2
Compat = dofile(addonDirectory .. "/Compat.lua")
assert(not Compat.raidTargetNeedsClick, "Era must keep setting the star automatically")

print("customer matching: GUID, split name, secret, Era realm and party slot cases passed")
