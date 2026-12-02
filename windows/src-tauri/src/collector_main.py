"""Invoked via python -c by the desktop host, with the collector path in argv[1]."""
import sys

# A regular script launch puts the script directory first instead of the cwd.
replace_cwd = sys.path[:1] == [""]
if replace_cwd:
    sys.path.pop(0)
import os
from importlib.machinery import SourceFileLoader
from importlib.util import cache_from_source
import types

sys.argv = sys.argv[1:]
script = os.path.abspath(sys.argv[0])
if replace_cwd:
    sys.path.insert(0, os.path.dirname(script))

# Only cache the collector in the user's state directory. Dependencies continue
# to use their normal caches, including the stdlib shipped with embedded Python.
prefix, disabled = sys.pycache_prefix, sys.dont_write_bytecode
sys.pycache_prefix = os.path.join(os.environ["TOKEI_WINDOWS_STATE_DIR"], "cache", "pycache")
sys.dont_write_bytecode = False
loader = SourceFileLoader("__main__", script)
try:
    cache_path = cache_from_source(script)
    try:
        with open(cache_path, "rb") as handle:
            checked_hash = handle.read(8)[4:] == (3).to_bytes(4, "little")
    except OSError:
        checked_hash = False
    if checked_hash:
        code = loader.get_code("__main__")
    else:
        import py_compile
        try:
            # Bundled updates can preserve size and second-resolution mtime.
            py_compile.compile(script, cfile=cache_path, doraise=True,
                               invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH)
        except OSError:
            code = loader.source_to_code(loader.get_data(script), script)
        else:
            code = loader.get_code("__main__")
finally:
    sys.pycache_prefix, sys.dont_write_bytecode = prefix, disabled
main = types.ModuleType("__main__")
main.__file__, main.__loader__ = script, loader
sys.modules["__main__"] = main
exec(code, main.__dict__)
