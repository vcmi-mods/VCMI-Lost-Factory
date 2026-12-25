-- VCMI decrements both N_TURNS and obstacle lifetime before onRoundStart,
-- removing effects at zero. A three-round timer therefore starts at four
-- and fires at one. All remaining durations are saved by the engine.
local Base = require("battleEvent/battleEvent")
local Fuse = setmetatable({}, {__index = Base})
Fuse.__index = Fuse

local FUSES = {type = "BATTLE_EVENT_TRIGGER", subtype = "vcmi-lost-factory:gliderFuse"}

local function record(unit, cell)
    return unit:getBonuses(FUSES):filter(function(b) return b:getVal() == cell end)
end

local function liveMine(battle, cell)
    for _, obstacle in ipairs(battle:getAllObstacles()) do
        local tile = obstacle:getPosition()
        if tile and tile:isAvailable() and 1 + tile:getX() + 17 * tile:getY() == cell then
            local spell = obstacle:getSpell()
            if spell and spell:getJsonKey() == "vcmi-lost-factory:drilling" then return obstacle end
        end
    end
end

local function percent(value, factor)
    return math.floor(value * factor / 100)
end

local function lowerBound(result, factor)
    return math.ceil(result * 100 / factor)
end

-- Spell:adjustDamage calls VCMI's ordinary hero calculation with the
-- actual occupant. This keeps Victoria's tier-based specialty, Sorcery,
-- Fire bonuses, protections and damage caps in their engine order.
-- Server:castSpell can cast only as a stack, so it applies target defenses
-- again without hero bonuses. Undo that second pass before the real cast.
local function timedPower(self, battle, keeper, target, trigger)
    local expected = trigger:adjustDamage(battle, keeper, target, self.damage)
    if expected <= 0 then return 0 end
    local fire = 100 - target:getBonusesValue({type = "SPELL_DAMAGE_REDUCTION", subtype = "fire"})
    local general = 100 - target:getBonusesValue({type = "SPELL_DAMAGE_REDUCTION", subtype = "any"})
    local extra = 100 + target:getBonusesValue({type = "MORE_DAMAGE_FROM_SPELL", subtype = "core:landMineTrigger"})
    if fire <= 0 or general <= 0 or extra <= 0 then return expected end
    local function adjust(x)
        return percent(percent(percent(x, fire), general), extra)
    end
    if adjust(expected) == expected then return expected end
    local raw = lowerBound(lowerBound(lowerBound(expected, extra), general), fire)
    if adjust(raw) == expected then return raw end
    -- A nonstandard vulnerability can skip an integer. Stay with the
    -- closest value representable by the genuine spell engine.
    if math.abs(adjust(raw - 1) - expected) < math.abs(adjust(raw) - expected) then
        return math.max(0, raw - 1)
    end
    return raw
end

local function resolve(self, server, battle, keeper, mine)
    local tile = mine:getPosition()
    local target = battle:getUnitByPos(tile, true)
    server:removeObstacle(battle, mine)
    if target then
        local trigger = LIBRARY:getSpellByName("core:landMineTrigger")
        server:castSpell(battle, keeper, trigger, {target}, timedPower(self, battle, keeper, target, trigger))
    else
        server:showBattleAnimation(battle, {{hex = tile}}, "C09SPF3", "LANDKILL", 1)
    end
end

function Fuse:onRoundStart(server, battle, keeper)
    local token = record(keeper, self.val)
    if token:size() == 0 then return end
    local mine = liveMine(battle, self.val)
    if mine and token:getBonus(1):getTurnsRemain() > 1 then return end
    -- An earlier stock trigger or dispel has already paid out this mine.
    server:removeUnitBonuses(battle, keeper, token)
    if mine then resolve(self, server, battle, keeper, mine) end
end

function Fuse:onDeath(server, battle, keeper)
    -- Only living units receive round events. Pass the remaining duration
    -- to one surviving ally. This grants no drill, movement or cast ability.
    -- A casualty never sets a mine off and never damages its neighbours.
    local token = record(keeper, self.val)
    if token:size() == 0 then return end
    local turns = token:getBonus(1):getTurnsRemain()
    server:removeUnitBonuses(battle, keeper, token)
    local mine = liveMine(battle, self.val)
    if not mine then return end
    -- A different round-start effect may kill this keeper before it gets
    -- that very same round event. A clock which is already due cannot be
    -- handed backwards to a stack whose event has run. Pay it out once at
    -- its existing hex. Death never shortens the fuse.
    if turns <= 1 then
        resolve(self, server, battle, keeper, mine)
        return
    end
    local allies = battle:getUnitsIf(function(u)
        return u:isAlive() and u:getSide() == keeper:getSide() and u:unitID() ~= keeper:unitID()
    end)
    if #allies == 0 then return end
    server:addUnitBonus(battle, allies[1], {
        type = FUSES.type, subtype = FUSES.subtype, val = self.val, hidden = true,
        sourceType = "CREATURE_ABILITY", sourceID = "vcmi-lost-factory:sapperGlider",
        duration = "N_TURNS", turns = turns, addInfo = {damage = self.damage}
    }, true)
end

return Fuse
