"""Passive Codex history acquisition and coverage for one live session.

The owner and its control state are never opened or changed by this reader.
Disk and SSH reads run outside the session condition. The caller serializes
expansions for one session, while watch probes remain independent.
"""
from copy import deepcopy
from typing import NamedTuple

from bridge.features.network.retry import ConnectionUnavailable
from . import sync
from .model import condensed_completion, context_usage, items_array, normalize_state, ordered_turns
from .store import SessionStore, StoreUnavailable


def retained_items(state, anchor):
    """Preserve the loaded anchor on appends without charging older hydration."""
    target, occurrence = anchor[:3], anchor[3]
    after = 0
    for turn in ordered_turns(state or {}):
        ordinal = 0
        calls = set()
        for item in items_array(turn.get('items')):
            kind = item.get('type', 'unknown')
            if kind in ('function_call_output', 'custom_tool_call_output') and item.get('call_id') in calls:
                continue
            identifier = item.get('id')
            if kind in ('function_call', 'custom_tool_call'):
                identifier = item.get('call_id', identifier)
                calls.add(identifier)
                kind = 'storedToolEvent'
            if after:
                after += 1
            elif (turn.get('turnId'), identifier, kind) == target:
                # Only the target's ordinal matters. Do not index every
                # unique tool and message in a long turn for this count.
                if ordinal == occurrence:
                    after = 1
                ordinal += 1
    return after


class _Coverage(NamedTuple):
    limit: int
    incomplete: bool
    condensed: bool


def _owner(session, *, snapshot=False):
    # A native append advances sequence without changing the owner. Do not
    # reject it while the store is busy, but never install a former owner's
    # result into a newly attached desktop or account.
    state = session.state or {}
    auth = state.get('auth')
    return (session.control_scope, session.connection_epoch, session.connected, session.owner, session.runtime,
            state.get('cwd'), state.get('modelProvider'), deepcopy(auth) if snapshot else auth)


def _require_owner(session, expected):
    if _owner(session) != expected:
        raise StoreUnavailable('会话来源已变化，请重新读取')


def _live_coverage(session):
    # Caller holds session.condition. Keep only two observations about the
    # ordinary projection. Alternating full native and sync projections would
    # otherwise evict the merged view and normalize long turns on every read.
    # changed() invalidates both. Missing index evidence is never cached.
    coverage = session.sync_coverage
    if coverage is None or coverage.limit != session.timeline_limit:
        live = session.timeline_view(True)
        incomplete = not live.get('historyComplete') or any(
            turn.get('itemsComplete') is False for turn in live.get('turns', ()))
        condensed = bool(live.get('id') == session.id and live.get('provider') and live.get('cwd')
                         and any(condensed_completion(t) for t in live['turns'][-40:]))
        coverage = session.sync_coverage = _Coverage(session.timeline_limit, incomplete, condensed)
    return coverage


def _recent_revision(store, session, owner):
    with session.condition:
        live_usage = context_usage(session.state or {})
        needs_usage = session.connected and (live_usage is None or live_usage['cached'])
        since = session.context_usage_revision
    if not needs_usage:
        return store.history_revision(session.id)
    # Read the saved counter in the same request as the rollout revision.
    # A complete owner timeline need not import message bodies to show it.
    status = store.history_status(session.id, include_usage=True, known_revision=since)
    usage = context_usage({'latestTokenUsageInfo': status.get('tokenUsage'), 'tokenUsageFromHistory': True})
    with session.condition:
        _require_owner(session, owner)
        session.context_usage_revision = status['revision']
        if usage is not None and session.recorded_context_usage != usage:
            session.recorded_context_usage = usage
            session.changed()
    return status['revision']


def _completed_process(store, session, revision, owner):
    # A hosted turn/completed snapshot can omit everything except the
    # inputs and final. Only the local current native index may supplement
    # this conversation view. Never expand the bounded owner IPC state.
    with session.condition:
        _require_owner(session, owner)
        if not session.connected or not isinstance(store, SessionStore):
            return
        scope = (session.connection_epoch, session.owner, revision)
        previous = session.sync_process_evidence
        if previous and previous[0] == scope and revision is not None:
            return
        needed = revision is not None and _live_coverage(session).condensed
    indexed = None
    if needed:
        try:
            saved = store.indexed_process_tail(session.id)
            if saved and saved['turns'] and store.history_revision(session.id) == revision:
                indexed = normalize_state(saved, False, image_cache=session.tool_image_cache, process_bodies=False)
        except (OSError, ValueError, TypeError, KeyError, StoreUnavailable):
            pass
    with session.condition:
        _require_owner(session, owner)
        # Never use the last successful read after evidence disappears.
        session.sync_process_evidence = (scope, indexed) if indexed else None
        if indexed or previous:
            session.changed()


