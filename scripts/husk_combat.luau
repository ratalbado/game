-- Husk Combat Test — StudioVelvet Project
-- Features:
--   * Full combat system ported from Husk_Combat_Test.html (M1 5-hit, Punch, Uppercut, Jump, Air Combos, Bean physics)
--   * FPS fix: avoids per-frame Size writes (which trigger Jolt ConvexHull rebuilds) + caches idle Bean updates
--   * 120 Hz fixed simulation with smooth render interpolation for high-refresh monitors (144/179/240+ Hz)
--   * Real-time native StudioVelvet 6-stage Foot IK:
--       - Per-foot 3-probe Jolt raycast grounding (heel, midsole, toe) for stairs, edges, slopes & uneven terrain
--       - Dynamic smooth pelvis drop so the lower foot always reaches without hyperextending
--       - Rig-agnostic analytical 2-bone leg IK + softened knee extension
--       - Surface-normal ankle alignment (flush soles on slopes & flat steps, counter-rolls banking)
--       - World-space stance foot locking (zero foot sliding during locomotion & stops)
--   * Bliss Hills x Frutiger Aero Ocean environment with Jolt raycast ground/wall handling

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local StarterGui = game:GetService("StarterGui")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DATA = require(script.HuskMotion)
local Rocks = require(ReplicatedStorage:WaitForChild("Rocks"))
local husk = workspace:WaitForChild("Husk")
local bean = workspace:WaitForChild("Bean")
local keysGui = StarterGui:FindFirstChild("KeysHud")
local camera = workspace.CurrentCamera

local debrisFolder = workspace:FindFirstChild("Debris")
if not debrisFolder then
    debrisFolder = Instance.new("Folder")
    debrisFolder.Name = "Debris"
    debrisFolder.Parent = workspace
end

-- Full sunlit Frutiger Aero presentation (procedural clouds, soft shadows, bloom, caustics, SSR reflections).
Settings.SetQuality("High")
Settings.RenderScale = 1.0
Settings.ShadowsEnabled = true
Settings.BloomEnabled = true
Settings.OutlinesEnabled = false

-- Pre-allocated Jolt raycast params for 3D ground elevation & wall collision
local envRayParams = RaycastParams.new()
envRayParams.FilterType = Enum.RaycastFilterType.Exclude
envRayParams.FilterDescendantsInstances = { husk, bean, debrisFolder }
envRayParams.RespectCanCollide = true

-- ---------- numbers to tune (verbatim from Husk_Combat_Test.html) ----------
local M1 = {
    [0] = { seg = { 0, 16 },  hit = 11, reach = 2.1,  push = 3.0, up = 0.0,   stop = 0.05 },
    [1] = { seg = { 16, 32 }, hit = 27, reach = 2.0,  push = 2.5, up = 0.0,   stop = 0.04 },
    [2] = { seg = { 32, 48 }, hit = 43, reach = 1.85, push = 2.5, up = 0.0,   stop = 0.045 },
    [3] = { seg = { 48, 64 }, hit = 59, reach = 2.05, push = 1.5, up = 5.4,   stop = 0.07 },
    [4] = { seg = { 64, 88 }, hit = 83, reach = 2.4,  push = 7.0, up = -16.0, stop = 0.11 },
}
local PUNCH = { hit = 20, free = 43, reach = 2.4, push = 13.0, up = 4.0, stop = 0.12 }
local UP = {
    start = 3, hit = 25, cancel = 31, free = 38, endFrame = 43,
    reach = 1.7, push = 0.5, up = 11.5, self = 11.0, miss = 7.0, stop = 0.09,
}
local JUMP = { from = 10, quick = 16, off = 21, down = 44, endFrame = 47, speed = 9.0 }
local GRAV = 25.0
local AIR = {
    hang = 0.45, ease = 0.3,
    brake = 45.0, lift = 1.2, low = 0.6,
    gap = 1.08, pull = 16.0,
    chase = 3.0, dash = 10.0, miss = 0.6,
    flow = 3.0, buffer = 0.45,
    stop   = { [0] = 0.06,  0.065, 0.075, 0.09,  0.14 },
    shake  = { [0] = 0.05,  0.05,  0.06,  0.075, 0.10 },
    squash = { [0] = -0.15, -0.17, -0.20, 0.22,  -0.36 },
    lean   = { [0] = 2.6,   2.6,   3.0,   2.0,   0.0 },
    side   = { [0] = 0.6,   -0.6,  0.6,   0.0,   0.0 },
    push   = { [0] = 2.2,   2.2,   2.8,   1.0,   1.0 },
    pop    = { [0] = 0.0,   0.0,   0.0,   3.0 },
    slam = 24.0, bounce = 6.0, thud = 0.06, rest = 0.1,
    nudge = { [0] = 0.03, 0.03, 0.04, 0.06, 0.10 },
    frame = 0.5, turn = 0.25,
}
local HEIGHT = 1.9
local PLATE = 28.0
local WORLD_LIMIT = 145.0
local WATER_LEVEL = -0.35
local CALM_AFTER = 3.0
local BR = 0.45
local SC = HEIGHT / 1.75
local RUNTOP = DATA.speed * SC
local FOV_DEG = math.deg(0.98)
local FIXED_DT = 1 / 120

-- // FOV CAMERA MOVEMENT SETTINGS (ported from PlayerHandler.ApplyFOVMovement) // --
local BASE_FOV = FOV_DEG
local PULLBACK_DISTANCE = 0.15 -- Distance pulled back per 1 degree of FOV increase
local SWAY_INTENSITY = 0.15    -- Slight cinematic camera pitch sway when FOV actively changes
local FOV_SMOOTHNESS = 12      -- Smoothing speed (higher = snappier, lower = floatier)
local lastFOV = BASE_FOV
local fovCFrameOffset = CFrame.identity
local fovImpulse = 0
local currentFovValue = BASE_FOV

local BEAN_COLOR = Color3.new(0.72, 0.31, 0.25)
local FLASH_COLOR = Color3.new(0.95, 0.55, 0.45)

-- ---------- maths ----------
local PI = math.pi
local sin, cos, abs, min, max, floor, sqrt, atan2, exp =
    math.sin, math.cos, math.abs, math.min, math.max, math.floor, math.sqrt, math.atan2, math.exp

local function hypot(x, y)
    return sqrt(x * x + y * y)
end

local function clamp(x, a, b)
    if x < a then return a end
    if x > b then return b end
    return x
end

local function lerp(a, b, t)
    return a + (b - a) * t
end

local function sm(t)
    t = clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

local function damp(a, b, k, dt)
    return lerp(b, a, exp(-k * dt))
