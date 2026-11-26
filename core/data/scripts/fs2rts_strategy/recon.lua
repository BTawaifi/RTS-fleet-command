local RTS = require "fs2rts_state"
local U = require "fs2rts_util"

local function canScout(rts,group,escort,now)
    if not group or group.role~="fighter" or #group.units<2 or not group.armed or group.minHull<0.70
        or group==escort or group.homeguard or group.defending or group.assaultReserved or group.committed
        or group.target or group.feint or group.luring or U.shipAlive(group.localThreat) then return false end
    local retreatUntil=rts.AIRetreatUntil and rts.AIRetreatUntil[group.id]
    if retreatUntil and retreatUntil>now then return false end
    for _,ship in ipairs(group.units) do
        if not rts:IsAutomaticAIUnit(ship) or (rts.FleetServiceRequests and rts.FleetServiceRequests[ship:getSignature()]) then
            return false
        end
    end
    return true
end

local function approachPoint(rts,kind,home,front,side)
    local a,b=home.Position,front.Position
    local dx,dz=b.x-a.x,b.z-a.z
    local length=math.sqrt(dx*dx+dz*dz)
    if length<1 then return nil end
    local range=rts.Config.Environment.SensorRange
    local back=math.min(length*0.5,range*0.57)
    local flank=math.min(length*0.15,range*0.34)
    local x,z=dx/length,dz/length
    for i=1,2 do
        local point=rts:ClampCommandPoint(U.vec(b.x-x*back-z*flank*side,b.y,b.z-z*back+x*flank*side),500)
        if point and not rts:IsPointObserved(kind,point) then return point,side end
        side=-side
    end
    return nil
end

local function finishRecon(rts,state,kind,reason,now)
    local sortie=state.active
    state.active=nil
    state.nextAt=now+60
    rts:EmitAIEvent("RECON",{faction=kind,action=reason,group=sortie.group,front=sortie.front},now)
end

function RTS:AssignAIRecon(kind,groups,home,bomberEscort,emergency,now)
    if not self.FogOfWarActive then return end
    self.AIRecon=self.AIRecon or {}
    local state=self.AIRecon[kind]
    if not state then state={nextAt=0,side=1}; self.AIRecon[kind]=state end
    local sortie=state.active
    if sortie then
        local scout
        for _,group in ipairs(groups) do if group.id==sortie.group then scout=group; break end end
        local front=self:FindShipBySignature(sortie.front)
        if emergency or not canScout(self,scout,bomberEscort,now) or not U.shipAlive(front)
            or not self:AreEnemies(home,front) then
            finishRecon(self,state,kind,"RECALLED",now)
            return
        end
        local distance=scout.units[1].Position:getDistance(sortie.destination)
        if distance<=1300 then sortie.arrivedAt=sortie.arrivedAt or now end
        if sortie.arrivedAt and now-sortie.arrivedAt>=10 then
            finishRecon(self,state,kind,"SURVEY_COMPLETE",now)
            return
        end
        if distance<sortie.bestDistance-300 then sortie.bestDistance=distance; sortie.progressAt=now end
        if now>=sortie.deadline or (not sortie.arrivedAt and now-sortie.progressAt>=36) then
            finishRecon(self,state,kind,"TIMEOUT",now)
            return
        end
        scout.recon=sortie
        scout.target=home
        scout.mission="RECON"
        return
    end
    if emergency or now<state.nextAt then return end
    local frontGroups={}
    for _,group in ipairs(groups) do
        if group.armed and not group.homeguard and not group.defending and not group.luring
            and not group.feint and group.role~="support" and group.role~="transport" and U.shipAlive(group.primary) then
            local id=group.primary:getSignature()
            frontGroups[id]=(frontGroups[id] or 0)+1
        end
    end
    local scout,destination,side,bestETA
    for _,group in ipairs(groups) do
        local front=group.primary
        if canScout(self,group,bomberEscort,now) and U.shipAlive(front) and self:IsCommandStation(front)
            and (frontGroups[front:getSignature()] or 0)>=2 and self:AreEnemies(home,front) then
            local point,lane=approachPoint(self,kind,home,front,state.side)
            if point then
                local speed=math.abs(group.units[1].Physics.VelocityMax.z)
                local eta=group.units[1].Position:getDistance(point)/math.max(1,speed)
                if speed>1 and (not bestETA or eta<bestETA or (eta==bestETA and group.id<scout.id)) then
                    scout,destination,side,bestETA=group,point,lane,eta
                end
            end
        end
    end
    if not scout then return end
    local front=scout.primary
    local sortieState={group=scout.id,front=front:getSignature(),name=front.Name,
        destination=destination,deadline=now+U.clamp(bestETA*1.8+30,45,210),
        bestDistance=scout.units[1].Position:getDistance(destination),progressAt=now}
    state.active=sortieState
    state.side=-side
    scout.recon=sortieState
    scout.target=home
    scout.mission="RECON"
    self:EmitAIEvent("RECON",{faction=kind,action="DISPATCH",group=scout.id,
        front=sortieState.front,x=destination.x,z=destination.z,deadline=sortieState.deadline},now)
end

function RTS:EstimateAIFrontDefense(kind,target,visibleDefense,now)
    if not self.FogOfWarActive then return visibleDefense end
    self.AIFrontIntel=self.AIFrontIntel or {}
    local intel=self.AIFrontIntel[kind]
    if not intel then intel={}; self.AIFrontIntel[kind]=intel end
    local id=target:getSignature()
    if visibleDefense>0 then
        intel[id]={value=visibleDefense,observedAt=now}
        return visibleDefense
    end
    local last=intel[id]
    if not last then return 0 end
    local age=now-last.observedAt
    if age>=36 then intel[id]=nil; return 0 end
    return last.value*(1-math.max(0,age)/36)
end

return RTS
