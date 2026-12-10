# Renders a pet's watch art from its 3D model (a Tripo AI GLB export) with
# Blender, and rewrites that pet's entry in relay/pets/pets.json.
#
#   blender -b -P scripts/render_pet_frames.py -- sunny
#   blender -b -P scripts/render_pet_frames.py -- sunny --glb ~/models/sunny-tripo.glb --samples 32
#   blender -b -P scripts/render_pet_frames.py -- mochi --preview    # check a new model's pose first
#
# Install Blender with `brew install --cask blender` (made with Blender 5.3).
# The GLB is too big for the repo: by default it's read from
# ~/Desktop/dev/iwatch-muse-concepts/<pet>-tripo.glb (or $PET_GLB_DIR/<pet>-tripo.glb).
# The model must stand on the ground at z = 0 facing the viewer (-Y in Blender),
# which is how Tripo exports it.
#
# Output in relay/pets/<pet>/ (the pet's old art is removed first):
#   front.jpg          256 px front still: every loop's rest pose and turntable view 0
#   thumb.jpg          160 px still for the picker
#   turn/01..35.jpg    the other 35 turntable views, 10 degrees apart, turning right
#   <state>/NN.jpg     short loops at 256 px for idle, listening, thinking,
#                      speaking and error, made by moving the model (no rig)
#
# Everything is rendered with one camera on pure black (OLED) under soft studio
# light, so the loops, the stills and the turntable line up. The speaking loop
# is one squash per spoken word: the watch plays it once on each word event.
# Then the pet's packVersion is bumped so watches re-download the pack.
import argparse
import json
import math
import os
import shutil
import sys
import time

import addon_utils
import bpy
import numpy as np
from mathutils import Euler, Vector

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIZE, THUMB, QUALITY = 256, 160, 80
TURN_VIEWS = 36
# Each state's loop: frame count, playback fps, and the pose at phase p in
# [0, 1). A pose is (scale_xy, scale_z, lift, pitch, roll, yaw) with angles in
# degrees; pitch > 0 nods forward, roll > 0 tilts to the viewer's right, yaw > 0
# turns the face to the viewer's right. Phase 0 of idle, thinking and speaking
# is the rest pose, so those frames are front.jpg itself.
TAU = 2 * math.pi


def idle(p):  # one slow breath
    s = math.sin(TAU * p)
    return (1 - 0.012 * s, 1 + 0.03 * s, 0.006 * max(0.0, s), 0, 0, 0)


def listening(p):  # perked up and leaning back a little, with a quick pulse
    s = math.sin(TAU * p)
    return (1.0, 1.045 + 0.012 * s, 0.012, -5, 0, 0)


def thinking(p):  # sways side to side, looking a little up and around
    s, c = math.sin(TAU * p), math.cos(TAU * p)
    return (1.0, 1 + 0.008 * (1 - c), 0, -3 * (1 - c) / 2, 5 * s, 9 * s)


def speaking(p):  # rest, squash, stretch, settle: one syllable
    keys = [(1, 1, 0), (1.045, 0.93, 0), (0.985, 1.045, 0.01), (1.005, 0.99, 0)]
    xy, z, lift = keys[int(p * len(keys))]
    return (xy, z, lift, 0, 0, 0)


def error(p):  # slumped and looking down, with a small sigh
    s = math.sin(TAU * p)
    return (1.03, 0.93 + 0.01 * s, 0, 7, -4, 0)


STATES = {
    "idle": (12, 6, idle),
    "listening": (8, 8, listening),
    "thinking": (12, 6, thinking),
    "speaking": (4, 12, speaking),
    "error": (8, 6, error),
}
REST = (1, 1, 0, 0, 0, 0)


def parse_args():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    ap = argparse.ArgumentParser(prog="render_pet_frames.py")
    ap.add_argument("pet", help="pet id in relay/pets/pets.json, e.g. sunny")
    ap.add_argument("--glb", help="model to render (default: <glb dir>/<pet>-tripo.glb)")
    ap.add_argument("--out", default=os.path.join(REPO, "relay", "pets"), help="folder holding pets.json")
    ap.add_argument("--samples", type=int, default=64, help="Cycles samples per pixel (denoised)")
    ap.add_argument("--dry-run", action="store_true",
                    help="render into relay/pets/<pet>.rendering/ only; leave the pet's art and pets.json alone")
    ap.add_argument("--preview", action="store_true",
                    help="dry run of the front still and thumb only, to check a new model's pose and framing")
    args = ap.parse_args(argv)
    args.dry_run = args.dry_run or args.preview
    if not args.glb:
        glb_dir = os.environ.get("PET_GLB_DIR", os.path.expanduser("~/Desktop/dev/iwatch-muse-concepts"))
        args.glb = os.path.join(glb_dir, f"{args.pet}-tripo.glb")
    return args


