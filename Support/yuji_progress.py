"""Report completed work from a Yuji file task to the host application."""

import os as _os

__all__ = ["progress", "track"]
_last = 0


def progress(done: int, total: int) -> None:
    """Call after completing units of work, e.g. progress(rows_written, row_count)."""
    global _last
    if type(done) is not int or type(total) is not int or not 0 < done <= total:
        return
    # One process handles one file. Updating the reserved header leaves the result cursor intact.
    value = max(1, done * 1000 // total)
    if value > _last:
        _os.pwrite(1, value.to_bytes(4, "big"), 0)
        _last = value


def track(items):
    """Yield items, counting each completed iteration even if its output is filtered out."""
    try:
        total = len(items)
    except TypeError:
        yield from items
        progress(1, 1)
        return
    for done, item in enumerate(items, 1):
        yield item
        progress(done, total)
