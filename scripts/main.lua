-- AlertTeammates Mod: Makes nearby NPCs react when a teammate is hit
-- VERSION 4

local UEHelpers = require("UEHelpers")

local DEBUG_MODE = false
local function dprint(msg)
    if DEBUG_MODE then
        print(msg)
    end
end

-- ============================================================
-- ENEMY KEYWORD WHITELIST
-- Matched against the BLUEPRINT CLASS NAME (GetClass():GetFName()),
-- e.g. "BP_CGBandit04_C" → matched against "bandit".
-- Only actors whose class name contains one of these are enemies.
-- Everyone else is a FRIENDLY and will never be made to fight.
-- ============================================================
local enemyKeywords = {
    "vampire", "dremora", "goblin", "grummite", "seducer", "saint",
    "bandit", "marauder", "mythicdawn", "zombie", "skeleton", "gnarl",
    "zealot", "heretic", "necromancer", "conjurer", "assassin",
    "atronach", "elytra", "minotaur", "ogre", "troll", "wraith",
    "ghost", "shambles", "scamp", "scalon", "hunger", "bear",
    "daedroth", "xivilai", "baliwog", "slaughterfish", "clannfear",
    "wolf", "lich", "spider", "boar", "mudcrab", "spriggan",
    "dreugh", "wisp", "imp", "valkynaz", "kynreeve", "kynmarcher",
    "markynaz"
}
-- CHANGED: "mythic" + "dawn" (two vague tokens) → "mythicdawn" (specific compound)
-- This prevents false positives on innocuous NPC names containing "dawn" or "mythic" alone.

-- ============================================================
-- HELPERS
-- ============================================================

local function get_tesref_component(actor)
    local ok, res = pcall(function() return actor.TESRefComponent or actor.RefComponent or actor.TESReferenceComponent end)
    if ok then return res end
    return nil
end

local function get_formidinstance_from_actor(actor)
    local tesref = get_tesref_component(actor)
    if not tesref then return nil end
    if tesref.FormIDInstance then return tesref.FormIDInstance end
    if tesref.GetFormIDInstance then
        local ok, val = pcall(function() return tesref:GetFormIDInstance() end)
        if ok then return val end
    end
    return nil
end

local function execute_console(command)
    if command == nil or command == "" then return false end
    local playerController = UEHelpers:GetPlayerController()
    if not playerController or not playerController:IsValid() then return false end
    local player = playerController.Player or playerController.player
    if not player or not player:IsValid() then return false end
    local kismetSystemLibrary = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if not kismetSystemLibrary or not kismetSystemLibrary:IsValid() then return false end
    local ok, err = pcall(function()
        kismetSystemLibrary:ExecuteConsoleCommand(player, command, playerController, false)
    end)
    return ok
end

-- ============================================================
-- SUMMON SYSTEM HELPERS
-- ============================================================

-- Safely checks if an actor is a summoned creature by class name
local function IsSummon(pawn)
    if not pawn or not pawn:IsValid() then return false end
    local className = ""
    local ok, cn = pcall(function() return pawn:GetClass():GetFName():ToString() end)
    if ok and cn then className = cn end
    return string.find(string.lower(className), "summon") ~= nil
end

-- ============================================================
-- WHITELIST CHECK — returns isEnemy (bool) + resolvedName (string)
-- FIX: uses GetClass():GetFName() (Blueprint class name) not
--      GetFName() (actor instance name, which is a runtime ID).
-- ============================================================
local function IsEnemy(pawn)
    if not pawn or not pawn:IsValid() then
        return false, "<invalid>"
    end

    -- Blueprint class name, e.g. "BP_CGBandit04_C" — the reliable identifier
    local className = "<error>"
    local ok1, cn = pcall(function() return pawn:GetClass():GetFName():ToString() end)
    if ok1 and cn then className = cn end

    -- Actor instance name, e.g. "BP_CGBandit04_C_2" — included as fallback
    local instanceName = "<error>"
    local ok2, ins = pcall(function() return pawn:GetFName():ToString() end)
    if ok2 and ins then instanceName = ins end

    local classLower    = string.lower(className)
    local instanceLower = string.lower(instanceName)
    local debugLabel    = className .. "|" .. instanceName

    -- Whitelist keywords check
    for _, keyword in ipairs(enemyKeywords) do
        if string.find(classLower, keyword, 1, true) or string.find(instanceLower, keyword, 1, true) then
            return true, debugLabel
        end
    end
    return false, debugLabel
end

-- ============================================================
-- THROTTLE
-- ============================================================
local lastHitTimes = {}
local HIT_COOLDOWN = 6.0

