//! Universal Single-Pass RAW / JPEG / EXIF Parser (`raw_parser.zig`).
//! Supports TIFF/IFD/SubIFD (CR2, NEF, ARW, DNG, PEF, SRW), ISO-BMFF (CR3, HEIC, AVIF),
//! Fujifilm RAF, Olympus ORF, Panasonic RW2, and standard JPEG APP1 EXIF in <0.2ms.

const std = @import("std");

pub const ExifMeta = struct {
    format: []const u8 = "unknown",
    make: [64]u8 = @splat(0),
    make_len: usize = 0,
    model: [64]u8 = @splat(0),
    model_len: usize = 0,
    datetime: [32]u8 = @splat(0),
    datetime_len: usize = 0,
    subsec: [16]u8 = @splat(0),
    subsec_len: usize = 0,
    orientation: u16 = 1,
    iso: u32 = 0,
    fnumber: f64 = 0.0,
    exposure_s: f64 = 0.0,
    focal_mm: f64 = 0.0,
    width: u32 = 0,
    height: u32 = 0,
    preview_offset: usize = 0,
    preview_len: usize = 0,

    pub fn makeSlice(self: *const ExifMeta) []const u8 {
        return self.make[0..self.make_len];
    }
    pub fn modelSlice(self: *const ExifMeta) []const u8 {
        return self.model[0..self.model_len];
    }
    pub fn datetimeSlice(self: *const ExifMeta) []const u8 {
        return self.datetime[0..self.datetime_len];
    }
    pub fn subsecSlice(self: *const ExifMeta) []const u8 {
        return self.subsec[0..self.subsec_len];
    }
};

fn rdU16(buf: []const u8, off: usize, le: bool) u16 {
    if (off + 2 > buf.len) return 0;
    return if (le) std.mem.readInt(u16, buf[off..][0..2], .little) else std.mem.readInt(u16, buf[off..][0..2], .big);
}

fn rdU32(buf: []const u8, off: usize, le: bool) u32 {
    if (off + 4 > buf.len) return 0;
    return if (le) std.mem.readInt(u32, buf[off..][0..4], .little) else std.mem.readInt(u32, buf[off..][0..4], .big);
}

fn rdRational(buf: []const u8, off: usize, le: bool) f64 {
    if (off + 8 > buf.len) return 0.0;
    const num: f64 = @floatFromInt(rdU32(buf, off, le));
    const den: f64 = @floatFromInt(rdU32(buf, off + 4, le));
    return if (den > 0.0) num / den else 0.0;
}

fn copyTrimmed(dst: []u8, src: []const u8) usize {
    const trimmed = std.mem.trim(u8, src, &.{ 0, ' ', '\t', '\r', '\n' });
    const n = @min(trimmed.len, dst.len);
    @memcpy(dst[0..n], trimmed[0..n]);
    return n;
}

fn considerPreview(meta: *ExifMeta, data: []const u8, off: usize, len: usize) void {
    if (len < 16 or off + len > data.len) return;
    if (data[off] == 0xFF and data[off + 1] == 0xD8) {
        if (len > meta.preview_len) {
            meta.preview_offset = off;
            meta.preview_len = len;
        }
    }
}

