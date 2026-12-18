"""Export only the private HarmonyOS application artwork using librsvg."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1] / 'mobile/harmony'
art = root / 'artwork'
app = root / 'AppScope/resources/base/media'
entry = root / 'entry/src/main/resources/base/media'
source = (art / 'code-assistant.svg').read_text()
head, body = source.split('  <rect id="tile"')
tile, mark = body.split('  <g id="mark"')
mark = '  <g id="mark"' + mark

def png(svg, size):
    return subprocess.check_output(['rsvg-convert', '-w', str(size), '-h', str(size)], input=svg.encode())

background = png(head + '  <rect id="tile"' + tile.replace('rx="30"', 'rx="0"') + '</svg>', 1024)
foreground = png(head + mark.replace('id="mark"', 'transform="translate(12.8 12.8) scale(.8)"'), 1024)
for directory in (app, entry):
    (directory / 'background.png').write_bytes(background)
    (directory / 'foreground.png').write_bytes(foreground)
(entry / 'startIcon.png').write_bytes(png(source, 512))
for mode, color in [('light', '#20232b'), ('dark', '#e8eaf0')]:
    (art / f'mono-{mode}.svg').write_text(head.split('<defs>')[0] +
        mark.replace('#ffffff', color).replace('#73f6ed', color))
