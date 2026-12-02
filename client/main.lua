-- vanta-weapons client: takes weapons out and puts them away when the server says so, reports shots and
-- rounds left, runs the ammo-loading timer and the repair bench prompt. The server decides everything:
-- this side asks, then shows what it is told.

local Current = nil          -- { slot, name, hash, serie, throwable } the weapon the server says is out
local CurrentWeaponData = {} -- the same, in the shape qb-weapons used (other scripts read it via the event)
local CanShoot = true
local shots = 0              -- shots fired since the last report
local RepairPoints = {}      -- [k] = { IsRepairing }
local MyRepair = nil         -- { point, readyAt (game timer ms) }

local function componentHash(c) return type(c) == 'string' and joaat(c) or c end

local function isThrowable(name)
    for _, v in pairs(Config.Throwables) do if name == 'weapon_' .. v then return true end end
    return false
end

local function clean(text) return (tostring(text):gsub('~%a~', '')) end

--- Sends the rounds left and the shots fired since the last report (the server only ever lowers ammo).
local function report()
    if not Current then return end
    local ped = PlayerPedId()
    if shots > 0 then
        TriggerServerEvent('qb-weapons:server:UpdateWeaponQuality', CurrentWeaponData, shots)
        shots = 0
    end
    if Current.throwable or Config.UnlimitedAmmo[Current.name] then return end
    if not HasPedGotWeapon(ped, Current.hash, false) then return end -- already taken away: 0 would be wrong
    TriggerServerEvent('qb-weapons:server:UpdateWeaponAmmo', CurrentWeaponData, GetAmmoInPedWeapon(ped, Current.hash))
end

local function putAway()
    local ped = PlayerPedId()
    if Current then TriggerEvent('qb-weapons:client:DrawWeapon', nil) end
    SetCurrentPedWeapon(ped, `WEAPON_UNARMED`, true)
    RemoveAllPedWeapons(ped, true)
    Current, shots = nil, 0
    TriggerEvent('qb-weapons:client:SetCurrentWeapon', false, true)
end

-- ── Taking weapons out and putting them away (the server decides) ──────────

-- vanta-inventory sends this when a weapon item is used (with its slot) or taken away (without one).
RegisterNetEvent('qb-weapons:client:UseWeapon', function(weaponData)
    if type(weaponData) ~= 'table' or type(weaponData.name) ~= 'string' then return end
    local name = weaponData.name:lower()
    local slot = tonumber(weaponData.slot)
    local serie = type(weaponData.info) == 'table' and weaponData.info.serie or nil
    if Current and Current.name == name then
        local same
        if serie and Current.serie then same = serie == Current.serie else same = (not slot or slot == Current.slot) end
        if same then
            report()
            TriggerServerEvent('vanta-weapons:server:Holster')
            return
        end
    end
    if not slot then return end
    report() -- the weapon being swapped out keeps its real ammo
    TriggerServerEvent('vanta-weapons:server:Equip', slot)
end)

RegisterNetEvent('vanta-weapons:client:Equip', function(data)
    local ped = PlayerPedId()
    local name = data.name
    local hash = joaat(name)
    local info = data.info or {}
    TriggerEvent('qb-weapons:client:DrawWeapon', name)
    RemoveAllPedWeapons(ped, true)
    local throwable = isThrowable(name)
    local ammo = throwable and 1 or (tonumber(info.ammo) or 0)
    GiveWeaponToPed(ped, hash, ammo, false, false)
    SetPedAmmo(ped, hash, ammo)
    SetCurrentPedWeapon(ped, hash, true)
    for _, attachment in pairs(info.attachments or {}) do
        if type(attachment) == 'table' and attachment.component then
            GiveWeaponComponentToPed(ped, hash, componentHash(attachment.component))
        end
    end
    if info.tint then SetPedWeaponTintIndex(ped, hash, info.tint) end
    Current = { slot = data.slot, name = name, hash = hash, serie = info.serie, throwable = throwable }
    shots = 0
    TriggerEvent('qb-weapons:client:SetCurrentWeapon', { slot = data.slot, name = name, info = info }, info.quality == nil or info.quality > 0)
end)

RegisterNetEvent('vanta-weapons:client:Holster', putAway)

-- Kept for scripts that check the weapon in hand against an item that went away
RegisterNetEvent('qb-weapons:client:CheckWeapon', function(weaponName)
    if not Current or type(weaponName) ~= 'string' or Current.name ~= weaponName:lower() then return end
    TriggerEvent('qb-weapons:ResetHolster')
    report()
    TriggerServerEvent('vanta-weapons:server:Holster')
end)

-- Local state other scripts listened to in qb-weapons
RegisterNetEvent('qb-weapons:client:SetCurrentWeapon', function(data, bool)
    CurrentWeaponData = type(data) == 'table' and data or {}
    CanShoot = bool ~= false
end)

-- ── Ammo, tints, attachments ───────────────────────────────────────────────

RegisterNetEvent('vanta-weapons:client:Reload', function(duration)
    report()
    Util.Progress({ name = 'taking_bullets', label = Lang:t('info.loading_bullets'), duration = duration }, function()
        TriggerServerEvent('vanta-weapons:server:FinishReload')
    end, function()
        TriggerServerEvent('vanta-weapons:server:CancelReload')
        Util.Notify(Lang:t('error.canceled'), 'error')
    end)
end)

RegisterNetEvent('vanta-weapons:client:SetAmmo', function(ammo)
    if not Current then return end
    local ped = PlayerPedId()
    SetPedAmmo(ped, Current.hash, ammo)
    TaskReloadWeapon(ped, false)
end)

