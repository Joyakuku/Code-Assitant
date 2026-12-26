"""Desktop settings shared by local controls and installation discovery."""
import os
from pathlib import Path

from bridge.features.private_files import read_json


def desktop_preferences(data_dir):
    defaults = {'autoStart': False, 'port': 8787, 'codexHome': os.environ.get('CODEX_HOME', str(Path.home()/'.codex')),
                'ipcPath': '', 'codexBin': ''}
    saved = read_json(Path(data_dir).expanduser().resolve()/'desktop.json', {})
    return {key: saved.get(key, value) for key, value in defaults.items()}