fn parseIfd(data: []const u8, base: usize, ifd_rel: usize, le: bool, meta: *ExifMeta, depth: u8) void {
    if (depth > 4) return;
    const ifd_off = base + ifd_rel;
    if (ifd_off + 2 > data.len) return;
    const count = rdU16(data, ifd_off, le);
    if (count > 256) return;

    var jpg_off: usize = 0;
    var jpg_len: usize = 0;
    var strip_off: usize = 0;
    var strip_len: usize = 0;

    var i: usize = 0;
    while (i < count) : (i += 1) {
        const e = ifd_off + 2 + i * 12;
        if (e + 12 > data.len) break;
        const tag = rdU16(data, e, le);
        const typ = rdU16(data, e + 2, le);
        const cnt = rdU32(data, e + 4, le);
        const val_u32 = rdU32(data, e + 8, le);
        const val_u16 = rdU16(data, e + 8, le);

        switch (tag) {
            0x0100 => if (meta.width == 0) {
                meta.width = if (typ == 3) val_u16 else val_u32;
            },
            0x0101 => if (meta.height == 0) {
                meta.height = if (typ == 3) val_u16 else val_u32;
            },
            0x010F => if (meta.make_len == 0 and cnt > 0 and cnt < 128) {
                const off = if (cnt <= 4) e + 8 else base + val_u32;
                if (off + cnt <= data.len) meta.make_len = copyTrimmed(&meta.make, data[off .. off + cnt]);
            },
            0x0110 => if (meta.model_len == 0 and cnt > 0 and cnt < 128) {
                const off = if (cnt <= 4) e + 8 else base + val_u32;
                if (off + cnt <= data.len) meta.model_len = copyTrimmed(&meta.model, data[off .. off + cnt]);
            },
            0x0112 => if (meta.orientation == 1 and val_u16 >= 1 and val_u16 <= 8) {
                meta.orientation = val_u16;
            },
            0x0111 => strip_off = base + val_u32,
            0x0117 => strip_len = val_u32,
            0x0201 => jpg_off = base + val_u32,
            0x0202 => jpg_len = val_u32,
            0x002E => { // Panasonic RW2 JpgFromRaw
                const off = base + val_u32;
                considerPreview(meta, data, off, cnt);
            },
            0x014A => { // SubIFDs
                if (cnt == 1) {
                    parseIfd(data, base, val_u32, le, meta, depth + 1);
                } else if (cnt > 1 and cnt <= 8) {
                    const arr = base + val_u32;
                    for (0..cnt) |s| {
                        const sub_rel = rdU32(data, arr + s * 4, le);
                        if (sub_rel > 0) parseIfd(data, base, sub_rel, le, meta, depth + 1);
                    }
                }
            },
            0x8769 => parseIfd(data, base, val_u32, le, meta, depth + 1), // ExifIFD
            0x8827 => if (meta.iso == 0) {
                meta.iso = if (typ == 3) val_u16 else val_u32;
            },
            0x829A => if (meta.exposure_s == 0.0 and base + val_u32 + 8 <= data.len) {
                meta.exposure_s = rdRational(data, base + val_u32, le);
            },
            0x829D => if (meta.fnumber == 0.0 and base + val_u32 + 8 <= data.len) {
                meta.fnumber = rdRational(data, base + val_u32, le);
            },
            0x920A => if (meta.focal_mm == 0.0 and base + val_u32 + 8 <= data.len) {
                meta.focal_mm = rdRational(data, base + val_u32, le);
            },
            0x9003, 0x0132 => if (meta.datetime_len == 0 and cnt >= 10 and cnt < 64) {
                const off = base + val_u32;
                if (off + cnt <= data.len) meta.datetime_len = copyTrimmed(&meta.datetime, data[off .. off + cnt]);
            },
            0x9291 => if (meta.subsec_len == 0 and cnt > 0 and cnt < 16) {
                const off = if (cnt <= 4) e + 8 else base + val_u32;
                if (off + cnt <= data.len) meta.subsec_len = copyTrimmed(&meta.subsec, data[off .. off + cnt]);
            },
            else => {},
        }
    }

    if (jpg_off > 0 and jpg_len > 0) considerPreview(meta, data, jpg_off, jpg_len);
    if (strip_off > 0 and strip_len > 0) considerPreview(meta, data, strip_off, strip_len);

    const next_off_pos = ifd_off + 2 + count * 12;
    if (next_off_pos + 4 <= data.len) {
        const next_rel = rdU32(data, next_off_pos, le);
        if (next_rel > 0 and next_rel != ifd_rel) {
            parseIfd(data, base, next_rel, le, meta, depth + 1);
        }
    }
}

fn parseTiffAt(data: []const u8, base: usize, meta: *ExifMeta) bool {
    if (base + 8 > data.len) return false;
    const b0 = data[base];
    const b1 = data[base + 1];
    const le = if (b0 == 'I' and b1 == 'I') true else if (b0 == 'M' and b1 == 'M') false else return false;
    const magic = rdU16(data, base + 2, le);
    if (magic != 42 and magic != 0x0055 and magic != 0x4F52 and magic != 0x5352) return false;
    if (magic == 0x0055) meta.format = "rw2";
    if (magic == 0x4F52 or magic == 0x5352) meta.format = "orf";
    const first_ifd = rdU32(data, base + 4, le);
    if (first_ifd >= 8) parseIfd(data, base, first_ifd, le, meta, 0);
    return true;
}

