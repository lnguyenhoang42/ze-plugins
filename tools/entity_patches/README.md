# Entity patches

Small, reviewed fixes to a map's entity lump, applied with `rlze patch-entities`.
Only the entity lump changes, so players who already have the map don't have to re-download it (the
engine's map check skips that lump). The FastDL `.bz2` must still be rebuilt: new players download it, and
it has to unpack to the exact BSP the server runs (`tools/fastdl_sync.sh`, last step below).

| Map | Fix |
| --- | --- |
| `ze_infected_tramway_v3_3_tf2` | Stops the "Reseting game" nuke that looped every round. Every round plays Easy. |
| `ze_ffvii_mako_reactor_v5_3_tf2` | Beating Normal no longer moves the map to Hard; the win message no longer says so. |
| `ze_mirrors_edge_reborn_v4_3_tf2` | Players can no longer stand on top of the zipline rope: a copy of the zipline's push trigger placed on the rope pushes them off it. |
| `ze_minecraft_adventure_v1_2c_tf2` | Removes the map's `exec minecraftconfig` / `exec MinecraftDisableSkins` at map spawn: with point_servercommand allowed they ran a map-packed cfg with server rights (CS:S/ZR settings only, no effect in TF2). |

Why these maps broke: CS:S keeps `func_brush` entities (and their on/off state) across rounds,
TF2 does not. Maps that store "which difficulty is next" in `func_brush` state therefore start
from their first-round defaults every round in TF2.

## Applying on the server (map not running)

```
cd ~/redline-ze            # a checkout of this repo
M=ze_infected_tramway_v3_3_tf2
( cd tools/rlze-go && go build -o rlze . )
./tools/rlze-go/rlze patch-entities ~/tf2server/tf/maps/$M.bsp tools/entity_patches/$M.json --check
./tools/rlze-go/rlze patch-entities ~/tf2server/tf/maps/$M.bsp tools/entity_patches/$M.json -o /tmp/$M.bsp
cp ~/tf2server/tf/maps/$M.bsp ~/rlze_map_backups/$M.bsp.orig   # keep the original
mv /tmp/$M.bsp ~/tf2server/tf/maps/$M.bsp
bash tools/fastdl_sync.sh $M                                    # rebuild the FastDL .bz2
```

The tool refuses to run twice on the same map (the outputs it removes are gone), so a re-run
after the swap fails safely.