end

local function soft(t)
    return 1 - sm(t / AIR.ease)
end

local function wrap(a)
    return atan2(sin(a), cos(a))
end

local function lerpAngle(a, b, t)
    return a + wrap(b - a) * t
end

local function stopV_lerp(f)
    local last = DATA.stopFrames - 1
    local cf = clamp(f, 0, last)
    local i0 = floor(cf)
    local i1 = min(last, i0 + 1)
    return lerp(DATA.stopV[i0] or 0, DATA.stopV[i1] or 0, cf - i0)
end

-- ---------- 3D environment raycast helpers ----------
local function sampleGround(x, y, z, maxDrop)
    local origin = Vector3.new(x, y + 1.2, z)
    local dir = Vector3.new(0, -(1.2 + maxDrop), 0)
    local res = workspace:Raycast(origin, dir, envRayParams)
    if res and res.Normal.Y > 0.65 then
        if res.Position.Y <= WATER_LEVEL + 0.05 then
            return WATER_LEVEL, Vector3.new(0, 1, 0), true
        end
        return res.Position.Y, res.Normal, false
    end
    return WATER_LEVEL, Vector3.new(0, 1, 0), true
end

local function resolveHorizWall(oldX, oldZ, newX, newZ, y, radius)
    local dx = newX - oldX
    local dz = newZ - oldZ
    local dist = hypot(dx, dz)
    if dist < 1e-4 then
        return newX, newZ, nil
    end
    local reach = dist + radius
    local origin = Vector3.new(oldX, y + 0.85, oldZ)
    local dir = Vector3.new(dx / dist * reach, 0, dz / dist * reach)
    local res = workspace:Raycast(origin, dir, envRayParams)
    if res and abs(res.Normal.Y) < 0.50 then
        local nLen = hypot(res.Normal.X, res.Normal.Z)
        if nLen > 1e-4 then
            local nx = res.Normal.X / nLen
            local nz = res.Normal.Z / nLen
            return res.Position.X + nx * radius, res.Position.Z + nz * radius, { x = nx, z = nz }
        end
    end
    return newX, newZ, nil
end

-- ---------- state ----------
local hit = { atk = 0, punch = 0, up = 0, jump = 0 }
local M = { x = 0, y = 0, atk = false }
local cam = { yaw = PI, pitch = 0.2, d = 4.8, x = 0, y = 0, z = 0, fx = 0, fy = 0, fz = 0, turn = 0, side = 0 }
local P = {
    x = 0, y = 0, z = 0, vy = 0, on = true, air = 0, yaw = 0, spd = 0,
    st = "move", f = 0, i = -1, chain = 0, next = 0, phase = 0, run = 0,
    guard = 0, alert = 0, piv = 0, go = 0, time = 0, landed = false,
    hold = 0, lock = 0, tg = false, clip = "stop", sv = 0, stopScale = 1.0,
    jumpKind = "jump_stand", bank = 0,
}
local B = {
    x = 0, y = 0, z = 4, vx = 0, vy = 0, vz = 0,
    tx = 0, tz = 0, wx = 0, wz = 0, sq = 0, sv = 0,
    fl = 0, lock = 0, sh = 0, slam = false,
}

-- Previous physics state snapshots for smooth render interpolation
local prevP = { x = 0, y = 0, z = 0, yaw = 0, bank = 0 }
local prevB = { x = 0, y = 0, z = 4, tx = 0, tz = 0, sq = 0 }
local P_onWater = false
local wakeTimer = 0
local beanWaterSplashed = false
local prevCam = { yaw = PI, pitch = 0.2, d = 4.8, x = 0, y = 0, z = 0, turn = 0 }

local function snapshotPrev()
    prevP.x = P.x; prevP.y = P.y; prevP.z = P.z; prevP.yaw = P.yaw; prevP.bank = P.bank
    prevB.x = B.x; prevB.y = B.y; prevB.z = B.z; prevB.tx = B.tx; prevB.tz = B.tz; prevB.sq = B.sq
    prevCam.yaw = cam.yaw; prevCam.pitch = cam.pitch; prevCam.d = cam.d
    prevCam.x = cam.x; prevCam.y = cam.y; prevCam.z = cam.z; prevCam.turn = cam.turn
end

local freeze = 0
local hits = 0

-- Cached visuals to prevent unnecessary Jolt shape rebuilds & property notifications
local lastBeanS = 1.0
local lastBeanFlash = false
local beanWasIdle = false

-- Native Ozz animation tracking
local activeClip = ""
local inRunClip = false
local prevAnimFrame = 0
local wasLocked = false

local function setKeysVisible(vis)
    if keysGui then
        keysGui:SetVisible("keys", vis)
    end
end

local function playClip(name, fade, speed, looped)
    if activeClip ~= name then
        activeClip = name
        inRunClip = false
        husk:PlayAnimation(name, fade, speed, looped)
    end
end

local function playRunPhaseMatched(fade, speed)
    if not inRunClip then
        local q = floor(P.phase * 4 + 0.5) % 4
        local name = "run_" .. tostring(q)
        activeClip = name
        inRunClip = true
        husk:PlayAnimation(name, fade, speed, true)
    else
        husk:SetAnimationSpeed(speed)
    end
end

local function resetBean()
    B.x = 0; B.y = 0; B.z = 4
    B.vx = 0; B.vy = 0; B.vz = 0
    B.tx = 0; B.tz = 0; B.wx = 0; B.wz = 0
    B.sq = 0; B.sv = 0; B.fl = 0; B.lock = 0; B.sh = 0; B.slam = false
    prevB.x = B.x; prevB.y = B.y; prevB.z = B.z; prevB.tx = 0; prevB.tz = 0; prevB.sq = 0
    beanWasIdle = false
    P.lock = 0
    P.tg = false
end

local function bringBeanToHusk()
    local bx = clamp(P.x + sin(P.yaw) * 3.0, -PLATE + 0.8, PLATE - 0.8)
    local bz = clamp(P.z + cos(P.yaw) * 3.0, -PLATE + 0.8, PLATE - 0.8)
    local by = sampleGround(bx, P.y + 0.5, bz, 2.5)
    B.x = bx; B.y = by; B.z = bz
    B.vx = 0; B.vy = 0; B.vz = 0
    B.tx = 0; B.tz = 0; B.wx = 0; B.wz = 0
    B.sq = 0; B.sv = 0; B.fl = 0; B.lock = 0; B.sh = 0; B.slam = false
    prevB.x = B.x; prevB.y = B.y; prevB.z = B.z; prevB.tx = 0; prevB.tz = 0; prevB.sq = 0
    beanWasIdle = false
    P.lock = 0
    P.tg = false
