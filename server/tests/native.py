"""Qualify native .fleet projects through PostgreSQL Files on private release clones."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import base64
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, start, reference, sample, original):
    if not database.startswith('webos_qa_fleet_native'):
        raise ValueError('Private Fleet database required')
    checks=[]
    timings={}
    def check(label,result):
        assert result,label
        checks.append(label)
    with psycopg.connect(dbname=database) as db:
        sql=db.execute
        sql("SET LOCAL statement_timeout='90s'")
        epochs=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
        def account(enrolled):
            who,sid='user:'+str(uuid4()),str(uuid4())
            x,y=secrets.token_urlsafe(32),secrets.token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (who,'qafleet'+uuid4().hex[:12],'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,who,int(time.time())+900,x,y))
            sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(who,))
            if enrolled:sql("INSERT INTO webos_files.app_preview VALUES('fleet',%s)",(who,))
            return who,sid,x,y,*epochs
        @contextmanager
        def session(cred):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for k,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),cred,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
                if sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')
        filename='Wholesale honey.fleet'
        def save(project,before=None,name=filename):
            raw=json.dumps(project,ensure_ascii=False,indent=2).encode()
            row=sql('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                ([name],before[2] if before else None,raw,sha256(raw).hexdigest(),f'{before[0]}.{before[1]}' if before else None)).fetchone()
            assert row[4] is True
            return row
        def opened(r,name=filename):
            body,=sql('SELECT webos_files.open_generated(%s,%s,%s)',([name],*r[:2])).fetchone()
            assert sha256(body).hexdigest()==r[2] and len(body)==r[3]
            return json.loads(body)
        def reject(label,code,fn):
            try:
                with db.transaction():fn()
            except psycopg.Error as e:
                assert e.sqlstate==code,(label,e.sqlstate,str(e))
            else:raise AssertionError(label)
            checks.append(label)
        manager,driver,other=account(True),account(True),account(False)
        with session(manager):
            first=save(start)
            check('Wholesale-honey opening project reconstructed from all 19 collections',opened(first)==start)
            ready=save(reference,first)
            check('Reference depot, truck, operator, assignment, inspection and meters reopen exactly',opened(ready)==reference)
            check('An unchanged project keeps its accepted revision',save(reference,ready)==ready)
            regional=deepcopy(reference)
            second={k:deepcopy(reference[k]) for k in ('collections','settings','files')}
            second['settings']['currency']='JPY'
            second['collections']['vehicles'][0]['name']='Tokyo delivery truck'
            regional['depots']=[{'depot':{'id':'jp','name':'Tokyo','zone':'Asia/Tokyo'},'document':second}]
            evidence='files/inspection/signed-slip.pdf'
            link={'name':'signed-slip.pdf','path':evidence,'type':'application/pdf','size':len(original)}
            regional['files'][evidence]=base64.b64encode(original).decode()
            regional['collections']['inspections'][0]['results'][1]['photos']=[link]
            regional['collections']['vehicles'][0]['attachments']=[dict(link)]
            rich=save(regional,ready)
            check('Two depots keep distinct same-ID trucks, currencies and shared attachment references',opened(rich)==regional)
            reject('Stale owner save refused','WF409',lambda:save(start,ready))
            recovered=save(start,name='Recovered.fleet')
            check('Save As preserves the unsaved draft under an independent file ID',recovered[0]!=rich[0] and opened(recovered,'Recovered.fleet')==start)
            for label,mutate in [
                ('Wrong app',lambda d:d.update(app='records')),
                ('Unsupported wire schema',lambda d:d.update(version=99)),
                ('Unknown collection',lambda d:d['collections'].update(spaces=[])),
                ('Duplicate native vehicle',lambda d:d['collections']['vehicles'].append(d['collections']['vehicles'][0])),
                ('Another depot’s operator',lambda d:d['collections']['assignments'][0].update(contactId='absent')),
                ('Unnamed vehicle',lambda d:d['collections']['vehicles'][0].update(name='  ')),
                ('Inspection from a different form',lambda d:d['collections']['inspections'][0].update(formId='absent')),
                ('Overlapping assignment',lambda d:d['collections']['assignments'].append(dict(d['collections']['assignments'][0],id='other'))),
                ('Invalid driver assignment dates',lambda d:d['collections']['assignments'][0].update(end='2026-02-30')),
                ('Unknown depot time zone',lambda d:d['depots'][0]['depot'].update(zone='Moon/UT')),
                ('Duplicate depot label',lambda d:d['depots'][0]['depot'].update(name=d['depot']['name'].upper())),
                ('Missing evidence bytes',lambda d:d['files'].clear()),
                ('Orphaned evidence path',lambda d:d['files'].update({'files/unused/file.txt':'YQ=='})),
                ('Forged attachment size',lambda d:d['collections']['vehicles'][0]['attachments'][0].update(size=1)),
            ]:
                invalid=deepcopy(regional);mutate(invalid)
                reject(label+' refused','22023',lambda:save(invalid,rich))
            check('Rejected imports preserve the latest two-depot project',opened(rich)==regional)
            handover=deepcopy(reference)
            assignment=handover['collections']['assignments'][0]
            assignment.update(id='driver-shift-start',end='2026-12-01',startMeter=12480,endMeter=12504)
            for phase in ('start','end'):
                handover['collections']['meters'].append({'id':'meter-'+phase,'vehicleId':assignment['vehicleId'],
                    'date':assignment[phase],'value':assignment[phase+'Meter'],
                    'source':{'type':'assignment','id':assignment['id']+'-'+phase}})
            edition=save(handover,name='Driver assignment.fleet')
            check('Start and end readings from one assignment round trip with their distinct phases',opened(edition,'Driver assignment.fleet')==handover)
            for label,field,value in [('Wrong assignment','source',{'type':'assignment','id':'neighbor-end'}),
                                      ('Wrong shift date','date','2026-11-29')]:
                invalid=deepcopy(handover)
                invalid['collections']['meters'][-1][field]=value
                reject(label+' cannot supply a handover reading','22023',lambda:save(invalid,edition,'Driver assignment.fleet'))
            wrong_vehicle=deepcopy(handover)
            wrong_vehicle['collections']['vehicles'].append(dict(wrong_vehicle['collections']['vehicles'][0],id='other-truck'))
            wrong_vehicle['collections']['meters'][-1]['vehicleId']='other-truck'
            reject('A different vehicle cannot use the same handover','22023',lambda:save(wrong_vehicle,edition,'Driver assignment.fleet'))
            duplicate=deepcopy(handover)
            duplicate['collections']['meters'].append(dict(duplicate['collections']['meters'][-1],id='repeat'))
            reject('One assignment end cannot produce two readings','22023',lambda:save(duplicate,edition,'Driver assignment.fleet'))
            t=time.monotonic()
            fleet=save(sample,name='Full workshop.fleet')
            timings['sampleSaveSeconds']=round(time.monotonic()-t,3)
            t=time.monotonic()
            check('The complete Fleet editor sample round trips without field loss',opened(fleet,'Full workshop.fleet')==sample)
            timings['sampleOpenSeconds']=round(time.monotonic()-t,3)
            updated=deepcopy(sample)
            updated['collections']['contacts'][0]['roles'].append('dispatcher')
            t=time.monotonic()
            newer=save(updated,fleet,'Full workshop.fleet')
            timings['sampleEditSeconds']=round(time.monotonic()-t,3)
            check('One added role in the full sample survives reopen',opened(newer,'Full workshop.fleet')==updated)
            name = 'Dispatch PO-108.fleet'
            project = deepcopy(reference)
            shift = project['collections']['assignments'][0]
            shift.update(start='2026-12-01', end='2026-12-03')
            stop = dict(id='stop', orderRef='PO-108', destination='North dock', plannedDate='2026-12-01', events=[])
            shift['deliveryStops'] = [stop]
            planned = save(project, name=name)
            check('Planned stop reopens under its assigned operator and truck', opened(planned, name) == project)
            def event(kind, at, note):
                return dict(id='e' + str(len(stop['events']) + 1), kind=kind, at=at, note=note)
            stop['events'].append(event('departed', '2026-12-01T09:00:00.000Z', ''))
            stop['events'].append(event('failed', '2026-12-01T10:15:00.000Z', 'Dock closed'))
            failed = save(project, planned, name)
            failed_project = deepcopy(project)
            check('Failed delivery and reason survive generated reopen', opened(failed, name) == project)
            reject('Stale dispatch revision cannot overwrite failure', 'WF409', lambda: save(project, planned, name))
            for label, mutate in [
                ('Edit accepted failure reason', lambda a: a['deliveryStops'][0]['events'][1].update(note='Changed')),
                ('Remove failure event', lambda a: a['deliveryStops'][0]['events'].pop()),
                ('Erase dispatched stop', lambda a: a.pop('deliveryStops')),
                ('Change accepted destination', lambda a: a['deliveryStops'][0].update(destination='South dock')),
                ('Deliver without a second departure', lambda a: a['deliveryStops'][0]['events'].append(event('delivered', '2026-12-01T11:00:00.000Z', 'X'))),
                ('Backdate retry', lambda a: a['deliveryStops'][0]['events'].append(event('departed', '2026-12-01T10:14:00.000Z', ''))),
                ('Duplicate event ID', lambda a: a['deliveryStops'][0]['events'].append(dict(event('departed', '2026-12-02T09:00:00.000Z', ''), id='e1'))),
                ('Forged event author', lambda a: a['deliveryStops'][0]['events'][0].update(actor='u:driver')),
                ('Invalid planned calendar date', lambda a: a['deliveryStops'][0].update(plannedDate='2026-02-30')),
            ]:
                invalid = deepcopy(project)
                mutate(invalid['collections']['assignments'][0])
                reject(label + ' refused', '22023', lambda: save(invalid, failed, name))
            swapped = deepcopy(project)
            contacts = swapped['collections']['contacts']
            contacts.append(dict(contacts[0], id='relief-driver'))
            swapped['collections']['assignments'][0]['contactId'] = 'relief-driver'
            reject('Replacing the operator on an accepted trip refused', '22023', lambda: save(swapped, failed, name))
            check('Rejected changes preserve the accepted failure', opened(failed, name) == failed_project)
            stop['events'].append(event('departed', '2026-12-02T09:00:00.000Z', 'Next day'))
            stop['events'].append(event('delivered', '2026-12-02T10:00:00.000Z', 'Proof slip 108'))
            delivered = save(project, failed, name)
            check('Second attempt and delivery receipt reopen in order', opened(delivered, name) == project)
            stop['events'].append(event('departed', '2026-12-03T09:00:00.000Z', ''))
            reject('Completed trip cannot depart again', '22023', lambda: save(project, delivered, name))
        check('Earlier accepted dispatch edition keeps its bytes', json.loads(sql(
            'SELECT webos_files.revision_bytes(%s,%s,%s)', (manager[0], *failed[:2])).fetchone()[0]) == failed_project)
        check('Each accepted event is a separate fact with its Files actor',
              sql("""SELECT count(*),count(DISTINCT e.identity),count(DISTINCT e.since),bool_and(r.actor=%s)
                     FROM webos_fleet.fact_delivery_event e JOIN webos_files.revision r
                       ON (r.subject,r.id,r.ordinal)=(e.home,e.item,e.since)
                     WHERE (e.home,e.item)=(%s,%s)""", (manager[0],manager[0],delivered[0])).fetchone() == (4,4,2,True))
        with session(driver):
            own=save(start)
            check('Second registered account owns an independent file with the same path and project IDs',own[0]!=first[0])
            reject('Knowing another account’s revision gives no read access','WF409',lambda:opened(rich))
        with session(other):
            reject('Unenrolled account cannot create a Fleet file','42501',lambda:save(start))
        sql("DELETE FROM webos_files.app_preview WHERE (app,subject)=('fleet',%s)",(manager[0],))
        with session(manager):
            reject('Withdrawing preview access stops a previous owner read','42501',lambda:opened(rich))
        check('Role addition writes exactly one new scalar fact and one ordering fact',
              sql('SELECT relation,count(*) FROM webos_fleet.record_fact WHERE home=%s AND item=%s AND since=2 GROUP BY relation',(manager[0],fleet[0])).fetchall()==[('contact_role',1)] and
              sql('SELECT count(*) FROM webos_fleet.record_position WHERE home=%s AND item=%s AND since=2',(manager[0],fleet[0])).fetchone()==(1,))
        check('Both attachment references retain one exact original in the byte store',
              sql('SELECT count(*) FROM webos_files.content WHERE bytes=%s',(original,)).fetchone()==(1,) and
              sql('SELECT digest FROM webos_fleet.evidence_file WHERE home=%s AND item=%s',(manager[0],rich[0])).fetchone()==(sha256(original).hexdigest(),))
        check('No serialized Fleet accept or export is in the blob table',
              sql('SELECT count(*) FROM webos_files.revision r JOIN webos_files.content c ON c.digest=r.digest WHERE r.codec=%s AND r.subject=%s',
                   ('fleet/1-json-1',manager[0])).fetchone()==(0,))
        check('Earlier Fleet revision reproduces its accepted digest after edits',
              sha256(sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(manager[0],*first[:2])).fetchone()[0]).hexdigest()==first[2])
        sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return dict(checks=checks,timings=timings,sampleCounts={k:len(v) for k,v in sample['collections'].items()})
