-- vanta-weapons server. It decides which weapon a player has out and owns everything stored on the weapon
-- item: ammo (info.ammo), durability (info.quality), attachments, tint and serial (info.serie).
-- Clients only ask: "equip the weapon in slot 3", "I fired 4 shots and have 26 rounds left", "load this box".
-- The server checks the item is really in that slot, never lets a report raise ammo or durability, and
-- consumes ammo boxes, attachments and tints itself.

Core = exports['vanta-core']:GetCoreObject()

local Equipped = {}   -- [src] = { slot, name, serie, hash, shotAt }
local Reloads = {}    -- [src] = { ammoItem, itemSlot, serie, startedAt, duration }
local Busy = {}       -- [repair point] = { citizenid, readyAt } while a bench is working
local lastAsk = {}    -- [src] = { [kind] = ms } small rate limits

local W = {}
Weapons = W -- for the tests

local TIMING_SLACK = 300 -- ms a finished reload may arrive early (network jitter)

local function now() return GetGameTimer() end

local function inventory() return exports['vanta-inventory'] end

local function notify(src, key, kind, subs)
    -- some translations still carry GTA colour codes or <br> from qb-weapons' 3D text and phone mail
    local text = Lang:t(key, subs):gsub('<[^>]+>', ' '):gsub('~%a~', '')
    Core.Functions.Notify(src, text, kind or 'primary')
end

--- True at most once per `ms` for this player and kind of request.
local function rateOk(src, kind, ms)
    local t = now()
    lastAsk[src] = lastAsk[src] or {}
    if lastAsk[src][kind] and t - lastAsk[src][kind] < ms then return false end
    lastAsk[src][kind] = t
    return true
end

local function hashOf(name) return GetHashKey(name) end

local function inList(list, value)
    for _, v in pairs(list) do if v == value then return true end end
    return false
end

local function isThrowable(name)
    for _, v in pairs(Config.Throwables) do if name == 'weapon_' .. v then return true end end
    return false
end

--- Component names (strings) and hashes (numbers, from older items) compare as the same component.
local function componentHash(c)
    if type(c) == 'string' then return GetHashKey(c) end
    return tonumber(c)
end
W.ComponentHash = componentHash

local function isWeaponItem(item)
    if type(item) ~= 'table' or type(item.name) ~= 'string' then return false end
    local shared = Core.Shared.Items[item.name]
    return shared ~= nil and shared.type == 'weapon' and (tonumber(item.amount) or 0) >= 1
end

local function itemsOf(src)
    local Player = Core.Functions.GetPlayer(src)
    return Player and Player.PlayerData.items or {}
end

local function maxAmmo(name)
    local weapon = Core.Shared.Weapons[hashOf(name)]
    local ammoType = weapon and weapon.ammotype
    return Config.MaxAmmo[ammoType or ''] or Config.MaxAmmo.default
end
W.MaxAmmo = maxAmmo

--- Writes a weapon item's info back through the inventory (exports hand out copies, so the table we hold
--- is never the inventory's own).
local function saveInfo(src, item)
    return inventory():SetItemData(src, item.name, 'info', item.info, item.slot)
end

local function newSerial()
    local S = Core.Shared
    return tostring(S.RandomInt(2) .. S.RandomStr(3) .. S.RandomInt(1) .. S.RandomStr(2) .. S.RandomInt(3) .. S.RandomStr(4))
end

-- ── Which weapon is out ────────────────────────────────────────────────────

--- The item of the weapon this player has out, looked up on the server each time. If it was moved to
--- another slot it is found again by its serial; if it left the inventory the player is made to holster.
function W.EquippedItem(src)
    local e = Equipped[src]
    if not e then return nil end
    local item = inventory():GetItemBySlot(src, e.slot)
    local function same(it)
        return isWeaponItem(it) and it.name == e.name and (not e.serie or (type(it.info) == 'table' and it.info.serie == e.serie))
    end
    if not same(item) then
        item = nil
        if e.serie then
            for _, it in pairs(itemsOf(src)) do
                if same(it) then item = it break end
            end
        end
        if not item then
            W.Holster(src)
            return nil
        end
        e.slot = item.slot
    end
    item.info = type(item.info) == 'table' and item.info or {}
    return item, e
end

