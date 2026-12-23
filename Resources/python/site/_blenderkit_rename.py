"""Edit ▸ Batch Rename (`wm.batch_rename`).

Blender's operator runs only from its dialog: called with arguments it has no
`_data`, which its `invoke` sets. Its two rules, what a type and a source name
and how an action changes a name, are functions of its class, and they are what
runs here.
"""

import re
from types import SimpleNamespace

import bpy

Refusal = RuntimeError


def _operator():
    found = bpy.types.Operator.bl_rna_get_subclass_py('WM_OT_batch_rename')
    if found is None or not hasattr(found, '_apply_actions'):
        raise Refusal("This Blender has no Batch Rename.")
    return found


def _actions(rows):
    made = []
    for row in rows:
        action = SimpleNamespace(type='REPLACE', set_name='', set_method='SUFFIX', strip_chars=set(), strip_part=set(),
                                 replace_src='', replace_dst='', replace_match_case=False,
                                 use_replace_regex_src=False, use_replace_regex_dst=False, case_method='UPPER')
        for key, value in row.items():
            setattr(action, key, set(value) if key in {'strip_chars', 'strip_part'} else value)
        if action.use_replace_regex_src:
            try:
                re.compile(action.replace_src)
            except re.error as error:
                raise Refusal("Invalid regular expression (find): " + str(error)) from None
            if action.use_replace_regex_dst:
                try:
                    re.sub(action.replace_src, action.replace_dst, "")
                except (re.error, IndexError) as error:
                    raise Refusal("Invalid regular expression (replace): " + str(error)) from None
        made.append(action)
    return made


def _changes(data_type, source, rows):
    cls = _operator()
    data = cls._data_from_context(bpy.context, data_type, source == 'SELECT')
    if data is None:
        return [], ''
    blocks, attribute, label = data
    actions = _actions(rows)
    return [(b, getattr(b, attribute), cls._apply_actions(actions, getattr(b, attribute))) for b in blocks], label


def default_type():
    return _operator()._data_from_context(bpy.context, None, False, check_context=True)


def preview(data_type, source, rows):
    """How many names it covers, and the first few that would change."""
    try:
        changes, label = _changes(data_type, source, rows)
    except Refusal as error:
        return {'count': 0, 'label': '', 'changing': 0, 'names': [], 'error': str(error)}
    changing = [[old, new] for _, old, new in changes if old != new]
    return {'count': len(changes), 'label': label, 'changing': len(changing), 'names': changing[:6], 'error': ''}


def run(data_type, source, rows):
    changes, _ = _changes(data_type, source, rows)
    changing = [(b, new) for b, old, new in changes if old != new]
    if not changing:
        raise Refusal("No name would change.")
    if any(not new for _, new in changing):
        raise Refusal("A name would be left empty.")
    for block, new in changing:
        block.name = new
    return len(changing)
