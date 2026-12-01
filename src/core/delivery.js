import { today } from './dates.js';

export const nextDeliveryEvents = {
  planned: ['departed'],
  departed: ['failed', 'delivered'],
  failed: ['departed'],
  delivered: [],
};

export function hasDeliveryEvents(assignment) {
  return assignment.deliveryStops?.some((stop) => stop.events.length > 0) ?? false;
}

export function deliveryState(stop) {
  return stop.events.at(-1)?.kind ?? 'planned';
}

function hasText(value) {
  return typeof value === 'string' && value.trim().length > 0;
}

function shape(value, keys) {
  return value && typeof value === 'object' && !Array.isArray(value)
    && Object.keys(value).length === keys.length && keys.every((key) => Object.hasOwn(value, key));
}

function validInstant(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value)) return false;
  const date = new Date(value);
  return value.slice(0, 4) !== '0000' && Number.isFinite(date.getTime()) && date.toISOString() === value;
}

function onAssignment(day, assignment) {
  return day >= assignment.start && (!assignment.end || day <= assignment.end);
}

export function validateDeliveryStops(assignment, zone = 'UTC') {
  if (!Object.hasOwn(assignment, 'deliveryStops')) return;
  if (!Array.isArray(assignment.deliveryStops)) throw new Error('Delivery stops must be a list.');
  const ids = new Set();
  for (const stop of assignment.deliveryStops) {
    if (!shape(stop, ['id', 'orderRef', 'destination', 'plannedDate', 'events'])
        || ![stop.id, stop.orderRef, stop.destination].every(hasText) || ids.has(stop.id)) {
      throw new Error('Each stop needs a distinct ID, order reference and destination.');
    }
    ids.add(stop.id);
    if (!/^\d{4}-\d\d-\d\d$/.test(stop.plannedDate) || !validInstant(stop.plannedDate + 'T00:00:00.000Z')
        || !onAssignment(stop.plannedDate, assignment)) throw new Error('Choose a planned date within the assignment.');
    if (!Array.isArray(stop.events)) throw new Error('Delivery events must be a list.');
    const eventIds = new Set();
    let state = 'planned';
    let lastTime = '';
    for (const event of stop.events) {
      if (!shape(event, ['id', 'kind', 'at', 'note']) || !hasText(event.id) || eventIds.has(event.id)
          || !nextDeliveryEvents[state].includes(event.kind)) throw new Error('Invalid delivery event or sequence.');
      if (!validInstant(event.at) || event.at <= lastTime || !onAssignment(today(new Date(event.at), zone), assignment)) {
        throw new Error('Enter a later UTC event time within the assignment.');
      }
      if (typeof event.note !== 'string' || (event.kind !== 'departed' && !hasText(event.note))) {
        throw new Error('Enter the failure reason or delivery receipt reference.');
      }
      eventIds.add(event.id);
      state = event.kind;
      lastTime = event.at;
    }
  }
}
