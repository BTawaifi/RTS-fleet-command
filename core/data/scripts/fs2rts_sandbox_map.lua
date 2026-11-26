local Layout = require "fs2rts_sandbox_layout"
local Map = {}

local function scale(state,rect)
    return (rect.x2-rect.x1)*state.zoom/(2*Layout.extent)
end

function Map.project(state,rect,x,z)
    local factor=scale(state,rect)
    return (rect.x1+rect.x2)/2+(x-state.cx)*factor,(rect.y1+rect.y2)/2+(z-state.cz)*factor
end

function Map.world(state,x,y)
    local rect=state.map
    local factor=scale(state,rect)
    return state.cx+(x-(rect.x1+rect.x2)/2)/factor,state.cz+(y-(rect.y1+rect.y2)/2)/factor
end

local function clamp(value,minimum,maximum)
    return math.max(minimum,math.min(maximum,value))
end

local function round(value)
    return math.floor(value+.5)
end

function Map.marker(rts,state,x,y)
    local closest,distance=nil,121
    for _,unit in ipairs(state.layout) do
        local px,py=Map.project(state,state.map,unit.x,unit.z)
        if rts:PointInside(state.map,px,py) then
            local squared=(px-x)^2+(py-y)^2
            if squared<distance then closest,distance=unit,squared end
        end
    end
    return closest
end

function Map.select(state,units)
    state.selection,state.selected=units,{}
    for _,unit in ipairs(units) do state.selected[unit]=true end
end

local function beginTransform(state,gesture,unit,mode)
    if not state.selected[unit] then Map.select(state,{unit}) end
    if mode=="copy" and #state.layout+#state.selection>Layout.limit then
        gesture.kind="blocked"
        state.status="Not enough room to copy the selection."
        return
    end
    gesture.kind=mode
    gesture.original={}
    local cx,cz=0,0
    for _,selected in ipairs(state.selection) do
        local subject=selected
        if mode=="copy" then
            subject={side=selected.side,x=selected.x,z=selected.z,class=selected.class,
                heading=selected.heading,order=selected.order,target=selected.target,
                wx=selected.wx,wz=selected.wz,warp=selected.warp}
        end
        gesture.original[#gesture.original+1]={unit=subject,x=subject.x,z=subject.z,
            heading=subject.heading,sourceId=selected.id}
        cx,cz=cx+selected.x,cz+selected.z
    end
    gesture.cx,gesture.cz=cx/#gesture.original,cz/#gesture.original
end

function Map.press(rts,state,x,y,mode,button)
    if not rts:PointInside(state.map,x,y) then return end
    local unit=Map.marker(rts,state,x,y)
    if button==1 then
        if unit and not state.pick then
            state.gesture={kind="rotate",button=button,x=x,y=y,unit=unit}
        end
        return
    end
    state.degreeInput=nil
    local gesture={kind=state.pick and "pick" or "box",button=button,x=x,y=y,unit=unit}
    if unit and not state.pick then beginTransform(state,gesture,unit,mode) end
    state.gesture=gesture
end

local function move(gesture,x,z)
    local dx,dz=round(x-gesture.wx),round(z-gesture.wz)
    local minX,maxX,minZ,maxZ=-2*Layout.extent,2*Layout.extent,-2*Layout.extent,2*Layout.extent
    for _,origin in ipairs(gesture.original) do
        minX,maxX=math.max(minX,-Layout.extent-origin.x),math.min(maxX,Layout.extent-origin.x)
        minZ,maxZ=math.max(minZ,-Layout.extent-origin.z),math.min(maxZ,Layout.extent-origin.z)
    end
    dx,dz=clamp(dx,minX,maxX),clamp(dz,minZ,maxZ)
    for _,origin in ipairs(gesture.original) do origin.unit.x,origin.unit.z=origin.x+dx,origin.z+dz end
end

