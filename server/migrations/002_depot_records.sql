BEGIN;

-- Each row names an actual Fleet relation. Only these child collections and
-- one-to-one sections can be persisted. A key is local to its precise parent.
CREATE TABLE webos_fleet.layout (
    relation text PRIMARY KEY, owner_relation text REFERENCES webos_fleet.layout,
    field text NOT NULL, member_key text NOT NULL, multiple boolean NOT NULL,
    UNIQUE NULLS NOT DISTINCT(owner_relation,field), UNIQUE(relation,owner_relation)
);
INSERT INTO webos_fleet.layout
SELECT name,NULL,name,'id',true FROM unnest(ARRAY['vehicles','contacts','vendors','assignments','fuel',
    'expenses','issues','inspectionForms','inspections','serviceTasks','servicePrograms','reminders','renewals',
    'serviceEntries','workOrders','parts','purchaseOrders','comments']) name;
INSERT INTO webos_fleet.layout VALUES ('settings',NULL,'settings','@one',false);
INSERT INTO webos_fleet.layout VALUES
    ('vehicle_label','vehicles','labels','@value',true),('vehicle_purchase','vehicles','purchase','@one',false),
    ('vehicle_specs','vehicles','specs','@one',false),('contact_role','contacts','roles','@value',true),
    ('contact_license','contacts','license','@one',false),('vendor_kind','vendors','kinds','@value',true),
    ('issue_label','issues','labels','@value',true),('issue_source','issues','source','@one',false),
    ('issue_resolution','issues','resolution','@one',false),('form_vehicle','inspectionForms','vehicleIds','@value',true),
    ('form_schedule','inspectionForms','schedule','@one',false),('form_item','inspectionForms','items','id',true),
    ('item_option','form_item','options','@value',true),('item_passing_option','form_item','passOptions','@value',true),
    ('inspection_answer','inspections','results','itemId',true),('inspection_issue','inspections','issueIds','@value',true),
    ('inspection_location','inspections','location','@one',false),
    ('answer_photo','inspection_answer','photos','path',true),('answer_file','inspection_answer','file','@one',false),
    ('program_vehicle','servicePrograms','vehicleIds','@value',true),('program_schedule','servicePrograms','schedules','id',true),
    ('schedule_interval','program_schedule','interval','@one',false),('reminder_interval','reminders','interval','@one',false),
    ('reminder_completion','reminders','history','@ordinal',true),
    ('renewal_period','renewals','repeat','@one',false),('renewal_event','renewals','history','@ordinal',true),
    ('service_line','serviceEntries','lineItems','id',true),('work_line','workOrders','lineItems','id',true),
    ('service_part','service_line','parts','id',true),('work_part','work_line','parts','id',true),
    ('service_issue','serviceEntries','issueIds','@value',true),('work_issue','workOrders','issueIds','@value',true),
    ('service_reminder','serviceEntries','reminderIds','@value',true),('work_reminder','workOrders','reminderIds','@value',true),
    ('part_stock','parts','locations','location',true),('purchase_line','purchaseOrders','items','id',true);
INSERT INTO webos_fleet.layout
SELECT prefix||'_'||r.relation,r.relation,storage.field,storage.member_key,storage.multiple FROM webos_fleet.layout r
CROSS JOIN (VALUES('attachment','attachments','path',true),('photo','photo','@one',false),
    ('signature','signature','@one',false)) AS storage(prefix,field,member_key,multiple)
WHERE r.owner_relation IS NULL AND r.relation<>'settings';
INSERT INTO webos_fleet.layout
SELECT 'settings_'||lower(field),'settings',field,mode,mode<>'@one' FROM
    (VALUES ('company','@one'),('units','@one'),('dueSoon','@one'),('issues','@one'),('numbering','@one'),
        ('groups','id'),('vehicleStatuses','id'),('vehicleTypes','@value'),('fuelTypes','@value'),
        ('expenseTypes','@value'),('vehicleRenewalTypes','@value'),('contactRenewalTypes','@value'),
        ('serviceCategories','@value'),('partCategories','@value'),('partLocations','@value')) a(field,mode);