--- The ped's weapon as the server sees it must be the equipped one (0 when the server can't tell).
local function holding(src, e)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return true end
    local selected = GetSelectedPedWeapon(ped)
    return selected == 0 or selected == e.hash
end

function W.Holster(src)
    Equipped[src] = nil
    Reloads[src] = nil
    TriggerClientEvent('vanta-weapons:client:Holster', src)
end

--- Takes out the weapon in `slot` if it really is there and isn't broken.
function W.Equip(src, slot)
    slot = tonumber(slot)
    if not slot or not Core.Functions.GetPlayer(src) then return false end
    local item = inventory():GetItemBySlot(src, slot)
    if not isWeaponItem(item) then return false end
    item.info = type(item.info) == 'table' and item.info or {}
    local info = item.info

    local quality = tonumber(info.quality)
    if quality and quality <= 0 then
        notify(src, 'error.weapon_broken_need_repair', 'error')
        return false
    end

    -- Tidy what's stored: a serial for older items, ammo within the weapon's limits.
    local changed = false
    if not info.serie then info.serie = newSerial() changed = true end
    local ammo = math.floor(tonumber(info.ammo) or 0)
    local clamped = math.max(0, math.min(ammo, maxAmmo(item.name)))
    if clamped ~= info.ammo then info.ammo = clamped changed = true end
    if changed then saveInfo(src, item) end

    Reloads[src] = nil
    Equipped[src] = { slot = slot, name = item.name, serie = info.serie, hash = hashOf(item.name), shotAt = now() }
    TriggerClientEvent('vanta-weapons:client:Equip', src, {
        slot = slot,
        name = item.name,
        info = {
            ammo = Config.UnlimitedAmmo[item.name] or info.ammo,
            attachments = info.attachments,
            tint = info.tint,
            quality = info.quality,
            serie = info.serie,
        },
    })
    return true
end

RegisterNetEvent('vanta-weapons:server:Equip', function(slot)
    local src = source
    if not rateOk(src, 'equip', 250) then return end
    W.Equip(src, slot)
end)

-- Holstering: the client may report the rounds left; it can only lower the stored count.
RegisterNetEvent('vanta-weapons:server:Holster', function(ammoLeft)
    local src = source
    if ammoLeft ~= nil then W.ReportAmmo(src, ammoLeft) end
    W.Holster(src)
end)

-- ── Ammo ───────────────────────────────────────────────────────────────────

--- A client report of the rounds left in the equipped weapon. It may only lower the stored count.
function W.ReportAmmo(src, amount)
    amount = tonumber(amount)
    if not amount or amount ~= amount then return false end
    local item, e = W.EquippedItem(src)
    if not item or Config.UnlimitedAmmo[item.name] then return false end
    amount = math.max(0, math.floor(amount))
    local stored = tonumber(item.info.ammo) or 0
    if amount >= stored then return false end
    item.info.ammo = amount
    saveInfo(src, item)
    e.ammo = amount
    return true
end

-- qb-weapons name. The weapon data the client sends is ignored: only the equipped weapon is updated.
RegisterNetEvent('qb-weapons:server:UpdateWeaponAmmo', function(_, amount)
    W.ReportAmmo(source, amount)
end)

-- Using an ammo box: the server checks the weapon in hand takes it and starts a timed load.
function W.StartReload(src, ammoItem, usedItem)
    local ammo = Config.AmmoTypes[ammoItem]
    if not ammo then return false end
    if Reloads[src] then return false end
    local item, e = W.EquippedItem(src)
    if not item then notify(src, 'error.no_weapon', 'error') return false end
    if not holding(src, e) then notify(src, 'error.no_weapon_in_hand', 'error') return false end
    local weapon = Core.Shared.Weapons[e.hash]
    if not weapon or (weapon.ammotype or ''):upper() ~= ammo.ammoType:upper() then
        notify(src, 'error.wrong_ammo', 'error')
        return false
    end
    if (tonumber(item.info.ammo) or 0) >= maxAmmo(item.name) then
        notify(src, 'error.max_ammo', 'error')
        return false
    end
    local duration = math.random(Config.ReloadTime.min, Config.ReloadTime.max)
    Reloads[src] = { ammoItem = ammoItem, itemSlot = usedItem and usedItem.slot, serie = e.serie, startedAt = now(), duration = duration }
    TriggerClientEvent('vanta-weapons:client:Reload', src, duration)
    return true
