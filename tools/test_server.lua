-- Tests for vanta-weapons's server, run with stock Lua 5.4 against fake natives, a fake Vanta Core and a
-- fake vanta-inventory (which hands out copies, like real exports do).
-- Usage (from the repo root): lua tools/test_server.lua
local failures, passes = 0, 0
local realPrint = print
local function check(name, cond, detail)
    if cond then passes = passes + 1 else
        failures = failures + 1
        realPrint('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or ''))
    end
end
print = function() end

local function transform(src)
    return src:gsub('`([^`\n]*)`', "joaat('%1')"):gsub('([%w_%.%[%]\'"]+)%s*([%+%-%*/])=%s*', '%1 = %1 %2 ')
end
local function loadFile(path)
    local f = assert(io.open(path, 'rb'))
    local src = transform(f:read('a'))
    f:close()
    assert(load(src, '@' .. path, 't', _G))()
end

local function copy(t)
    if type(t) ~= 'table' then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = copy(v) end
    return c
end

-- ── natives ──
local V = {}
V.__sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, V) end
V.__len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V) end
function joaat(s) local h = 0 for i = 1, #s do h = (h * 31 + s:lower():byte(i)) % 4294967296 end return h end
GetHashKey = joaat
local now, clock = 0, 100000
function GetGameTimer() return now end
os.time = function() return clock end
function CreateThread() end
local timeouts = {}
function SetTimeout(ms, fn) timeouts[#timeouts + 1] = fn end
function GetConvar(_, d) return d end
function GetResourceState() return 'missing' end
math.random = function(a, b) return a or 0 end

local peds = {}
function GetPlayerPed(src) return peds[src] and src + 1000 or 0 end
function GetEntityCoords(ped) return peds[ped - 1000].coords end
function GetSelectedPedWeapon(ped) return peds[ped - 1000].weapon or 0 end

local sent = {}
function TriggerClientEvent(name, target, ...) sent[#sent + 1] = { name = name, target = target, args = { ... } } end
local net, handlers = {}, {}
function RegisterNetEvent(name, fn) net[name] = fn end
function AddEventHandler(name, fn) handlers[name] = fn end
local function lastSent(name, target)
    for i = #sent, 1, -1 do if sent[i].name == name and (not target or sent[i].target == target) then return sent[i] end end
end
local function sentCount(name) local n = 0 for _, s in ipairs(sent) do if s.name == name then n = n + 1 end end return n end

-- ── fake inventory ──
local inv, full = {}, {}
local function slotsOf(src) inv[src] = inv[src] or {} return inv[src] end
local function put(src, slot, name, info, amount)
    slotsOf(src)[slot] = { name = name, slot = slot, amount = amount or 1, info = info or {}, type = name:find('^weapon_') and 'weapon' or 'item' }
end
local function firstSlot(src, name) for s, it in pairs(slotsOf(src)) do if it.name == name then return s end end end
local function count(src, name) local n = 0 for _, it in pairs(slotsOf(src)) do if it.name == name then n = n + it.amount end end return n end
local inventory = {
    GetItemBySlot = function(_, src, slot) return copy(slotsOf(src)[tonumber(slot)]) end,
    SetItemData = function(_, src, name, key, val, slot)
        local it = slotsOf(src)[tonumber(slot)]
        if not it or it.name ~= name then return false end
        it[key] = copy(val)
        return true
    end,
    RemoveItem = function(_, src, name, amount, slot)
        slot = tonumber(slot) or firstSlot(src, name)
        local it = slot and slotsOf(src)[slot]
        if not it or it.name ~= name or it.amount < amount then return false end
        it.amount = it.amount - amount
        if it.amount <= 0 then slotsOf(src)[slot] = nil end
        return true
    end,
    AddItem = function(_, src, name, amount, _, info)
        if full[src] then return false end
        local slot = 1
        while slotsOf(src)[slot] do slot = slot + 1 end
        put(src, slot, name, copy(info) or {}, amount)
        return true
    end,
}

-- ── fake core ──
local players, callbacks, commands, notes, usable, aces = {}, {}, {}, {}, {}, {}
local Core = {
    Functions = {}, Commands = {},
    Shared = {
        Items = setmetatable({}, { __index = function(_, k)
            return { name = k, label = k, type = tostring(k):find('^weapon_') and 'weapon' or 'item' }
        end }),
        Weapons = {
            [joaat('weapon_pistol')] = { name = 'weapon_pistol', ammotype = 'AMMO_PISTOL' },
            [joaat('weapon_pistol_mk2')] = { name = 'weapon_pistol_mk2', ammotype = 'AMMO_PISTOL' },
            [joaat('weapon_carbinerifle')] = { name = 'weapon_carbinerifle', ammotype = 'AMMO_RIFLE' },
            [joaat('weapon_knife')] = { name = 'weapon_knife' },
            [joaat('weapon_grenade')] = { name = 'weapon_grenade', ammotype = 'AMMO_GRENADE' },
        },
        RandomInt = function(n) return ('1'):rep(n) end,
        RandomStr = function(n) return ('A'):rep(n) end,
    },
}
function Core.Functions.GetPlayer(id)
    local p = players[id]
    if not p then return nil end
    -- like a real export: a fresh copy of the data, with functions that act on the original
    return { PlayerData = { source = id, citizenid = p.citizenid, metadata = copy(p.metadata), items = copy(slotsOf(id)) }, Functions = p.Functions }
end
function Core.Functions.GetPlayerByCitizenId(cid)
    for id, p in pairs(players) do if p.citizenid == cid then return Core.Functions.GetPlayer(id) end end
end
function Core.Functions.Notify(id, text, kind) notes[#notes + 1] = { id = id, text = text, kind = kind } end
function Core.Functions.CreateCallback(name, fn) callbacks[name] = fn end
function Core.Functions.CreateUseableItem(name, fn) usable[name] = fn end
function Core.Functions.HasPermission(id, perm)
    for _, p in ipairs(type(perm) == 'table' and perm or { perm }) do if aces[id] and aces[id][p] then return true end end
    return false
end
function Core.Commands.Add(name, _, _, _, fn, perm) commands[name] = { fn = fn, perm = perm } end
exports = setmetatable({}, {
    __call = function(_, name, fn) _G['export_' .. name] = fn end,
    __index = function(_, name)
        if name == 'vanta-core' then return { GetCoreObject = function() return Core end } end
        if name == 'vanta-inventory' then return inventory end
    end,
})

local function join(id, pos)
    local p = { citizenid = 'C' .. id, metadata = {}, cash = 10000 }
    p.Functions = {
        SetMetaData = function(k, v) p.metadata[k] = copy(v) end,
        RemoveMoney = function(kind, n) if kind ~= 'cash' or p.cash < n then return false end p.cash = p.cash - n return true end,
        AddMoney = function(_, n) p.cash = p.cash + n return true end,
    }
    players[id] = p
    peds[id] = { coords = pos or vector3(0, 0, 0) }
    inv[id] = {}
    return p
end

local function from(src, name, ...) _G.source = src net[name](...) _G.source = nil end
local function call(src, name, ...)
    local r
    callbacks[name](src, function(...) r = { ... } end, ...)
    return r and r[1], r
end
local function use(src, slot)
    local it = copy(slotsOf(src)[slot])
    usable[it.name](src, it)
end
local function lastNote(id) for i = #notes, 1, -1 do if notes[i].id == id then return notes[i] end end end
local function info(src, slot) return (slotsOf(src)[slot] or {}).info or {} end

loadFile('../vanta-core/shared/locale.lua')
loadFile('locales/en.lua')
loadFile('config.lua')
loadFile('server/main.lua')
local W = Weapons
local PISTOL = joaat('weapon_pistol')

local A = join(1)
join(2, vector3(1, 0, 0))

-- ── equipping ──
put(1, 1, 'weapon_pistol', { serie = 'SER1', ammo = 10, quality = 100 })
put(1, 2, 'water_bottle')
from(1, 'vanta-weapons:server:Equip', 2)
check('a non-weapon slot can\'t be equipped', not W.EquippedItem(1) and not lastSent('vanta-weapons:client:Equip', 1))
from(1, 'vanta-weapons:server:Equip', 7)
check('an empty slot can\'t be equipped', not W.EquippedItem(1))
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
local eq = lastSent('vanta-weapons:client:Equip', 1)
check('the weapon really in the slot is equipped', eq and eq.args[1].name == 'weapon_pistol' and eq.args[1].info.ammo == 10)
check('the server knows which weapon is out', (W.EquippedItem(1) or {}).slot == 1)

put(1, 3, 'weapon_carbinerifle', { ammo = 5000, quality = 50 })
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 3)
check('swapping goes through the server', (W.EquippedItem(1) or {}).name == 'weapon_carbinerifle')
check('stored ammo above the weapon\'s limit is clamped on equip', info(1, 3).ammo == Config.MaxAmmo.default)
check('a weapon without a serial gets one from the server', type(info(1, 3).serie) == 'string')

put(1, 4, 'weapon_pistol', { serie = 'BROKEN', quality = 0 })
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 4)
check('a broken weapon can\'t be equipped', (W.EquippedItem(1) or {}).name == 'weapon_carbinerifle' and lastNote(1).text == Lang:t('error.weapon_broken_need_repair'))

slotsOf(1)[4] = nil
from(1, 'vanta-weapons:server:Holster')
check('holstering goes through the server', W.EquippedItem(1) == nil and lastSent('vanta-weapons:client:Holster', 1))

-- ── ammo reports ──
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
from(1, 'qb-weapons:server:UpdateWeaponAmmo', { slot = 1 }, 9999)
check('a client ammo report can\'t raise ammo (qb saved any number)', info(1, 1).ammo == 10)
from(1, 'qb-weapons:server:UpdateWeaponAmmo', { slot = 3 }, 4)
check('the slot the client names is ignored: only the equipped weapon is updated', info(1, 3).ammo == Config.MaxAmmo.default and info(1, 1).ammo == 4)
from(1, 'qb-weapons:server:UpdateWeaponAmmo', nil, -50)
check('ammo never goes below zero', info(1, 1).ammo == 0)
from(1, 'qb-weapons:server:UpdateWeaponAmmo', nil, 0 / 0)
check('a NaN report is ignored', info(1, 1).ammo == 0)
from(1, 'qb-weapons:server:UpdateWeaponAmmo', nil, 3)
check('a later higher report still can\'t raise it', info(1, 1).ammo == 0)
from(2, 'qb-weapons:server:UpdateWeaponAmmo', { slot = 1 }, 100)
check('a player with nothing equipped changes nothing', info(1, 1).ammo == 0)

-- ── loading ammo ──
put(1, 5, 'rifle_ammo', nil, 2)
use(1, 5)
check('the wrong ammo type is refused', not lastSent('vanta-weapons:client:Reload', 1) and lastNote(1).text == Lang:t('error.wrong_ammo'))
put(1, 6, 'pistol_ammo', nil, 2)
peds[1].weapon = joaat('weapon_carbinerifle')
use(1, 6)
check('the weapon must be in hand (server view)', not lastSent('vanta-weapons:client:Reload', 1))
peds[1].weapon = PISTOL
use(1, 6)
local reload = lastSent('vanta-weapons:client:Reload', 1)
check('a matching box starts a timed load', reload and reload.args[1] == Config.ReloadTime.min)
from(1, 'vanta-weapons:server:FinishReload')
check('finishing straight away does nothing', info(1, 1).ammo == 0 and count(1, 'pistol_ammo') == 2)
use(1, 6)
now = now + Config.ReloadTime.min
from(1, 'vanta-weapons:server:FinishReload')
check('the server consumes one box and adds its amount', info(1, 1).ammo == 30 and count(1, 'pistol_ammo') == 1)
check('the client is told the new count', lastSent('vanta-weapons:client:SetAmmo', 1).args[1] == 30)
from(1, 'qb-weapons:server:removeWeaponAmmoItem', { name = 'pistol_ammo', slot = 6 })
check('the old removeWeaponAmmoItem event no longer touches items', count(1, 'pistol_ammo') == 1)
from(1, 'vanta-weapons:server:FinishReload')
check('a finish without a started load adds nothing', info(1, 1).ammo == 30)

inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 240, quality = 100 }, 1)
use(1, 6)
now = now + Config.ReloadTime.min
from(1, 'vanta-weapons:server:FinishReload')
check('loading stops at the weapon\'s max', info(1, 1).ammo == Config.MaxAmmo.default and count(1, 'pistol_ammo') == 0)
put(1, 6, 'pistol_ammo', nil, 1)
use(1, 6)
check('a full weapon takes no more', lastNote(1).text == Lang:t('error.max_ammo') and count(1, 'pistol_ammo') == 1)

