# Local usage log, sourced by the shell scripts here. Off unless its folder exists:
#   mkdir -p ~/.local/state/skill-events
# Then each run adds one JSON line (operation, ok, milliseconds, counts, error class, and whether an agent or a person ran it) to
# <folder>/$SKILL_NAME.jsonl. Never paths, ids, queries or anything from a photo. Nothing is sent
# anywhere, and a failure to log never fails the script.
SKILL_NAME=${SKILL_NAME:-apple-photos}
_ev_dir=${SKILL_EVENTS_DIR:-$HOME/.local/state/skill-events}
_ev_ms() { perl -MTime::HiRes=time -e 'printf "%d", time*1000' 2>/dev/null || echo 0; }
event_start() { _ev_op=$1; [ -d "$_ev_dir" ] && _ev_t0=$(_ev_ms) || _ev_t0=; }
event_end() {  # event_end true|false [ERROR_CLASS] [EXTRA_JSON_FIELDS]
  [ -n "${_ev_t0:-}" ] || return 0
  printf '{"at":"%s","skill":"%s","op":"%s","ok":%s,"ms":%s,"by":"%s"%s%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$SKILL_NAME" "$_ev_op" "$1" "$(($(_ev_ms) - _ev_t0))" "$([ -n "${CLAUDECODE:-}" ] && echo agent || echo person)" "${2:+,\"error\":\"$2\"}" "${3:+,$3}" \
    2>/dev/null >> "$_ev_dir/$SKILL_NAME.jsonl" || true
}
