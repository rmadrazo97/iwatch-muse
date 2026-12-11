# Cuts the Gemini concept turnarounds (docs/concepts/turnaround-NN-<colour>.jpg:
# front, three-quarter, side and back on black) into the watch's pet art:
#   front.jpg        256 px still, used for every state (the watch adds a light bob)
#   turn-1..5.jpg    the turntable after the front, turning right; the far side
#                    is the near side mirrored
#   thumb.jpg        160 px still for the picker
# Near-black is crushed to pure black so the art sits on the watch's background.
#
#   python3 -m venv .venv-art && .venv-art/bin/pip install numpy pillow
#   .venv-art/bin/python scripts/make_pet_art.py docs/concepts relay/pets
#
# Then bump each pet's packVersion in relay/pets/pets.json so watches re-download.
#
# Now that every pet is rendered from its 3D model by render_pet_frames.py, this
# is only the fallback for a new pet without a model: pass its id(s) after the
# folders so the 3D pets' art isn't overwritten, e.g. ... docs/concepts relay/pets mochi
import sys, os, glob
from PIL import Image, ImageOps
import numpy as np
SRC, OUT = sys.argv[1], sys.argv[2]
ONLY = set(sys.argv[3:])  # pet ids to cut; none = all
IDS = {"01":"pip","02":"mochi","03":"luna","04":"skye","05":"sunny","06":"coco","07":"tide","08":"biscuit"}
# Pets whose three-quarter and side views turn to the viewer's left (checked by
# eye); they are mirrored so every turntable turns the same way.
TURNS_LEFT = {"luna"}
SIZE, THUMB, Q = 256, 160, 82
def segments(mask):
    cols = mask.sum(0) > 3
    segs, start = [], None
    for x, c in enumerate(list(cols) + [False]):
        if c and start is None: start = x
        if not c and start is not None:
            if x - start > 40: segs.append((start, x))
            start = None
    return segs
def crush(img):
    a = np.asarray(img).astype(np.float32)
    m = a.max(2, keepdims=True)
    k = np.clip((m - 10) / 14, 0, 1)   # under ~10 -> pure black, ramp to ~24
    return Image.fromarray((a * k).astype(np.uint8))
for f in sorted(glob.glob(os.path.join(SRC, "turnaround-*.jpg"))):
    pid = IDS[os.path.basename(f).split("-")[1]]
    if ONLY and pid not in ONLY: continue
    img = Image.open(f).convert("RGB")
    L = np.asarray(img.convert("L"))
    mask = L > 40
    segs = segments(mask)
    assert len(segs) == 4, (f, segs)
    boxes = []
    for s, e in segs:
        rows = np.where(mask[:, s:e].sum(1) > 3)[0]
        boxes.append((s, rows[0], e, rows[-1] + 1))
    top = min(b[1] for b in boxes); bottom = max(b[3] for b in boxes)
    side = int(max(max(b[2]-b[0] for b in boxes), bottom - top) * 1.10)
    cy = (top + bottom) / 2
    views = []
    for (x0, y0, x1, y1) in boxes:
        cx = (x0 + x1) / 2
        box = (int(cx - side/2), int(cy - side/2), int(cx + side/2), int(cy + side/2))
        crop = img.crop(box)  # out-of-bounds fills black
        # black out anything outside this view's own columns (neighbour views)
        ca = np.asarray(crop).copy()
        lo, hi = max(0, x0 - 12 - box[0]), min(side, x1 + 12 - box[0])
        ca[:, :lo] = 0; ca[:, hi:] = 0
        crop = Image.fromarray(ca)
        views.append(crush(crop.resize((SIZE, SIZE), Image.LANCZOS)))
    front, three, side_v, back = views
    if pid in TURNS_LEFT:
        three, side_v = ImageOps.mirror(three), ImageOps.mirror(side_v)
    d = os.path.join(OUT, pid); os.makedirs(d, exist_ok=True)
    frames = {
        "front.jpg": front,
        "turn-1.jpg": three,                       # three-quarter, turned to the viewer's right
        "turn-2.jpg": side_v,                      # side, facing right
        "turn-3.jpg": back,
        "turn-4.jpg": ImageOps.mirror(side_v),     # side, facing left (mirrored)
        "turn-5.jpg": ImageOps.mirror(three),      # three-quarter, turned left (mirrored)
    }
    for name, im in frames.items():
        im.save(os.path.join(d, name), "JPEG", quality=Q, optimize=True, progressive=False)
    front.resize((THUMB, THUMB), Image.LANCZOS).save(os.path.join(d, "thumb.jpg"), "JPEG", quality=80, optimize=True)
    print(pid, side, sum(os.path.getsize(os.path.join(d, n)) for n in os.listdir(d)))
