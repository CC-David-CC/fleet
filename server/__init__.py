"""Fleet team projects and package scans use authenticated WebOS Files commands."""
import re
from uuid import UUID

from webos_storage.policy import Denied, exact, parts
from webos_storage.team_projects import TEAM_FIELDS, dispatch_project


FILE_BINDING = ('business', 'path', 'revision')
SCAN_FIELDS = {
    'scan-options': FILE_BINDING,
    'scan-assign': (*FILE_BINDING, 'depot', 'stop', 'barcode', 'scanner', 'minutes', 'previous'),
    'scan-revoke': (*FILE_BINDING, 'assignment'),
    'scan-record': ('business', 'assignment', 'requestId', 'barcode'),
}


def identifier(value):
    if isinstance(value, str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected an immutable identifier')


def dispatch(store, principal, request):
    resource = request.get('resource')
    operation = request.get('operation')
    if resource == 'fleet-loading-scan':
        if operation != 'scan-record':
            raise Denied('Expected a loading scan')
    elif resource != 'fleet' or not isinstance(operation, str) or operation == 'scan-record':
        raise Denied('Expected a Fleet command')
    if operation in TEAM_FIELDS:
        return dispatch_project(store, principal, request, app='fleet')
    if operation not in SCAN_FIELDS:
        raise Denied('Unknown Fleet command')
    exact(request, ['resource', 'operation', *SCAN_FIELDS[operation]])
    business = identifier(request['business'])
    assignment = identifier(request['assignment']) if 'assignment' in request else None
    barcode = request.get('barcode')
    if 'barcode' in request and (not isinstance(barcode, str) or not re.fullmatch(r'[A-Za-z0-9._:-]{1,96}', barcode)):
        raise Denied('Expected a package barcode')
    if operation == 'scan-record':
        request_id = identifier(request['requestId'])
        with store.tree(principal) as db:
            return db.execute('SELECT webos_fleet.loading_scan(%s,%s,%s,%s)',
                              (business, assignment, request_id, barcode)).fetchone()[0]

    path = list(parts(request['path']))
    revision = request['revision']
    if not isinstance(revision, str) or not re.fullmatch(r'[0-9a-f-]{36}\.[1-9][0-9]{0,18}', revision):
        raise Denied('Expected a saved Fleet revision')
    binding = (business, path, revision)
    if operation == 'scan-options':
        with store.tree(principal) as db:
            return db.execute('SELECT webos_fleet.scan_options(%s,%s,%s)', binding).fetchone()[0]
    if operation == 'scan-revoke':
        with store.tree(principal) as db:
            db.execute('SELECT webos_fleet.revoke_scanner(%s,%s,%s,%s)', (*binding, assignment))
        return {'revoked': True}

    depot, stop, scanner, minutes, previous = (request[k] for k in ('depot','stop','scanner','minutes','previous'))
    if not isinstance(depot, str) or len(depot) > 1024 or not isinstance(stop, list) or len(stop) != 4 or any(
        not isinstance(part, str) or not 1 <= len(part) <= 1024 for part in stop
    ) or (stop[0], stop[2]) != ('assignments', 'deliveryStops'):
        raise Denied('Expected a saved delivery stop')
    if not isinstance(scanner, str) or not scanner.startswith('user:'):
        raise Denied('Expected a scanner WebOS account ID')
    identifier(scanner[5:])
    if previous is not None:
        identifier(previous)
    if type(minutes) is not int or not 1 <= minutes <= 1440:
        raise Denied('Expect one to 1440 minutes of access')
    with store.tree(principal) as db:
        granted, = db.execute('SELECT webos_fleet.assign_scanner(%s,%s,%s,%s,%s,%s,%s,%s,%s)',
                              (*binding, depot, stop, barcode, scanner, minutes, previous)).fetchone()
        return {'assignment': str(granted)}
