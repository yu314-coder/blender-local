"""File ▸ External Data, File ▸ Clean Up and File ▸ Defaults.

Blender's own operators do the work (`file.find_missing_files`,
`file.unpack_all`, `outliner.orphans_purge`), measured headless in desktop
5.2.1: each runs there, and each says what it did only as a report, which the
app would show in its console and nowhere else. These say it in words the
interface can put in front of the reader.

Two things differ from a desktop. An app here can read only its own folder and
what the reader has just picked, so a file found in a picked folder is copied
into the app's before Blender is pointed at it: a path outside would stop
working at the next launch. And the app saves copies, so Blender may have no
file of its own that "//textures" could sit beside.
"""

import os
import shutil

import bpy

Refusal = RuntimeError

# What a data-block with a file calls it, by the collection it is in.
_FILED = ('images', 'sounds', 'fonts', 'movieclips', 'volumes', 'cache_files', 'libraries')
_MOST_WALKED = 200000


def _absolute(block):
    return os.path.normpath(bpy.path.abspath(block.filepath, library=getattr(block, 'library', None)))


def _exists(path):
    for token in ('<UDIM>', '<UVTILE>'):
        if token in path:
            folder, pattern = os.path.split(path)
            before, _, after = pattern.partition(token)
            try:
                return any(n.startswith(before) and n.endswith(after) for n in os.listdir(folder))
            except OSError:
                return False
    return os.path.exists(path)


def missing():
    """The files the scene uses that are not where it says: Report Missing Files."""
    found = {}
    for kind in _FILED:
        for block in getattr(bpy.data, kind, ()):
            path = getattr(block, 'filepath', '')
            if not path or path.startswith('<') or getattr(block, 'packed_file', None) is not None:
                continue
            if kind == 'images' and block.source not in {'FILE', 'SEQUENCE', 'MOVIE', 'TILED'}:
                continue
            absolute = _absolute(block)
            if _exists(absolute):
                continue
            entry = found.setdefault(absolute, {'path': path, 'file': os.path.basename(absolute), 'users': []})
            entry['users'].append(block.name)
    return sorted(found.values(), key=lambda e: e['file'].lower())


def _search(directory, names):
    """The largest file of each name under `directory`, as Blender's
    `missing_files_find__recursive` picks one."""
    best, walked = {}, 0
    for folder, folders, files in os.walk(directory):
        folders[:] = [f for f in folders if not f.startswith('.')]
        for name in files:
            walked += 1
            if name in names:
                path = os.path.join(folder, name)
                try:
                    size = os.path.getsize(path)
                except OSError:
                    continue
                if name not in best or size > best[name][0]:
                    best[name] = (size, path)
        if walked > _MOST_WALKED:
            break
    return {name: path for name, (_, path) in best.items()}


def find_missing(directory, own, keep):
    """Find Missing Files in `directory`. A file outside the app's folder
    (`own`) is copied into `keep` first. Returns how many were found, and what
    is still missing."""
    before = missing()
    if not before:
        return {'found': 0, 'left': []}
    found = _search(directory, {e['file'] for e in before})
    own = os.path.realpath(own)
    folders = set()
    for name, path in found.items():
        if os.path.commonpath([own, os.path.realpath(path)]) != own:
            os.makedirs(keep, exist_ok=True)
            target = os.path.join(keep, name)
            if not os.path.exists(target) or os.path.getsize(target) != os.path.getsize(path):
                shutil.copyfile(path, target)
            path = target
        folders.add(os.path.dirname(path))
    for folder in sorted(folders):
        bpy.ops.file.find_missing_files(directory=folder)
    left = missing()
    for block in bpy.data.images:
        if block.source == 'FILE' and block.packed_file is None and block.filepath \
                and os.path.basename(_absolute(block)) in found:
            block.reload()
    return {'found': len(before) - len(left), 'left': left}


