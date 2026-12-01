import { COLLECTIONS, VEHICLE_RECORD_COLLECTIONS } from './schema.js';

import { validateDeliveryStops } from './delivery.js';

export function validateProjectRecords(collections, zone = 'UTC') {
  if (!collections || typeof collections !== 'object' ||
      Object.keys(collections).some((key) => !COLLECTIONS.includes(key))) {
    throw new Error('Invalid Fleet project collections.');
  }
  for (const name of COLLECTIONS) {
    if (!Array.isArray(collections[name])) throw new Error(`Invalid Fleet project collection: ${name}.`);
    const ids = new Set();
    for (const record of collections[name]) {
      if (typeof record?.id !== 'string' || !record.id || ids.has(record.id)) {
        throw new Error(`Invalid or duplicate record identifier in ${name}.`);
      }
      ids.add(record.id);
    }
  }

  const vehicles = new Set(collections.vehicles.map(({ id }) => id));
  if (collections.vehicles.some(({ name }) => typeof name !== 'string' || !name.trim())) {
    throw new Error('An imported vehicle is missing its name.');
  }
  for (const name of VEHICLE_RECORD_COLLECTIONS) {
    for (const record of collections[name]) {
      if (name === 'renewals' && record.kind === 'contact' && record.vehicleId == null) continue;
      if (!vehicles.has(record.vehicleId)) {
        throw new Error(`A record in ${name} points to a missing vehicle.`);
      }
    }
  }
  for (const assignment of collections.assignments) validateDeliveryStops(assignment, zone);
  if (collections.serviceEntries.some(({ date }) => typeof date !== 'string')) {
    throw new Error('An imported service entry is missing its date.');
  }
  for (const { vehicleIds } of collections.servicePrograms) {
    if (vehicleIds !== undefined && (!Array.isArray(vehicleIds) || vehicleIds.some((id) => !vehicles.has(id)))) {
      throw new Error('A service program points to a missing vehicle.');
    }
  }
}
