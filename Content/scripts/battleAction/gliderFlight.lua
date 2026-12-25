-- A supported Lua patch of the plain Move script. No custom command, no
-- behaviour on melee approaches, returns, displacement effects or tactics.
-- Base is supplied by the VCMI patch loader.
local Flight = setmetatable({}, {__index = Base})
Flight.__index = Flight

local MINE = "vcmi-lost-factory:drilling"
local AUGER = {type = "LOST_FACTORY_GLIDER_DRILL"}
local FLIGHT = {type = "FLYING"}

local function same(a,b)
    return a and b and a:getX() == b:getX() and a:getY() == b:getY()
end

-- Twice the screen column, including VCMI's half-hex shift on even rows.
-- A strictly vertical flight preserves the stack's normal facing.
local function column(h)
    return 2 * h:getX() + (h:getY() + 1) % 2
end

local function forward(unit, land)
    if not land or not land:isAvailable() or same(land,unit:getPosition()) then return nil end
    local dx = column(land) - column(unit:getPosition())
    if dx > 0 or (dx == 0 and unit:getSide() == ENUM.BattleSide.attacker) then
        return land:copyToEast()
    end
    return land:copyToWest()
end

local function fitted(battle, unit)
    return unit:hasBonuses(AUGER) and battle:getTacticDistance() == 0 and unit:isAlive()
        and unit:hasBonuses(FLIGHT)
end

local function clear(battle, unit, front, preview)
    -- The Lua obstacle list includes hidden traps. Highlight an intended
    -- destination on hover, filtering only public solid blockers. Check every
    -- passable obstacle after arrival so a hover cannot discover enemy mines.
    if not front or not front:isAvailable() or battle:getUnitByPos(front, false)
        or #battle:getObstaclesOnPos(front, preview or false) > 0 or not battle:isAccessibleForUnit(unit, front)
    then return false end
    local spell = LIBRARY:getSpellByName(MINE)
    return spell ~= nil and battle:canCastAt(unit, spell, ENUM.SpellMode.creatureActive, {{hex = front}}, nil)
end

function Flight:preview(battle, option, context)
    local ordinary = Base.preview(self, battle, option, context)
    local unit = context.actor
    if not context.legal or not fitted(battle, unit) then return ordinary end
    local land = battle:toWhichHexMove(unit, context.hoveredHex)
    local front = forward(unit, land)
    if not clear(battle, unit, front, true) then return ordinary end
    local cells = unit:getHexes(land)
    cells:insert(front)
    ordinary.shadedHexes = cells
    local direction = front:getX() > land:getX() and "right" or "left"
    ordinary.text = {steps={{textID="glider.landing." .. direction}}}
    return ordinary
end

function Flight:apply(env, battle, action)
    local unit = action.actor
    if not fitted(battle, unit) then return Base.apply(self, env, battle, action) end
    local land = battle:toWhichHexMove(unit, action.target[1].hex)
    local front = forward(unit, land)

    -- The engine moves first, including its normal obstacle and battle events.
    -- Only an actual surviving arrival can perform the fitting operation.
    Base.apply(self, env, battle, action)
    if not front or not unit:isAlive() or not same(unit:getPosition(),land)
        or not fitted(battle, unit) or not clear(battle, unit, front) then return end
    local spell = LIBRARY:getSpellByName(MINE)
    -- Grant the cast only for this animation. VCMI tracks the cumulative
    -- number spent even after a temporary allowance ends. Our hidden count
    -- restores exactly one available cast during the effect, with no
    -- permanent Spells row, resource, action button or casting ability.
    local serial = unit:getBonusesValue(AUGER) + 1
    env:updateUnitBonuses(unit, {{
        type = "CASTS", val = serial, hidden = true, duration = "ONE_BATTLE",
        stacking = "vcmi-lost-factory:drillingAnimation", sourceType = "CREATURE_ABILITY",
        sourceID = unit:getCreature():getJsonKey()
    }})
    env:castSpell(unit, spell, ENUM.SpellMode.creatureActive, 0, {{hex=front}})
    env:fireBattleEvent(ENUM.BattleEvent.unitSpellcast, unit, nil, spell)
end

return Flight
