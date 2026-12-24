<p align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="160" alt="Blender Local app icon">
</p>

<h1 align="center">Blender Local</h1>

<p align="center">
  A Blender-style 3D app for iPad (and iPhone), built on the real Blender: the <code>bpy</code> module, bundled inside the app.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/blender-local/id6806630544">Blender Local on the App Store</a>
</p>

---

Blender Local bundles Blender's own `bpy`, cross-compiled for iOS arm64 in
[python-ios-lib](https://github.com/yu314-coder/python-ios-lib), and draws a
touch-native interface over it with SwiftUI and Metal. Blender holds the scene.
Every button, menu and field runs Blender's own operators and properties, and
the viewport draws what Blender evaluated after each change. Modifiers,
sculpting, rendering and file formats are Blender's, not copies of them.
Everything runs on the device, offline.

Questions, bugs and things you made: join the
[Blender Local Discord server](https://discord.gg/cmy5RF3q5U), or open an
[issue](https://github.com/yu314-coder/blender-local/issues) here.

## How it works

- **Blender owns the scene.** CPython 3.14 is embedded in the app, and Blender's
  `bpy` is imported into it. The interface changes the scene only through the
  bridge (`BpyBridge`), which runs Blender's operators on the main thread, one
  undo step per action.
- **The viewport mirrors Blender.** After every change,
  `Resources/python/site/_blenderkit_sync.py` reads Blender's evaluated
  depsgraph (meshes after their modifiers, curves, lights, cameras, the edit
  mesh's selection) and hands it to the Metal viewport.
- **Undo is Blender's undo.** Edit ▸ Undo and Redo step Blender's own undo
  stack, with `.blend` checkpoints as the fallback. The scene autosaves, as a
  `.blend`, and comes back on launch.
- **Scripts drive the same Blender.** The Scripting tab runs Python against the
  scene the Layout tab shows. A script has a thread of its own, so the window
  keeps working while it runs; what Blender allows only on the main thread is
  run there for it, one call at a time.
- **Blender's names.** Tools, menus, panels and commands Blender has are
  called what Blender 5.2 calls them, checked against Blender's own menus,
  toolbar and RNA; what Blender has no equivalent for keeps a name of the
  app's own. An operator's undo step is the one Blender's own history
  records for the same call — measured in desktop 5.2.1 and in the app's own
  bpy. A field edit's step is named by the field's text, the way Blender's
  source names one, which no headless Blender can measure; a modifier
  setting's is "Edit Modifier", and the 3D cursor's snaps keep a step
  Blender does not record.

The iOS Simulator has no arm64-iphoneos slice of `bpy`, so there a small Python
stand-in plays Blender's part for UI testing. Device and Mac
(Designed for iPad) builds run the real module.

## What it does

**Help**: the ? in the top bar opens a menu: How Do I… (short steps for
common tasks, with a search), Tour of the Screen (a tour that
lights each part of the screen and says how to use it; it opens by itself the
first time), What's New (a card for each feature of the last update), Send
Feedback (an email with the app's version and the device below the message),
Report a Bug (this repository's issues) and Join the Discord Server.
Preferences has the last three under Feedback.

**Tabs**: Layout has the 3D Viewport with the Outliner and Properties. UV
Editing puts the UV Editor beside the view; Shading puts the Shader Editor
under it, Animation the Dope Sheet or the Graph Editor, and Geometry Nodes the
Geometry Node Editor. It is the same view in each, so your place in the scene
stays. Scripting is for Python.

**New files**: File ▸ New has Blender's General, 2D Animation and
Storyboarding (Blender's own application templates and their startup files),
and starter Templates built on the device by a bpy script: Classroom, Studio
Showcase, Bouncing Ball, Low-Poly Landscape and Product Turntable. A template
opens looking through its camera, and the 3D View's text says Camera
Perspective, as Blender's does.

**iPhone**: in a compact width (an iPhone, or a narrow window) the Outliner and
Properties open as a drawer over the 3D View instead of taking a column of it,
and the top bar is tightened to fit.

**Layout** (the 3D Viewport)
- Add meshes, curves, hair, lattices, armatures, Grease Pencil, empties, cameras,
  lights and text.
- Zoom in as close as Blender does, to 1 mm, to see and select very small parts.
- Blender's grid: in Front, Top and the other straight views it gets finer as you
  zoom in, with its unit under the view's name. Viewport Overlays ▸ Scale sets it.
- Viewport Shading as in Blender: Wireframe with each mesh's own edges, Solid,
  Material Preview and Rendered (EEVEE or Cycles), and X-Ray.
- Split the view in two, or Toggle Quad View.
- Select by tap, Box, Circle or Lasso, or from the Select menu and the Outliner.
- Drag in the Outliner: onto a collection to move there, onto an object to
  parent.
- The Edit menu's Undo History, Repeat Last and Batch Rename; File ▸ External
  Data finds missing files and packs or unpacks them, Clean Up purges unused
  data, and Save Startup File keeps your own starting scene.
- Motion Paths, Light Linking and Shadow Linking, in Object Properties.
- The Measure and Annotate tools, and lengths shown and typed in the scene's
  Units.
- Move, Rotate and Scale with a gizmo, with snapping, proportional editing,
  pivots and the 3D cursor.
- Blender's G, R and S: the selection follows the pointer (or a finger's drag)
  until a click confirms it. X, Y and Z lock an axis, Shift with one locks the
  plane across it, and pressing the letter again switches to the other
  orientation. Typed numbers set the exact amount, and Escape or a right-click
  cancels. Holding Ctrl inverts snapping, R pressed again turns the rotation
  into Trackball, and in Edit Mode G pressed again is Edge Slide (Vertex Slide
  for a lone vertex), with E, F and C for Even, Flipped and Clamp. Page Up
  and Page Down (or the wheel) size the proportional editing circle as it
  runs. Ctrl+M is Interactive Mirror: X, Y or Z flips the selection about
  the pivot. Object ▸ Transform starts the same thing from a menu,
  with X, Y, Z, Cancel and Confirm on screen.
- F12 renders an image and Ctrl+F12 an animation, as in Blender.
- Blender's pie menus, drawn round the pointer as Blender draws them: Z
  Shading, ` View, Shift+S Snap, Period Pivot Point, Comma Orientation,
  Shift+O Proportional Editing Falloff. Hold the key, point and let go, or
  press the number key or the underlined letter. Menus have Blender's
  underlined letters too. A keyboard's own numpad works as Blender's does
  (Shift with 4 and 6 rolls the view, Shift with 1, 3 and 7 aligns it to the
  active object), and Blender's other keys are where Blender has them
  (Shift+B Zoom Region, Shift+Space Toolbar, Ctrl+= and Ctrl+- Select More
  and Less, K Insert Keyframe with a keying set, U UV Mapping, and more).
- The Object menu: Duplicate Objects, Duplicate Linked, Join, Parent,
  Convert, Set Origin, Apply, shading, QuadriFlow Remesh, and more.
- Operator Search, which runs any of Blender's mesh, object, UV, sculpt,
  paint, curve, animation and render operators by name.

**Edit Mode**
- Vertex, edge and face selection.
- Blender's Mesh, Vertex, Edge and Face menus: Extrude, Inset Faces, Bevel,
  Loop Cut, Knife Project, Spin, Bisect, Merge, Dissolve, Bridge Edge Loops,
  Fill (Alt+F), Grid Fill, Triangulate Faces (Ctrl+T, Shift+Ctrl+T), Normals,
  Ctrl+G's Vertex Groups, and Adjust Last Operation for the last step.
- X, Y, Z and Topology Mirror editing.
- Curves' and lattices' control points, and armatures' bones.
- What modifiers make, shown as you edit (each modifier's Show in Edit Mode).
- Vertex groups and shape keys.

**Modifiers** show every modifier Blender holds, in Blender's order, with
Apply and reordering. Add Modifier is Blender's menu, with a search. These have
their own rows:
- **Edit:** Data Transfer.
- **Generate:** Subdivision Surface, Multiresolution, Mirror, Array, Bevel,
  Boolean, Solidify, Screw, Skin, Weld, Wireframe, Triangulate, Decimate, Remesh,
  Edge Split, Mask, Build and Geometry Nodes.
- **Deform:** Armature, Hook, Curve, Lattice, Mesh Deform, Surface Deform,
  Shrinkwrap, Smooth, Laplacian Smooth, Corrective Smooth, Cast, Simple Deform,
  Displace and Wave.
- **Normals:** Normal Edit and Weighted Normal.

The settings of the others are in the Data API browser, which their rows open.
A vertex budget keeps a subdivision or remesh from running the device out of
memory.

**Geometry Nodes**: New gives the active object a node group. Add nodes from
Blender's Add menu or its search and drag between sockets to connect them; the
3D Viewport shows the result, and the group's inputs are in Modifier Properties.

**Physics**: Physics Properties has Blender's simulations, with its settings:
Cloth, Soft Body, Fluid, Rigid Body and Rigid Body Constraint, Collision, Force
Field and Dynamic Paint. They run as the animation plays, and the 3D Viewport
draws smoke.

**Armatures**: extrude bones in Edit Mode, parent a mesh to them With Automatic
Weights, and pose them in Pose Mode. Bones have collections and constraints,
Inverse Kinematics and Spline IK among them, and objects have Blender's Object
Constraints.

**Sculpt Mode** uses Blender's Essentials brushes, with Dynamic Topology, Voxel
Remesh, Multiresolution, masks, face sets and symmetry.

**Weight Paint and Vertex Paint** are Blender's own, with its Essentials brushes
(Brush, Blur, Average, Smear), the active vertex group or colour attribute
drawn as Blender holds it, and each stroke one undo step.

**Draw Mode** (Grease Pencil): pick Draw Mode in the mode menu (with no Grease
Pencil active it adds a Blank one), or Add ▸ Grease Pencil (Blank, Stroke,
Monkey); then draw with a finger or Apple Pencil, with pressure, the Essentials draw brushes
and Erase (Dissolve, Point, Stroke), or drag out a Line, Box or Circle. Edit Mode's
Stroke ▸ Set Stroke Type turns a stroke into a fill. Layers, materials, Additive Drawing,
keyframes per layer and Onion Skinning make it a 2D animation tool; the 3D
Viewport draws strokes and fills as Blender does. Edit Mode changes strokes
point by point, and Sculpt Mode has Blender's brushes for them: Smooth,
Thickness, Strength, Randomize, Grab, Pull, Twist, Pinch and Clone.

**Fur and hair**: Object ▸ Quick Effects ▸ Quick Fur covers a mesh in fur, with
Density, Length and Hair Radius; Add ▸ Curve ▸ Empty Hair starts bare. Sculpt
Mode has Blender's hair brushes (Add, Comb, Delete, Density, Grow/Shrink, Pinch,
Puff, Pull Tips, Select, Slide, Smooth), Add Modifier ▸ Hair has Blender's hair
node groups (curls, braids, clumps, frizz, trim), and Cycles and EEVEE render it.

**Materials**: Blender's Material Properties — material slots (Assign, Select
and Deselect in Edit Mode), browsing, New, the shared material's user count,
the Surface shader with every input of its node, Settings and Viewport Display.
The 3D Viewport colours each face by its material slot. The Shader Editor edits
the nodes of a material or of the World, and File ▸ Import ▸ PBR Textures as
Material builds a material from a set of images.

**UV Editing**: Blender's UV Editor. Select, move, rotate, scale, pin, align,
merge and snap UVs; Unwrap (Angle Based, Conformal, Minimum Stretch), Smart UV
Project, Cube, Cylinder and Sphere Projection, Lightmap Pack, Follow Active
Quads, seams, Pack Islands and Minimize Stretch.

**Texture baking**: Render Properties ▸ Bake, with Cycles, bakes light, normals,
ambient occlusion or color into an image saved in the .blend file.

**Animation**: keyframes and the Timeline, as an editor. Select keys by tap or
box, move them (G or a drag), scale, duplicate, copy and paste, delete; set
Interpolation Mode (T), Easing (Ctrl+E), Keyframe Type (R) and Handle Type (V);
markers (M, F2, drag); Use Timecode; zoom and pan. The Dope Sheet lists
F-Curves and the layers of Grease Pencil drawings alike, and the Graph Editor
draws the curves with their handles.

**Video Sequencer**: movies, images and sound as strips on channels, with
Split, trimming, effect strips, transitions and fades, and a preview of the
frame. It opens from the … menu.

**Rendering**: Render Image (F12) and Render Animation (Ctrl+F12) with Cycles on
the Metal GPU, EEVEE or Workbench — the animation as an MP4 (H.264 or HEVC) or
numbered frames, with progress, Cancel and playback in the app. The Render,
Output and World tabs hold Blender's settings: samples, denoising, film, color
management, resolution, frame rate, frame range and file format.
The Image Editor shows Blender's render stats over the image (Frame, Time,
Remaining, Mem and Peak, Sample) and keeps earlier renders in Slots. On
iPadOS 26 a render goes on when you leave the app.

**Memory**: a graph of the app's memory over the last minute sits on the top
bar; tap it for Now, Peak and the iPad's limit. Cycles on the GPU sizes itself
to that limit and takes more only when a scene needs it, and the denoiser works
in tiles, so a render that would not fit says so instead of closing the app.

**Themes**: Blender Dark and Blender Light, in Preferences ▸ Themes.

**Languages**: English, Simplified and Traditional Chinese, Japanese, Korean,
Spanish, French, German, Russian and Brazilian Portuguese, chosen in
Preferences ▸ Translation ▸ Language as in Blender (Automatic follows the iPad,
or the language set for the app in Settings). Every Blender term comes from
Blender's own translation for that language, so menus read as Blender's do; the
app's own text is translated alongside (`l10n/`, see `l10n/TRANSLATING.md`).
Names of objects and other data stay as they are, as Blender keeps them.
Brazilian Portuguese is thanks to [danihmorais](https://github.com/danihmorais).

**More**
- Texture paint.
- Camera and light panels.

**Image to 3D Model** turns a photo into a model, on the device:
- **Relief:** depth from Depth Anything V2.
- **Full 3D:** TripoSG, whose weights are downloaded on request.

**Scripting**
- A Monaco editor with Blender-aware completion.
- A Python console and the app's shell commands.
- Scripts can use the tools of Edit Mode and the other modes, Blender's
  transform operators, and its importers and exporters.

**Files**
- `.blend` save and open, Link and Append, and an Asset Browser.
- Save Image and Save Video put a render in Photos (the app asks first).
- Import and export of glTF, OBJ, USD, STL, PLY, FBX, Alembic and VRM.
- The app's Documents folder appears in the Files app.

## Release checks

Release builds are scanned so that no debug hook ships (`scripts/scan-app.py`),
and `push-appstore.sh` checks that every bundled OpenSSL framework carries a
privacy manifest before it uploads.

## Build

```
./scripts/vendor-python.sh /path/to/python-ios-lib
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig   # set your team
xcodegen generate
open BlenderLocal.xcodeproj
```

- **Requirements:** iOS 17.
- **Not committed:** the Python xcframework is about 124 MB, so it is staged
  into `Vendor/`. The project file is generated from `project.yml`.
- **Bundled `bpy`:** device builds stage Blender's `bpy` from python-ios-lib
  (`scripts/stage-blender.sh`).

Your own account details stay out of the repository. Each lives in a file git
ignores, with a committed `.example` beside it:

- `Config/Signing.local.xcconfig`: your development team.
- `ExportOptions.plist`: the team again, for App Store exports.
- `scripts/local.env`: your App Store Connect key and issuer IDs, for
  `push-appstore.sh`, and a device, signing identity and profile, for
  `deploy-device.sh`.

## Layout

```
Sources/BlenderLocalApp/     app entry, keyboard and menu-bar commands
Sources/BlenderLocalBridge/  the bridge to bpy: scene mirror, operators, undo
Sources/BlenderLocalUI/      Metal viewport, Layout and Scripting, editors
Resources/python/site/       the app's Python side (_blenderkit_*.py) and the simulator's stand-in
scripts/                     build, staging, release
docs/                        how the interpreter is embedded
```

## License

This repository's code is MIT (`LICENSE`); `NOTICE.md` says what that covers.
Blender, whose `bpy` device builds bundle, is GPL-2.0-or-later and is not part
of this repository.
