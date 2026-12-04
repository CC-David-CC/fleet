# Fleet on WebOS

Imported src/fleet and the root MIT license from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000, and npm run build. The lock, Lucide notices, icons and native views are packaged locally. The build includes the browser components and omits the upstream team and service workers.

`webos/index.mjs` supplies the Files mount. `webos/editor.js` uses the host's `mountJsonProject` lifecycle with the upstream partitioned memory backend, record store and Fleet navigation. The `.fleet` project contains Fleet version 1 collections, settings and attachment bytes. The loader checks the collection inventory, record IDs, service vehicle links, delivery event order, and attachment paths and sizes before switching stores.

The enrolled WebOS preview stores Fleet records in PostgreSQL and uses existing account, Files, and team project permissions. Dispatchers share a saved project and workers take a personal copy. The shared project accepts submissions only from workers with edit access and a current revision. Vehicle lookup, recall lookup, and external invitation links are separate service candidates. Parts stock and work orders overlap Inventory and Field Service. [PostgreSQL data model](server/POSTGRES.md)

## Physical phone replay

1. From Management → Assets & Inventory open Fleet. Add a vehicle. From its Service tab add a service entry with a note and reference. Save the service entry, then save the .fleet project to My files.
2. Close the app and reopen from Files in a fresh sign-in. Inspect the vehicle's service history, open the entry, edit the note, save the entry and save the file. Reopen it and check the revised note.
3. With an edit pending, try Save as using an existing filename. Verify the edit remains and save it to a free filename.
4. Under Vehicles → Delivery stops plan a stop on an assigned vehicle. Record departure, a failure with a reason, a second departure and a delivery receipt reference. Save, sign in again and reopen the project. Verify the accepted timeline contains all four events in order. On portrait layouts the link is under More.
5. In a guest session of the local viewer add a vehicle. Save to temporary Files, close and reopen it. Verify a fresh guest session has a separate temporary folder.
