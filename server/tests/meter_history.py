"""Check the Fleet meter domain through the generated-file contract on an isolated database."""
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, start, reference, *, checkpoint_pdf=None):
    if not database.startswith('webos_qa_fleet_'):
        raise ValueError('Use a disposable Fleet database')
    if checkpoint_pdf is not None and database!='webos_qa_fleet_checkpoint01':
        raise ValueError('Persist only to the named, private qualification checkpoint')
    checks=[]
    def check(label,value):
        assert value,label
        checks.append(label)

    with psycopg.connect(dbname=database) as db:
        sql=db.execute
        sql('SET LOCAL ROLE webos_live_migrator')
        # The meter collection is the only Fleet domain registered by this fixture.
        # The actual .fleet extension stays unregistered until all domains are ready.
        sql("""
            CREATE SCHEMA qa_meter;
            CREATE TABLE qa_meter.catalog(depot text,collection text,native_id text,PRIMARY KEY(depot,collection,native_id));
            CREATE FUNCTION qa_meter.write(who text,file_id uuid,edition bigint,doc jsonb) RETURNS void
            LANGUAGE plpgsql SET search_path=pg_catalog AS $$
            DECLARE s record; links jsonb;
            BEGIN
                FOR s IN SELECT * FROM jsonb_each(doc) LOOP
                    SELECT jsonb_object_agg(kind,coalesce((SELECT jsonb_agg(jsonb_build_object('id',c.native_id))
                        FROM qa_meter.catalog c WHERE c.depot=s.key AND c.collection=kind),'[]')) INTO links
                        FROM unnest(ARRAY['vehicles','inspections','serviceEntries','fuel']) kind;
                    PERFORM webos_fleet.save_meters(who,file_id,s.key,edition,links||jsonb_build_object('meters',s.value));
                END LOOP;
            END;
            $$;
            CREATE FUNCTION qa_meter.read(who text,file_id uuid,edition bigint) RETURNS jsonb
            LANGUAGE SQL STABLE SET search_path=pg_catalog AS $$
                SELECT jsonb_object_agg(d.depot,webos_fleet.export_meters(who,file_id,d.depot,edition))
                FROM webos_fleet.depot_key d WHERE (d.home,d.item)=(who,file_id)
            $$;
            REVOKE ALL ON SCHEMA qa_meter FROM PUBLIC;
            REVOKE ALL ON ALL FUNCTIONS IN SCHEMA qa_meter FROM PUBLIC;
            INSERT INTO webos_files.project_codec VALUES('qa-meter/1','qa-meter','qa_meter','write','read');
            INSERT INTO webos_files.project_extension VALUES('.meterqa','qa-meter/1')
        """)
        for collection in ('vehicles','inspections','serviceEntries','fuel'):
            for r in reference['collections'][collection]:
                sql('INSERT INTO qa_meter.catalog VALUES(%s,%s,%s)',('Honey',collection,r['id']))
        sql("INSERT INTO qa_meter.catalog VALUES('Tokyo','vehicles','bee1')")
        sql('RESET ROLE')
        epoch=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
        who,sid='user:'+str(uuid4()),str(uuid4())
        x,y=secrets.token_urlsafe(32),secrets.token_urlsafe(32)
        sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
            (who,'qafleet'+uuid4().hex[:12],'unusable'))
        sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
            (secrets.token_urlsafe(32),sid,who,int(time.time())+600,x,y))
        sql("INSERT INTO webos_files.app_preview VALUES('qa-meter',%s)",(who,))
        sql('SET LOCAL ROLE webos_live_files')
        assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
        for key,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),(who,sid,x,y,*epoch),strict=True):
            sql('SELECT set_config(%s,%s,true)',('webos_files.'+key,value))
        sql('SELECT webos_files.open_home()')
        sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
        name=['Two depots.meterqa']
        def save(doc,prior=None):
            body=json.dumps(doc,indent=2).encode()
            return sql('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                       (name,prior[2] if prior else None,body,sha256(body).hexdigest(),f'{prior[0]}.{prior[1]}' if prior else None)).fetchone()
        def opened(row):
            return json.loads(sql('SELECT webos_files.open_generated(%s,%s,%s)',(name,*row[:2])).fetchone()[0])
        tokyo=deepcopy(start['collections']['meters'])
        tokyo[0].update(value=4500,note=None,source=None)
        initial={'Honey':start['collections']['meters'],'Tokyo':tokyo}
        final={'Honey':reference['collections']['meters'],'Tokyo':tokyo}
        first=save(initial)
        check('ZIP opening readings survive generation in two depots with colliding native IDs',opened(first)==initial)
        finish=save(final,first)
        check('ZIP dispatch inspection and 12,504-mile return match the reference',opened(finish)==final)
        correction=deepcopy(final)
        correction['Honey'][-1].update(value=12504.25,note='Corrected fractional reading',void=True)
        third=save(correction,finish)
        check('Fractional reading and void flag reopen exactly',opened(third)==correction)
        reordered=deepcopy(correction)
        reordered['Honey'].reverse()
        fourth=save(reordered,third)
        check('Reordering preserves the submitted order',opened(fourth)==reordered)
        retired=deepcopy(reordered)
        retired['Honey'].pop(1)
        fifth=save(retired,fourth)
        check('Removing the inspection reading leaves the other two readings',opened(fifth)==retired)
        for label,mutate in [
            ('Reject a vehicle from outside the submitted depot',lambda d:d['Tokyo'][0].update(vehicleId='missing')),
            ('Reject an inspection owned by another depot',lambda d:d['Tokyo'][0].update(source={'type':'inspection','id':'check01'})),
            ('Reject an impossible meter date',lambda d:d['Honey'][0].update(date='2026-02-30')),
            ('Reject a repeated native ID',lambda d:d['Honey'].append(d['Honey'][0])),
            ('Reject a second meter for the same inspection',lambda d:d['Honey'].extend([
                dict(reference['collections']['meters'][1],id='duplicate1'),dict(reference['collections']['meters'][1],id='duplicate2')])),
            ('Reject a negative reading',lambda d:d['Tokyo'][0].update(value=-1)),
        ]:
            bad=deepcopy(retired)
            mutate(bad)
            try:
                with db.transaction():
                    save(bad,fifth)
            except psycopg.Error as exc:
                assert exc.sqlstate=='22023',(label,str(exc))
                checks.append(label)
            else:
                raise AssertionError(label)
        check('Rejected imports leave the accepted project intact',opened(fifth)==retired)
        if checkpoint_pdf is not None:
            pdf=sql('SELECT * FROM webos_files.accept_transfer(%s,NULL,%s,%s,NULL)',
                    (['Original invoice.pdf'],checkpoint_pdf,sha256(checkpoint_pdf).hexdigest())).fetchone()
            check('The evidence invoice is accepted as its original PDF bytes',pdf[2:]==(sha256(checkpoint_pdf).hexdigest(),len(checkpoint_pdf),False,False))
        sql('RESET ROLE')
        def count(table,edition):
            assert table in ('meter_observation','meter_position')
            return sql('SELECT count(*) FROM webos_fleet.'+table+' WHERE home=%s AND item=%s AND since=%s',(who,first[0],edition)).fetchone()[0]
        check('Changing one reading writes one observation and no ordering facts',count('meter_observation',3)==1 and count('meter_position',3)==0)
        check('Reordering writes only two position changes',count('meter_observation',4)==0 and count('meter_position',4)==2)
        check('Retirement closes the old fact without copying surviving observations',count('meter_observation',5)==0)
        for row,doc in [(first,initial),(finish,final),(third,correction),(fourth,reordered),(fifth,retired)]:
            raw=sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(who,*row[:2])).fetchone()[0]
            check(f'Historical edition {row[1]} regenerates with its accepted hash',json.loads(raw)==doc and sha256(raw).hexdigest()==row[2])
        check('No serialized meter project in the content store',sql('SELECT count(*) FROM webos_files.content WHERE digest=ANY(%s)',([r[2] for r in (first,finish,third,fourth,fifth)],)).fetchone()==(0,))
        sql('SET CONSTRAINTS ALL IMMEDIATE')
        if checkpoint_pdf is not None:
            db.commit()
            return dict(checks=checks,owner=who,item=str(first[0]),digests=[r[2] for r in (first,finish,third,fourth,fifth)],
                        pdfItem=str(pdf[0]),pdfDigest=pdf[2])
        db.rollback()
    return checks
