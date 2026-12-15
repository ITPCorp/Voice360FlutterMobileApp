// When the Spaces tab shows. Same rule as UCX web (src/spaces/availability.ts):
// the account's own GET /spaces answers 200 (Spaces is on for the account,
// even with no space yet), or GET /spaces/shared lists at least one space
// another company shared with this user. 404 on both = hidden. A network
// error or 5xx keeps the last answer so a blip does not hide the tab.

/// Outcome of one probe: the HTTP status, or null when the request never got
/// an answer (offline, timeout).
typedef Probe = ({int? status, int count});

bool _ok(int? s) => s != null && s >= 200 && s < 300;

bool spacesTabVisible({required Probe own, required Probe shared, required bool previous}) {
  if (_ok(own.status)) return true;
  if (_ok(shared.status) && shared.count > 0) return true;
  final ownOff = own.status == 404;
  final sharedOff = _ok(shared.status) || shared.status == 404;
  if (ownOff && sharedOff) return false;
  return previous;
}
