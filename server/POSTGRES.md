# Fleet project records

The Fleet silo owns its domain tables, validation and export functions. WebOS Storage owns the authenticated file identity, accepted revision, access checks and generated-file receipt. The current migration covers meter history. The complete `.fleet` reader and writer still need the remaining collections, settings, depot profiles and attachments before registration.

## Meter history

A depot key identifies one depot within a particular owner's Files project. A native record ID is unique within its collection and depot. Identical truck and reading IDs in two depots have independent histories.

| Relation | Key and dependency |
| --- | --- |
| `depot_key` | The owning subject, file ID and depot ID identify a depot. The original unnamed depot uses the empty key. |
| `record_key` | The depot, collection and native ID identify a record across its revisions. Keys remain available to historical observations. |
| `meter_observation` | A reading in a particular depot and its first accepted revision determine the vehicle, date, value, source and annotations for that interval. A sourced reading references one local fuel entry, service entry or inspection. At most one current reading references a particular source. |
| `meter_position` | A reading and revision interval determine its position in the depot's ordered list. An accepted reorder writes only the changed positions. |

A single observation can have one source. Attaching that source to the reading preserves which inspection produced which number. The writer checks references against the submitted depot as well as enforcing scoped foreign keys. A removed vehicle or a matching ID in a neighboring depot cannot satisfy a current reference.

The writer closes only the facts that changed. Revision intervals include their lower bound and exclude their upper bound. The exporter joins each reading to its own position as of the requested revision. Reordering, correcting, voiding or retiring a reading preserves earlier accepted exports. Decimal meter values use PostgreSQL `numeric`. A missing optional annotation and an explicit JSON null retain their distinct meanings.

The private test adapter registers `.meterqa` inside the qualification fixture to exercise the production Files contract before the complete Fleet project is registered. The test uses the opening and reference records from the wholesale-honey ZIP and a second depot with colliding IDs. [Domain regression](tests/meter_history.py)
