-- AlertTeammates Mod: Makes nearby NPCs react when a teammate is hit
-- VERSION 4 — Debug Build: whitelist diagnostics, FName + class name logging

print("[AlertTeammates] === MOD LOADED: VERSION 4 (DEBUG + WHITELIST FIX) ===\n")

local UEHelpers = require("UEHelpers")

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

print("[AlertTeammates] Whitelist active: " .. tostring(#enemyKeywords) .. " enemy keywords loaded.\n")

-- ============================================================
-- HELPERS
-- ============================================================

local function get_tesref_component(actor)
    return actor.TESRefComponent or actor.RefComponent or actor.TESReferenceComponent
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
local HIT_COOLDOWN = 3.0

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

    -- Always print who hit whom so we can trace whitelist decisions
    print("[AlertTeammates] HIT: Attacker=[" .. instigatorInstanceName .. "]  Target=[" .. victimInstanceName .. "]\n")

    -- Classify both parties against the whitelist
    local isInstigatorEnemy, instigatorLabel = IsEnemy(instigator)
    local isVictimEnemy,     victimLabel     = IsEnemy(victim)

    print("[AlertTeammates]   Attacker → isEnemy=" .. tostring(isInstigatorEnemy) .. "  resolved=[" .. instigatorLabel .. "]\n")
    print("[AlertTeammates]   Target   → isEnemy=" .. tostring(isVictimEnemy)     .. "  resolved=[" .. victimLabel .. "]\n")

    local targetToAttack = nil

    if isInstigatorEnemy and not isVictimEnemy then
        targetToAttack = victim
        print("[AlertTeammates]   → ENEMY hit FRIEND. Will alert enemies vs: [" .. victimInstanceName .. "]\n")
    elseif not isInstigatorEnemy and isVictimEnemy then
        targetToAttack = instigator
        print("[AlertTeammates]   → FRIEND hit ENEMY. Will alert enemies vs: [" .. instigatorInstanceName .. "]\n")
    elseif not isInstigatorEnemy and not isVictimEnemy then
        print("[AlertTeammates]   → FRIEND hit FRIEND (friendly fire). IGNORING.\n")
        return
    else
        print("[AlertTeammates]   → ENEMY hit ENEMY (infighting). IGNORING.\n")
        return
    end

    -- Throttle
    local victimFullName = victim:GetFullName()
    local currentTime = os.clock()
    if lastHitTimes[victimFullName] and (currentTime - lastHitTimes[victimFullName]) < HIT_COOLDOWN then
        print("[AlertTeammates]   → Throttled (cooldown active). Skipping.\n")
        return
    end
    lastHitTimes[victimFullName] = currentTime

    local victimLoc = victim:K2_GetActorLocation()
    if not victimLoc then
        print("[AlertTeammates]   → Failed to get victim location. Aborting.\n")
        return
    end

    -- Scan nearby enemy pawns and alert them
    local pawns = FindAllOf("VPairedPawn") or {}
    print("[AlertTeammates]   → Scanning " .. tostring(#pawns) .. " VPairedPawn(s) for nearby enemies...\n")

    local alertCount    = 0
    local skippedFriendly = 0
    local skippedDist   = 0
    local skippedPlayer = 0

    for _, character in ipairs(pawns) do
        if not character:IsValid() then goto continue end
        if character:GetFullName() == victimFullName then goto continue end

        -- Skip the player
        local charClassName = ""
        pcall(function() charClassName = character:GetClass():GetFullName() end)
        if string.find(charClassName, "OblivionPlayerCharacter") then
            skippedPlayer = skippedPlayer + 1
            goto continue
        end

        -- Skip friendlies — only alert enemies
        local charIsEnemy, charLabel = IsEnemy(character)
        if not charIsEnemy then
            skippedFriendly = skippedFriendly + 1
            goto continue
        end

        -- Distance check (12 m = 1200 UU → squared = 1 440 000)
        local charLoc = character:K2_GetActorLocation()
        if not charLoc then goto continue end
        local dx = victimLoc.X - charLoc.X
        local dy = victimLoc.Y - charLoc.Y
        local dz = victimLoc.Z - charLoc.Z
        local distSq = dx*dx + dy*dy + dz*dz
        if distSq > 1440000 then
            skippedDist = skippedDist + 1
            goto continue
        end

        -- Passed all checks — alert this friendly NPC
        local charName = "<error>"
        pcall(function() charName = character:GetFName():ToString() end)
        local distM = math.sqrt(distSq) / 100.0
        print("[AlertTeammates]     ALERTING [" .. charLabel .. "] @ " .. string.format("%.1f", distM) .. "m\n")
        alertCount = alertCount + 1

        pcall(function() character:SwitchToCombatMoveset() end)

        local teammateFormID = get_formidinstance_from_actor(character)
        local attackerFormID  = get_formidinstance_from_actor(targetToAttack)
        if teammateFormID and attackerFormID then
            local cmd = string.format('"0x%x".StartCombat "0x%x"', teammateFormID, attackerFormID)
            print("[AlertTeammates]       executing: " .. cmd .. "\n")
            execute_console(cmd)
        else
            print("[AlertTeammates]       WARNING: FormID missing. teammate=" .. tostring(teammateFormID) .. " attacker=" .. tostring(attackerFormID) .. "\n")
        end

        ::continue::
    end

    print("[AlertTeammates]   → Done. Alerted=" .. alertCount ..
          "  SkipFriendly=" .. skippedFriendly ..
          "  SkipDist=" .. skippedDist ..
          "  SkipPlayer=" .. skippedPlayer .. "\n")
end

-- ============================================================
-- HOOK REGISTRATION RETRY LOOP
-- ============================================================
local isHooked = false
local attempts = 0

LoopAsync(1000, function()
    if isHooked or attempts >= 50 then
        if not isHooked then
            print("[AlertTeammates] FAILED to hook after 50 attempts.\n")
        end
        return true
    end

    attempts = attempts + 1
    local success, err = pcall(function()
        RegisterHook("Function /Script/Altar.VPairedPawn:OnCombatHitTaken", OnCombatHitTaken)
    end)

    if success then
        isHooked = true
        print("[AlertTeammates] Hook registered after " .. tostring(attempts) .. " attempt(s). Mod ready.\n")
        return true
    else
        if attempts == 1 then
            print("[AlertTeammates] Hook not ready, retrying... err=" .. tostring(err) .. "\n")
        end
        return false
    end
end)