local function rotate(gesture,x,z)
    local cx,cz=gesture.cx,gesture.cz
    local angle=math.atan2(z-cz,x-cx)
    local group=#gesture.original>1
    local dx,dz=gesture.wx-cx,gesture.wz-cz
    local delta=angle-math.atan2(dz,dx)
    if dx*dx+dz*dz<1 then
        local anchor=gesture.unit
        delta=angle-math.rad(gesture.original[1].heading)
        if group and (anchor.x~=cx or anchor.z~=cz) then delta=angle-math.atan2(anchor.z-cz,anchor.x-cx) end
    end
    local radians=group and delta or angle
    local cosine,sine=math.cos(radians),math.sin(radians)
    local positions={}
    for i,origin in ipairs(gesture.original) do
        local rx,rz=origin.x-cx,origin.z-cz
        local px,pz=round(cx+rx*cosine-rz*sine),round(cz+rx*sine+rz*cosine)
        if math.abs(px)>Layout.extent or math.abs(pz)>Layout.extent then return end
        positions[i]={x=px,z=pz}
    end
    for i,origin in ipairs(gesture.original) do
        origin.unit.x,origin.unit.z=positions[i].x,positions[i].z
        origin.unit.heading=round((group and origin.heading or 0)+math.deg(radians))%360
    end
end

function Map.update(state,x,y)
    local gesture=state.gesture
    if not gesture then return end
    local rect=state.map
    gesture.endX,gesture.endY=clamp(x,rect.x1,rect.x2),clamp(y,rect.y1,rect.y2)
    if not gesture.moved and (x-gesture.x)^2+(y-gesture.y)^2<=25 then return end
    gesture.moved=true
    if gesture.kind=="rotate" and not gesture.original then
        state.degreeInput=nil
        beginTransform(state,gesture,gesture.unit,"rotate")
    end
    if not gesture.original then return end
    if not gesture.wx then gesture.wx,gesture.wz=Map.world(state,gesture.x,gesture.y) end
    local wx,wz=Map.world(state,gesture.endX,gesture.endY)
    if gesture.kind=="rotate" then rotate(gesture,wx,wz)
    else move(gesture,wx,wz) end
end

function Map.cancel(state)
    local gesture=state.gesture
    if gesture then
        for _,origin in ipairs(gesture.original or {}) do
            origin.unit.x,origin.unit.z,origin.unit.heading=origin.x,origin.z,origin.heading
        end
        state.gesture=nil
    end
    state.pick=nil
end

local function box(gesture)
    return math.min(gesture.x,gesture.endX),math.min(gesture.y,gesture.endY),
        math.max(gesture.x,gesture.endX),math.max(gesture.y,gesture.endY)
end

