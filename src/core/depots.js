import { costLines } from './costs.js';
import { today } from './dates.js';
import { newId } from './ids.js';

export function depotProfile({ name, zone }) {
  if (typeof name !== 'string' || !name.trim() || name.trim().length > 80) {
    throw new Error('Enter a depot name of up to 80 characters.');
  }
  if (typeof zone !== 'string' || (zone !== 'UTC' && !/^[a-z_]+(?:\/[a-z0-9_+.-]+)+$/i.test(zone))) {
    throw new Error('Enter an IANA time zone such as America/Los_Angeles or Asia/Tokyo.');
  }
  try { new Intl.DateTimeFormat('en', { timeZone: zone }); }
  catch { throw new Error('That time zone is not recognized.'); }
  return { name: name.trim(), zone };
}

export function availableDepotProfile(depots, current, fields) {
  const profile = depotProfile({ ...fields, zone: current?.profile?.zone ?? fields.zone });
  if (depots.some((depot) => depot !== current && depot.profile?.name.toLowerCase() === profile.name.toLowerCase())) {
    throw new Error('A depot with that name already exists.');
  }
  return { id: current?.profile?.id ?? newId(), ...profile };
}

export function projectDepotDocuments(doc) {
  if (!doc) return [{ profile: null, document: null }];
  const nested = doc.depots === undefined ? [] : doc.depots;
  if (!Array.isArray(nested) || (nested.length && !doc.depot)) throw new Error('Invalid Fleet depot list.');
  const ids = new Set();
  const names = new Set();
  function readProfile(value) {
    if (!value || typeof value.id !== 'string' || !value.id || ids.has(value.id)) {
      throw new Error('A depot identifier is missing or duplicated.');
    }
    const profile = depotProfile(value);
    const name = profile.name.toLowerCase();
    if (names.has(name)) throw new Error('A depot name is duplicated.');
    names.add(name);
    ids.add(value.id);
    return { id: value.id, ...profile };
  }

  return [
    { profile: doc.depot === undefined ? null : readProfile(doc.depot), document: doc },
    ...nested.map((entry) => {
      const profile = readProfile(entry?.depot);
      if (!entry.document || entry.document.depots !== undefined || entry.document.depot !== undefined) {
        throw new Error('Invalid nested depot document.');
      }
      return { profile, document: entry.document };
    }),
  ];
}

export function depotReport(depots, { from, to }, now = new Date()) {
  const within = (date) => date && (!from || date >= from) && (!to || date <= to);
  return depots.map(({ profile, store }) => {
    const vehicles = store.all('vehicles');
    const costs = { fuel: 0, service: 0, other: 0 };
    const fuel = store.all('fuel');
    const serviceEntries = store.all('serviceEntries');
    const expenses = store.all('expenses');
    for (const line of costLines({ fuel, serviceEntries, expenses })) {
      if (within(line.date)) costs[line.kind] += line.amount;
    }
    return {
      name: profile?.name ?? 'Default fleet',
      zone: profile?.zone ?? Intl.DateTimeFormat().resolvedOptions().timeZone,
      localDate: today(now, profile?.zone),
      currency: store.state.settings.currency,
      active: vehicles.filter((vehicle) => !vehicle.archived).length,
      archived: vehicles.filter((vehicle) => vehicle.archived).length,
      inspections: store.all('inspections').filter(({ date }) => within(date)).length,
      openIssues: store.all('issues').filter(({ status }) => status === 'open').length,
      ...costs,
      total: costs.fuel + costs.service + costs.other,
    };
  });
}
