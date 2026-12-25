-- SPDX-License-Identifier: GPL-2.0-or-later
-- This module contains no mutable battle state. A use belongs to the
-- moved stack, not to a mage, instance of a script, round or action.
local H = require('technomage/hex')
local T = require('technomage/tuning')
local M = {}
M.listener = {type='BATTLE_EVENT_TRIGGER', subtype='vcmi-lost-factory:fieldObserver'}
M.origin = 'lostfactory.field.origin'
M.approach = 'lostfactory.field.approach'
M.base = 'vcmi-lost-factory:technomage'
M.upgrade = 'vcmi-lost-factory:ferrokinetic'

function M.trace(msg)
    if T.trace then print('LF_FIELD '..msg) end
end

function M.bonuses(unit, kind, tag)
    return unit:getBonuses({type=kind}):filter(function(b) return b:getStacking() == tag end)
end

function M.get(unit, tag)
    local bonuses = M.bonuses(unit, 'NONE', tag)
    if bonuses:size() > 0 then return bonuses:getBonus(1):getVal() end
end

function M.clear(s, b, unit, kind, tag)
    local list = M.bonuses(unit, kind, tag)
    if list:size() > 0 then s:removeUnitBonuses(b, unit, list) end
end

-- Stock BattleInfo::removeUnitBonus does not compare stacking.
-- Distinguish internal effects by actual source as well as value so that
-- unrelated OTHER effects, including a Devourer's anchor, cannot be removed.
function M.put(s, b, unit, tag, bonus, source)
    bonus.hidden = true
    bonus.stacking = tag
    bonus.duration = ENUM.BonusDuration.oneBattle
    bonus.sourceType = ENUM.BonusSource.creatureAbility
    bonus.sourceID = source or M.upgrade
    s:addUnitBonus(b, unit, bonus, true)
end

-- A negative number stores a position, a positive number stores a use.
-- An inherited mark on a clone belongs to the original stack ID only.
function M.token(id, side)
    return 2 * id + 1 + side
end

function M.key(mage)
    return 'lostfactory.field.used.'..tostring(mage:getSide())
end

local function present(u)
    return u and u:isAlive() and not u:isGhost() and not u:isTurret()
        and u:isValidTarget(false) and u:getPosition():isAvailable()
end

function M.movable(battle, unit)
    return battle:getTacticDistance() == 0 and present(unit) and unit:canMove()
        and unit:getMovementRange() > 0 and not unit:hasBonuses({type='BIND_EFFECT'})
        and not unit:hasBonuses({type='SIEGE_WEAPON'})
end

-- Same aggregate and threshold as NormalLevelCondition in stock 1.8.
-- This one non-damaging move has a school association but no elemental
-- check. A native Fire spell would invoke ElementalCondition as well and
-- wrongly reject e.g. a Phoenix. No immunity bonus is removed or changed.
function M.receptive(unit)
    -- These two core creatures alone are grounded against this field,
    -- regardless of allegiance. Other magic and other elementals keep
    -- their actual native defences.
    local kind = unit:getCreature():getJsonKey()
    if kind == 'core:earthElemental' or kind == 'core:magmaElemental' then return false end
    return unit:getBonusesValue({type='LEVEL_SPELL_IMMUNITY'}) < T.relocation.level
end

-- On the tested 1.8 binary ServerCallbackProxy::castSpell calls cast,
-- not castIfPossible. Target defenses run, but the preliminary limits
-- on creature magic and spell levels must be honored by the caller.
-- Query the caster on its own side. Zero is a real ceiling, so absence
-- of an upper bound is tested separately from its numeric value.
function M.allowed(mage, level)
    if mage:hasBonuses({type='BLOCK_ALL_MAGIC'}) or mage:hasBonuses({type='BLOCK_CREATURE_MAGIC'}) then
        return false
    end
    local above = {type='BLOCK_MAGIC_ABOVE'}
    if mage:hasBonuses(above) and mage:getBonusesValue(above) < level then return false end
    return mage:getBonusesValue({type='BLOCK_MAGIC_BELOW'}) <= level
end

function M.sources(battle, unit)
    local result = {}
    if not M.movable(battle, unit) or not M.receptive(unit) then return result end
    local id = unit:unitID()
    for _, mage in ipairs(battle:getUnitsIf(function(u)
        if u:unitID() == id or not present(u) or not u:canMove() then return false end
        local key = u:getCreature():getJsonKey()
        return (key == M.base or key == M.upgrade)
            and M.allowed(u, T.relocation.level)
    end)) do
        -- Hypnotize is asymmetric. Abstain if the two sides disagree.
        local hostile = battle:isHostile(mage, unit)
        if hostile == battle:isHostile(unit, mage)
            and not (hostile and unit:hasBonuses({type='NEGATIVE_EFFECTS_IMMUNITY',subtype='any'}))
            and M.get(unit, M.key(mage)) ~= M.token(id, mage:getSide()) then
            result[#result + 1] = {mage=mage, hostile=hostile}
        end
    end
    table.sort(result, function(a, b)
        if a.hostile ~= b.hostile then return a.hostile end
        return a.mage:unitID() < b.mage:unitID()
    end)
    return result
end

function M.choose(battle, unit, previous, at, sources, preview, origin)
    for _, source in ipairs(sources) do
        local plan = H.plan(battle, unit, previous, at, source.mage, source.hostile, preview, origin)
        if plan then return plan end
    end
end

-- Only a turn that changes the verdict needs an extra packet. Negative
-- pairs (contact, previous) never alias a single origin or a positive
-- spent token. An early stop must not inherit a future step's heading.
local cells = 17 * 11
local function heading(battle, unit, origin, previous, at, plan, sources)
    if origin == previous then return end
    local straight = M.choose(battle, unit, origin, at, sources, false)
    if not plan and not straight then return end
    if plan and straight and plan.caster:unitID() == straight.caster:unitID()
        and H.index(plan.destination) == H.index(straight.destination) then return end
    return -1 - H.index(at) * cells - previous
end

function M.predecessor(origin, hint, here)
    if not hint then return origin end
    local at, step = math.floor((-1 - hint) / cells), (-1 - hint) % cells
    if H.index(here) == at and H.distance(at, step) == 1 then return step end
    return origin
end

-- Battle:getPath is in reverse order. A flyer has a landing, no
-- intermediate contacts. If a walking path crosses a field, use the
-- first legal contact as the endpoint of the stock move. The observer
-- decides again with actual positions after obstacles and other scripts.
function M.path(battle, unit, destination, preview)
    if not destination or not destination:isAvailable() or not unit:hasBonuses(M.listener) then return end
    local sources = M.sources(battle, unit)
    if #sources == 0 then return end
    local previous = H.index(unit:getPosition())
    if H.index(destination) == previous then return end
    if unit:hasBonuses({type='FLYING'}) then
        return M.choose(battle, unit, previous, destination, sources, preview)
    end
    local origin = previous
    local path = battle:getPath(unit, destination)
    for i = path:size(), 1, -1 do
        local h = path:at(i)
        local plan = M.choose(battle, unit, previous, h, sources, preview, origin)
        if plan or i == 1 then
            if preview then return plan end
            return plan, heading(battle, unit, origin, previous, h, plan, sources)
        end
        previous = H.index(h)
    end
end

return M
