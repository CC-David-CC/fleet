"""Exercise scanner assignments as the non-owner Files runtime on an isolated clone."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, fixture, *, catalog=False, registered=False):
    release_restore = registered and database == 'webos_qa_lantern_financing_verified01'
    if database not in ('webos_qa_fleet_scanner02', 'webos_qa_fleet_catalog01') and not release_restore:
        raise ValueError('Isolated scanner rehearsal database required')
    checks = []
    with psycopg.connect(dbname=database) as db:
        execute = db.execute
        execute("SET LOCAL statement_timeout='45s'")
        epochs = execute('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()

        def account(preview=False):
            who = 'user:' + str(uuid4())
            sid = str(uuid4())
            x, y = [secrets.token_urlsafe(32) for _ in range(2)]
            execute('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                    (who, 'qascanner'+uuid4().hex[:12], 'unusable'))
            execute('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                    (secrets.token_urlsafe(32),sid,who,int(time.time())+900,x,y))
            if not registered:
                execute('INSERT INTO webos_teams.enrolled VALUES(%s)',(who,))
                if preview:
                    execute("INSERT INTO webos_files.app_preview VALUES('fleet',%s)",(who,))
            return who, sid, x, y, *epochs

        @contextmanager
        def session(identity):
            with db.transaction():
                execute('SET LOCAL ROLE webos_live_files')
                assert execute('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for k,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    execute('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
                if execute('SELECT webos_files.open_home()').fetchone()==('pending',):
                    execute("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                execute('RESET ROLE')

        def check(label, value):
            assert value, label
            checks.append(label)

        def rejected(label, state, action):
            try:
                with db.transaction():
                    action()
            except psycopg.Error as error:
                assert error.sqlstate == state, (label,error.sqlstate,str(error))
            else:
                raise AssertionError(label)
            checks.append(label)

        manager, scanner, alternate, outsider = account(True), account(), account(), account(True)
        if registered:
            with session(manager):
                check('The dispatcher has no inherited eligibility before release',
                      not execute("SELECT webos_files.preview_available('fleet')").fetchone()[0])
            for device in (scanner, alternate):
                execute('INSERT INTO webos_files.command_only_account VALUES(%s)', (device[0],))
            execute("INSERT INTO webos_files.released_app VALUES ('fleet')")
            execute('INSERT INTO webos_teams.registered_access VALUES (true)')
        team, other_team = uuid4(), uuid4()
        filename = ['Dispatch scanner.fleet']
        project = uuid4() if catalog else filename
        prefix = 'catalog_' if catalog else ''
        options_query = f'SELECT webos_fleet.{prefix}scan_options(%s,%s,%s)'
        doc = deepcopy(fixture)
        depot = doc['depot']['id']
        stop = ['assignments','assignment','deliveryStops','honey']
        job = doc['collections']['assignments'][0]
        job['deliveryStops'] = [{'id':'honey','orderRef':'PO-108','destination':'North dock','plannedDate':'2026-12-01','events':[]}]

        def save(prior=None):
            body = json.dumps(doc,ensure_ascii=False).encode()
            if catalog:
                accepted_revision = f'{prior[0]}.{prior[1]}' if prior else None
                item, _, revision, digest, size = execute('SELECT * FROM webos_fleet.save_project(%s,%s,%s,%s)',
                    (project,'Dispatch scanner',accepted_revision,body)).fetchone()
                return item,int(revision.rsplit('.',1)[1]),digest,size
            return execute('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                           (filename,prior[2] if prior else None,body,sha256(body).hexdigest(),
                            f'{prior[0]}.{prior[1]}' if prior else None)).fetchone()

        def assign(barcode, worker=scanner[0], previous=None, business=team, revision=None):
            return execute(f'SELECT webos_fleet.{prefix}assign_scanner(%s,%s,%s,%s,%s,%s,%s,%s,%s)',
                           (business,project,revision or accepted,depot,stop,barcode,worker,30,previous)).fetchone()[0]

        def record(assignment, request, barcode='BOX-108', business=team):
            return execute('SELECT webos_fleet.loading_scan(%s,%s,%s,%s)',
                           (business,assignment,request,barcode)).fetchone()[0]

        with session(manager):
            original = save()
            accepted=f'{original[0]}.{original[1]}'
            if catalog:
                opening = execute('SELECT * FROM webos_fleet.open_project(%s,%s)',(project,accepted)).fetchone()
                check('Catalog opens the generated accepted Fleet project',json.loads(opening[-1])==doc)
                check('Catalog list returns its own project and revision',execute(
                    'SELECT id,revision FROM webos_fleet.list_projects(NULL)').fetchall()==[(project,accepted)])
                rejected('Wrong app import preserves the accepted project','22023',lambda: execute(
                    'SELECT * FROM webos_fleet.save_project(%s,%s,%s,%s)',
                    (project,'Dispatch scanner',accepted,b'{"app":"accounting","version":1}')))
            execute("SELECT webos_teams.create_business(%s,'Honey scanner rehearsal')",(team,))
            execute("SELECT webos_teams.create_business(%s,'Separate scanner rehearsal')",(other_team,))
            execute('SELECT webos_teams.set_worker(%s,%s,true)',(team,scanner[0]))
            execute('SELECT webos_teams.set_worker(%s,%s,true)',(team,alternate[0]))
            rejected('A team outsider cannot be assigned', '42501', lambda: assign('BOX-108',outsider[0]))
            granted=assign('BOX-108')
            stale=assign('BOX-109')
            expiry=assign('BOX-EXPIRED')
            removed=assign('BOX-REVOKED')
            changed=assign('BOX-CHANGED')
            rejected('The same project cannot be assigned from another business','42501',lambda: assign('BOX-112', business=other_team))
            rejected('Concurrent assignment requires the current assignment ID','WF409',lambda: assign('BOX-109',alternate[0]))
            replacement=assign('BOX-109',alternate[0],stale)
            check('Reassigning creates a new scoped assignment',replacement!=stale)
            execute(f'SELECT webos_fleet.{prefix}revoke_scanner(%s,%s,%s,%s)',(team,project,accepted,removed))
        execute("""UPDATE webos_fleet.scanner_assignment SET assigned_at=clock_timestamp()-interval '2 minutes',
            expires_at=clock_timestamp()-interval '1 minute' WHERE id=%s""",(expiry,))
        with session(scanner):
            denied_tables = ('scan_target','scanner_assignment','scan_receipt')
            check('RLS tables grant no direct runtime read or write',all(not execute(
                "SELECT has_table_privilege(current_user,%s,'SELECT,INSERT,UPDATE,DELETE')",('webos_fleet.'+t,)).fetchone()[0] for t in denied_tables))
            check('Scanner has no Fleet editor enrollment',not execute("SELECT webos_files.preview_available('fleet')").fetchone()[0])
            if catalog:
                rejected('Scanner cannot open the private Fleet project','42501',lambda: execute(
                    'SELECT * FROM webos_fleet.open_project(%s,%s)',(project,accepted)))
            else:
                rejected('Scanner cannot open the private Fleet file','WF409',lambda: execute(
                    'SELECT * FROM webos_files.open_generated(%s,%s,%s)',(filename,*original[:2])))
            rejected('Scanner cannot manage assignments','42501',lambda: assign('BOX-111'))
            rejected('Scanner cannot read the project scan register','42501',lambda: execute(
                options_query,(team,project,accepted)))
            rejected('Wrong business is refused','42501',lambda: record(granted,uuid4(),business=other_team))
            rejected('Wrong package is refused','22023',lambda: record(granted,uuid4(),'BOX-OTHER'))
            rejected('Replacement stops the original scanner','42501',lambda: record(stale,uuid4(),'BOX-109'))
            rejected('Expiration is enforced by the server clock','42501',lambda: record(expiry,uuid4(),'BOX-EXPIRED'))
            rejected('An explicit revocation closes the assignment','42501',lambda: record(removed,uuid4(),'BOX-REVOKED'))
            key=uuid4()
            receipt=record(granted,key)
            check('Signed scanner decision returns only its acknowledgement',set(receipt)=={'requestId','recordedAt','assignment'})
            check('Retry returns the same acknowledgement',record(granted,key)==receipt)
            rejected('A second request cannot double scan the package','WF409',lambda: record(granted,uuid4()))
        with session(alternate):
            rejected('Second scanner cannot use the first scanner identity or assignment','42501',lambda: record(granted,uuid4()))
            check('Replacement scanner can scan its assigned package',record(replacement,uuid4(),'BOX-109')['assignment']==str(replacement))
        with session(outsider):
            rejected('An enrolled outsider cannot use a known scanner assignment','42501',lambda: record(granted,uuid4()))
            if catalog:
                rejected('An enrolled outsider cannot open the manager project','WF404',lambda: execute(
                    'SELECT * FROM webos_fleet.open_project(%s,%s)',(project,accepted)))

        with session(manager):
            job['deliveryStops'][0]['destination']='Updated north dock'
            next_revision=save(original)
            rejected('Stale saved file cannot be used to assign a scanner','WF409',lambda: assign('BOX-NEW'))
            if catalog:
                rejected('Stale project save does not overwrite the new revision','WF409',lambda: save(original))
            accepted=f'{next_revision[0]}.{next_revision[1]}'
            rejected('A destination correction cannot authorize a second scan for the same package','WF409',lambda: assign('BOX-108'))
            followup=assign('BOX-NEXT')
            options,=execute(options_query,(team,project,accepted)).fetchone()
            check('Manager sees historical receipts and the new current route',len(
                [row for row in options['assignments'] if row['recordedAt'] and not row['currentStop']])==2)
        with session(scanner):
            rejected('A changed stop invalidates its prior unspent assignments','42501',lambda: record(changed,uuid4(),'BOX-CHANGED'))
        with session(manager):
            job['deliveryStops'][0]['events'].append({'id':'departure','kind':'departed','at':'2026-12-01T14:00:00.000Z','note':'Loaded and departed'})
            departure=save(next_revision)
        with session(scanner):
            rejected('A scanner cannot load a package after departure','WF409',lambda: record(followup,uuid4(),'BOX-NEXT'))
        with session(manager):
            execute('SELECT webos_teams.set_worker(%s,%s,false)',(team,scanner[0]))
            execute('SELECT webos_teams.set_worker(%s,%s,true)',(team,scanner[0]))
        with session(scanner):
            rejected('Renewed membership does not restore a removed command grant','42501',lambda: record(followup,uuid4(),'BOX-NEXT'))
        check('Normalized receipts persist exactly two scanner actors and package labels',execute("""
            SELECT array_agg(t.barcode ORDER BY t.barcode),array_agg(a.scanner ORDER BY t.barcode)
            FROM webos_fleet.scan_receipt r JOIN webos_fleet.scan_target t ON t.id=r.target
                JOIN webos_fleet.scanner_assignment a ON a.id=r.assignment WHERE t.item=%s
            """,(departure[0],)).fetchone()==(['BOX-108','BOX-109'],[scanner[0],alternate[0]]))
        check('Removing team membership permanently retires the old scanner assignments',execute(
            'SELECT revoked_at IS NOT NULL FROM webos_fleet.scanner_assignment WHERE id=%s',(followup,)).fetchone()[0])
        check('Files project bytes remain authoritative for the route after scans',execute("""
            SELECT encode(sha256(webos_files.revision_bytes(%s,%s,%s)),'hex')=%s
            """,(manager[0],*departure[:3])).fetchone()[0])
        if catalog:
            check('No named location or serialized project is stored for the catalog',execute("""
                SELECT NOT EXISTS(SELECT FROM webos_files.location WHERE (subject,id)=(%s,%s))
                   AND NOT EXISTS(SELECT FROM webos_files.revision r LEFT JOIN webos_files.content c USING(digest)
                                  WHERE (r.subject,r.id)=(%s,%s) AND (r.opaque_digest IS NOT NULL OR c.digest IS NOT NULL))
                """,(manager[0],project,manager[0],project)).fetchone()[0])
        execute('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return checks
