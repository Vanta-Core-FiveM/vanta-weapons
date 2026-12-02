fx_version 'cerulean'
game 'gta5'
lua54 'yes'
name 'vanta-weapons'
author 'Vanta Core (based on qb-weapons by Kakarot)'
description 'Weapons for Vanta Core: equipping, ammo, durability, attachments, tints and repairs, all kept on the server'
version '2.0.0'
repository 'https://github.com/Vanta-Core-FiveM/vanta-weapons'

-- Resources that use qb-weapons's exports, events and callbacks (vanta-inventory does) keep working.
provide 'qb-weapons'

shared_scripts {
    '@vanta-core/shared/locale.lua',
    'locales/en.lua',
    'locales/*.lua',
    'config.lua',
}

client_scripts {
    'lib/client.lua',
    'client/main.lua',
    'client/recoil.lua',
    'client/weapdraw.lua',
}

server_script 'server/main.lua'

files {
    'weaponsnspistol.meta'
}

data_file 'WEAPONINFO_FILE_PATCH' 'weaponsnspistol.meta'

dependencies {
    'vanta-core',
    'vanta-inventory',
}
