# Fleet project records

The Fleet silo owns its domain tables, validation and export functions. WebOS Storage owns the authenticated file identity, accepted revision, access checks and generated-file receipt. Migration 003 registers the native `.fleet` reader and writer as `fleet/1-json-1`. Opening an accepted revision produces the editable project from its database facts. The Files content store retains original attachment bytes by SHA-256.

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

## Depots, assignments and workshop records

The keys below include the owning WebOS home and Files item. For a fact with a revision interval, at most one interval stays open for the same key.

| Relation | Key and dependency |
| --- | --- |
| `project_edition` | A project and revision determine its native project ID and whether its document includes an additional-depots list. |
| `depot_profile` | A depot at a revision has one name, zone and position in this project. |
| `fact_key` and `record_fact` | A depot, collection and native ID identify a top-level entity. Nested facts add their owning entity, field and member ID to that key. A contact's role is independent of its license. An answer belongs to a particular inspection and item. A photo belongs to that answer. Each fact stores its scalar fields and markers for present child collections. |
| `record_position` | An ordered member and revision determine one ordinal relative to its parent. Reordering preserves the member's identity. |
| `record_link` | A fact and its reference field determine the typed target in the same depot. For example, an assignment links its particular vehicle and operator over a date interval. |
| `evidence_file` | Within a depot, a native attachment path and revision determine one content digest. Separate references can point to the same original. |

Migration 002 declares the supported collection relationships, including contact roles, inspection answers, workshop parts and purchase lines. Migration 003 assembles them for the requested revision, preserving array order and missing or explicitly null fields. Files validates a submitted document and confirms the digest of the generated edition. The source document and the generated edition can have different whitespace. Team operations use WebOS membership, purpose-specific grants and the Files revision checks. [Native project regressions](tests/native.py)

Migration 004 links a driver handover reading to its depot, assignment and start or end. A single assignment can produce both readings. Each phase must identify the assignment's vehicle and calendar date. The exporter preserves the editor's suffixed source identifiers, including for assignment IDs that already contain hyphens.

## Delivery attempts

Migration 005 uses the assignment as the parent of a stop. Within a depot project the assignment and stop ID identify one order reference, destination and planned day. Each stop can have multiple events. The event ID belongs to its specific stop, independent of its display position. Assignment vehicle and operator references continue to use the existing depot-scoped keys. The existing export reconstructs stops and events under their exact parent and preserves the bytes of earlier accepted revisions.

The Files write checks planned days and event instants against the operator assignment in the depot time zone (UTC for an unnamed depot). A failure requires a reason. A retry begins with another departure. A delivered stop needs the driver's receipt reference. The stop and accepted event history are retained on subsequent writes to the same project. The server records the account that accepted each file revision, including an import of pre-existing history. A receipt reference records a driver report. Customer acknowledgment, robot scans and settlement have separate business authority.