use(1, 6)
slotsOf(1)[6] = nil
now = now + Config.ReloadTime.min
from(1, 'vanta-weapons:server:FinishReload')
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 0, quality = 100 }, 1)
check('without the box at the finish there is no ammo', info(1, 1).ammo == 0)
put(1, 6, 'pistol_ammo', nil, 1)
use(1, 6)
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 3)
now = now + Config.ReloadTime.min
from(1, 'vanta-weapons:server:FinishReload')
check('swapping weapons cancels a load', info(1, 3).ammo == Config.MaxAmmo.default and count(1, 'pistol_ammo') == 1)

local got = call(1, 'weapon:server:GetWeaponAmmo', { slot = 3 })
check('GetWeaponAmmo reads your own slot', got == Config.MaxAmmo.default)

-- ── durability ──
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
peds[1].weapon = PISTOL
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 30, quality = 100 }, 1)
now = now + 1000
from(1, 'qb-weapons:server:UpdateWeaponQuality', { slot = 1 }, 5)
check('shots wear the weapon down on the server', math.abs(info(1, 1).quality - (100 - 5 * Config.DurabilityMultiplier.weapon_pistol)) < 0.001)
local q = info(1, 1).quality
from(1, 'qb-weapons:server:UpdateWeaponQuality', { slot = 1 }, -100)
check('a negative shot count can\'t repair it', info(1, 1).quality == q)
now = now + 1000
from(1, 'qb-weapons:server:UpdateWeaponQuality', { slot = 1 }, 100000)
check('shot reports are capped by a sane rate', info(1, 1).quality >= q - Config.MaxShotsPerSecond * Config.DurabilityMultiplier.weapon_pistol - 0.001)
from(1, 'qb-weapons:server:SetWeaponQuality', { slot = 1 }, 100)
check('players can\'t set durability (qb let anyone)', info(1, 1).quality < 100)
aces[1] = { admin = true }
commands.repairweapon.fn(1, { '100' })
check('admins can, with /repairweapon', info(1, 1).quality == 100)
check('/repairweapon is admin only', commands.repairweapon.perm == 'admin')
aces[1] = nil
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 30, quality = 0.2 }, 1)
now = now + 5000
from(1, 'qb-weapons:server:UpdateWeaponQuality', nil, 5)
check('a weapon that breaks is put away', info(1, 1).quality == 0 and W.EquippedItem(1) == nil)

