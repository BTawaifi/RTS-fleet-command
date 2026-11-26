-- Retail asset-backed music and nebula art for the RTS mission.
local RTS = require "fs2rts_state"

local function validElement(element)
    if element == nil then return false end
    local ok, valid = pcall(function() return element:isValid() end)
    return ok and valid == true
end

-- Own generator for the Random pick: nothing in the mod seeds math.random, so it can hand out the same
-- sequence on every launch. MINSTD, seeded from the clock.
local musicSeed
local function nextMusicRandom(limit)
    if not musicSeed then
        musicSeed = (os.time() * 1000 + math.floor(os.clock() * 1000)) % 2147483646 + 1
        for _ = 1, 8 do musicSeed = (musicSeed * 48271) % 2147483647 end
    end
    musicSeed = (musicSeed * 48271) % 2147483647
    return musicSeed % limit + 1
end

-- Every track in random order, leaving out the one already playing so Random always changes the music.
local function shuffledTracks(count, playing)
    local order = {}
    for index = 1, count do
        if index ~= playing or count == 1 then order[#order + 1] = index end
    end
    for i = #order, 2, -1 do
        local j = nextMusicRandom(i)
        order[i], order[j] = order[j], order[i]
    end
    return order
end

local function startTrack(self, tracks, index)
    local filename = tracks[index].file
    if tracks[index].mediavps and cf and cf.fileExists
        and cf.fileExists(tracks[index].mediavps, "", true) then
        filename = tracks[index].mediavps
    end
    local ok, handle = pcall(function() return ad.playMusic(filename, 1, true) end)
    if not ok or type(handle) ~= "number" or handle < 0 then return false end

    local previous = self.EnvironmentMusicHandle
    if type(previous) == "number" and previous >= 0 then pcall(function() ad.stopMusic(previous, true) end) end
    ad.pauseMusic(handle, self.MusicMuted == true)
    self.EnvironmentMusicHandle = handle
    self.EnvironmentMusicIndex = index
    return true
end

function RTS:SetEnvironmentMusic(choice, silent)
    local config = self.Config.Music or {}
    local tracks = config.Tracks or {}
    if config.Enabled == false or #tracks == 0 then return false end
    local candidates
    if choice == "RANDOM" then
        candidates = shuffledTracks(#tracks, self.EnvironmentMusicIndex)
    else
        local index = tonumber(choice)
        if type(index) ~= "number" or index ~= math.floor(index) or not tracks[index] then return false end
        candidates = { index }
    end
    if ad == nil then return false end

    -- A Random pick that cannot load moves on to the next track instead of leaving the scene silent.
    local lastTried
    for _, index in ipairs(candidates) do
        lastTried = index
        if startTrack(self, tracks, index) then
            if not silent then self:SetStatus("MUSIC: " .. tracks[index].label, 2) end
            return true
        end
    end
    if not silent then self:SetStatus("Could not load music: " .. tracks[lastTried].label, 2) end
    return false
end

function RTS:SetEnvironmentMusicMuted(muted)
    if ad == nil then return false end
    muted = muted == true
    local ok = pcall(function()
        if type(self.EnvironmentMusicHandle) == "number" and self.EnvironmentMusicHandle>=0 then
            ad.pauseMusic(self.EnvironmentMusicHandle, muted)
        end
    end)
    if not ok then return false end
    self.MusicMuted = muted
    return true
end

function RTS:SupportsBattleTerrain()
    local filename=string.lower(mn.getMissionFilename() or "")
    return filename=="fs2_rts_escalation" or filename=="fs2_rts_escalation.fs2"
end

function RTS:CanPickNebulaBackdrop()
    return self:SupportsBattleTerrain()
end

function RTS:ClearNebulaBackdrop()
    local retained={}
    if mn and mn.removeBackgroundElement then
        for _,element in ipairs(self.EnvironmentBackdropElements or {}) do
            if validElement(element) then
                local ok,removed=pcall(mn.removeBackgroundElement,element)
                if not ok or not removed then retained[#retained+1]=element end
            end
        end
    end
    self.EnvironmentBackdropElements=retained
    self.EnvironmentBackdropIndex=nil
end

function RTS:SetBattleFog(enabled)
    local range=self.Config.Environment.SensorRange
    local sexp=string.format("(mission-set-nebula %d %d)",enabled and 1 or 0,range)
    local ok=mn.runSEXP(sexp)
    local active=mn.isNebula()
    self.FogOfWarActive=active
    self.FogContacts=nil
    self.NextFogScan=nil
    if not ok or active~=enabled then
        self:Log("Nebula state did not match the requested battle setup")
        return false
    end
    return true
end

function RTS:SetNebulaBackdrop(choice, silent)
    if choice=="OFF" then
        self:ClearNebulaBackdrop()
        if #self.EnvironmentBackdropElements>0 then return false end
        self.EnvironmentBackdropIndex="OFF"
        if not silent then self:SetStatus("NEBULA BACKDROP: OFF",2) end
        return true
    end
    local names = self.Config.Environment and self.Config.Environment.NebulaBackdrops or {}
    if #names == 0 then return false end
    local index = choice == "RANDOM" and math.random(#names) or tonumber(choice)
    if type(index) ~= "number" or index ~= math.floor(index) or not names[index] then return false end
    if mn == nil or type(mn.addBackgroundBitmapNew) ~= "function" then return false end

    -- Retail missions build a nebula from ~30 overlapping patches of
    -- one texture at scale 3-5, each shown at its natural proportions.
    -- Do the same: patches centred on an even spiral over the sphere, each with a
    -- random bank. One bitmap stretched over a big area looks smeared and a few
    -- large faces repeat the whole picture. ScaleX 10 x ScaleY 9.5 is about 95 degrees
    -- square (FSO widens X by 1.88 internally).
    local env=self.Config.Environment
    local count=env.BackdropPatches or 14
    local golden=math.pi*(3-math.sqrt(5)); local spin=math.random()*math.pi*2
    local created={}
    for n=0,count-1 do
        local y=1-2*(n+.5)/count
        local angle=spin+golden*n
        local x,z=math.sqrt(1-y*y)*math.cos(angle),math.sqrt(1-y*y)*math.sin(angle)
        local orientation=ba.createOrientation(-math.asin(y),math.random()*math.pi*2,math.atan2(x,z))
        local texture=names[index]
        local ok,element=pcall(function()
            return mn.addBackgroundBitmapNew(texture,orientation,env.BackdropScaleX or 10,env.BackdropScaleY or 9.5,1,1)
        end)
        if not ok or not validElement(element) then
            for _,fresh in ipairs(created) do
                local removed,result=pcall(function() return mn.removeBackgroundElement(fresh) end)
                if not removed or result~=true then
                    self.EnvironmentBackdropElements=self.EnvironmentBackdropElements or {}
                    self.EnvironmentBackdropElements[#self.EnvironmentBackdropElements+1]=fresh
                end
            end
            if not silent then self:SetStatus("Could not load nebula backdrop: " .. names[index], 2) end
            return false
        end
        created[#created+1]=element
    end

    self:ClearNebulaBackdrop()
    for _,element in ipairs(created) do
        self.EnvironmentBackdropElements[#self.EnvironmentBackdropElements+1]=element
    end
    self.EnvironmentBackdropIndex = index
    if not silent then self:SetStatus("NEBULA BACKDROP: " .. string.upper(names[index]), 2) end
    return true
end

function RTS:StopEnvironment()
    if ad ~= nil then
        if type(self.EnvironmentMusicHandle) == "number" and self.EnvironmentMusicHandle >= 0 then
            pcall(function() ad.stopMusic(self.EnvironmentMusicHandle, true) end)
        end
    end
    self.EnvironmentMusicHandle = nil
    self.EnvironmentMusicIndex = nil
    self:ClearNebulaBackdrop()
end

return RTS
