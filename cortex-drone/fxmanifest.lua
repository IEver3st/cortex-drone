fx_version 'cerulean'
game 'gta5'
lua54 'yes'
use_experimental_fxv2_oal 'yes'

name 'cortex-drone'
author 'GSDMODS/CORTEX'
description 'Deployable camera, police and FPV drones with a gimbal camera, signal, battery and return-to-home'
version '1.3.0'

dependencies { 'cortex-lib', 'cortex-drone-assets', '/onesync' }

shared_scripts { '@cortex-lib/init.lua', 'config.lua', 'shared/locale.lua', 'shared/domain.lua', 'shared/validate.lua' }
client_scripts {
    '@cortex-lib/presentation-client.lua',
    '@cortex-lib/imports/volumetric/client.lua',
    'client/profile.lua',
    'client/util.lua',
    'client/volume.lua',
    'client/hud.lua',
    'client/cinematic.lua',
    'client/pilot.lua',
    'client/autopilot.lua',
    'client/rig.lua',
    'client/swap.lua',
    'client/dock_rig.lua',
    'client/dock_rig_perch.lua',
    'client/dock.lua',
    'client/carrier.lua',
    'client/main.lua',
    'client/remote.lua',
}
server_scripts {
    'server/bridge.lua',
    'server/audit.lua',
    'server/battery.lua',
    'server/carrier.lua',
    'server/main.lua',
    'server/lookup.lua',
    'server/admin.lua',
}

ui_page 'web/dist/index.html'
files { 'web/dist/index.html', 'web/dist/monitor.html', 'web/dist/assets/*', 'web/dist/barlow-condensed-OFL.txt', 'locales/*.json', 'assets/cue/*.png' }

escrow_ignore { 'config.lua', 'locales/*.json', 'shared/locale.lua', 'server/bridge.lua', 'install/*.lua' }