end

--- The load finished on the client. The server checks the time, consumes one box and adds its amount.
function W.FinishReload(src)
    local r = Reloads[src]
    Reloads[src] = nil
    if not r or now() - r.startedAt < r.duration - TIMING_SLACK then return false end
    local item, e = W.EquippedItem(src)
    if not item or e.serie ~= r.serie or not holding(src, e) then return false end
    local limit = maxAmmo(item.name)
    local current = tonumber(item.info.ammo) or 0
    if current >= limit then notify(src, 'error.max_ammo', 'error') return false end
    local inv = inventory()
    local removed = (r.itemSlot and inv:RemoveItem(src, r.ammoItem, 1, r.itemSlot, 'vanta-weapons:reload'))
        or inv:RemoveItem(src, r.ammoItem, 1, false, 'vanta-weapons:reload')
    if not removed then return false end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[r.ammoItem], 'remove')
    -- removing the box may have shifted items, so look the weapon up again before writing
    item = W.EquippedItem(src)
    if not item then return false end
    item.info.ammo = math.min(limit, (tonumber(item.info.ammo) or 0) + Config.AmmoTypes[r.ammoItem].amount)
    saveInfo(src, item)
    TriggerClientEvent('vanta-weapons:client:SetAmmo', src, item.info.ammo)
    notify(src, 'success.reloaded', 'success')
    return true
end

RegisterNetEvent('vanta-weapons:server:FinishReload', function() W.FinishReload(source) end)
RegisterNetEvent('vanta-weapons:server:CancelReload', function() Reloads[source] = nil end)

for ammoItem in pairs(Config.AmmoTypes) do
    Core.Functions.CreateUseableItem(ammoItem, function(source, item)
        W.StartReload(source, ammoItem, item)
    end)
end

-- qb-weapons let the client remove its own ammo box after loading it (or not). The server consumes the box
-- now, so this old event does nothing.
RegisterNetEvent('qb-weapons:server:removeWeaponAmmoItem', function() end)

Core.Functions.CreateCallback('weapon:server:GetWeaponAmmo', function(source, cb, WeaponData)
    local slot = type(WeaponData) == 'table' and tonumber(WeaponData.slot)
    local item = slot and inventory():GetItemBySlot(source, slot)
    local ammo = isWeaponItem(item) and type(item.info) == 'table' and tonumber(item.info.ammo) or 0
    cb(ammo, isWeaponItem(item) and item.name or nil)
end)

-- ── Durability ─────────────────────────────────────────────────────────────

--- Wears the equipped weapon down by `shots`, at most MaxShotsPerSecond since the last report.
function W.ReportShots(src, shots)
    shots = math.floor(tonumber(shots) or 0)
    if shots <= 0 then return false end
    local item, e = W.EquippedItem(src)
    if not item or not holding(src, e) then return false end
    local t = now()
    local allowed = math.max(1, math.floor((t - (e.shotAt or t)) / 1000 * Config.MaxShotsPerSecond))
    e.shotAt = t
    shots = math.min(shots, allowed)
    if inList(Config.DurabilityBlockedWeapons, item.name) then return false end
    local loss = Config.DurabilityMultiplier[item.name] or Config.DefaultDurabilityLoss
    local quality = tonumber(item.info.quality) or 100
    quality = math.max(0, math.floor((quality - loss * shots) * 100 + 0.5) / 100)
    item.info.quality = quality
    saveInfo(src, item)
    if quality <= 0 then
        notify(src, 'error.weapon_broken_need_repair', 'error')
        W.Holster(src)
    end
    return true
end

RegisterNetEvent('qb-weapons:server:UpdateWeaponQuality', function(_, shots)
    W.ReportShots(source, shots)
end)

-- Throwables: the item is used up when thrown. Only the equipped throwable can be removed.
Core.Functions.CreateCallback('prison:server:checkThrowable', function(source, cb, weapon)
    local item, e = W.EquippedItem(source)
    if not item or not isThrowable(item.name) or (tonumber(weapon) and tonumber(weapon) ~= e.hash) then return cb(false) end
    if not rateOk(source, 'throw', 500) then return cb(false) end
    local ok = inventory():RemoveItem(source, item.name, 1, item.slot, 'vanta-weapons:throw')
    if ok then W.Holster(source) end -- it's gone; the client puts its hand down
    cb(ok and true or false)
end)

