# Pet concepts

AI-generated original concept art for the eight iwatch-muse pets, made with Google Gemini and approved by the project owner. They are original characters, not based on any existing game, brand or product.

| File | What it is |
|---|---|
| `concepts-set1.png`, `concepts-set2.jpg` | 2048×2048 concept sheets |
| `turnaround-01-mint.jpg` | Pip |
| `turnaround-02-peach.jpg` | Mochi |
| `turnaround-03-lilac.jpg` | Luna |
| `turnaround-04-skyblue.jpg` | Skye |
| `turnaround-05-yellow.jpg` | Sunny |
| `turnaround-06-coral.jpg` | Coco |
| `turnaround-07-teal.jpg` | Tide |
| `turnaround-08-cream.jpg` | Biscuit |

Each turnaround is 3061×1312 with four views on black, left to right: front, three-quarter, side and back.

[`scripts/make_pet_art.py`](../../scripts/make_pet_art.py) cuts them into the watch's pet art in `relay/pets/<id>/` (front still, turntable views and picker thumbnail). Pets with a 3D model get rendered frames instead (below).

## 3D pets

The pets' 3D models were generated with **[Tripo AI](https://www.tripo3d.ai/)** (model H3.5) from their concept art: one GLB export per pet, about 150 MB each, around 4.8 million triangles with real geometric fur and a 4K PBR texture. They are too big for git, so they are **not in this repo**: they live outside it, as `~/Desktop/dev/iwatch-muse-concepts/<pet>-tripo.glb` on the owner's Mac. All eight pets have models. Mochi's was regenerated from clean concept crops after a first attempt came out broken.

[`scripts/render_pet_frames.py`](../../scripts/render_pet_frames.py) renders a model with Blender (Cycles on the GPU, full mesh, no decimation needed) into `relay/pets/<pet>/` and updates that pet's entry in `relay/pets/pets.json`, bumping its `packVersion`:

```sh
brew install --cask blender
blender -b -P scripts/render_pet_frames.py -- sunny          # reads ~/Desktop/dev/iwatch-muse-concepts/sunny-tripo.glb
blender -b -P scripts/render_pet_frames.py -- coco --glb /path/to/coco-tripo.glb
blender -b -P scripts/render_pet_frames.py -- mochi --preview   # front still only, into relay/pets/mochi.rendering/, to check a new model
```

Every frame uses one camera on pure black under soft studio light. The model isn't rigged, so the state loops move the whole model: breathing (idle), perking up (listening), a sway and look-around (thinking), a squash and stretch per syllable (speaking) and a droop (error). On an M2 Max a full run takes about 3½–5½ minutes per pet (77 frames at 64 samples, about 3–4 s each once the scene is loaded); the very first run on a machine adds a couple of minutes to compile the GPU kernels.
