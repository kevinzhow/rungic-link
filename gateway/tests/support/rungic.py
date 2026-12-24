# SPDX-License-Identifier: MIT
"""Rungic's own components some tests run against (the platform this gateway serves on a Rungic phone):
RUNGIC_SRC=<a Rungic checkout>. Without it those tests are skipped; CI checks Rungic out."""
import os
from pathlib import Path

import pytest


def source():
    value = os.environ.get('RUNGIC_SRC')
    return Path(value) if value and Path(value).is_dir() else None


def file(relative):
    """RUNGIC_SRC/relative, or skip the test."""
    root = source()
    if root is None or not (root / relative).exists():
        pytest.skip(f'needs a Rungic checkout in RUNGIC_SRC ({relative})')
    return root / relative


needs = pytest.mark.skipif(source() is None, reason='needs a Rungic checkout in RUNGIC_SRC')