-- Admins set the durability of the weapon they have out.
function W.SetQuality(src, hp)
    if not Core.Functions.HasPermission(src, { 'god', 'admin' }) then return false end
    hp = tonumber(hp)
    local item = W.EquippedItem(src)
    if not hp or not item then return false end
    item.info.quality = math.max(0, math.min(100, hp))
    saveInfo(src, item)
    return true
end

RegisterNetEvent('qb-weapons:server:SetWeaponQuality', function(_, hp) W.SetQuality(source, hp) end)

Core.Commands.Add('repairweapon', 'Repair Weapon (Admin Only)', { { name = 'hp', help = Lang:t('info.hp_of_weapon') } }, true, function(source, args)
    if not W.SetQuality(source, args[1]) then notify(source, 'error.no_weapon_in_hand', 'error') end
end, 'admin')

-- ── Tints ──────────────────────────────────────────────────────────────────

function W.ApplyTint(src, tintItem, tintIndex, isMK2)
    local item, e = W.EquippedItem(src)
    if not item or not holding(src, e) then notify(src, 'error.no_weapon_in_hand', 'error') return false end
    if isMK2 and not item.name:find('mk2') then notify(src, 'error.mk2_only', 'error') return false end
    if item.info.tint == tintIndex then notify(src, 'error.tint_already', 'error') return false end
    if not inventory():RemoveItem(src, tintItem.name, 1, tintItem.slot, 'vanta-weapons:tint') then return false end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[tintItem.name], 'remove')
    item = W.EquippedItem(src)
    if not item then return false end
    item.info.tint = tintIndex
    saveInfo(src, item)
    TriggerClientEvent('qb-weapons:client:EquipTint', src, e.hash, tintIndex)
    return true
end

for i = 0, 7 do
    Core.Functions.CreateUseableItem('weapontint_' .. i, function(source, item)
        W.ApplyTint(source, { name = 'weapontint_' .. i, slot = item and item.slot }, i, false)
    end)
end

for i = 0, 32 do
    Core.Functions.CreateUseableItem('weapontint_mk2_' .. i, function(source, item)
        W.ApplyTint(source, { name = 'weapontint_mk2_' .. i, slot = item and item.slot }, i, true)
    end)
end

-- ── Attachments ────────────────────────────────────────────────────────────

local function findAttachment(attachments, component)
    local want = componentHash(component)
    for k, v in pairs(attachments or {}) do
        if type(v) == 'table' and componentHash(v.component) == want then return k end
    end
end

