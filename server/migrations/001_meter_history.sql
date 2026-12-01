BEGIN;
CREATE SCHEMA webos_fleet;

-- The empty key denotes the original single-depot document with no profile.
CREATE TABLE webos_fleet.depot_key (
    home text, item uuid, depot text, PRIMARY KEY(home,item,depot),
    FOREIGN KEY(home,item) REFERENCES webos_files.item(subject,id)
);
CREATE TABLE webos_fleet.record_key (
    home text, item uuid, depot text, collection text, native_id text CHECK(native_id<>''),
    PRIMARY KEY(home,item,depot,collection,native_id),
    FOREIGN KEY(home,item,depot) REFERENCES webos_fleet.depot_key
);
CREATE TABLE webos_fleet.meter_observation (
    home text, item uuid, depot text, reading text, since bigint CHECK(since>0), until bigint CHECK(until>since),
    vehicle text NOT NULL, value numeric NOT NULL CHECK(value>=0), reading_date date NOT NULL,
    source_collection text CHECK(source_collection IN ('inspections','serviceEntries','fuel')),
    source_id text, explicit_null_source boolean NOT NULL,
    note jsonb CHECK(jsonb_typeof(note) IN ('string','null')),
    voided jsonb CHECK(jsonb_typeof(voided) IN ('boolean','null')),
    created_at jsonb CHECK(jsonb_typeof(created_at) IN ('string','null')),
    updated_at jsonb CHECK(jsonb_typeof(updated_at) IN ('string','null')),
    reading_kind text GENERATED ALWAYS AS ('meters'::text) STORED,
    vehicle_kind text GENERATED ALWAYS AS ('vehicles'::text) STORED,
    PRIMARY KEY(home,item,depot,reading,since),
    FOREIGN KEY(home,item,depot,reading_kind,reading) REFERENCES webos_fleet.record_key,
    FOREIGN KEY(home,item,depot,vehicle_kind,vehicle) REFERENCES webos_fleet.record_key,
    FOREIGN KEY(home,item,depot,source_collection,source_id) REFERENCES webos_fleet.record_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK((source_collection IS NULL) = (source_id IS NULL)),
    CHECK(NOT explicit_null_source OR source_id IS NULL)
);
CREATE UNIQUE INDEX meter_current ON webos_fleet.meter_observation(home,item,depot,reading) WHERE until IS NULL;
CREATE UNIQUE INDEX meter_current_source ON webos_fleet.meter_observation(home,item,depot,source_collection,source_id)
    WHERE until IS NULL AND source_id IS NOT NULL;
CREATE TABLE webos_fleet.meter_position (
    home text, item uuid, depot text, reading text, since bigint CHECK(since>0), until bigint CHECK(until>since),
    pos integer NOT NULL CHECK(pos>0), reading_kind text GENERATED ALWAYS AS ('meters'::text) STORED,
    PRIMARY KEY(home,item,depot,reading,since),
    FOREIGN KEY(home,item,depot,reading_kind,reading) REFERENCES webos_fleet.record_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX meter_current_position ON webos_fleet.meter_position(home,item,depot,pos) WHERE until IS NULL;
CREATE UNIQUE INDEX meter_current_member ON webos_fleet.meter_position(home,item,depot,reading) WHERE until IS NULL;

ALTER TABLE webos_fleet.depot_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.record_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.meter_observation ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.meter_position ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_fleet.meter_json(r webos_fleet.meter_observation)
RETURNS jsonb LANGUAGE SQL STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_build_object('id',r.reading,'vehicleId',r.vehicle,'value',r.value,'date',to_char(r.reading_date,'YYYY-MM-DD'))
        || CASE WHEN r.note IS NULL THEN '{}' ELSE jsonb_build_object('note',r.note) END
        || CASE WHEN r.voided IS NULL THEN '{}' ELSE jsonb_build_object('void',r.voided) END
        || CASE WHEN r.created_at IS NULL THEN '{}' ELSE jsonb_build_object('createdAt',r.created_at) END
        || CASE WHEN r.updated_at IS NULL THEN '{}' ELSE jsonb_build_object('updatedAt',r.updated_at) END
        || CASE WHEN r.source_id IS NOT NULL THEN jsonb_build_object('source',jsonb_build_object(
            'type',CASE r.source_collection WHEN 'inspections' THEN 'inspection' WHEN 'serviceEntries' THEN 'service' ELSE 'fuel' END,
            'id',r.source_id)) WHEN r.explicit_null_source THEN '{"source":null}' ELSE '{}' END
$$;

-- The calling project writer has already acquired the Files revision lock.
-- Validate against this submitted depot. Historical record identities alone
-- cannot satisfy a reference to a removed vehicle or inspection.
CREATE FUNCTION webos_fleet.save_meters(who text,file_id uuid,site text,edition bigint,collections jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE readings jsonb:=collections->'meters'; by_id jsonb; positions jsonb; keys jsonb:='{}'; seen jsonb; kind text;
BEGIN
    INSERT INTO webos_fleet.depot_key VALUES(who,file_id,site) ON CONFLICT DO NOTHING;
    FOREACH kind IN ARRAY ARRAY['vehicles','fuel','inspections','serviceEntries','meters'] LOOP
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
            OR NOT coalesce((keys->(CASE r#>>'{source,type}' WHEN 'fuel' THEN 'fuel' WHEN 'inspection' THEN 'inspections'
                WHEN 'service' THEN 'serviceEntries' END)) ? (r#>>'{source,id}'),false)))) THEN
        RAISE EXCEPTION 'Invalid Fleet meter reading or cross-depot reference';
    END IF;
    SELECT coalesce(jsonb_object_agg(r->>'id',r),'{}'),coalesce(jsonb_object_agg(r->>'id',n),'{}')
        INTO by_id,positions FROM jsonb_array_elements(readings) WITH ORDINALITY a(r,n);

    UPDATE webos_fleet.meter_observation m SET until=edition WHERE (m.home,m.item,m.depot)=(who,file_id,site)
        AND m.until IS NULL AND webos_fleet.meter_json(m) IS DISTINCT FROM by_id->m.reading;
    INSERT INTO webos_fleet.meter_observation(home,item,depot,reading,since,vehicle,value,reading_date,source_collection,
                                               source_id,explicit_null_source,note,voided,created_at,updated_at)
        SELECT who,file_id,site,r->>'id',edition,r->>'vehicleId',(r->>'value')::numeric,(r->>'date')::date,
            CASE r#>>'{source,type}' WHEN 'fuel' THEN 'fuel' WHEN 'inspection' THEN 'inspections' WHEN 'service' THEN 'serviceEntries' END,
            r#>>'{source,id}',coalesce(r->'source'='null'::jsonb,false),r->'note',r->'void',r->'createdAt',r->'updatedAt'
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

CREATE FUNCTION webos_fleet.export_meters(who text,file_id uuid,site text,edition bigint)
RETURNS jsonb LANGUAGE SQL STABLE SET search_path=pg_catalog AS $$
    SELECT coalesce(jsonb_agg(webos_fleet.meter_json(m) ORDER BY p.pos),'[]')
    FROM webos_fleet.meter_observation m JOIN webos_fleet.meter_position p USING(home,item,depot,reading)
    WHERE (m.home,m.item,m.depot)=(who,file_id,site)
        AND m.since<=edition AND (m.until IS NULL OR m.until>edition)
        AND p.since<=edition AND (p.until IS NULL OR p.until>edition)
$$;
REVOKE ALL ON SCHEMA webos_fleet FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_fleet FROM PUBLIC;
COMMIT;