def setup_scene(glb, samples):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    addon_utils.enable("cycles", default_set=True)
    bpy.ops.import_scene.gltf(filepath=glb)
    meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    if not meshes:
        sys.exit(f"{glb}: no mesh")
    # One pivot at the middle of the model's base: every pose scales and tilts
    # around it, so the pet stays on the ground.
    lo = Vector((min(v[i] for o in meshes for v in (o.matrix_world @ Vector(c) for c in o.bound_box)) for i in range(3)))
    hi = Vector((max(v[i] for o in meshes for v in (o.matrix_world @ Vector(c) for c in o.bound_box)) for i in range(3)))
    pivot = bpy.data.objects.new("pivot", None)
    bpy.context.scene.collection.objects.link(pivot)
    pivot.location = ((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z)
    for o in meshes:
        world = o.matrix_world.copy()
        o.parent = pivot
        o.matrix_world = world
    height = hi.z - lo.z
    # The camera and lights scale with the pet's largest side, so a wide pet
    # (a tail, big ears) is framed as snugly as a round one.
    span = max(height, hi.x - lo.x, hi.y - lo.y)
    target = Vector((pivot.location.x, pivot.location.y, lo.z + 0.5 * height))

    sc = bpy.context.scene
    world = bpy.data.worlds.new("black")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0
    sc.world = world
    sc.view_settings.view_transform = "Standard"
    sc.view_settings.look = "None"

    cam = bpy.data.cameras.new("cam")
    cam.lens = 85
    cam_ob = bpy.data.objects.new("cam", cam)
    sc.collection.objects.link(cam_ob)
    sc.camera = cam_ob
    # Framed like the concept stills: the pet fills about 80% of the frame,
    # leaving room for the stretch and tilt of the loops.
    cam_ob.location = target + Vector((0, -2.9, 0.14)) * span
    cam_ob.rotation_euler = (target - cam_ob.location).to_track_quat("-Z", "Y").to_euler()

    # Soft studio light: a big warm key from the upper left, a broad fill, a
    # light from above and a rim behind that picks out the fur edges.
    def area(name, offset, energy, size, color):
        light = bpy.data.lights.new(name, "AREA")
        light.energy = energy * span * span
        light.size = size * span
        light.color = color
        ob = bpy.data.objects.new(name, light)
        sc.collection.objects.link(ob)
        ob.location = target + Vector(offset) * span
        ob.rotation_euler = (target - ob.location).to_track_quat("-Z", "Y").to_euler()

    area("key", (-2.2, -2.6, 2.1), 250, 4, (1.0, 0.93, 0.84))
    area("fill", (2.6, -2.4, 0.3), 140, 4, (0.95, 0.97, 1.0))
    area("top", (0, 0, 3.0), 80, 3, (1, 1, 1))
    area("rim", (1.2, 2.8, 1.9), 250, 3, (1, 1, 1))

    sc.render.engine = "CYCLES"
    prefs = bpy.context.preferences.addons["cycles"].preferences
    for backend in ("METAL", "CUDA", "OPTIX", "HIP"):
        try:
            prefs.compute_device_type = backend
        except TypeError:
            continue
        prefs.get_devices()
        if any(d.type != "CPU" for d in prefs.devices):
            break
    for d in prefs.devices:
        d.use = True
    sc.cycles.device = "GPU" if any(d.use and d.type != "CPU" for d in prefs.devices) else "CPU"
    sc.cycles.samples = samples
    sc.cycles.use_denoising = True
    sc.render.film_transparent = False
    sc.render.use_persistent_data = True
    sc.render.resolution_percentage = 100
    sc.render.dither_intensity = 0  # dither noise would lift the black background
    sc.render.image_settings.file_format = "PNG"
    sc.render.image_settings.color_mode = "RGB"
    sc.render.image_settings.color_depth = "8"
    print(f"render: {glb}, {sum(len(o.data.polygons) for o in meshes)} faces, "
          f"{hi.x - lo.x:.2f} x {hi.y - lo.y:.2f} x {height:.2f}, device {sc.cycles.device}")
    return pivot, height


def pose(pivot, height, p, yaw_extra=0.0):
    xy, z, lift, pitch, roll, yaw = p
    pivot.scale = (xy, xy, z)
    base = pivot.get("base")
    pivot.location.z = base + lift * height
    # The camera looks along +Y: pitch turns about X, roll about Y, yaw about Z.
    pivot.rotation_euler = Euler((math.radians(-pitch), math.radians(roll), math.radians(yaw + yaw_extra)), "XYZ")


def render(path, size):
    """Renders one frame to `path` as a JPEG with a pure black background."""
    sc = bpy.context.scene
    sc.render.resolution_x = sc.render.resolution_y = size
    png = path[:-4] + ".png"
    sc.render.filepath = png
    bpy.ops.render.render(write_still=True)
    # Crush near-black to pure black (as make_pet_art.py does), so the denoiser's
    # faint noise never lights OLED pixels around the pet, then encode the JPEG.
    img = bpy.data.images.load(png)
    img.colorspace_settings.name = "Non-Color"  # raw bytes in and out, no colour conversion
    px = np.empty(len(img.pixels), np.float32)
    img.pixels.foreach_get(px)
    px = px.reshape(-1, 4)
    level = px[:, :3].max(1, keepdims=True) * 255
    px[:, :3] *= np.clip((level - 10) / 14, 0, 1)  # under ~10 -> 0, ramp to ~24
    img.pixels.foreach_set(px.ravel())
    img.file_format = "JPEG"
    img.save(filepath=path, quality=QUALITY)
    bpy.data.images.remove(img)
    os.remove(png)


def main():
    args = parse_args()
    if not os.path.exists(args.glb):
        sys.exit(f"no model at {args.glb}")
    manifest_path = os.path.join(args.out, "pets.json")
    with open(manifest_path, encoding="utf8") as f:
        catalog = json.load(f)
    entry = next((p for p in catalog["pets"] if p["id"] == args.pet), None)
    if entry is None:
        sys.exit(f"{args.pet} isn't in {manifest_path}")

    started = time.time()
    pivot, height = setup_scene(args.glb, args.samples)
    pivot["base"] = pivot.location.z
    pet_dir = os.path.join(args.out, args.pet)
    # Render into a staging folder, then swap it in, so a failed run keeps the old art.
    stage = pet_dir + ".rendering"
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    timings = {}

    def timed(label, fn):
        t = time.time()
        fn()
        timings[label] = time.time() - t

    def stills():
        pose(pivot, height, REST)
        render(os.path.join(stage, "front.jpg"), SIZE)
        render(os.path.join(stage, "thumb.jpg"), THUMB)

    def turntable():
        for i in range(1, TURN_VIEWS):
            pose(pivot, height, REST, yaw_extra=360 * i / TURN_VIEWS)
            render(os.path.join(stage, "turn", f"{i:02d}.jpg"), SIZE)

    states = {}

    def loops():
        for name, (count, fps, fn) in STATES.items():
            frames = []
            for i in range(count):
                p = fn(i / count)  # i/count, not i/(count-1): the loop closes without a repeated frame
                if all(abs(a - b) < 1e-6 for a, b in zip(p, REST)):
                    frames.append("front.jpg")
                    continue
                pose(pivot, height, p)
                rel = f"{name}/{i:02d}.jpg"
                render(os.path.join(stage, rel), SIZE)
                frames.append(rel)
            states[name] = {"frameCount": count, "fps": fps, "frames": frames}

    timed("stills", stills)
    if not args.preview:
        timed("turntable", turntable)
        timed("loops", loops)

    if not args.dry_run:
        shutil.rmtree(pet_dir, ignore_errors=True)
        os.rename(stage, pet_dir)
    out_dir = stage if args.dry_run else pet_dir
    files = [os.path.join(dp, f) for dp, _, fs in os.walk(out_dir) for f in fs]
    total = sum(os.path.getsize(f) for f in files)
    if not args.dry_run:
        entry["states"] = states
        entry["thumb"] = "thumb.jpg"
        entry["turntable"] = {
            "frameCount": TURN_VIEWS,
            "frames": ["front.jpg"] + [f"turn/{i:02d}.jpg" for i in range(1, TURN_VIEWS)],
        }
        entry["packVersion"] = entry.get("packVersion", 0) + 1
        with open(manifest_path, "w", encoding="utf8") as f:
            f.write(json.dumps(catalog, indent=2, ensure_ascii=False) + "\n")
    decoded = max(c for c, _, _ in STATES.values()) * SIZE * SIZE * 4
    print(f"render: {args.pet}: {len(files)} files, {total / 1024:.0f} KB on disk; "
          f"largest loop {decoded / 1024 / 1024:.1f} MB decoded")
    print("render: times " + ", ".join(f"{k} {v:.0f} s" for k, v in timings.items())
          + f", total {time.time() - started:.0f} s")
    if args.dry_run:
        print(f"render: dry run, frames are in {stage}")
    else:
        print(f"render: {args.pet} packVersion is now {entry['packVersion']}")


main()
