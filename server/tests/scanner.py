"""Exercise scanner assignments as the non-owner Files runtime on an isolated clone."""
from base64 import b64encode
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, fixture, *, catalog=False, registered=False, retirement=False, migrations=()):
    retirement_restore=database in ('webos_qa_retired_cap_table_package01','webos_qa_retired_fleet_package01')
    release_restore = registered and (retirement_restore or database == 'webos_qa_lantern_financing_verified01')
    if database not in ('webos_qa_fleet_scanner02', 'webos_qa_fleet_catalog01') and not release_restore:
        raise ValueError('Isolated scanner rehearsal database required')
    if (retirement and not (retirement_restore and registered)) or (migrations and not retirement):
        raise ValueError('Use the isolated retirement restore for cleanup')
    checks = []
    with psycopg.connect(dbname=database) as db:
        execute = db.execute
        execute("SET LOCAL statement_timeout='45s'")
        if migrations:
            execute('SET LOCAL ROLE webos_live_migrator')
            for migration in migrations:
                execute(migration)
            execute('RESET ROLE')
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
        def session(identity, ready=True):
            with db.transaction():
                execute('SET LOCAL ROLE webos_live_files')
                assert execute('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for k,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    execute('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
                if ready and execute('SELECT webos_files.open_home()').fetchone()==('pending',):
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
            if not execute("SELECT 1 FROM webos_files.released_app WHERE app='fleet'").fetchone():
                with session(manager):
                    check('The dispatcher has no inherited eligibility before release',
                          not execute("SELECT webos_files.preview_available('fleet')").fetchone()[0])
            for device in (scanner, alternate):
                execute('INSERT INTO webos_files.command_only_account VALUES(%s)', (device[0],))
            execute("INSERT INTO webos_files.released_app VALUES ('fleet') ON CONFLICT DO NOTHING")
            execute('INSERT INTO webos_teams.registered_access VALUES (true) ON CONFLICT DO NOTHING')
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
        if retirement:
            job['deliveryStops'].append(dict(id='next',orderRef='PO-109',destination='South dock',plannedDate='2026-12-01',events=[]))

        def save(prior=None, *, document=doc, target=project, title='Dispatch scanner'):
            body = json.dumps(document,ensure_ascii=False).encode()
            if catalog:
                accepted_revision = f'{prior[0]}.{prior[1]}' if prior else None
                item, _, revision, digest, size = execute('SELECT * FROM webos_fleet.save_project(%s,%s,%s,%s)',
                    (target,title,accepted_revision,body)).fetchone()
                return item,int(revision.rsplit('.',1)[1]),digest,size
            return execute('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                           (target,prior[2] if prior else None,body,sha256(body).hexdigest(),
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
            if retirement:
                last_assignment,=execute(f'SELECT webos_fleet.{prefix}assign_scanner(%s,%s,%s,%s,%s,%s,%s,30,NULL)',
                    (team,project,accepted,depot,[*stop[:-1],'next'],'BOX-PENDING',alternate[0])).fetchone()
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
            replacement_key=uuid4()
            replacement_receipt=record(replacement,replacement_key,'BOX-109')
            check('Replacement scanner can scan its assigned package',replacement_receipt['assignment']==str(replacement))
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
            if retirement:
                original_payload=b'Fictional dispatcher loading slip '+uuid4().hex.encode()
                original_path='files/loading/loading-slip.txt'
                doc['files'][original_path]=b64encode(original_payload).decode()
                doc['collections']['vehicles'][0]['attachments']=[dict(path=original_path,name='loading-slip.txt',size=len(original_payload))]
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
        if retirement:
            driver=account(True)
            private_note=('Fictional unused draft '+uuid4().hex).encode()
            draft_doc=deepcopy(doc)
            vehicle=draft_doc['collections']['vehicles'][0]
            draft_path='files/private/unused-note.txt'
            vehicle['attachments'].append(dict(path=draft_path,name='unused-note.txt',size=len(private_note)))
            draft_doc['files'][draft_path]=b64encode(private_note).decode()
            tag='draft-contact-'+uuid4().hex
            draft_doc['collections']['contacts'].append(dict(draft_doc['collections']['contacts'][0],id=tag))
            with session(manager):
                draft=save(departure,document=draft_doc)
                private=deepcopy(fixture)
                private['files'][draft_path]=b64encode(private_note).decode()
                private['collections']['vehicles'][0]['attachments']=[dict(path=draft_path,name='unused-note.txt',size=len(private_note))]
                private_item=save(document=private,target=uuid4() if catalog else ['Private fleet notes.fleet'],title='Private fleet notes')[0]
                events=job['deliveryStops'][0]['events']
                events.append(dict(id='failed-first',kind='failed',at='2026-12-01T15:00:00.000Z',note='Dock closed'))
                failed=save(draft)
                events.extend((dict(id='left-again',kind='departed',at='2026-12-01T16:00:00.000Z',note='Second attempt'),
                               dict(id='delivered',kind='delivered',at='2026-12-01T17:00:00.000Z',note='Signed slip PO-108')))
                delivered=save(failed)
                if catalog:
                    execute('SELECT webos_teams.set_worker(%s,%s,true)',(team,driver[0]))
                    team_project,=execute("SELECT webos_teams.share_app_document('fleet',%s,%s,%s,%s,'read')",
                        (team,project,f'{delivered[0]}.{delivered[1]}',driver[0])).fetchone()
                rejected('The Files role cannot directly call Fleet cleanup','42501',lambda:execute(
                    'SELECT webos_fleet.purge_private_project(%s,%s)',(manager[0],delivered[0])))

            # Check the existing subject-keyed helper used by the other apps.
            execute('CREATE TEMP TABLE qa_subject_period(subject text,item uuid,since bigint,until bigint)')
            execute('INSERT INTO qa_subject_period VALUES (%s,%s,1,2),(%s,%s,2,3),(%s,%s,3,NULL),(%s,%s,1,NULL)',
                (manager[0],delivered[0],manager[0],delivered[0],manager[0],delivered[0],manager[0],private_item))
            execute("SELECT webos_files.prune_temporal_periods('qa_subject_period',%s,%s,ARRAY[1,3]::bigint[])",
                    (manager[0],delivered[0]))
            check('The existing subject-keyed helper compacts only its requested item',execute(
                'SELECT item,since,until FROM qa_subject_period WHERE item=%s ORDER BY since',
                (delivered[0],)).fetchall()==[(delivered[0],1,3),(delivered[0],3,None)] and execute(
                'SELECT item,since,until FROM qa_subject_period WHERE item=%s',(private_item,)).fetchall()==[(private_item,1,None)])

            expected={row[1]:execute('SELECT webos_files.revision_bytes(%s,%s,%s)',
                (manager[0],*row[:2])).fetchone()[0] for row in (original,departure,failed,delivered)}
            charge=str(uuid4())
            execute('SELECT webos_credit.finish_signup(%s)',(manager[0],))
            execute("SELECT webos_ledger.reserve_charge(%s,%s,9801,'Synthetic prior service')",(charge,manager[0]))
            execute("SELECT webos_ledger.finish_charge(%s,%s,'posted')",(charge,manager[0]))
            due,=execute('UPDATE webos_credit.account_lifetime SET paid_through='
                         'floor(extract(epoch FROM clock_timestamp()))-60 WHERE subject=%s RETURNING paid_through',
                         (manager[0],)).fetchone()

            def maintenance(statement,*args):
                with db.transaction():
                    execute('SET LOCAL ROLE webos_live_renewal')
                    assert execute('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                    result,=execute(statement,args).fetchone()
                    execute('RESET ROLE')
                    return result

            check('Dispatcher expires through the restricted renewal worker',maintenance(
                'SELECT webos_credit.process_due(%s,%s)',manager[0],due)=='retiring')
            with session(alternate):
                rejected('Retirement immediately prevents an otherwise ready scan from being accepted','42501',
                         lambda:record(last_assignment,uuid4(),'BOX-PENDING'))
            sweep='SELECT webos_credit.purge_retired_files(%s)'
            result=maintenance(sweep,manager[0])
            check('Cleanup removes the private project and keeps the dispatch without deferral',
                  (result['removed'],result['preserved'],result['deferred'])==(1,1,0))
            check('Only original scanner and recorded dispatch editions survive',execute(
                'SELECT ordinal FROM webos_files.revision WHERE subject=%s ORDER BY ordinal',
                (manager[0],)).fetchall()==[(n,) for n in sorted(expected)])
            for ordinal,raw in expected.items():
                assert execute('SELECT webos_files.revision_bytes(%s,%s,%s)',
                    (manager[0],delivered[0],ordinal)).fetchone()==(raw,)
            checks.append('Departure, failure, retry and loading slip retain exact accepted export bytes')
            check('Private Fleet data loses its file, normalized identity and attachment bytes',not execute('''
                SELECT 1 FROM webos_files.item WHERE (subject,id)=(%s,%s)
                UNION ALL SELECT 1 FROM webos_fleet.fact_key WHERE home=%s AND identity=ARRAY['contacts',%s]
                UNION ALL SELECT 1 FROM webos_files.content WHERE digest=%s''',
                (manager[0],private_item,manager[0],tag,sha256(private_note).hexdigest())).fetchone())
            check('The store keeps only the two signed scanner assignments for the dispatch',execute('''
                SELECT count(*) FROM webos_fleet.scanner_assignment a JOIN webos_fleet.scan_target t ON t.id=a.target
                WHERE (t.home,t.item)=(%s,%s)''',(manager[0],delivered[0])).fetchone()==(2,))
            check('Retry cleanup does not delete any additional bytes',maintenance(sweep,manager[0])['content']==0)
            with session(alternate):
                check('The authorized scanner recovers only the exact accepted acknowledgement after expiry',
                      record(replacement,replacement_key,'BOX-109')==replacement_receipt)
                rejected('A different request ID cannot reopen or duplicate the scan','WF409',
                         lambda:record(replacement,uuid4(),'BOX-109'))
                rejected('A scanner cannot create a new scan for a retired dispatcher','42501',
                         lambda:record(last_assignment,uuid4(),'BOX-PENDING'))
            with db.transaction(force_rollback=True):
                execute("UPDATE webos_fleet.scanner_assignment SET assigned_at=clock_timestamp()-interval '2 minutes', "
                        "expires_at=clock_timestamp()-interval '1 minute' WHERE id=%s",(replacement,))
                with session(alternate):
                    rejected('An expired scanner cannot recover the acknowledgement','42501',
                             lambda:record(replacement,replacement_key,'BOX-109'))
            with session(scanner):
                rejected('A deleted grant cannot reopen its original acknowledgement','42501',lambda:record(granted,key))
            with session(outsider):
                rejected('An unrelated account cannot recover a signed scanner acknowledgement','42501',
                         lambda:record(replacement,replacement_key,'BOX-109'))
            with session(manager,ready=False):
                operation='SELECT * FROM webos_fleet.open_project(%s,%s)' if catalog else 'SELECT * FROM webos_files.file_info(%s)'
                args=(project,None) if catalog else (filename,)
                rejected('The retired dispatcher session cannot reopen the project','42501',lambda:execute(operation,args))
            execute("DELETE FROM webos_teams.project_grant WHERE (business,subject,command)=(%s,%s,'fleet.record-loading-scan')",
                    (team,alternate[0]))
            with session(alternate):
                rejected('Revocation stops future acknowledgement recovery','42501',
                         lambda:record(replacement,replacement_key,'BOX-109'))
            if catalog:
                with session(driver):
                    copied,=execute("SELECT webos_teams.take_app_document('fleet',%s,%s,%s,%s)",
                        (team,team_project,'Received dispatch',uuid4())).fetchone()
                    check('The explicitly shared driver project reopens at the exact accepted bytes',execute(
                        'SELECT body FROM webos_fleet.open_project(%s,NULL)',(copied,)).fetchone()==(expected[delivered[1]],))
                execute('DELETE FROM webos_teams.member WHERE (business,subject)=(%s,%s)',(team,driver[0]))
                with session(driver):
                    rejected('Removing team membership stops another archived driver copy','42501',lambda:execute(
                        "SELECT webos_teams.take_app_document('fleet',%s,%s,%s,%s)",
                        (team,team_project,'Denied dispatch',uuid4())))
                    check('The driver retains their previously accepted private copy',execute(
                        'SELECT body FROM webos_fleet.open_project(%s,NULL)',(copied,)).fetchone()==(expected[delivered[1]],))
            else:
                check('Scanner-only access did not create a shared project archive',not execute(
                    'SELECT FROM webos_teams.retired_project WHERE business=%s',(team,)).fetchone())
        execute('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return checks
