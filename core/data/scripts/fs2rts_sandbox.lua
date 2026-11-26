local RTS = require "fs2rts_state"
local U = require "fs2rts_util"
local Layout = require "fs2rts_sandbox_layout"
local Map = require "fs2rts_sandbox_map"
local Orders = require "fs2rts_sandbox_orders"

local limit,extent=Layout.limit,Layout.extent
local mapPoint,worldPoint=Map.project,Map.world

local teamNames = {"friendly", "hostile"}
local colors = {{91,205,255}, {255,105,100}}
local researchShip="GTSC Faustus"

-- The scene picker is the setup screen's own and edits SetupFogOfWar, SetupAsteroids and SetupBackdropChoice. The
-- sandbox starts with all three off and hands the setup screen's choices back when it closes.
local function takeSceneFields(rts,state)
    state.setupScene={fog=rts.SetupFogOfWar,rocks=rts.SetupAsteroids,backdrop=rts.SetupBackdropChoice}
    rts.SetupFogOfWar,rts.SetupAsteroids,rts.SetupBackdropChoice=false,false,"OFF"
end

function RTS:RestoreSetupScene()
    local state=self.Sandbox
    local saved=state and state.setupScene
    if not saved then return end
    self.SetupFogOfWar,self.SetupAsteroids,self.SetupBackdropChoice=saved.fog,saved.rocks,saved.backdrop
    state.setupScene=nil
end

