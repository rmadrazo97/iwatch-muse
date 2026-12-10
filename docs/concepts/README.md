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

[`scripts/make_pet_art.py`](../../scripts/make_pet_art.py) cuts them into the watch's pet art in `relay/pets/<id>/` (front still, turntable views and picker thumbnail). Smooth animation frames (breathing, blinking, talking) will come later from AI video or 3D.
