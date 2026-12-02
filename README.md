# vanta-weapons

Weapons for [Vanta Core](https://github.com/Vanta-Core-FiveM/vanta-core). Forked from qb-weapons.

- **Equipping:** using a weapon item (from the inventory or the hotbar) takes it out; using it again puts it
  away. Swapping to another weapon goes through the server too.
- **Ammo:** each weapon keeps its rounds in the item (`info.ammo`). Ammo boxes (`pistol_ammo`, `rifle_ammo`,
  `smg_ammo`, `shotgun_ammo`, `mg_ammo`, `snp_ammo`, `emp_ammo`) load the weapon in your hand after a short
  progress bar.
- **Durability:** shooting wears a weapon down (`info.quality`). A broken weapon can't be taken out until it's
  repaired.
- **Attachments and tints:** use an attachment item (scopes, suppressors, grips, clips, camos...) or a tint item
  with the weapon out. Attachments come off again from the inventory's weapon panel.
- **Repair bench:** hand in a damaged weapon at the bench (vanta-target, or `[E]`), pay in cash, and pick it up
  repaired a few minutes later. It waits on your character, so a restart or coming back late doesn't lose it.
- **Holster animations** and **recoil**, as in qb-weapons.
- **Serials:** weapons get a serial (`info.serie`) from vanta-inventory when they are created; older items
  without one get one the first time they're taken out. vanta-policejob reads it for bullet casings.

## Requirements

- [vanta-core](https://github.com/Vanta-Core-FiveM/vanta-core)
- [vanta-inventory](https://github.com/Vanta-Core-FiveM/vanta-inventory)
- [vanta-target](https://github.com/Vanta-Core-FiveM/vanta-target) (optional; without it the bench uses an `[E]` prompt)

## Installation

Put this folder in your `resources` directory and add, after `vanta-core` and `vanta-inventory`:

```cfg
ensure vanta-weapons
```

It also answers to the `qb-weapons` name. Settings are in `config.lua` (ammo per box and per weapon, durability
loss, the shot rate cap, repair prices and times, attachment components).

### For other resources

```lua
-- server: the weapon item a player has out (a copy), or nil
local item = exports['vanta-weapons']:GetEquippedWeapon(source)

-- either side: attachment item -> { [weapon name] = component name }
local attachments = exports['vanta-weapons']:getConfigWeaponAttachments()
```

The qb-weapons events and callbacks are kept (`qb-weapons:client:UseWeapon`, `qb-weapons:server:UpdateWeaponAmmo`,
`qb-weapons:server:UpdateWeaponQuality`, `qb-weapons:server:RemoveAttachment`, `qb-weapons:server:RepairWeapon`,
`qb-weapons:server:TakeBackWeapon`, `weapon:server:GetWeaponAmmo`, `prison:server:checkThrowable`...), but they
all go through the checks below.

## Security

The server decides which weapon a player has out and owns everything stored on it. A client can only ask:

- **Equipping:** the server looks up the slot itself; it must hold a weapon that isn't broken. Weapons are
  followed by serial when they move in the inventory, and put away when they leave it.
- **Ammo:** a client's "rounds left" report can only lower the stored count, never raise it. Ammo boxes are
  consumed by the server, after a load time it picks, and only add the configured amount, only to a weapon with
  the matching ammo type, never past the weapon's max.
- **Durability:** goes down on the server from shot reports, capped at `Config.MaxShotsPerSecond`. Only admins
  can set it (`/repairweapon`).
- **Attachments and tints:** the item must be in your inventory and the attachment must fit the weapon you have
  out; the server consumes it and writes it on the weapon. Taking one off gives the item back once.
- **Repairs:** the server checks you're at the bench, the bench is free and the weapon is damaged, charges its
  own price and gives the weapon back only to its owner, once, when it's ready.

### Changes from qb-weapons

- **Infinite ammo:** `qb-weapons:server:UpdateWeaponAmmo` saved whatever ammo count a client sent onto any slot of
  its inventory, so a cheater could give any weapon thousands of rounds that stayed on the item.
- **Free ammo boxes:** the client loaded the ammo and then asked the server to remove the box, so skipping that
  second request kept the box forever.
- **Free repairs:** `qb-weapons:server:SetWeaponQuality` set the durability of any item in the sender's inventory
  with no permission check.
- **Stealing repaired weapons:** `qb-weapons:server:TakeBackWeapon` gave the weapon on any bench to whoever asked,
  from anywhere, before it was even ready.
- **Losing weapons at the bench:** the server never checked a bench was free, so a second player's repair
  overwrote the first one's weapon, which was then gone. A repaired weapon nobody collected within 7 minutes was
  also deleted. The bench also had no distance check.
- **Leaking other players' data:** every client was sent the full weapon item (serial, attachments) and citizen
  ID of whoever was using a bench.
- **Lost attachments:** using an attachment that was already on the weapon took it off without giving it back.
  Attachments and tints also went on the first weapon of that name in the inventory, not the one in hand.
- Crashes on bad input: unknown weapon hashes in `prison:server:checkThrowable`, unknown attachment names in
  `RemoveAttachment`, melee weapons at the repair bench and weapons missing from the durability list.
- Attachments were saved as hashes but re-applied (and removed by vanta-inventory) with `joaat()` of that
  number, which isn't the component; components are now stored by name, and older hashed ones still work.
  This also makes vanta-policejob's suppressor check work (it looks for `_SUPP` in the name).
- Replaced the `progressbar` resource with the built-in progress bar, the 3D text with the Vanta text prompt or
  vanta-target, and the `qb-phone` repair mail with a notification. `/repairweapon` is now for admins.
- Snowballs work like other throwables (one at a time, used up when thrown).

## Testing

```sh
lua tools/test_server.lua
```

Runs the server code against fake natives and a fake inventory (141 checks: each of the holes above, equipping,
swapping and holstering, ammo reports and loading, durability and the rate cap, attachments and tints,
throwables, the repair bench, the kept qb events and exports, every text key, and that the client files and
locales compile).

## Credits

Based on qb-weapons by Kakarot and the QBCore Framework team; their history is kept in this repository's git log.

## License

GPL-3.0, like qb-weapons (see LICENSE).