-- ── weapon moved inside the inventory is followed by serial ──
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 30, quality = 100 }, 1)
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
slotsOf(1)[9] = slotsOf(1)[1]
slotsOf(1)[9].slot = 9
slotsOf(1)[1] = nil
from(1, 'qb-weapons:server:UpdateWeaponAmmo', nil, 20)
check('a weapon moved to another slot is found by its serial', info(1, 9).ammo == 20)
local stolenAway = slotsOf(1)[9]
slotsOf(1)[9] = nil
from(1, 'qb-weapons:server:UpdateWeaponAmmo', nil, 1)
check('a weapon that left the inventory is put away', W.EquippedItem(1) == nil and stolenAway.info.ammo == 20)
slotsOf(1)[1] = stolenAway
stolenAway.slot = 1

-- ── attachments ──
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
put(1, 10, 'suppressor_attachment', nil, 2)
put(1, 11, 'drum_attachment')
use(1, 11)
check('an attachment that doesn\'t fit the weapon is refused', count(1, 'drum_attachment') == 1 and not info(1, 1).attachments)
use(1, 10)
local atts = info(1, 1).attachments
check('a fitting attachment is consumed and written to the weapon', count(1, 'suppressor_attachment') == 1 and atts and atts[1].component == WeaponAttachments.suppressor_attachment.weapon_pistol)
check('the component is stored by name (vanta-policejob\'s suppressor check reads it)', type(atts[1].component) == 'string' and atts[1].component:find('_SUPP'))
use(1, 10)
check('using it again doesn\'t strip it for nothing (qb removed it without giving it back)', count(1, 'suppressor_attachment') == 1 and #info(1, 1).attachments == 1)
W.Attach(1, 'suppressor_attachment', nil)
check('no free attachments: one already on is refused before anything', #info(1, 1).attachments == 1)
local list = call(1, 'qb-weapons:server:RemoveAttachment', { attachment = 'suppressor_attachment' }, { slot = 1, name = 'weapon_pistol' })
check('removing an attachment gives the item back', count(1, 'suppressor_attachment') == 2 and type(list) == 'table' and #list == 0)
now = now + 1000
local again = call(1, 'qb-weapons:server:RemoveAttachment', { attachment = 'suppressor_attachment' }, { slot = 1, name = 'weapon_pistol' })
check('only once', again == false and count(1, 'suppressor_attachment') == 2)
now = now + 1000
check('a made-up attachment name is refused', call(1, 'qb-weapons:server:RemoveAttachment', { attachment = 'gold_bar' }, { slot = 1 }) == false)
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 20, quality = 100, attachments = { { component = joaat('COMPONENT_AT_PI_SUPP_02') } } }, 1)
now = now + 1000
call(1, 'qb-weapons:server:RemoveAttachment', { attachment = 'suppressor_attachment' }, { slot = 1 })
check('older items with hashed components still come off', count(1, 'suppressor_attachment') == 3 and #info(1, 1).attachments == 0)
W.Attach(1, 'suppressor_attachment', 10)
full[1] = true
now = now + 1000
call(1, 'qb-weapons:server:RemoveAttachment', { attachment = 'suppressor_attachment' }, { slot = 1 })
check('with no room the attachment stays on the weapon', #info(1, 1).attachments == 1 and count(1, 'suppressor_attachment') == 2)
full[1] = nil
for k in pairs(slotsOf(1)) do if slotsOf(1)[k].name == 'suppressor_attachment' then slotsOf(1)[k] = nil end end
W.Attach(1, 'suppressor_attachment', 10)
check('without the item in the inventory nothing is attached', #info(1, 1).attachments == 1)

-- ── tints ──
put(1, 12, 'weapontint_2')
put(1, 13, 'weapontint_mk2_4')
use(1, 13)
check('MK2 tints only on MK2 weapons', count(1, 'weapontint_mk2_4') == 1 and info(1, 1).tint == nil)
use(1, 12)
check('a tint is consumed and saved on the equipped weapon', count(1, 'weapontint_2') == 0 and info(1, 1).tint == 2)
put(1, 12, 'weapontint_2')
use(1, 12)
check('the same tint twice is refused', count(1, 'weapontint_2') == 1)

-- ── throwables ──
put(1, 14, 'weapon_grenade', { serie = 'G1' })
check('only the equipped throwable can be used up', call(1, 'prison:server:checkThrowable', joaat('weapon_grenade')) == false and count(1, 'weapon_grenade') == 1)
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 14)
peds[1].weapon = joaat('weapon_grenade')
check('throwing the equipped grenade uses it up', call(1, 'prison:server:checkThrowable', joaat('weapon_grenade')) == true and count(1, 'weapon_grenade') == 0)
check('an unknown weapon hash doesn\'t error', call(1, 'prison:server:checkThrowable', 12345) == false)

-- ── repair bench ──
local bench = Config.WeaponRepairPoints[1].coords
inventory.SetItemData(nil, 1, 'weapon_pistol', 'info', { serie = 'SER1', ammo = 20, quality = 40 }, 1)
now = now + 1000
from(1, 'vanta-weapons:server:Equip', 1)
check('repairing from across the map is refused (qb had no distance check)', call(1, 'qb-weapons:server:RepairWeapon', 1, { slot = 1 }) == false and A.cash == 10000)
peds[1].coords = bench
A.cash = 10
check('without the cash, no repair', call(1, 'qb-weapons:server:RepairWeapon', 1, { slot = 1 }) == false and count(1, 'weapon_pistol') == 1)
A.cash = 10000
put(1, 15, 'weapon_knife', { serie = 'K1', quality = 100 })
check('an undamaged weapon isn\'t taken', call(1, 'qb-weapons:server:RepairWeapon', 1, { slot = 15 }) == false and count(1, 'weapon_knife') == 1)
check('a damaged weapon is handed in', call(1, 'qb-weapons:server:RepairWeapon', 1, { slot = 1 }) == true)
check('the server charges its own price', A.cash == 10000 - Config.WeaponRepairCosts.pistol)
check('the weapon is taken and put away', count(1, 'weapon_pistol') == 0 and W.EquippedItem(1) == nil)
check('and kept on the character', A.metadata.weaponrepair and A.metadata.weaponrepair.item.info.serie == 'SER1')

local B = join(3, bench)
put(3, 1, 'weapon_pistol', { serie = 'B1', quality = 10 })
check('a busy bench can\'t take a second weapon (qb overwrote the first one)', call(3, 'qb-weapons:server:RepairWeapon', 1, { slot = 1 }) == false and count(3, 'weapon_pistol') == 1 and B.cash == 10000)
local points = call(3, 'qb-weapons:server:GetConfig')
check('clients learn a bench is busy, not whose weapon is in it', points[1].IsRepairing == true and next(points[1].RepairingData) == nil)
local synced = lastSent('qb-weapons:client:SyncRepairShops', -1)
check('the broadcast carries no weapon or citizen data', synced and next(synced.args[1].RepairingData) == nil)

from(3, 'qb-weapons:server:TakeBackWeapon', 1)
check('another player can\'t take your weapon (qb let anyone)', count(3, 'weapon_pistol') == 1 and A.metadata.weaponrepair)
from(1, 'qb-weapons:server:TakeBackWeapon', 1)
check('the owner can\'t take it before it\'s ready', count(1, 'weapon_pistol') == 0)
clock = clock + Config.RepairTime.min
for _, fn in ipairs(timeouts) do fn() end
check('the owner is told it\'s ready', lastNote(1).kind == 'success')
peds[1].coords = vector3(500, 0, 0)
from(1, 'qb-weapons:server:TakeBackWeapon', 1)
check('nor from away from the bench', count(1, 'weapon_pistol') == 0)
peds[1].coords = bench
from(1, 'qb-weapons:server:TakeBackWeapon', 1)
local back = slotsOf(1)[firstSlot(1, 'weapon_pistol')]
check('the owner gets it back repaired, same serial', back and back.info.quality == 100 and back.info.serie == 'SER1')
from(1, 'qb-weapons:server:TakeBackWeapon', 1)
check('only once', count(1, 'weapon_pistol') == 1 and A.metadata.weaponrepair == nil)
check('the bench is free again', call(3, 'qb-weapons:server:RepairWeapon', 1, { slot = 1 }) == true)

-- ── cleanup, exports ──
now = now + 1000
from(1, 'vanta-weapons:server:Equip', firstSlot(1, 'weapon_pistol'))
_G.source = 1 handlers.playerDropped() _G.source = nil
check('a player who leaves has nothing equipped', W.EquippedItem(1) == nil)
check('getConfigWeaponAttachments export (vanta-inventory reads it)', _G.export_getConfigWeaponAttachments and _G.export_getConfigWeaponAttachments().suppressor_attachment)
check('GetEquippedWeapon export', _G.export_GetEquippedWeapon ~= nil)
for _, name in ipairs({ 'qb-weapons:server:UpdateWeaponAmmo', 'qb-weapons:server:UpdateWeaponQuality', 'qb-weapons:server:TakeBackWeapon', 'qb-weapons:server:SetWeaponQuality' }) do
    check('qb event kept: ' .. name, net[name] ~= nil)
end
for _, name in ipairs({ 'qb-weapons:server:GetConfig', 'weapon:server:GetWeaponAmmo', 'qb-weapons:server:RepairWeapon', 'prison:server:checkThrowable', 'qb-weapons:server:RemoveAttachment' }) do
    check('qb callback kept: ' .. name, callbacks[name] ~= nil)
end
check('every ammo, tint and attachment item is usable', usable.pistol_ammo and usable.weapontint_7 and usable.weapontint_mk2_32 and usable.patriotcamo_attachment)
check('every component in the config is a name', (function()
    for _, weapons in pairs(WeaponAttachments) do for _, c in pairs(weapons) do if type(c) ~= 'string' then return false end end end
    return true
end)())

-- ── every text key exists ──
for _, file in ipairs({ 'server/main.lua', 'client/main.lua', 'lib/client.lua' }) do
    local f = assert(io.open(file, 'rb'))
    local src = f:read('a')
    f:close()
    for key in src:gmatch("Lang:t%('([%w_%.]+)'") do
        if key:sub(-1) ~= '.' then check('English has ' .. key, Lang:t(key) ~= key) end
    end
    for key in src:gmatch("notify%(%w+, '([%w_%.]+)'") do check('English has ' .. key, Lang:t(key) ~= key) end
end

-- ── client files and locales compile ──
for _, file in ipairs({ 'client/main.lua', 'client/recoil.lua', 'client/weapdraw.lua', 'lib/client.lua', 'fxmanifest.lua' }) do
    local f = assert(io.open(file, 'rb'))
    local ok, err = load(transform(f:read('a')), '@' .. file)
    f:close()
    check('compiles: ' .. file, ok ~= nil, err)
end
local p = io.popen('ls locales')
for name in p:lines() do
    local f = assert(io.open('locales/' .. name, 'rb'))
    local ok, err = load(transform(f:read('a')), '@locales/' .. name)
    f:close()
    check('compiles: locales/' .. name, ok ~= nil, err)
end
p:close()

realPrint(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