--- Puts an attachment item on the equipped weapon. It must fit that weapon (WeaponAttachments) and is
--- used up.
function W.Attach(src, attachmentItem, itemSlot)
    local item, e = W.EquippedItem(src)
    if not item or not holding(src, e) then notify(src, 'error.no_weapon_in_hand', 'error') return false end
    local component = WeaponAttachments[attachmentItem] and WeaponAttachments[attachmentItem][item.name]
    if not component then notify(src, 'error.no_support_attachment', 'error') return false end
    if findAttachment(item.info.attachments, component) then
        local label = Core.Shared.Items[attachmentItem] and Core.Shared.Items[attachmentItem].label or attachmentItem
        notify(src, 'error.attachment_already_on_weapon', 'error', { value = label })
        return false
    end
    if not inventory():RemoveItem(src, attachmentItem, 1, itemSlot, 'vanta-weapons:attach') then return false end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[attachmentItem], 'remove')
    item = W.EquippedItem(src)
    if not item then return false end
    item.info.attachments = type(item.info.attachments) == 'table' and item.info.attachments or {}
    item.info.attachments[#item.info.attachments + 1] = { component = component }
    saveInfo(src, item)
    TriggerClientEvent('vanta-weapons:client:AddComponent', src, e.hash, component)
    return true
end

for attachmentItem in pairs(WeaponAttachments) do
    Core.Functions.CreateUseableItem(attachmentItem, function(source, item)
        W.Attach(source, attachmentItem, item and item.slot)
    end)
end

--- Takes an attachment off the weapon in `slot` (from the inventory's weapon panel) and gives the item
--- back, once. Returns the weapon's remaining attachments, or false.
function W.Detach(src, attachmentItem, slot)
    slot = tonumber(slot)
    if type(attachmentItem) ~= 'string' or not WeaponAttachments[attachmentItem] or not slot then return false end
    if not rateOk(src, 'detach', 250) then return false end
    local item = inventory():GetItemBySlot(src, slot)
    if not isWeaponItem(item) or type(item.info) ~= 'table' then return false end
    local component = WeaponAttachments[attachmentItem][item.name]
    local index = component and findAttachment(item.info.attachments, component)
    if not index then return false end
    table.remove(item.info.attachments, index)
    if not saveInfo(src, item) then return false end
    if not inventory():AddItem(src, attachmentItem, 1, false, false, 'vanta-weapons:detach') then
        -- no room: put it back on the weapon
        table.insert(item.info.attachments, index, { component = component })
        saveInfo(src, item)
        notify(src, 'error.no_room', 'error')
        return false
    end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[attachmentItem], 'add')
    local label = Core.Shared.Items[attachmentItem] and Core.Shared.Items[attachmentItem].label or attachmentItem
    notify(src, 'info.removed_attachment', 'primary', { value = label })
    local e = Equipped[src]
    if e and e.slot == slot then TriggerClientEvent('vanta-weapons:client:RemoveComponent', src, e.hash, component) end
    return item.info.attachments
end

-- qb-weapons callback, used by vanta-inventory's weapon panel
Core.Functions.CreateCallback('qb-weapons:server:RemoveAttachment', function(source, cb, AttachmentData, WeaponData)
    if type(AttachmentData) ~= 'table' or type(WeaponData) ~= 'table' then return cb(false) end
    cb(W.Detach(source, AttachmentData.attachment, WeaponData.slot))
end)

-- ── Repair bench ───────────────────────────────────────────────────────────

local function splitClass(ammotype)
    if type(ammotype) ~= 'string' then return 'melee' end
    return (ammotype:match('^AMMO_([%a]+)') or ''):lower()
end

function W.RepairCost(name)
    local weapon = Core.Shared.Weapons[hashOf(name)]
    local class = splitClass(weapon and weapon.ammotype)
    return Config.WeaponRepairCosts[class] or Config.WeaponRepairCosts.default
end

local function nearPoint(src, k)
    local point = Config.WeaponRepairPoints[k]
    if not point then return false end
    local ped = GetPlayerPed(src)
    return ped ~= 0 and #(GetEntityCoords(ped) - point.coords) <= Config.RepairDistance
end

local function benchBusy(k)
    local b = Busy[k]
    if b and os.time() >= b.readyAt then Busy[k] = nil b = nil end
    return b ~= nil
end

--- What a client may know about the benches: busy or not. Nothing about whose weapon is in there.
local function publicPoints()
    local list = {}
    for k in ipairs(Config.WeaponRepairPoints) do
        list[k] = { IsRepairing = benchBusy(k), RepairingData = {} }
    end
    return list
end

local function syncBench(k)
    TriggerClientEvent('qb-weapons:client:SyncRepairShops', -1, { IsRepairing = benchBusy(k), RepairingData = {} }, k)
end

--- This character's weapon at a bench, if any: { point, readyIn (seconds) }.
local function myRepair(Player)
    local r = Player.PlayerData.metadata and Player.PlayerData.metadata.weaponrepair
    if type(r) ~= 'table' or not r.item then return nil end
    return { point = r.point, readyIn = math.max(0, r.readyAt - os.time()) }
end

local function sendMine(src, Player)
    TriggerClientEvent('vanta-weapons:client:MyRepair', src, myRepair(Player))
end

--- Hands a weapon in at bench `k`. The weapon is the one in `slot` if given, else the one in hand. The
--- server checks the distance, that the bench is free, the weapon is damaged, and takes the money.
function W.Repair(src, k, slot)
    k = tonumber(k)
    local Player = Core.Functions.GetPlayer(src)
    if not Player or not k or not nearPoint(src, k) then return false end
    if benchBusy(k) then notify(src, 'info.repairshop_not_usable', 'error') return false end
    if myRepair(Player) then notify(src, 'error.already_repairing', 'error') return false end

    local item
    if tonumber(slot) then
        item = inventory():GetItemBySlot(src, tonumber(slot))
    else
        item = W.EquippedItem(src)
    end
    if not isWeaponItem(item) then notify(src, 'error.no_weapon_in_hand', 'error') return false end
    item.info = type(item.info) == 'table' and item.info or {}
    if not tonumber(item.info.quality) or tonumber(item.info.quality) >= 100 then
        notify(src, 'error.no_damage_on_weapon', 'error')
        return false
    end

    local cost = W.RepairCost(item.name)
    if not Player.Functions.RemoveMoney('cash', cost, 'weapon-repair') then
        notify(src, 'error.no_money', 'error', { value = cost })
        return false
    end
    if not inventory():RemoveItem(src, item.name, 1, item.slot, 'vanta-weapons:repair') then
        Player.Functions.AddMoney('cash', cost, 'weapon-repair-refund')
        return false
    end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[item.name], 'remove')
    local e = Equipped[src]
    if e and e.serie == item.info.serie then W.Holster(src) end

    local seconds = math.random(Config.RepairTime.min, Config.RepairTime.max)
    local readyAt = os.time() + seconds
    -- Kept on the character (saved with them) so the weapon survives a restart or a late pickup.
    Player.Functions.SetMetaData('weaponrepair', { point = k, readyAt = readyAt, item = { name = item.name, info = item.info } })
    Busy[k] = { citizenid = Player.PlayerData.citizenid, readyAt = readyAt }
    syncBench(k)
    sendMine(src, Player)
    notify(src, 'info.weapon_will_repair', 'success')

    local citizenid = Player.PlayerData.citizenid
    SetTimeout(seconds * 1000, function()
        syncBench(k)
        local owner = Core.Functions.GetPlayerByCitizenId(citizenid)
        if owner then notify(owner.PlayerData.source, 'mail.message', 'success', { value = (Core.Shared.Items[item.name] or {}).label or item.name }) end
    end)
    return true