local function rockClearings(state)
    local circles,reach={},0
    for _,entry in ipairs(state.fleet) do
        local ship=entry.ship
        local position,radius=ship.Position,ship.Radius or 50
        circles[#circles+1]={position=position,clearance=radius+400}
        reach=math.max(reach,math.sqrt(position.x^2+position.z^2)+radius)
    end
    return circles,reach
end

-- Fog, the nebula backdrop and the rock field exist only while a battle runs, so the editor stays clear and a
-- replay builds them again.
local function applyScene(rts,state)
    if not rts:SupportsBattleTerrain() then return end
    local problems={}
    if rts.SetupFogOfWar then
        mn.runSEXP(string.format("(mission-set-nebula 1 %d)",rts.Config.Environment.SensorRange))
        state.sceneFog=mn.isNebula()==true
        if not state.sceneFog then problems[#problems+1]="FOG UNAVAILABLE" end
    end
    if rts.SetupBackdropChoice~="OFF" and not rts:SetNebulaBackdrop(rts.SetupBackdropChoice,true) then
        problems[#problems+1]="NEBULA BACKDROP UNAVAILABLE"
    end
    if rts.SetupAsteroids then
        local circles,reach=rockClearings(state)
        rts:CreateAsteroidField(circles,reach,math.max(5000,math.min(extent,reach+3000)))
        if not rts.AsteroidFieldActive then problems[#problems+1]="ASTEROIDS UNAVAILABLE" end
    end
    if #problems>0 then state.battleNotice=table.concat(problems,"  //  ") end
end

local function clearScene(rts,state)
    if rts.AsteroidFieldActive then
        rts.AsteroidFieldActive=false
        rts.AsteroidFieldCleanupPending=true
    end
    if state.sceneFog then
        mn.runSEXP(string.format("(mission-set-nebula 0 %d)",rts.Config.Environment.SensorRange))
        state.sceneFog=nil
    end
    rts:ClearNebulaBackdrop()
end

local function catalog(rts)
    local list, seen, roles = {}, {}, {}
    for _, roster in ipairs({rts.Config.ProductionClasses, rts.Config.AI.BlueRoster, rts.Config.AI.RedRoster, rts.Config.AI.GoldRoster}) do
        for _, entry in ipairs(roster) do
            local name = entry.class
            if not seen[name] and U.objectValid(tb.ShipClasses[name]) then
                seen[name] = true
                roles[name] = entry.role or "ship"
                list[#list+1] = name
            end
        end
    end
    if not seen[researchShip] and U.objectValid(tb.ShipClasses[researchShip]) then
        list[#list+1]=researchShip
        seen[researchShip],roles[researchShip]=true,"research"
    end
    table.sort(list)
    return list, seen, roles
end

local sortLabels={"NAME A-Z","NAME Z-A","ROLE"}
local function refreshRoster(state)
    state.visible={}
    for _,name in ipairs(state.filters[state.filter].ships) do
        if state.role==1 or state.roles[name]==state.roleChoices[state.role] then
            state.visible[#state.visible+1]=name
        end
    end
    table.sort(state.visible,function(a,b)
        if state.sort==3 and state.roles[a]~=state.roles[b] then return state.roles[a]<state.roles[b] end
        if state.sort==2 then return a>b end
        return a<b
    end)
    local keep=false
    for _,name in ipairs(state.visible) do if name==state.ship then keep=true; break end end
    if not keep then state.ship=state.visible[1] end
    state.row=1
end

function RTS:OpenSandbox()
    local classes, allowed, roles = catalog(self)
    if #classes == 0 then self:SetStatus("No sandbox ships available",4); return end
    self:ClearSetupBackdrop()
    self:ClearInputGestures()
    self.EnvironmentPicker=false
    self.SetupColorPicker=nil
    local filters={{label="ALL",ships=classes}}
    for _,key in ipairs(self.Config.FactionChoices) do
        local profile=self.Config.FactionProfiles[key]
        if profile then
            local ships={}
            for _,name in ipairs(profile.classes or {}) do
                if allowed[name] then ships[#ships+1]=name end
            end
            if key=="GTA" and allowed[researchShip] then ships[#ships+1]=researchShip end
            if #ships>0 then filters[#filters+1]={label=key:gsub("GTI_","GTI "),ships=ships} end
        end
    end
    local roleChoices, seenRoles={"all"},{}
    for _,role in pairs(roles) do
        if not seenRoles[role] then seenRoles[role]=true; roleChoices[#roleChoices+1]=role end
    end
    table.sort(roleChoices)
    self.Sandbox = {allowed=allowed, roles=roles, filters=filters, filter=1, roleChoices=roleChoices, role=1, sort=1, row=1,
        ship=classes[1], layout={}, heading=0, side=1, slot=1, zoom=1, cx=0, cz=0,
        phase="edit",buttons={},radii={},nextId=1,selection={},selected={},status="Select a ship and click the grid to place it."}
    takeSceneFields(self,self.Sandbox)
    refreshRoster(self.Sandbox)
end

local function removeFleet(rts,state)
    for _, unit in ipairs(state.fleet or {}) do
        Orders.release(rts,unit)
        if U.shipValid(unit.ship) then unit.ship:vanish() end
    end
    state.fleet,state.byId,state.bySignature=nil,nil,nil
end

function RTS:LeaveSandboxBattle()
    local state=self.Sandbox
    if self.BattleCamActive then self:StopBattleCam() end
    self:ClearInputGestures()
    self.FreeCamActive=false
    self.KeyDown={}
    if state.phase=="edit" then
        self:RestoreSetupScene()
        self.EnvironmentPicker=false
        self.Sandbox=nil
    else
        state.speedMenu=false
        if self.Paused then
            self.PausedTimeScale=1
            self:SetPaused(false)
        elseif self.TimeScale~=1 then self:SetTimeScale(1) end
        removeFleet(self,state)
        clearScene(self,state)
        self:InvalidateShipList()
        state.phase="edit"
        state.result=nil
        state.status="Edit the layout or run it again."
    end
end

function RTS:StartSandboxBattle()
    local state=self.Sandbox
    local counts={0,0}
    for _,unit in ipairs(state.layout) do counts[unit.side]=counts[unit.side]+1 end
    if counts[1]==0 or counts[2]==0 then state.status="Place at least one ship on each side."; return end
    if not self:HasShipCapacity(#state.layout) then state.status="Engine ship capacity reached."; return end

    local conflicts,missing=Layout.conflicts(state)
    if not conflicts then state.status="Could not load "..missing; return end
    if #conflicts>0 then state.status="Drag overlapping ships apart before starting."; return end

    state.fleet,state.byId,state.bySignature={},{},{}
    state.run=(state.run or 0)+1
    for i,unit in ipairs(state.layout) do
        local angle=math.rad(unit.heading)
        local forward=ba.createVector(math.cos(angle),0,math.sin(angle))
        local ship=mn.createShip("Sandbox "..state.run.."-"..i,tb.ShipClasses[unit.class],
            ba.createOrientationFromVectors(forward),ba.createVector(unit.x,0,unit.z),mn.Teams[teamNames[unit.side]],true)
        if not U.shipValid(ship) then
            removeFleet(self,state)
            state.status="Could not spawn "..unit.class
            return
        end
        local signature=ship:getSignature()
        local entry={side=unit.side,ship=ship,signature=signature,class=unit.class,placement=unit,order=unit.order}
        state.fleet[#state.fleet+1]=entry
        state.byId[unit.id],state.bySignature[signature]=entry,entry
        self:EnableFullArsenal(ship)
    end
    state.phase="battle"
    state.nextOrders=0
    state.blastUntil=nil
    state.mapView=false
    state.status=""
    state.battleNotice=nil
    applyScene(self,state)
    Map.cancel(state)
    Orders.start(self,state)
    self:SetTimeScale(1)
end

function RTS:UpdateSandbox(dt,now)
    -- A replay with rocks waits a couple of frames: the engine removes the old field between frames.
    local restart=self.Sandbox.restartIn
    if restart then
        self.Sandbox.restartIn=restart-1
        if restart<=1 then self.Sandbox.restartIn=nil; self:StartSandboxBattle() end
    end
    self:SetRTSInputMode()
    self:DisarmObserverWeapons()
    if self.BattleCamActive then
        self:UpdateBattleCam()
    else
        gr.setCamera(self.Camera)
        if self.Sandbox.phase~="edit" then self:UpdateCameraInput(dt) end
    end
    local state=self.Sandbox
    if state.phase~="battle" or self.Paused then return end
    for _,unit in ipairs(state.fleet) do
        Orders.resolveRamContact(state,unit,now)
        if (unit.order~="auto" or unit.placement.warp) and U.shipAlive(unit.ship) then
            Orders.update(self,state,unit)
        end
    end
    if now<state.nextOrders then return end
    state.nextOrders=now+2
    local alive={{},{}}
    for _,unit in ipairs(state.fleet) do
        if U.shipAlive(unit.ship) then alive[unit.side][#alive[unit.side]+1]=unit end
    end
    if #alive[1]==0 or #alive[2]==0 then
        if now<(state.blastUntil or 0) then return end
        for _,unit in ipairs(state.fleet) do
            if unit.stage=="detonated" and U.shipValid(unit.ship) then return end
        end
        state.phase="result"
        state.speedMenu=false
        state.result=#alive[1]>0 and "BLUE WINS" or (#alive[2]>0 and "RED WINS" or "DRAW")
        return
    end
    for side=1,2 do
        for _,unit in ipairs(alive[side]) do
            Orders.engageNearest(self,unit,alive[3-side])
        end
    end
end

function RTS:OnSandboxShipCollision(ship,other)
    local state=self.Sandbox
    if state and state.phase=="battle" and U.shipValid(ship) and U.shipValid(other) then
        Orders.recordRamContact(state,ship,other)
    end
end

function RTS:OnSandboxWaypointsDone(ship)
    if self.Sandbox.phase=="battle" and U.shipValid(ship) then Orders.waypointsDone(self.Sandbox,ship) end
end

local function button(rts,state,key,label,x,y,w,active,enabled)
    local rect={x1=x,y1=y,x2=x+w,y2=y+26}
    if enabled~=false then state.buttons[key]=rect end
    rts:DrawButton(rect,label,enabled~=false,active,false,true)
end

function RTS:ZoomSandboxMap(delta,x,y)
    local state=self.Sandbox
    if not state.map then return end
    local wx,wz=worldPoint(state,x,y)
    state.zoom=math.max(1,math.min(8,state.zoom*1.35^delta))
    local nx,nz=worldPoint(state,x,y)
    local bound=extent-extent/state.zoom
    state.cx=math.max(-bound,math.min(bound,state.cx+wx-nx))
    state.cz=math.max(-bound,math.min(bound,state.cz+wz-nz))
end

function RTS:OnSandboxWheel(delta,x,y)
    local state=self.Sandbox
    if state.gesture then return true end
    if (state.phase=="edit" or state.mapView) and self:PointInside(state.map,x,y) then
        self:ZoomSandboxMap(delta,x,y)
        return true
    end
    if state.phase=="edit" then
        if self:PointInside(state.rosterRect,x,y) then
            state.row=state.row-(delta>0 and 3 or -3)
        end
        return true
    end
    return state.mapView or self.BattleCamActive
end

function RTS:ToggleSandboxCinematic()
    if self.BattleCamActive then self:StopBattleCam(); return end
    if self.Sandbox.phase=="edit" then return end
    self.Sandbox.speedMenu=false
    self.Sandbox.mapView=false
    self.FreeCamActive=false
    self.BattleCamActive=true
    self.BattleCamSignature=nil
    self.BattleCamTargetSignature=nil
    self.BattleCamShotUntil=0
end

local orderNames={auto="Auto",attack="Attack",move="Move then attack",ram="Kamikaze"}
local orderPrompts={attack="Click an enemy to attack.",move="Click the destination on the map.",ram="Click a kamikaze target."}

local function selectionSummary(state)
    local order,side,warp
    for i,unit in ipairs(state.selection) do
        if i==1 then order,side,warp=unit.order,unit.side,unit.warp==true
        else
            if order~=unit.order then order="mixed" end
            if side~=unit.side then side=0 end
            if warp~=(unit.warp==true) then warp="mixed" end
        end
    end
    return order,side,warp
end

local function drawOrders(rts,state,panel,y,width)
    local order,side,warp=selectionSummary(state)
    local count=#state.selection
    local placing=state.ship and "Click map to place "..state.ship.."." or "Choose a ship from the roster."
    local status=state.pick and orderPrompts[state.pick] or count==0 and placing
        or count.." selected  /  "..(orderNames[order] or "Mixed orders")
    gr.setColor(194,226,241,255)
    rts:DrawTextLine(status,panel,y,width)
    local sameSide=side~=nil and side~=0
    button(rts,state,"auto","AUTO",panel,y+17,82,not state.pick and order=="auto",count>0)
    button(rts,state,"attack","ATTACK",panel+88,y+17,82,state.pick=="attack" or order=="attack",sameSide)
    button(rts,state,"move","MOVE THEN ATTACK",panel+176,y+17,188,state.pick=="move" or order=="move",count>0)
    button(rts,state,"ram","KAMIKAZE",panel,y+47,170,state.pick=="ram" or order=="ram",sameSide)
    local warpLabel=count==0 and "WARP IN" or warp=="mixed" and "WARP IN: MIXED" or warp and "WARP IN: ON" or "WARP IN: OFF"
    button(rts,state,"warp",warpLabel,panel+176,y+47,188,warp==true,count>0)
end

local function crowdedMarker(rts,state,unit,x,y)
    for _,other in ipairs(state.layout) do
        if other~=unit then
            local ox,oy=mapPoint(state,state.map,other.x,other.z)
            if rts:PointInside(state.map,ox,oy) and math.abs(x-ox)<128 and math.abs(y-oy)<13 then return true end
        end
    end
    return false
end

local function speedLabel(scale)
    return tostring(scale).."X"
end

local function drawSpeedOptions(rts,state,x,y)
    if not state.speedMenu then return end
    button(rts,state,"speedPause","PAUSE",x,y,84,rts.Paused==true)
    for i,scale in ipairs(rts:GetTimeScaleSteps()) do
        button(rts,state,"speed"..i,speedLabel(scale),x,y+i*26,84,not rts.Paused and rts.TimeScale==scale)
    end
end

local function handleSpeedClick(rts,state,x,y)
    local trigger=state.buttons.speedMenu
    if rts:PointInside(trigger,x,y) then
        state.speedMenu=not state.speedMenu
        return true
    end
    if not state.speedMenu then return false end
    state.speedMenu=false
    if rts:PointInside(state.buttons.speedPause,x,y) then
        rts:SetPaused(true)
        return true
    end
    for i,scale in ipairs(rts:GetTimeScaleSteps()) do
        if rts:PointInside(state.buttons["speed"..i],x,y) then
            if rts.Paused then
                rts.PausedTimeScale=scale
                rts:SetPaused(false)
            else rts:SetTimeScale(scale) end
            break
        end
    end
    return true
end

function RTS:DrawSandboxHealth(sw,sh)
    if self.HideShipHealth then return end
    self:BeginFrameProjection()
    for _,unit in ipairs(self.Sandbox.fleet) do
        if U.shipAlive(unit.ship) then self:DrawProjectedShipHealth(unit.ship,sw,sh) end
    end
end

function RTS:DrawSandbox()
    local state=self.Sandbox
    local sw,sh=gr.getScreenWidth(),gr.getScreenHeight()
    state.buttons={}
    local size=math.min(680,sh-120,sw-420)
    local x,y=math.max(12,(sw-size-396)/2),math.max(12,(sh-size-78)/2)
    local speedX,speedY
    if state.phase~="edit" then
        x,y=12,10
        speedX,speedY=x+360,y+54
        if self.BattleCamActive then self:DrawBattleCamOverlay(sw,sh); return end
        self.HealthButtonRect=nil
        if self.FreeCamActive then state.speedMenu=false; self:DrawSandboxHealth(sw,sh); return end
        if not state.mapView then self:DrawSandboxHealth(sw,sh) end
        gr.setColor(3,12,21,225); gr.drawRectangle(x,y,x+560,y+85,true)
        gr.setColor(224,243,255,255)
        gr.drawString(state.result or "SANDBOX // BATTLE IN PROGRESS",x+8,y+5)
        button(self,state,"back","EDIT LAYOUT",x+8,y+27,120)
        button(self,state,"view",state.mapView and "3D VIEW" or "MAP VIEW",x+135,y+27,100)
        button(self,state,"cinematic","CINEMATIC",x+242,y+27,110)
        if state.phase=="result" then
            button(self,state,"replay","REPLAY",x+360,y+27,84)
        else
            local label=self.Paused and "PAUSED" or speedLabel(self.TimeScale or 1)
            button(self,state,"speedMenu",label.."  V",speedX,y+27,84,state.speedMenu)
        end
        self:DrawHealthToggle(x+451,y+27,100,26)
        gr.setColor(180,206,222,255)
        self:DrawTextLine(state.battleNotice or "WASD: PAN   RIGHT DRAG: ORBIT   WHEEL: ZOOM   C: CINEMATIC",x+8,y+62,540)
        if not state.mapView then drawSpeedOptions(self,state,speedX,speedY); return end
        y=y+94
        size=math.min(size,sh-y-52)
    else
        local panel,w=x+size+20,364
        gr.setColor(3,12,21,240); gr.drawRectangle(x,y,x+size+395,y+size+78,true)
        gr.setColor(224,243,255,255); gr.drawString("SANDBOX // BATTLE EDITOR",x+12,y+9)
        button(self,state,"delete","DELETE",panel+w-100,y+4,100,false,#state.selection>0)
        local sceneOn=self.SetupFogOfWar or self.SetupAsteroids or self.SetupBackdropChoice~="OFF"
        button(self,state,"scene","SCENE",panel,y+4,100,sceneOn==true)
        y=y+35
        button(self,state,"side",state.side==1 and "SIDE: BLUE" or "SIDE: RED",panel,y,112)
        local selected=state.selection[1]
        local heading=selected and selected.heading or state.heading
        local degree=state.degreeInput
        local degreeLabel=degree and ("DEG: "..degree.."_") or ((selected and "SHIP DEG: " or "DEG: ")..heading)
        if not degree and #state.selection>1 then
            degreeLabel="SET GROUP DEG"
        end
        button(self,state,"degree",degreeLabel,panel+120,y,152,degree~=nil)
        button(self,state,"flip","FLIP 180",panel+280,y,84)
        for i,filter in ipairs(state.filters) do
            local col,row=(i-1)%5,math.floor((i-1)/5)
            button(self,state,"filter"..i,filter.label,panel+col*73,y+32+row*28,70,state.filter==i)
        end
        local ships=state.visible
        button(self,state,"role","CLASS: "..string.upper(state.roleChoices[state.role]),panel,y+92,177)
        button(self,state,"sort","SORT: "..sortLabels[state.sort],panel+185,y+92,179)
        local rows=math.max(1,math.floor((size-308)/25))
        state.row=math.max(1,math.min(state.row,math.max(1,#ships-rows+1)))
        local top=y+124
        state.rosterRect={x1=panel,y1=top,x2=panel+w,y2=top+rows*25}
        for i=state.row,math.min(#ships,state.row+rows-1) do
            local name=ships[i]
            local ry=top+(i-state.row)*25
            local rect={x1=panel,y1=ry,x2=panel+w,y2=ry+23}
            state.buttons["ship"..i]=rect
            gr.setColor(name==state.ship and 30 or 16,name==state.ship and 105 or 40,58,255)
            gr.drawRectangle(rect.x1,rect.y1,rect.x2,rect.y2,true)
            gr.setColor(224,243,255,255)
            self:DrawTextLine(name,panel+7,ry+4,254)
            self:DrawTextLine(string.upper(state.roles[name]),panel+264,ry+4,97)
        end
        local footer=top+rows*25+4
        button(self,state,"previous","PREV",panel,footer,80)
        button(self,state,"next","NEXT",panel+86,footer,80)
        gr.setColor(180,206,222,255)
        local range=#ships==0 and "NO SHIPS" or state.row.."-"..math.min(#ships,state.row+rows-1).." / "..#ships
        self:DrawTextLine(range.."  |  "..#state.layout.."/"..limit.." placed",panel+175,footer+7,189)
        button(self,state,"slot","SLOT "..state.slot,panel,footer+32,74)
        button(self,state,"save","SAVE",panel+80,footer+32,55)
        button(self,state,"load","LOAD",panel+141,footer+32,55)
        button(self,state,"export","EXPORT",panel+202,footer+32,78)
        button(self,state,"import","IMPORT",panel+286,footer+32,78)
        local clashes=state.conflictCount or 0
        local blocked=clashes>0 or state.geometryStatus~=nil
        button(self,state,"start","START BATTLE",panel,footer+64,176,false,not blocked)
        button(self,state,"back","BACK TO SETUP",panel+184,footer+64,180)
        drawOrders(self,state,panel,footer+96,w)
        local statusY=math.max(y+size+6,footer+170)
        gr.setColor(180,206,222,255)
        local picked=state.selection[1]
        local status=not state.pick and #state.selection==1 and picked.class or state.status
        self:DrawTextLine(state.status~="" and state.status or status,panel,statusY,w)
        if blocked then
            local alert=state.geometryStatus or clashes..(clashes==1 and " overlapping pair" or " overlapping pairs").."  /  Start blocked"
            gr.setColor(255,122,112,255)
            self:DrawTextLine(alert,panel,statusY+15,w)
        end
    end
    local map={x1=x+8,y1=y,x2=x+8+size,y2=y+size}
    state.map=map
    button(self,state,"zoomOut","ZOOM -",x+size-184,y+size+5,84)
    button(self,state,"zoomIn","ZOOM +",x+size-94,y+size+5,84)
    gr.setColor(9,23,36,240); gr.drawRectangle(map.x1,map.y1,map.x2,map.y2,true)
    gr.setColor(41,66,83,255)
    for step=0,8 do
        local offset=size*step/8
        gr.drawLine(map.x1+offset,map.y1,map.x1+offset,map.y2)
        gr.drawLine(map.x1,map.y1+offset,map.x2,map.y1+offset)
    end
    if state.phase=="edit" then
        Map.drawPlacements(self,state,map,colors)
        gr.setColor(180,206,222,255)
        local hint=state.degreeInput and "0-359 degrees. Enter to apply."
            or "Left-drag: move | Alt-drag: copy | Right-drag: rotate"
        self:DrawTextLine(hint,map.x1,y+size+8,size-195)
        self:DrawTextLine("Box select from empty space. Delete removes selection.",map.x1,y+size+23,size-195)
    end
    local targetPick=state.phase=="edit" and (state.pick=="ram" or state.pick=="attack")
    local hovered=targetPick and Map.marker(self,state,io.getMouseX(),io.getMouseY())
    for _,unit in ipairs(state.phase=="edit" and state.layout or state.fleet) do
        local pos=state.phase=="edit" and unit or (U.shipAlive(unit.ship) and unit.ship.Position)
        if pos and math.abs(pos.x)<=extent and math.abs(pos.z)<=extent then
            local px,py=mapPoint(state,map,pos.x,pos.z)
            if self:PointInside(map,px,py) then
            local color=colors[unit.side]
            gr.setColor(color[1],color[2],color[3],255)
            gr.drawRectangle(px-3,py-3,px+3,py+3,true)
            local heading=state.phase=="edit" and math.rad(unit.heading)
            local forward=not heading and unit.ship:getfvec(true) or nil
            local dx,dz=heading and math.cos(heading) or forward.x,heading and math.sin(heading) or forward.z
            gr.drawLine(px,py,px+dx*13,py+dz*13)
            if state.phase=="edit" and state.selected[unit] then
                gr.drawRectangle(px-6,py-6,px+6,py+6,false)
            end
            if state.phase=="edit" and unit.warp then gr.drawCircle(8,px,py,false) end
            if hovered==unit and unit.side~=state.selection[1].side then
                gr.setColor(255,211,118,255)
                gr.drawRectangle(px-8,py-8,px+8,py+8,false)
            end
            local tx=math.max(map.x1+2,math.min(px+7,map.x2-134))
            local label=state.phase=="edit" and crowdedMarker(self,state,unit,px,py) and "#"..unit.id or unit.class
            if state.phase=="edit" and unit.warp then label="W | "..label end
            self:DrawTextLine(label,tx,math.max(map.y1+2,py-13),map.x2-tx-2)
            if state.phase~="edit" and py<=map.y2-10 then
                self:DrawHullBarForShip(unit.ship,tx,py,math.min(tx+45,map.x2-2),py+9)
            end
            end
        end
    end
    local scale=size*state.zoom/(2*extent)
    local km=scale*5000<=155 and 5 or (scale*2000<=155 and 2 or 1)
    local scaleX,scaleY=map.x1+4,map.y2+(state.phase=="edit" and 38 or 22)
    local scaleEnd=scaleX+scale*1000*km
    gr.setColor(180,206,222,255)
    gr.drawLine(scaleX,scaleY,scaleEnd,scaleY)
    gr.drawLine(scaleX,scaleY-3,scaleX,scaleY+3)
    gr.drawLine(scaleEnd,scaleY-3,scaleEnd,scaleY+3)
    self:DrawTextLine(km.." km",scaleEnd+7,scaleY-7,54)
    if speedX then drawSpeedOptions(self,state,speedX,speedY) end
    if self.EnvironmentPicker and state.phase=="edit" then self:DrawFleetLifeOverlay(sw,sh) end
end

local function setHeading(state,heading)
    state.heading=heading%360
    for _,unit in ipairs(state.selection) do unit.heading=state.heading end
end

local function flip(state)
    state.heading=(state.heading+180)%360
    for _,unit in ipairs(state.selection) do unit.heading=(unit.heading+180)%360 end
end

local function setOrder(state,order,target,wx,wz)
    for _,unit in ipairs(state.selection) do Layout.setOrder(unit,order,target,wx,wz) end
    state.pick=nil
    state.status=orderNames[order].." assigned to "..#state.selection.." ship(s)."
end

local function pickOrder(rts,state,x,y)
    if state.pick=="move" then
        local wx,wz=worldPoint(state,x,y)
        setOrder(state,"move",nil,math.floor(wx+.5),math.floor(wz+.5))
        return
    end
    local enemy=Map.marker(rts,state,x,y)
    if not enemy or enemy.side==state.selection[1].side then
        state.status="Choose a marker on the opposing side."
        return
    end
    setOrder(state,state.pick,enemy.id)
end

local function removePlacements(state,placements)
    local removed,ids=0,{}
    for i=#state.layout,1,-1 do
        local unit=state.layout[i]
        if placements[unit] then
            ids[unit.id]=true
            table.remove(state.layout,i)
            removed=removed+1
        end
    end
    if removed==0 then return end
    local resets=0
    for _,unit in ipairs(state.layout) do
        if unit.target and ids[unit.target] then Layout.setOrder(unit,"auto"); resets=resets+1 end
    end
    local selection={}
    for _,unit in ipairs(state.selection) do
        if not placements[unit] then selection[#selection+1]=unit end
    end
    Map.select(state,selection)
    state.degreeInput=nil
    state.status=removed==1 and "Ship removed." or removed.." ships removed."
    if resets>0 then state.status=state.status.." "..resets.." orders reset to Auto." end
end

function RTS:DeleteSandboxSelection()
    local state=self.Sandbox
    if not state or state.phase~="edit" or #state.selection==0 then return end
    self:CancelSandboxAction()
    removePlacements(state,state.selected)
end

function RTS:CancelSandboxAction()
    local state=self.Sandbox
    if state.speedMenu then state.speedMenu=false; return true end
    if state.phase~="edit" or not (state.gesture or state.pick) then return false end
    if state.gesture then state.skipMapRelease=state.gesture.button end
    Map.cancel(state)
    state.status="Action cancelled."
    return true
end

function RTS:HandleSandboxDegreeKey(key)
    local state=self.Sandbox
    if not state or state.degreeInput==nil then return false end
    self.SandboxDegreeOverride=key
    local digit=key:match("^(%d)$") or key:match("^Pad (%d)$")
    if digit then
        if #state.degreeInput<3 then state.degreeInput=state.degreeInput..digit end
    elseif key=="Backspace" then state.degreeInput=state.degreeInput:sub(1,-2)
    elseif key=="Enter" or key=="Pad Enter" then
        local value=tonumber(state.degreeInput)
        if value and value<360 then
            setHeading(state,value)
            state.degreeInput=nil
            state.status="Facing set to "..value.." degrees."
        else state.status="Enter a heading from 0 to 359." end
    elseif key=="Esc" or key=="Escape" then state.degreeInput=nil end
    return true
end

local function loadIntoEditor(state,layout,nextId,resets,success,failure)
    if not layout then state.status=failure; return end
    state.layout,state.nextId=layout,(nextId-1)%2147483646+1
    state.pick=nil; state.degreeInput=nil; Map.select(state,{})
    state.status=resets==0 and success or success.." "..resets.." orders reset to Auto."
end

function RTS:HandleSandboxClick(x,y,mouseButton)
    local state=self.Sandbox
    if bit.checkBit(mouseButton,1) then self.RightDrag=nil end
    if self.FreeCamActive then return end
    if self.EnvironmentPicker then
        if bit.checkBit(mouseButton,0) then self:HandleFleetLifeClick(x,y) end
        return
    end
    if state.phase=="battle" and bit.checkBit(mouseButton,0) and handleSpeedClick(self,state,x,y) then return end
    if bit.checkBit(mouseButton,0) and (state.phase~="edit")
        and self:PointInside(self.HealthButtonRect,x,y) then
        self:ToggleShipHealth()
        return
    end
    if self.BattleCamActive then
        if bit.checkBit(mouseButton,0) then self:StopBattleCam() end
        return
    end
    if state.phase=="edit" then
        if state.skipMapRelease and bit.checkBit(mouseButton,state.skipMapRelease) then
            state.skipMapRelease=nil
            return
        end
        if state.gesture then
            if bit.checkBit(mouseButton,state.gesture.button) then
                if Map.release(self,state,x,y)=="pick" then pickOrder(self,state,x,y) end
            elseif bit.checkBit(mouseButton,1) then
                self:CancelSandboxAction()
            end
            return
        end
    end
    if bit.checkBit(mouseButton,0) then
        for key,rect in pairs(state.buttons) do
            if self:PointInside(rect,x,y) then
                local filter=tonumber(key:match("^filter(%d+)$"))
                local ship=tonumber(key:match("^ship(%d+)$"))
                if key~="degree" then state.degreeInput=nil end
                if key=="back" then self:LeaveSandboxBattle()
                elseif key=="delete" then self:DeleteSandboxSelection()
                elseif key=="start" then self:StartSandboxBattle()
                elseif key=="scene" then self.EnvironmentPicker=true; state.pick=nil
                elseif key=="replay" then
                    local hadRocks=self.AsteroidFieldActive
                    self:LeaveSandboxBattle()
                    if hadRocks then state.restartIn=2 else self:StartSandboxBattle() end
                elseif key=="view" then state.mapView=not state.mapView
                elseif key=="cinematic" then self:ToggleSandboxCinematic()
                elseif key=="zoomIn" or key=="zoomOut" then
                    local map=state.map
                    self:ZoomSandboxMap(key=="zoomIn" and 1 or -1,(map.x1+map.x2)/2,(map.y1+map.y2)/2)
                elseif key=="side" then state.side=3-state.side; Map.select(state,{}); state.pick=nil
                elseif key=="slot" then state.slot=state.slot%3+1
                elseif key=="previous" then state.row=state.row-6
                elseif key=="next" then state.row=state.row+6
                elseif key=="degree" then state.degreeInput=""
                elseif key=="flip" then flip(state)
                elseif key=="auto" then setOrder(state,"auto")
                elseif orderPrompts[key] then state.pick=state.pick~=key and key or nil; state.status=""
                elseif key=="warp" then
                    local _,_,warp=selectionSummary(state)
                    for _,unit in ipairs(state.selection) do unit.warp=warp~=true end
                    state.pick=nil
                elseif key=="role" then state.role=state.role%#state.roleChoices+1; refreshRoster(state)
                elseif key=="sort" then state.sort=state.sort%#sortLabels+1; refreshRoster(state)
                elseif filter then state.filter=filter; state.role=1; Map.select(state,{}); state.pick=nil; refreshRoster(state)
                elseif ship then state.ship=state.visible[ship]; Map.select(state,{}); state.pick=nil
                elseif key=="save" then state.status=Layout.save(state) and "Layout saved." or "Save failed."
                elseif key=="export" then
                    state.status=Layout.export(state) and "Exported data/sandbox-export.txt." or "Export failed."
                elseif key=="import" then
                    local layout,nextId,resets=Layout.import(state)
                    loadIntoEditor(state,layout,nextId,resets,"Layout imported.","Check data/sandbox-import.txt.")
                elseif key=="load" then
                    local _,layout,_,nextId,resets=Layout.saved(state)
                    loadIntoEditor(state,layout,nextId,resets,"Layout loaded.","No valid layout in this slot.")
                end
                return
            end
        end
        if state.phase~="edit" and state.mapView and self:PointInside(state.map,x,y) then
            local wx,wz=worldPoint(state,x,y)
            self.CameraFocus=ba.createVector(wx,0,wz)
            self:UpdateCameraTransform()
            state.mapView=false
        end
    elseif bit.checkBit(mouseButton,1) and state.phase=="edit" and self:PointInside(state.map,x,y) then
        self:CancelSandboxAction()
    end
end

function RTS:OnSandboxMapPress(x,y,button)
    local state=self.Sandbox
    if state.gesture then return end
    if bit.checkBit(button,0) then
        if state.skipMapRelease==0 then state.skipMapRelease=nil end
        Map.press(self,state,x,y,state.alt and "copy" or "move",0)
    elseif bit.checkBit(button,1) then
        if state.skipMapRelease==1 then state.skipMapRelease=nil end
        Map.press(self,state,x,y,"rotate",1)
    end
end

function RTS:OnSandboxMapMove(x,y)
    Map.update(self.Sandbox,x,y)
end
