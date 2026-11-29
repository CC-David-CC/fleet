import { expect, it } from 'vitest';
import { COLLECTIONS, VEHICLE_RECORD_COLLECTIONS } from '../src/core/schema.js';
import { validateProjectRecords } from '../src/core/project.js';

function projectCollections() {
  const collections = Object.fromEntries(COLLECTIONS.map((name) => [name, []]));
  collections.vehicles.push({ id: 'van', name: 'Fixture van' });
  return collections;
}

it.each(VEHICLE_RECORD_COLLECTIONS)('rejects %s that point to a missing vehicle', (name) => {
  const collections = projectCollections();
  const record = { id: 'log', vehicleId: 'van', date: '2026-11-27' };
  collections[name].push(record);
  expect(() => validateProjectRecords(collections)).not.toThrow();
  record.vehicleId = 'missing';
  expect(() => validateProjectRecords(collections)).toThrow(/missing vehicle/);
});

it('accepts contact renewals and verifies program vehicle lists', () => {
  const collections = projectCollections();
  collections.renewals.push({ id: 'renewal', kind: 'contact', contactId: 'operator' });
  collections.servicePrograms.push({ id: 'program', vehicleIds: ['van'] });
  expect(() => validateProjectRecords(collections)).not.toThrow();
  collections.servicePrograms[0].vehicleIds.push('missing');
  expect(() => validateProjectRecords(collections)).toThrow(/service program.*missing vehicle/);
});
