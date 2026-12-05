"""Fleet team projects and package scans use authenticated WebOS Files commands."""
import base64
from datetime import date
import re
from uuid import UUID

from webos_storage.policy import Denied, exact, parts
from webos_storage.team_projects import TEAM_CATALOG_FIELDS, TEAM_FIELDS, dispatch_project


MAX_PROJECT_BYTES = 128 * 1024 * 1024
PROJECT_FIELDS = {
    'project-list': ('after',),
    'project-open': ('project', 'expectedRevision'),
    'project-save': ('project', 'title', 'expectedRevision', 'data'),
}



FILE_BINDING = ('business', 'path', 'revision')
SCAN_FIELDS = {
    'scan-options': FILE_BINDING,
    'scan-assign': (*FILE_BINDING, 'depot', 'stop', 'barcode', 'scanner', 'minutes', 'previous'),
    'scan-revoke': (*FILE_BINDING, 'assignment'),
    'scan-record': ('business', 'assignment', 'requestId', 'barcode'),
}


DELIVERY_SOURCE = ('business','crm','crmRevision','fleet','fleetRevision')
DELIVERY_FIELDS = {
    'delivery-run-list': (),
    'delivery-run-details': ('run',),
    'delivery-run-options': DELIVERY_SOURCE,
    'delivery-run-plan': ('run',*DELIVERY_SOURCE,'pipeline','deal','depot','assignment','driver','receiver','day','destination','load'),
    'delivery-run-event': ('run','event','kind','note'),
    'delivery-run-receive': ('run',),
    'delivery-run-attach-claim': ('run','project','revision'),
}
DELIVERY_WRITES = DELIVERY_FIELDS.keys() - {'delivery-run-list','delivery-run-details','delivery-run-options'}


