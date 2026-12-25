-- SPDX-License-Identifier: GPL-2.0-or-later
-- Patch to the VCMI 4255aa3 primary melee action. The dispatch is before the
-- first strike, once per command. Retaliation never enters this action.
local mechanism=require('devourer/hold')
local Script = setmetatable({}, {__index = Base})
Script.__index = Script

local function candidate(attacker, target, battle)
    if not attacker or not target or not target:isAlive() or target:isGhost() then return false end
    local key = attacker:getCreature():getJsonKey()
    if key ~= 'hota.factory:hotaDreadnought' and key ~= 'hota.factory:hotaJuggernaut' then return false end
    if attacker:hasBonuses({type='ATTACKS_NEAREST_CREATURE'}) then return false end
    if not target:getPosition():isAvailable() or target:getBackHex():isValid() or not target:isValidTarget(false) then return false end
    -- isAlive above checks for casualties. Creature type is irrelevant, including undead and elementals.
    if target:isInvincible() or target:isTurret() then return false end
    if attacker:isClone() or target:isClone() or target:isTemporary() or target:isAddedInBattle() then return false end
    if attacker:getSide()==target:getSide() then return false end
    return true
end

-- Keep the usual pointer, bearings and shaded hexes. Only a genuine attempt
-- needs a conditional estimate, since a successful trap deals zero damage.
function Script:preview(battle,option,context)
    local answer=Base.preview(self,battle,option,context)
    if not context.legal then return answer end
    local actor=context.actor
    local enemy=battle:getUnitByPos(context.hoveredHex,true)
    if not candidate(actor,enemy,battle) or mechanism.held(actor) then return answer end
    local rate=actor:getBonusesValue({type='BATTLE_EVENT_TRIGGER',subtype='vcmi-lost-factory:devouring'})
    if rate<=0 then return answer end
    local from=context.approach.from
    local estimate=self:estimate(battle,actor,enemy,from,self:allowsRetaliation(battle,actor,enemy))
    local function span(d)
        if d.min==d.max then return tostring(d.max) end
        return d.min..'-'..d.max
    end
    local steps={
        {textID='devourer.action.preview'},
        {token='%NAME',textID=enemy:getCreature():getNameTextID(enemy:getCount())},
        {token='%RATE',number=rate}
    }
    if rate<100 then
        steps[#steps+1]={lineBreak=true}
        steps[#steps+1]={textID='devourer.action.miss'}
        steps[#steps+1]={token='%DAMAGE',raw=span(estimate.attack.damage)}
        steps[#steps+1]={token='%RETURN',raw=span(estimate.retaliation.damage)}
    end
    answer.text={steps=steps}
    return answer
end

function Script:apply(env,battle,action)
    local actor=action.actor
    local enemy=self:getDestinationUnit(battle,action.target[2])
    if not candidate(actor,enemy,battle) then return Base.apply(self,env,battle,action) end
    local id=enemy:unitID()
    local strike={startPosition=actor:getPosition(),startMovementRange=actor:getMovementRange()}
    local movement=env:moveUnit(actor,action.target[1].hex)
    if not movement.completed then return end
    enemy=battle:getUnitByID(id)
    if not actor:isAlive() or not enemy or not enemy:isAlive() or not self:canStrikeFrom(battle,actor,enemy,actor:getPosition()) then return end
    if candidate(actor,enemy,battle) then
        env:fireBattleEvent(ENUM.BattleEvent.unitSpellcast,actor,enemy,nil)
        if mechanism.selected(actor)==id then
            -- Destination alone supplies the heading to the stock client. No
            -- second jaw sprite, strike, projectile or contact damage packet.
            local bite=LIBRARY:getSpellByName('vcmi-lost-factory:devouringBite')
            env:castSpell(actor,bite,ENUM.SpellMode.creatureActive,1,{{hex=enemy:getPosition()}})
        end
    end
    enemy=battle:getUnitByID(id)
    if enemy and enemy:isAlive() and not enemy:isGhost() then
        env:meleeAttack(actor,enemy,action.target[2].hex,movement.distance,self:allowsRetaliation(battle,actor,enemy))
        self:afterStrike(env,battle,action,strike)
    end
    if movement.distance==0 then env:triggerObstaclesUnder(actor) end
end
return Script
