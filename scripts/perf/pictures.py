"""Generate only synthetic previews, in memory, for pictures.cjs."""
from base64 import b64encode
from io import BytesIO
import json
from random import Random

from PIL import Image


def samples():
    for index in range(50):
        fmt = ('PNG', 'JPEG', 'WEBP')[index % 3]
        noise = index % 2
        size = (1024, 768) if noise else (160, 96)
        if noise:
            image = Image.frombytes('RGB', size, Random(index).randbytes(size[0]*size[1]*3))
        else:
            image = Image.new('RGB', size, (index*5, 128, 48))
        encoded = BytesIO()
        image.save(encoded, format=fmt, quality=83 if index % 4 < 2 else 52)
        encoded.seek(0)
        with Image.open(encoded) as check:
            check.load()
            assert check.size == size and check.format == fmt
        yield dict(mime='image/'+fmt.lower(), data=b64encode(encoded.getvalue()).decode('ascii'))


if __name__ == '__main__':
    print(json.dumps(list(samples())))