def toggle_autopack():
    """Automatically Pack Resources. Blender packs what it can and reports the
    files it cannot find; the setting is on all the same (measured)."""
    try:
        bpy.ops.file.autopack_toggle()
    except RuntimeError as error:
        return str(error).strip()
    return ''


def _packed():
    return [(kind, block) for kind in ('images', 'sounds', 'fonts') for block in getattr(bpy.data, kind)
            if getattr(block, 'packed_file', None) is not None and block.library is None
            and (kind != 'images' or block.source in {'FILE', 'SEQUENCE', 'MOVIE', 'TILED'} or block.filepath)]


def packed():
    return len(_packed())


def unpack(method, folder):
    """Unpack Resources, by one of Blender's methods. With no file of
    Blender's own open, "current directory" is the app's Textures folder."""
    blocks = _packed()
    if not blocks:
        raise Refusal("There are no packed files to unpack.")
    if method in {'USE_LOCAL', 'WRITE_LOCAL'} and not bpy.data.filepath:
        os.makedirs(folder, exist_ok=True)
        for _, block in blocks:
            name = os.path.basename(bpy.path.abspath(block.filepath)) or bpy.path.clean_name(block.name)
            path = os.path.join(folder, name)
            if method == 'WRITE_LOCAL' or not os.path.exists(path):
                with open(path, 'wb') as handle:
                    handle.write(bytes(block.packed_file.data))
            # The pack goes first: a packed image keeps a path of its own,
            # and unpacking puts that one back.
            block.unpack(method='REMOVE')
            block.filepath = path
            if hasattr(block, 'reload'):
                block.reload()
        return len(blocks)
    bpy.ops.file.unpack_all(method=method)
    left = len(_packed())
    if left and method != 'KEEP':
        raise Refusal("Blender could not write %d of the files where they came from. Choose the current "
                      "directory instead." % left)
    return len(blocks) - left


# ---------------------------------------------------------------------------
# Clean Up

def _collections():
    for prop in bpy.data.bl_rna.properties:
        if prop.type != 'COLLECTION' or prop.identifier in {'scenes', 'screens', 'window_managers', 'workspaces'}:
            continue
        blocks = getattr(bpy.data, prop.identifier)
        if hasattr(blocks, 'remove'):
            yield prop.identifier, prop.name, blocks


def _census():
    return sum(len(blocks) for _, _, blocks in _collections())


def unused():
    """Every data-block nothing uses, Blender's Unused Data."""
    listed = []
    for kind, label, blocks in _collections():
        for block in blocks:
            if block.users == 0:
                listed.append({'kind': kind, 'type': label, 'name': block.name, 'linked': block.library is not None})
    return listed


def unused_state():
    return {'total': _census(), 'unused': unused()}


def purge(local, linked, recursive):
    """Purge Unused Data. Returns how many data-blocks went."""
    before = _census()
    bpy.ops.outliner.orphans_purge(do_local_ids=bool(local), do_linked_ids=bool(linked),
                                   do_recursive=bool(recursive))
    return before - _census()


def _unused_block(kind, name):
    block = next((b for b in getattr(bpy.data, kind) if b.name == name and b.users == 0 and b.library is None), None)
    if block is None:
        raise Refusal(name + " is used now, or is gone.")
    return block


def delete_unused(kind, name):
    getattr(bpy.data, kind).remove(_unused_block(kind, name))


def keep_unused(kind, name):
    """Fake User: the block is saved although nothing uses it."""
    _unused_block(kind, name).use_fake_user = True


# ---------------------------------------------------------------------------
# Defaults

def save_startup(path):
    """Save Startup File: what File ▸ New ▸ General opens from now on."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    partial = path + '.partial'
    result = bpy.ops.wm.save_as_mainfile(filepath=partial, copy=True, check_existing=False)
    if 'FINISHED' not in result or not os.path.isfile(partial):
        raise Refusal("Blender could not write the startup file.")
    os.replace(partial, path)