def identifier(value):
    if isinstance(value, str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected an immutable identifier')


def project_revision(project, value):
    if not isinstance(value, str) or not re.fullmatch(re.escape(project) + r'\.[1-9][0-9]{0,18}', value):
        raise Denied('Expected the accepted project revision')


def receipt(row):
    item, title, revision, digest, size = row[:5]
    return {'id':str(item), 'title':title, 'acceptedRevision':revision, 'sha256':digest, 'bytes':size}


def project_request(store, principal, request):
    operation = request['operation']
    exact(request, ('resource', 'operation', *PROJECT_FIELDS[operation]))
    if operation == 'project-list':
        after = request['after']
        with store.tree(principal) as db:
            rows = db.execute('SELECT * FROM webos_fleet.list_projects(%s)',
                              (None if after is None else identifier(after),)).fetchall()
        return {'projects':[receipt(row) for row in rows[:64]], 'next':str(rows[63][0]) if len(rows)>64 else None}
    project = identifier(request['project'])
    expected = request['expectedRevision']
    if expected is not None:
        project_revision(project, expected)
    if operation == 'project-open':
        with store.tree(principal) as db:
            row = db.execute('SELECT * FROM webos_fleet.open_project(%s,%s)', (project,expected)).fetchone()
        return {**receipt(row), 'data':base64.b64encode(row[5]).decode('ascii')}

    title, encoded = request['title'], request['data']
    if not isinstance(title,str) or title != title.strip() or not 1 <= len(title) <= 120:
        raise Denied('Expected a Fleet project name')
    if not isinstance(encoded,str) or not 0 < len(encoded) <= 4*((MAX_PROJECT_BYTES+2)//3):
        raise Denied('Expected a bounded Fleet project')
    try:
        data = base64.b64decode(encoded, validate=True)
    except ValueError:
        raise Denied('Invalid Fleet project encoding') from None
    with store.mutation(principal) as db:
        row = db.execute('SELECT * FROM webos_fleet.save_project(%s,%s,%s,%s)',(project,title,expected,data)).fetchone()
    return receipt(row)



def delivery_value(request, field):
    value = request[field]
    if field in ('run','event','business','crm','fleet','project'):
        return UUID(identifier(value))
    if field in ('crmRevision','fleetRevision','revision'):
        source = {'crmRevision':'crm','fleetRevision':'fleet','revision':'project'}[field]
        project_revision(identifier(request[source]),value)
        return value
    if field in ('driver','receiver') and isinstance(value,str) and value.startswith('user:'):
        identifier(value[5:])
        return value
    if field == 'day' and isinstance(value,str) and re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}',value):
        return date.fromisoformat(value)
    if field == 'kind' and value in ('departed','failed','delivered'):
        return value
    if field in ('pipeline','deal','assignment','depot') and isinstance(value,str):
        if re.fullmatch(r'[@A-Za-z0-9_-]{1,128}',value) or (field=='depot' and value==''):
            return value
    if field in ('destination','load','note') and isinstance(value,str):
        minimum = 0 if field=='note' and request.get('kind')=='departed' else 1
        maximum = {'destination':180,'load':600,'note':300}[field]
        if minimum <= len(value.strip()) <= maximum and not re.search(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]',value):
            return value.strip()
    raise Denied('Review the delivery run form')


def delivery_request(store, principal, request):
    if principal.kind != 'registered':
        raise Denied('Sign in for delivery runs')
    operation = request['operation']
    fields = DELIVERY_FIELDS[operation]
    exact(request, ('resource','operation',*fields))
    args = tuple(delivery_value(request,field) for field in fields)
    query = 'SELECT webos_fleet.' + operation.replace('-', '_') + '(' + ','.join('%s' for _ in fields) + ')'
    transaction = store.mutation if operation in DELIVERY_WRITES else store.tree
    with transaction(principal) as db:
        result = db.execute(query,args).fetchone()[0]
    if operation in ('delivery-run-plan','delivery-run-event') and store.on_project_activity:
        store.on_project_activity(principal)
    return result


def dispatch(store, principal, request):
    resource = request.get('resource')
    operation = request.get('operation')
    if resource == 'fleet-loading-scan':
        if operation != 'scan-record':
            raise Denied('Expected a loading scan')
    elif resource != 'fleet' or not isinstance(operation, str) or operation == 'scan-record':
        raise Denied('Expected a Fleet command')
    if operation in PROJECT_FIELDS:
        return project_request(store, principal, request)
    if operation in TEAM_FIELDS or operation in TEAM_CATALOG_FIELDS:
        return dispatch_project(store, principal, request, app='fleet', catalog_projects=True)
    if operation in DELIVERY_FIELDS:
        return delivery_request(store,principal,request)
    if operation not in SCAN_FIELDS:
        raise Denied('Unknown Fleet command')
    catalog = 'project' in request
    fields = tuple('project' if catalog and field == 'path' else field for field in SCAN_FIELDS[operation])
    exact(request, ['resource', 'operation', *fields])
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

    target = identifier(request['project']) if catalog else list(parts(request['path']))
    revision = request['revision']
    if not isinstance(revision, str) or not re.fullmatch(r'[0-9a-f-]{36}\.[1-9][0-9]{0,18}', revision):
        raise Denied('Expected a saved Fleet revision')
    if catalog:
        project_revision(target, revision)
    binding = (business, target, revision)
    if operation == 'scan-options':
        query = ('SELECT webos_fleet.catalog_scan_options(%s,%s,%s)' if catalog else
                 'SELECT webos_fleet.scan_options(%s,%s,%s)')
        with store.tree(principal) as db:
            return db.execute(query, binding).fetchone()[0]
    if operation == 'scan-revoke':
        query = ('SELECT webos_fleet.catalog_revoke_scanner(%s,%s,%s,%s)' if catalog else
                 'SELECT webos_fleet.revoke_scanner(%s,%s,%s,%s)')
        with store.tree(principal) as db:
            db.execute(query, (*binding, assignment))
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
    query = ('SELECT webos_fleet.catalog_assign_scanner(%s,%s,%s,%s,%s,%s,%s,%s,%s)' if catalog else
             'SELECT webos_fleet.assign_scanner(%s,%s,%s,%s,%s,%s,%s,%s,%s)')
    with store.tree(principal) as db:
        granted, = db.execute(query,
                              (*binding, depot, stop, barcode, scanner, minutes, previous)).fetchone()
        return {'assignment': str(granted)}