end

local function isLocked()
    return UserInputService.MouseBehavior == "LockCenter"
end

local function isKeyDown(name)
    return UserInputService:IsKeyDown(name)
end

local function aim(dir)
    local dx = B.x - P.x
    local dz = B.z - P.z
    local a = atan2(dx, dz)
    if hypot(dx, dz) < 3.5 and ((not P.on and P.lock > 0) or abs(wrap(a - dir)) < 1.3) then
        return a
    end
    return dir
end

local function startStop()
    P.st = "stop"
    P.f = 0
    P.sv = min(P.spd, 11.5)
    P.stopScale = clamp(P.sv / RUNTOP, 0.72, 1.12)
    local base = (P.phase < 0.25 or P.phase > 0.75) and "stop" or "stopM"
    P.clip = base
    P.bank = 0
    playClip(P.clip, 0.06, P.stopScale, false)
    fovImpulse = min(fovImpulse, -4)
    Rocks.CreateDashRock({
        Character = husk,
        Duration = 0.32,
        SpawnRate = 0.08,
        Sizemulti = 1.0,
        MoveDirection = Vector3.new(sin(P.yaw), 0, cos(P.yaw)),
    })
end

local function m1(i, dir)
    P.st = "m1"
    P.i = i
    P.f = M1[i].seg[1]
    P.landed = false
    P.yaw = aim(dir)
    P.bank = 0
    local fade = (i ~= 0 and P.chain ~= 0) and 0.03 or 0.07
    playClip("m1_" .. tostring(i + 1), fade, 1.0, false)
    prevAnimFrame = P.f
    P.chain = 1
    P.spd = 0
    P.tg = false
    if not P.on then
        P.air += 1
        local dx = B.x - P.x
        local dz = B.z - P.z
        P.tg = hypot(dx, dz) < AIR.chase and abs(B.y - P.y) < 2.4 and P.yaw == atan2(dx, dz)
        if P.tg and P.lock > 0 then
            local hang = max(P.lock, AIR.ease + 0.05 + (M1[i].hit - P.f) / 60)
            P.lock = hang
            B.lock = hang
        end
    end
end

local function upper(dir)
    P.st = "up"
    P.f = UP.start
    P.landed = false
    P.yaw = aim(dir)
    P.bank = 0
    playClip("up", 0.1, 1.0, false)
    prevAnimFrame = P.f
    P.spd = 0
    P.i = -1
end

local function jump()
    local quick = (P.spd > 1 or P.st == "m1" or P.st == "up")
    P.f = quick and JUMP.quick or JUMP.from
    P.jumpKind = quick and "jump_quick" or "jump_stand"
    P.st = "jump"
    P.i = -1
    P.piv = 0
    P.bank = 0
    playClip(P.jumpKind, 0.09, 1.0, false)
    prevAnimFrame = P.f
end

local function punch(dir)
    P.st = "punch"
    P.f = 0
    P.landed = false
    P.yaw = aim(dir)
    P.bank = 0
    playClip("punch", 0.07, 1.0, false)
    prevAnimFrame = 0
    P.spd = 0
end

local function airHit(i, s, c)
    local l = AIR.lean[i]
    local e = l * AIR.side[i]
    local p = AIR.push[i]
    local n = AIR.nudge[i]
    freeze = AIR.stop[i]
    B.sh = AIR.shake[i]
    B.sq = AIR.squash[i]
    B.sv = 0
    B.wx += s * l + c * e
    B.wz += c * l - s * e
    B.vx = s * p
    B.vz = c * p
    if P.lock <= 0 then
        local a = wrap(P.yaw - cam.yaw - PI)
        cam.side = abs(a) < 0.6 and (a < 0 and 1 or -1) or 0
    end
    P.vy = AIR.lift
    P.lock = AIR.ease + (i < 4 and AIR.hang or AIR.rest)
    if i < 4 then
        B.lock = P.lock
        B.vy = AIR.pop[i]
        cam.x += s * n
        cam.z += c * n
        if B.vy ~= 0 then
            cam.y += n
        end
    else
        B.lock = 0
        B.slam = true
        B.vy = -AIR.slam
        B.sv = 9
        cam.y -= n
    end
end

local function strike(h)
    local dx = B.x - P.x
    local dz = B.z - P.z
    local d = hypot(dx, dz)
    local a = atan2(dx, dz)
    if d - BR > h.reach - 0.45 or abs(wrap(a - P.yaw)) > 1.2 or abs(B.y - P.y) > 1.75 then
        return
    end
    hits += 1
    B.fl = 0.09
    local s = sin(P.yaw)
    local c = cos(P.yaw)
    if not P.on then
        airHit(P.i, s, c)
        return
    end
    freeze = h.stop
    B.lock = 0
    B.sh = 0
    B.slam = false
    local bFloor = sampleGround(B.x, max(B.y, 0.1), B.z, max(2.0, B.y + 2.0))
    local air = B.y > bFloor + 0.05
    local push = (air and h ~= PUNCH) and min(h.push, h.up < 0 and 3 or 0.8) or h.push
    B.vx = s * push
    B.vz = c * push
    if air and h.up == 0 then
        B.vy = 3.2
    elseif h.up > 0 then
        B.vy = h.up
        B.y = max(B.y, bFloor + 0.01)
    elseif h.up < 0 and B.y > bFloor then
        B.vy = h.up
    end
    local k = 1.6 + push * 0.55
    B.wx += s * k
    B.wz += c * k
    B.sv -= (h.up < 0) and 7 or 2.5

    if h == M1[4] then
        fovImpulse = max(fovImpulse, 16)
        Rocks.CreateCrater({
            Start = Vector3.new(B.x, P.y + 2.0, B.z),
            End = Vector3.new(0, -6, 0),
            Size = 0.85,
        })
    elseif h == PUNCH then
        fovImpulse = max(fovImpulse, 14)
        Rocks.CreateCrater({
            Start = Vector3.new(B.x, P.y + 2.0, B.z),
            End = Vector3.new(0, -6, 0),
            Size = 0.72,
            DisperseFast = 4.0,
        })
        Rocks.CreateTrail({
            TargetPart = bean,
            Duration = 0.35,
            SpawnRate = 0.06,
            RockLifetime = 1.8,
        })
    elseif h == UP then
        fovImpulse = max(fovImpulse, 11)
        Rocks.CreateCrater({
            Start = Vector3.new(P.x, P.y + 1.5, P.z),
            End = Vector3.new(0, -5, 0),
            Size = 0.60,
            Nodebris = false,
            DisperseFast = 3.5,
        })
    end
end