-- ============================================================
-- MAIN HOOK
-- ============================================================
local function OnCombatHitTaken(Context, HitEvent)
    if not HitEvent then return end
    local hEvent = HitEvent:get()
    if not hEvent then return end

    local victim = hEvent.Target
    if not victim or not victim:IsValid() then return end

    local instigator = hEvent.Attacker
    if not instigator or not instigator:IsValid() then return end

    local victimInstanceName    = "<error>"
    local instigatorInstanceName = "<error>"
    pcall(function() victimInstanceName     = victim:GetFName():ToString() end)
    pcall(function() instigatorInstanceName = instigator:GetFName():ToString() end)

    if IsSummon(victim) or IsSummon(instigator) then
        return
    end

    -- Classify both parties against the whitelist
    local isInstigatorEnemy, _ = IsEnemy(instigator)
    local isVictimEnemy, _     = IsEnemy(victim)

    local targetToAttack = nil

    if isInstigatorEnemy and not isVictimEnemy then
        targetToAttack = victim
    elseif not isInstigatorEnemy and isVictimEnemy then
        targetToAttack = instigator
    elseif not isInstigatorEnemy and not isVictimEnemy then
        return
    else
        return
    end

    -- Throttle
    local victimFullName = victim:GetFullName()
    local currentTime = os.clock()
    if lastHitTimes[victimFullName] and (currentTime - lastHitTimes[victimFullName]) < HIT_COOLDOWN then
        return
    end
    lastHitTimes[victimFullName] = currentTime

    local victimLoc = victim:K2_GetActorLocation()
    if not victimLoc then
        return
    end

    local vFullName = victimFullName
    local vInstanceName = victimInstanceName
    local aFullName = ""
    pcall(function() aFullName = targetToAttack:GetFullName() end)
    local vx, vy, vz = victimLoc.X, victimLoc.Y, victimLoc.Z

    -- Delay the actual alert by 5 seconds (5000 ms)
    -- This allows stealth/one-shot play: if the victim dies before the alert fires, we cancel it.
    ExecuteWithDelay(5000, function()
        ExecuteInGameThread(function()
            -- Prune entries older than 2x cooldown
            local now = os.clock()
            for k, t in pairs(lastHitTimes) do
                if (now - t) > HIT_COOLDOWN * 2 then
                    lastHitTimes[k] = nil
                end
            end

            local pawns = FindAllOf("VPairedPawn") or {}
            
            local freshVictim = nil
            local freshAttacker = nil

            for _, pawn in ipairs(pawns) do
                if pawn:IsValid() then
                    local pName = ""
                    pcall(function() pName = pawn:GetFullName() end)
                    if pName == vFullName then freshVictim = pawn end
                    if pName == aFullName then freshAttacker = pawn end
                end
            end

            if not freshVictim then
                return
            end
            
            if not freshAttacker then
                return
            end

            -- Check if freshVictim has died (stealth kill check)
            local isDead = false
            local ok, res = pcall(function() return freshVictim:IsDead() end)
            if ok and res then
                isDead = true
            else
                local ok2, state = pcall(function() return freshVictim:GetLifeState() end)
                if ok2 and (state == 3 or state == 4) then
                    isDead = true
                end
            end

            if isDead then
                return
            end

            -- Update victimLoc in case they moved
            local newLoc = freshVictim:K2_GetActorLocation()
            if newLoc then
                vx, vy, vz = newLoc.X, newLoc.Y, newLoc.Z
            end

            for _, character in ipairs(pawns) do
                if not character:IsValid() then goto continue end
                local charFullName = ""
                pcall(function() charFullName = character:GetFullName() end)
                if charFullName == vFullName then goto continue end

                -- Skip the player
                local charClassName = ""
                pcall(function() charClassName = character:GetClass():GetFullName() end)
                if string.find(charClassName, "OblivionPlayerCharacter") then
                    goto continue
                end

                -- Skip summons
                if IsSummon(character) then
                    goto continue
                end

                -- Skip friendlies — only alert enemies
                local charIsEnemy, _ = IsEnemy(character)
                if not charIsEnemy then
                    goto continue
                end

                -- Distance check (12 m = 1200 UU → squared = 1 440 000)
                local charLoc = character:K2_GetActorLocation()
                if not charLoc then goto continue end
                local dx = vx - charLoc.X
                local dy = vy - charLoc.Y
                local dz = vz - charLoc.Z
                local distSq = dx*dx + dy*dy + dz*dz
                if distSq > 1440000 then
                    goto continue
                end

                -- Passed all checks — alert this friendly NPC
                local bInCombat = false
                pcall(function() bInCombat = character.bInCombatStance end)
                if bInCombat then
                    goto continue
                end

                -- Re-validate both actors RIGHT BEFORE extracting FormIDs
                -- to minimize the race window between check and use
                if not character:IsValid() or not freshAttacker:IsValid() then
                    goto continue
                end

                local teammateFormID = get_formidinstance_from_actor(character)
                local attackerFormID  = get_formidinstance_from_actor(freshAttacker)
                if teammateFormID and attackerFormID then
                    local cmd = string.format('"0x%x".StartCombat "0x%x"', teammateFormID, attackerFormID)
                    pcall(function() execute_console(cmd) end)
                end

                ::continue::
            end
        end)
    end)
end

-- ============================================================
-- HOOK REGISTRATION RETRY LOOP
-- ============================================================
local isHooked = false
local attempts = 0

LoopAsync(1000, function()
    if isHooked or attempts >= 50 then
        return true
    end

    attempts = attempts + 1
    local success, err = pcall(function()
        RegisterHook("Function /Script/Altar.VPairedPawn:OnCombatHitTaken", OnCombatHitTaken)
    end)

    if success then
        isHooked = true
        return true
    else
        return false
    end
end)
