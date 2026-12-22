"""Closed host selection. Merely reporting capabilities never opens a desktop."""
from dataclasses import dataclass, asdict
import platform


@dataclass(frozen=True)
class Capabilities:
    protocol: int = 0
    watch: bool = False
    pointer: bool = False
    resize: bool = False
    reason: str = 'hostUnsupported'

    def wire(self):
        return asdict(self)


class Unavailable:
    capabilities = Capabilities()


def window_host(system=None):
    # Never load Linux compositor, encoder, device or input modules on an
    # unsupported host. Missing optional components must not prevent chat.
    if (system or platform.system()) == 'Linux':
        try:
            from .linux.window_stream import LinuxWindowHost
        except (ImportError, OSError):
            host = Unavailable()
            host.capabilities = Capabilities(reason='hostUnavailable')
            return host
        return LinuxWindowHost()
    return Unavailable()