local function beanStep(dt)
    B.fl = max(0, B.fl - dt)
    B.lock = max(0, B.lock - dt)
    local oldBx, oldBz = B.x, B.z
    if B.lock > AIR.ease then
        local k = AIR.pull
        local tx = P.x + sin(P.yaw) * AIR.gap
        local ty = P.y
        local tz = P.z + cos(P.yaw) * AIR.gap
        B.vx += (k * k * (tx - B.x) - 2 * k * B.vx) * dt
        B.x += B.vx * dt
        B.vy += (k * k * (ty - B.y) - 2 * k * B.vy) * dt
        B.y += B.vy * dt
        B.vz += (k * k * (tz - B.z) - 2 * k * B.vz) * dt
        B.z += B.vz * dt
        if hypot(B.x - oldBx, B.z - oldBz) > 1e-4 then
            B.x, B.z = resolveHorizWall(oldBx, oldBz, B.x, B.z, B.y, BR)
        end
    else
        B.x += B.vx * dt
        B.z += B.vz * dt
        if hypot(B.x - oldBx, B.z - oldBz) > 1e-4 then
            local wx, wz, wn = resolveHorizWall(oldBx, oldBz, B.x, B.z, B.y, BR)
            B.x, B.z = wx, wz
            if wn then
                local dot = B.vx * wn.x + B.vz * wn.z
                if dot < 0 then
                    B.vx -= 1.65 * dot * wn.x
                    B.vz -= 1.65 * dot * wn.z
                    B.sq = -0.22
                    B.wx += wn.x * 4
                    B.wz += wn.z * 4
                end
            end
        end
        local bFloorY, _, bOnWater = sampleGround(B.x, max(B.y, WATER_LEVEL + 0.5), B.z, max(3.5, B.y + 4.0))
        local over = abs(B.x) > WORLD_LIMIT or abs(B.z) > WORLD_LIMIT
        local on = (not over) and B.y <= bFloorY + 0.02 and B.vy <= 0
        if not on then
            if B.vy < 0 and B.y > bFloorY and not P.on and P.tg and P.st == "m1" and not P.landed then
                B.vy = damp(B.vy, 0, 12, dt)
            else
                B.vy -= 25 * soft(B.lock) * dt
            end
            B.y += B.vy * dt
            if B.y <= bFloorY and not over then
                if bOnWater and (B.slam or B.vy < -1.8) and not beanWaterSplashed then
                    beanWaterSplashed = true
                    local isSlam = B.slam
                    Rocks.CreateWaterSplash(Vector3.new(B.x, WATER_LEVEL, B.z), {
                        Radius = isSlam and 3.4 or 2.2,
                        Intensity = isSlam and 1.35 or 0.85,
                        WaterLevel = WATER_LEVEL,
                    })
                    if isSlam then
                        fovImpulse = max(fovImpulse, 18)
                    end
                end
                if B.slam then
                    B.slam = false
                    B.sq = -0.45
                    B.sv = 0
                    B.vy = AIR.bounce
                    B.sh = AIR.shake[4]
                    freeze = AIR.thud
                    cam.y -= AIR.nudge[4]
                    fovImpulse = max(fovImpulse, 18)
                    if not bOnWater then
                        Rocks.CreateCrater({
                            Start = Vector3.new(B.x, bFloorY + 2.0, B.z),
                            End = Vector3.new(0, -6, 0),
                            Size = 1.05,
                        })
                    end
                elseif B.vy < -6 then
                    B.sv -= min(9, -B.vy * 0.5)
                    B.vy = -B.vy * 0.28
                else
                    B.vy = 0
                end
                B.y = max(bFloorY, B.y)
            end
            if (over and B.y < -1.8) or B.y < -20 then
                beanWaterSplashed = false
                resetBean()
            end
        else
            beanWaterSplashed = false
            B.y = bFloorY
            local f = exp(-7 * dt)
            B.vx *= f
            B.vz *= f
        end
    end
    B.wx += (-95 * B.tx - 7 * B.wx) * dt
    B.tx = clamp(B.tx + B.wx * dt, -1.1, 1.1)
    B.wz += (-95 * B.tz - 7 * B.wz) * dt
    B.tz = clamp(B.tz + B.wz * dt, -1.1, 1.1)
    B.sv += (-260 * B.sq - 15 * B.sv) * dt
    B.sq = clamp(B.sq + B.sv * dt, -0.45, 0.35)
end

local function updateAnimation(frameDt)
    if freeze > 0 then
        husk:SetAnimationSpeed(0)
        return
    end
    if P.st == "m1" then
        local h = M1[P.i]
        local speed = (P.f >= h.seg[2]) and 0 or 1.0
        husk:SetAnimationSpeed(speed)
    elseif P.st == "punch" then
        husk:SetAnimationSpeed((P.f >= DATA.punchFrames - 1) and 0 or 1.0)
    elseif P.st == "stop" then
        playClip(P.clip, 0.06, P.stopScale, false)
        husk:SetAnimationSpeed(P.stopScale)
    elseif P.st == "up" then
        playClip("up", 0.1, 1.0, false)
        if not P.on then
            local df = P.f - prevAnimFrame
            local spd = max(0, df / (60 * max(frameDt, 1e-4)))
            husk:SetAnimationSpeed(spd)
            prevAnimFrame = P.f
        else
            husk:SetAnimationSpeed(1.0)
            prevAnimFrame = P.f
        end
    elseif P.st == "jump" then
        if P.on then
            playClip(P.jumpKind, 0.09, 1.0, false)
            husk:SetAnimationSpeed(1.0)
            prevAnimFrame = P.f
        else
            if activeClip ~= "jump_air" then
                playClip("jump_air", 0.08, 0.0, false)
                prevAnimFrame = JUMP.off
            end
            local df = P.f - prevAnimFrame
            local spd = clamp(df / (60 * max(frameDt, 1e-4)), 0.0, 4.0)
            husk:SetAnimationSpeed(spd)
            prevAnimFrame = P.f
        end
    elseif P.st == "land" then
        playClip("jump_land", 0.08, 1.0, false)
        husk:SetAnimationSpeed(1.0)
    else
        P.run = damp(P.run, clamp(P.spd / (RUNTOP * 0.25), 0, 1), 15, frameDt)
        if P.run > 0.15 and P.spd > 0.08 then
            -- True 1:1 speed matching (zero 0.45x moonwalking floor!)
            local animSpd = clamp(P.spd / RUNTOP, 0.12, 1.35)
            playRunPhaseMatched(0.10, animSpd)
        elseif P.guard > 0.25 then
            playClip("fight", 0.16, 1.0, true)
            husk:SetAnimationSpeed(1.0)
        else
            playClip("calm", 0.20, 1.0, true)
            husk:SetAnimationSpeed(1.0)
        end
    end
