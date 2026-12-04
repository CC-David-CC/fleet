# Fleet for WebOS

Signed-in dispatchers can open and save a Fleet project directly from the app. PostgreSQL keeps the accepted depot, vehicle, assignment and delivery facts. Download generates its editable `.fleet` backup. Open from My files still accepts a named book. Loading scans work with either entry and use only the assigned business, stop, package and account. Guest books use the existing temporary Files session.

Open **Management → Assets & Inventory → Fleet** to manage vehicles, driver assignments, delivery stops, inspections, service history, fuel, parts, and attachments.

On ksu.codes, Fleet is in restricted preview for enrolled test accounts. Save and reopen an editable `.fleet` project in **My files**. PostgreSQL stores accepted project records and reconstructs the file when it is opened or exported. The local viewer also supports temporary guest Files.

Under **Vehicles → Delivery stops**, plan a stop on a driver assignment, record departure, and report a failed delivery or enter a delivery receipt reference. A second departure starts a retry. The project keeps the first failure after a later successful delivery. Dispatchers can grant a worker read or edit access to a saved project through **Team projects**.

Name the default fleet and add depots in the depot bar. Each depot keeps its own vehicles, log history, attachments, calendar, and currency. Switch depots to use the standard Fleet screens, or export a depot report with costs in their original currencies. All depots reopen from the same project.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The editor runs in JavaScript and uses WebOS Desktop and Files. [Integration and physical phone replay](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/fleet) · [MIT license](LICENSE) · [Third-party notices](public/legal)
