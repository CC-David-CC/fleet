# Fleet for WebOS

Open **Office → Fleet** to manage vehicles, inspections, service history, fuel, parts, and attachments.

Save an editable `.fleet` file in **My files** and reopen it from Files. Anon fleet files are temporary within the guest session.

Name the default fleet and add depots in the depot bar. Each depot keeps its own vehicles, log history, attachments, calendar, and currency. Switch depots to use the standard Fleet screens, or export a depot report with costs in their original currencies. All depots reopen from the same project.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The editor runs in JavaScript and uses WebOS Desktop and Files. [Integration and physical phone replay](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/fleet) · [MIT license](LICENSE) · [Third-party notices](public/legal)
