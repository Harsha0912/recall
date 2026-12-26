import importlib.util
from pathlib import Path
import plistlib
import re
import struct
import unittest


spec = importlib.util.spec_from_file_location("disk_image", Path(__file__).resolve().with_name("disk_image.py"))
disk_image = importlib.util.module_from_spec(spec)
spec.loader.exec_module(disk_image)


def read_settings(data):
    body = data[4:]
    magic, root_at, root_size, again = struct.unpack(">4sIII", body[:16])
    assert data[:4] == b"\0\0\0\1" and magic == b"Bud1" and root_at == again
    root = body[root_at:root_at + root_size]
    count = struct.unpack(">I", root[:4])[0]
    blocks = struct.unpack(f">{count}I", root[8:8 + 4 * count])
    assert root[8 + 1024:8 + 1024 + 9] == struct.pack(">I", 1) + b"\x04DSDB"
    index = struct.unpack(">I", root[8 + 1024 + 9:8 + 1024 + 13])[0]

    def block(number):
        start = blocks[number] & ~31
        return body[start:start + (1 << (blocks[number] & 31))]

    leaf_number, levels, total, _, _ = struct.unpack(">IIIII", block(index)[:20])
    leaf = block(leaf_number)
    link, entries = struct.unpack(">II", leaf[:8])
    assert levels == 0 and link == 0 and entries == total
    at, found = 8, []
    for _ in range(entries):
        length = struct.unpack(">I", leaf[at:at + 4])[0]
        at += 4
        name = leaf[at:at + 2 * length].decode("utf-16-be")
        at += 2 * length
        code, kind = leaf[at:at + 4], leaf[at + 4:at + 8]
        at += 8
        size = 4
        if kind == b"blob":
            size = struct.unpack(">I", leaf[at:at + 4])[0]
            at += 4
        found.append((name, code, leaf[at:at + size]))
        at += size
    return found, blocks


class FinderSettings(unittest.TestCase):
    def setUp(self):
        self.data = disk_image.finder_settings("Recall 1.0.0")
        self.found, self.blocks = read_settings(self.data)
        self.values = {(name, code): value for name, code, value in self.found}

    def test_finder_reads_back_the_window_and_icon_places(self):
        window = plistlib.loads(self.values[(".", b"bwsp")])
        self.assertEqual(window["WindowBounds"], "{{240, 240}, {660, 420}}")
        self.assertFalse(window["ShowToolbar"] or window["ShowSidebar"] or window["ShowStatusBar"])
        icons = plistlib.loads(self.values[(".", b"icvp")])
        self.assertEqual((icons["backgroundType"], icons["iconSize"]), (2, 128.0))
        self.assertEqual(icons["backgroundImageAlias"], disk_image.picture_alias("Recall 1.0.0"))
        for name, place in disk_image.PLACES.items():
            self.assertEqual(struct.unpack(">II", self.values[(name, b"Iloc")][:8]), place)

    def test_records_are_in_the_order_finder_searches(self):
        keys = [(name.lower(), code) for name, code, _ in self.found]
        self.assertEqual(keys, sorted(keys))

    def test_blocks_do_not_overlap(self):
        spans = sorted((b & ~31, (b & ~31) + (1 << (b & 31))) for b in self.blocks)
        self.assertGreaterEqual(spans[0][0], 32)
        for first, second in zip(spans, spans[1:]):
            self.assertLessEqual(first[1], second[0])

    def test_the_icons_and_their_names_fit_in_the_window(self):
        for x, y in disk_image.PLACES.values():
            half = disk_image.ICON_SIZE / 2
            self.assertTrue(half < x < disk_image.WIDTH - half)
            self.assertTrue(half < y < disk_image.HEIGHT - half - 40)


class PictureAlias(unittest.TestCase):
    def test_it_names_only_the_picture_on_the_disk(self):
        link = disk_image.picture_alias("Recall 1.0.0")
        self.assertEqual(struct.unpack(">HH", link[4:8]), (len(link), 2))
        self.assertIn(b"/.background.tiff", link)
        self.assertIn(b"/Volumes/Recall 1.0.0", link)

    def test_the_settings_are_the_same_on_every_mac_and_name_nobody(self):
        data = disk_image.finder_settings("Recall 1.0.0")
        self.assertEqual(data, disk_image.finder_settings("Recall 1.0.0"))
        home = Path.home()
        for private in ("/Users", "/private", "/var/folders", str(home), home.name):
            for code in ("utf-8", "utf-16-be"):
                self.assertNotIn(private.encode(code), data)

    def test_a_disk_name_that_does_not_fit_is_refused(self):
        with self.assertRaises(ValueError):
            disk_image.picture_alias("Recall " + "1" * 40)


class PictureColors(unittest.TestCase):
    def test_the_words_and_arrow_use_the_logo_colors_and_can_be_seen(self):
        folder = Path(__file__).resolve().parent
        picture = (folder / "make-install-picture.swift").read_text()
        logo = (folder / "make-app-icon.swift").read_text()

        def brightness(parts):
            red, green, blue = (p / 12.92 if p <= 0.04045 else ((p + 0.055) / 1.055) ** 2.4 for p in parts)
            return 0.2126 * red + 0.7152 * green + 0.0722 * blue

        def contrast(hex_color, background):
            parts = [int(hex_color[at:at + 2], 16) / 255 for at in (0, 2, 4)]
            low, high = sorted((brightness(parts), brightness(background)))
            return (high + 0.05) / (low + 0.05)

        darkest = re.search(r"ending: NSColor\(srgbRed: ([\d.]+), green: ([\d.]+), blue: ([\d.]+)", picture)
        background = [float(part) for part in darkest.groups()]
        for name, least in (("navy", 7), ("coral", 2.6)):
            found = re.search(rf"let {name} = color\(0x([0-9a-f]{{6}})\)", picture)
            self.assertIsNotNone(found, name)
            self.assertIn(f"color(0x{found[1]})", logo)
            self.assertGreaterEqual(contrast(found[1], background), least)


if __name__ == "__main__":
    unittest.main()