end

local function step(rdt)
    for k, v in pairs(hit) do
        local scale = (k == "atk" and not P.on and P.air < 5) and (0.24 / AIR.buffer) or 1.0
        hit[k] = max(0, v - rdt * scale)
    end

    cam.yaw -= M.x * 0.0024
    cam.pitch = clamp(cam.pitch + M.y * 0.0024, -0.25, 1.3)
    M.x = 0
    M.y = 0

    -- Keyboard zoom (I = zoom in, O = zoom out)
    local zIn = isKeyDown("I") and 1 or 0
    local zOut = isKeyDown("O") and 1 or 0
    if zIn ~= zOut then
        cam.d = clamp(cam.d + (zOut - zIn) * 4.5 * rdt, 2.2, 10.0)
    end

    local dt = rdt
    if freeze > 0 then
        freeze -= rdt
        dt = 0
    end
    P.time += dt

    local ix = ((isKeyDown("D") or isKeyDown("Right")) and 1 or 0)
        - ((isKeyDown("A") or isKeyDown("Left")) and 1 or 0)
    local iz = ((isKeyDown("W") or isKeyDown("Up")) and 1 or 0)
        - ((isKeyDown("S") or isKeyDown("Down")) and 1 or 0)
    local mv = (ix ~= 0 or iz ~= 0) and 1 or 0
    local cs = sin(cam.yaw)
    local cc = cos(cam.yaw)
    local want = (mv ~= 0) and atan2(-cs * iz + cc * ix, -cc * iz - cs * ix) or P.yaw

    if M.atk then
        P.hold += rdt
        if P.hold > 0.22 then
            hit.atk = max(hit.atk, 0.05)
        end
    else
        P.hold = 0
    end

    P.next = max(0, P.next - dt)
    if P.next <= 0 and P.st ~= "m1" and P.on then
        P.i = -1
    end

    local free = (P.st == "move" or P.st == "stop" or P.st == "land")
    if dt > 0 then
        local oldPx, oldPz = P.x, P.z
        if free and hit.jump > 0 then
            hit.jump = 0
            jump()
        elseif free and hit.up > 0 then
            hit.up = 0
            upper(want)
        elseif free and hit.punch > 0 then
            hit.punch = 0
            punch(want)
        elseif ((P.st == "jump" and not P.on) or (P.st == "up" and not P.on and P.f >= UP.cancel)) and hit.atk > 0 and P.air < 5 then
            hit.atk = 0
            P.chain = 0
            m1((P.i + 1) % 5, mv ~= 0 and want or P.yaw)
        elseif free and hit.atk > 0 then
            hit.atk = 0
            P.chain = 0
            m1((P.i + 1) % 5, want)
        end

        if P.st == "m1" then
            local h = M1[P.i]
            P.f += dt * 60
            local n = floor(P.f)
            if n <= h.seg[2] then
                local v = (DATA.m1v[min(88, n + 1)] or 0) * 60 * SC
                if (not P.on and P.tg) or hypot(B.x - P.x, B.z - P.z) < BR + 0.75 then
                    v = 0
                end
                P.x += sin(P.yaw) * v * dt
                P.z += cos(P.yaw) * v * dt
            end
            if not P.landed and P.f >= h.hit then
                P.landed = true
                strike(h)
            end
            if P.on and P.landed and P.f >= h.hit + 2 and hit.jump > 0 then
                hit.jump = 0
                jump()
            elseif P.on and P.landed and P.f >= h.hit + 2 and hit.up > 0 then
                hit.up = 0
                upper(want)
            elseif not P.on then
                if hit.atk > 0 and P.air < 5 and P.f >= (P.lock > 0 and h.hit + AIR.flow or h.seg[2]) then
                    hit.atk = 0
                    m1(P.i + 1, mv ~= 0 and want or P.yaw)
                elseif P.f >= h.seg[2] + 2 and P.lock <= AIR.ease then
                    P.next = 0.75
                    P.st = "jump"
                    playClip("jump_air", 0.18, 0.0, false)
                    prevAnimFrame = JUMP.off
                end
            elseif P.f >= h.seg[2] then
                P.next = 0.75
                if hit.punch > 0 then
                    hit.punch = 0
                    punch(want)
                elseif hit.atk > 0 then
                    hit.atk = 0
                    m1((P.i + 1) % 5, want)
                elseif mv ~= 0 and P.f >= h.seg[2] + 2 then
                    P.st = "move"
                    P.phase = 0.38
                elseif P.f >= h.seg[2] + 18 then
                    P.st = "move"
                end
            end
        elseif P.st == "up" then
            P.f += dt * 60
            local n = floor(P.f)
            if n <= UP.hit then
                local v = (DATA.upv[n] or 0) * 60 * SC
                if hypot(B.x - P.x, B.z - P.z) < BR + 0.5 then
                    v = 0
                end
                P.x += sin(P.yaw) * v * dt
                P.z += cos(P.yaw) * v * dt
            end
            if not P.landed and P.f >= UP.hit then
                P.landed = true
                local n0 = hits
                strike(UP)
                P.on = false
                P.vy = (hits > n0) and UP.self or UP.miss
            end
            if not P.on then
                P.f = min(P.f, max(UP.free, UP.endFrame - 60 * (P.vy + sqrt(max(0, P.vy * P.vy + 2 * GRAV * P.y))) / GRAV))
            elseif P.f >= UP.cancel and hit.jump > 0 then
                hit.jump = 0
                jump()
            elseif P.f >= UP.cancel and hit.atk > 0 then
                hit.atk = 0
                P.chain = 0
                m1(0, want)
            elseif P.f >= (mv ~= 0 and UP.free or UP.endFrame) then
                P.st = "move"
                P.phase = 0.38
            end
        elseif P.st == "jump" then
            if P.on then
                P.f += dt * 60
                if P.f >= JUMP.off then
                    P.on = false
                    P.vy = JUMP.speed
                    if mv ~= 0 then
                        P.spd = max(P.spd, RUNTOP * 0.6)
                    end
                end
            else
                P.f = JUMP.off + (JUMP.down - JUMP.off) * clamp((JUMP.speed - P.vy) / (2 * JUMP.speed), 0, 1)
            end
            if P.on then
                if mv ~= 0 then
                    P.yaw = wrap(P.yaw + clamp(wrap(want - P.yaw), -36 * dt, 36 * dt))
                end
            elseif mv ~= 0 then
                P.yaw = wrap(P.yaw + wrap(want - P.yaw) * (1 - exp(-4 * dt)))
                P.spd += clamp(RUNTOP - P.spd, -3 * dt, 9 * dt)
            else
                P.spd = max(0, P.spd - 4 * dt)
            end
        elseif P.st == "land" then
            P.f = min(JUMP.endFrame + 4, P.f + dt * 60)
            if mv ~= 0 or P.f >= JUMP.endFrame + 4 then
                P.st = "move"
                P.phase = 0.38
            end
        elseif P.st == "punch" then
            P.f = min(DATA.punchFrames - 1, P.f + dt * 60)
            if not P.landed and P.f >= PUNCH.hit then
                P.landed = true
                strike(PUNCH)
            end
            if P.f >= PUNCH.free and (mv ~= 0 or hit.atk > 0 or hit.punch > 0 or hit.up > 0 or hit.jump > 0) then
                local d = (DATA.punchZ[floor(P.f)] or 0) * SC
                P.x += sin(P.yaw) * d
                P.z += cos(P.yaw) * d
                P.st = "move"
                if mv ~= 0 then
                    P.phase = 0.5
                end
            end
        elseif P.st == "stop" then
            -- Speed-coupled stop: animation and root velocity share P.stopScale 1:1 -> zero foot skating!
            P.f += dt * 60 * P.stopScale
            P.bank = damp(P.bank, 0, 14, dt)
            P.spd = stopV_lerp(P.f) * SC * P.stopScale
            if mv ~= 0 and P.f >= 10 then
                P.st = "move"
                P.go = 0.42
                P.piv = 1
                P.phase = (P.clip == "stop") and 0.38 or 0.88
                P.run = 0.65
            elseif P.f >= (mv ~= 0 and 26 or 31) then
                P.st = "move"
                P.spd = 0
                P.go = 0.45
                P.piv = 1
                P.phase = (P.clip == "stop") and 0.38 or 0.88
                P.run = (mv ~= 0) and 0.7 or 0
            end
        end

        if P.st == "move" then
            P.go = max(0, P.go - dt)
            if mv ~= 0 then
                local prevYaw = P.yaw
                local a = wrap(want - P.yaw)
                if P.spd > RUNTOP * 0.58 and abs(a) > 1.75 and P.piv == 0 then
                    startStop()
                else
                    P.yaw = wrap(P.yaw + a * (1 - exp(-(P.piv ~= 0 and 13 or 10) * dt)))
                    if abs(a) < 0.6 then
                        P.piv = 0
                    end
                    local w = RUNTOP * ((P.piv ~= 0) and 0.08 or (abs(a) > 2 and 0.35 or 1))
                    if P.spd < w then
                        P.spd = min(w, P.spd + (P.go > 0 and 17 or 15) * dt)
                    else
                        P.spd = max(w, P.spd - 16 * dt)
                    end
                    -- Subtle athletic banking roll into turns
                    local yawRate = wrap(P.yaw - prevYaw) / max(dt, 1e-4)
                    P.bank = damp(P.bank, clamp(-yawRate * 0.020, -0.10, 0.10), 10, dt)
                end
            else
                P.piv = 0
                P.bank = damp(P.bank, 0, 12, dt)
                if P.spd > RUNTOP * 0.62 then
                    startStop()
                else
                    P.spd = max(0, P.spd - 22 * dt)
                end
            end

            if P.st == "move" and P.spd > 0.08 then
                local animSpd = clamp(P.spd / RUNTOP, 0.12, 1.35)
                P.phase = (P.phase + dt * animSpd * 60 / DATA.frames) % 1
            end
        end

        P.lock = P.on and 0 or max(0, P.lock - dt)
        if not P.on then
            local floorY = sampleGround(P.x, max(P.y, 0.1), P.z, max(2.0, P.y + 2.0))
            local airLow = floorY + AIR.low
            local wind = P.st == "m1" and not P.landed
            if P.lock > AIR.ease then
                P.vy = damp(P.vy, max(0, airLow - P.y) * 8, AIR.brake, dt)
            elseif wind and P.tg then
                local dx = B.x - P.x
                local dz = B.z - P.z
                local d = hypot(dx, dz)
                local t = max(0.03, (M1[P.i].hit - P.f) / 60)
                local v = clamp((d - AIR.gap) / t, -6, AIR.dash)
                if d > 0.3 then
                    P.yaw = atan2(dx, dz)
                end
                P.x += sin(P.yaw) * v * dt
                P.z += cos(P.yaw) * v * dt
                local targetVy = (max(B.y, airLow) - P.y) / t + (B.y > airLow and B.vy or 0)
                P.vy = damp(P.vy, clamp(targetVy, -AIR.dash, AIR.dash), 30, dt)
            else
                P.vy -= GRAV * soft(P.lock) * (wind and AIR.miss or 1) * dt
            end
            P.y += P.vy * dt
            if P.y <= floorY and P.vy <= 0 then
                P.y = floorY
                P.vy = 0
                P.on = true
                P.air = 0
                if P.st == "jump" or P.st == "up" then
                    if mv ~= 0 then
                        P.st = "move"
                        P.run = 1
                        P.phase = 0.38
                    else
                        P.st = "land"
                        P.f = JUMP.down
                        P.spd = 0
                        P.run = 0
                        playClip("jump_land", 0.08, 1.0, false)
                    end
                end
            end
        end

        if P.st == "move" or P.st == "stop" or P.st == "jump" then
            P.x += sin(P.yaw) * P.spd * dt
            P.z += cos(P.yaw) * P.spd * dt
        end

        -- Resolve vertical wall/pillar collisions
        local wx, wz, wn = resolveHorizWall(oldPx, oldPz, P.x, P.z, P.y, 0.38)
        P.x, P.z = wx, wz
        if wn then
            local vx, vz = sin(P.yaw) * P.spd, cos(P.yaw) * P.spd
            local dot = vx * wn.x + vz * wn.z
            if dot < 0 then
                vx -= dot * wn.x
                vz -= dot * wn.z
                P.spd = hypot(vx, vz)
            end
        end

        -- solid bean push-out
        local dx = P.x - B.x
        local dz = P.z - B.z
        local d = hypot(dx, dz)
        if d < 0.001 then d = 0.001 end
        local q = min(BR + 0.3 - d, 0.09)
        if q > 0 and abs(B.y - P.y) < 1.7 then
            P.x += dx / d * q
            P.z += dz / d * q
        end

        P.x = clamp(P.x, -WORLD_LIMIT + 0.4, WORLD_LIMIT - 0.4)
        P.z = clamp(P.z, -WORLD_LIMIT + 0.4, WORLD_LIMIT - 0.4)

        -- Ground root tracking + cliff guard (real-time Foot IK handles per-foot steps, edges & slopes)
        wakeTimer = max(0, wakeTimer - dt)
        if P.on then
            local yCenter, _, onWater = sampleGround(P.x, P.y, P.z, 1.2)
            P_onWater = onWater
            if yCenter <= P.y + 0.48 and yCenter >= P.y - 0.58 then
                if abs(yCenter - P.y) < 0.05 then
                    P.y = yCenter
                else
                    P.y = damp(P.y, yCenter, 18, dt)
                end
            elseif yCenter < P.y - 0.58 then
                P.on = false
                P.vy = 0
                P.st = "jump"
                playClip("jump_air", 0.12, 0.0, false)
                prevAnimFrame = JUMP.off
            end
            if P_onWater and P.spd > 2.2 and wakeTimer <= 0 then
                wakeTimer = 0.14
                Rocks.CreateWaterSplash(Vector3.new(P.x, WATER_LEVEL, P.z), {
                    Radius = 0.85,
                    Intensity = clamp(P.spd / RUNTOP * 0.45, 0.22, 0.55),
                    WaterLevel = WATER_LEVEL,
                    SpawnJet = false,
                    SpawnDroplets = true,
                })
            end
        else
            P_onWater = false
        end

        P.alert = (P.st == "m1" or P.st == "punch" or P.st == "up") and CALM_AFTER or max(0, P.alert - dt)
        P.guard = clamp(P.guard + ((P.alert > 0) and (dt * 6) or (-dt * 1.5)), 0, 1)

        beanStep(dt)
    end

    local k = 1 - exp(-15 * rdt)
    cam.x += (P.x + cam.fx - cam.x) * k
    cam.y += ((P.y + cam.fy) * 0.8 - cam.y) * k
    cam.z += (P.z + cam.fz - cam.z) * k
    local w = (P.lock > 0) and AIR.frame or 0
    cam.fx = damp(cam.fx, (B.x - P.x) * w, 6, rdt)
    cam.fy = damp(cam.fy, max(-2.5, B.y - P.y) * w * 0.6, 6, rdt)
    cam.fz = damp(cam.fz, (B.z - P.z) * w, 6, rdt)
    cam.turn = damp(cam.turn, (P.lock > 0) and (cam.side * AIR.turn) or 0, 4, rdt)