local function addPlacement(state,unit)
    while Layout.find(state.layout,state.nextId) do state.nextId=state.nextId%2147483646+1 end
    unit.id=state.nextId
    state.nextId=state.nextId%2147483646+1
    state.layout[#state.layout+1]=unit
end

local function commitCopies(state,gesture)
    local first=gesture.original[1]
    if first.unit.x==first.x and first.unit.z==first.z then return end
    local copies,ids={},{}
    for _,origin in ipairs(gesture.original) do
        local unit=origin.unit
        addPlacement(state,unit)
        ids[origin.sourceId]=unit.id
        copies[#copies+1]=unit
    end
    for _,unit in ipairs(copies) do
        if unit.target then unit.target=ids[unit.target] or unit.target end
    end
    Map.select(state,copies)
    state.status="Copied "..#copies.." ship(s)."
end

function Map.release(rts,state,x,y)
    Map.update(state,x,y)
    local gesture=state.gesture
    state.gesture=nil
    if gesture.moved then
        if gesture.kind=="box" then
            local x1,y1,x2,y2=box(gesture)
            local units={}
            for _,unit in ipairs(state.layout) do
                local px,py=Map.project(state,state.map,unit.x,unit.z)
                if px>=x1 and px<=x2 and py>=y1 and py<=y2 then units[#units+1]=unit end
            end
            Map.select(state,units)
            state.status=#units==0 and "Selection cleared." or "Selected "..#units.." ship(s)."
        elseif gesture.kind=="copy" then
            commitCopies(state,gesture)
        elseif gesture.kind=="move" then
            state.status="Placement moved."
        elseif gesture.kind=="rotate" then
            state.status="Facing rotated."
        end
        return
    end
    if gesture.button==1 or not rts:PointInside(state.map,x,y) then return end
    if gesture.kind=="pick" then return "pick" end
    if gesture.unit then
        Map.select(state,{gesture.unit})
        state.heading=gesture.unit.heading
        state.status="Selected "..gesture.unit.class.."."
        return
    end
    Map.select(state,{})
    if not state.ship then state.status="Select a ship from the roster."; return end
    if #state.layout>=Layout.limit then state.status="Layout ship limit reached."; return end
    local wx,wz=Map.world(state,x,y)
    addPlacement(state,{side=state.side,x=round(wx),z=round(wz),class=state.ship,
        heading=state.heading,order="auto"})
    state.status="Placed "..state.ship.."."
end

local function clippedLine(rect,x1,y1,x2,y2)
    local dx,dy=x2-x1,y2-y1
    local start,finish=0,1
    if dx==0 then
        if x1<rect.x1 or x1>rect.x2 then return end
    else
        local a,b=(rect.x1-x1)/dx,(rect.x2-x1)/dx
        start=math.max(start,math.min(a,b))
        finish=math.min(finish,math.max(a,b))
    end
    if dy==0 then
        if y1<rect.y1 or y1>rect.y2 then return end
    else
        local a,b=(rect.y1-y1)/dy,(rect.y2-y1)/dy
        start=math.max(start,math.min(a,b))
        finish=math.min(finish,math.max(a,b))
    end
    if start<=finish then gr.drawLine(x1+start*dx,y1+start*dy,x1+finish*dx,y1+finish*dy) end
end

local function drawCircle(rect,x,y,radius)
    if x-radius>=rect.x1 and x+radius<=rect.x2 and y-radius>=rect.y1 and y+radius<=rect.y2 then
        gr.drawCircle(round(radius),x,y,false)
        return
    end
    local segments=math.min(160,math.max(28,math.ceil(radius/4)))
    local px,py=x+radius,y
    for i=1,segments do
        local angle=i*2*math.pi/segments
        local nx,ny=x+radius*math.cos(angle),y+radius*math.sin(angle)
        clippedLine(rect,px,py,nx,ny)
        px,py=nx,ny
    end
end

local function byStart(a,b)
    return a.first<b.first
end

local function drawOverlap(rect,circles)
    if #circles<2 then return end
    gr.setColor(255,61,66,170)
    for y=math.ceil(rect.y1),math.floor(rect.y2) do
        local intervals={}
        for _,circle in ipairs(circles) do
            local halfSquare=circle.radius^2-(y-circle.y)^2
            if halfSquare>0 then
                local half=math.sqrt(halfSquare)
                local first,last=math.max(rect.x1,circle.x-half),math.min(rect.x2,circle.x+half)
                if first<last then intervals[#intervals+1]={first=first,last=last} end
            end
        end
        table.sort(intervals,byStart)
        local covered,first,last=-math.huge,nil,nil
        for _,span in ipairs(intervals) do
            local endOverlap=math.min(covered,span.last)
            if span.first<endOverlap then
                if last and span.first<=last then last=math.max(last,endOverlap)
                else
                    if first and math.ceil(first)<=math.floor(last) then gr.drawLine(math.ceil(first),y,math.floor(last),y) end
                    first,last=span.first,endOverlap
                end
            end
            covered=math.max(covered,span.last)
        end
        if first and math.ceil(first)<=math.floor(last) then gr.drawLine(math.ceil(first),y,math.floor(last),y) end
    end
end

local function drawPlacementPreview(rts,state,rect)
    if state.pick or state.gesture or not state.ship or #state.layout>=Layout.limit then return end
    local x,y=io.getMouseX(),io.getMouseY()
    if not rts:PointInside(rect,x,y) or Map.marker(rts,state,x,y) then return end
    local radius=Layout.radius(state,state.ship)
    if not radius then return end
    local wx,wz=Map.world(state,x,y)
    wx,wz=round(wx),round(wz)
    local overlap=false
    for _,unit in ipairs(state.layout) do
        local other=Layout.radius(state,unit.class)
        if other and Layout.overlaps(wx,wz,radius,unit,other) then
            overlap=true
            break
        end
    end
    if overlap then gr.setColor(255,122,112,235)
    else gr.setColor(173,236,255,210) end
    drawCircle(rect,x,y,radius*scale(state,rect))
end

function Map.drawPlacements(rts,state,rect,colors)
    local circles,overlapping={},{}
    local conflicts,missing=Layout.conflicts(state)
    state.conflictCount=conflicts and #conflicts or 0
    if missing then state.geometryStatus="Model unavailable: "..missing else state.geometryStatus=nil end
    for _,pair in ipairs(conflicts or {}) do overlapping[pair[1]]=true; overlapping[pair[2]]=true end
    for i,unit in ipairs(state.layout) do
        local radius=Layout.radius(state,unit.class)
        if radius then
            local x,y=Map.project(state,rect,unit.x,unit.z)
            radius=radius*scale(state,rect)
            local visibleRadius=math.max(3,radius)
            if x+visibleRadius>=rect.x1 and x-visibleRadius<=rect.x2
                and y+visibleRadius>=rect.y1 and y-visibleRadius<=rect.y2 then
                if overlapping[i] then circles[#circles+1]={x=x,y=y,radius=radius} end
                local color=colors[unit.side]
                gr.setColor(color[1],color[2],color[3],state.selected[unit] and 200 or 108)
                drawCircle(rect,x,y,visibleRadius)
            end
        end
    end
    drawOverlap(rect,circles)
    drawPlacementPreview(rts,state,rect)
    for _,unit in ipairs(state.selection) do
        local target=Layout.find(state.layout,unit.target)
        local tx,tz=unit.wx,unit.wz
        if target then tx,tz=target.x,target.z end
        if tx and tz then
            local x,y=Map.project(state,rect,unit.x,unit.z)
            local px,py=Map.project(state,rect,tx,tz)
            if unit.order=="ram" then gr.setColor(255,125,85,240)
            elseif unit.order=="attack" then gr.setColor(255,208,112,230)
            else gr.setColor(126,235,255,230) end
            clippedLine(rect,x,y,px,py)
            if unit.order=="move" then
                clippedLine(rect,px-5,py,px,py-5); clippedLine(rect,px,py-5,px+5,py)
                clippedLine(rect,px+5,py,px,py+5); clippedLine(rect,px,py+5,px-5,py)
            end
        end
    end
    local gesture=state.gesture
    if gesture and gesture.moved and gesture.kind=="copy" then
        for _,origin in ipairs(gesture.original) do
            local unit=origin.unit
            local x,y=Map.project(state,rect,unit.x,unit.z)
            local radius=Layout.radius(state,unit.class)
            if radius then
                local color=colors[unit.side]
                gr.setColor(color[1],color[2],color[3],225)
                drawCircle(rect,x,y,math.max(3,radius*scale(state,rect)))
                local angle=math.rad(unit.heading)
                clippedLine(rect,x,y,x+13*math.cos(angle),y+13*math.sin(angle))
            end
        end
    elseif gesture and gesture.moved and gesture.kind=="box" then
        local x1,y1,x2,y2=box(gesture)
        gr.setColor(100,218,255,30); gr.drawRectangle(x1,y1,x2,y2,true)
        gr.setColor(100,218,255,230); gr.drawRectangle(x1,y1,x2,y2,false)
    end
end

return Map
