BEGIN;

-- Scan submission still requires an active package assignment. Only the
-- dispatcher’s app eligibility changes when Fleet is released.

CREATE OR REPLACE FUNCTION webos_fleet.loading_scan(team uuid,assignment uuid,request uuid,barcode text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_teams.actor('replace'); a webos_fleet.scanner_assignment; p webos_teams.project; t webos_fleet.scan_target;
    receipt webos_fleet.scan_receipt;
BEGIN
    PERFORM pg_advisory_xact_lock(4831,0);
    SELECT * INTO a FROM webos_fleet.scanner_assignment s WHERE (s.business,s.id,s.scanner)=(team,assignment,who);
    IF NOT FOUND THEN RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501'; END IF;
    p:=webos_teams.assigned_project(team,a.project,'fleet','fleet.record-loading-scan','replace');
    SELECT * INTO STRICT a FROM webos_fleet.scanner_assignment s WHERE s.id=assignment;
    SELECT * INTO STRICT t FROM webos_fleet.scan_target target WHERE target.id=a.target;
    IF a.revoked_at IS NOT NULL OR a.expires_at<=clock_timestamp() OR (t.home,t.item) IS DISTINCT FROM (p.owner_subject,p.item)
        OR NOT EXISTS(SELECT FROM webos_fleet.fact_delivery_stop d WHERE (d.home,d.item,d.depot,d.identity,d.since)=(t.home,t.item,t.depot,t.stop,a.stop_since) AND d.until IS NULL)
        OR NOT webos_files.app_available_to('fleet',p.owner_subject) THEN
        RAISE EXCEPTION 'Scanner assignment unavailable' USING ERRCODE='42501';
    END IF;
    IF barcode IS DISTINCT FROM t.barcode OR request IS NULL THEN RAISE EXCEPTION 'Unexpected package scan' USING ERRCODE='22023'; END IF;
    SELECT * INTO receipt FROM webos_fleet.scan_receipt r WHERE r.target=t.id;
    IF FOUND THEN
        IF (receipt.assignment,receipt.request_id) IS DISTINCT FROM (assignment,request) THEN
            RAISE EXCEPTION 'Package already scanned' USING ERRCODE='WF409';
        END IF;
    ELSE
        IF NOT webos_fleet.stop_ready(t.home,t.item,t.depot,t.stop,a.stop_since) THEN
            RAISE EXCEPTION 'Loading is closed for this stop' USING ERRCODE='WF409';
        END IF;
        INSERT INTO webos_fleet.scan_receipt(target,assignment,request_id) VALUES(t.id,assignment,request) RETURNING * INTO receipt;
    END IF;
    RETURN jsonb_build_object('requestId',receipt.request_id,'recordedAt',receipt.recorded_at,'assignment',receipt.assignment);
END;
$$;

COMMIT;