end

local function updateDynamicFOV(frameDt)
    local sprintBoost = clamp(P.spd / RUNTOP, 0, 1) * 10.0
    fovImpulse = damp(fovImpulse, 0, 8, frameDt)
    local targetFov = clamp(BASE_FOV + sprintBoost + fovImpulse, 42, 95)
    currentFovValue = damp(currentFovValue, targetFov, 14, frameDt)
    camera.FieldOfView = currentFovValue
end

local function applyFOVMovement(baseCamCF, frameDt)
    local currentFOV = camera.FieldOfView
    local fovDifference = currentFOV - BASE_FOV
    local fovSpeed = (currentFOV - lastFOV) / max(frameDt * 60, 0.25)
    lastFOV = currentFOV

    local moveBackwardsZ = (fovDifference * PULLBACK_DISTANCE) + (fovSpeed * 0.25)
    local moveY = fovDifference * 0.02
    local tiltX = math.rad(-fovSpeed * SWAY_INTENSITY)
    local tiltZ = math.rad(fovDifference * 0.1)

    local targetOffset = CFrame.new(0, moveY, moveBackwardsZ) * CFrame.Angles(tiltX, 0, tiltZ)
    fovCFrameOffset = fovCFrameOffset:Lerp(targetOffset, clamp(frameDt * FOV_SMOOTHNESS, 0, 1))
    return baseCamCF * fovCFrameOffset
