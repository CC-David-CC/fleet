BEGIN;
-- One driver assignment can independently produce a departure and a return
-- observation. Both refer to the real assignment key in its own depot.
ALTER TABLE webos_fleet.meter_observation
    DROP CONSTRAINT meter_observation_source_collection_check,
    ADD COLUMN assignment_phase text,
    ADD CHECK(source_collection IN ('inspections','serviceEntries','fuel','assignments')),
    ADD CHECK((source_collection IS NOT DISTINCT FROM 'assignments')=(assignment_phase IS NOT NULL)),
    ADD CHECK(assignment_phase IN ('start','end'));
DROP INDEX webos_fleet.meter_current_source;
CREATE UNIQUE INDEX meter_current_source ON webos_fleet.meter_observation(home,item,depot,source_collection,source_id,assignment_phase)
    NULLS NOT DISTINCT WHERE until IS NULL AND source_id IS NOT NULL;

CREATE OR REPLACE FUNCTION webos_fleet.meter_json(r webos_fleet.meter_observation)
RETURNS jsonb LANGUAGE SQL STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_build_object('id',r.reading,'vehicleId',r.vehicle,'value',r.value,'date',to_char(r.reading_date,'YYYY-MM-DD'))
        || CASE WHEN r.note IS NULL THEN '{}' ELSE jsonb_build_object('note',r.note) END
        || CASE WHEN r.voided IS NULL THEN '{}' ELSE jsonb_build_object('void',r.voided) END
        || CASE WHEN r.created_at IS NULL THEN '{}' ELSE jsonb_build_object('createdAt',r.created_at) END
        || CASE WHEN r.updated_at IS NULL THEN '{}' ELSE jsonb_build_object('updatedAt',r.updated_at) END
        || CASE WHEN r.source_id IS NOT NULL THEN jsonb_build_object('source',jsonb_build_object(
            'type',CASE r.source_collection WHEN 'inspections' THEN 'inspection' WHEN 'serviceEntries' THEN 'service' WHEN 'assignments' THEN 'assignment' ELSE 'fuel' END,
            'id',CASE WHEN r.assignment_phase IS NULL THEN r.source_id ELSE r.source_id||'-'||r.assignment_phase END)) WHEN r.explicit_null_source THEN '{"source":null}' ELSE '{}' END
$$;

