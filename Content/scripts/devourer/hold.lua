-- SPDX-License-Identifier: GPL-2.0-or-later
-- All per-capture state belongs to the battle. There is no Lua table of live stacks.
local M={}
local J='devourer.ceaseStrike'
local H='devourer.hold'
local T='devourer.firstTurn'
local E='devourer.spit'
local C='devourer.strokes'
local P='devourer.anchored'
local S='devourer.captureAnchor'
local ATT='devourer.attackLoss'
local DEF='devourer.defenceLoss'
local wide=17
local cells=187
-- Ordinal of the holder's normal activation after capture, counting from one.
-- Devouring is tuned to two. Values 1–15 fit the in-battle state below.
-- Keep the two English/Russian ability texts in step with manual changes.
local releaseOnNormalTurn=2
local radix=16
local function find(u,kind,key)
    return u:getBonuses({type=kind}):filter(function(b) return b:getStacking()==key end)
end
local function first(u,k,tag)
    local items=find(u,k,tag)
    if items:size()==0 then return nil end
    return items:getBonus(1):getVal()
end
local function discard(server,battle,u,k,tag)
    local list=find(u,k,tag)
    if list:size()>0 then server:removeUnitBonuses(battle,u,list) end
end
local function give(server,battle,u,tag,descriptor)
    descriptor.hidden=not descriptor.description
    descriptor.stacking=tag
    descriptor.duration=descriptor.duration or ENUM.BonusDuration.oneBattle
    descriptor.sourceType=ENUM.BonusSource.other
    server:addUnitBonus(battle,u,descriptor,true)
end
-- Carry the captive ID and timer independently of ordinary movement or a real Bind.
local function mark(server,battle,holder,code)
    discard(server,battle,holder,'NONE',H)
    give(server,battle,holder,H,{type='NONE',val=code})
end
local function credit(server,battle,holder,delta)
    -- Enchanter charges are debited by the engine immediately before the effect.
    -- Preserve prior expenditure. The available balance returns to zero after a tick.
    local paid=first(holder,'CASTS',C) or 0
    discard(server,battle,holder,'CASTS',C)
    if paid+delta>0 then give(server,battle,holder,C,{type='CASTS',val=paid+delta}) end
end
local function arm(server,battle,holder)
    if first(holder,'ENCHANTER',E) then return end
    credit(server,battle,holder,1)
    give(server,battle,holder,E,{type='ENCHANTER',subtype='vcmi-lost-factory:reliefValve',val=1,
        addInfo={cooldown=0,weight=1}})
end
function M.held(holder)
    return first(holder,'NONE',H)
end
-- The action and event proxies expose different engine functions.
-- Commit one successful roll, then spend its one animation credit immediately
-- within this command. Only the unit's own rig plays, aimed at the melee hex.
function M.select(server,battle,holder,unit)
    if M.held(holder) or first(holder,'NONE',J) then return end
    give(server,battle,holder,J,{type='NONE',val=unit:unitID()+1})
    credit(server,battle,holder,1)
end
function M.selected(holder)
    local v=first(holder,'NONE',J)
    if v then return v-1 end
end
function M.consume(server,battle,holder)
    local id=M.selected(holder)
    if id then
        discard(server,battle,holder,'NONE',J)
        return battle:getUnitByID(id)
    end
end
function M.close(server,battle,holder,target)
    if M.held(holder) then return false end
    local cell=target:getPosition()
    local code=(target:unitID()*cells+cell:getY()*wide+cell:getX())*radix+releaseOnNormalTurn
    local state=target:copy()
    state:setPosition(target:getBackHex()) -- invalid for exactly one hex
    state:setGhost(true)
    state:setGhostPending(false)
    server:changeUnit(battle,state,0)
    server:refreshBattleUnits(battle)
    mark(server,battle,holder,code)
    local anchor=holder:getPosition()
    give(server,battle,holder,S,{type='NONE',val=anchor:getY()*wide+anchor:getX()+1})
    give(server,battle,holder,P,{type='SPELL_IMMUNITY',subtype='core:teleport',addInfo=1})
    return true
end
function M.advance(server,battle,holder)
    local code=M.held(holder)
    if not code or first(holder,'NONE',T) then return end
    if code%radix>1 then
        -- A single latch is consumed by the next actual activation. Waiting and
        -- extra orders cannot consume a second one in the same round.
        mark(server,battle,holder,code-1)
        give(server,battle,holder,T,{type='NONE',val=1,duration=ENUM.BonusDuration.stackGetsTurn})
        return
    end
    arm(server,battle,holder)
end
local function distance(x,y,a,b)
    local dq=x-math.floor((y+1)/2)-a+math.floor((b+1)/2)
    local dr=y-b
    return (math.abs(dq)+math.abs(dr)+math.abs(dq+dr))/2
