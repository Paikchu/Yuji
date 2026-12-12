"""Import modules from a host-verified Yuji wheel without unpacking it."""

import importlib.util
import io
import sys
import zipfile

_ROOTS = frozenset(("pypdf", "qrcode", "charset_normalizer"))


class _Wheel:
    def __init__(self, root, data):
        self.archive = zipfile.ZipFile(io.BytesIO(data))
        self.modules = {}
        for path in self.archive.namelist():
            if not path.startswith(root + "/") or not path.endswith(".py"):
                continue
            parts = path[:-3].split("/")
            if not all(part.isidentifier() for part in parts):
                raise ImportError("Invalid package member")
            package = parts[-1] == "__init__"
            name = ".".join(parts[:-1] if package else parts)
            if name in self.modules:
                raise ImportError("Duplicate package member")
            self.modules[name] = (path, package)
        if root not in self.modules:
            raise ImportError("Missing package root")

    def find_spec(self, fullname, path=None, target=None):
        if fullname not in self.modules:
            return None
        member, package = self.modules[fullname]
        return importlib.util.spec_from_loader(
            fullname, self, origin="yuji-wheel:" + member, is_package=package
        )

    def create_module(self, spec):
        return None

    def exec_module(self, module):
        member, _ = self.modules[module.__name__]
        module.__file__ = module.__spec__.origin
        code = compile(self.archive.read(member), module.__file__, "exec", dont_inherit=True)
        exec(code, module.__dict__)


def mount(name, data):
    """Expose only the requested package's Python sources for this process."""
    if name not in _ROOTS or not isinstance(data, bytes):
        raise ImportError("Unknown Yuji package")
    sys.meta_path.append(_Wheel(name, data))
