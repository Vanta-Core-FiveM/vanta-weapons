local Translations = {
    error = {
        canceled = 'Canceled',
        max_ammo = 'Max Ammo Capacity',
        no_weapon = 'You have no weapon.',
        wrong_ammo = 'Your ammo type is wrong.',
        no_support_attachment = 'This weapon does not support this attachment.',
        no_weapon_in_hand = 'You dont have a weapon in your hand.',
        weapon_broken = 'This weapon is broken and can not be used.',
        no_damage_on_weapon = 'This weapon is not damaged..',
        weapon_broken_need_repair = 'Your weapon is broken, you need to repair it before you can use it again.',
        attachment_already_on_weapon = 'You already have a %{value} on your weapon.',
        mk2_only = 'This tint is only for MK2 weapons.',
        tint_already = 'This tint is already applied to your weapon.',
        no_room = 'You have no room for that.',
        already_repairing = 'You already have a weapon in for repair.',
        no_money = 'You need $%{value} in cash.',
    },
    success = {
        reloaded = 'Reloaded'
    },
    info = {
        loading_bullets = 'Loading Bullets',
        repairshop_not_usable = 'The repair bench is in use.',
        weapon_will_repair = 'Your weapon is being repaired.',
        take_weapon_back = '[E] Take weapon back',
        repair_weapon_price = '[E] Repair weapon ($%{value})',
        repair_target = 'Repair weapon',
        take_target = 'Take weapon back',
        removed_attachment = 'You removed %{value} from your weapon!',
        hp_of_weapon = 'Durability of your weapon'
    },
    progress = {
        cancel_hint = '[X] Cancel',
    },
    mail = {
        sender = 'Tyrone',
        subject = 'Repair',
        message = 'Your %{value} is repaired. You can pick it up at the bench.'
    },
}

Lang = Locale:new({
    phrases = Translations,
    warnOnMissing = true
})