end

local function syncVisuals(alpha, frameDt)
    local rx = lerp(prevP.x, P.x, alpha)
    local ry = lerp(prevP.y, P.y, alpha)
    local rz = lerp(prevP.z, P.z, alpha)
    local ryaw = lerpAngle(prevP.yaw, P.yaw, alpha)
    local rbank = lerp(prevP.bank, P.bank, alpha)
    husk.CFrame = CFrame.new(rx, ry, rz) * CFrame.Angles(0, ryaw, 0) * CFrame.Angles(0, 0, rbank)

    -- Real-time Foot IK weights: off in air, full IK without horizontal lock on combat lunges, full IK + lock otherwise
    local ikW = P.on and 1.0 or 0.0
    local lockW = (P.on and P.st ~= "m1" and P.st ~= "punch" and P.st ~= "up") and 1.0 or 0.0
    husk:SetFootIKWeight(ikW, lockW)

    local bx = lerp(prevB.x, B.x, alpha)
    local by = lerp(prevB.y, B.y, alpha)
    local bz = lerp(prevB.z, B.z, alpha)
    local btx = lerp(prevB.tx, B.tx, alpha)
    local btz = lerp(prevB.tz, B.tz, alpha)
    local bsq = lerp(prevB.sq, B.sq, alpha)

    local cyaw = lerpAngle(prevCam.yaw, cam.yaw, alpha)
    local cpitch = lerp(prevCam.pitch, cam.pitch, alpha)
    local cd = lerp(prevCam.d, cam.d, alpha)
    local cx = lerp(prevCam.x, cam.x, alpha)
    local cy = lerp(prevCam.y, cam.y, alpha)
    local cz = lerp(prevCam.z, cam.z, alpha)
    local cturn = lerp(prevCam.turn, cam.turn, alpha)
    local ca = cyaw + cturn

    local sh = B.sh * min(1, freeze / 0.06) * sin(freeze * 140)
    local beanIdle = (abs(B.vx) + abs(B.vy) + abs(B.vz) + abs(B.tx) + abs(B.tz) + abs(B.sh) < 1e-4)
        and (abs(bx - prevB.x) + abs(by - prevB.y) + abs(bz - prevB.z) < 1e-5)
    if not (beanIdle and beanWasIdle) then
        local a = hypot(btx, btz)
        local nx, nz = 1, 0
        if a > 1e-4 then
            nx = btz / a
            nz = -btx / a
        end
        bean.CFrame = CFrame.new(bx + cos(ca) * sh, by, bz - sin(ca) * sh)
            * CFrame.fromAxisAngle(Vector3.new(nx, 0, nz), a)
        beanWasIdle = beanIdle
    end

    -- Only touch bean.Size when squash meaningfully changes (avoids Jolt ConvexHull rebuild every frame!)
    if abs(bsq) < 0.001 then
        if lastBeanS ~= 1.0 then
            lastBeanS = 1.0
            bean.Size = Vector3.new(1, 1, 1)
        end
    else
        local s = 1 + bsq
        if abs(s - lastBeanS) > 0.005 then
            lastBeanS = s
            local q = 1 / sqrt(max(0.3, s))
            bean.Size = Vector3.new(q, s, q)
        end
    end

    local flash = (B.fl > 0)
    if flash ~= lastBeanFlash then
        lastBeanFlash = flash
        bean.Color = flash and FLASH_COLOR or BEAN_COLOR
    end

    local cp = cos(cpitch)
    local target = Vector3.new(cx, 1.25 + cy, cz)
    local eye = Vector3.new(
        target.X + sin(ca) * cp * cd,
        max(0.15, target.Y + sin(cpitch) * cd),
        target.Z + cos(ca) * cp * cd
    )
    local baseCamCF = CFrame.lookAt(eye, target)
    updateDynamicFOV(frameDt)
    camera.CFrame = applyFOVMovement(baseCamCF, frameDt)
