"""Point the built-in application data of firefox.exe at our own folder.

firefox.exe does not read the vendor / name / profile folder from application.ini: they are compiled in
(StaticXREAppData, see browser/app/ApplicationData.cpp). application.ini is only used with "-app". So a start
without arguments (taskbar, start menu, links from other programs) always used %APPDATA%\\Mozilla\\Firefox,
the profile list of an installed Firefox.

The fix, in place and checked:
  * the pointers "vendor" and "name" of that structure already have relocation entries, so they are only
    repointed (no change to the relocation table, no new section);
  * the third pointer (remoting name, so that a running Firefox does not answer for us) is repointed the same way;
  * the text they point to is written over the beginning of an error message of firefox.exe that is never shown
    in normal use ("PersonalBrowser", and the empty string is the terminator of the same text);
  * the result is checked by reading the structure back (ID, version and build id must still be intact).

Usage: patch-appdata.py <firefox.exe> [name]
Exit code 0 = patched (or already patched), 1 = the layout was not what is expected (the file is left unchanged).
"""
import struct
import sys

NAME = sys.argv[2] if len(sys.argv) > 2 else 'PersonalBrowser'
PATH = sys.argv[1]

data = bytearray(open(PATH, 'rb').read())


def fail(text):
    print('patch-appdata: ' + text)
    sys.exit(1)


if data[:2] != b'MZ':
    fail('not a PE file')
pe = struct.unpack_from('<I', data, 0x3C)[0]
if data[pe:pe + 4] != b'PE\0\0':
    fail('no PE signature')
nsec = struct.unpack_from('<H', data, pe + 6)[0]
optsize = struct.unpack_from('<H', data, pe + 20)[0]
opt = pe + 24
if struct.unpack_from('<H', data, opt)[0] != 0x20B:
    fail('not a 64-bit PE')
image_base = struct.unpack_from('<Q', data, opt + 24)[0]
sections = []
for i in range(nsec):
    o = opt + optsize + 40 * i
    vsize, rva, rawsize, rawptr = struct.unpack_from('<IIII', data, o + 8)
    sections.append((vsize, rva, rawsize, rawptr))


def rva_to_off(rva):
    for vsize, srva, rawsize, rawptr in sections:
        if srva <= rva < srva + min(max(vsize, 1), rawsize if rawsize else vsize):
            return rawptr + rva - srva
    return None


def off_to_rva(off):
    for vsize, srva, rawsize, rawptr in sections:
        if rawptr <= off < rawptr + rawsize:
            return srva + off - rawptr
    return None


def va_to_off(va):
    return rva_to_off(va - image_base)


def cstring(va, limit=300):
    off = va_to_off(va)
    if off is None:
        return None
    end = data.find(b'\0', off, off + limit)
    return None if end < 0 else bytes(data[off:end])


def literals(text):
    """Offsets of the C string `text` (starting at the beginning of a literal)."""
    needle = text + b'\0'
    out, pos = [], 0
    while True:
        pos = data.find(needle, pos)
        if pos < 0:
            return out
        if pos == 0 or data[pos - 1] == 0:
            out.append(pos)
        pos += 1


def va_of_off(off):
    rva = off_to_rva(off)
    return None if rva is None else image_base + rva


def find_struct(vendor, name, remoting):
    """Offsets of the structure: its application ID is referenced by the 6th pointer, and the first three
    pointers lead to the given strings (they may point into the middle of a longer string)."""
    out = []
    for id_off in literals(WANTED_ID):
        id_va = va_of_off(id_off)
        for off in range(40, len(data) - 8, 8):
            if struct.unpack_from('<Q', data, off)[0] != id_va:
                continue
            base = off - 40
            ptrs = struct.unpack_from('<QQQ', data, base)
            strings = (cstring(ptrs[0]), cstring(ptrs[1]), cstring(ptrs[2]))
            if strings[0] == vendor and strings[1] == name and (strings[2] or b'').startswith(remoting):
                out.append(base)
    return out


WANTED_ID = b'{ec8030f7-c20a-464f-9b0e-13a3a9e97384}'

# Already patched? (vendor empty, name = ours)
for off in range(0, len(data) - 48, 8):
    a, b = struct.unpack_from('<QQ', data, off)
    if cstring(b) == NAME.encode() and cstring(a) == b'' and cstring(struct.unpack_from('<Q', data, off + 40)[0]) == WANTED_ID:
        print('patch-appdata: already patched at 0x%x' % off)
        sys.exit(0)

hits = find_struct(b'Mozilla', b'Firefox', b'firefox')
if len(hits) != 1:
    for id_off in literals(WANTED_ID):
        id_va = va_of_off(id_off)
        refs = [off for off in range(0, len(data) - 8, 8) if struct.unpack_from('<Q', data, off)[0] == id_va]
        print('patch-appdata: id literal at file offset 0x%x (va 0x%x), referenced from %s' % (id_off, id_va, ['0x%x' % r for r in refs]))
        for r in refs[:3]:
            print('  slots before/after the reference: %s' % [cstring(x) for x in struct.unpack_from('<QQQQQQQ', data, max(r - 40, 0))])
    print('patch-appdata: image base 0x%x, sections %s' % (image_base, ['(vsize 0x%x rva 0x%x raw 0x%x at 0x%x)' % x for x in sections]))
    fail('expected exactly one application data structure, found %d' % len(hits))
base = hits[0]
ptrs = struct.unpack_from('<QQQQQQQ', data, base)
strings = [cstring(p) for p in ptrs]
if strings[5] != WANTED_ID:
    fail('application ID does not match: %r' % (strings[5],))
if not (strings[3] and strings[3][:1].isdigit()) or not (strings[4] and strings[4].isdigit()):
    fail('version / build id look wrong: %r %r' % (strings[3], strings[4]))
profile_ptr = struct.unpack_from('<Q', data, base + 88)[0]
if profile_ptr != 0:
    fail('profile pointer is not empty (%x): this build already sets one' % profile_ptr)

# A place for the text: the start of an error message that is never shown.
text = NAME.encode() + b'\0'
spot = None
for msg in (b'Incorrect number of arguments passed to -app',
            b"Couldn't initialize the broker services.\n",
            b"Couldn't set %s.\n"):
    offs = literals(msg)
    if len(offs) == 1 and len(msg) >= len(text):
        spot = offs[0]
        print('patch-appdata: using the message %r' % msg)
        break
if spot is None:
    for msg in (b'Incorrect number of arguments passed to -app', b"Couldn't initialize the broker services.\n", b"Couldn't set %s.\n", b'Incorrect number of arguments'):
        print('patch-appdata: %r found %d time(s)' % (msg, len(literals(msg))))
    fail('no unused message found to hold the text')

spot_va = va_of_off(spot)
data[spot:spot + len(text)] = text
empty_va = spot_va + len(NAME)  # the terminating zero of the text: an empty string
struct.pack_into('<QQQ', data, base, empty_va, spot_va, spot_va)

# Read it back.
check = struct.unpack_from('<QQQQQQQ', data, base)
back = [cstring(p) for p in check]
if back[0] != b'' or back[1] != NAME.encode() or back[2] != NAME.encode() or back[5] != WANTED_ID:
    fail('read-back failed: %r' % (back,))
open(PATH, 'wb').write(data)
print('patch-appdata: vendor="" name="%s" (structure at file offset 0x%x, image base 0x%x); version %s build %s'
      % (NAME, base, image_base, back[3].decode(), back[4].decode()))