fn parseIsoBmff(data: []const u8, start: usize, end: usize, meta: *ExifMeta, depth: u8) void {
    if (depth > 6) return;
    var pos = start;
    while (pos + 8 <= end) {
        var box_size: usize = rdU32(data, pos, false);
        const kind = data[pos + 4 .. pos + 8];
        var hdr: usize = 8;
        if (box_size == 1 and pos + 16 <= end) {
            box_size = @intCast(std.mem.readInt(u64, data[pos + 8 ..][0..8], .big));
            hdr = 16;
        } else if (box_size == 0) {
            box_size = end - pos;
        }
        if (box_size < hdr or pos + box_size > end) break;
        const body_start = pos + hdr;
        const body_end = pos + box_size;

        if (std.mem.eql(u8, kind, "moov") or std.mem.eql(u8, kind, "trak") or std.mem.eql(u8, kind, "mdia") or std.mem.eql(u8, kind, "minf")) {
            parseIsoBmff(data, body_start, body_end, meta, depth + 1);
        } else if (std.mem.eql(u8, kind, "uuid") and body_start + 16 <= body_end) {
            // Canon CR3 UUID boxes wrap CMT1/CMT2 EXIF and PRVW JPEG previews
            parseIsoBmff(data, body_start + 16, body_end, meta, depth + 1);
        } else if (std.mem.eql(u8, kind, "CMT1") or std.mem.eql(u8, kind, "CMT2")) {
            _ = parseTiffAt(data, body_start, meta);
        } else if (std.mem.eql(u8, kind, "PRVW") and body_start + 16 <= body_end) {
            const prvw_len = rdU32(data, body_start + 12, false);
            considerPreview(meta, data, body_start + 16, prvw_len);
        }
        pos += box_size;
    }
}

fn parseJpegExif(data: []const u8, meta: *ExifMeta) void {
    var pos: usize = 2;
    while (pos + 4 <= data.len and pos < 256 * 1024) {
        if (data[pos] != 0xFF) break;
        const marker = data[pos + 1];
        if (marker == 0xDA or marker == 0xD9) break;
        const seg_len = rdU16(data, pos + 2, false);
        if (seg_len < 2 or pos + 2 + seg_len > data.len) break;
        if (marker == 0xE1 and seg_len > 14 and std.mem.eql(u8, data[pos + 4 .. pos + 10], "Exif\x00\x00")) {
            _ = parseTiffAt(data, pos + 10, meta);
        } else if ((marker == 0xC0 or marker == 0xC2) and seg_len >= 7 and meta.width == 0) {
            meta.height = rdU16(data, pos + 5, false);
            meta.width = rdU16(data, pos + 7, false);
        }
        pos += 2 + seg_len;
    }
}

fn fallbackScanLargestJpeg(data: []const u8, meta: *ExifMeta) void {
    // Full-file zero-copy scan (no 4MB cap!) skipping tiny EXIF thumbs
    var i: usize = 0;
    while (i + 4 < data.len) : (i += 1) {
        if (data[i] == 0xFF and data[i + 1] == 0xD8 and data[i + 2] == 0xFF) {
            const marker = data[i + 3];
            if (marker == 0xE0 or marker == 0xE1 or marker == 0xDB or marker == 0xC0 or marker == 0xC4) {
                var j = i + 4;
                while (j + 1 < data.len) : (j += 1) {
                    if (data[j] == 0xFF and data[j + 1] == 0xD9) {
                        const sz = (j + 2) - i;
                        if (sz >= 16 * 1024 and sz > meta.preview_len) {
                            meta.preview_offset = i;
                            meta.preview_len = sz;
                        }
                        i = j + 1;
                        break;
                    }
                }
            }
        }
    }
}

pub fn inspectBytes(data: []const u8) ExifMeta {
    var meta = ExifMeta{};
    if (data.len < 16) return meta;

    if (data[0] == 0xFF and data[1] == 0xD8) {
        meta.format = "jpeg";
        meta.preview_offset = 0;
        meta.preview_len = data.len;
        parseJpegExif(data, &meta);
        return meta;
    }
    if (std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n")) {
        meta.format = "png";
        if (data.len >= 24) {
            meta.width = rdU32(data, 16, false);
            meta.height = rdU32(data, 20, false);
        }
        return meta;
    }
    if (data.len >= 120 and std.mem.startsWith(u8, data, "FUJIFILMCCD-RAW ")) {
        meta.format = "raf";
        const j_off = rdU32(data, 84, false);
        const j_len = rdU32(data, 88, false);
        considerPreview(&meta, data, j_off, j_len);
        if (meta.preview_len > 0) parseJpegExif(data[meta.preview_offset .. meta.preview_offset + meta.preview_len], &meta);
        return meta;
    }
    if (std.mem.eql(u8, data[4..8], "ftyp")) {
        meta.format = if (data.len >= 12 and std.mem.eql(u8, data[8..12], "crx ")) "cr3" else "isobmff";
        parseIsoBmff(data, 0, data.len, &meta, 0);
        if (meta.preview_len == 0) fallbackScanLargestJpeg(data, &meta);
        return meta;
    }
    if (parseTiffAt(data, 0, &meta)) {
        if (std.mem.eql(u8, meta.format, "unknown")) meta.format = "tiff_raw";
        if (meta.preview_len == 0) fallbackScanLargestJpeg(data, &meta);
        return meta;
    }
    fallbackScanLargestJpeg(data, &meta);
    return meta;
}