-- The top-level pair identifies the native record. Subsequent pairs identify,
-- for example, a particular answer on an inspection and a photo on that answer.
CREATE TABLE webos_fleet.fact_key (
    home text,item uuid,depot text,identity text[],relation text NOT NULL REFERENCES webos_fleet.layout,
    parent text[],owner_relation text,
    PRIMARY KEY(home,item,depot,identity),UNIQUE(home,item,depot,identity,relation),
    FOREIGN KEY(home,item,depot) REFERENCES webos_fleet.depot_key,
    FOREIGN KEY(relation,owner_relation) REFERENCES webos_fleet.layout(relation,owner_relation),
    FOREIGN KEY(home,item,depot,parent,owner_relation) REFERENCES webos_fleet.fact_key(home,item,depot,identity,relation),
    CHECK(cardinality(identity)>=2 AND cardinality(identity)%2=0 AND array_position(identity,NULL) IS NULL),
    CHECK((parent IS NULL)=(owner_relation IS NULL)),
    CHECK(CASE WHEN parent IS NULL THEN cardinality(identity)=2 ELSE parent=identity[1:cardinality(identity)-2] END)
);
CREATE TABLE webos_fleet.record_fact (
    home text,item uuid,depot text,identity text[] NOT NULL,relation text NOT NULL,
    since bigint CHECK(since>0),until bigint CHECK(until>since),attributes jsonb NOT NULL,
    PRIMARY KEY(home,item,depot,relation,identity,since),
    FOREIGN KEY(home,item,depot,identity,relation) REFERENCES webos_fleet.fact_key(home,item,depot,identity,relation),
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
) PARTITION BY LIST(relation);
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT relation FROM webos_fleet.layout LOOP
        EXECUTE format('CREATE TABLE webos_fleet.%I PARTITION OF webos_fleet.record_fact FOR VALUES IN (%L)',
            'fact_'||lower(r.relation),r.relation);
        EXECUTE format('ALTER TABLE webos_fleet.%I ENABLE ROW LEVEL SECURITY','fact_'||lower(r.relation));
    END LOOP;
