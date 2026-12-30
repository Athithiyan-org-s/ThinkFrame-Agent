"""Require an affirmative JSON boolean before Pydantic's literal comparison."""
from typing import Annotated, Literal

from pydantic import BeforeValidator


def _require_true(value: object) -> bool:
    if value is not True:
        raise ValueError("Explicit confirmation required")
    return True


ExplicitConsent = Annotated[Literal[True], BeforeValidator(_require_true)]