def _extent(saved):
    turns = ordered_turns(saved or {})
    return len(turns), sum(len(items_array(turn.get('items'))) for turn in turns)


def _record_coverage(session, saved, turn_limit, item_limit):
    # Remember coverage, not the speculative query size. A live tail may
    # stay disjoint even as its metadata keeps changing.
    turns, items = _extent(saved)
    session.sync_history_turn_limit = max(session.sync_history_turn_limit, min(turn_limit, turns))
    session.sync_history_item_limit = max(session.sync_history_item_limit, min(item_limit, items))
    return turns, items


def _needs_expansion(session, revision, mode, options):
    view = session.timeline_view(True, sync_history=True)
    partial_head = bool(view.get('turns') and view['turns'][0].get('itemsComplete') is False)
    if view.get('historyComplete') and not partial_head:
        return False
    session.sync_timeline.update(view, conversation=True)
    session.sync_timeline.meta['syncPartialHead'] = partial_head
    if mode == 'recent' and session.history_state and session.history_state.get('savedHistoryPartial'):
        return False
    if not sync.needs_older(session.sync_timeline, mode, options):
        return False
    # A gap in the live view does not imply older rows exist on disk.
    # Keep the gap visible without expanding an exhausted index.
    if (session.sync_history_revision == revision and session.saved_view and session.saved_view['historyComplete']
            and (not partial_head or (session.history_state.get('turnsPagination') or {}).get('hasLoadedOldest'))):
        return False
    return True


def read(store, session, mode, options):
    """Ensure the existing passive projection covers the requested interval."""
    with session.condition:
        owner = _owner(session, snapshot=True)
        refresh = not session.connected and (not session.history_state or mode in ('watch', 'recent'))
        turn_limit = max(session.history_limit, session.sync_history_turn_limit)
        item_limit = max(session.timeline_limit, session.sync_history_item_limit)
        revision = session.sync_history_revision
        verify_process = session.connected and session.sync_process_evidence is not None and mode != 'watch'
    if mode in ('watch', 'recent') or refresh or verify_process or (mode == 'range' and session.connected):
        try:
            revision = _recent_revision(store, session, owner) if mode == 'recent' else store.history_revision(session.id)
        except FileNotFoundError:
            # A newly opened native session can be visible to its owner
            # before its first rollout file is present.
            if refresh and not session.history_state:
                return revision
            if session.connected:
                revision = None
        except (OSError, ConnectionUnavailable, StoreUnavailable):
            if refresh and not session.history_state and mode != 'watch':
                raise
            if session.connected:
                revision = None
        if mode == 'recent' or verify_process:
            _completed_process(store, session, revision, owner)
        with session.condition:
            _require_owner(session, owner)
            refresh = refresh and (session.history_state is None or session.sync_history_revision != revision)
            if mode != 'watch' and session.connected and session.sync_history_revision != revision:
                refresh = _live_coverage(session).incomplete
    if mode == 'watch':
        return revision
    covered_turns = covered_items = -1
    while True:
        if refresh:
            try:
                saved = store.history(session.id, turn_limit=turn_limit, item_limit=item_limit)
            except (FileNotFoundError, ConnectionUnavailable, StoreUnavailable):
                with session.condition:
                    _require_owner(session, owner)
                    if not session.connected:
                        raise
                break
            with session.condition:
                _require_owner(session, owner)
                session.sync_history_revision = revision
                if session.history_state != saved:
                    session.set_history(saved)
                turns, items = _record_coverage(session, saved, turn_limit, item_limit)
                # A title or clock change can make the objects unequal while
                # the loaded interval stays exactly the same. Only a larger
                # interval can justify another speculative expansion.
                if turns <= covered_turns and items <= covered_items:
                    break
                covered_turns = max(covered_turns, turns)
                covered_items = max(covered_items, items)
        with session.condition:
            _require_owner(session, owner)
            if not _needs_expansion(session, revision, mode, options):
                break
            if covered_turns < 0:
                # This request began with an existing projection. Compare
                # the first larger fetch to what was already visible.
                covered_turns, covered_items = _extent(session.history_state)
            # Even a source that appends one item per fetch cannot push the
            # next doubled SQLite LIMIT plus its lookahead past signed int64.
            if max(turn_limit, item_limit) >= 1 << 62:
                break
            # A single turn may contain thousands of process rows before
            # the answer. Grow geometrically until the interval is covered.
            turn_limit += max(20, turn_limit)
            item_limit += max(100, item_limit)
            refresh = True
    return revision
