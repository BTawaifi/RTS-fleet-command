local U = require "fs2rts_util"
local Layout = {limit=64, extent=12000}

function Layout.defaultHeading(side)
    return side==1 and 0 or 180
end

local function decodeUnit(line, version, id)
    if version=="3" then
        local side,x,z,heading,class,uid,order,target,wx,wz,warp=line:match(
            "^([12])\t(-?%d+)\t(-?%d+)\t(%d+)\t([^\t]+)\t(%d+)\t([a-z]+)\t(%d+)\t(-?%d+)\t(-?%d+)\t([01])$")
        if not side then return end
        return {side=tonumber(side),x=tonumber(x),z=tonumber(z),heading=tonumber(heading),class=class,
            id=tonumber(uid),order=order,target=tonumber(target),wx=tonumber(wx),wz=tonumber(wz),warp=warp=="1"}
    end
    local side,x,z,heading,class
    if version=="2" then
        side,x,z,heading,class=line:match("^([12])\t(-?%d+)\t(-?%d+)\t(%d+)\t([^\t]+)$")
    else
        side,x,z,class=line:match("^([12])\t(-?%d+)\t(-?%d+)\t([^\t]+)$")
        heading=Layout.defaultHeading(tonumber(side))
    end
    if not side then return end
    return {side=tonumber(side),x=tonumber(x),z=tonumber(z),heading=tonumber(heading),class=class,id=id,order="auto"}
end

function Layout.find(layout,id)
    for _,unit in ipairs(layout) do
        if unit.id==id then return unit end
    end
end

function Layout.setOrder(unit,order,target,wx,wz)
    unit.order,unit.target,unit.wx,unit.wz=order,target,wx,wz
end

local function readLayout(path,allowed)
    local file=cf.openFile(path,"rb","data")
    if not U.objectValid(file) then return end
    local contents=file:read(16384)
    file:close()
    if type(contents)~="string" or #contents>=16384 then return end
    contents=contents:gsub("\r\n","\n")
    local version,generation,count,body=contents:match("^RTS%-SANDBOX ([123]) (%d+) (%d+)\n(.*)END\n$")
    generation,count=tonumber(generation),tonumber(count)
    if not generation or generation>2147483646 or not count or count>Layout.limit then return end
    local layout,ids={},{}
    local nextId=1
    for line in body:gmatch("([^\n]*)\n") do
        local unit=decodeUnit(line,version,#layout+1)
        if not unit or not unit.heading or unit.heading>=360 or not allowed[unit.class]
            or math.abs(unit.x)>Layout.extent or math.abs(unit.z)>Layout.extent
            or unit.id<1 or unit.id>2147483646 or ids[unit.id] then return end
        if unit.order=="move" then
            if math.abs(unit.wx)>Layout.extent or math.abs(unit.wz)>Layout.extent then return end
        elseif unit.order~="auto" and unit.order~="attack" and unit.order~="ram" then return end
        layout[#layout+1]=unit
        ids[unit.id]=unit
        nextId=math.max(nextId,unit.id+1)
    end
    if #layout~=count then return end
    local resets=0
    for _,unit in ipairs(layout) do
        if unit.order=="attack" or unit.order=="ram" then
            local target=ids[unit.target]
            if not target or target.side==unit.side then
                Layout.setOrder(unit,"auto")
                resets=resets+1
            end
        end
    end
    return generation,layout,nextId,resets
end

function Layout.saved(state)
    local prefix="rts-sandbox-"..state.slot
    local a,first,firstId,firstResets=readLayout(prefix.."-a.txt",state.allowed)
    local b,second,secondId,secondResets=readLayout(prefix.."-b.txt",state.allowed)
    if b and (not a or b>a) then return b,second,prefix.."-a.txt",secondId,secondResets end
    return a or 0,first,prefix.."-b.txt",firstId,firstResets
end

local function writeLayout(state,path,generation)
    local lines={string.format("RTS-SANDBOX 3 %d %d\n",generation,#state.layout)}
    for _,unit in ipairs(state.layout) do
        lines[#lines+1]=string.format("%d\t%d\t%d\t%d\t%s\t%d\t%s\t%d\t%d\t%d\t%d\n",
            unit.side,unit.x,unit.z,unit.heading,unit.class,unit.id,unit.order,unit.target or 0,
            unit.wx or 0,unit.wz or 0,unit.warp and 1 or 0)
    end
    lines[#lines+1]="END\n"
    local file=cf.openFile(path,"wb","data")
    if not U.objectValid(file) then return false end
    local written=file:write(table.concat(lines))
    local closed=file:close()
    return written==1 and closed and readLayout(path,state.allowed)==generation
end

function Layout.save(state)
    local generation,_,path=Layout.saved(state)
    if generation>=2147483646 then return false end
    return writeLayout(state,path,generation+1)
end

function Layout.export(state)
    return writeLayout(state,"sandbox-export.txt",1)
end

function Layout.import(state)
    local _,layout,nextId,resets=readLayout("sandbox-import.txt",state.allowed)
    return layout,nextId,resets
end

function Layout.radius(state,className)
    if state.radii[className] then return state.radii[className] end
    local class=tb.ShipClasses[className]
    if not U.objectValid(class) then return end
    class:isModelLoaded(true)
    local model=class.Model
    if not U.objectValid(model) or model.Radius<=0 then return end
    local clearance=model.Radius+5
    state.radii[className]=clearance
    return clearance
end

function Layout.overlaps(x,z,radius,other,otherRadius)
    return (x-other.x)^2+(z-other.z)^2<(radius+otherRadius)^2
end

function Layout.conflicts(state)
    local radii,conflicts={},{}
    for i,unit in ipairs(state.layout) do
        radii[i]=Layout.radius(state,unit.class)
        if not radii[i] then return nil,unit.class end
        for j=1,i-1 do
            local other=state.layout[j]
            if Layout.overlaps(unit.x,unit.z,radii[i],other,radii[j]) then
                conflicts[#conflicts+1]={j,i}
            end
        end
    end
    return conflicts
end

return Layout
