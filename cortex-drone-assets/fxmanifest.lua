fx_version 'cerulean'
game 'gta5'

name 'cortex-drone-assets'
description 'Cortex Drone - the drone, its backpack and battery models, its vehicle metadata and handling, and the PolaWing Nest and Perch docks, kept apart so restarting cortex-drone never unloads a model in use'
author 'GSDMODS/CORTEX'
version '1.0.0'

files { 'data/*.meta' }

data_file 'HANDLING_FILE' 'data/handling.meta'
data_file 'VEHICLE_METADATA_FILE' 'data/vehicles.meta'
data_file 'VEHICLE_VARIATION_FILE' 'data/carvariations.meta'
data_file 'DLC_ITYP_REQUEST' 'stream/drone/cxdrone_battery.ytyp'
data_file 'DLC_ITYP_REQUEST' 'stream/dock/cxdrone_dock.ytyp'
data_file 'DLC_ITYP_REQUEST' 'stream/perch/cxdrone_perch.ytyp'
