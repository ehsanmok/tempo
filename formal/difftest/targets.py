"""Difftest target table mapping each target name to its Mojo driver and Lean model."""

TARGETS = {
    "calendar_ymd": {
        "driver": "dt_calendar",
        "lean": "Tempo/Calendar.lean",
        "mojo": ["tempo/_calendar.mojo"],
        "default_cases": 400,
    },
    "duration_arith": {
        "driver": "dt_duration",
        "lean": "Tempo/Duration.lean",
        "mojo": ["tempo/duration.mojo"],
        "default_cases": 400,
    },
    "rfc3339_parse": {
        "driver": "dt_codec",
        "lean": "Tempo/Rfc3339.lean",
        "mojo": ["tempo/_codec.mojo"],
        "default_cases": 400,
    },
    "rfc3339_format": {
        "driver": "dt_codec",
        "lean": "Tempo/Rfc3339.lean",
        "mojo": ["tempo/_codec.mojo"],
        "default_cases": 300,
    },
    "rfc9557_parse": {
        "driver": "dt_timezone",
        "lean": "Tempo/Rfc9557.lean",
        "mojo": ["tempo/timezone.mojo", "tempo/_codec.mojo"],
        "default_cases": 400,
    },
    "http_date_parse": {
        "driver": "dt_codec",
        "lean": "Tempo/HttpDate.lean",
        "mojo": ["tempo/_codec.mojo"],
        "default_cases": 350,
    },
    "rfc5322_parse": {
        "driver": "dt_codec",
        "lean": "Tempo/HttpDate.lean",
        "mojo": ["tempo/_codec.mojo"],
        "default_cases": 350,
    },
    "tzif_parse_resolve": {
        "driver": "dt_tzif",
        "lean": "Tempo/Tzif.lean",
        "mojo": ["tempo/tzif.mojo"],
        "default_cases": 350,
    },
    "disambiguation": {
        "driver": "dt_timezone",
        "lean": "Tempo/Disambiguation.lean",
        "mojo": ["tempo/timezone.mojo", "tempo/tzif.mojo"],
        "default_cases": 400,
    },
}
