"""Read-only projection. A generation is a precondition, never a grant."""
import hashlib
import json
import re


def identity(meta):
    return tuple(meta.get(key) for key in ('id', 'cwd', 'draftAccountIdentity', 'provider', 'auth', 'owner'))


def describe(meta, scope, generation):
    access = meta.get('access') or {}
    connected = meta.get('connected') is True
    readable = all(meta.get(key) is not False for key in ('readable', 'available')) and access.get('readable') is not False
    bound = bool(readable and meta.get('cwd') and meta.get('provider') and
                 re.fullmatch('[0-9a-f]{64}', meta.get('draftAccountIdentity') or '') and
                 access.get('source') == 'desktop' and not any(meta.get(key) for key in
                 ('temporary', 'archived', 'sideChat', 'attachedParent', 'attachedParentId', 'parentId',
                  'orphanedSideChat', 'loadingHistory', 'connecting', 'activating', 'preview')))
    active = meta.get('status') in ('active', 'running', 'inProgress')
    busy = (meta.get('status') not in ('idle', 'notLoaded') or meta.get('requests') != [] or
            any(meta.get(key) for key in ('queue', 'queued', 'running', 'notFullyIdle')) or
            meta.get('connectionState') in ('active', 'awaiting') or
            any(r.get('status') in ('pending', 'queued', 'unknown', 'sending') for r in meta.get('submissions') or []))
    writable = bound and connected and access.get('runtime') == 'desktop' and access.get('readOnly') is False
    attach = (bound and not busy and meta.get('connected') is False and access.get('runtime') in (None, 'desktop')
              and access.get('canReconnect') is True)
    epoch = hashlib.sha256(json.dumps([scope, generation, identity(meta)], sort_keys=True).encode()).hexdigest()
    return dict(read=readable, attach=attach, send=writable and access.get('canSend') is True and not busy,
                approve=writable and access.get('canApprove') is True and bool(meta.get('requests')),
                stop=writable and active and access.get('canInterrupt') is True,
                reason='unverified' if not bound else 'busy' if busy else 'connected' if connected else
                'detached' if attach else 'unavailable', epoch=epoch)
