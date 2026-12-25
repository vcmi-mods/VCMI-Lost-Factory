-- This effect creates one normal spell obstacle. The hero's spell, terrain,
-- creature catalogue and engine are untouched.
local Base = require("spells/spellEffect")
local Place = setmetatable({}, {__index = Base})
Place.__index = Place

local FUSES = {type = "BATTLE_EVENT_TRIGGER", subtype = "vcmi-lost-factory:gliderFuse"}

local function cancelStale(battle, server, cell)
    -- The original mine could have been triggered or dispelled this round.
    -- Reusing its empty hex must not give an earlier fuse to a new mine.
    for _, keeper in ipairs(battle:getUnitsIf(function(u) return u:hasBonuses(FUSES) end)) do
        local old = keeper:getBonuses(FUSES):filter(function(b) return b:getVal() == cell end)
        if old:size() > 0 then server:removeUnitBonuses(battle, keeper, old) end
    end
end

local function mastery(unit, minimum)
    local fire = unit:getBonusesValue({type = "MAGIC_SCHOOL_SKILL", subtype = "fire"})
    local all = unit:getBonusesValue({type = "MAGIC_SCHOOL_SKILL", subtype = "any"})
    local spell = unit:getBonusesValue({type = "SPELL", subtype = "core:landMine"})
    return math.min(3, math.max(minimum, fire, all, spell))
end

-- A step uses VCMI's ObstacleCasterProxy. A timed burst stores only
-- the underlying skill and Power result. VCMI will query the same
-- hero's actual spell bonuses against the occupant when the fuse ends.
local function rawDamage(level, power)
    local trigger = LIBRARY:getSpellByName("core:landMineTrigger")
    return trigger:getLevelPower(level) + trigger:getBasePower() * power
end

function Place:apply(mechanics, server, target)
    local unit, battle = mechanics:getUnitCaster(), mechanics:getBattle()
    if not unit or #target ~= 1 then return end
    local tile = target[1].hex
    if not tile or not tile:isAvailable() then return end
    local cell = 1 + tile:getX() + 17 * tile:getY()
    cancelStale(battle, server, cell)

    local level, power = self.mastery, self.spellPower
    if self.inheritFire then level = mastery(unit, level) end
    if self.inheritPower and battle:hasHero(mechanics:getCasterSide()) then
        power = math.max(1, unit:getBonusesValue({type = "PRIMARY_SKILL", subtype = "spellpower"}))
    end
    -- Only Frederick's side contributes this hidden hero specialty. Keep the
    -- genuine spell power as the source, then emit the exact raw magnitude for
    -- the private contact trigger. Victoria and other heroes retain core mines.
    local scale = unit:getBonusesValue({type = "LOST_FACTORY_FREDERICK_SAPPER_SCALE"})
    local trigger, contactPower = "core:landMineTrigger", power
    if scale > 0 then
        level = 3
        trigger = "vcmi-lost-factory:frederickMineTrigger"
    end
    local raw = rawDamage(level, power)
    if scale > 0 then
        raw = raw + math.ceil(raw * scale / 100)
        contactPower = raw
    end
    local life = self.fuseRounds + 1
    server:addObstacle(battle, {
        pos = tile, customSize = {tile}, obstacleType = ENUM.ObstacleType.spellCreated,
        spell = mechanics:getSpell(), casterSide = mechanics:getCasterSide(),
        spellLevel = level, casterSpellPower = contactPower, turnsRemaining = life,
        hidden = true, nativeVisible = true, passable = true, trap = false,
        removeOnTrigger = true, trigger = trigger,
        animation = "C09SPF1", appearAnimation = "C09SPF0", appearSound = "LANDMINE"
    })

    -- Each landing has its own independent, networked timer. No global Lua
    -- state and no limit on how many active timers one stack may own.
    local owner = unit:getCreature():getJsonKey()
    server:addUnitBonus(battle, unit, {
        type = FUSES.type, subtype = FUSES.subtype, val = cell, hidden = true,
        sourceType = "CREATURE_ABILITY", sourceID = owner,
        duration = "N_TURNS", turns = life, addInfo = {damage = raw}
    }, true)

    -- CAST_FRONT has already been sent and charged. Retire only our
    -- tagged animation grant. One hidden serial survives until battle end.
    local grant = unit:getBonuses({type = "CASTS"}):filter(function(b)
        return b:getStacking() == "vcmi-lost-factory:drillingAnimation"
    end)
    if grant:size() > 0 then
        local serial = grant:getBonus(1):getVal()
        local old = unit:getBonuses({type = "LOST_FACTORY_GLIDER_DRILL"}):filter(function(b)
            return b:getStacking() == "vcmi-lost-factory:drillingSerial"
        end)
        server:removeUnitBonuses(battle, unit, grant)
        if old:size() > 0 then server:removeUnitBonuses(battle, unit, old) end
        server:addUnitBonus(battle, unit, {
            type = "LOST_FACTORY_GLIDER_DRILL", val = serial, hidden = true,
            duration = "ONE_BATTLE", stacking = "vcmi-lost-factory:drillingSerial",
            sourceType = "CREATURE_ABILITY", sourceID = owner
        }, true)
    end
end

return Place