end
-- Preserve the axial offset from the front hex, including across odd/even rows.
-- The original cell wins when the machine stays put. Each ground step translates it.
local function preferred(holder,origin)
    local x,y=origin%wide,math.floor(origin/wide)
    local stored=first(holder,'NONE',S)
    local live=holder:getPosition()
    if stored and live:isAvailable() then
        local before=stored-1
        local oldX,oldY=before%wide,math.floor(before/wide)
        local function q(a,b) return a-math.floor((b+1)/2) end
        local shift=q(live:getX(),live:getY())-q(oldX,oldY)
        local newY=y+live:getY()-oldY
        return q(x,y)+shift+math.floor((newY+1)/2),newY
    end
    return x,y
end

local function destination(server,battle,unit,holder,origin)
    local list=battle:getAllPossibleHexes()
    local x,y=preferred(holder,origin)
    local best,choices=nil,{}
    for i=1,list:size() do
        local h=list:at(i)
        if h:isAvailable() then
            local steps=distance(x,y,h:getX(),h:getY())
            if (not best or steps<=best) and not battle:getUnitByPos(h,true)
                and battle:isAccessibleForNewUnit(h,unit:getCreature(),unit:getSide()) then
                if steps==0 then return h end
                if not best or steps<best then best,choices=steps,{} end
                choices[#choices+1]=h
            end
        end
    end
    -- No draw on a clear return, a single choice or a completely full board.
    -- The server's seeded stream breaks exact ties once, for both views.
    if #choices<2 then return choices[1] end
    table.sort(choices,function(a,b)
        return a:getY()*wide+a:getX()<b:getY()*wide+b:getX()
    end)
    return choices[server:rngInt(1,#choices)]
end
-- Only the creature's own primary skills are scaled. Hero, artifact and spell
-- contributions keep their values. VCMI rounds retained creature points up.
-- One pair of one-battle modifiers on the original defender. Second and later
-- releases replace the first pair. No count, HP, slot or base stats are edited.
local function weaken(server,battle,unit)
    local previous=first(unit,'PRIMARY_SKILL',ATT)
    if previous and previous<=-75 then return end
    local loss=previous and 75 or 50
    discard(server,battle,unit,'PRIMARY_SKILL',ATT)
    discard(server,battle,unit,'PRIMARY_SKILL',DEF)
    give(server,battle,unit,ATT,{type='PRIMARY_SKILL',subtype='primarySkill.attack',
        val=-loss,valueType='PERCENT_TO_TARGET_TYPE',targetSourceType=ENUM.BonusSource.creatureAbility,icon='devourer/MawBase.png',
        description='@devourer.status.devoured'})
    give(server,battle,unit,DEF,{type='PRIMARY_SKILL',subtype='primarySkill.defence',
        val=-loss,valueType='PERCENT_TO_TARGET_TYPE',targetSourceType=ENUM.BonusSource.creatureAbility})
end
function M.open(server,battle,holder,paid)
    local code=M.held(holder)
    if not code then return end
    if first(holder,'ENCHANTER',E) then
        discard(server,battle,holder,'ENCHANTER',E)
        if not paid then credit(server,battle,holder,-1) end
    end
    local data=math.floor(code/radix)
    local id,origin=math.floor(data/cells),data%cells
    local captive=battle:getUnitByID(id)
    if captive and captive:isGhost() and captive:isAlive() then
        local hex=destination(server,battle,captive,holder,origin)
        if not hex then
            server:appendLog(battle,{append={'devourer.action.blocked'}})
            return -- retry at next activation, preserving the same ID
        end
        -- The release cell has been selected. While still hidden, finish the
        -- client's position update before showing this same stack. UPDATE alone
        -- leaves a cached animation at the original combat position.
        if hex:getY()*wide+hex:getX()~=origin then
            server:moveUnit(battle,captive,hex,true)
            -- Cast animations queue their hits. Let the client finish relocating
            -- the hidden sprite, then vent a short wisp at the real return hex.
            server:showBattleAnimation(battle,{{hex=hex}},'devourer/ReleaseMist','',0.78,false)
        end
        local state=captive:copy()
        state:setGhost(false)
        state:setGhostPending(false)
        state:setPosition(hex)
        server:changeUnit(battle,state,0)
        server:appendLog(battle,{append={paid and 'devourer.action.release' or 'devourer.action.escape'},
            replaceStrings={captive:getCreature():getNameTextID(captive:getCount())}})
        weaken(server,battle,battle:getUnitByID(id))
        server:refreshBattleUnits(battle)
    end
    discard(server,battle,holder,'NONE',H)
    discard(server,battle,holder,'NONE',T)
    discard(server,battle,holder,'NONE',S)
    discard(server,battle,holder,'SPELL_IMMUNITY',P)
end
return M
