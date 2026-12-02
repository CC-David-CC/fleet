BEGIN;

-- A recorded dispatch event pins the edition that first accepted it. A
-- signed scan pins the stop as assigned, even after a later route correction.
CREATE VIEW webos_fleet.receipt_editions AS
    SELECT e.home AS subject,e.item,e.since AS ordinal FROM webos_fleet.fact_delivery_event e
    UNION ALL
    SELECT t.home,t.item,a.stop_since FROM webos_fleet.scan_receipt r
    JOIN webos_fleet.scanner_assignment a ON (a.target,a.id)=(r.target,r.assignment)
    JOIN webos_fleet.scan_target t ON t.id=r.target;
REVOKE ALL ON webos_fleet.receipt_editions FROM PUBLIC;

CREATE FUNCTION webos_fleet.purge_unreferenced_editions(who text,file_id uuid,kept bigint[])
RETURNS TABLE(ordinals bigint[],attachments text[],pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE prior_digests text[];
BEGIN
    DELETE FROM webos_fleet.scanner_assignment a USING webos_fleet.scan_target t
    WHERE (t.home,t.item,t.id)=(who,file_id,a.target)
      AND NOT EXISTS(SELECT FROM webos_fleet.scan_receipt r WHERE r.assignment=a.id);
    DELETE FROM webos_fleet.scan_target t WHERE (t.home,t.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM webos_fleet.scanner_assignment a WHERE a.target=t.id);

    SELECT array_agg(r.ordinal ORDER BY r.ordinal) INTO ordinals FROM webos_files.revision r
    WHERE (r.subject,r.id)=(who,file_id) AND NOT r.ordinal=ANY(kept);
    pending:=false;
    IF ordinals IS NULL THEN RETURN NEXT; RETURN; END IF;
    SELECT array_agg(DISTINCT e.digest) INTO prior_digests FROM webos_fleet.evidence_file e WHERE (e.home,e.item)=(who,file_id);

    PERFORM webos_files.prune_temporal_periods('webos_fleet.project_edition',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.depot_profile',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.record_fact',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.record_link',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.record_position',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.meter_observation',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.meter_position',who,file_id,kept,'home');
    PERFORM webos_files.prune_temporal_periods('webos_fleet.evidence_file',who,file_id,kept,'home');

    WITH RECURSIVE roots(depot,identity) AS (
        SELECT f.depot,f.identity FROM webos_fleet.record_fact f WHERE (f.home,f.item)=(who,file_id)
        UNION SELECT f.depot,f.identity FROM webos_fleet.record_link f WHERE (f.home,f.item)=(who,file_id)
        UNION SELECT f.depot,f.identity FROM webos_fleet.record_position f WHERE (f.home,f.item)=(who,file_id)
        UNION SELECT t.depot,t.stop FROM webos_fleet.scan_target t WHERE (t.home,t.item)=(who,file_id)
    ), referenced(depot,identity) AS (
        SELECT * FROM roots
        UNION
        SELECT f.depot,f.parent FROM referenced r JOIN webos_fleet.fact_key f
          ON (f.home,f.item,f.depot,f.identity)=(who,file_id,r.depot,r.identity)
        WHERE f.parent IS NOT NULL
    )
    DELETE FROM webos_fleet.fact_key f WHERE (f.home,f.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM referenced r WHERE (r.depot,r.identity)=(f.depot,f.identity));

    DELETE FROM webos_fleet.record_key k WHERE (k.home,k.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM webos_fleet.fact_key f WHERE (f.home,f.item,f.depot,f.identity)=
          (k.home,k.item,k.depot,ARRAY[k.collection,k.native_id]))
      AND NOT EXISTS(SELECT FROM webos_fleet.record_link f WHERE (f.home,f.item,f.depot,f.target_collection,f.target_id)=
          (k.home,k.item,k.depot,k.collection,k.native_id))
      AND NOT EXISTS(SELECT FROM webos_fleet.meter_observation m WHERE (m.home,m.item,m.depot)=(k.home,k.item,k.depot)
          AND (k.collection,k.native_id) IN (('meters',m.reading),('vehicles',m.vehicle),(m.source_collection,m.source_id)))
      AND NOT EXISTS(SELECT FROM webos_fleet.meter_position m WHERE (m.home,m.item,m.depot,'meters',m.reading)=
          (k.home,k.item,k.depot,k.collection,k.native_id));

    DELETE FROM webos_fleet.depot_key d WHERE (d.home,d.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM webos_fleet.depot_profile p WHERE (p.home,p.item,p.depot)=(d.home,d.item,d.depot))
      AND NOT EXISTS(SELECT FROM webos_fleet.fact_key f WHERE (f.home,f.item,f.depot)=(d.home,d.item,d.depot))
      AND NOT EXISTS(SELECT FROM webos_fleet.record_key r WHERE (r.home,r.item,r.depot)=(d.home,d.item,d.depot))
      AND NOT EXISTS(SELECT FROM webos_fleet.evidence_file e WHERE (e.home,e.item,e.depot)=(d.home,d.item,d.depot));

    SELECT array_agg(digest) INTO attachments FROM unnest(prior_digests) AS b(digest)
    WHERE NOT EXISTS(SELECT FROM webos_fleet.evidence_file e WHERE (e.home,e.item,e.digest)=(who,file_id,b.digest));
    RETURN NEXT;
END;
$$;

CREATE FUNCTION webos_fleet.purge_private_project(who text,file_id uuid) RETURNS text[]
LANGUAGE sql SET search_path=pg_catalog AS $$
    SELECT r.attachments FROM webos_fleet.purge_unreferenced_editions(who,file_id,'{}') r
$$;
REVOKE ALL ON FUNCTION webos_fleet.purge_private_project(text,uuid),
    webos_fleet.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function,receipt_editions,capture_full_project)
