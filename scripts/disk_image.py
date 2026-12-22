import plistlib
import struct

PICTURE = ".background.tiff"
SETTINGS = ".DS_Store"
WIDTH, HEIGHT, TITLE_BAR = 660, 392, 28
ICON_SIZE, TEXT_SIZE = 128, 13
PLACES = {"Recall.app": (180, 214), "Applications": (480, 214)}
ROOT_FOLDER = 2
PAGE = 4096


def picture_alias(volume):
    def text(value, size):
        raw = value.encode("ascii")
        if len(raw) >= size:
            raise ValueError(f"{value} is too long for a Finder alias")
        return bytes([len(raw)]) + raw.ljust(size - 1, b"\0")

    def tag(number, raw):
        return struct.pack(">hH", number, len(raw)) + raw + b"\0" * (len(raw) % 2)

    def unicode(value):
        return struct.pack(">H", len(value)) + value.encode("utf-16-be")

    body = struct.pack(">h", 0) + text(volume, 28)
    body += struct.pack(">I2shI", 0, b"H+", 5, ROOT_FOLDER) + text(PICTURE, 64)
    body += struct.pack(">II8shhI2s10s", 0, 0, b"", -1, -1, 0, b"", b"")
    body += tag(0, volume.encode("ascii"))
    body += tag(2, f"{volume}:{PICTURE}".encode("ascii"))
    body += tag(14, unicode(PICTURE))
    body += tag(15, unicode(volume))
    body += tag(18, f"/{PICTURE}".encode("ascii"))
    body += tag(19, f"/Volumes/{volume}".encode("ascii"))
    body += struct.pack(">hH", -1, 0)
    return struct.pack(">4sHH", b"", len(body) + 8, 2) + body


def finder_settings(volume):
    def blob(value):
        return b"blob" + struct.pack(">I", len(value)) + value

    def plist(value):
        return blob(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))

    window = {
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 0,
        "WindowBounds": f"{{{{240, 240}}, {{{WIDTH}, {HEIGHT + TITLE_BAR}}}}}",
    }
    icons = {
        "arrangeBy": "none",
        "backgroundColorBlue": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorRed": 1.0,
        "backgroundImageAlias": picture_alias(volume),
        "backgroundType": 2,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(ICON_SIZE),
        "labelOnBottom": True,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "showIconPreview": True,
        "showItemInfo": False,
        "textSize": float(TEXT_SIZE),
        "viewOptionsVersion": 1,
    }
    records = [
        (".", b"bwsp", plist(window)),
        (".", b"icvl", b"type" + b"icnv"),
        (".", b"icvp", plist(icons)),
        (".", b"vSrn", b"long" + struct.pack(">I", 1)),
    ]
    for name, (x, y) in PLACES.items():
        records.append((name, b"Iloc", blob(struct.pack(">IIIHH", x, y, 0xFFFFFFFF, 0xFFFF, 0))))
    records.sort(key=lambda record: (record[0].lower(), record[1]))
    leaf = struct.pack(">II", 0, len(records))
    for name, code, value in records:
        leaf += struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + value
    if len(leaf) > PAGE:
        raise ValueError("the Finder settings don't fit on one page")
    root_at, leaf_at, tree_at = 2048, PAGE, 32
    tree = struct.pack(">IIIII", 2, 0, len(records), 1, PAGE)
    blocks = [root_at | 11, tree_at | 5, leaf_at | 12]
    root = struct.pack(">II", len(blocks), 0)
    root += struct.pack(">256I", *blocks, *([0] * (256 - len(blocks))))
    root += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
    for width in range(32):
        free = [1 << width] if 6 <= width <= 10 or 13 <= width <= 30 else []
        root += struct.pack(f">I{len(free)}I", len(free), *free)
    data = bytearray(leaf_at + PAGE)
    data[0:20] = struct.pack(">4sIII", b"Bud1", root_at, 2048, root_at) + struct.pack(">I", 0x100C)
    data[tree_at:tree_at + len(tree)] = tree
    data[root_at:root_at + len(root)] = root
    data[leaf_at:leaf_at + len(leaf)] = leaf
    return struct.pack(">I", 1) + bytes(data)
