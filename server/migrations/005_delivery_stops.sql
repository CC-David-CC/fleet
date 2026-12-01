BEGIN;
-- The existing per-depot fact, parent, order and revision keys also apply to
-- stops on an assignment and events on a stop. Older assignments omit both.
INSERT INTO webos_fleet.layout VALUES
    ('delivery_stop','assignments','deliveryStops','id',true),
    ('delivery_event','delivery_stop','events','id',true);
CREATE TABLE webos_fleet.fact_delivery_stop PARTITION OF webos_fleet.record_fact FOR VALUES IN ('delivery_stop');
CREATE TABLE webos_fleet.fact_delivery_event PARTITION OF webos_fleet.record_fact FOR VALUES IN ('delivery_event');
ALTER TABLE webos_fleet.fact_delivery_stop ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_fleet.fact_delivery_event ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_fleet.check_stops(assignment jsonb, zone text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE stop jsonb; event jsonb; previous text; last_time timestamptz; event_time timestamptz; local_day date;
BEGIN
    FOR stop IN SELECT value FROM jsonb_array_elements(assignment->'deliveryStops') LOOP
        IF jsonb_typeof(stop) IS DISTINCT FROM 'object' OR stop-ARRAY['id','orderRef','destination','plannedDate','events']<>'{}'
            OR EXISTS(SELECT FROM unnest(ARRAY['id','orderRef','destination','plannedDate']) k
                WHERE jsonb_typeof(stop->k) IS DISTINCT FROM 'string' OR stop->>k !~ '[^[:space:]]')
            OR jsonb_typeof(stop->'events') IS DISTINCT FROM 'array' OR stop->>'plannedDate' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
            RAISE EXCEPTION 'Invalid delivery stop';
        END IF;
        local_day:=(stop->>'plannedDate')::date;
        IF local_day < (assignment->>'start')::date OR local_day > nullif(assignment->>'end','')::date THEN
            RAISE EXCEPTION 'Planned stop falls outside the assignment';
        END IF;
        previous:='planned';
        last_time:=NULL;
        FOR event IN SELECT value FROM jsonb_array_elements(stop->'events') LOOP
            IF jsonb_typeof(event) IS DISTINCT FROM 'object' OR event-ARRAY['id','kind','at','note']<>'{}'
                OR EXISTS(SELECT FROM unnest(ARRAY['id','kind','at','note']) k WHERE jsonb_typeof(event->k) IS DISTINCT FROM 'string')
                OR event->>'id' !~ '[^[:space:]]' OR event->>'at' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$'
                OR NOT (CASE WHEN previous IN ('planned','failed') THEN event->>'kind'='departed'
                       WHEN previous='departed' THEN event->>'kind' IN ('delivered','failed') ELSE false END)
                OR (event->>'kind'<>'departed' AND event->>'note' !~ '[^[:space:]]') THEN
                RAISE EXCEPTION 'Invalid delivery event, sequence or evidence';
            END IF;
            event_time:=(event->>'at')::timestamptz;
            local_day:=(event_time AT TIME ZONE zone)::date;
            IF to_char(event_time AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>event->>'at'
                OR event_time<=last_time OR local_day < (assignment->>'start')::date OR local_day > nullif(assignment->>'end','')::date THEN
                RAISE EXCEPTION 'Delivery time outside the assignment or sequence';
            END IF;
            last_time:=event_time;
            previous:=event->>'kind';
        END LOOP;
    END LOOP;
END;
$$;

CREATE FUNCTION webos_fleet.write_dispatch(who text,file_id uuid,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE site record; assignment jsonb;
BEGIN
    FOR site IN SELECT doc->'collections' AS collections, coalesce(doc#>>'{depot,zone}','UTC') AS zone
        UNION ALL SELECT entry#>'{document,collections}',entry#>>'{depot,zone}' FROM jsonb_array_elements(doc->'depots') entry LOOP
        FOR assignment IN SELECT value FROM jsonb_array_elements(site.collections->'assignments') WHERE value ? 'deliveryStops' LOOP
            PERFORM webos_fleet.check_stops(assignment,site.zone);
        END LOOP;
    END LOOP;
    PERFORM webos_fleet.write_native(who,file_id,edition,doc);
    -- The native writer closes intervals only for modified or removed facts.
    -- A failed test here rolls back this entire Files write, including its links.
    IF EXISTS(SELECT FROM webos_fleet.fact_delivery_event e WHERE (e.home,e.item,e.until)=(who,file_id,edition)) THEN
        RAISE EXCEPTION 'Accepted delivery events cannot be removed or changed';
    END IF;
    IF EXISTS(SELECT FROM webos_fleet.fact_delivery_event e WHERE (e.home,e.item)=(who,file_id) AND e.since<edition
        AND (EXISTS(SELECT FROM webos_fleet.record_position p WHERE (p.home,p.item,p.depot,p.identity,p.until)=
                (who,file_id,e.depot,e.identity,edition))
          OR EXISTS(SELECT FROM webos_fleet.fact_delivery_stop s WHERE (s.home,s.item,s.depot,s.identity,s.until)=
                (who,file_id,e.depot,e.identity[1:4],edition))
          OR EXISTS(SELECT FROM webos_fleet.record_link l WHERE (l.home,l.item,l.depot,l.identity,l.until)=
                (who,file_id,e.depot,e.identity[1:2],edition) AND l.field IN ('vehicleId','contactId')))) THEN
        RAISE EXCEPTION 'Accepted delivery event order, stop, vehicle and operator must be retained';
    END IF;
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid Fleet dispatch: %',SQLERRM USING ERRCODE='22023';
END;
$$;

UPDATE webos_files.project_codec SET writer='write_dispatch' WHERE codec='fleet/1-json-1';
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_fleet FROM PUBLIC;
COMMIT;