VALUES('fleet','webos_fleet','purge_private_project','purge_unreferenced_editions','webos_fleet.receipt_editions',false);

-- A lost response can be recovered with the original request ID while the
-- scanner's existing grant and expiry still allow it. This path is read-only.
CREATE OR REPLACE FUNCTION webos_fleet.loading_scan(team uuid,assignment uuid,request uuid,barcode text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_teams.actor('replace'); a webos_fleet.scanner_assignment; p webos_teams.project; t webos_fleet.scan_target;
    receipt webos_fleet.scan_receipt; retired boolean;
BEGIN
    PERFORM pg_advisory_xact_lock(4831,0);
    SELECT * INTO a FROM webos_fleet.scanner_assignment s WHERE (s.business,s.id,s.scanner)=(team,assignment,who);
    IF NOT FOUND THEN RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501'; END IF;
    SELECT * INTO STRICT t FROM webos_fleet.scan_target target WHERE target.id=a.target;
    retired:=EXISTS(SELECT FROM webos_ledger.retired r WHERE r.subject=t.home);
    IF retired THEN
        PERFORM FROM webos_teams.project p1 JOIN webos_teams.project_grant g USING(business,project)
        JOIN webos_teams.member m ON (m.business,m.subject)=(g.business,g.subject)
        WHERE (p1.business,p1.project,p1.kind,p1.owner_subject,p1.item)=(team,a.project,'fleet',t.home,t.item)
          AND (g.subject,g.command)=(who,'fleet.record-loading-scan') FOR SHARE OF p1,g,m;
        IF NOT FOUND THEN RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501'; END IF;
    ELSE
        p:=webos_teams.assigned_project(team,a.project,'fleet','fleet.record-loading-scan','replace');
        IF (t.home,t.item) IS DISTINCT FROM (p.owner_subject,p.item)
            OR NOT EXISTS(SELECT FROM webos_fleet.fact_delivery_stop d
                WHERE (d.home,d.item,d.depot,d.identity,d.since)=(t.home,t.item,t.depot,t.stop,a.stop_since) AND d.until IS NULL)
            OR NOT webos_files.app_available_to('fleet',p.owner_subject) THEN
            RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501';
        END IF;
    END IF;
    SELECT * INTO a FROM webos_fleet.scanner_assignment s WHERE s.id=assignment;
    IF NOT FOUND OR a.revoked_at IS NOT NULL OR a.expires_at<=clock_timestamp() THEN
        RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501';
    END IF;
    IF barcode IS DISTINCT FROM t.barcode OR request IS NULL THEN RAISE EXCEPTION 'Unexpected package scan' USING ERRCODE='22023'; END IF;
    SELECT * INTO receipt FROM webos_fleet.scan_receipt r WHERE r.target=t.id;
    IF FOUND THEN
        IF (receipt.assignment,receipt.request_id) IS DISTINCT FROM (assignment,request) THEN
            RAISE EXCEPTION 'Package already scanned' USING ERRCODE='WF409';
        END IF;
    ELSE
        IF retired THEN RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501'; END IF;
        IF NOT webos_fleet.stop_ready(t.home,t.item,t.depot,t.stop,a.stop_since) THEN
            RAISE EXCEPTION 'Loading is closed for this stop' USING ERRCODE='WF409';
        END IF;
        INSERT INTO webos_fleet.scan_receipt(target,assignment,request_id) VALUES(t.id,assignment,request) RETURNING * INTO receipt;
    END IF;
    RETURN jsonb_build_object('requestId',receipt.request_id,'recordedAt',receipt.recorded_at,'assignment',receipt.assignment);
END;
$$;

COMMIT;
