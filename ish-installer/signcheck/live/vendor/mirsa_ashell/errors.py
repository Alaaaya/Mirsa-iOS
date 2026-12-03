class BoundaryError(Exception):
    """Operation refused at a security or unimplemented capability boundary."""


class AppleStatusError(BoundaryError):
    """Only numeric Apple status and presence of em. Never retain upstream text."""
    def __init__(self, code, message_present=False):
        super().__init__("Apple authentication rejected")
        self.apple_ec = code
        self.apple_em_present = bool(message_present)


def protocol_error(reason):
    exc = BoundaryError("Malformed or unsupported Apple protocol response")
    exc.safe_reason = reason
    return exc


def apple_numeric_code(value):
    import re
    if type(value) is str and re.fullmatch(r"-?[0-9]{1,10}", value):
        value = int(value)
    return value if type(value) is int and -2147483648 <= value <= 2147483647 else None


def apple_error_from_body(blob, maximum=65536):
    """Bounded offline parse, returns only a numeric error and em-presence bit."""
    import json
    import plistlib
    if not isinstance(blob, bytes) or len(blob) > maximum:
        return None
    for parse in (plistlib.loads, json.loads):
        try:
            value = parse(blob)
        except Exception:
            continue
        if not isinstance(value, dict):
            continue
        response = value.get("Response", value)
        status = response.get("Status", response) if isinstance(response, dict) else {}
        code = apple_numeric_code(status.get("ec")) if isinstance(status, dict) else None
        if code not in (None, 0):
            return AppleStatusError(code, "em" in status)
        errors = value.get("serviceErrors")
        if isinstance(errors, list):
            for item in errors[:32]:
                if not isinstance(item, dict):
                    continue
                code = apple_numeric_code(item.get("code"))
                if code not in (None, 0):
                    return AppleStatusError(code, "message" in item or "em" in item)
    return None
