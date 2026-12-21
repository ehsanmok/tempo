/-
Tempo.Audit: Prints axioms used by every headline theorem across all verified
modules. `scripts/check.sh` parses this output and fails if any theorem depends
on `sorryAx` or any non-standard axiom outside `{propext, Classical.choice,
Quot.sound}`.
-/
import Tempo.Calendar
import Tempo.Duration
import Tempo.Disambiguation
import Tempo.Tzif
import Tempo.Rfc3339
import Tempo.Rfc9557
import Tempo.HttpDate

-- Calendar (Neri-Schneider EAF bijection + ISO weekday + nth weekday)
#print axioms Tempo.Calendar.daysInMonth_eq_spec
#print axioms Tempo.Calendar.ymdToDays_eq_spec
#print axioms Tempo.Calendar.daysToYmd_valid_and_right_inv
#print axioms Tempo.Calendar.daysToYmd_ymdToDays
#print axioms Tempo.Calendar.ymdToDays_injective
#print axioms Tempo.Calendar.weekdayFromDays_bounds
#print axioms Tempo.Calendar.epoch_is_thursday
#print axioms Tempo.Calendar.nthWeekdayOfMonth_weekday

-- Duration & Timestamp normalization
#print axioms Tempo.Duration.normalize_sound
#print axioms Tempo.Duration.fromNanos_eq_spec
#print axioms Tempo.Duration.add_sound
#print axioms Tempo.Duration.sub_sound
#print axioms Tempo.Duration.neg_sound
#print axioms Tempo.Duration.abs_sound
#print axioms Tempo.Duration.secs_subsec_identity
#print axioms Tempo.Duration.lt_iff_toNanos_lt

-- DST civil-to-instant disambiguation
#print axioms Tempo.Disambiguation.resolve_constant_window
#print axioms Tempo.Disambiguation.resolve_fold_spec
#print axioms Tempo.Disambiguation.resolve_gap_spec
#print axioms Tempo.Disambiguation.reject_returns_exact_match

-- RFC 8536 TZif parser safety + binary search + Southern Hemisphere POSIX TZ
#print axioms Tempo.Tzif.parseTzif_valid
#print axioms Tempo.Tzif.bsearch_spec
#print axioms Tempo.Tzif.southern_hemisphere_dst_examples

-- RFC 3339 parser + leap seconds + format-parse round-trip
#print axioms Tempo.Rfc3339.rfc3339_leap_second_examples
#print axioms Tempo.Rfc3339.parseFracAux_bound
#print axioms Tempo.Rfc3339.rfc3339_utc_roundtrip

-- RFC 9557 IXDTF critical flags + Z/offset reconciliation
#print axioms Tempo.Rfc9557.critical_unknown_tag_rejected
#print axioms Tempo.Rfc9557.noncritical_valid_tag_accepted
#print axioms Tempo.Rfc9557.rfc9557_conformance_examples
#print axioms Tempo.Rfc9557.reconcile_offset_iff

-- RFC 9110 HTTP-date & RFC 5322 email-date
#print axioms Tempo.HttpDate.http_and_rfc5322_conformance
#print axioms Tempo.HttpDate.parseMonthAbbrev_format
#print axioms Tempo.HttpDate.formatHttpDate_length
#print axioms Tempo.HttpDate.formatHttpDate_roundtrip_examples
