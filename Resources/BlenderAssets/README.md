# Blender's Essentials brushes

`brushes/essentials_brushes-mesh_sculpt.blend`, `essentials_brushes-mesh_vertex.blend`,
`essentials_brushes-mesh_weight.blend`, `essentials_brushes-gp_sculpt.blend` (a Grease Pencil
object's Sculpt Mode), `essentials_brushes-curve_sculpt.blend` (a hair object's Sculpt Mode:
Comb, Add, Density and eight more), `blender_assets.cats.txt` and `LICENSE`
are Blender 5.2.1 LTS's `datafiles/assets` files, unchanged, under Blender's
CC0 licence for its bundled assets (LICENSE).

`brush.asset_activate` and Blender's default brushes load from these files:
without them Sculpt Mode, Vertex Paint and Weight Paint have no brush at all.
A `bpy` may come without a `datafiles/assets` of its own, so
`scripts/stage-blender.sh` copies them into
`bpy/<version>/datafiles/assets` on every device build, where
`bpy.utils.system_resource('DATAFILES', path='assets/brushes')` finds them.
Texture Paint here is the app's own, and the other Essentials files are not
used.

## app_templates/

`2D_Animation/startup.blend` and `Storyboarding/startup.blend` are Blender's own
application-template startup files, copied from Blender 5.2.1
(`scripts/startup/bl_app_templates_system`). Blender is GPL-2.0-or-later. The
iOS `bpy` ships these templates without their startup files;
`scripts/stage-blender.sh` copies them in, so File ▸ New ▸ 2D Animation and
Storyboarding open Blender's own scenes.

## ../BrushPreviews/

Each Essentials sculpt brush's own preview picture, saved at 128 pixels from
`essentials_brushes-mesh_sculpt.blend` (Blender 5.2.1, CC0), and `brushes.json`:
the catalog Blender's asset shelf files each brush under. The brush shelf in
Sculpt Mode shows them. `curves/` holds the same for the brushes of a hair
object's Sculpt Mode, from `essentials_brushes-curve_sculpt.blend`, with its
own `brushes.json` (Deform, Density and General).

## ../ToolIcons/

Blender's toolbar pictures, one PNG a tool, drawn by `scripts/tool-icons.py`
from Blender 5.2.1's own icon files (`datafiles/icons/*.dat`). They are part
of Blender, GPL-2.0-or-later, as the `bpy` the app runs is.
