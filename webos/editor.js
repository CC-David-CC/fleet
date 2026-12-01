import '../src/styles/tokens.css';
import '../src/styles/base.css';
import '../src/styles/components.css';
import '../src/styles/shell.css';
import '../src/styles/views.css';
import '../src/styles/print.css';
import { app } from '../src/app.js';
import { createMemoryBackend } from '../src/core/backend.js';
import { availableDepotProfile, projectDepotDocuments } from '../src/core/depots.js';
import { setMoneyDefaults } from '../src/core/money.js';
import { validateDeliveryStops } from '../src/core/delivery.js';
import { validateProjectRecords } from '../src/core/project.js';
import { bucketOf, COLLECTIONS } from '../src/core/schema.js';
import { CURRENCIES } from '../src/core/settings.js';
import { createStore } from '../src/core/store.js';
import { recordFiles, replaceProjectFiles, projectFileBytes } from '../src/files.js';
import { depotTools } from '../src/ui/depots.js';
import { buildShell } from '../src/ui/shell.js';
import { initTheme } from '../src/ui/theme.js';
import { startViews } from '../src/ui/viewhost.js';

async function prepareDepot(profile, document) {
  const files = new Map();
  if (document) {
    validateProjectRecords(document.collections, profile?.zone);
    if (!document.settings || typeof document.settings !== 'object' || Array.isArray(document.settings)) {
      throw new Error('Invalid Fleet settings.');
    }
    const { currency } = document.settings;
    if (currency !== undefined && (typeof currency !== 'string' || !/^[A-Z]{3}$/.test(currency))) {
      throw new Error('Invalid Fleet currency.');
    }
    for (const list of Object.values(document.collections)) {
      for (const record of list) {
        for (const attachment of recordFiles(record)) {
          const { path, size, type } = attachment;
          const encoded = document.files?.[path];
          if (typeof path !== 'string' || !/^files\/[\w-]+\/[^/]+$/.test(path) || typeof encoded !== 'string') {
            throw new Error('Invalid Fleet attachment reference.');
          }
          const bytes = Uint8Array.fromBase64(encoded);
          if (bytes.length !== size || bytes.toBase64() !== encoded) throw new Error('Invalid Fleet attachment bytes.');
          files.set(path, new Blob([bytes], { type }));
        }
      }
    }
    if (files.size !== Object.keys(document.files ?? {}).length) throw new Error('Unreferenced Fleet attachment.');
  }

  const store = createStore({ backend: createMemoryBackend(document ?? {}, { bucketOf }) });
  await store.init();
  return { profile, store, files };
}

async function depotSnapshot({ profile, store, files }) {
  const collections = structuredClone(Object.fromEntries(COLLECTIONS.map((name) => [name, store.all(name)])));
  for (const assignment of collections.assignments) validateDeliveryStops(assignment, profile?.zone);
  const settings = structuredClone(store.state.settings);
  const paths = new Set();
  for (const list of Object.values(collections)) {
    for (const record of list) for (const attachment of recordFiles(record)) paths.add(attachment.path);
  }
  const entries = await Promise.all([...paths].map(async (path) => [path, await projectFileBytes(path, files)]));
  return { collections, settings, files: Object.fromEntries(entries) };
}

window.mountJsonProject({
  app: 'fleet',
  version: 1,
  async prepare(doc, identity) {
    const depots = [];
    for (const { profile, document } of projectDepotDocuments(doc)) {
      depots.push(await prepareDepot(profile, document));
    }
    let active;
    let shell;
    let views;
    let changed;
    const subscriptions = new Map();

    function switchDepot(depot) {
      views?.dispose();
      shell?.dispose();
      app.env = 'webos';
      app.depot = depot.profile;
      app.store = depot.store;
      app.user = { username: identity.displayName, uuid: identity.owner };
      replaceProjectFiles(depot.files);
      if (active !== depot) history.replaceState({}, '', location.pathname + location.search + '#/vehicles');
      active = depot;
      initTheme();
      setMoneyDefaults({ currency: depot.store.state.settings.currency });
      if (!subscriptions.has(depot)) {
        const unsubscribe = depot.store.subscribe((names) => {
          if (active === depot && names.has('settings')) setMoneyDefaults({ currency: depot.store.state.settings.currency });
          for (const name of names) {
            if (name !== 'sync') { changed(); break; }
          }
        });
        subscriptions.set(depot, unsubscribe);
      }
      shell = buildShell({ depotTools: depotTools(depots, depot, { canLeave: () => views.canLeave(), switchDepot, saveDepot }) });
      document.querySelector('#app').replaceChildren(shell.root);
      views = startViews(shell.main);
    }

    async function saveDepot(existing, fields) {
      const profile = availableDepotProfile(depots, existing, fields);
      if (existing) {
        existing.profile = profile;
        changed();
        switchDepot(existing);
        return;
      }
      if (!CURRENCIES.includes(fields.currency)) throw new Error('Choose a supported currency.');
      const site = await prepareDepot(profile, null);
      site.store.saveSettings({ currency: fields.currency });
      depots.push(site);
      changed();
      switchDepot(site);
    }

    return {
      activate(onChange) {
        changed = onChange;
        switchDepot(depots[0]);
      },
      async snapshot() {
        const [primary, ...rest] = await Promise.all(depots.map(async (depot) => ({
          depot: depot.profile, document: await depotSnapshot(depot),
        })));
        return {
          ...primary.document,
          ...(primary.depot ? { depot: primary.depot } : {}),
          ...(rest.length ? { depots: rest } : {}),
        };
      },
      dispose() {
        for (const unsubscribe of subscriptions.values()) unsubscribe();
        views.dispose();
        shell.dispose();
      },
    };
  },
});
