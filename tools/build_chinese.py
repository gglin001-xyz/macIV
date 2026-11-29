"""Build the local 1.0.8.0 Chinese resource mod from the three translation ZIPs."""
import argparse
import io
import re
import struct
import zipfile
import zlib
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

CLOSING = "，。！？；：、）》」』】…％～”"
GAMES = ("GTAIV", "TLAD", "TBoGT")


def translations(path):
    result = {}
    with zipfile.ZipFile(path) as archive:
        for member in archive.namelist():
            if not re.fullmatch(r"[^/]+/text/[^/]+\.txt", member, re.I):
                continue
            table = Path(member).stem.upper()
            for line in archive.read(member).decode("utf-8-sig").splitlines():
                match = re.fullmatch(r"0x([0-9a-fA-F]{8})=(.*)", line)
                if match:
                    result[table, int(match[1], 16)] = match[2]
    # Four retail keys were moved or duplicated in the Complete Edition.
    if path.stem == "GTAIV":
        result["BBRIDE", 0x8A13940D] = "按~PAD_LB~退出。"
        result["BBRIDE", 0xB3B3F021] = result["MAIN", 0xE70EC4DC]
        result["BBRIDE", 0xD17BCE96] = result["MAIN", 0x555CE558]
    return result


def u32(data, offset):
    return struct.unpack_from("<I", data, offset)[0]


def compile_gxt(data, texts, mapping):
    if data[:8] != b"\x04\0\x10\0TABL":
        raise ValueError("Expected GTA IV 16-bit GXT")
    header_end = 12 + u32(data, 8)
    output = bytearray(data[:header_end])
    count = 0
    for entry in range(12, header_end, 12):
        name, offset = struct.unpack_from("<8sI", data, entry)
        table = name.rstrip(b"\0").decode("ascii").upper()
        struct.pack_into("<I", output, entry+8, len(output))
        if data[offset:offset+4] != b"TKEY":
            output += data[offset:offset+8]
            offset += 8
        assert data[offset:offset+4] == b"TKEY"
        length = u32(data, offset+4)
        tdat = offset + 8 + length
        assert data[tdat:tdat+4] == b"TDAT"
        keys = bytearray()
        strings = bytearray()
        offsets = {}
        for old, key in struct.iter_unpack("<II", data[offset+8:tdat]):
            start = tdat+8+old
            end = start
            while data[end:end+2] != b"\0\0":
                end += 2
                if end > tdat+8+u32(data, tdat+4):
                    raise ValueError(f"Unterminated string in {table}")
            raw = data[start:end]
            value = texts.get((table, key))
            if value is not None:
                count += 1
                # Keep native control strings and game identifiers byte-exact.
                if value != raw.decode("utf-16-le", errors="surrogatepass"):
                    raw = value.translate(mapping).encode("utf-16-le")
            if raw not in offsets:
                offsets[raw] = len(strings)
                strings += raw + b"\0\0"
            keys += struct.pack("<II", offsets[raw], key)
        if len(strings) % 4:
            strings += b"\0\0"
        output += b"TKEY" + struct.pack("<I", len(keys)) + keys
        output += b"TDAT" + struct.pack("<I", len(strings)) + strings
    return output, count


def make_atlas(chars, font_path, font_index):
    size, tile = 2048, 32
    font = ImageFont.truetype(str(font_path), 28, index=font_index)
    alpha = Image.new("L", (size, size))
    draw = ImageDraw.Draw(alpha)
    for index, ch in enumerate(chars):
        x, y = index % 64 * tile, index // 64 * tile
        draw.text((x+16, y+16), ch, anchor="mm", font=font, fill=255)
    image = Image.new("RGBA", alpha.size, "white")
    image.putalpha(alpha)
    buf = io.BytesIO()
    image.save(buf, format="DDS", pixel_format="DXT5")
    tex = buf.getvalue()
    assert tex[84:88] == b"DXT5" and len(tex) == 128+size*size
    return tex[128:]


