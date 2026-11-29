import { expect, it } from 'vitest';
import { availableDepotProfile, depotReport, projectDepotDocuments } from '../src/core/depots.js';

it('uses each depot’s local day and keeps cost totals in the book currency', () => {
  const depot = (name, zone, currency, expenses) => ({
    profile: { name, zone },
    store: { all: (name) => name === 'expenses' ? expenses : [], state: { settings: { currency } } },
  });
  const west = depot('West', 'America/Los_Angeles', 'USD', [
    { date: '2026-11-29', amount: 5000 }, { date: '2026-11-28', amount: 500 },
  ]);
  const japan = depot('Tokyo', 'Asia/Tokyo', 'JPY', [{ date: '2026-11-30', amount: 500000 }]);
  const rows = depotReport([west, japan], { from: '2026-11-29', to: '2026-11-30' },
    new Date('2026-11-30T00:30:00Z'));
  expect(rows).toMatchObject([
    { name: 'West', localDate: '2026-11-29', currency: 'USD', total: 5000 },
    { name: 'Tokyo', localDate: '2026-11-30', currency: 'JPY', total: 500000 },
  ]);
});

it('validates depot identities and preserves an existing depot’s calendar when renaming', () => {
  const depot = { id: 'west', name: 'West', zone: 'America/Los_Angeles' };
  const primary = { profile: depot };
  const other = { profile: { id: 'tokyo', name: 'Tokyo', zone: 'Asia/Tokyo' } };
  expect(availableDepotProfile([primary, other], primary, { name: 'Pacific', zone: 'UTC' }))
    .toEqual({ ...depot, name: 'Pacific' });
  expect(() => availableDepotProfile([primary, other], primary, { name: ' TOKYO ' })).toThrow(/already exists/);
  expect(() => projectDepotDocuments({
    depot, depots: [{ depot: { ...other.profile, id: depot.id }, document: {} }],
  })).toThrow(/duplicated/);
  expect(() => projectDepotDocuments({
    depot, depots: [{ depot: { ...other.profile, zone: 'Asia/Missing' }, document: {} }],
  })).toThrow(/not recognized/);
});