-- The calling project writer has already acquired the Files revision lock.
-- Validate against this submitted depot. Historical record identities alone
-- cannot satisfy a reference to a removed vehicle or inspection.
CREATE OR REPLACE FUNCTION webos_fleet.save_meters(who text,file_id uuid,site text,edition bigint,collections jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE readings jsonb:=collections->'meters'; by_id jsonb; positions jsonb; keys jsonb:='{}'; seen jsonb; kind text;
BEGIN
    INSERT INTO webos_fleet.depot_key VALUES(who,file_id,site) ON CONFLICT DO NOTHING;
    -- The earlier meter-only rehearsal format has no assignment collection.
    FOREACH kind IN ARRAY ARRAY['vehicles','fuel','inspections','serviceEntries','meters','assignments'] LOOP
        IF kind='assignments' AND NOT (collections ? kind) THEN CONTINUE; END IF;
        IF jsonb_typeof(collections->kind) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid Fleet collection'; END IF;
        SELECT coalesce(jsonb_object_agg(e->>'id',true),'{}') INTO seen FROM jsonb_array_elements(collections->kind) e;
        IF EXISTS(SELECT FROM jsonb_array_elements(collections->kind) e WHERE jsonb_typeof(e->'id') IS DISTINCT FROM 'string' OR e->>'id'='')
            OR (SELECT count(*) FROM jsonb_object_keys(seen))<>jsonb_array_length(collections->kind) THEN
            RAISE EXCEPTION 'Invalid or duplicate Fleet record identity';
        END IF;
        keys:=jsonb_set(keys,ARRAY[kind],seen);
        INSERT INTO webos_fleet.record_key SELECT who,file_id,site,kind,k FROM jsonb_object_keys(seen) k ON CONFLICT DO NOTHING;
    END LOOP;
    IF EXISTS(SELECT FROM jsonb_array_elements(readings) r WHERE
        r-ARRAY['id','vehicleId','value','date','source','note','void','createdAt','updatedAt']<>'{}'
        OR jsonb_typeof(r->'vehicleId') IS DISTINCT FROM 'string' OR NOT (keys->'vehicles' ? (r->>'vehicleId'))
        OR jsonb_typeof(r->'value') IS DISTINCT FROM 'number' OR jsonb_typeof(r->'date') IS DISTINCT FROM 'string'
        OR r->>'date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        OR (r ? 'source' AND r->'source'<>'null' AND (jsonb_typeof(r->'source') IS DISTINCT FROM 'object'
            OR (r->'source')-ARRAY['type','id']<>'{}' OR jsonb_typeof(r#>'{source,id}') IS DISTINCT FROM 'string'
            OR NOT CASE WHEN r#>>'{source,type}'='assignment' THEN EXISTS (
                SELECT FROM jsonb_array_elements(collections->'assignments') a
                CROSS JOIN (VALUES ('start'),('end')) boundary(phase)
                WHERE (a->>'id')||'-'||boundary.phase=r#>>'{source,id}' AND a->>'vehicleId'=r->>'vehicleId'
                  AND a->>boundary.phase=r->>'date')
            ELSE coalesce((keys->(CASE r#>>'{source,type}' WHEN 'fuel' THEN 'fuel' WHEN 'inspection' THEN 'inspections'
                WHEN 'service' THEN 'serviceEntries' END)) ? (r#>>'{source,id}'),false) END))) THEN
        RAISE EXCEPTION 'Invalid Fleet meter reading or cross-depot reference';
    END IF;
    SELECT coalesce(jsonb_object_agg(r->>'id',r),'{}'),coalesce(jsonb_object_agg(r->>'id',n),'{}')
        INTO by_id,positions FROM jsonb_array_elements(readings) WITH ORDINALITY a(r,n);

    UPDATE webos_fleet.meter_observation m SET until=edition WHERE (m.home,m.item,m.depot)=(who,file_id,site)
        AND m.until IS NULL AND webos_fleet.meter_json(m) IS DISTINCT FROM by_id->m.reading;
    INSERT INTO webos_fleet.meter_observation(home,item,depot,reading,since,vehicle,value,reading_date,source_collection,
                                               source_id,assignment_phase,explicit_null_source,note,voided,created_at,updated_at)
        SELECT who,file_id,site,r->>'id',edition,r->>'vehicleId',(r->>'value')::numeric,(r->>'date')::date,
            CASE r#>>'{source,type}' WHEN 'fuel' THEN 'fuel' WHEN 'inspection' THEN 'inspections' WHEN 'service' THEN 'serviceEntries' WHEN 'assignment' THEN 'assignments' END,
            CASE WHEN r#>>'{source,type}'='assignment' THEN regexp_replace(r#>>'{source,id}','-(start|end)$','') ELSE r#>>'{source,id}' END,
            CASE WHEN r#>>'{source,type}'='assignment' THEN substring(r#>>'{source,id}' FROM '-(start|end)$') END,
            coalesce(r->'source'='null'::jsonb,false),r->'note',r->'void',r->'createdAt',r->'updatedAt'
        FROM jsonb_array_elements(readings) r WHERE NOT EXISTS(SELECT FROM webos_fleet.meter_observation m
            WHERE (m.home,m.item,m.depot,m.reading)=(who,file_id,site,r->>'id') AND m.until IS NULL);
    UPDATE webos_fleet.meter_position p SET until=edition WHERE (p.home,p.item,p.depot)=(who,file_id,site)
        AND p.until IS NULL AND p.pos IS DISTINCT FROM (positions->>p.reading)::integer;
    INSERT INTO webos_fleet.meter_position(home,item,depot,reading,since,pos)
        SELECT who,file_id,site,k,edition,pos::integer FROM jsonb_each_text(positions) a(k,pos)
        WHERE NOT EXISTS(SELECT FROM webos_fleet.meter_position p WHERE (p.home,p.item,p.depot,p.reading)=(who,file_id,site,k) AND p.until IS NULL);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid Fleet meter history: %',SQLERRM USING ERRCODE='22023';
END;
$$;

COMMIT;
