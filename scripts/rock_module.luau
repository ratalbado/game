-- Rocks Module — Thin wrapper over StudioVelvet's native C++20 GPU-instanced Terrain Destruction service.
-- Zero EnTT entity spawns, zero Jolt bodies per crater; handles Terrain hills, Baseplate/Parts, and Ocean Water.

local DestructionService = game:GetService("DestructionService")

local Rocks = {}

Rocks.ShatterDefaults = {
    Hold = 5.0,
    Close = 0.85,
    CaveIn = 0.14,
    Depth = 0.95,
    Jag = 0.19,
    SpawnDebris = true,
}

function Rocks.SetIgnoreList(list)
    if type(list) == "table" then
        DestructionService:SetIgnoreList(list)
    end
end

function Rocks.PrewarmShatter(_rockCount, _stripCount)
    -- GPU-instanced pools are pre-allocated natively inside DestructionManager.
end

function Rocks.CreateCrater(cfg)
    if type(cfg) == "table" then
        DestructionService:CreateCrater(cfg)
    end
end

function Rocks.CreateShatter(pos, opts)
    DestructionService:CreateShatter(pos, opts)
end

function Rocks.CreateDashRock(cfg)
    if type(cfg) == "table" then
        DestructionService:CreateDashRock(cfg)
    end
end

function Rocks.CreateTrail(cfg)
    if type(cfg) == "table" then
        DestructionService:CreateTrail(cfg)
    end
end

function Rocks.CreateWaterSplash(pos, opts)
    DestructionService:CreateWaterSplash(pos, opts)
end

function Rocks.Clear()
    DestructionService:Clear()
end

function Rocks.GetStats()
    return DestructionService:GetStats()
end

return Rocks
