local RTS = require "fs2rts_state"
local U = require "fs2rts_util"

local function cellKey(x,y,z)
    return string.format("%d:%d:%d",x,y,z)
end

function RTS:GetFogContacts()
    local now=mn.getMissionTime()
    if self.FogContacts and now<self.NextFogScan then return self.FogContacts end
    local range=self.Config.Environment.SensorRange
    local contacts={grid={},seen={},rocks={}}
    if self.AsteroidFieldActive then
        for rock in mn.getAsteroidList() do
            if rock:isValid() then
                local p=rock.Position
                contacts.rocks[#contacts.rocks+1]={x=p.x,y=p.y,z=p.z,radius=rock.Radius*0.8}
            end
        end
    end
    for _,ship in ipairs(self:GetShipList()) do
        if U.shipAlive(ship) and ship.Name~=self.Config.ObserverShip then
            local faction=self:GetFactionKey(ship)
            if faction then
                local p=ship.Position
                local key=cellKey(math.floor(p.x/range),math.floor(p.y/range),math.floor(p.z/range))
                local cell=contacts.grid[key]
                if not cell then cell={}; contacts.grid[key]=cell end
                local sensors=cell[faction]
                if not sensors then sensors={}; cell[faction]=sensors end
                sensors[#sensors+1]={x=p.x,y=p.y,z=p.z}
            end
        end
    end
    self.FogContacts=contacts
    self.NextFogScan=now+self.Config.Environment.SensorRefreshSeconds
    return contacts
end

local function hasClearSensorLine(rocks,sensor,dx,dy,dz,distanceSquared)
    if distanceSquared==0 then return true end
    for _,rock in ipairs(rocks) do
        local rx,ry,rz=rock.x-sensor.x,rock.y-sensor.y,rock.z-sensor.z
        local along=(rx*dx+ry*dy+rz*dz)/distanceSquared
        if along>0 and along<1 then
            local x,y,z=rx-along*dx,ry-along*dy,rz-along*dz
            if x*x+y*y+z*z<=rock.radius*rock.radius then return false end
        end
    end
    return true
end

function RTS:IsPointObserved(faction,position)
    if not self.FogOfWarActive then return true end
    if not faction or not position then return false end
    local range=self.Config.Environment.SensorRange
    local rangeSquared=range*range
    local x,y,z=position.x,position.y,position.z
    local cx,cy,cz=math.floor(x/range),math.floor(y/range),math.floor(z/range)
    local contacts=self:GetFogContacts()
    local grid=contacts.grid
    for i=cx-1,cx+1 do
        for j=cy-1,cy+1 do
            for k=cz-1,cz+1 do
                local cell=grid[cellKey(i,j,k)]
                local sensors=cell and cell[faction]
                if sensors then
                    for _,sensor in ipairs(sensors) do
                        local dx,dy,dz=x-sensor.x,y-sensor.y,z-sensor.z
                        local distanceSquared=dx*dx+dy*dy+dz*dz
                        if distanceSquared<=rangeSquared
                            and hasClearSensorLine(contacts.rocks,sensor,dx,dy,dz,distanceSquared) then return true end
                    end
                end
            end
        end
    end
    return false
end

function RTS:IsContactVisible(faction,ship)
    if not self.FogOfWarActive then return true end
    if not faction or not U.shipValid(ship) then return false end
    if self:GetFactionKey(ship)==faction or self:IsCommandStation(ship) then return true end
    local contacts=self:GetFogContacts()
    local id=ship:getSignature()
    local seen=contacts.seen[id]
    if not seen then seen={}; contacts.seen[id]=seen end
    if seen[faction]==nil then seen[faction]=self:IsPointObserved(faction,ship.Position) end
    return seen[faction]
end

function RTS:CanEngageContact(attacker,target)
    return self:CanAutoEngage(attacker,target)
        and (not self.FogOfWarActive or self:IsContactVisible(self:GetFactionKey(attacker),target))
end

function RTS:HoldAfterContactLoss(ship)
    local id=ship:getSignature()
    if not self:IsMovableFriendly(ship) or self.PossessedSignature==id
        or (self.FleetServices and self.FleetServices[id]) then return false end
    local hold={kind="hold"}
    if self.FleetServiceRequests and self.FleetServiceRequests[id] then
        self.UserOrders[id]=hold
        self:DropPursuit(id)
    else
        self:SetUserOrder(ship,hold)
    end
    self:HoldShip(ship,0.95)
    self:SetStatus("Contact lost. Attack group holding position.",2)
    return true
end

local function lostContact(rts,id)
    local target=rts:FindShipBySignature(id)
    return U.shipAlive(target) and not rts:IsContactVisible("BLUE",target)
end

function RTS:UpdateLostAttackContacts()
    if not self.FogOfWarActive then return end
    for id,order in pairs(self.UserOrders) do
        if (order.kind=="attack" or order.kind=="attack_wing") and lostContact(self,order.targetSignature) then
            local ship=self:FindShipBySignature(id)
            if U.shipAlive(ship) then self:HoldAfterContactLoss(ship) end
        end
    end
    for id,target in pairs(self.EngageTargets or {}) do
        if lostContact(self,target) then
            local ship=self:FindShipBySignature(id)
            local order=self.UserOrders[id]
            self.EngageTargets[id]=nil
            if U.shipAlive(ship) and self.PossessedSignature~=id then
                if order and order.kind=="engage" then self:EngageShip(ship,0.95)
                elseif not order and self.PolicyApplied[id]=="ENGAGE" then self:ApplyPolicyToShip(ship,true) end
            end
        end
    end
    if not self.AutoPlayerMode and self.GlobalPolicy=="STANDOFF" then
        for id,target in pairs(self.PolicyDefend or {}) do
            if lostContact(self,target) then
                self.PolicyDefend[id]=nil
                local ship=self:FindShipBySignature(id)
                if U.shipAlive(ship) and not self.UserOrders[id] and self.PossessedSignature~=id
                    and not (self.FleetServices and self.FleetServices[id]) then
                    self:DropPursuit(id)
                    self:ApplyPolicyToShip(ship,true)
                end
            end
        end
    end
end

return RTS