end

-- qb-weapons callback name. The client's weapon data only picks which slot; the server checks it.
Core.Functions.CreateCallback('qb-weapons:server:RepairWeapon', function(source, cb, point, data)
    cb(W.Repair(source, point, type(data) == 'table' and data.slot or nil))
end)

--- Picks up this character's repaired weapon, once, at the bench it was left at, once it's ready.
function W.TakeBack(src, k)
    k = tonumber(k)
    local Player = Core.Functions.GetPlayer(src)
    if not Player or not k or not nearPoint(src, k) then return false end
    local r = Player.PlayerData.metadata.weaponrepair
    if type(r) ~= 'table' or not r.item or r.point ~= k then return false end
    if os.time() < r.readyAt then notify(src, 'info.weapon_will_repair', 'error') return false end
    local info = type(r.item.info) == 'table' and r.item.info or {}
    info.quality = 100
    -- clear first, so a second request can't hand it out again
    Player.Functions.SetMetaData('weaponrepair', nil)
    if not inventory():AddItem(src, r.item.name, 1, false, info, 'vanta-weapons:repair-pickup') then
        Player.Functions.SetMetaData('weaponrepair', r)
        notify(src, 'error.no_room', 'error')
        return false
    end
    TriggerClientEvent('vanta-inventory:client:ItemBox', src, Core.Shared.Items[r.item.name], 'add')
    sendMine(src, Player)
    return true
end

RegisterNetEvent('qb-weapons:server:TakeBackWeapon', function(k) W.TakeBack(source, k) end)

Core.Functions.CreateCallback('qb-weapons:server:GetConfig', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    if Player then sendMine(source, Player) end
    cb(publicPoints())
end)

-- ── Cleanup and exports ────────────────────────────────────────────────────

local function forget(src)
    Equipped[src], Reloads[src], lastAsk[src] = nil, nil, nil
end
AddEventHandler('playerDropped', function() forget(source) end)
AddEventHandler('Vanta:Server:OnPlayerUnload', function(src) forget(tonumber(src)) end)

--- The weapon item a player has out (a copy), or nil.
exports('GetEquippedWeapon', function(src) return (W.EquippedItem(tonumber(src))) end)