end

-- ---------- input ----------
UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then return end
    local ut = input.UserInputType
    local kc = input.KeyCode
    if ut == Enum.UserInputType.Keyboard then
        if kc == Enum.KeyCode.R then
            resetBean()
        elseif kc == Enum.KeyCode.T then
            bringBeanToHusk()
        elseif kc == Enum.KeyCode.Q then
            hit.up = 0.24
        elseif kc == Enum.KeyCode.Space then
            hit.jump = 0.24
        elseif kc == Enum.KeyCode.G then
            fovImpulse = max(fovImpulse, 15)
            local sx = P.x + sin(P.yaw) * 2.4
            local sz = P.z + cos(P.yaw) * 2.4
            Rocks.CreateCrater({
                Start = Vector3.new(sx, P.y + 2.5, sz),
                End = Vector3.new(0, -8, 0),
                Size = 1.0,
            })
        elseif kc == Enum.KeyCode.H then
            local sx = P.x + sin(P.yaw) * 2.4
            local sz = P.z + cos(P.yaw) * 2.4
            Rocks.CreateShatter(Vector3.new(sx, P.y, sz), { Radius = 2.6 })
        elseif kc == Enum.KeyCode.J then
            fovImpulse = max(fovImpulse, 12)
            Rocks.CreateDashRock({
                Character = husk,
                Duration = 0.6,
                SpawnRate = 0.08,
                Sizemulti = 1.0,
                MoveDirection = Vector3.new(sin(P.yaw), 0, cos(P.yaw)),
            })
        elseif kc == Enum.KeyCode.K then
            fovImpulse = max(fovImpulse, 16)
            local sx, sz
            if abs(P.x) < PLATE and abs(P.z) < PLATE then
                sx = 32.0
                sz = P.z
            else
                sx = P.x + sin(P.yaw) * 3.5
                sz = P.z + cos(P.yaw) * 3.5
            end
            Rocks.CreateWaterSplash(Vector3.new(sx, WATER_LEVEL, sz), {
                Radius = 3.2,
                Intensity = 1.45,
                WaterLevel = WATER_LEVEL,
                SpawnJet = true,
                SpawnDroplets = true,
            })
        end
    elseif ut == Enum.UserInputType.MouseButton1 then
        if not isLocked() then
            UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
            setKeysVisible(false)
            wasLocked = true
            return
        end
        hit.atk = 0.24
        M.atk = true
    elseif ut == Enum.UserInputType.MouseButton2 then
        if isLocked() then
            hit.punch = 0.24
        end
    end
end)

UserInputService.InputEnded:Connect(function(input, _)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        M.atk = false
    end
end)

UserInputService.MouseMoved:Connect(function(dx, dy)
    if isLocked() then
        M.x += dx
        M.y += dy
    end
end)

-- ---------- startup (set static properties ONCE!) ----------
husk.Size = Vector3.new(SC, SC, SC)
husk:SetFootIK({
    Enabled = true,
    PelvisBone = "LowerTorso",
    MaxPelvisDrop = 0.48,
    MaxPelvisLift = 0.06,
    PelvisSmooth = 22.0,
    FootSmooth = 26.0,
    NormalSmooth = 18.0,
    WeightSmooth = 18.0,
    RayUp = 0.70,
    RayDown = 0.95,
    MaxStepUp = 0.50,
    MaxStepDown = 0.60,
    MinWalkableNormalY = 0.65,
    MaxAnkleTiltDeg = 38.0,
    Soften = 0.965,
    FootLockEnabled = true,
    FootLockPlantHeight = 0.026,
    FootLockReleaseHeight = 0.058,
    FootLockMaxRadius = 0.22,
    GroundContactWindow = 0.22,
    IgnoreInstances = { husk, bean, debrisFolder },
    Legs = {
        {
            Hip = "LeftUpperLeg",
            Knee = "LeftLowerLeg",
            Foot = "LeftFoot",
            SoleHeight = 0.1251,
            HeelOffset = 0.055,
            ToeOffset = 0.140,
            FootForwardAxis = Vector3.new(0, 0, -1),
            KneePoleHint = Vector3.new(0.14, 0, 1),
        },
        {
            Hip = "RightUpperLeg",
            Knee = "RightLowerLeg",
            Foot = "RightFoot",
            SoleHeight = 0.1251,
            HeelOffset = 0.055,
            ToeOffset = 0.140,
            FootForwardAxis = Vector3.new(0, 0, -1),
            KneePoleHint = Vector3.new(-0.14, 0, 1),
        },
    },
})
bean.Size = Vector3.new(1, 1, 1)
bean.Color = BEAN_COLOR
camera.FieldOfView = BASE_FOV
lastFOV = BASE_FOV
currentFovValue = BASE_FOV
fovCFrameOffset = CFrame.identity
Rocks.SetIgnoreList({ husk, bean, debrisFolder })
Rocks.PrewarmShatter(80, 24)
setKeysVisible(true)
playClip("calm", 0.0, 1.0, true)
snapshotPrev()
step(FIXED_DT)
snapshotPrev()
updateAnimation(FIXED_DT)
syncVisuals(1.0, FIXED_DT)

local acc = 0
RunService.RenderStepped:Connect(function(frameDt)
    local lockedNow = isLocked()
    if lockedNow ~= wasLocked then
        wasLocked = lockedNow
        setKeysVisible(not lockedNow)
        if not lockedNow then
            M.atk = false
        end
    end

    acc += min(0.1, frameDt)
    while acc >= FIXED_DT do
        snapshotPrev()
        step(FIXED_DT)
        acc -= FIXED_DT
    end
    updateAnimation(frameDt)
    syncVisuals(clamp(acc / FIXED_DT, 0, 1), frameDt)
end)