def extend_wtd(file, atlas):
    header = file[:12]
    flags = u32(header, 8)
    vs = (flags & 2047) << (8 + ((flags >> 11) & 15))
    source = zlib.decompress(file[12:])
    meta = bytearray(source[:vs])
    physical = source[vs:]
    hptr, count, _, vptr = struct.unpack_from("<IHHI", meta, 16)
    def offset(pointer):
        return pointer & 0x0fffffff
    pairs = [(u32(meta,offset(hptr)+4*i),u32(meta,offset(vptr)+4*i)) for i in range(count)]
    pos = (max(offset(hptr),offset(vptr))+count*4+15) & ~15
    name_pos = pos + 80
    hashes_pos = name_pos + 32
    ptrs_pos = (hashes_pos+(count+1)*4+15) & ~15
    assert ptrs_pos+(count+1)*4 <= vs
    template = offset(pairs[0][1])
    meta[pos:pos+80] = meta[template:template+80]
    for _, ptr in pairs:
        i = offset(ptr)+0x48
        struct.pack_into("<I", meta, i, u32(meta,i)+len(atlas))
    struct.pack_into("<I",meta,pos+0x14,0x50000000+name_pos)
    struct.pack_into("<HH4sHBB",meta,pos+0x1c,2048,2048,b"DXT5",2048,0,1)
    struct.pack_into("<III",meta,pos+0x40,0,0,0x60000000)
    name = b"pack:/font_chs.dds\0"
    meta[name_pos:name_pos+len(name)] = name
    pairs.append((0xe055bca6, 0x50000000+pos))
    pairs.sort()
    for i,(key,ptr) in enumerate(pairs):
        struct.pack_into("<I",meta,hashes_pos+4*i,key)
        struct.pack_into("<I",meta,ptrs_pos+4*i,ptr)
    n = len(pairs)
    struct.pack_into("<IHHIHH",meta,16,0x50000000+hashes_pos,n,n,0x50000000+ptrs_pos,n,n)
    unit = len(atlas)//16
    pages = (len(atlas)+len(physical)+unit-1)//unit
    flags = (flags & 0xc0007fff) | (pages << 15) | ((unit.bit_length()-9) << 26)
    payload = meta + atlas + physical
    payload += bytes(vs+pages*unit-len(payload))
    return header[:8] + struct.pack("<I",flags) + zlib.compress(payload,6)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("game", "translations", "output", "font"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("--font-index", type=int, default=0)
    args = parser.parse_args()
    tables = {name:translations(args.translations/(name+".zip")) for name in GAMES}
    tables["TBoGT"]["EML111", 0x7924D022] = tables["GTAIV"]["EBK15", 0x1364EFBC]
    chars = set(ch for table in tables.values() for value in table.values() for ch in value if ord(ch)>255)
    chars = CLOSING + "".join(sorted(chars-set(CLOSING)))
    if len(chars)>4096 or len(CLOSING)!=16:
        raise ValueError("Font grid capacity or punctuation range mismatch")
    mapping = {ord(ch):0x4000+i for i,ch in enumerate(chars)}
    atlas = make_atlas(chars, args.font, args.font_index)
    print(f"{len(chars)} glyphs", flush=True)
    for name, table in tables.items():
        folder = Path() if name=="GTAIV" else Path(name)
        root = args.game/folder
        if name != "GTAIV" and not (root/"setup2.xml").is_file():
            continue
        dest = args.output/folder
        gxt = Path("common/text/american.gxt")
        wtd = Path("pc/textures/fonts.wtd")
        for path in (gxt,wtd):
            (dest/path).parent.mkdir(parents=True, exist_ok=True)
        text, count = compile_gxt((root/gxt).read_bytes(),table,mapping)
        (dest/gxt).write_bytes(text)
        (dest/wtd).write_bytes(extend_wtd((root/wtd).read_bytes(),atlas))
        print(f"{name}: {count} matching entries", flush=True)


if __name__ == "__main__":
    main()
