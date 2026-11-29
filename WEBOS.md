# Fleet on WebOS

Imported src/fleet and the root MIT license from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000, and npm run build. The lock, Lucide notices, icons and native views are packaged locally. The build includes the browser components and omits the upstream team and service workers.

webos/index.mjs supplies the Files mount. webos/editor.js uses the host's mountJsonProject lifecycle with the upstream partitioned memory backend, record store and native Fleet navigation. The .fleet project contains Fleet version 1 collections, settings and attachment bytes. The loader checks the collection inventory, record IDs, service vehicle links, attachment path and size before switching stores. Manual vehicle, service, work order, fuel, inventory, inspection, report and contact workflows run in the editor. Team hosting, invitation links, online VIN decoding and recall lookups are separate service candidates. Parts stock and work orders overlap Inventory and Field Service.

## Physical phone replay

1. From Office open Fleet. Add a vehicle. From its Service tab add a service entry with a note and reference. Save the service entry, then save the .fleet project to My files.
2. Close the app and reopen from Files in a fresh sign-in. Inspect the vehicle's service history, open the entry, edit the note, save the entry and save the file. Reopen it and check the revised note.
3. With an edit pending, try Save as using an existing filename. Verify the edit remains and save it to a free filename.
4. In a guest session add a vehicle. Save to temporary Files, close and reopen it. Verify a fresh guest session has a separate temporary folder.
