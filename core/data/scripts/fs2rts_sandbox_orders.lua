local U = require "fs2rts_util"
local Orders = {}

local function enterRam()
    return false
end

local function ramFrame(helper,target)
    if target==nil then return true end
    local ship=target:get()
    if not U.shipAlive(ship) then return true end
    helper:turnTowardsPoint(ship:getCenterPosition() or ship.Position,false)
    helper.ForwardThrust=1
    return false
end

local ramGoal=mn.LuaAISEXPs["ai-rts-sandbox-ram"]
ramGoal.ActionEnter=enterRam
ramGoal.ActionFrame=ramFrame

local function setTransit(rts,unit,enabled)
    rts:SetShipCommandDiscipline(unit.ship,enabled)
    rts:SetShipTurretLock(unit.ship,enabled)
end

function Orders.release(rts,unit)
    if U.shipValid(unit.ship) then setTransit(rts,unit,false)
    elseif rts.CommandDiscipline then rts.CommandDiscipline[unit.signature]=nil end
    rts:ReleaseMoveWaypoint(unit.signature)
end

local function automatic(rts,unit)
    setTransit(rts,unit,false)
    unit.ship:clearOrders()
    unit.order,unit.stage,unit.target="auto",nil,nil
end

local function reportFallback(rts,state,unit,reason)
    state.battleNotice=unit.class..": "..reason..". Automatic orders active."
    automatic(rts,unit)
end

function Orders.start(rts,state)
    for _,unit in ipairs(state.fleet) do
        if unit.placement.warp then
            unit.ship:clearOrders()
            setTransit(rts,unit,true)
            if not unit.ship:warpIn() then state.battleNotice=unit.class..": warp-in could not start." end
        end
    end
end

function Orders.waypointsDone(state,ship)
    local unit=state.bySignature[ship:getSignature()]
    if unit and unit.stage=="moving" then unit.arrived=true end
end

local function startMove(rts,state,unit)
    local point=rts:GetOrCreateMoveWaypoint(unit.ship)
    if not U.objectValid(point) then reportFallback(rts,state,unit,"move waypoint unavailable"); return end
    local placement=unit.placement
    point.Position=ba.createVector(placement.wx,0,placement.wz)
    unit.ship:clearOrders()
    setTransit(rts,unit,true)
    if unit.ship:giveOrder(ORDER_WAYPOINTS_ONCE,point,nil,.95) then
        unit.stage="moving"
    else
        reportFallback(rts,state,unit,"move order refused")
    end
end

local function startAttack(rts,state,unit,target)
    unit.ship:clearOrders()
    setTransit(rts,unit,false)
    if unit.ship:giveOrder(ORDER_ATTACK,target,nil,.95) then unit.stage="attacking"
    else reportFallback(rts,state,unit,"attack order refused") end
end

local function startRam(rts,state,unit,target)
    unit.ship:clearOrders()
    setTransit(rts,unit,true)
    local command=string.format('(add-goal "%s" ( ai-rts-sandbox-ram "%s" 100 ))',unit.ship.Name,target.Name)
    if mn.runSEXP(command) then unit.stage="ramming"
    else reportFallback(rts,state,unit,"ram order refused") end
end

function Orders.recordRamContact(state,ship,other)
    local unit=state.bySignature[ship:getSignature()]
    local target=unit and state.byId[unit.placement.target]
    if unit and unit.order=="ram" and unit.stage=="ramming"
        and target and target.ship==other and not other:isArrivingWarp() then
        unit.stage="impact"
    end
end

function Orders.resolveRamContact(state,unit,now)
    if unit.stage~="impact" then return end
    local ship=unit.ship
    if not U.shipAlive(ship) then unit.stage=nil; return end
    local radius=math.ceil(ship.Radius)
    local shockwaveSpeed=1000
    local damage=math.floor(math.max(100,math.min(10000,ship.HitpointsMax)))
    local options=string.format(
        '(set-explosion-option "%s" "damage" %d "inner radius" %d "outer radius" %d "shockwave speed" %d)',
        ship.Name,damage,radius,radius*2,shockwaveSpeed)
    if not mn.runSEXP(options) then state.battleNotice=unit.class..": kamikaze blast setup failed." end
    unit.stage="detonated"
    if ship:kill(ship) then
        ship:setTimeUntilExplosion(.1)
        state.blastUntil=math.max(state.blastUntil or 0,now+.2+radius*2/shockwaveSpeed)
    end
end

function Orders.update(rts,state,unit)
    if unit.ship:isArrivingWarp() then return end
    if unit.order=="auto" then return end
    if unit.order=="move" then
        if unit.arrived then automatic(rts,unit)
        elseif unit.stage~="moving" then startMove(rts,state,unit) end
        return
    end
    local other=state.byId[unit.placement.target]
    local target=other and other.ship
    if not U.shipAlive(target) then automatic(rts,unit); return end
    if unit.order=="ram" and target:isArrivingWarp() then
        if unit.stage~="waiting" then
            setTransit(rts,unit,true)
            unit.ship:clearOrders()
            unit.ship:giveOrder(ORDER_STAY_STILL,nil,nil,.95)
            unit.stage="waiting"
        end
        return
    end
    if unit.order=="ram" then
        if unit.stage~="ramming" then startRam(rts,state,unit,target) end
    elseif unit.stage~="attacking" then
        startAttack(rts,state,unit,target)
    end
end

function Orders.engageNearest(rts,unit,enemies)
    if unit.order~="auto" or unit.ship:isArrivingWarp() or U.shipAlive(unit.target) then return end
    local target,nearest
    for _,enemy in ipairs(enemies) do
        local distance=unit.ship.Position:getDistance(enemy.ship.Position)
        if not nearest or distance<nearest then target,nearest=enemy.ship,distance end
    end
    if not target then return end
    unit.ship:clearOrders()
    setTransit(rts,unit,false)
    if unit.ship:giveOrder(ORDER_ATTACK,target,nil,.95) then unit.target=target end
end

return Orders