END;
$$;
CREATE UNIQUE INDEX active_fleet_fact ON webos_fleet.record_fact(home,item,depot,relation,identity) WHERE until IS NULL;
CREATE TABLE webos_fleet.record_position (
    home text,item uuid,depot text,identity text[],since bigint CHECK(since>0),until bigint CHECK(until>since),
    pos integer NOT NULL CHECK(pos>0), PRIMARY KEY(home,item,depot,identity,since),
    FOREIGN KEY(home,item,depot,identity) REFERENCES webos_fleet.fact_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX active_fleet_order ON webos_fleet.record_position(home,item,depot,identity) WHERE until IS NULL;

CREATE TABLE webos_fleet.link_type (
    relation text REFERENCES webos_fleet.layout,field text,target_collection text NOT NULL,
    required boolean NOT NULL DEFAULT false,PRIMARY KEY(relation,field),UNIQUE(relation,field,target_collection)
);
INSERT INTO webos_fleet.link_type VALUES
    ('vehicles','operatorId','contacts',false),('assignments','vehicleId','vehicles',true),
    ('assignments','contactId','contacts',true),('fuel','vehicleId','vehicles',true),('fuel','vendorId','vendors',false),
    ('expenses','vehicleId','vehicles',true),('expenses','vendorId','vendors',false),
    ('issues','vehicleId','vehicles',true),('issues','assigneeId','contacts',false),
    ('inspections','vehicleId','vehicles',true),('inspections','formId','inspectionForms',true),('program_schedule','taskId','serviceTasks',true),
    ('reminders','vehicleId','vehicles',true),('renewals','vehicleId','vehicles',false),('renewals','contactId','contacts',false),
    ('serviceEntries','vehicleId','vehicles',true),('workOrders','vehicleId','vehicles',true),
    ('purchaseOrders','vendorId','vendors',false),('serviceEntries','vendorId','vendors',false),
    ('workOrders','vendorId','vendors',false),('workOrders','assigneeId','contacts',false),
    ('work_part','partId','parts',false),('service_part','partId','parts',false),('purchase_line','partId','parts',false),
    ('form_vehicle','@value','vehicles',true),('program_vehicle','@value','vehicles',true);
CREATE TABLE webos_fleet.record_link (
    home text,item uuid,depot text,identity text[],relation text NOT NULL,field text,target_collection text NOT NULL,
    target_id text NOT NULL,since bigint CHECK(since>0),until bigint CHECK(until>since),
    PRIMARY KEY(home,item,depot,identity,field,since),
    FOREIGN KEY(home,item,depot,identity,relation) REFERENCES webos_fleet.fact_key(home,item,depot,identity,relation),
    FOREIGN KEY(relation,field,target_collection) REFERENCES webos_fleet.link_type(relation,field,target_collection),
    FOREIGN KEY(home,item,depot,target_collection,target_id) REFERENCES webos_fleet.record_key,
    FOREIGN KEY(home,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(home,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX active_fleet_link ON webos_fleet.record_link(home,item,depot,identity,field) WHERE until IS NULL;
ALTER TABLE webos_fleet.layout ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.fact_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.record_fact ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.record_position ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.link_type ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.record_link ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_fleet.member_id(doc jsonb,mode text,idx bigint) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE k text;
BEGIN
    IF mode='@one' THEN RETURN '1'; END IF;
    IF mode='@ordinal' THEN RETURN idx::text; END IF;
    IF mode='@value' THEN
        IF jsonb_typeof(doc)='string' THEN k:=doc#>>'{}'; END IF;
    ELSIF jsonb_typeof(doc->mode)='string' THEN k:=doc->>mode; END IF;
    IF k IS NULL OR k='' OR octet_length(k)>1024 THEN RAISE EXCEPTION 'Invalid Fleet member key' USING ERRCODE='22023'; END IF;
    RETURN k;
END;
$$;
CREATE FUNCTION webos_fleet.members(doc jsonb,is_list boolean)
RETURNS SETOF jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
    IF doc IS NULL OR doc='null' THEN RETURN; END IF;
    IF is_list THEN RETURN QUERY SELECT * FROM jsonb_array_elements(doc);
    ELSIF jsonb_typeof(doc)='object' THEN RETURN NEXT doc;
    ELSE RAISE EXCEPTION 'Invalid Fleet subrecord' USING ERRCODE='22023'; END IF;
END;
$$;
CREATE FUNCTION webos_fleet.split_records(book jsonb)
RETURNS TABLE(identity text[],relation text,parent text[],pos bigint,data jsonb)
LANGUAGE SQL STABLE SET search_path=pg_catalog AS $$
    WITH RECURSIVE nodes AS (
        SELECT ARRAY[l.field,webos_fleet.member_id(a.doc,l.member_key,a.n)] AS path,l.relation,
            NULL::text[] AS parent,a.n,a.doc
        FROM webos_fleet.layout l CROSS JOIN LATERAL webos_fleet.members(
            CASE WHEN l.relation='settings' THEN book->'settings' ELSE book->'collections'->l.field END,l.multiple)
            WITH ORDINALITY a(doc,n) WHERE l.owner_relation IS NULL
        UNION ALL
        SELECT p.path||ARRAY[l.field,webos_fleet.member_id(a.doc,l.member_key,a.n)],l.relation,p.path,a.n,a.doc
        FROM nodes p JOIN webos_fleet.layout l ON l.owner_relation=p.relation
        CROSS JOIN LATERAL webos_fleet.members(p.doc->l.field,l.multiple) WITH ORDINALITY a(doc,n)
    ) SELECT * FROM nodes
$$;
CREATE FUNCTION webos_fleet.scalar_attributes(doc jsonb,rel text,mode text) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE out jsonb; k text; v jsonb;
BEGIN
    IF mode='@value' THEN RETURN '{}'; END IF;
    IF jsonb_typeof(doc) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid Fleet record in %',rel USING ERRCODE='22023'; END IF;
    out:=CASE WHEN mode LIKE '@%' THEN doc ELSE doc-mode END;
    FOR k,v IN SELECT * FROM jsonb_each(out) LOOP
        IF jsonb_typeof(v) IN ('array','object') THEN
            IF NOT EXISTS(SELECT FROM webos_fleet.layout l WHERE (l.owner_relation,l.field)=(rel,k) AND l.multiple=(jsonb_typeof(v)='array')) THEN
                RAISE EXCEPTION 'Unexpected nested field %.%',rel,k USING ERRCODE='22023';
            END IF;
            out:=jsonb_set(out,ARRAY[k],CASE WHEN jsonb_typeof(v)='array' THEN '[]'::jsonb ELSE '{}'::jsonb END);
        END IF;
    END LOOP;
    RETURN out;
END;
$$;
CREATE FUNCTION webos_fleet.save_records(who text,file_id uuid,site text,edition bigint,book jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE facts jsonb; links jsonb; ids jsonb;
BEGIN
    IF jsonb_typeof(book->'collections') IS DISTINCT FROM 'object' OR jsonb_typeof(book->'settings') IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Invalid Fleet collections or settings';
    END IF;
    IF EXISTS(SELECT FROM webos_fleet.layout l WHERE l.owner_relation IS NULL AND l.relation<>'settings'
        AND jsonb_typeof(book->'collections'->l.field) IS DISTINCT FROM 'array')
       OR EXISTS(SELECT FROM jsonb_object_keys(book->'collections') k WHERE k<>'meters' AND NOT EXISTS(
        SELECT FROM webos_fleet.layout l WHERE l.owner_relation IS NULL AND l.relation=k AND l.relation<>'settings')) THEN
        RAISE EXCEPTION 'Unknown or missing Fleet collection';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(book->'collections'->'vehicles') v
        WHERE jsonb_typeof(v->'name') IS DISTINCT FROM 'string' OR trim(v->>'name')='') THEN
        RAISE EXCEPTION 'A Fleet vehicle needs a name';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(book->'collections'->'serviceEntries') e WHERE jsonb_typeof(e->'date') IS DISTINCT FROM 'string')
        OR EXISTS(SELECT FROM jsonb_array_elements(book->'collections'->'renewals') e WHERE
            CASE WHEN e->>'kind'='contact' THEN coalesce(e->>'contactId','')='' ELSE coalesce(e->>'vehicleId','')='' END) THEN
        RAISE EXCEPTION 'Invalid service date or renewal owner';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(book->'collections'->'assignments') a
        WHERE jsonb_typeof(a->'start') IS DISTINCT FROM 'string' OR a->>'start' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        OR (a->>'start')::date IS NULL OR (coalesce(a->>'end','')<>'' AND (a->>'end' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        OR (a->>'end')::date < (a->>'start')::date))) THEN RAISE EXCEPTION 'Invalid assignment dates'; END IF;
    IF EXISTS(WITH period AS (SELECT a->>'start' AS first_day,max(coalesce(nullif(a->>'end',''),'9999-12-31'))
        OVER (PARTITION BY a->>'vehicleId' ORDER BY a->>'start',a->>'id' ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS previous_end
        FROM jsonb_array_elements(book->'collections'->'assignments') a)
        SELECT FROM period WHERE first_day<=previous_end) THEN RAISE EXCEPTION 'Overlapping assignments for the same vehicle'; END IF;
    PERFORM webos_fleet.save_meters(who,file_id,site,edition,book->'collections');
    SELECT jsonb_object_agg(k,coalesce((SELECT jsonb_object_agg(r->>'id',true) FROM jsonb_array_elements(v) r),'{}'))
        INTO ids FROM jsonb_each(book->'collections') c(k,v);
    INSERT INTO webos_fleet.record_key SELECT who,file_id,site,c.k,r.k FROM jsonb_each(ids)c(k,v)
        CROSS JOIN LATERAL jsonb_object_keys(c.v) r(k) ON CONFLICT DO NOTHING;
    WITH input AS MATERIALIZED (SELECT * FROM webos_fleet.split_records(book)),
    prepared AS (SELECT i.*,l.owner_relation,webos_fleet.scalar_attributes(i.data,i.relation,l.member_key) AS attrs,
        coalesce((SELECT jsonb_object_agg(t.field,CASE WHEN t.field='@value' THEN i.data ELSE i.data->t.field END)
          FROM webos_fleet.link_type t WHERE t.relation=i.relation AND (t.required OR
            coalesce(i.data->>t.field,'')<>'')),'{}') AS refs FROM input i JOIN webos_fleet.layout l USING(relation))
    SELECT coalesce(jsonb_agg(jsonb_build_object('identity',identity,'parent',parent,'relation',relation,'owner',owner_relation,
        'pos',pos,'attrs',attrs-ARRAY(SELECT k FROM jsonb_object_keys(refs) k),'refs',refs)),'[]') INTO facts FROM prepared;
    IF EXISTS(SELECT FROM jsonb_to_recordset(facts) f(identity text[]) GROUP BY identity HAVING count(*)>1) THEN
        RAISE EXCEPTION 'Repeated Fleet record or collection member';
    END IF;
    SELECT coalesce(jsonb_agg(jsonb_build_object('identity',f.identity,'relation',f.relation,'field',t.field,
        'collection',t.target_collection,'target',v)),'[]') INTO links FROM jsonb_to_recordset(facts) f(identity text[],relation text,refs jsonb)
        CROSS JOIN LATERAL jsonb_each(f.refs) x(k,v) JOIN webos_fleet.link_type t ON (t.relation,t.field)=(f.relation,x.k);
    IF EXISTS(SELECT FROM jsonb_to_recordset(links) x(collection text,target jsonb)
        WHERE jsonb_typeof(x.target) IS DISTINCT FROM 'string' OR NOT coalesce((ids->x.collection) ? (x.target#>>'{}'),false)) THEN
        RAISE EXCEPTION 'Fleet record points outside its current depot';
    END IF;
    -- Parent keys and their children are inserted in one statement. The FK is
    -- checked after the statement so input order cannot influence acceptance.
    INSERT INTO webos_fleet.fact_key SELECT who,file_id,site,x.identity,x.relation,x.parent,x.owner
        FROM jsonb_to_recordset(facts) x(identity text[],relation text,parent text[],owner text) ON CONFLICT DO NOTHING;

    UPDATE webos_fleet.record_fact f SET until=edition WHERE (f.home,f.item,f.depot)=(who,file_id,site) AND f.until IS NULL
        AND NOT EXISTS(SELECT FROM jsonb_to_recordset(facts)x(identity text[],relation text,attrs jsonb)
            WHERE (x.identity,x.relation,x.attrs)=(f.identity,f.relation,f.attributes));
    INSERT INTO webos_fleet.record_fact(home,item,depot,identity,relation,since,attributes)
        SELECT who,file_id,site,x.identity,x.relation,edition,x.attrs FROM jsonb_to_recordset(facts)x(identity text[],relation text,attrs jsonb)
        WHERE NOT EXISTS(SELECT FROM webos_fleet.record_fact f WHERE (f.home,f.item,f.depot,f.relation,f.identity)=
            (who,file_id,site,x.relation,x.identity) AND f.until IS NULL);
    UPDATE webos_fleet.record_position p SET until=edition WHERE (p.home,p.item,p.depot)=(who,file_id,site) AND p.until IS NULL
        AND NOT EXISTS(SELECT FROM jsonb_to_recordset(facts)x(identity text[],pos integer) WHERE (x.identity,x.pos)=(p.identity,p.pos));
    INSERT INTO webos_fleet.record_position(home,item,depot,identity,since,pos)
        SELECT who,file_id,site,x.identity,edition,x.pos FROM jsonb_to_recordset(facts)x(identity text[],pos integer)
        WHERE NOT EXISTS(SELECT FROM webos_fleet.record_position p WHERE (p.home,p.item,p.depot,p.identity)=(who,file_id,site,x.identity) AND p.until IS NULL);
    UPDATE webos_fleet.record_link a SET until=edition WHERE (a.home,a.item,a.depot)=(who,file_id,site) AND a.until IS NULL
        AND NOT EXISTS(SELECT FROM jsonb_to_recordset(links)x(identity text[],field text,target text)
            WHERE (x.identity,x.field,x.target)=(a.identity,a.field,a.target_id));
    INSERT INTO webos_fleet.record_link(home,item,depot,identity,relation,field,target_collection,target_id,since)
        SELECT who,file_id,site,x.identity,x.relation,x.field,x.collection,x.target,edition
        FROM jsonb_to_recordset(links)x(identity text[],relation text,field text,collection text,target text)
        WHERE NOT EXISTS(SELECT FROM webos_fleet.record_link a WHERE (a.home,a.item,a.depot,a.identity,a.field)=(who,file_id,site,x.identity,x.field)
            AND a.until IS NULL);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid Fleet depot: %',SQLERRM USING ERRCODE='22023';
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_fleet FROM PUBLIC;
COMMIT;