RegisterNetEvent('qb-weapons:client:EquipTint', function(weapon, tint)
    SetPedWeaponTintIndex(PlayerPedId(), weapon, tint)
end)

RegisterNetEvent('vanta-weapons:client:AddComponent', function(weapon, component)
    GiveWeaponComponentToPed(PlayerPedId(), weapon, componentHash(component))
end)

RegisterNetEvent('vanta-weapons:client:RemoveComponent', function(weapon, component)
    RemoveWeaponComponentFromPed(PlayerPedId(), weapon, componentHash(component))
end)

-- ── Shots ──────────────────────────────────────────────────────────────────

CreateThread(function()
    SetWeaponsNoAutoswap(true)
end)

CreateThread(function()
    while true do
        local wait = 250
        if Current and LocalPlayer.state.isLoggedIn then
            wait = 0
            local ped = PlayerPedId()
            if not CanShoot then DisablePlayerFiring(PlayerId(), true) end
            if IsPedShooting(ped) then
                if Current.throwable then
                    -- the thrown item is used up on the server
                    Core.Functions.TriggerCallback('prison:server:checkThrowable', function() end, Current.hash)
                else
                    shots = shots + 1
                end
            end
            -- report when the trigger is let go
            if IsControlJustReleased(0, 24) or IsDisabledControlJustReleased(0, 24) then report() end
        end
        Wait(wait)
    end
end)

-- ── Repair bench ───────────────────────────────────────────────────────────

local function repairCost()
    local weapon = Current and Core.Shared.Weapons[Current.hash]
    local ammotype = weapon and weapon.ammotype
    local class = type(ammotype) == 'string' and (ammotype:match('^AMMO_(%a+)') or ''):lower() or 'melee'
    return Config.WeaponRepairCosts[class] or Config.WeaponRepairCosts.default
end

--- What the bench offers this player: 'take', 'waiting', 'busy', 'repair' or 'nothing'.
local function benchState(k)
    if MyRepair and MyRepair.point == k then
        return GetGameTimer() >= MyRepair.readyAt and 'take' or 'waiting'
    end
    if RepairPoints[k] and RepairPoints[k].IsRepairing then return 'busy' end
    return Current and 'repair' or 'nothing'
end

local function benchText(k)
    local state = benchState(k)
    if state == 'take' then return Lang:t('info.take_weapon_back') end
    if state == 'waiting' then return Lang:t('info.weapon_will_repair') end
    if state == 'busy' then return Lang:t('info.repairshop_not_usable') end
    if state == 'repair' then return Lang:t('info.repair_weapon_price', { value = repairCost() }) end
    return Lang:t('error.no_weapon_in_hand')
end

local function useBench(k)
    local state = benchState(k)
    if state == 'take' then
        TriggerServerEvent('qb-weapons:server:TakeBackWeapon', k)
    elseif state == 'repair' then
        report()
        Core.Functions.TriggerCallback('qb-weapons:server:RepairWeapon', function() end, k, { slot = Current.slot })
    end
end

local function loadBenches()
    Core.Functions.TriggerCallback('qb-weapons:server:GetConfig', function(points)
        RepairPoints = points or {}
    end)
end

RegisterNetEvent('qb-weapons:client:SyncRepairShops', function(data, k)
    if type(data) == 'table' then RepairPoints[k] = { IsRepairing = data.IsRepairing } end
end)

RegisterNetEvent('vanta-weapons:client:MyRepair', function(data)
    MyRepair = data and { point = data.point, readyAt = GetGameTimer() + data.readyIn * 1000 } or nil
end)

RegisterNetEvent('Vanta:Client:OnPlayerLoaded', loadBenches)
RegisterNetEvent('Vanta:Client:OnPlayerUnload', function()
    putAway()
    MyRepair, RepairPoints = nil, {}
end)
AddEventHandler('onResourceStart', function(name)
    if name == GetCurrentResourceName() and LocalPlayer.state.isLoggedIn then loadBenches() end
end)

CreateThread(function()
    if Config.UseTarget then
        while GetResourceState('vanta-target') ~= 'started' do Wait(100) end
        for k, point in ipairs(Config.WeaponRepairPoints) do
            exports['vanta-target']:AddCircleZone('vanta_weaponrepair_' .. k, point.coords, 1.0, { name = 'vanta_weaponrepair_' .. k, useZ = true }, {
                options = {
                    { icon = 'fas fa-wrench', label = Lang:t('info.repair_target'), action = function() useBench(k) end,
                        canInteract = function() return benchState(k) == 'repair' end },
                    { icon = 'fas fa-hand-holding', label = Lang:t('info.take_target'), action = function() useBench(k) end,
                        canInteract = function() return benchState(k) == 'take' end },
                },
                distance = Config.RepairDistance,
            })
        end
        return
    end

    -- [E] prompt when vanta-target is off
    local shown
    while true do
        local wait = 1000
        if LocalPlayer.state.isLoggedIn then
            local pos = GetEntityCoords(PlayerPedId())
            local near
            for k, point in ipairs(Config.WeaponRepairPoints) do
                local dist = #(pos - point.coords)
                if dist < 10 then wait = 250 end
                if dist < 1.5 then near = k break end
            end
            if near then
                wait = 0
                local text = clean(benchText(near))
                if text ~= shown then
                    exports['vanta-core']:DrawText(text, 'left')
                    shown = text
                end
                if IsControlJustPressed(0, 38) then useBench(near) end
            elseif shown then
                exports['vanta-core']:HideText()
                shown = nil
            end
        end
        Wait(wait)
    end
end)
