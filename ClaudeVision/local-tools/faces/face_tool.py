"""Local face memory for VisionClaude. Only people the user enrolled by name; nothing leaves this Mac.

  faces.sh enroll <photo> <name>   add the largest face in the photo under <name>
  faces.sh identify <photo>        name any enrolled people in the photo
  faces.sh forget <name>           delete everything stored for <name>
  faces.sh list                    list enrolled names
"""
import json
import os
import sys
import warnings

warnings.filterwarnings("ignore")
import face_recognition  # noqa: E402
import numpy as np  # noqa: E402
from PIL import Image, ImageOps  # noqa: E402

HOME = os.path.expanduser("~")
INBOX = os.path.join(HOME, ".claude/channels/visionclaude/inbox")
DB = os.path.join(HOME, ".claude/channels/visionclaude/faces/faces.json")
MATCH = 0.50          # lower = stricter (library default is 0.6)
MAX_PER_PERSON = 12   # more samples = better recognition across angles/light


def out(**kw):
    print(json.dumps(kw))
    sys.exit(0 if kw.get("ok") else 1)


def load_db():
    if os.path.exists(DB):
        with open(DB) as f:
            return json.load(f)
    return {}


def save_db(db):
    tmp = DB + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(db, f)
    os.replace(tmp, DB)


def inbox_photo(path):
    real = os.path.realpath(path)
    if not real.startswith(INBOX + os.sep) or not os.path.isfile(real):
        out(ok=False, error="Only photos from the VisionClaude inbox can be used.")
    return real


def faces_in(path):
    img = np.array(ImageOps.exif_transpose(Image.open(path)).convert("RGB"))
    boxes = face_recognition.face_locations(img, number_of_times_to_upsample=1, model="hog")
    if not boxes:  # small/distant faces: try harder once
        boxes = face_recognition.face_locations(img, number_of_times_to_upsample=2, model="hog")
    if not boxes:  # tilted, looking down, dim light: the CNN detector (~1 s) finds these
        boxes = face_recognition.face_locations(img, number_of_times_to_upsample=0, model="cnn")
    encs = face_recognition.face_encodings(img, boxes, num_jitters=1)
    return list(zip(boxes, encs)), img.shape[1]


def position(box, width):
    top, right, bottom, left = box
    cx = (left + right) / 2 / width
    return "left" if cx < 0.38 else "right" if cx > 0.62 else "center"


def key(name):
    return " ".join(name.split()).title()


def main():
    if len(sys.argv) < 2:
        out(ok=False, error=__doc__)
    cmd, args = sys.argv[1], sys.argv[2:]
    db = load_db()

    if cmd == "list":
        out(ok=True, people={n: len(v["encodings"]) for n, v in sorted(db.items())})

    if cmd == "forget" and args:
        name = key(" ".join(args))
        if name not in db:
            out(ok=False, error=f"No one named {name} is saved.", saved=sorted(db))
        del db[name]
        save_db(db)
        out(ok=True, forgot=name)

    if cmd == "enroll" and len(args) >= 2:
        photo, name = inbox_photo(args[0]), key(" ".join(args[1:]))
        found, width = faces_in(photo)
        if not found:
            out(ok=False, error="No face found. Ask the user to look at the person, closer and in good light, and try again.")
        # the largest face is the person being introduced
        box, enc = max(found, key=lambda f: (f[0][2] - f[0][0]) * (f[0][1] - f[0][3]))
        person = db.setdefault(name, {"encodings": []})
        person["encodings"] = (person["encodings"] + [enc.tolist()])[-MAX_PER_PERSON:]
        save_db(db)
        out(ok=True, enrolled=name, samples=len(person["encodings"]),
            faces_in_photo=len(found), used=position(box, width))

    if cmd == "identify" and args:
        photo = inbox_photo(args[0])
        found, width = faces_in(photo)
        if not db:
            out(ok=True, faces=len(found), matches=[], note="No one is saved yet.")
        names = list(db)
        matches, unknown = [], 0
        for box, enc in found:
            best_name, best = None, 1.0
            for n in names:
                d = float(np.min(face_recognition.face_distance(np.array(db[n]["encodings"]), enc)))
                if d < best:
                    best_name, best = n, d
            if best <= MATCH:
                conf = "high" if best <= 0.42 else "medium"
                matches.append({"name": best_name, "confidence": conf, "position": position(box, width)})
            else:
                unknown += 1
        out(ok=True, faces=len(found), matches=matches, unknown_faces=unknown)

    out(ok=False, error=__doc__)


if __name__ == "__main__":
    main()
