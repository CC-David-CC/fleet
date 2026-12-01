BEGIN;
CREATE TABLE webos_fleet.project_edition (
    home text,item uuid,since bigint CHECK(since>0),until bigint CHECK(until>since),project_id text,
    has_depots boolean NOT NULL,PRIMARY KEY(home,item,since),
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX fleet_current_project ON webos_fleet.project_edition(home,item) WHERE until IS NULL;
CREATE TABLE webos_fleet.depot_profile (
    home text,item uuid,depot text,since bigint CHECK(since>0),until bigint CHECK(until>since),pos integer CHECK(pos>0),
    name text,zone text,has_files boolean NOT NULL,PRIMARY KEY(home,item,depot,since),
    FOREIGN KEY(home,item,depot) REFERENCES webos_fleet.depot_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(CASE WHEN depot='' THEN name IS NULL AND zone IS NULL AND pos=1 ELSE name IS NOT NULL AND zone IS NOT NULL END)
);
CREATE UNIQUE INDEX fleet_current_depot ON webos_fleet.depot_profile(home,item,depot) WHERE until IS NULL;
CREATE UNIQUE INDEX fleet_current_depot_order ON webos_fleet.depot_profile(home,item,pos) WHERE until IS NULL;
CREATE UNIQUE INDEX fleet_current_depot_name ON webos_fleet.depot_profile(home,item,lower(name)) WHERE until IS NULL;
CREATE TABLE webos_fleet.evidence_file (
    home text,item uuid,depot text,path text,since bigint CHECK(since>0),until bigint CHECK(until>since),
    digest text NOT NULL REFERENCES webos_files.content,PRIMARY KEY(home,item,depot,path,since),
    FOREIGN KEY(home,item,depot) REFERENCES webos_fleet.depot_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX fleet_current_file ON webos_fleet.evidence_file(home,item,depot,path) WHERE until IS NULL;
ALTER TABLE webos_fleet.project_edition ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.depot_profile ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.evidence_file ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_fleet.save_evidence(who text,file_id uuid,site text,edition bigint,book jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE files jsonb:=coalesce(book->'files','{}'); fingerprints jsonb:='{}'; r record; raw bytea; checksum text;
BEGIN
    IF jsonb_typeof(files)<>'object' THEN RAISE EXCEPTION 'Invalid Fleet attachment map'; END IF;
    FOR r IN SELECT f.key AS path,f.value AS encoded,refs.sizes FROM jsonb_each(files) f
        FULL JOIN (SELECT CASE WHEN l.member_key='path' THEN member.identity[cardinality(member.identity)] ELSE member.attributes->>'path' END AS path,
                array_agg(DISTINCT member.attributes->'size') AS sizes
            FROM webos_fleet.record_fact member JOIN webos_fleet.layout l USING(relation)
            WHERE (member.home,member.item,member.depot)=(who,file_id,site) AND member.until IS NULL
              AND (l.field IN ('attachments','photo','signature') OR l.relation IN ('answer_photo','answer_file'))
            GROUP BY 1) refs ON f.key=refs.path
    LOOP
        IF r.path IS NULL OR r.path !~ '^files/[A-Za-z0-9_-]+/[^/]+$' OR r.path ~ '[[:cntrl:]]|/\.{1,2}$'
            OR jsonb_typeof(r.encoded) IS DISTINCT FROM 'string' OR cardinality(r.sizes) IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION 'Invalid or unreferenced Fleet attachment';
        END IF;
        raw:=decode(r.encoded#>>'{}','base64');
        IF replace(encode(raw,'base64'),chr(10),'')<>r.encoded#>>'{}' OR r.sizes[1] IS DISTINCT FROM to_jsonb(octet_length(raw)) THEN
            RAISE EXCEPTION 'Fleet attachment size or encoding differs';
        END IF;
        checksum:=encode(sha256(raw),'hex');
        INSERT INTO webos_files.content(bytes) VALUES(raw) ON CONFLICT(digest) DO NOTHING;
        IF NOT EXISTS(SELECT FROM webos_files.content c WHERE c.digest=checksum AND c.bytes=raw) THEN
            RAISE EXCEPTION 'Fleet attachment digest does not identify these bytes';
        END IF;
        fingerprints:=jsonb_set(fingerprints,ARRAY[r.path],to_jsonb(checksum));
    END LOOP;
    UPDATE webos_fleet.evidence_file e SET until=edition WHERE (e.home,e.item,e.depot)=(who,file_id,site) AND e.until IS NULL
      AND e.digest IS DISTINCT FROM fingerprints->>e.path;
    INSERT INTO webos_fleet.evidence_file(home,item,depot,path,since,digest)
      SELECT who,file_id,site,k,edition,v FROM jsonb_each_text(fingerprints)a(k,v)
      WHERE NOT EXISTS(SELECT FROM webos_fleet.evidence_file e WHERE (e.home,e.item,e.depot,e.path)=(who,file_id,site,k) AND e.until IS NULL);
END;
$$;

CREATE FUNCTION webos_fleet.export_depot(who text,file_id uuid,site text,edition bigint,with_files boolean)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE rows jsonb; assembled jsonb:='{}'; level integer; top_level integer; base jsonb; all_collections jsonb; files jsonb;
BEGIN
    WITH refs AS (SELECT a.identity,jsonb_object_agg(a.field,a.target_id) AS links FROM webos_fleet.record_link a
        WHERE (a.home,a.item,a.depot)=(who,file_id,site) AND a.field<>'@value' AND a.since<=edition AND (a.until IS NULL OR a.until>edition)
        GROUP BY a.identity)
    SELECT coalesce(jsonb_agg(jsonb_build_object('key',f.identity::text,'parent',coalesce(k.parent::text,'root'),'field',l.field,
        'many',l.multiple,'depth',cardinality(f.identity)/2,'pos',p.pos,'data',CASE WHEN l.member_key='@value' THEN to_jsonb(f.identity[cardinality(f.identity)])
        ELSE f.attributes||coalesce(refs.links,'{}')||CASE WHEN l.member_key LIKE '@%' THEN '{}'::jsonb ELSE
        jsonb_build_object(l.member_key,f.identity[cardinality(f.identity)]) END END)),'[]'),max(cardinality(f.identity)/2)
        INTO rows,top_level FROM webos_fleet.record_fact f JOIN webos_fleet.fact_key k USING(home,item,depot,identity,relation)
        JOIN webos_fleet.layout l USING(relation) JOIN webos_fleet.record_position p USING(home,item,depot,identity) LEFT JOIN refs USING(identity)
        WHERE (f.home,f.item,f.depot)=(who,file_id,site) AND f.since<=edition AND (f.until>edition OR f.until IS NULL)
          AND p.since<=edition AND (p.until>edition OR p.until IS NULL);
    FOR level IN REVERSE coalesce(top_level,0)..1 LOOP
        WITH members AS (SELECT a.*,CASE WHEN assembled ? a.key THEN a.data||(assembled->a.key) ELSE a.data END AS value
            FROM jsonb_to_recordset(rows) a(key text,parent text,field text,many boolean,depth integer,pos integer,data jsonb)
            WHERE a.depth=level),
        groups AS (SELECT parent,field,CASE WHEN many THEN jsonb_agg(value ORDER BY pos) ELSE jsonb_agg(value)->0 END AS v
            FROM members GROUP BY parent,field,many),
        parents AS (SELECT parent,jsonb_object_agg(field,v) AS obj FROM groups GROUP BY parent)
        SELECT coalesce(jsonb_object_agg(parent,obj),'{}') INTO assembled FROM parents;
    END LOOP;
    base:=assembled->'root';
    SELECT jsonb_object_agg(l.field,coalesce(base->l.field,'[]')) INTO all_collections FROM webos_fleet.layout l
        WHERE l.owner_relation IS NULL AND l.relation<>'settings';
    all_collections:=all_collections||jsonb_build_object('meters',webos_fleet.export_meters(who,file_id,site,edition));
    base:=jsonb_build_object('collections',all_collections,'settings',base->'settings');
    IF with_files THEN
        SELECT coalesce(jsonb_object_agg(e.path,replace(encode(c.bytes,'base64'),chr(10),'')),'{}') INTO files
        FROM webos_fleet.evidence_file e JOIN webos_files.content c USING(digest)
        WHERE (e.home,e.item,e.depot)=(who,file_id,site) AND e.since<=edition AND (e.until IS NULL OR e.until>edition);
        base:=base||jsonb_build_object('files',files);
    END IF;
    RETURN base;
END;
$$;

CREATE FUNCTION webos_fleet.write_native(who text,file_id uuid,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE sites jsonb; r record; model jsonb; site text; profile jsonb; previous_key text; relation_name text;
BEGIN
    IF jsonb_typeof(doc) IS DISTINCT FROM 'object' OR doc->>'app' IS DISTINCT FROM 'fleet'
        OR doc->'version' IS DISTINCT FROM '1'::jsonb OR doc-ARRAY['app','version','projectId','depot','depots','collections','settings','files']<>'{}'
        OR (doc ? 'projectId' AND (jsonb_typeof(doc->'projectId')<>'string' OR doc->>'projectId'=''))
        OR (doc ? 'depots' AND jsonb_typeof(doc->'depots')<>'array') THEN RAISE EXCEPTION 'Invalid Fleet project or schema'; END IF;
    SELECT p.project_id INTO previous_key FROM webos_fleet.project_edition p WHERE (p.home,p.item)=(who,file_id) AND p.until IS NULL;
    IF previous_key IS NOT NULL AND previous_key IS DISTINCT FROM doc->>'projectId' THEN RAISE EXCEPTION 'Fleet project identity changed'; END IF;
    UPDATE webos_fleet.project_edition p SET until=edition WHERE (p.home,p.item)=(who,file_id) AND p.until IS NULL
        AND (p.project_id,p.has_depots) IS DISTINCT FROM (doc->>'projectId',doc ? 'depots');
    IF NOT EXISTS(SELECT FROM webos_fleet.project_edition p WHERE (p.home,p.item)=(who,file_id) AND p.until IS NULL) THEN
        INSERT INTO webos_fleet.project_edition VALUES(who,file_id,edition,NULL,doc->>'projectId',doc ? 'depots');
    END IF;
    sites:=jsonb_build_array(jsonb_build_object('depot',doc->'depot','document',doc-ARRAY['app','version','projectId','depot','depots']))
        ||coalesce(doc->'depots','[]'::jsonb);
    IF (doc ? 'depot' AND jsonb_typeof(doc->'depot')<>'object') OR (jsonb_array_length(sites)>1 AND NOT (doc ? 'depot')) THEN
        RAISE EXCEPTION 'Fleet depot profile required';
    END IF;
    FOR r IN SELECT entry,n FROM jsonb_array_elements(sites) WITH ORDINALITY a(entry,n) LOOP
        profile:=r.entry->'depot'; model:=r.entry->'document';
        IF jsonb_typeof(r.entry)<>'object' OR r.entry-ARRAY['depot','document']<>'{}' OR jsonb_typeof(model) IS DISTINCT FROM 'object'
          OR model-ARRAY['collections','settings','files']<>'{}' THEN RAISE EXCEPTION 'Invalid depot document'; END IF;
        IF profile IS DISTINCT FROM 'null'::jsonb OR r.n>1 THEN
            IF jsonb_typeof(profile) IS DISTINCT FROM 'object' OR profile-ARRAY['id','name','zone']<>'{}'
              OR jsonb_typeof(profile->'id') IS DISTINCT FROM 'string' OR profile->>'id'=''
              OR jsonb_typeof(profile->'name') IS DISTINCT FROM 'string' OR length(trim(profile->>'name')) NOT BETWEEN 1 AND 80
              OR NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=profile->>'zone') THEN RAISE EXCEPTION 'Invalid depot location'; END IF;
        END IF;
    END LOOP;
    IF EXISTS(SELECT FROM jsonb_array_elements(sites) a GROUP BY a#>>'{depot,id}' HAVING count(*)>1)
      OR EXISTS(SELECT FROM jsonb_array_elements(sites) a GROUP BY lower(trim(a#>>'{depot,name}')) HAVING count(*)>1) THEN
        RAISE EXCEPTION 'Duplicate Fleet depot';
    END IF;
    UPDATE webos_fleet.depot_profile d SET until=edition WHERE (d.home,d.item)=(who,file_id) AND d.until IS NULL AND NOT EXISTS(
        SELECT FROM jsonb_array_elements(sites) WITH ORDINALITY a(entry,n) WHERE
        (d.depot,d.pos,d.name,d.zone,d.has_files) IS NOT DISTINCT FROM
        (coalesce(entry#>>'{depot,id}',''),n,entry#>>'{depot,name}',entry#>>'{depot,zone}',(entry->'document') ? 'files'));
    FOR site IN SELECT d.depot FROM webos_fleet.depot_profile d WHERE (d.home,d.item,d.until)=(who,file_id,edition) AND NOT EXISTS(
        SELECT FROM jsonb_array_elements(sites) a WHERE coalesce(a#>>'{depot,id}','')=d.depot) LOOP
        FOREACH relation_name IN ARRAY ARRAY['record_fact','record_link','record_position','meter_observation','meter_position','evidence_file'] LOOP
            EXECUTE format('UPDATE webos_fleet.%I SET until=$1 WHERE (home,item,depot)=($2,$3,$4) AND until IS NULL',relation_name)
                USING edition,who,file_id,site;
        END LOOP;
    END LOOP;
    FOR r IN SELECT entry,n FROM jsonb_array_elements(sites) WITH ORDINALITY a(entry,n) LOOP
        site:=coalesce(r.entry#>>'{depot,id}',''); model:=r.entry->'document';
        IF model->'settings' ? 'currency' AND ((model#>>'{settings,currency}') !~ '^[A-Z]{3}$' OR jsonb_typeof(model#>'{settings,currency}')<>'string') THEN RAISE EXCEPTION 'Invalid currency'; END IF;
        PERFORM webos_fleet.save_records(who,file_id,site,edition,model);
        PERFORM webos_fleet.save_evidence(who,file_id,site,edition,model);
        IF NOT EXISTS(SELECT FROM webos_fleet.depot_profile d WHERE (d.home,d.item,d.depot)=(who,file_id,site) AND d.until IS NULL) THEN
            INSERT INTO webos_fleet.depot_profile VALUES(who,file_id,site,edition,NULL,r.n,r.entry#>>'{depot,name}',r.entry#>>'{depot,zone}',model ? 'files');
        END IF;
    END LOOP;
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid Fleet project: %',SQLERRM USING ERRCODE='22023';
END;
$$;
CREATE FUNCTION webos_fleet.read_native(who text,file_id uuid,edition bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE r record; header webos_fleet.project_edition; result jsonb; model jsonb; profile jsonb; more jsonb:='[]';
BEGIN
    SELECT * INTO STRICT header FROM webos_fleet.project_edition p WHERE (p.home,p.item)=(who,file_id)
        AND p.since<=edition AND (p.until IS NULL OR p.until>edition);
    FOR r IN SELECT * FROM webos_fleet.depot_profile d WHERE (d.home,d.item)=(who,file_id)
        AND d.since<=edition AND (d.until IS NULL OR d.until>edition) ORDER BY d.pos LOOP
        model:=webos_fleet.export_depot(who,file_id,r.depot,edition,r.has_files);
        profile:=jsonb_build_object('id',r.depot,'name',r.name,'zone',r.zone);
        IF r.pos=1 THEN
            result:=model||jsonb_build_object('app','fleet','version',1);
            IF header.project_id IS NOT NULL THEN result:=result||jsonb_build_object('projectId',header.project_id); END IF;
            IF r.depot<>'' THEN result:=result||jsonb_build_object('depot',profile); END IF;
        ELSE more:=more||jsonb_build_array(jsonb_build_object('depot',profile,'document',model)); END IF;
    END LOOP;
    IF header.has_depots THEN result:=result||jsonb_build_object('depots',more); END IF;
    RETURN result;
END;
$$;
CREATE VIEW webos_fleet.native_editions AS SELECT r.subject AS owner_subject,r.id AS item,r.ordinal,p.project_id AS document_key
    FROM webos_files.revision r JOIN webos_fleet.project_edition p ON (r.subject,r.id)=(p.home,p.item)
    AND p.since<=r.ordinal AND (p.until IS NULL OR p.until>r.ordinal) WHERE r.codec='fleet/1-json-1';
INSERT INTO webos_files.project_codec VALUES('fleet/1-json-1','fleet','webos_fleet','write_native','read_native');
INSERT INTO webos_files.project_extension VALUES('.fleet','fleet/1-json-1');
INSERT INTO webos_teams.document_format VALUES('fleet','.fleet','webos_fleet.native_editions'::regclass);
INSERT INTO webos_teams.command VALUES('fleet','fleet.read-project'),('fleet','fleet.edit-project');
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_fleet FROM PUBLIC;
COMMIT;
